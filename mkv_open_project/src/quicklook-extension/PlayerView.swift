//
//  PlayerView.swift
//  Layer-hosting video view with a minimal transport bar (play/pause, scrubber,
//  time labels). The sample-buffer pipeline has no free system chrome, so this
//  provides the QuickTime-like basics.
//

import AppKit
import AVFoundation

/// NSSlider with deterministic gesture bounds. AppKit runs the whole tracking
/// loop inside mouseDown(), and actions fired during tracking can carry
/// .periodic events — so gesture state must NOT be inferred from
/// NSApp.currentEvent. onBegan/onEnded bracket every mouse gesture exactly once.
final class ScrubSlider: NSSlider {
    var onBegan: (() -> Void)?
    var onEnded: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onBegan?()
        super.mouseDown(with: event)  // blocks until mouse-up
        onEnded?()
    }
}

final class PlayerContainerView: NSView {

    private let engine: PlayerEngine
    private let controlsBar = NSVisualEffectView()
    private let playButton = NSButton()
    private let elapsedLabel = NSTextField(labelWithString: "0:00")
    private let remainingLabel = NSTextField(labelWithString: "0:00")
    private let slider = ScrubSlider()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let audioNote = NSTextField(labelWithString: "")
    private var uiTimer: Timer?
    private var ended = false
    private var scrubbing = false
    private var scrubPreviewPending: DispatchWorkItem?
    private var lastScrubPreviewAt = Date.distantPast

    private static let barHeight: CGFloat = 44

    init(engine: PlayerEngine, frame: NSRect) {
        self.engine = engine
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0, alpha: 1)

        engine.displayLayer.frame = bounds
        layer?.addSublayer(engine.displayLayer)

        setupControls()
        setupErrorOverlay()

        if engine.audioUnavailableReason != nil {
            audioNote.stringValue = "🔇 no audio"
            audioNote.toolTip = engine.audioUnavailableReason
            audioNote.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            audioNote.textColor = .white
            audioNote.backgroundColor = NSColor(calibratedWhite: 0, alpha: 0.55)
            audioNote.drawsBackground = true
            addSubview(audioNote)
        }

        engine.onEnded = { [weak self] in self?.showEnded() }
        engine.onVideoError = { [weak self] msg in self?.showError("Can't decode this video.\n\(msg)") }

        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(uiTimer!, forMode: .common)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    deinit { uiTimer?.invalidate() }

    override func removeFromSuperview() {
        uiTimer?.invalidate()
        uiTimer = nil
        super.removeFromSuperview()
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        engine.displayLayer.frame = bounds
        CATransaction.commit()

        let h = PlayerContainerView.barHeight
        controlsBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)

        let pad: CGFloat = 10
        playButton.frame = NSRect(x: pad, y: (h - 28) / 2, width: 28, height: 28)
        let labelWidth: CGFloat = 62
        elapsedLabel.frame = NSRect(x: playButton.frame.maxX + 6, y: (h - 16) / 2,
                                    width: labelWidth, height: 16)
        remainingLabel.frame = NSRect(x: bounds.width - pad - labelWidth, y: (h - 16) / 2,
                                      width: labelWidth, height: 16)
        let sliderX = elapsedLabel.frame.maxX + 8
        slider.frame = NSRect(x: sliderX, y: (h - 20) / 2,
                              width: max(remainingLabel.frame.minX - 8 - sliderX, 40), height: 20)

