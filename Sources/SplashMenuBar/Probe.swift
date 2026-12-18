import AppKit

/// With SPLASH_MENUBAR_PROBE=1, opens the panel by clicking the app's own status item and prints the panel window's
/// frame next to its content's fitting size, to check the window fits the panel (debugging only). With
/// SPLASH_MENUBAR_CAPTURE=FILE.png it also saves the open panel as drawn, controls included, after
/// SPLASH_MENUBAR_CAPTURE_AFTER seconds (default 3), and exits; SPLASH_MENUBAR_APPEARANCE=light|dark picks the
/// appearance.
enum Probe {
    static func schedule() {
        guard ProcessInfo.processInfo.environment["SPLASH_MENUBAR_PROBE"] == "1" else { return }
        // SPLASH_MENUBAR_APPEARANCE=light|dark draws the panel in that appearance, whatever the Mac's
        switch ProcessInfo.processInfo.environment["SPLASH_MENUBAR_APPEARANCE"] {
        case "light": DispatchQueue.main.async { NSApp.appearance = NSAppearance(named: .aqua) }
        case "dark": DispatchQueue.main.async { NSApp.appearance = NSAppearance(named: .darkAqua) }
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let button = statusButton() else { print("probe: no status item"); exit(1) }
            button.performClick(nil)
            let environment = ProcessInfo.processInfo.environment
            if let path = environment["SPLASH_MENUBAR_CAPTURE"] {
                let after = Double(environment["SPLASH_MENUBAR_CAPTURE_AFTER"] ?? "") ?? 3
                DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                    if capture(to: path) { exit(0) }
                    // The panel closes when the app stops being active: open it again once
                    button.performClick(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(capture(to: path) ? 0 : 1) }
                }
                return
            }
            for delay in [1.0, 4.0, 8.0, 12.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { report(button) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12.5) { exit(0) }
        }
    }

    private static func statusButton() -> NSStatusBarButton? {
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBarWindow") {
            if let button = find(NSStatusBarButton.self, in: window.contentView) { return button }
        }
        return nil
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for subview in view.subviews { if let match = find(type, in: subview) { return match } }
        return nil
    }

    /// Draws the panel window's views into a PNG at the screen's scale.
    private static func capture(to path: String) -> Bool {
        guard let window = NSApp.windows.first(where: {
            $0.isVisible && !String(describing: type(of: $0)).contains("StatusBarWindow")
        }), let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("probe: no panel"); return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        // Rounded corners, as the panel has on screen
        let rounded = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rounded)
        let rect = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        let radius = 10 * CGFloat(rep.pixelsWide) / view.bounds.width
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        rep.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rounded.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return false }
        let speeds = MainActor.assumeIsolated { Monitor.current?.instances.compactMap { $0.generating?.tokensPerSecond } ?? [] }
        print("probe: panel saved in \(path) (\(rep.pixelsWide)×\(rep.pixelsHigh))"
              + speeds.map { String(format: " · generating %.1f tok/s", $0) }.joined())
        return true
    }

    private static func report(_ button: NSStatusBarButton) {
        let item = button.window?.frame ?? .zero
        for window in NSApp.windows where window.isVisible && !String(describing: type(of: window)).contains("StatusBarWindow") {
            let fitting = window.contentView?.fittingSize ?? .zero
            print("probe: \(type(of: window)) frame \(window.frame) · content fitting \(fitting) · status item \(item) · gap below menu bar \(item.minY - window.frame.maxY)")
        }
    }
}
