import AppKit

/// The app's icon: a drop with a bold S inside, drawn here (no image assets).
enum Icon {
    /// The drop's outline, in a unit square (0...1, y up): a point at the top, a round bulb below.
    static func drop(in rect: NSRect) -> NSBezierPath {
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        let path = NSBezierPath()
        path.move(to: p(0.5, 1.0))
        path.curve(to: p(0.86, 0.38), controlPoint1: p(0.62, 0.80), controlPoint2: p(0.86, 0.60))
        path.curve(to: p(0.5, 0.0), controlPoint1: p(0.86, 0.17), controlPoint2: p(0.70, 0.0))
        path.curve(to: p(0.14, 0.38), controlPoint1: p(0.30, 0.0), controlPoint2: p(0.14, 0.17))
        path.curve(to: p(0.5, 1.0), controlPoint1: p(0.14, 0.60), controlPoint2: p(0.38, 0.80))
        path.close()
        return path
    }

    /// A bold S centred on the drop's bulb.
    static func drawS(in rect: NSRect, color: NSColor, operation: NSCompositingOperation = .sourceOver) {
        let font = NSFont.systemFont(ofSize: rect.height * 0.56, weight: .black)
        let text = NSAttributedString(string: "S", attributes: [.font: font, .foregroundColor: color])
        let size = text.size()
        // Optical centre of the bulb, a bit below the drop's middle; cap height, not line height, centres the glyph
        let centre = NSPoint(x: rect.midX, y: rect.minY + rect.height * 0.37)
        let origin = NSPoint(x: centre.x - size.width / 2,
                             y: centre.y - font.capHeight / 2 + font.descender)
        NSGraphicsContext.current?.compositingOperation = operation
        text.draw(at: origin)
        NSGraphicsContext.current?.compositingOperation = .sourceOver
    }

    /// Menu bar template image: a filled drop with the S cut out while a Splash runs, an outlined one otherwise.
    static func menuBar(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 18), flipped: false) { bounds in
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = drop(in: rect)
            NSColor.black.set()
            if filled {
                path.fill()
                drawS(in: rect, color: .black, operation: .destinationOut)
            } else {
                path.lineWidth = 1.3
                path.stroke()
                drawS(in: rect, color: .black)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The bundle's icon at `side` points: a blue drop with a white S on a light squircle.
    static func app(side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            let inset = bounds.width * 0.1
            let tile = bounds.insetBy(dx: inset, dy: inset)
            let squircle = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
            NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(calibratedRed: 0.86, green: 0.91, blue: 0.97, alpha: 1))?
                .draw(in: squircle, angle: -90)
            let dropRect = tile.insetBy(dx: tile.width * 0.2, dy: tile.height * 0.12)
            let path = drop(in: dropRect)
            NSGradient(starting: NSColor(calibratedRed: 0.27, green: 0.62, blue: 1.0, alpha: 1),
                       ending: NSColor(calibratedRed: 0.05, green: 0.33, blue: 0.85, alpha: 1))?.draw(in: path, angle: -90)
            drawS(in: dropRect, color: .white)
            return true
        }
    }

    /// `SplashMenuBar --render-icons DIR`: the menu bar images and an AppIcon.iconset, as PNG files.
    static func render(to directory: String) -> Int32 {
        let folder = URL(fileURLWithPath: directory)
        let iconset = folder.appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        func write(_ image: NSImage, pixels: Int, to url: URL) {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels * Int(image.size.height) / Int(image.size.width),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = image.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(origin: .zero, size: image.size))
            NSGraphicsContext.restoreGraphicsState()
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        for side in [16, 32, 128, 256, 512] {
            write(app(side: CGFloat(side)), pixels: side, to: iconset.appendingPathComponent("icon_\(side)x\(side).png"))
            write(app(side: CGFloat(side)), pixels: side * 2, to: iconset.appendingPathComponent("icon_\(side)x\(side)@2x.png"))
        }
        write(menuBar(filled: true), pixels: 64, to: folder.appendingPathComponent("menubar-filled.png"))
        write(menuBar(filled: false), pixels: 64, to: folder.appendingPathComponent("menubar-outline.png"))
        print("Icons in \(directory)")
        return 0
    }
}
