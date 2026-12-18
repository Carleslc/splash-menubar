import Foundation
import SwiftUI

/// One request Splash is serving, from /status's active_requests.
struct ActiveRequest: Identifiable {
    let id: Int
    let phase: String
    let promptTokens: Int
    let promptProcessed: Int    // exact, but Splash moves it a prefill chunk (up to 8192 tokens) at a time
    let generatedTokens: Int
    let maxNewTokens: Int
    let ageMs: Double
    /// Output tokens per second since this request began generating, measured here between polls.
    var tokensPerSecond: Double?
    /// Prompt tokens per second of this request's prefill so far (or the server's average before its first chunk).
    var prefillRate: Double?
    /// promptProcessed carried forward at prefillRate since it last moved: an estimate between chunks.
    var estimatedProcessed: Int?

    var prefillFraction: Double { fraction(promptProcessed) }
    var estimatedFraction: Double { fraction(estimatedProcessed ?? promptProcessed) }
    var isEstimate: Bool { (estimatedProcessed ?? promptProcessed) > promptProcessed }

    private func fraction(_ tokens: Int) -> Double {
        promptTokens > 0 ? min(1, Double(tokens) / Double(promptTokens)) : 0
    }
}

/// A running Splash, as its process and its /status show it.
struct Instance: Identifiable {
    var id: Int { port }
    let port: Int
    let pid: pid_t
    let origin: String          // the user's name for it (names.json), or the program that started it
    let named: Bool             // whether origin comes from names.json
    let parentCommand: String
    let starting: Bool          // launcher still preparing the model
    var phase: String?          // serve-PORT.json: starting, loading, warming, ready, recovering, failed
    var reachable = false
    var needsKey = false
    var ready = false
    var model: String?
    var contextTokens: Int?
    var gpuBytes: UInt64?       // memory_actual.current_bytes: what the engine has allocated on the GPU (Metal)
    var gpuLimitBytes: UInt64?  // memory_governor.limit_bytes
    var weightsReleased = false // idle release: weights freed until the next request
    var footprintBytes: UInt64 = 0  // physical footprint of the server and its engine (Activity Monitor's Memory)
    var requests: [ActiveRequest] = []
    var lastGeneration: (tokens: Int, perSecond: Double)?
    /// Context in use: prompt + generated tokens of the largest active request, or of the last one when idle
    var contextUsed: Int?
    var contextIsLast = false
    var lifetimeDecode: Double?  // Splash's own averages since it started
    var lifetimePrefill: Double?
    var decodeOutputTotal: Double? // Splash's count of every token generated since it started

    var generating: ActiveRequest? { requests.first { $0.phase == "decode" } }
    var prefilling: ActiveRequest? { requests.first { $0.phase == "prefill" } }
}

@MainActor
final class Monitor: ObservableObject {
    @Published private(set) var instances: [Instance] = []
    @Published private(set) var stopping: [Int: Date] = [:]   // port → when SIGTERM was sent
    @Published var message: String?
    /// The monitor of the running app, for the probe's report (debugging only).
    static weak var current: Monitor?

    private var timer: Timer?
    private let names = Names()
    private let session: URLSession
    private let runtime = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Splash/runtime")

    // Per request ("port/id"): its decode, from the first poll that saw it generating, and its prefill
    private struct DecodeTrack { let start: Date; let startTokens: Int; var last: Date; var lastTokens: Int }
    private struct PrefillTrack {
        let firstProcessed: Int
        var lastProcessed: Int
        var changedAt: Date
        var ageAtChange: Double
        let serverRate: Double? // Splash's average when the request was first seen: it drops while a chunk runs
    }
    private var decodes: [String: DecodeTrack] = [:]
    private var prefills: [String: PrefillTrack] = [:]
    private var last: [Int: (tokens: Int, perSecond: Double)] = [:]
    private var lastContext: [Int: Int] = [:]
    // Per request, its tokens at the latest poll; per port, Splash's generated-token count at the latest poll
    private var seenRequests: [String: (prompt: Int, generated: Int)] = [:]
    private var decodeTotals: [Int: Double] = [:]

