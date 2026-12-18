import Darwin
import Foundation

/// A process of Splash found on this Mac, read with libproc and sysctl (no `ps`).
struct SplashProcess {
    enum Kind { case server, launcher }

    let pid: pid_t
    let ppid: pid_t
    let kind: Kind
    let port: Int
    let arguments: [String]
}

enum Processes {
    /// Every pid of the current user.
    static func allPids() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(filled, 0)))).filter { $0 > 0 }
    }

    static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    /// The command line of a process (KERN_PROCARGS2), nil when it is not ours or is gone.
    static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = 4
        while index < size && buffer[index] != 0 { index += 1 } // executable path
        while index < size && buffer[index] == 0 { index += 1 } // padding
        var result: [String] = []
        while result.count < Int(argc) && index < size {
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }

    static func parent(_ pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
    }

    static func children(_ pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(count, 0))))
    }

    static func alive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Physical footprint, the "Memory" column of Activity Monitor (it counts the wired Metal buffers that hold the model).
    static func footprintBytes(_ pid: pid_t) -> UInt64 {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? usage.ri_phys_footprint : 0
    }

    /// Whether a path belongs to a Splash installation (Homebrew, ~/.local/opt/splash-*, Splash.app).
    static func isSplashPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.contains("/splash") && (lower.contains("/libexec/") || lower.contains("splash.app/"))
    }

    /// Splash servers (`python -m server.server ... --port N`) and launchers still preparing one (`splash serve`).
    static func splashProcesses() -> [SplashProcess] {
        var found: [SplashProcess] = []
        for pid in allPids() {
            guard let path = path(pid), isSplashPath(path), path.contains("python"),
                  let arguments = arguments(pid) else { continue }
            let kind: SplashProcess.Kind
            if arguments.contains("server.server") {
                kind = .server
            } else if arguments.contains(where: { $0.hasSuffix("launcher.py") }) && arguments.contains("serve") {
                kind = .launcher
            } else {
                continue
            }
            found.append(SplashProcess(pid: pid, ppid: parent(pid), kind: kind, port: port(in: arguments),
                                       arguments: arguments))
        }
        return found
    }

    static func port(in arguments: [String]) -> Int {
        for (index, argument) in arguments.enumerated() {
            if argument == "--port", index + 1 < arguments.count, let port = Int(arguments[index + 1]) { return port }
            if argument.hasPrefix("--port="), let port = Int(argument.dropFirst("--port=".count)) { return port }
        }
        if let value = ProcessInfo.processInfo.environment["SPLASH_PORT"], let port = Int(value) { return port }
        return 8000
    }

    /// The command line of the process that started a Splash, which name rules can match.
    static func parentCommand(of process: SplashProcess) -> String {
        arguments(process.ppid)?.joined(separator: " ") ?? ""
    }

    /// Who started a Splash when no name rule says: the parent program's name (node, zsh, Terminal…).
    static func defaultOrigin(of process: SplashProcess) -> String {
        if process.ppid <= 1 { return tr("orphan", "huérfano") }
        return path(process.ppid).map { ($0 as NSString).lastPathComponent } ?? "pid \(process.ppid)"
    }

    /// Sends SIGTERM to a Splash server only if `pid` still is one serving `port` (never its parent or anything else).
    static func terminate(pid: pid_t, port: Int) -> String? {
        guard let path = path(pid), isSplashPath(path), let arguments = arguments(pid),
              arguments.contains("server.server") || arguments.contains(where: { $0.hasSuffix("launcher.py") }),
              self.port(in: arguments) == port else {
            return tr("Process \(pid) is no longer the Splash on port \(port)", "El proceso \(pid) ya no es el Splash del puerto \(port)")
        }
        return kill(pid, SIGTERM) == 0 ? nil : String(cString: strerror(errno))
    }
}
