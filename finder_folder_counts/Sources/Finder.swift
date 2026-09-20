import AppKit

struct FinderLocation: Equatable {
    let windowID: Int
    let url: URL
    var title: String = ""
    var bounds: CGRect? = nil
}

protocol FinderComments {
    func comment(_ url: URL) throws -> String
    func setComment(_ url: URL, expected: String, replacement: String) throws
}

/// AppleScript is confined to the app's main thread. Paths and comments are
/// passed as Apple-event string arguments, never interpolated into script source.
final class FinderBridge: FinderComments {
    private var scripts: [String: NSAppleScript] = [:]

    private func run(_ source: String, arguments: [String] = []) throws -> NSAppleEventDescriptor {
        precondition(Thread.isMainThread)
        let script: NSAppleScript
        if let existing = scripts[source] { script = existing }
        else {
            guard let compiled = NSAppleScript(source: source) else { throw CountsError.message("Cannot prepare Finder automation.") }
            script = compiled; scripts[source] = compiled
        }
        let event = NSAppleEventDescriptor(eventClass: 0x61657674, eventID: 0x6f617070,
                                          targetDescriptor: nil, returnID: -1, transactionID: 0)
        let list = NSAppleEventDescriptor.list()
        for (index, argument) in arguments.enumerated() { list.insert(NSAppleEventDescriptor(string: argument), at: index + 1) }
        event.setParam(list, forKeyword: 0x2d2d2d2d)
        var error: NSDictionary?
        let answer = script.executeAppleEvent(event, error: &error)
        if let error = error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if code == -1743 { throw CountsError.message("Allow Folder Counts to control Finder in System Settings → Privacy & Security → Automation, then choose Refresh Now.") }
            throw CountsError.message("Finder automation failed (\(code)): \(error[NSAppleScript.errorMessage] ?? "Unknown error")")
        }
        return answer
    }

    func locations() throws -> [FinderLocation] {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").contains(where: { !$0.isTerminated }) else { return [] }
        let result = try run("""
        on run argv
            set output to {}
            with timeout of 3 seconds
                tell application "Finder"
                    repeat with w in (get Finder windows)
                        if not (get collapsed of w) and (get current view of w) is list view then
                            try
                                set p to POSIX path of (target of w as alias)
                                set end of output to {id of w, p, name of w, bounds of w}
                            end try
                        end if
                    end repeat
                end tell
            end timeout
            return output
        end run
        """)
        guard result.numberOfItems > 0 else { return [] }
        return (1...result.numberOfItems).compactMap { index in
            guard let row = result.atIndex(index), let path = row.atIndex(2)?.stringValue,
                  path.hasPrefix("/"), let id = row.atIndex(1)?.int32Value else { return nil }
            var bounds: CGRect?
            if let rect = row.atIndex(4), rect.numberOfItems == 4 {
                let values = (1...4).map { CGFloat(rect.atIndex($0)?.int32Value ?? 0) }
                if values[2] > values[0], values[3] > values[1] {
                    bounds = CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
                }
            }
            return FinderLocation(windowID: Int(id), url: URL(fileURLWithPath: path).standardizedFileURL,
                                  title: row.atIndex(3)?.stringValue ?? "", bounds: bounds)
        }
    }

    func showColumn(_ location: FinderLocation) throws {
        _ = try run("""
        on run argv
            set wantedID to (item 1 of argv) as integer
            set wantedPath to item 2 of argv
            with timeout of 3 seconds
                tell application "Finder"
                    set w to Finder window id wantedID
                    if current view of w is list view and POSIX path of (target of w as alias) is wantedPath then
                        set c to column comment column of list view options of w
                        if not visible of c then
                            set visible of c to true
                            if width of c < 180 then set width of c to 180
                        end if
                    end if
                end tell
            end timeout
        end run
        """, arguments: [String(location.windowID), location.url.path + (location.url.path == "/" ? "" : "/")])
    }

    func comment(_ url: URL) throws -> String {
        try run("""
        on run argv
            set p to item 1 of argv
            with timeout of 3 seconds
                tell application "Finder" to return comment of (POSIX file p as alias)
            end timeout
        end run
        """, arguments: [url.path]).stringValue ?? ""
    }

    func setComment(_ url: URL, expected: String, replacement: String) throws {
        let result = try run("""
        on run argv
            set p to item 1 of argv
            set expectedText to item 2 of argv
            set replacementText to item 3 of argv
            with timeout of 3 seconds
                tell application "Finder"
                    set f to POSIX file p as alias
                    if comment of f is not expectedText then error "Comment changed concurrently; not overwritten." number 1701
                    set comment of f to replacementText
                    return comment of f
                end tell
            end timeout
        end run
        """, arguments: [url.path, expected, replacement]).stringValue
        guard result == replacement else { throw CountsError.message("Finder did not confirm the comment write; recovery record retained.") }
    }
}

final class CommentWriter {
    let store: StateStore
    let finder: FinderComments
    init(store: StateStore, finder: FinderComments) { self.store = store; self.finder = finder }

    func write(_ result: CountResult, to url: URL, identity: FileIdentity) throws {
        guard try FileIdentity.read(url) == identity else { throw CountsError.message("Folder was replaced before comment update.") }
        let current = try finder.comment(url)
        var record: FolderRecord
        if let previous = store.value.records[identity.key] { record = previous }
        else {
            guard !current.contains(CommentText.legacyMarker) else { throw CountsError.message("Unowned legacy Folder Count comment; not overwritten.") }
            record = FolderRecord(path: url.path, identity: identity,
                                  bookmark: try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
                                  originalComment: current, header: nil, pendingHeader: nil, restoreText: nil, result: nil)
        }
        let text = try CommentText.userText(current, record: record)
        let replacement = CommentText.compose(header: result.header, userText: text)
        record.path = url.path
        record.pendingHeader = result.header
        store.value.records[identity.key] = record
        try store.save() // failure here MUST prevent the Finder write
        guard try FileIdentity.read(url) == identity else { throw CountsError.message("Folder was replaced before comment update.") }
        if current != replacement { try finder.setComment(url, expected: current, replacement: replacement) }
        record.header = result.header; record.pendingHeader = nil; record.restoreText = nil; record.result = result
        store.value.records[identity.key] = record
        try store.save()
    }

    func restore(key: String) throws {
        guard var record = store.value.records[key] else { return }
        var url = URL(fileURLWithPath: record.path)
        if (try? FileIdentity.read(url)) != record.identity, let bookmark = record.bookmark {
            var stale = false
            url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        guard try FileIdentity.read(url) == record.identity else { throw CountsError.message("Original folder unavailable; recovery record retained.") }
        let current = try finder.comment(url)
        // A crash after a successful restoration is safe to retry.
        if current != record.originalComment && current != record.restoreText {
            let replacement = try CommentText.userText(current, record: record)
            record.restoreText = replacement
            store.value.records[key] = record
            try store.save()
            guard try FileIdentity.read(url) == record.identity else { throw CountsError.message("Folder identity changed during cleanup.") }
            if replacement != current { try finder.setComment(url, expected: current, replacement: replacement) }
        }
        store.value.records.removeValue(forKey: key)
        try store.save()
    }
}
