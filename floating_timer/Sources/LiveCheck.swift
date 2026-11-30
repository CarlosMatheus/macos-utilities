import AppKit

/// Developer harness: `FloatingTimer --live-check` opens the real window with
/// throwaway settings and a silent alarm, feeds it synthesized key presses and
/// button clicks through AppKit's normal event dispatch, and verifies the
/// result. It shows a window for about five seconds, then exits 0 or 1.
/// The clipboard is used by one check and put back afterwards.
enum LiveCheck {
    private static let suite = "local.macos-utilities.floating-timer.live-check"
    private static var failures = 0

    private static func clipboardContents() -> [NSPasteboardItem] {
        (NSPasteboard.general.pasteboardItems ?? []).map { original in
            let copy = NSPasteboardItem()
            for type in original.types {
                if let data = original.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    static func makeDelegate() -> AppDelegate {
        UserDefaults().removePersistentDomain(forName: suite)
        let settings = Settings(defaults: UserDefaults(suiteName: suite)!)
        settings.soundName = ""
        let delegate = AppDelegate(settings: settings, remembersWindowFrame: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { run(delegate) }
        return delegate
    }

    private static func check(_ condition: Bool, _ name: String) {
        if condition {
            print("PASS \(name)")
        } else {
            failures += 1
            fputs("FAIL \(name)\n", stderr)
        }
    }

    private static func press(_ delegate: AppDelegate, _ characters: String, code: UInt16,
                              _ modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: delegate.window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code) else { continue }
            NSApp.sendEvent(event)
        }
    }

    private static func finish() -> Never {
        UserDefaults().removePersistentDomain(forName: suite)
        print(failures == 0 ? "Live check passed" : "Live check failed: \(failures)")
        exit(failures == 0 ? 0 : 1)
    }

    private static func run(_ delegate: AppDelegate) {
        let engine = delegate.engine!
        let window = delegate.window!
        let root = delegate.rootView!
        let arrow = { (code: Int) in String(Character(UnicodeScalar(UInt16(code))!)) }

        check(window.isVisible, "window is on screen")
        check(window.level == .floating, "window floats above normal windows")
        check(window.firstResponder === root, "content view owns the keyboard")
        check(engine.mode == .stopwatch, "fresh settings start on the stopwatch")
        check(root.timeView.state.text == "00:00.0", "stopwatch shows zero")

        // Each key must act exactly once, whether AppKit routes it to the view
        // or to the menu item that advertises the same key.
        press(delegate, " ", code: 49)
        check(engine.stopwatch.isRunning, "Space starts the stopwatch once")
        press(delegate, " ", code: 49)
        check(!engine.stopwatch.isRunning && !engine.stopwatch.isZero, "Space pauses it")
        check(root.timeView.state.style == .paused, "display shows the paused style")
        press(delegate, "r", code: 15)
        check(engine.stopwatch.isZero, "R resets")

        press(delegate, "m", code: 46)
        check(engine.mode == .countdown, "M switches to the timer")
        check(root.bar.modeControl.selectedSegment == 1, "mode control follows")
        check(delegate.settings.mode == .countdown, "mode is saved")
        press(delegate, "\t", code: 48)
        check(engine.mode == .stopwatch, "Tab switches back")
        press(delegate, "2", code: 19, .command)
        check(engine.mode == .countdown, "Command-2 menu shortcut shows the timer")
        press(delegate, "1", code: 18, .command)
        check(engine.mode == .stopwatch, "Command-1 menu shortcut shows the stopwatch")
        press(delegate, "5", code: 23)
        check(!engine.isEnteringDuration, "digits are ignored on the stopwatch")
        press(delegate, "2", code: 19, .command)

        press(delegate, "9", code: 25)
        press(delegate, "0", code: 29)
        check(root.timeView.state.text == "00:90" && root.timeView.state.style == .entry,
              "typed digits appear as an entry")
        press(delegate, "\u{7F}", code: 51)
        check(root.timeView.state.text == "00:09", "Delete removes a digit")
        press(delegate, "\u{1B}", code: 53)
        check(!engine.isEnteringDuration && engine.countdown.duration == 300, "Escape cancels typing")

        press(delegate, "3", code: 20)
        press(delegate, "\r", code: 36)
        check(engine.countdown.duration == 3 && engine.countdown.isIdle, "Return sets the duration")
        check(delegate.settings.timerDuration == 3, "duration is saved")
        press(delegate, arrow(NSUpArrowFunctionKey), code: 126, [.function, .numericPad])
        check(engine.countdown.duration == 63, "Up adds a minute once")
        press(delegate, arrow(NSRightArrowFunctionKey), code: 124, [.function, .numericPad])
        check(engine.countdown.duration == 73, "Right adds ten seconds once")
        press(delegate, arrow(NSLeftArrowFunctionKey), code: 123, [.function, .numericPad])
        press(delegate, arrow(NSDownArrowFunctionKey), code: 125, [.function, .numericPad])
        check(engine.countdown.duration == 3, "Left and Down take them back")
        press(delegate, arrow(NSDownArrowFunctionKey), code: 125, [.function, .numericPad])
        check(engine.countdown.duration == 3, "Down cannot reach zero")

        root.bar.resetButton.performClick(nil)
        root.bar.startButton.performClick(nil)
        check(engine.countdown.isRunning, "the play button starts the timer")
        root.bar.startButton.performClick(nil)
        check(engine.countdown.isPaused, "the same button pauses it")
        root.bar.resetButton.performClick(nil)
        check(engine.countdown.isIdle, "the reset button resets")

        press(delegate, "t", code: 17, [.command, .option])
        check(window.level == .normal && !delegate.settings.floatsOnTop, "Float on Top turns off")
        press(delegate, "t", code: 17, [.command, .option])
        check(window.level == .floating && delegate.settings.floatsOnTop, "and back on")

        window.setContentSize(NSSize(width: 120, height: 54))
        root.layoutSubtreeIfNeeded()
        check(root.bar.isHidden, "controls drop out of a tiny window")
        window.setContentSize(NSSize(width: 320, height: 140))
        root.layoutSubtreeIfNeeded()
        check(!root.bar.isHidden, "and return when it grows")

        let savedClipboard = clipboardContents()
        press(delegate, "c", code: 8, .command)
        check(NSPasteboard.general.string(forType: .string) == "00:03", "Command-C copies the time")
        NSPasteboard.general.clearContents()
        if !savedClipboard.isEmpty { NSPasteboard.general.writeObjects(savedClipboard) }

        // A real three-second countdown, driven by the real clock and ticker.
        press(delegate, " ", code: 49)
        check(engine.countdown.isRunning, "Space starts the timer")
        press(delegate, "1", code: 18, .command)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            check(engine.stopwatch.isZero && engine.countdown.isRunning,
                  "the timer keeps running behind the stopwatch")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.4) {
            check(engine.isAlarmActive, "the alarm fires on time")
            check(engine.mode == .countdown, "the timer comes forward")
            check(root.timeView.state.text == "00:00" && root.timeView.state.style == .finished,
                  "display shows the finished alarm")
            press(delegate, "\u{1B}", code: 53)
            check(!engine.isAlarmActive && engine.countdown.isIdle, "Escape dismisses the alarm")
            check(root.timeView.state.text == "00:03", "the timer is ready to run again")
            finish()
        }
    }
}
