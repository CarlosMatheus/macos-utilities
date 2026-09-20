import AppKit

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--install"] {
        try Installation.install(source: Bundle.main.bundleURL)
    } else if arguments.count == 2 && arguments[0] == "--scan" {
        let result = try FolderScanner.scan(URL(fileURLWithPath: arguments[1]).standardizedFileURL)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(result), as: UTF8.self))
    } else if arguments == ["--status"] {
        let store = try StateStore(directory: Installation.stateDirectory)
        print("Start at login: \(Installation.startupEnabled())")
        print("Paused: \(store.value.paused)")
        print("Tracked comment records: \(store.value.records.count)")
        print("Recovery state: \(store.file.path)")
        if let data = try? Data(contentsOf: store.directory.appendingPathComponent("runtime.json")) {
            print("Last runtime snapshot (may be stale if stopped):")
            print(String(decoding: data, as: UTF8.self))
        }
        print(try Installation.launchctl(["print", Installation.service], requireSuccess: false))
    } else if arguments.count == 1 && ["--pause", "--resume", "--refresh", "--quit", "--accessibility", "--inspect-rows"].contains(arguments[0]) {
        DistributedNotificationCenter.default().postNotificationName(Installation.notification,
            object: String(arguments[0].dropFirst(2)), userInfo: nil, deliverImmediately: true)
        print("Request sent to the running helper (no effect if it is stopped).")
    } else if arguments.isEmpty || arguments == ["--cleanup"] {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    } else {
        print("FolderCounts [--install | --status | --scan PATH | --pause | --resume | --refresh | --quit | --cleanup | --accessibility | --inspect-rows]")
        if arguments != ["--help"] { exit(2) }
    }
} catch {
    fputs("Folder Counts: \(error.localizedDescription)\n", stderr)
    exit(1)
}
