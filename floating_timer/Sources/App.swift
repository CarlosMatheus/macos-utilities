import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private static let frameName = "FloatingTimerWindow"
    private static let presetMinutes = [1, 2, 3, 5, 10, 15, 20, 25, 30, 45, 60, 90]

    let settings: Settings
    private let remembersWindowFrame: Bool
    private let alarm = AlarmPlayer()
    private(set) var engine: TimerEngine!
    private(set) var window: NSWindow!
    private(set) var rootView: RootView!
    private var ticker: Timer?
    private var tickerInterval: TimeInterval?
    private var activity: NSObjectProtocol?

    /// The live check passes throwaway settings and skips the saved window
    /// frame, so it never disturbs the real app's preferences.
    init(settings: Settings = Settings(), remembersWindowFrame: Bool = true) {
        self.settings = settings
        self.remembersWindowFrame = remembersWindowFrame
    }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = TimerEngine(mode: settings.mode, duration: settings.timerDuration)
        engine.onFinish = { [weak self] in self?.alarmFired() }

        NSApp.mainMenu = buildMainMenu()
        buildWindow()
        refresh()

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let pointer = rootView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setControlsVisible(rootView.bounds.contains(pointer), animated: false)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        alarm.stop()
        ticker?.invalidate()
    }

    private func buildWindow() {
        rootView = RootView(controlTarget: self)
        rootView.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        rootView.hoverHandler = { [weak self] inside in self?.setControlsVisible(inside, animated: true) }
        rootView.menu = buildTimerMenu(title: "Timer", forContext: true)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 120),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Floating Timer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.hidesOnDeactivate = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 120, height: 54)
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = rootView
        applyFloating()

        let restored = remembersWindowFrame && window.setFrameUsingName(AppDelegate.frameName)
        if !restored, let screen = NSScreen.main {
            // First launch: top-right corner of the main screen.
            let visible = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: visible.maxX - window.frame.width - 24,
                                                y: visible.maxY - 24))
        }
        if remembersWindowFrame { window.setFrameAutosaveName(AppDelegate.frameName) }
        window.makeFirstResponder(rootView)
    }

    private func applyFloating() {
        let floats = settings.floatsOnTop
        window.level = floats ? .floating : .normal
        window.collectionBehavior = floats ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenAuxiliary]
    }

    /// Buttons and the close/minimize controls appear only under the pointer.
    private func setControlsVisible(_ visible: Bool, animated: Bool) {
        let alpha: CGFloat = visible ? 1 : 0
        let titleButtons = [NSWindow.ButtonType.closeButton, .miniaturizeButton]
            .compactMap { window.standardWindowButton($0) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? 0.15 : 0
            rootView.bar.animator().alphaValue = alpha
            titleButtons.forEach { $0.animator().alphaValue = alpha }
        }
    }

    // MARK: State to screen

    /// Pushes the engine's state to the window. Cheap enough to call on every
    /// tick: each step is skipped when nothing changed.
    private func refresh() {
        let display = engine.display()
        rootView.timeView.state = display
        rootView.timeView.pulseOn = engine.isAlarmActive && Int(MonotonicClock.now() * 2) % 2 == 0
        rootView.bar.update(mode: engine.mode, showsPause: startActionPauses,
                            startDescription: startActionTitle + " (Space)")

        if settings.mode != engine.mode { settings.mode = engine.mode }
        if settings.timerDuration != engine.countdown.duration {
            settings.timerDuration = engine.countdown.duration
        }
        if !engine.isAlarmActive { alarm.stop() }

        updateTicker()
        updateActivity()
    }

    private func updateTicker() {
        let wanted = engine.tickInterval
        guard wanted != tickerInterval else { return }
        ticker?.invalidate()
        ticker = nil
        tickerInterval = wanted
        guard let wanted else { return }
        let timer = Timer(timeInterval: wanted, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.engine.sync()
            self.refresh()
        }
        timer.tolerance = wanted / 5
        // Common modes keep the display moving during menus and window resizing.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// Keeps App Nap from delaying the alarm while a countdown is running,
    /// for example when the window is minimized or the app is hidden.
    private func updateActivity() {
        if engine.countdown.isRunning {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "Countdown timer running")
            }
        } else if let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    private func alarmFired() {
        alarm.start(named: settings.soundName)
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        NSApp.requestUserAttention(.criticalRequest)
    }

    private var startActionPauses: Bool {
        guard !engine.isEnteringDuration else { return false }
        switch engine.mode {
        case .stopwatch: return engine.stopwatch.isRunning
        case .countdown: return engine.countdown.isRunning
        }
    }

    private var startActionTitle: String {
        if engine.isEnteringDuration { return "Start" }
        switch engine.mode {
        case .stopwatch:
            if engine.stopwatch.isRunning { return "Pause" }
            return engine.stopwatch.isZero ? "Start" : "Resume"
        case .countdown:
            switch engine.countdown.state {
            case .idle: return "Start"
            case .running: return "Pause"
            case .paused: return "Resume"
            case .finished: return "Dismiss Alarm"
            }
        }
    }

    // MARK: Keyboard

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return false }

        switch event.keyCode {
        case 49: engine.toggle()                                  // Space
        case 36, 76: engine.commitEntry()                         // Return, Enter
        case 51, 117: engine.deleteDigit()                        // Delete, Forward Delete
        case 53:                                                  // Escape
            if engine.isEnteringDuration { engine.cancelEntry() }
            else if engine.isAlarmActive { engine.toggle() }
        case 48: engine.switchMode()                              // Tab
        case 126: engine.adjust(by: 60)                           // Up
        case 125: engine.adjust(by: -60)                          // Down
        case 124: engine.adjust(by: 10)                           // Right
        case 123: engine.adjust(by: -10)                          // Left
        default:
            guard let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1 else {
                return false
            }
            if key == "r" { engine.reset() }
            else if key == "m" { engine.switchMode() }
            else if let digit = Int(key) { engine.typeDigit(digit) }
            else { return false }
        }
        refresh()
        return true
    }

    // MARK: Actions

    @objc func toggleStartPause(_ sender: Any?) { engine.toggle(); refresh() }
    @objc func resetTimer(_ sender: Any?) { engine.reset(); refresh() }
    @objc func switchMode(_ sender: Any?) { engine.switchMode(); refresh() }
    @objc func showStopwatch(_ sender: Any?) { engine.setMode(.stopwatch); refresh() }
    @objc func showTimer(_ sender: Any?) { engine.setMode(.countdown); refresh() }

    @objc func modeControlChanged(_ sender: NSSegmentedControl) {
        engine.setMode(sender.selectedSegment == 0 ? .stopwatch : .countdown)
        refresh()
    }

    @objc func choosePreset(_ sender: NSMenuItem) {
        engine.setDuration(TimeInterval(sender.tag))
        refresh()
    }

    @objc func addMinute(_ sender: Any?) { engine.adjust(by: 60); refresh() }
    @objc func subtractMinute(_ sender: Any?) { engine.adjust(by: -60); refresh() }
    @objc func addTenSeconds(_ sender: Any?) { engine.adjust(by: 10); refresh() }
    @objc func subtractTenSeconds(_ sender: Any?) { engine.adjust(by: -10); refresh() }

    @objc func chooseSound(_ sender: NSMenuItem) {
        let name = sender.representedObject as? String ?? ""
        settings.soundName = name
        alarm.preview(named: name)
    }

    @objc func toggleFloating(_ sender: Any?) {
        settings.floatsOnTop.toggle()
        applyFloating()
    }

    @objc func copyTime(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(engine.display().text, forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleStartPause(_:)):
            item.title = startActionTitle
        case #selector(showStopwatch(_:)):
            item.state = engine.mode == .stopwatch ? .on : .off
        case #selector(showTimer(_:)):
            item.state = engine.mode == .countdown ? .on : .off
        case #selector(choosePreset(_:)):
            item.state = engine.countdown.duration == TimeInterval(item.tag) ? .on : .off
        case #selector(addMinute(_:)), #selector(subtractMinute(_:)),
             #selector(addTenSeconds(_:)), #selector(subtractTenSeconds(_:)):
            return engine.mode == .countdown && !engine.isEnteringDuration
        case #selector(chooseSound(_:)):
            item.state = (item.representedObject as? String ?? "") == settings.soundName ? .on : .off
        case #selector(toggleFloating(_:)):
            item.state = settings.floatsOnTop ? .on : .off
        default:
            break
        }
        return true
    }

    // MARK: Menus

    private func item(_ title: String, _ action: Selector?, _ key: String = "",
                      _ modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private func arrowKey(_ code: Int) -> String {
        String(Character(UnicodeScalar(UInt16(code))!))
    }

    /// The same commands serve the menu bar and the window's right-click menu.
    private func buildTimerMenu(title: String, forContext: Bool) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.addItem(item("Start", #selector(toggleStartPause(_:)), " "))
        menu.addItem(item("Reset", #selector(resetTimer(_:)), "r"))
        menu.addItem(.separator())
        menu.addItem(item("Stopwatch", #selector(showStopwatch(_:)), "1", .command))
        menu.addItem(item("Timer", #selector(showTimer(_:)), "2", .command))
        menu.addItem(item("Switch Mode", #selector(switchMode(_:)), "m"))
        menu.addItem(.separator())

        let presets = NSMenu(title: "Set Timer")
        for minutes in AppDelegate.presetMinutes {
            let preset = item(minutes == 1 ? "1 Minute" : "\(minutes) Minutes", #selector(choosePreset(_:)))
            preset.tag = minutes * 60
            presets.addItem(preset)
        }
        presets.addItem(.separator())
        let hint = NSMenuItem(title: "Or type digits, then Space to start", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        presets.addItem(hint)
        let presetsItem = NSMenuItem(title: "Set Timer", action: nil, keyEquivalent: "")
        presetsItem.submenu = presets
        menu.addItem(presetsItem)

        menu.addItem(item("Add 1 Minute", #selector(addMinute(_:)), arrowKey(NSUpArrowFunctionKey)))
        menu.addItem(item("Remove 1 Minute", #selector(subtractMinute(_:)), arrowKey(NSDownArrowFunctionKey)))
        menu.addItem(item("Add 10 Seconds", #selector(addTenSeconds(_:)), arrowKey(NSRightArrowFunctionKey)))
        menu.addItem(item("Remove 10 Seconds", #selector(subtractTenSeconds(_:)), arrowKey(NSLeftArrowFunctionKey)))
        menu.addItem(.separator())

        let sounds = NSMenu(title: "Alarm Sound")
        let silent = item("None", #selector(chooseSound(_:)))
        silent.representedObject = ""
        sounds.addItem(silent)
        sounds.addItem(.separator())
        for name in AlarmPlayer.availableSounds {
            let sound = item(name, #selector(chooseSound(_:)))
            sound.representedObject = name
            sounds.addItem(sound)
        }
        let soundsItem = NSMenuItem(title: "Alarm Sound", action: nil, keyEquivalent: "")
        soundsItem.submenu = sounds
        menu.addItem(soundsItem)

        menu.addItem(.separator())
        menu.addItem(item("Copy Time", #selector(copyTime(_:)), "c", .command))

        if forContext {
            menu.addItem(.separator())
            menu.addItem(item("Float on Top", #selector(toggleFloating(_:)), "t", [.command, .option]))
            let quit = NSMenuItem(title: "Quit Floating Timer",
                                  action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            menu.addItem(quit)
        }
        return menu
    }

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "About Floating Timer",
                                   action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                                   keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide Floating Timer",
                                   action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "Hide Others",
                                    action: #selector(NSApplication.hideOtherApplications(_:)),
                                    keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(NSMenuItem(title: "Show All",
                                   action: #selector(NSApplication.unhideAllApplications(_:)),
                                   keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Floating Timer",
                                   action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)

        let timerItem = NSMenuItem()
        timerItem.submenu = buildTimerMenu(title: "Timer", forContext: false)
        main.addItem(timerItem)

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Float on Top", #selector(toggleFloating(_:)), "t", [.command, .option]))
        windowMenu.addItem(.separator())
        windowMenu.addItem(NSMenuItem(title: "Minimize",
                                      action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: "Close",
                                      action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        return main
    }
}
