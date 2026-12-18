import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
            Snapshot.run(path: arguments[index + 1], seconds: Int(arguments.last ?? "") ?? 3)
        } else if let index = arguments.firstIndex(of: "--stop"), index + 1 < arguments.count,
                  let port = Int(arguments[index + 1]) {
            Stop.run(port: port)
        } else if let index = arguments.firstIndex(of: "--name"), index + 1 < arguments.count,
                  let port = Int(arguments[index + 1]) {
            NameCommand.run(port: port, name: index + 2 < arguments.count ? arguments[index + 2] : "")
        } else if let index = arguments.firstIndex(of: "--login-item") {
            exit(MainActor.assumeIsolated { LoginItem.command(index + 1 < arguments.count ? arguments[index + 1] : "status") })
        } else if let index = arguments.firstIndex(of: "--render-icons"), index + 1 < arguments.count {
            exit(Icon.render(to: arguments[index + 1]))
        } else if arguments.contains("--dump") {
            Dump.run(seconds: Int(CommandLine.arguments.last ?? "") ?? 10)
        } else {
            Probe.schedule()
            SplashMenuBarApp.main()
        }
    }
}

struct SplashMenuBarApp: App {
    @StateObject private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra {
            PanelView(monitor: monitor)
        } label: {
            // The label is an image and optional text: the speed while generating, the prefill % while reading
            HStack(spacing: 3) {
                Image(nsImage: Icon.menuBar(filled: monitor.anyRunning))
                if let text = monitor.menuBarText { Text(text).monospacedDigit() }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

struct PanelView: View {
    @ObservedObject var monitor: Monitor
    var fitsWindow = true   // false when rendered to an image (--snapshot), which has no window
    @StateObject private var loginItem = LoginItem()
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Splash").font(.headline)
                Spacer()
                Text(monitor.instances.isEmpty ? tr("stopped", "detenido") : tr("\(monitor.instances.count) running", "\(monitor.instances.count) en marcha"))
                    .font(.caption).foregroundStyle(.secondary)
                // Settings, out of the way: a gear menu at the top right
                Menu {
                    Toggle(tr("Open at Login", "Abrir al iniciar sesión"), isOn: Binding(get: { loginItem.enabled }, set: { loginItem.set($0) }))
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .focusable(false)
                .help(tr("Settings", "Ajustes"))
            }
            if monitor.instances.isEmpty {
                Text(tr("No Splash server running.", "Ningún servidor Splash en marcha.")).foregroundStyle(.secondary)
            }
            ForEach(monitor.instances) { instance in
                Divider()
                InstanceView(instance: instance, stoppingSince: monitor.stopping[instance.port],
                             stop: { monitor.stop(instance) }, rename: { monitor.rename(instance, to: $0) })
            }
            if let message = monitor.message {
                Text(message).font(.caption).foregroundStyle(.red)
            }
            if let error = loginItem.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Divider()
            HStack {
                Text(SystemMemory.summary()).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(tr("Quit", "Salir")) { NSApp.terminate(nil) }.keyboardShortcut("q").focusable(false)
            }
        }
        .padding(12)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in Color.clear.preference(key: PanelHeightKey.self, value: proxy.size.height) })
        .onPreferenceChange(PanelHeightKey.self) { height = $0 }
        .background { if fitsWindow { WindowFit(height: height) } }
        .frame(maxHeight: .infinity, alignment: .top)
        // No control takes focus when the panel opens: it drew a focus ring, and Space would have pressed it
        .focusEffectDisabled()
    }
}

