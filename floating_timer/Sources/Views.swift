import AppKit
import CoreText

/// Draws the time as large as the view allows, centered on the digits' cap
/// height so the numerals sit in the optical middle at any window size.
final class TimeDisplayView: NSView {
    var state = DisplayState(main: "00:00", fraction: "", style: .idle) {
        didSet { if state != oldValue { needsDisplay = true } }
    }

    /// Alternates while the alarm rings to flash the digits.
    var pulseOn = false {
        didSet { if pulseOn != oldValue && state.style == .finished { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Time")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { true }
    override var isOpaque: Bool { false }
    override func accessibilityValue() -> Any? { state.text }

    private var textColor: NSColor {
        switch state.style {
        case .idle, .running: return .labelColor
        case .paused: return .secondaryLabelColor
        case .entry: return .controlAccentColor
        case .finished: return pulseOn ? .systemRed : .labelColor
        }
    }

    private func mainFont(_ size: CGFloat) -> NSFont {
        .monospacedDigitSystemFont(ofSize: size, weight: .medium)
    }

    private func makeLine(size: CGFloat) -> CTLine {
        let color = textColor
        let text = NSMutableAttributedString(string: state.main, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): mainFont(size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ])
        if !state.fraction.isEmpty {
            text.append(NSAttributedString(string: state.fraction, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String):
                    NSFont.monospacedDigitSystemFont(ofSize: size * 0.55, weight: .regular),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                    color.withAlphaComponent(0.65).cgColor,
            ]))
        }
        return CTLineCreateWithAttributedString(text)
    }

    private func width(of line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let area = bounds.insetBy(dx: max(10, bounds.width * 0.07), dy: max(8, bounds.height * 0.17))
        guard area.width > 4, area.height > 4 else { return }

        // Measure at a reference size, scale to fit, then correct once: the
        // system font's spacing is not perfectly linear across sizes.
        let reference: CGFloat = 100
        let probeWidth = max(1, width(of: makeLine(size: reference)))
        let probeHeight = max(1, mainFont(reference).capHeight)
        var size = reference * min(area.width / probeWidth, area.height / probeHeight)
        let fittedWidth = width(of: makeLine(size: size))
        if fittedWidth > area.width { size *= area.width / fittedWidth }
        size = max(6, size)

        let line = makeLine(size: size)
        let origin = CGPoint(x: area.midX - width(of: line) / 2,
                             y: area.midY - mainFont(size).capHeight / 2)
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
    }
}

/// The small strip of buttons that fades in while the pointer is over the window.
final class ControlBar: NSView {
    let modeControl: NSSegmentedControl
    let startButton: NSButton
    let resetButton: NSButton
    private var showsPause = false

    private static func symbol(_ name: String, _ description: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage()
        return image.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) ?? image
    }

    private static func button(_ symbolName: String, _ description: String,
                               target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(image: symbol(symbolName, description), target: target, action: action)
        button.isBordered = false
        button.refusesFirstResponder = true
        button.contentTintColor = .labelColor
        button.toolTip = description
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
        return button
    }

    init(target: AnyObject?) {
        modeControl = NSSegmentedControl(
            images: [ControlBar.symbol("stopwatch", "Stopwatch"), ControlBar.symbol("timer", "Timer")],
            trackingMode: .selectOne, target: target,
            action: #selector(AppDelegate.modeControlChanged(_:)))
        modeControl.controlSize = .small
        modeControl.refusesFirstResponder = true
        modeControl.setToolTip("Stopwatch (M switches)", forSegment: 0)
        modeControl.setToolTip("Timer (M switches)", forSegment: 1)
        startButton = ControlBar.button("play.fill", "Start (Space)", target: target,
                                        action: #selector(AppDelegate.toggleStartPause(_:)))
        resetButton = ControlBar.button("arrow.counterclockwise", "Reset (R)", target: target,
                                        action: #selector(AppDelegate.resetTimer(_:)))
        super.init(frame: .zero)
        wantsLayer = true

        let stack = NSStackView(views: [modeControl, startButton, resetButton])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 9
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    func update(mode: TimerMode, showsPause: Bool, startDescription: String) {
        let segment = mode == .stopwatch ? 0 : 1
        if modeControl.selectedSegment != segment { modeControl.selectedSegment = segment }
        if showsPause != self.showsPause || startButton.toolTip != startDescription {
            self.showsPause = showsPause
            startButton.image = ControlBar.symbol(showsPause ? "pause.fill" : "play.fill", startDescription)
            startButton.toolTip = startDescription
        }
    }
}

/// Window content: a translucent backdrop holding the time and the control
/// bar. It is the first responder, so it also receives the keyboard.
final class RootView: NSVisualEffectView {
    let timeView = TimeDisplayView()
    let bar: ControlBar

    /// Returns true when the key was handled.
    var keyHandler: ((NSEvent) -> Bool)?
    var hoverHandler: ((Bool) -> Void)?

    init(controlTarget: AnyObject?) {
        bar = ControlBar(target: controlTarget)
        super.init(frame: NSRect(x: 0, y: 0, width: 280, height: 120))
        material = .popover
        blendingMode = .behindWindow
        state = .active

        timeView.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.alphaValue = 0
        addSubview(timeView)
        addSubview(bar)
        NSLayoutConstraint.activate([
            timeView.leadingAnchor.constraint(equalTo: leadingAnchor),
            timeView.trailingAnchor.constraint(equalTo: trailingAnchor),
            timeView.topAnchor.constraint(equalTo: topAnchor),
            timeView.bottomAnchor.constraint(equalTo: bottomAnchor),
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) != true { super.keyDown(with: event) }
    }

    override func mouseEntered(with event: NSEvent) { hoverHandler?(true) }
    override func mouseExited(with event: NSEvent) { hoverHandler?(false) }

    /// The bar is dropped when the window is too small to hold it; the
    /// keyboard and the right-click menu still work at any size.
    override func layout() {
        super.layout()
        let size = bar.fittingSize
        let tooSmall = bounds.width < size.width + 16 || bounds.height < size.height + 36
        if bar.isHidden != tooSmall { bar.isHidden = tooSmall }
    }
}
