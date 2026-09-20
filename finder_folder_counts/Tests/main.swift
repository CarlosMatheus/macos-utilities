import Foundation
import Darwin

var passed = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw CountsError.message("Assertion: " + message) }
}
func rejects(_ body: () throws -> Void) throws {
    var failed = false
    do { try body() } catch { failed = true }
    try check(failed, "expected failure")
}
func test(_ name: String, _ body: () throws -> Void) {
    do { try body(); passed += 1; print("PASS \(name)") }
    catch { fputs("FAIL \(name): \(error)\n", stderr); exit(1) }
}
let fm = FileManager.default
let resolvedTemporary = realpath(fm.temporaryDirectory.path, nil)!
let temporary = URL(fileURLWithPath: String(cString: resolvedTemporary)).appendingPathComponent("folder-counts-tests-" + UUID().uuidString)
free(resolvedTemporary)
try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temporary) }
func directory(_ name: String = UUID().uuidString) throws -> URL {
    let url = temporary.appendingPathComponent(name)
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
func file(_ root: URL, _ name: String) throws { try Data("fixture".utf8).write(to: root.appendingPathComponent(name)) }
func store() throws -> StateStore { try StateStore(directory: directory()) }
func result(_ count: Int) -> CountResult { CountResult(items: count, complete: true, reason: nil, scannedAt: Date()) }

final class FakeFinder: FinderComments {
    var text = "My notes\nUnicode: café 🗂\n"
    var writes = 0
    var failAfterWrite = false
    var beforeWrite: (() throws -> Void)?
    func comment(_ url: URL) throws -> String { text }
    func setComment(_ url: URL, expected: String, replacement: String) throws {
        try beforeWrite?()
        guard text == expected else { throw CountsError.message("Concurrent edit") }
        text = replacement; writes += 1
        if failAfterWrite { throw CountsError.message("Simulated failed readback") }
    }
}

test("recursive, hidden, packages, symlinks, and Finder metadata policy") {
    let root = try directory()
    try file(root, "visible"); try file(root, ".hidden"); try file(root, ".DS_Store")
    let sub = root.appendingPathComponent("nested"); try fm.createDirectory(at: sub, withIntermediateDirectories: true)
    try file(sub, "child")
    let package = root.appendingPathComponent("Sample.app/Contents")
    try fm.createDirectory(at: package, withIntermediateDirectories: true); try file(package, "data")
    try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
    let count = try FolderScanner.scan(root)
    try check(count.items == 8 && count.complete, "recursive count should include entries, never follow loop; got \(count)")
}
test("empty folder is complete zero") {
    let count = try FolderScanner.scan(directory())
    try check(count.items == 0 && count.complete, "empty count")
}
test("limit yields a visibly partial count") {
    let root = try directory(); for n in 0..<5 { try file(root, String(n)) }
    let count = try FolderScanner.scan(root, limits: ScanLimits(maximumItems: 2, maximumSeconds: 20, yieldEvery: 0))
    try check(count.items == 2 && !count.complete && count.header.contains("partial"), "limit is not an exact count")
}
test("time budget yields partial, not a false zero") {
    let root = try directory(); try file(root, "x")
    let count = try FolderScanner.scan(root, limits: ScanLimits(maximumItems: 10, maximumSeconds: -1, yieldEvery: 0))
    try check(!count.complete, "time limit")
}
test("cancelled scan is never published") {
    let cancellation = Cancellation(); cancellation.cancel()
    try rejects { _ = try FolderScanner.scan(directory(), cancellation: cancellation) }
}
test("symlink roots are rejected") {
    let root = try directory(); let link = temporary.appendingPathComponent(UUID().uuidString)
    try fm.createSymbolicLink(at: link, withDestinationURL: root)
    try rejects { _ = try FolderScanner.scan(link) }
}
test("inaccessible child produces partial count") {
    let root = try directory(); let child = root.appendingPathComponent("locked")
    try fm.createDirectory(at: child, withIntermediateDirectories: true); try file(child, "hidden-from-reader")
    chmod(child.path, 0); defer { chmod(child.path, 0o700) }
    let count = try FolderScanner.scan(root)
    try check(!count.complete, "unreadable descendants must not produce exact counts")
}
test("path containment respects path component boundaries") {
    try check(FolderPolicy.isWithin("/a/b/c", "/a/b"), "descendant")
    try check(!FolderPolicy.isWithin("/a/beta", "/a/b"), "sibling prefix")
}
test("visible row scope includes nested descendants but not sidebar or sibling paths") {
    let root = URL(fileURLWithPath: "/Users/example/project")
    try check(FinderRowScope.contains(root.appendingPathComponent("Sources/Nested"), in: root), "expanded nested row")
    try check(!FinderRowScope.contains(root, in: root), "exclude root itself")
    try check(!FinderRowScope.contains(URL(fileURLWithPath: "/Users/example/project-copy"), in: root), "exclude prefix sibling")
    try check(!FinderRowScope.contains(URL(fileURLWithPath: "/Users/example/Documents"), in: root), "exclude sidebar target")
}
test("accessibility URLs support escaped file names and reject nonlocal or guessed paths") {
    let url = FinderRowScope.fileURL("file:///Users/example/My%20Folder/%E2%9C%93")
    try check(url?.path == "/Users/example/My Folder/✓", "decode URL, not display name")
    try check(FinderRowScope.fileURL("/Users/example/Folder")?.path == "/Users/example/Folder", "absolute document path")
    try check(FinderRowScope.fileURL("file://server/Share/Folder") == nil, "remote file URL")
    try check(FinderRowScope.fileURL("https://example.com/Folder") == nil, "web URL")
    try check(FinderRowScope.fileURL("Folder name") == nil, "never derive paths from labels")
}
test("visible nested folder rows have stable priority and are deduplicated") {
    let parent = URL(fileURLWithPath: "/Users/example/project/Sources")
    let nested = parent.appendingPathComponent("Nested")
    let other = URL(fileURLWithPath: "/Users/example/project/Other")
    let combined = FinderRowScope.prioritize(visible: [nested, parent, nested], topLevel: [other, parent])
    try check(combined == [nested, parent, other], "visible first, one entry per path")
}
test("Finder window matching works without AXDocument") {
    let root = URL(fileURLWithPath: "/Users/example/code")
    let rect = CGRect(x: 2689, y: 514, width: 1573, height: 810)
    let location = FinderLocation(windowID: 1, url: root, title: "code", bounds: rect)
    try check(FinderWindowMatcher.root(document: nil, title: "code", frame: rect, locations: [location]) == root,
              "missing AXDocument must not hide all expanded rows")
    try check(FinderWindowMatcher.root(document: root.appendingPathComponent("project"), title: "code", frame: nil,
                                      locations: [location]) == root, "unique title identifies a known Finder root, not a guessed path")
    try check(FinderWindowMatcher.root(document: root, title: "", frame: nil, locations: [location]) == root, "document fallback")
}
test("Finder window matching rejects ambiguity and unrelated windows") {
    let first = FinderLocation(windowID: 1, url: URL(fileURLWithPath: "/one/code"), title: "code",
                               bounds: CGRect(x: -1200, y: 100, width: 1000, height: 700))
    let second = FinderLocation(windowID: 2, url: URL(fileURLWithPath: "/two/code"), title: "code",
                                bounds: CGRect(x: 100, y: 100, width: 1000, height: 700))
    try check(FinderWindowMatcher.root(document: nil, title: "code", frame: nil, locations: [first, second]) == nil, "ambiguous titles")
    try check(FinderWindowMatcher.root(document: nil, title: "code", frame: second.bounds, locations: [first, second]) == second.url,
              "geometry disambiguates same-name windows")
    try check(FinderWindowMatcher.root(document: nil, title: "Downloads", frame: nil, locations: [first, second]) == nil, "unknown window")
    let conflicting = FinderLocation(windowID: 3, url: second.url, title: "different", bounds: first.bounds)
    try check(FinderWindowMatcher.root(document: nil, title: "code", frame: first.bounds, locations: [first, conflicting]) == nil,
              "overlapping windows with different roots must not be guessed")
}
test("state round trip is private") {
    let saved = try store(); saved.value.paused = true; try saved.save()
    let loaded = try StateStore(directory: saved.directory)
    try check(loaded.value.paused, "round trip")
    let attrs = try fm.attributesOfItem(atPath: saved.file.path)
    try check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "file mode")
}
test("corrupt recovery state is refused") {
    let saved = try store(); try saved.save()
    try Data("not JSON".utf8).write(to: saved.file)
    try rejects { _ = try StateStore(directory: saved.directory) }
}
test("symlinked state directory is refused") {
    let target = try directory(); let link = temporary.appendingPathComponent(UUID().uuidString)
    try fm.createSymbolicLink(at: link, withDestinationURL: target)
    try rejects { _ = try StateStore(directory: link.appendingPathComponent("child")) }
    try check(!fm.fileExists(atPath: target.appendingPathComponent("child").path), "must not create through symlink")
}
test("single instance lock") {
    let saved = try store(); let lock = try InstanceLock(directory: saved.directory)
    try withExtendedLifetime(lock) { try rejects { _ = try InstanceLock(directory: saved.directory) } }
}
test("comments preserve notes and do not duplicate headers") {
    let saved = try store(); let finder = FakeFinder(); let original = finder.text
    let writer = CommentWriter(store: saved, finder: finder); let folder = try directory(); let id = try FileIdentity.read(folder)
    try writer.write(result(7), to: folder, identity: id)
    try writer.write(result(8), to: folder, identity: id)
    try check(finder.text == "8 items\n" + original, "notes unchanged")
    try writer.write(result(8), to: folder, identity: id)
    try check(finder.writes == 2, "unchanged result avoids metadata write")
    try writer.restore(key: id.key)
    try check(finder.text == original && saved.value.records.isEmpty, "exact restore")
}
test("new user notes survive updates and cleanup") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder)
    try writer.write(result(1), to: folder, identity: id)
    finder.text += "New notes after installation"
    try writer.write(result(2), to: folder, identity: id)
    try writer.restore(key: id.key)
    try check(finder.text.hasSuffix("New notes after installation"), "preserve intervening edits")
}
test("display uses plain counts, including partial results") {
    try check(result(7950).header == "7,950 items", "no redundant visible label")
    let partial = CountResult(items: 1000, complete: false, reason: "limit", scannedAt: Date())
    try check(partial.header == "≥1,000 items (partial)", "partial warning is retained")
}
test("legacy comments migrate without changing notes or original recovery data") {
    let saved = try store(); let finder = FakeFinder(); let original = finder.text
    let folder = try directory(); let id = try FileIdentity.read(folder)
    let oldHeader = "[Folder Count] 7 items"
    saved.value.records[id.key] = FolderRecord(path: folder.path, identity: id, bookmark: nil,
        originalComment: original, header: oldHeader, pendingHeader: nil, restoreText: nil, result: result(7))
    try saved.save()
    finder.text = oldHeader + "\n" + original + "Later notes"
    let reloaded = try StateStore(directory: saved.directory)
    try CommentWriter(store: reloaded, finder: finder).write(result(8), to: folder, identity: id)
    try check(finder.text == "8 items\n" + original + "Later notes", "legacy label removed only from owned header")
    let updated = try StateStore(directory: saved.directory)
    try check(updated.value.records[id.key]?.originalComment == original, "original backup unchanged")
    try CommentWriter(store: updated, finder: finder).restore(key: id.key)
    try check(finder.text == original + "Later notes", "new-format cleanup preserves notes")
}
test("interrupted legacy migration remains recoverable") {
    let saved = try store(); let finder = FakeFinder(); let original = finder.text
    let folder = try directory(); let id = try FileIdentity.read(folder)
    let oldHeader = "[Folder Count] ≥7 items (partial)"
    saved.value.records[id.key] = FolderRecord(path: folder.path, identity: id, bookmark: nil,
        originalComment: original, header: oldHeader, pendingHeader: nil, restoreText: nil, result: nil)
    try saved.save(); finder.text = oldHeader + "\n" + original; finder.failAfterWrite = true
    try rejects { try CommentWriter(store: saved, finder: finder).write(result(8), to: folder, identity: id) }
    let reloaded = try StateStore(directory: saved.directory)
    finder.failAfterWrite = false
    try CommentWriter(store: reloaded, finder: finder).restore(key: id.key)
    try check(finder.text == original, "mixed old and new journal headers recover correctly")
}
test("unowned plain count text is preserved as user notes") {
    let saved = try store(); let finder = FakeFinder(); finder.text = "7,950 items\nMy own inventory note"
    let original = finder.text; let folder = try directory(); let id = try FileIdentity.read(folder)
    let writer = CommentWriter(store: saved, finder: finder)
    try writer.write(result(3), to: folder, identity: id)
    try check(finder.text == "3 items\n" + original, "never infer ownership just from the text")
    try writer.restore(key: id.key)
    try check(finder.text == original, "unowned count-like note survives cleanup")
}
test("retry after a failed first write does not adopt a matching user count") {
    let saved = try store(); let finder = FakeFinder(); finder.text = "3 items\nUser inventory note"
    let original = finder.text; let folder = try directory(); let id = try FileIdentity.read(folder)
    finder.beforeWrite = { throw CountsError.message("Failed before writing") }
    try rejects { try CommentWriter(store: saved, finder: finder).write(result(3), to: folder, identity: id) }
    let reloaded = try StateStore(directory: saved.directory)
    finder.beforeWrite = nil
    let writer = CommentWriter(store: reloaded, finder: finder)
    try writer.write(result(3), to: folder, identity: id)
    try check(finder.text == "3 items\n" + original, "pre-existing count-like notes must not be consumed by pending header")
    try writer.restore(key: id.key)
    try check(finder.text == original, "notes survive retry and cleanup")
}
test("journal accepts only valid single-line count headers") {
    for valid in ["0 items", "7,950 items", "≥500,000 items (partial)", "[Folder Count] 1 items", "[Folder Count] ≥2 items (partial)"] {
        try check(CommentText.isValidHeader(valid), "valid header: \(valid)")
    }
    for invalid in ["", "User notes", "[Folder Count] arbitrary text", "1 items\nnotes", "1 items\n", "1 items\r", "-1 items", "1 items extra"] {
        try check(!CommentText.isValidHeader(invalid), "invalid header must not be adopted")
    }
}
test("edited managed headers and unowned headers are refused") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder)
    finder.text = "[Folder Count] someone's note"
    try rejects { try writer.write(result(1), to: folder, identity: id) }
    finder.text = "notes"; try writer.write(result(1), to: folder, identity: id)
    finder.text = "[Folder Count] user-edited count\nnotes"
    try rejects { try writer.write(result(2), to: folder, identity: id) }
    try rejects { try writer.restore(key: id.key) }
}
test("durable journal exists before first Finder write") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder)
    finder.beforeWrite = {
        let durable = try StateStore(directory: saved.directory)
        try check(durable.value.records[id.key]?.pendingHeader == result(2).header, "write-ahead record")
    }
    try writer.write(result(2), to: folder, identity: id)
}
test("failed state save prevents comment write") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder)
    chmod(saved.directory.path, 0o500); defer { chmod(saved.directory.path, 0o700) }
    try rejects { try writer.write(result(2), to: folder, identity: id) }
    try check(finder.writes == 0, "no Finder write without journal")
}
test("failed readback can recover after process restart") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder); let original = finder.text
    finder.failAfterWrite = true
    try rejects { try writer.write(result(2), to: folder, identity: id) }
    let reloaded = try StateStore(directory: saved.directory)
    finder.failAfterWrite = false
    try CommentWriter(store: reloaded, finder: finder).restore(key: id.key)
    try check(finder.text == original, "pending write is recoverable")
}
test("cleanup readback failure preserves edited notes on retry") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder)
    try writer.write(result(2), to: folder, identity: id); finder.text += "later edit"
    finder.failAfterWrite = true
    try rejects { try writer.restore(key: id.key) }
    let reloaded = try StateStore(directory: saved.directory); finder.failAfterWrite = false
    try CommentWriter(store: reloaded, finder: finder).restore(key: id.key)
    try check(finder.text.hasSuffix("later edit") && reloaded.value.records.isEmpty, "restore is retryable")
}
test("a replaced folder must not receive an old count") {
    let saved = try store(); let finder = FakeFinder(); let writer = CommentWriter(store: saved, finder: finder)
    let folder = try directory(); let id = try FileIdentity.read(folder)
    try fm.moveItem(at: folder, to: folder.appendingPathExtension("old"))
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try rejects { try writer.write(result(1), to: folder, identity: id) }
    try check(finder.writes == 0, "identity mismatch")
}
test("filesystem watcher receives structural changes") {
    let root = try directory()
    let watcher = DirectoryWatcher()
    var received = false
    watcher.changed = { paths, all in
        if all || paths.contains(where: { $0.hasSuffix("/new-entry") }) { received = true }
    }
    try check(watcher.start(paths: [root.path]), "start FSEvents stream")
    defer { watcher.stop() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { try! file(root, "new-entry") }
    let deadline = Date().addingTimeInterval(8)
    while !received && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    try check(received, "observe fixture creation through FSEvents")
}
print("\(passed) tests passed. No Finder settings or real folder comments were changed.")