struct InstanceView: View {
    let instance: Instance
    let stoppingSince: Date?
    let stop: () -> Void
    let rename: (String) -> Void
    @State private var confirming = false
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text(verbatim: tr("Port \(instance.port)", "Puerto \(instance.port)")).font(.subheadline.bold())
                nameView
                Spacer()
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            if let model = instance.model {
                Text(model).font(.callout).lineLimit(1).truncationMode(.middle).help(model)
            } else if instance.needsKey {
                Text(tr("/status needs an API key: only the process is shown", "/status pide API key: solo se ve el proceso")).font(.caption).foregroundStyle(.secondary)
            }
            memoryRow
            contextRow
            ForEach(instance.requests) { request in requestRow(request) }
            if instance.requests.isEmpty, let last = instance.lastGeneration {
                Text(String(format: tr("Last generation: %.1f tok/s (%d tokens)", "Última generación: %.1f tok/s (%d tokens)"), last.perSecond, last.tokens))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if let lifetime = instance.lifetimeDecode, lifetime > 0 {
                    Text(String(format: tr("Splash average: %.0f tok/s · prefill %.0f tok/s", "Media de Splash: %.0f tok/s · prefill %.0f tok/s"),
                                lifetime, instance.lifetimePrefill ?? 0))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                Spacer()
                stopButton
            }
        }
    }

    /// One bar for memory: its whole length is the Mac's RAM; the used part is split into the server (first: the model
    /// loads on top of it) and what Splash holds on the GPU (the model, its KV cache); a tick marks Splash's limit.
    /// The server's name: click it to change it (names.json); Return saves, Esc cancels, empty goes back to the
    /// parent program's name.
    @ViewBuilder
    private var nameView: some View {
        if editing {
            TextField(tr("Name", "Nombre"), text: $draft)
                .textFieldStyle(.roundedBorder).font(.subheadline).frame(width: 150)
                .focused($nameFocused)
                .onSubmit { editing = false; rename(draft) }
                .onExitCommand { editing = false }
                .onAppear { nameFocused = true }
        } else {
            Text("· \(instance.origin)").font(.subheadline).foregroundStyle(.secondary)
                .onTapGesture { draft = instance.named ? instance.origin : ""; editing = true }
                .help(tr("Click to name it · pid \(String(instance.pid))", "Clic para ponerle nombre · pid \(String(instance.pid))")
                      + (instance.parentCommand.isEmpty ? "" : tr("\nStarted by: ", "\nLanzado por: ") + instance.parentCommand))
        }
    }

    private var memoryRow: some View {
        let ram = Double(ProcessInfo.processInfo.physicalMemory)
        let used = instance.footprintBytes  // Activity Monitor's Memory of the server and engine, GPU included
        let gpu = min(instance.gpuBytes ?? 0, used)
        let server = used - gpu
        let limit = instance.gpuLimitBytes.map { Double($0) }  // not map(Double.init): for UInt64 that is init(bitPattern:)
        let tight = limit.map { Double(used) > $0 * 0.9 } ?? false
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(instance.weightsReleased ? tr("Memory · weights released", "Memoria · pesos liberados") : tr("Memory", "Memoria")).font(.caption)
                Spacer()
                Text(tr("\(bytes(used)) of \(bytes(ProcessInfo.processInfo.physicalMemory))", "\(bytes(used)) de \(bytes(ProcessInfo.processInfo.physicalMemory))"))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            // Layers are drawn from the left in order: the whole use in the GPU colour, then the server over its start
            Bar(layers: [(Double(used) / ram, tight ? Bar.warning : Bar.fill), (Double(server) / ram, Bar.server)],
                marker: limit.map { $0 / ram })
            HStack(spacing: 10) {
                Legend(color: Bar.server, text: tr("Server", "Servidor") + (instance.gpuBytes != nil ? " \(bytes(server))" : ""))
                if instance.gpuBytes != nil {
                    Legend(color: tight ? Bar.warning : Bar.fill, text: "GPU \(bytes(gpu))")
                }
                Spacer()
                if let limit = instance.gpuLimitBytes {
                    HStack(spacing: 4) {
                        Rectangle().fill(Bar.fill.opacity(0.8)).frame(width: 2, height: 8)
                        Text(tr("Limit", "Límite") + " \(bytes(limit))")
                    }
                }
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
        .help(tr("Whole bar: the Mac's RAM. Server: the memory of the server and its engine, without the model. "
                 + "GPU: what Splash loads on top of it on the GPU (Metal): the model and its cache. Together they are "
                 + "Splash's memory in Activity Monitor. The tick is Splash's memory limit.",
                 "Barra entera: la RAM del Mac. Servidor: la memoria del servidor y su motor, sin el modelo. "
                 + "GPU: lo que Splash carga encima en la GPU (Metal): el modelo y su caché. Juntos son la memoria de Splash "
                 + "en el Monitor de Actividad. La marca es el límite de memoria de Splash."))
    }

    /// Context in use (prompt + generated tokens) out of the loaded model's context window.
    @ViewBuilder
    private var contextRow: some View {
        if let total = instance.contextTokens, total > 0 {
            let used = instance.contextUsed ?? 0
            BarRow(title: instance.contextIsLast ? tr("Context · last request", "Contexto · última petición") : tr("Context", "Contexto"),
                   detail: "\(instance.contextUsed.map(format(tokens:)) ?? "—") / \(format(tokens: total)) tokens",
                   layers: [(Double(used) / Double(total), Double(used) > Double(total) * 0.9 ? Bar.warning : Bar.fill)])
                .help(tr("Prompt tokens plus generated tokens of the running request (the largest, if there are several), "
                         + "out of the context window the model was loaded with (--max-context).",
                         "Tokens del prompt más los generados de la petición en curso (la mayor, si hay varias), "
                         + "sobre la ventana de contexto con que se cargó el modelo (--max-context)."))
        }
    }

    @ViewBuilder
    private func requestRow(_ request: ActiveRequest) -> some View {
        switch request.phase {
        case "prefill":
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(String(format: tr("Reading prompt %@%.0f%%", "Leyendo prompt %@%.0f%%"), request.isEstimate ? "≈" : "",
                                request.estimatedFraction * 100)).font(.caption.bold())
                    Spacer()
                    Text("\(request.promptProcessed) / \(request.promptTokens) tokens")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .help(tr("Prompt tokens Splash has processed (it moves in chunks of up to 8192)", "Tokens del prompt que Splash ya ha procesado (avanza por bloques de hasta 8192)"))
                }
                Bar(layers: [(request.estimatedFraction, Bar.fill)])
                if let rate = request.prefillRate {
                    let remaining = Double(request.promptTokens - (request.estimatedProcessed ?? request.promptProcessed)) / rate
                    Text(String(format: tr("Prefill ≈%.0f tok/s · ≈%.0f s left", "Prefill ≈%.0f tok/s · quedan ≈%.0f s"), rate, max(remaining, 0)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        case "decode":
            HStack {
                Text(request.tokensPerSecond.map { String(format: tr("Generating %.1f tok/s", "Generando %.1f tok/s"), $0) } ?? tr("Generating…", "Generando…"))
                    .font(.caption.bold())
                Spacer()
                Text("\(request.generatedTokens) tokens").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        default:
            Text(tr("Request \(request.id): \(request.phase)", "Petición \(request.id): \(request.phase)")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var stopButton: some View {
        if let since = stoppingSince {
            Text(Date().timeIntervalSince(since) > 15 ? tr("Still running after SIGTERM", "Sigue en marcha tras SIGTERM") : tr("Stopping…", "Deteniendo…"))
                .font(.caption).foregroundStyle(.orange)
        } else if confirming {
            Button(tr("Cancel", "Cancelar")) { confirming = false }.controlSize(.small).focusable(false)
            Button(tr("Stop \(String(instance.port))", "Detener \(String(instance.port))"), role: .destructive) { confirming = false; stop() }
                .focusable(false)
                .controlSize(.small).buttonStyle(.borderedProminent).tint(.red)
        } else {
            Button(tr("Stop Splash", "Detener Splash")) {
                confirming = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { confirming = false }
            }
            .controlSize(.small)
            .focusable(false)
            .help(tr("Sends SIGTERM to process \(String(instance.pid)): Splash finishes the running requests and exits", "Envía SIGTERM al proceso \(String(instance.pid)): Splash termina las peticiones en curso y sale"))
        }
    }

    private var statusColor: Color {
        if stoppingSince != nil { return .orange }
        if instance.generating != nil || instance.prefilling != nil { return .blue }
        if instance.ready { return .green }
        return .yellow
    }

    private var statusText: String {
        if instance.starting { return tr("starting", "arrancando") }
        if instance.ready { return instance.requests.isEmpty ? tr("ready, idle", "listo, en espera") : tr("working", "trabajando") }
        if let phase = instance.phase { return phaseName(phase) }
        return instance.reachable ? tr("not ready", "no listo") : tr("loading", "cargando")
    }

    private func phaseName(_ phase: String) -> String {
        let names = Language.spanish
            ? ["starting": "arrancando", "loading": "cargando", "warming": "calentando", "ready": "listo",
               "recovering": "recuperándose", "failed": "falló"]
            : ["starting": "starting", "loading": "loading", "warming": "warming up", "ready": "ready",
               "recovering": "recovering", "failed": "failed"]
        return names[phase] ?? phase
    }
}

/// Memory in GB from 1000 MB on (1004 MB reads 1.0 GB), in MB below; units of 1024, as Activity Monitor's.
func bytes(_ value: UInt64) -> String {
    let mb = Double(value) / 1_048_576
    return mb >= 999.5 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
}

/// Tokens as Splash counts them: K = 1024 (32K = 32768).
func format(tokens: Int) -> String {
    if tokens < 1024 { return "\(tokens)" }
    if tokens % 1024 == 0 { return "\(tokens / 1024)K" }
    return String(format: "%.1fK", Double(tokens) / 1024)
}

/// A thin bar of stacked layers, each a fraction (0...1) of its whole length, drawn in order, and an optional tick.
struct Bar: View {
    static let fill = Color(red: 0.20, green: 0.52, blue: 0.96)
    static let server = Color(red: 0.55, green: 0.42, blue: 0.90)
    static let warning = Color.orange

    let layers: [(Double, Color)]
    var marker: Double? = nil

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                ForEach(layers.indices, id: \.self) { index in
                    let fraction = min(max(layers[index].0, 0), 1)
                    Capsule().fill(layers[index].1)
                        .frame(width: fraction > 0 ? max(proxy.size.width * fraction, 4) : 0)
                }
                if let marker {
                    Rectangle().fill(Bar.fill.opacity(0.8))
                        .frame(width: 2, height: 10)
                        .offset(x: proxy.size.width * min(max(marker, 0), 1) - 1)
                }
            }
            .frame(height: 6)
            .frame(maxHeight: .infinity)
        }
        .frame(height: 10)
    }
}

/// A titled bar with its figures on the right.
/// A colour swatch and its label, under a bar.
struct Legend: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text)
        }
    }
}

struct BarRow: View {
    let title: String
    let detail: String
    let layers: [(Double, Color)]
    var marker: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Bar(layers: layers, marker: marker)
        }
    }
}

enum SystemMemory {
    /// Memory pressure level of macOS (the RAM of the Mac is on each Splash's memory bar).
    static func summary() -> String {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        let pressure = (Language.spanish ? [1: "normal", 2: "aviso", 4: "crítica"] : [1: "normal", 2: "warning", 4: "critical"])[Int(level)] ?? "?"
        return tr("Memory pressure: \(pressure)", "Presión de memoria: \(pressure)")
    }
}