    init() {
        defer { Monitor.current = self }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    /// The text next to the menu bar icon: speed while generating, % while reading the prompt.
    var menuBarText: String? {
        if let speed = instances.compactMap({ $0.generating?.tokensPerSecond }).max() {
            return String(format: "%.0f t/s", speed)
        }
        if instances.contains(where: { $0.generating != nil }) { return "…" }
        if let request = instances.compactMap(\.prefilling).first {
            return String(format: "%.0f%%", request.estimatedFraction * 100)
        }
        return nil
    }

    var anyRunning: Bool { !instances.isEmpty }

    func refresh() async {
        names.reload()
        let processes = Processes.splashProcesses()
        // A server per port; a launcher only where no server serves its port yet
        var byPort: [Int: SplashProcess] = [:]
        for process in processes where process.kind == .server { byPort[process.port] = process }
        for process in processes where process.kind == .launcher && byPort[process.port] == nil { byPort[process.port] = process }

        var result: [Instance] = []
        await withTaskGroup(of: Instance.self) { group in
            for (port, process) in byPort {
                let parentCommand = Processes.parentCommand(of: process)
                let custom = names.name(port: port, parentCommand: parentCommand)
                let origin = custom ?? Processes.defaultOrigin(of: process)
                let phase = readPhase(port: port, pid: process.pid)
                group.addTask { [session] in
                    var instance = Instance(port: port, pid: process.pid, origin: origin, named: custom != nil,
                                            parentCommand: parentCommand,
                                            starting: process.kind == .launcher, phase: phase)
                    let pids = [process.pid] + Processes.children(process.pid)
                    instance.footprintBytes = pids.map(Processes.footprintBytes).reduce(0, +)
                    guard process.kind == .server else { return instance }
                    await Monitor.fetchStatus(into: &instance, session: session)
                    return instance
                }
            }
            for await instance in group { result.append(instance) }
        }
        let now = Date()
        for index in result.indices { measure(&result[index], at: now) }
        let ports = Set(result.map(\.port))
        stopping = stopping.filter { ports.contains($0.key) }
        last = last.filter { ports.contains($0.key) }
        lastContext = lastContext.filter { ports.contains($0.key) }
        decodeTotals = decodeTotals.filter { ports.contains($0.key) }
        seenRequests = seenRequests.filter { key, _ in ports.contains(where: { key.hasPrefix("\($0)/") }) }
        instances = result.sorted { $0.port < $1.port }
    }

    private func readPhase(port: Int, pid: pid_t) -> String? {
        let url = runtime.appendingPathComponent("serve-\(port).json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["pid"] as? Int).map(pid_t.init) == pid else { return nil }
        return json["phase"] as? String
    }

    nonisolated private static func fetchStatus(into instance: inout Instance, session: URLSession) async {
        guard let url = URL(string: "http://127.0.0.1:\(instance.port)/status"),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse else { return }
        instance.reachable = true
        if http.statusCode == 401 || http.statusCode == 403 { instance.needsKey = true; return }
        guard http.statusCode == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        instance.ready = json["ready"] as? Bool ?? false
        instance.model = (json["instance"] as? [String: Any])?["model"] as? String
        instance.contextTokens = json["maximum_context_tokens"] as? Int
        instance.gpuBytes = ((json["memory_actual"] as? [String: Any])?["current_bytes"] as? NSNumber)?.uint64Value
        instance.gpuLimitBytes = ((json["memory_governor"] as? [String: Any])?["limit_bytes"] as? NSNumber)?.uint64Value
        instance.weightsReleased = (json["weights"] as? [String: Any])?["released"] as? Bool ?? false
        let metrics = json["metrics"] as? [String: Any] ?? [:]
        instance.lifetimeDecode = (metrics["decode_tokens_per_second"] as? NSNumber)?.doubleValue
        instance.lifetimePrefill = (metrics["prefill_tokens_per_second"] as? NSNumber)?.doubleValue
        instance.decodeOutputTotal = (metrics["decode_output_tokens"] as? NSNumber)?.doubleValue
        instance.requests = (json["active_requests"] as? [[String: Any]] ?? []).map { item in
            ActiveRequest(id: item["id"] as? Int ?? 0,
                          phase: item["phase"] as? String ?? "?",
                          promptTokens: item["prompt_tokens"] as? Int ?? 0,
                          promptProcessed: item["prompt_processed"] as? Int ?? 0,
                          generatedTokens: item["generated_tokens"] as? Int ?? 0,
                          maxNewTokens: item["max_new_tokens"] as? Int ?? 0,
                          ageMs: (item["age_ms"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    /// Speeds, measured here from what successive polls of /status show:
    /// - generation: generated_tokens gained since the first poll that saw the request decoding, over wall time;
    /// - prefill: prompt_processed gained over the request's age when it last moved, carried forward between chunks.
    private func measure(_ instance: inout Instance, at now: Date) {
        let port = instance.port
        var seen = Set<String>()
        for index in instance.requests.indices {
            let request = instance.requests[index]
            let key = "\(port)/\(request.id)"
            seen.insert(key)
            if request.phase == "prefill" {
                var track = prefills[key] ?? PrefillTrack(firstProcessed: request.promptProcessed,
                                                          lastProcessed: request.promptProcessed,
                                                          changedAt: now.addingTimeInterval(-request.ageMs / 1000),
                                                          ageAtChange: 0,
                                                          serverRate: instance.lifetimePrefill.flatMap { $0 > 0 ? $0 : nil })
                if request.promptProcessed != track.lastProcessed {
                    track.lastProcessed = request.promptProcessed
                    track.changedAt = now
                    track.ageAtChange = request.ageMs
                }
                prefills[key] = track
                let gained = track.lastProcessed - track.firstProcessed
                let rate = gained > 0 && track.ageAtChange > 0
                    ? Double(gained) / (track.ageAtChange / 1000)
                    : track.serverRate
                instance.requests[index].prefillRate = rate
                if let rate {
                    let carried = Double(track.lastProcessed) + rate * now.timeIntervalSince(track.changedAt)
                    instance.requests[index].estimatedProcessed =
                        max(track.lastProcessed, min(Int(carried), request.promptTokens - 1))
                }
            } else if request.phase == "decode" {
                if var track = decodes[key] {
                    track.last = now
                    track.lastTokens = request.generatedTokens
                    decodes[key] = track
                    let seconds = now.timeIntervalSince(track.start)
                    if seconds >= 0.5 && track.lastTokens > track.startTokens {
                        instance.requests[index].tokensPerSecond = Double(track.lastTokens - track.startTokens) / seconds
                    }
                } else {
                    decodes[key] = DecodeTrack(start: now, startTokens: request.generatedTokens,
                                               last: now, lastTokens: request.generatedTokens)
                }
            }
        }
        // Requests of this port that ended since the last poll. A request often ends between two polls: when it was the
        // only one, Splash's generated-token count since that poll gives the tokens it made after it (exact)
        let ended = seenRequests.keys.filter { $0.hasPrefix("\(port)/") && !seen.contains($0) }
        var extra = 0
        if ended.count == 1, seen.isEmpty, let total = instance.decodeOutputTotal, let before = decodeTotals[port] {
            extra = max(Int(total - before), 0)
        }
        for key in ended {
            let request = seenRequests[key]!
            let generated = request.generated + (ended.count == 1 ? extra : 0)
            lastContext[port] = request.prompt + generated
            if let track = decodes[key] {
                let seconds = track.last.timeIntervalSince(track.start)
                if seconds >= 1 && track.lastTokens > track.startTokens {
                    // The speed between the polls that saw it generating; the token count up to its end
                    last[port] = (generated, Double(track.lastTokens - track.startTokens) / seconds)
                }
            }
            seenRequests[key] = nil
        }
        for key in decodes.keys where key.hasPrefix("\(port)/") && !seen.contains(key) { decodes[key] = nil }
        for request in instance.requests {
            seenRequests["\(port)/\(request.id)"] = (request.promptTokens, request.generatedTokens)
        }
        if let total = instance.decodeOutputTotal { decodeTotals[port] = total }
        for key in prefills.keys where key.hasPrefix("\(port)/") && !seen.contains(key) { prefills[key] = nil }
        instance.lastGeneration = last[port]
        if let active = instance.requests.map({ $0.promptTokens + $0.generatedTokens }).max() {
            lastContext[port] = active
            instance.contextUsed = active
        } else if let previous = lastContext[port] {
            instance.contextUsed = previous
            instance.contextIsLast = true
        }
    }

    /// Names the servers on this instance's port (names.json); an empty name goes back to the parent program's.
    func rename(_ instance: Instance, to name: String) {
        do {
            try names.setName(name, port: instance.port, parentCommand: instance.parentCommand)
            message = nil
        } catch {
            message = tr("Could not save the name: ", "No se pudo guardar el nombre: ") + error.localizedDescription
        }
        Task { await refresh() }
    }

    func stop(_ instance: Instance) {
        if let error = Processes.terminate(pid: instance.pid, port: instance.port) {
            message = tr("Could not stop Splash (\(instance.port)): \(error)", "No se pudo detener Splash (\(instance.port)): \(error)")
        } else {
            stopping[instance.port] = Date()
            message = nil
        }
    }
}
