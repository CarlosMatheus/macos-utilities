import Foundation
import Darwin

struct ScanLimits {
    var maximumItems = 500_000
    var maximumSeconds: TimeInterval = 20
    var yieldEvery = 256
}

enum FolderScanner {
    /// Reads directory metadata, never file contents. Hidden entries and package
    /// contents count; symlinks count once without being followed. .DS_Store is
    /// excluded because Finder may create it while displaying/writing comments.
    static func scan(_ root: URL, limits: ScanLimits = ScanLimits(), cancellation: Cancellation = Cancellation()) throws -> CountResult {
        let identity = try FileIdentity.read(root)
        let started = ProcessInfo.processInfo.systemUptime
        var failure: String?
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [], errorHandler: { _, _ in
            failure = "Some contents could not be read"
            return true
        }) else { throw CountsError.message("Cannot enumerate this folder.") }
        var count = 0
        while let item = enumerator.nextObject() as? URL {
            if cancellation.isCancelled { throw CountsError.message("Scan cancelled") }
            if ProcessInfo.processInfo.systemUptime - started > limits.maximumSeconds {
                failure = "Time limit reached"; break
            }
            if item.lastPathComponent == ".DS_Store" {
                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { enumerator.skipDescendants() }
                continue
            }
            if count >= limits.maximumItems { failure = "Item limit reached"; break }
            count += 1
            // Foundation does not traverse symlink directories. Do not call
            // skipDescendants() on a non-directory; that can skip unrelated work.
            // Never descend into another mounted volume beneath the root.
            var info = stat()
            if lstat(item.path, &info) != 0 { failure = "Contents changed or could not be read" }
            else if info.st_mode & S_IFMT == S_IFDIR && info.st_dev != identity.device {
                enumerator.skipDescendants(); failure = "Nested volume skipped"
            }
            if limits.yieldEvery > 0 && count % limits.yieldEvery == 0 { usleep(1_000) }
        }
        if cancellation.isCancelled { throw CountsError.message("Scan cancelled") }
        guard try FileIdentity.read(root) == identity else { throw CountsError.message("Folder changed identity during scan.") }
        return CountResult(items: count, complete: failure == nil, reason: failure, scannedAt: Date())
    }
}
