import AppKit

if CommandLine.arguments.contains("--snapshot") {
    Snapshot.run(CommandLine.arguments)
}

let application = NSApplication.shared
let delegate: AppDelegate
if CommandLine.arguments.contains("--live-check") {
    delegate = LiveCheck.makeDelegate()
} else {
    delegate = AppDelegate()
}
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
