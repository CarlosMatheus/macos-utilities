//
//  main.swift
//  Tiny host app for the MkvQuickLook extension. Its only job is to exist so
//  macOS registers the embedded Quick Look extension; opening it just shows a
//  short explanation.
//

import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let rect = NSRect(x: 0, y: 0, width: 460, height: 170)
        let win = NSWindow(contentRect: rect,
                           styleMask: [.titled, .closable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "MKV Quick Look"
        win.center()

        let title = NSTextField(labelWithString: "MKV Quick Look is installed")
        title.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        title.frame = NSRect(x: 20, y: 118, width: 420, height: 24)

        let body = NSTextField(wrappingLabelWithString:
            "This app hosts the Quick Look extension that plays .mkv videos.\n\n" +
            "Select any .mkv file in Finder and press the space bar — the video " +
            "plays right in the preview panel, with sound and a scrubber. " +
            "(Audio is rendered by the bundled mkvql-audio-helper agent, because " +
            "macOS blocks audio inside Quick Look extensions themselves.)")
        body.frame = NSRect(x: 20, y: 24, width: 420, height: 86)
        body.font = NSFont.systemFont(ofSize: 13)

        win.contentView?.addSubview(title)
        win.contentView?.addSubview(body)
        win.makeKeyAndOrderFront(nil)
        window = win
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