        errorLabel.frame = bounds.insetBy(dx: 40, dy: 40)
        if audioNote.superview != nil {
            audioNote.sizeToFit()
            audioNote.frame.origin = NSPoint(x: bounds.width - audioNote.frame.width - 12,
                                             y: bounds.height - audioNote.frame.height - 12)
        }
    }

    private func setupControls() {
        controlsBar.material = .hudWindow
        controlsBar.blendingMode = .withinWindow
        controlsBar.state = .active
        controlsBar.autoresizingMask = [.width]
        addSubview(controlsBar)

        playButton.bezelStyle = .regularSquare
        playButton.isBordered = false
        playButton.imageScaling = .scaleProportionallyUpOrDown
        playButton.image = symbol("pause.fill", "Pause")
        playButton.target = self
        playButton.action = #selector(togglePlay)
        controlsBar.addSubview(playButton)

        for label in [elapsedLabel, remainingLabel] {
            label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = label === elapsedLabel ? .left : .right
            controlsBar.addSubview(label)
        }

        slider.minValue = 0
        slider.maxValue = max(engine.durationSeconds, 0.1)
        slider.doubleValue = 0
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(sliderMoved)
        slider.onBegan = { [weak self] in
            guard let self else { return }
            self.ended = false
            self.scrubbing = true
            self.engine.beginScrub()
        }
        slider.onEnded = { [weak self] in
            guard let self else { return }
            self.scrubPreviewPending?.cancel()
            self.scrubbing = false
            self.engine.endScrub(at: self.slider.doubleValue)
        }
        controlsBar.addSubview(slider)
    }

    private func setupErrorOverlay() {
        errorLabel.isHidden = true
        errorLabel.alignment = .center
        errorLabel.textColor = .white
        errorLabel.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        addSubview(errorLabel)
    }

    private func symbol(_ name: String, _ description: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: description)
        return img?.withSymbolConfiguration(.init(pointSize: 16, weight: .semibold))
    }

    // MARK: Actions

    @objc private func togglePlay() {
        if ended {
            ended = false
            engine.seek(to: 0, andPlay: true)
        } else {
            engine.togglePlayPause()
        }
        refresh()
    }

    @objc private func sliderMoved() {
        ended = false
        let target = slider.doubleValue
        elapsedLabel.stringValue = Self.format(target)
        let dur = engine.durationSeconds
        if dur > 0 { remainingLabel.stringValue = "-" + Self.format(max(dur - target, 0)) }

        if scrubbing {
            // Mid-gesture: cheap keyframe preview; the exact seek happens once,
            // in onEnded.
            firePreview(target, force: false)
        } else {
            // Non-mouse change (keyboard arrows, accessibility).
            engine.seek(to: target)
        }
    }

    /// At most ~12 keyframe previews per second, always honoring the latest.
    private func firePreview(_ target: Double, force: Bool) {
        scrubPreviewPending?.cancel()
        if force || Date().timeIntervalSince(lastScrubPreviewAt) > 0.08 {
            lastScrubPreviewAt = Date()
            engine.scrubPreview(to: target)
        } else {
            let work = DispatchWorkItem { [weak self] in
                self?.lastScrubPreviewAt = Date()
                self?.engine.scrubPreview(to: target)
            }
            scrubPreviewPending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y > PlayerContainerView.barHeight {
            togglePlay()
        } else {
            super.mouseDown(with: event)
        }
    }

    // MARK: State

    private func refresh() {
        guard !ended else { return }
        let dur = engine.durationSeconds
        let now = min(engine.currentSeconds, dur > 0 ? dur : engine.currentSeconds)
        if !scrubbing {
            if dur > 0 { slider.maxValue = dur }
            slider.doubleValue = now
            elapsedLabel.stringValue = Self.format(now)
            remainingLabel.stringValue = dur > 0 ? "-" + Self.format(max(dur - now, 0)) : "--:--"
        }
        playButton.image = engine.isPlaying ? symbol("pause.fill", "Pause") : symbol("play.fill", "Play")
    }

    private func showEnded() {
        ended = true
        playButton.image = symbol("arrow.counterclockwise", "Replay")
        let dur = engine.durationSeconds
        slider.doubleValue = slider.maxValue
        elapsedLabel.stringValue = Self.format(dur)
        remainingLabel.stringValue = "-0:00"
    }

    private func showError(_ msg: String) {
        errorLabel.stringValue = msg
        errorLabel.isHidden = false
        controlsBar.isHidden = true
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds.rounded())
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
