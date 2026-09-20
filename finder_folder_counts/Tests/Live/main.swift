import AppKit

// Opt-in: real Finder automation, but only our own unique temporary fixture.
// No existing Finder windows are changed or closed, and user folders are not used.
guard CommandLine.arguments == [CommandLine.arguments[0], "--run"] else {
    print("Pass --run to test real Finder comments on disposable fixtures.")
    exit(2)
}
let fm = FileManager.default
let resolved = realpath(fm.temporaryDirectory.path, nil)!
let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("folder-counts-live-" + UUID().uuidString)
free(resolved)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
let fixture = root.appendingPathComponent("Counted Folder")
try fm.createDirectory(at: fixture.appendingPathComponent("Nested"), withIntermediateDirectories: true)
try Data().write(to: fixture.appendingPathComponent("one"))
try Data().write(to: fixture.appendingPathComponent("Nested/two"))
let finder = FinderBridge()
let store = try StateStore(directory: root.appendingPathComponent("Recovery"))
let writer = CommentWriter(store: store, finder: finder)
let identity = try FileIdentity.read(fixture)
let notes = "User notes: \"quotes\", \\backslash, café 🗂\nA second line."

func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CountsError.message(message) }
}

do {
    let original = try finder.comment(fixture)
    try finder.setComment(fixture, expected: original, replacement: notes)
    let first = try FolderScanner.scan(fixture)
    try require(first.items == 3 && first.complete, "Initial fixture count")
    try writer.write(first, to: fixture, identity: identity)
    let actual = try finder.comment(fixture)
    try require(actual == CommentText.compose(header: first.header, userText: notes), "Verified Finder comment and escaped text")
    print("PASS real Finder comment write/readback with Unicode, quotes, and multiline notes")
    try Data().write(to: fixture.appendingPathComponent("new file"))
    let next = try FolderScanner.scan(fixture)
    try require(next.items == 4 && next.complete, "Changed fixture count")
    try writer.write(next, to: fixture, identity: identity)
    let updated = try finder.comment(fixture)
    try require(updated == CommentText.compose(header: next.header, userText: notes), "Changed count preserved notes")
    print("PASS changed count updates without duplicating header or losing notes")
    try writer.restore(key: identity.key)
    let restored = try finder.comment(fixture)
    try require(restored == notes && store.value.records.isEmpty, "Restoration")
    print("PASS real Finder cleanup restores notes exactly")
    let windows = try finder.locations()
    for location in windows {
        // Already enabled by the installed helper. Exercise the production script
        // without changing view modes, widths of visible columns, or window targets.
        try finder.showColumn(location)
    }
    print("PASS production Finder List-view discovery and Comments-column automation")
    try fm.removeItem(at: root)
    print("Live tests passed; disposable fixtures removed.")
} catch {
    fputs("Live test failed: \(error.localizedDescription)\nFixture and recovery state retained at \(root.path)\n", stderr)
    exit(1)
}
