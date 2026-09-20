import AppKit
import Darwin

enum Installation {
    static let identifier = "local.macos-utilities.folder-counts"
    static let appName = "Folder Counts.app"
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let destination = home.appendingPathComponent("Applications/" + appName)
    static let stateDirectory = home.appendingPathComponent("Library/Application Support/macOS Utilities/Folder Counts")
    static let agent = home.appendingPathComponent("Library/LaunchAgents/" + identifier + ".plist")
    static let service = "gui/\(getuid())/\(identifier)"
    static let notification = Notification.Name(identifier + ".command")

    @discardableResult static func launchctl(_ arguments: [String], requireSuccess: Bool = true) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        if requireSuccess && process.terminationStatus != 0 { throw CountsError.message("launchctl failed: " + text) }
        return text
    }

    static func validateApp(_ url: URL) throws {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: infoURL)
        let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == identifier else {
            throw CountsError.message("Refusing to replace a different app at \(url.path).")
        }
    }

    static func safeParent(_ url: URL) throws {
        var cursor = URL(fileURLWithPath: "/")
        for part in url.pathComponents.dropFirst() {
            cursor.appendPathComponent(part)
            var value = stat()
            if lstat(cursor.path, &value) == 0 && value.st_mode & S_IFMT == S_IFLNK {
                throw CountsError.message("Refusing a symlinked installation path: \(cursor.path)")
            }
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    static func validateAgent() throws {
        var value = stat()
        if lstat(agent.path, &value) != 0 { return }
        guard value.st_mode & S_IFMT == S_IFREG, value.st_uid == getuid(), value.st_nlink == 1 else {
            throw CountsError.message("Unsafe LaunchAgent file.")
        }
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: agent), format: nil) as? [String: Any]
        guard plist?["Label"] as? String == identifier,
              plist?["ProgramArguments"] as? [String] == [destination.appendingPathComponent("Contents/MacOS/FolderCounts").path] else {
            throw CountsError.message("Existing LaunchAgent does not belong to this installation.")
        }
    }

    static func startupEnabled() -> Bool { FileManager.default.fileExists(atPath: agent.path) }

    static func setStartup(_ enabled: Bool) throws {
        try validateAgent()
        if enabled {
            try validateApp(destination)
            try safeParent(agent.deletingLastPathComponent())
            let plist: [String: Any] = [
                "Label": identifier,
                "ProgramArguments": [destination.appendingPathComponent("Contents/MacOS/FolderCounts").path],
                "RunAtLoad": true,
                "KeepAlive": ["SuccessfulExit": false],
                "ThrottleInterval": 30,
                "ProcessType": "Background",
                "LimitLoadToSessionType": "Aqua"
            ]
            try StateStore.atomicWrite(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), to: agent)
            try launchctl(["enable", service])
        } else if startupEnabled() {
            let archive = try archiveDirectory()
            try FileManager.default.moveItem(at: agent, to: archive.appendingPathComponent(agent.lastPathComponent))
            // Keep the current session running. With a successful Quit it will
            // not restart; the plist is absent at the next login.
        }
    }

    static func archiveDirectory() throws -> URL {
        let folder = stateDirectory.appendingPathComponent("Removed/" + UUID().uuidString)
        try safeParent(folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        return folder
    }

    static func install(source: URL) throws {
        guard getuid() != 0 else { throw CountsError.message("Run as your desktop user, not sudo.") }
        try validateApp(source)
        try safeParent(destination.deletingLastPathComponent())
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { try validateApp(destination) }
        try validateAgent()
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".FolderCounts-\(UUID().uuidString).app")
        try fm.copyItem(at: source, to: staging)
        // Stop only our service/application, never Finder or another helper.
        DistributedNotificationCenter.default().postNotificationName(notification, object: "quit", userInfo: nil, deliverImmediately: true)
        try launchctl(["bootout", service], requireSuccess: false)
        let state = try StateStore(directory: stateDirectory)
        var unlocked = false
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let lock = try? InstanceLock(directory: state.directory) {
                withExtendedLifetime(lock) { unlocked = true }
                break
            }
            usleep(100_000)
        }
        guard unlocked else { throw CountsError.message("Existing helper did not stop; installation was not replaced. Quit it and retry.") }
        if fm.fileExists(atPath: destination.path) {
            let archive = try archiveDirectory()
            try fm.moveItem(at: destination, to: archive.appendingPathComponent(appName))
        }
        try fm.moveItem(at: staging, to: destination)
        try setStartup(true)
        try launchctl(["bootstrap", "gui/\(getuid())", agent.path])
        print("Installed \(destination.path)")
        print("Login startup enabled. Allow Folder Counts to control Finder when macOS asks.")
        print("Use its # menu-bar icon for status, pause, cleanup, and uninstall.")
    }

    /// Archive instead of delete. Comment recovery state is intentionally retained.
    static func uninstall() throws -> URL {
        try validateAgent()
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { try validateApp(destination) }
        let archive = try archiveDirectory()
        if fm.fileExists(atPath: agent.path) { try fm.moveItem(at: agent, to: archive.appendingPathComponent(agent.lastPathComponent)) }
        if fm.fileExists(atPath: destination.path) { try fm.moveItem(at: destination, to: archive.appendingPathComponent(appName)) }
        // The caller must quit and boot out only AFTER archiving and saving state.
        return archive
    }
}
