import AppKit

/// Developer harness: renders the window to a PNG without showing a window,
/// playing a sound, or touching saved settings. Used to check layout at
/// different sizes and to produce the README images. The translucent backdrop
/// cannot be captured offscreen, so it is replaced by the plain window
/// background color.
///
///   FloatingTimer --snapshot out.png [--size 280x120] [--mode stopwatch|timer]
///                 [--duration 300] [--elapsed 83.4] [--paused] [--entry 130]
///                 [--controls] [--dark] [--chrome] [--scale 2]
///
/// --chrome draws the whole window (rounded corners, and the close/minimize
/// buttons when --controls is set) instead of only its content.
enum Snapshot {
    private static let cornerRadius: CGFloat = 14

    private static func bitmap(points: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((points.width * scale).rounded()),
            pixelsHigh: Int((points.height * scale).rounded()), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = points
        return rep
    }

    static func run(_ arguments: [String]) -> Never {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        func fail(_ message: String) -> Never {
            fputs(message + "\n", stderr)
            exit(1)
        }
        guard let path = value("--snapshot") else {
            fputs("--snapshot needs an output path\n", stderr)
            exit(2)
        }
        var size = NSSize(width: 280, height: 120)
        if let parts = value("--size")?.split(separator: "x").compactMap({ Double($0) }), parts.count == 2 {
            size = NSSize(width: parts[0], height: parts[1])
        }
        let elapsed = value("--elapsed").flatMap(Double.init) ?? 0
        let duration = value("--duration").flatMap(Double.init) ?? Limits.defaultDuration
        let scale = CGFloat(min(max(value("--scale").flatMap(Double.init) ?? 2, 1), 4))
        let mode: TimerMode = value("--mode") == "timer" ? .countdown : .stopwatch
        let showsControls = arguments.contains("--controls")
        let showsChrome = arguments.contains("--chrome")

        _ = NSApplication.shared
        var now: TimeInterval = 0
        let engine = TimerEngine(mode: mode, duration: duration, clock: { now })
        if elapsed > 0 {
            engine.toggle()
            now = elapsed
            engine.sync()
            if arguments.contains("--paused") { engine.toggle() }
        }
        for character in value("--entry") ?? "" {
            if let digit = Int(String(character)) { engine.typeDigit(digit) }
        }

        // The same window configuration the app uses.
        let appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)!
        let root = RootView(controlTarget: nil)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.appearance = appearance
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = root
        // Offscreen, an active backdrop renders as flat mid-gray. The inactive
        // state falls back to the material's solid color, which is far closer
        // to how the window looks on screen.
        root.state = .inactive
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton] {
            window.standardWindowButton(type)?.alphaValue = showsControls ? 1 : 0
        }

        let running = mode == .stopwatch ? engine.stopwatch.isRunning : engine.countdown.isRunning
        root.timeView.state = engine.display()
        root.timeView.pulseOn = true
        root.bar.update(mode: engine.mode, showsPause: running, startDescription: "Start")
        root.bar.alphaValue = showsControls ? 1 : 0
        root.layoutSubtreeIfNeeded()

        let target: NSView = showsChrome ? (root.superview ?? root) : root
        target.layoutSubtreeIfNeeded()
        let bounds = target.bounds
        guard let content = bitmap(points: bounds.size, scale: scale),
              let output = bitmap(points: bounds.size, scale: scale),
              let context = NSGraphicsContext(bitmapImageRep: output) else {
            fail("Could not create a bitmap")
        }
        target.cacheDisplay(in: bounds, to: content)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            let outline = showsChrome
                ? NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
                : NSBezierPath(rect: bounds)
            NSGraphicsContext.saveGraphicsState()
            outline.addClip()
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
            content.draw(in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            if showsChrome {
                // A hairline edge so the window reads against any page color.
                let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                        xRadius: cornerRadius - 0.5, yRadius: cornerRadius - 0.5)
                NSColor.separatorColor.setStroke()
                edge.lineWidth = 1
                edge.stroke()
            }
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let png = output.representation(using: .png, properties: [:]) else {
            fail("Could not encode the PNG")
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            fail("Could not write \(path): \(error.localizedDescription)")
        }
        print("Wrote \(path) (\(Int(bounds.width))x\(Int(bounds.height)) at \(Int(scale))x, \(engine.display().text))")
        exit(0)
    }
}
