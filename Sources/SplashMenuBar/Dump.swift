import AppKit
import SwiftUI

/// `SplashMenuBar --dump [seconds]`: prints what the panel shows, once a second, to check it from a terminal.
enum Dump {
    static func run(seconds: Int) {
        Task { @MainActor in
            let monitor = Monitor()
            for _ in 0..<max(seconds, 1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
                print("[\(time)] menu bar: \(monitor.menuBarText ?? "-") · \(SystemMemory.summary())")
                for i in monitor.instances {
                    print("  :\(i.port) pid \(i.pid) \(i.origin) ready=\(i.ready) phase=\(i.phase ?? "-") model=\(i.model ?? "-")")
                    print("    GPU \(i.gpuBytes.map(bytes) ?? "-") / \(i.gpuLimitBytes.map(bytes) ?? "-") released=\(i.weightsReleased) · memory \(bytes(i.footprintBytes)) · context \(i.contextUsed.map { format(tokens: $0) } ?? "-")/\(i.contextTokens.map { format(tokens: $0) } ?? "-")\(i.contextIsLast ? " (last)" : "")")
                    print("    lifetime: decode \(i.lifetimeDecode.map { String(format: "%.1f", $0) } ?? "-") prefill \(i.lifetimePrefill.map { String(format: "%.0f", $0) } ?? "-") tok/s")
                    for r in i.requests {
                        print("    req \(r.id) \(r.phase) prompt \(r.promptProcessed)/\(r.promptTokens) (\(String(format: "%.1f", r.prefillFraction * 100))%, est \(String(format: "%.1f", r.estimatedFraction * 100))% at \(r.prefillRate.map { String(format: "%.0f", $0) } ?? "-") tok/s) gen \(r.generatedTokens) tok/s \(r.tokensPerSecond.map { String(format: "%.1f", $0) } ?? "-")")
                    }
                    if let last = i.lastGeneration { print("    last: \(last.tokens) tokens \(String(format: "%.1f", last.perSecond)) tok/s") }
                }
                fflush(stdout)
            }
            exit(0)
        }
        RunLoop.main.run()
    }
}

/// `SplashMenuBar --snapshot FILE.png [seconds]`: renders the panel to an image after watching for some seconds.
enum Snapshot {
    static func run(path: String, seconds: Int) {
        Task { @MainActor in
            let monitor = Monitor()
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 2)) * 1_000_000_000)
            let renderer = ImageRenderer(content: PanelView(monitor: monitor, fitsWindow: false).background(Color(nsColor: .windowBackgroundColor)))
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                print("menu bar: \(monitor.menuBarText ?? "-") · saved \(path)")
            }
            exit(0)
        }
        RunLoop.main.run()
    }
}

/// `SplashMenuBar --stop PORT`: what the panel's "Detener Splash" does, then waits up to 30 s for it to exit.
enum Stop {
    static func run(port: Int) {
        Task { @MainActor in
            let monitor = Monitor()
            await monitor.refresh()
            guard let instance = monitor.instances.first(where: { $0.port == port }) else {
                print("No Splash on port \(port)"); exit(1)
            }
            print("SIGTERM to pid \(instance.pid) (\(instance.model ?? "?"), port \(port))")
            monitor.stop(instance)
            if let message = monitor.message { print(message); exit(1) }
            for second in 1...30 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await monitor.refresh()
                if !monitor.instances.contains(where: { $0.port == port }) {
                    print("Stopped after \(second) s"); exit(0)
                }
            }
            print("Still running after 30 s"); exit(1)
        }
        RunLoop.main.run()
    }
}

/// `SplashMenuBar --name PORT "Name"`: what renaming a server in the panel does (an empty name removes it). The
/// server need not be running: the name is kept for that port.
enum NameCommand {
    static func run(port: Int, name: String) {
        Task { @MainActor in
            let monitor = Monitor()
            await monitor.refresh()
            let parentCommand = monitor.instances.first { $0.port == port }?.parentCommand ?? ""
            do {
                try Names().setName(name, port: port, parentCommand: parentCommand)
                print(name.isEmpty ? "Name of port \(port) removed" : "Port \(port): \(name)")
                print("Saved in \(Names.url.path)")
                exit(0)
            } catch {
                print("Error: \(error.localizedDescription)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }
}
