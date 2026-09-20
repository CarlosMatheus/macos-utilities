import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var store: StateStore!
    private var instanceLock: InstanceLock?
    private var engine: CountsEngine!
    private var statusItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private var pauseItem: NSMenuItem!
    private var startupItem: NSMenuItem!
    private var busyCleaning = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do {
            store = try StateStore(directory: Installation.stateDirectory)
            instanceLock = try InstanceLock(directory: store.directory)
            engine = CountsEngine(store: store)
        } catch {
            if error.localizedDescription.contains("already running") { NSApp.terminate(nil); return }
            showError(error); NSApp.terminate(nil); return
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "number.square", accessibilityDescription: "Folder Counts")
        if item.button?.image == nil { item.button?.title = "#" }
        item.button?.toolTip = "Folder Counts — recursive counts in Finder’s Comments column"
        let menu = NSMenu(); menu.delegate = self
        statusItem.isEnabled = false; menu.addItem(statusItem)
        menu.addItem(.separator())
        pauseItem = add("Pause", #selector(togglePause), to: menu)
        add("Refresh Now", #selector(refresh), to: menu)
        startupItem = add("Start at Login", #selector(toggleStartup), to: menu)
        menu.addItem(.separator())
        add("Status and Permissions…", #selector(showStatus), to: menu)
        add("Expanded Rows Permission…", #selector(enableExpandedRows), to: menu)
        add("Read Documentation", #selector(documentation), to: menu)
        add("Remove Count Comments…", #selector(cleanup), to: menu)
        add("Uninstall…", #selector(uninstall), to: menu)
        menu.addItem(.separator())
        add("Quit Until Next Login", #selector(quit), to: menu)
        item.menu = menu
        engine.onStatus = { [weak self] text in
            self?.statusItem.title = String(text.prefix(80))
            self?.item.button?.toolTip = text
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didMountNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didUnmountNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(command(_:)), name: Installation.notification, object: nil)
        if CommandLine.arguments.contains("--cleanup") { performCleanup(uninstallAfter: false) }
        else {
            engine.start()
            if !FinderVisibleRows.isAuthorized && !UserDefaults.standard.bool(forKey: "requestedExpandedRowsAccess") {
                UserDefaults.standard.set(true, forKey: "requestedExpandedRowsAccess")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { FinderVisibleRows.requestAccess() }
            }
        }
    }

    @discardableResult private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
        row.target = self; menu.addItem(row); return row
    }

    func menuWillOpen(_ menu: NSMenu) {
        pauseItem.title = store.value.paused ? "Resume" : "Pause"
        pauseItem.isEnabled = !busyCleaning
        startupItem.state = Installation.startupEnabled() ? .on : .off
    }

    @objc private func togglePause() { do { try engine.setPaused(!store.value.paused) } catch { showError(error) } }
    @objc private func refresh() { if !busyCleaning { engine.refresh() } }
    @objc private func toggleStartup() { do { try Installation.setStartup(!Installation.startupEnabled()) } catch { showError(error) } }
    @objc private func willSleep() { engine.sleep() }
    @objc private func didWake() { engine.wake() }
    @objc private func quit() { engine.stop(); NSApp.terminate(nil) }
    @objc private func command(_ notice: Notification) {
        switch notice.object as? String {
        case "quit": quit()
        case "refresh": refresh()
        case "cleanup": if !busyCleaning { performCleanup(uninstallAfter: false) }
        case "pause": do { try engine.setPaused(true) } catch { showError(error) }
        case "resume": do { try engine.setPaused(false) } catch { showError(error) }
        case "accessibility": enableExpandedRows()
        case "inspect-rows": engine.inspectRowsForDiagnostics()
        default: break
        }
    }

    @objc private func enableExpandedRows() {
        FinderVisibleRows.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        engine.refresh()
    }

    @objc private func showStatus() {
        let message = "\(engine.status)\n\nTracked comments: \(store.value.records.count)\nStart at login: \(Installation.startupEnabled() ? "enabled" : "disabled")\nExpanded rows: \(engine.expandedRowsStatus)\n\nFinder Automation permission is required. Accessibility permission lets the helper read visible expanded rows; it does not click or expand anything. Protected locations may also need Files and Folders permission.\n\nCounts include nested hidden entries and package contents, exclude .DS_Store, and never follow symbolic links. ‘Partial’ means a limit or access error prevented a complete count.\n\nVisible folder rows, including expanded descendants, take priority. Top-level folders are also updated even offscreen. Without Accessibility, only top-level folders are discovered. Closed tabs are not individually tracked."
        let alert = NSAlert(); alert.messageText = "Folder Counts"; alert.informativeText = message
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Open Automation Settings")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
    }

    @objc private func documentation() {
        if let url = Bundle.main.url(forResource: "README", withExtension: "md") { NSWorkspace.shared.open(url) }
    }

    @objc private func cleanup() {
        guard !busyCleaning else { return }
        let alert = NSAlert(); alert.messageText = "Remove Folder Counts from comments?"
        alert.informativeText = "The helper will pause and remove only its recorded count headers, preserving your notes. Missing folders or comments edited in a conflicting way are left untouched, with recovery records retained. The Comments column itself remains visible."
        alert.addButton(withTitle: "Remove Counts"); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { performCleanup(uninstallAfter: false) }
    }

    private func performCleanup(uninstallAfter: Bool) {
        busyCleaning = true
        engine.removeComments { [weak self] remaining in
            guard let self = self else { return }
            self.busyCleaning = false
            if remaining > 0 {
                self.showError(CountsError.message("\(remaining) comments could not be restored. The helper remains installed and paused; retry after resolving access or comment conflicts. Recovery state is at \(self.store.directory.path)."))
            } else if uninstallAfter { self.finishUninstall() }
        }
    }

    @objc private func uninstall() {
        guard !busyCleaning else { return }
        let alert = NSAlert(); alert.messageText = "Uninstall Folder Counts?"
        alert.informativeText = "The installed app and login agent will be moved to a recovery folder, not deleted. Your comment recovery records will be retained. Finder column visibility is not reset."
        alert.addButton(withTitle: "Remove Counts and Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Keep Counts and Uninstall")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: performCleanup(uninstallAfter: true)
        case .alertThirdButtonReturn: finishUninstall()
        default: break
        }
    }

    private func finishUninstall() {
        do {
            try engine.setPaused(true)
            engine.stop()
            let archive = try Installation.uninstall()
            let alert = NSAlert(); alert.messageText = "Folder Counts removed"
            alert.informativeText = "The app and startup configuration are recoverable at:\n\(archive.path)\n\nComment recovery state was retained."
            alert.runModal()
            // If this app is launchd's child, bootout will terminate us. Everything
            // that needs to be durable has already been saved/archived above.
            try Installation.launchctl(["bootout", Installation.service], requireSuccess: false)
            NSApp.terminate(nil)
        } catch { showError(error) }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(); alert.messageText = "Folder Counts"; alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning; NSApp.activate(ignoringOtherApps: true); alert.runModal()
    }

    func applicationWillTerminate(_ notification: Notification) { engine?.stop() }
}
