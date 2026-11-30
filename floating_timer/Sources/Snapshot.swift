import AppKit

/// Developer harness: renders the window content to a PNG without showing a
/// window, playing a sound, or touching saved settings. Used to check layout
/// at different sizes. The translucent backdrop cannot be captured offscreen,
/// so it is replaced by the plain window background color.
///
///   FloatingTimer --snapshot out.png [--size 280x120] [--mode stopwatch|timer]
///                 [--duration 300] [--elapsed 83.4] [--paused] [--entry 130]
///                 [--controls] [--dark]
enum Snapshot {
    static func run(_ arguments: [String]) -> Never {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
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
        let mode: TimerMode = value("--mode") == "timer" ? .countdown : .stopwatch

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

        let appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)!
        let root = RootView(controlTarget: nil)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = root
        let running = mode == .stopwatch ? engine.stopwatch.isRunning : engine.countdown.isRunning
        root.timeView.state = engine.display()
        root.timeView.pulseOn = true
        root.bar.update(mode: engine.mode, showsPause: running, startDescription: "Start")
        root.bar.alphaValue = arguments.contains("--controls") ? 1 : 0
        root.layoutSubtreeIfNeeded()

        guard let content = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
            fputs("Could not create a bitmap\n", stderr)
            exit(1)
        }
        root.cacheDisplay(in: root.bounds, to: content)

        let image = NSImage(size: root.bounds.size)
        image.lockFocus()
        appearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            root.bounds.fill()
        }
        content.draw(in: root.bounds)
        image.unlockFocus()

        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            fputs("Could not encode the PNG\n", stderr)
            exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            fputs("Could not write \(path): \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        print("Wrote \(path) (\(Int(size.width))x\(Int(size.height)), \(engine.display().text))")
        exit(0)
    }
}
