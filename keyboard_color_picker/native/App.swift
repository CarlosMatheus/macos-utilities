import AppKit
import WebKit

/// Native boundary for the bundled UI: validate messages, serialize helper
/// processes, allocate private backups, and guard normal quit during saves.
/// Protocol/layout logic lives in the C helper, not the WebKit bridge.
/// See docs/ARCHITECTURE.md; opt-in live test flags are in docs/TESTING.md.
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    private let hardwareQueue = DispatchQueue(label: "local.keyboard-color.hardware")
    private var colorCommands = 0
    private var smokeFinished = false
    private var saving = false
    private var pendingChanges = false
    private var saveActivity: NSObjectProtocol?
    private var saveCommands = 0
    private var timerSaveCommands = 0
    private var timersConfirmed = false
    private var brightnessCommands = 0
    private var brightnessSmokeOriginal: [String: Any]?
    private var brightnessSmokeFailed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Keyboard Color", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Keyboard Color", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Keyboard Color", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        for (title, selector, shortcut) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(selector), keyEquivalent: shortcut)
        }
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu

        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "keyboard")
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 920),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Keyboard Color"
        window.delegate = self
        window.contentMinSize = NSSize(width: 660, height: 880)
        window.backgroundColor = NSColor(calibratedRed: 0.075, green: 0.08, blue: 0.09, alpha: 1)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = webView
        window.setFrameAutosaveName("KeyboardColorWindow")
        window.setContentSize(NSSize(width: max(660, webView.bounds.width), height: max(880, webView.bounds.height)))
        window.center()
        guard let resource = Bundle.main.resourceURL else { return }
        webView.loadFileURL(resource.appendingPathComponent("index.html"), allowingReadAccessTo: resource)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func canClose() -> Bool {
        guard saving || pendingChanges else { return true }
        let alert = NSAlert()
        alert.messageText = saving ? "Saving to your keyboard" : "Changes haven’t finished applying"
        alert.informativeText = saving ? "Please keep the keyboard connected and wait until saving finishes before quitting." : "Keep the app open until your latest changes are confirmed. If a save failed, wake the keyboard and click Retry. Quitting now may discard pending changes."
        alert.addButton(withTitle: "Keep app open")
        if !saving { alert.addButton(withTitle: "Quit without waiting") }
        return alert.runModal() == .alertSecondButtonReturn && !saving
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        canClose() ? .terminateNow : .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose() }

    // Opt-in integration checks; normal launch only reads settings.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if CommandLine.arguments.contains("--self-test-brightness") {
            pollBrightnessSmoke(remaining: 160, stage: 0)
        } else if CommandLine.arguments.contains("--self-test-autosave") {
            pollAutoSmoke(remaining: 160, stage: 0)
        }
    }

    // Opt-in live brightness test: one debounced change, then restore the
    // initial hardware level. Never changes color, timers, or onboard profiles.
    private func pollBrightnessSmoke(remaining: Int, stage: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self, !self.smokeFinished else { return }
            self.webView.evaluateJavaScript("({ready:window.keyboardReady===true, phase:document.getElementById('brightness-panel').dataset.state, index:Number(document.getElementById('brightness').value), hex:document.getElementById('hex').value, idle:document.getElementById('idle-timeout').value, off:document.getElementById('off-timeout').value, detail:document.getElementById('brightness-status').textContent, fits:document.documentElement.scrollHeight<=innerHeight && document.documentElement.scrollWidth<=innerWidth})") { value, error in
                let page = value as? [String: Any] ?? [:]
                let phase = page["phase"] as? String ?? ""
                let originalIndex = self.brightnessSmokeOriginal?["index"] as? Int ?? 4
                let testIndex = originalIndex == 2 ? 3 : 2
                if stage == 0 && phase == "ready" && page["ready"] as? Bool == true {
                    self.brightnessSmokeOriginal = page
                    let selectedTestIndex = (page["index"] as? Int == 2) ? 3 : 2
                    self.webView.evaluateJavaScript("(() => {const el=document.getElementById('brightness');el.value=1;el.dispatchEvent(new Event('input',{bubbles:true}));setTimeout(()=>{el.value=\(selectedTestIndex);el.dispatchEvent(new Event('input',{bubbles:true}));},60);})()") { _, _ in
                        self.pollBrightnessSmoke(remaining: 160, stage: 1)
                    }
                } else if stage == 1 && (phase == "applied" || phase == "error" || remaining <= 0 || error != nil) {
                    self.brightnessSmokeFailed = phase != "applied" || page["index"] as? Int != testIndex || self.brightnessCommands != 1
                    print("Brightness test before restore: \(page)")
                    self.webView.evaluateJavaScript("(() => {const el=document.getElementById('brightness');el.value=\(originalIndex);el.dispatchEvent(new Event('input',{bubbles:true}));})()") { _, _ in
                        self.pollBrightnessSmoke(remaining: 160, stage: 2)
                    }
                } else if stage == 2 && phase == "applied" {
                    let unchanged = ["hex","idle","off"].allSatisfy { page[$0] as? String == self.brightnessSmokeOriginal?[$0] as? String }
                    let ok = !self.brightnessSmokeFailed && self.brightnessCommands == 2 && self.colorCommands == 0 && self.saveCommands == 0 &&
                        page["index"] as? Int == originalIndex && unchanged && page["fits"] as? Bool == true
                    print("Brightness test restored: \(page)")
                    self.finishSmoke(ok: ok, detail: ok ? "Brightness debounce and hardware readback verified; original level restored" : "Brightness test assertions failed; original level restored")
                } else if remaining <= 0 || error != nil || phase == "error" {
                    self.finishSmoke(ok: false, detail: "Brightness test failed; check hardware level: \(page)")
                } else { self.pollBrightnessSmoke(remaining: remaining - 1, stage: stage) }
            }
        }
    }

    // Explicit hardware-write test: exercise the new HSV brightness slider,
    // automatically save its final choice, then restore the original color.
    // No Save button is clicked and no volatile color command is sent.
    private var autoSmokeOriginal: [String: Any]?
    private var autoSmokeFailed = false
    private func pollAutoSmoke(remaining: Int, stage: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self, !self.smokeFinished else { return }
            self.webView.evaluateJavaScript("({ready:window.keyboardReady===true&&!document.getElementById('timing-fields').disabled, phase:window.autoSaveState?.phase, dirty:window.autoSaveState?.dirty, hex:document.getElementById('hex').value, value:document.getElementById('color-brightness').value, hue:document.getElementById('hue').value, markerX:document.getElementById('sv-marker').style.left, markerY:document.getElementById('sv-marker').style.top, idle:document.getElementById('idle-timeout').value, off:document.getElementById('off-timeout').value, detail:document.getElementById('status-title').textContent, noSaveButton:!document.getElementById('save'), fits:document.documentElement.scrollHeight<=innerHeight&&document.documentElement.scrollWidth<=innerWidth})") { value, error in
                let page = value as? [String: Any] ?? [:]
                let phase = page["phase"] as? String ?? ""
                let original = self.autoSmokeOriginal
                let originalHex = original?["hex"] as? String ?? ""
                let testValue = original?["value"] as? String == "75" ? 60 : 75
                if stage == 0 && page["ready"] as? Bool == true && phase == "ready" {
                    self.autoSmokeOriginal = page
                    let target = page["value"] as? String == "75" ? 60 : 75
                    self.webView.evaluateJavaScript("(() => {const el=document.getElementById('color-brightness');el.value=50;el.dispatchEvent(new Event('input',{bubbles:true}));setTimeout(()=>{el.value=\(target);el.dispatchEvent(new Event('input',{bubbles:true}));},60);})()") { _, _ in
                        self.pollAutoSmoke(remaining: 160, stage: 1)
                    }
                } else if stage == 1 && (phase == "saved" || phase == "error" || remaining <= 0 || error != nil) {
                    let sameAxes = ["hue","markerX","idle","off"].allSatisfy { page[$0] as? String == original?[$0] as? String }
                    self.autoSmokeFailed = phase != "saved" || self.saveCommands != 1 || page["value"] as? String != String(testValue) || !sameAxes
                    print("Auto-save before restore: \(page)")
                    self.webView.evaluateJavaScript("(() => {const el=document.getElementById('hex');el.value='\(originalHex)';el.dispatchEvent(new Event('input',{bubbles:true}));})()") { _, _ in
                        self.pollAutoSmoke(remaining: 160, stage: 2)
                    }
                } else if stage == 2 && phase == "saved" {
                    let ok = !self.autoSmokeFailed && self.saveCommands == 2 && self.timerSaveCommands == 2 && self.timersConfirmed &&
                        self.colorCommands == 0 && self.brightnessCommands == 0 && page["hex"] as? String == originalHex &&
                        page["dirty"] as? Bool == false && page["fits"] as? Bool == true && page["noSaveButton"] as? Bool == true
                    print("Auto-save restored: \(page)")
                    self.finishSmoke(ok: ok, detail: ok ? "Gradient brightness and automatic persistence verified; original color restored" : "Auto-save assertions failed; original color restored")
                } else if remaining <= 0 || error != nil || phase == "error" {
                    self.finishSmoke(ok: false, detail: "Auto-save test failed; check the original color: \(page)")
                } else { self.pollAutoSmoke(remaining: remaining - 1, stage: stage) }
            }
        }
    }

    private func finishSmoke(ok: Bool, detail: String) {
        guard !smokeFinished else { return }
        smokeFinished = true
        webView.takeSnapshot(with: nil) { image, error in
            if let image = image, let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]),
               let index = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > index + 1 {
                try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            }
            if let error = error { fputs("Preview capture: \(error.localizedDescription)\n", stderr) }
            let result: [String: Any] = ["ok": ok, "colorCommands": self.colorCommands, "brightnessCommands": self.brightnessCommands, "saveCommands": self.saveCommands,
                                       "timerSaveCommands": self.timerSaveCommands, "timersConfirmed": self.timersConfirmed, "status": detail]
            if let data = try? JSONSerialization.data(withJSONObject: result), let text = String(data: data, encoding: .utf8) { print(text) }
            exit(ok ? 0 : 1)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let allowed = navigationAction.request.url?.standardizedFileURL == Bundle.main.resourceURL?.appendingPathComponent("index.html").standardizedFileURL
        decisionHandler(allowed ? .allow : .cancel)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.standardizedFileURL == Bundle.main.resourceURL?.appendingPathComponent("index.html").standardizedFileURL,
              let body = message.body as? [String: Any], let id = body["id"] as? Int,
              let action = body["action"] as? String else { return }
        if action == "activity", let pending = body["pending"] as? Bool {
            pendingChanges = pending
            return
        }
        if action == "copy", let value = body["hex"] as? String,
           value.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            respond(id: id, result: ["ok": true])
            return
        }
        guard !saving else { respond(id: id, result: ["ok": false, "code": "busy"]); return }
        var arguments: [String]
        var backupURL: URL?
        if action == "probe" {
            arguments = ["--probe"]
        } else if action == "getBrightness" {
            arguments = ["--get-brightness"]
        } else if action == "brightness" {
            guard let number = body["value"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  [0.0,12.0,25.0,50.0,100.0].contains(number.doubleValue) else {
                respond(id: id, result: ["ok": false, "code": "invalid_brightness"]); return
            }
            arguments = ["--brightness", String(number.intValue)]
            brightnessCommands += 1
        } else if (action == "color" || action == "save"), let hex = body["hex"] as? String,
                  hex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil {
            if action == "save" {
                var timerArguments: [String] = []
                if let raw = body["timers"] {
                    guard let timers = raw as? [String: Any],
                          let idleNumber = timers["idleSeconds"] as? NSNumber,
                          let offNumber = timers["offSeconds"] as? NSNumber,
                          CFGetTypeID(idleNumber) != CFBooleanGetTypeID(),
                          CFGetTypeID(offNumber) != CFBooleanGetTypeID(),
                          idleNumber.doubleValue.rounded() == idleNumber.doubleValue,
                          offNumber.doubleValue.rounded() == offNumber.doubleValue,
                          idleNumber.doubleValue >= 15, offNumber.doubleValue <= 3600,
                          idleNumber.doubleValue <= offNumber.doubleValue else {
                        respond(id: id, result: ["ok": false, "code": "invalid_timers"]); return
                    }
                    timerArguments = ["--timers", String(idleNumber.intValue), String(offNumber.intValue)]
                    timerSaveCommands += 1
                }
                do {
                    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                           appropriateFor: nil, create: true)
                    let folder = base.appendingPathComponent("Keyboard Color/Profile Backups", isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    let backup = folder.appendingPathComponent("profile-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).json")
                    backupURL = backup
                    arguments = ["--save", String(hex.dropFirst()), "--backup", backup.path] + timerArguments
                    saveCommands += 1
                    saving = true
                    saveActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                         reason: "Saving the keyboard’s onboard lighting profile")
                } catch { respond(id: id, result: ["ok": false, "code": "backup"]); return }
            } else {
                colorCommands += 1
                arguments = ["--color", String(hex.dropFirst())]
            }
        } else { respond(id: id, result: ["ok": false, "code": "invalid"]); return }

        let isSave = action == "save"
        let backupPath = backupURL?.path
        hardwareQueue.async { [weak self] in
            let process = Process()
            process.executableURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("keyboard-hid")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            var result: [String: Any] = ["ok": false, "code": "helper"]
            do {
                try process.run()
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                // HID requests have bounded timeouts. Never kill the helper
                // midway through a flash write merely because a UI timer fired.
                if !isSave { DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout) }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timeout.cancel()
                if let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    result = decoded
                }
            } catch { result = ["ok": false, "code": "helper"] }
            if let backupPath = backupPath, FileManager.default.fileExists(atPath: backupPath) {
                result["backup"] = backupPath
            }
            let finalResult = result
            DispatchQueue.main.async {
                if isSave {
                    self?.timersConfirmed = finalResult["ok"] as? Bool == true && finalResult["timersVerified"] as? Bool == true
                    self?.saving = false
                    if let activity = self?.saveActivity { ProcessInfo.processInfo.endActivity(activity) }
                    self?.saveActivity = nil
                }
                self?.respond(id: id, result: finalResult)
            }
        }
    }

    private func respond(id: Int, result: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: ["id": id, "result": result]),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.receiveNative(\(json))", completionHandler: nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
