import Foundation
import Darwin

enum CountsError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

struct FileIdentity: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let birthSeconds: Int64
    let birthNanos: Int64
    var key: String { "\(device):\(inode):\(birthSeconds):\(birthNanos)" }

    static func read(_ url: URL) throws -> FileIdentity {
        var value = stat()
        guard lstat(url.path, &value) == 0 else {
            throw CountsError.message("Folder is missing or inaccessible: \(url.lastPathComponent)")
        }
        guard value.st_mode & S_IFMT == S_IFDIR else {
            throw CountsError.message("Not a real directory (symbolic links are not followed).")
        }
        return FileIdentity(device: value.st_dev, inode: value.st_ino,
                            birthSeconds: Int64(value.st_birthtimespec.tv_sec),
                            birthNanos: Int64(value.st_birthtimespec.tv_nsec))
    }
}

struct CountResult: Codable, Equatable {
    var items: Int
    var complete: Bool
    var reason: String?
    var scannedAt: Date
    var header: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.groupingSize = 3
        formatter.groupingSeparator = ","
        let number = formatter.string(from: NSNumber(value: items)) ?? String(items)
        return "\(complete ? "" : "≥")\(number) items\(complete ? "" : " (partial)")"
    }
}

/// The journal is saved BEFORE asking Finder to change a comment. Both headers
/// remain recognizable after a crash between the preference write and readback.
struct FolderRecord: Codable {
    var path: String
    let identity: FileIdentity
    var bookmark: Data?
    let originalComment: String
    var header: String?
    var pendingHeader: String?
    var restoreText: String?
    var result: CountResult?
}

struct SavedState: Codable {
    var schema = 1
    var paused = false
    var records: [String: FolderRecord] = [:]
}

enum CommentText {
    static let legacyMarker = "[Folder Count]"

    /// Ownership comes from the recovery journal, not a visible label. Accept
    /// both formats so previously written comments can be migrated/restored.
    static func isValidHeader(_ text: String) -> Bool {
        guard !text.contains("\n"), !text.contains("\r") else { return false }
        let pattern = #"^(?:\[Folder Count\] )?(?:[0-9]+(?:,[0-9]{3})* items|≥[0-9]+(?:,[0-9]{3})* items \(partial\))$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Never erase arbitrary user text or an unrecognized/edited count header.
    static func userText(_ current: String, record: FolderRecord) throws -> String {
        // Before the first write (or after an interrupted restoration), user
        // notes may themselves start with the same plain count as our header.
        if let restored = record.restoreText, current == restored { return current }
        if record.header == nil && current == record.originalComment { return current }
        for header in [record.pendingHeader, record.header].compactMap({ $0 }) {
            if current == header { return "" }
            if current.hasPrefix(header + "\n") { return String(current.dropFirst(header.count + 1)) }
        }
        throw CountsError.message("Comment was edited outside Folder Counts; left unchanged.")
    }

    static func compose(header: String, userText: String) -> String {
        userText.isEmpty ? header : header + "\n" + userText
    }
}

final class StateStore {
    let directory: URL
    let file: URL
    var value: SavedState

    init(directory: URL) throws {
        self.directory = directory
        file = directory.appendingPathComponent("state.json")
        // Reject symlink components before creating anything below them.
        var cursor = URL(fileURLWithPath: "/")
        for part in directory.pathComponents.dropFirst() {
            cursor.appendPathComponent(part)
            var info = stat()
            if lstat(cursor.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK {
                throw CountsError.message("The state directory must not contain symbolic links: \(cursor.path)")
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFDIR else { throw CountsError.message("Unsafe state directory.") }
        guard chmod(directory.path, 0o700) == 0 else { throw CountsError.message("Cannot secure state directory.") }
        if lstat(file.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
                  info.st_mode & 0o077 == 0 else { throw CountsError.message("Unsafe state file; refusing to overwrite it.") }
            value = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: file))
            guard value.schema == 1 else { throw CountsError.message("Unsupported state schema.") }
            for (key, record) in value.records {
                guard key == record.identity.key, record.path.hasPrefix("/"),
                      [record.header, record.pendingHeader].compactMap({ $0 }).allSatisfy(CommentText.isValidHeader) else {
                    throw CountsError.message("Invalid recovery record; state was not changed.")
                }
            }
        } else { value = SavedState() }
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.atomicWrite(encoder.encode(value), to: file)
    }

    static func atomicWrite(_ data: Data, to target: URL) throws {
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CountsError.message("Cannot create a private state file.") }
        defer { close(fd); unlink(temporary.path) }
        try data.withUnsafeBytes { buffer in
            var position = 0
            while position < buffer.count {
                let amount = Darwin.write(fd, buffer.baseAddress!.advanced(by: position), buffer.count - position)
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw CountsError.message("Cannot write recovery state.") }
                position += amount
            }
        }
        guard fsync(fd) == 0, rename(temporary.path, target.path) == 0 else {
            throw CountsError.message("Cannot durably save recovery state.")
        }
        let parent = open(target.deletingLastPathComponent().path, O_RDONLY)
        defer { if parent >= 0 { close(parent) } }
        guard parent >= 0, fsync(parent) == 0 else { throw CountsError.message("Cannot flush the state directory.") }
    }
}

final class InstanceLock {
    private let fd: Int32
    init(directory: URL) throws {
        fd = open(directory.appendingPathComponent("agent.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CountsError.message("Cannot open the instance lock.") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw CountsError.message("Folder Counts is already running, or its lock is unsafe.")
        }
    }
    deinit { flock(fd, LOCK_UN); close(fd) }
}

final class Cancellation {
    private let lock = NSLock()
    private var stopped = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
}

enum FolderPolicy {
    static func isWithin(_ child: String, _ parent: String) -> Bool {
        child == parent || child.hasPrefix(parent == "/" ? "/" : parent + "/")
    }

    static func eligible(_ url: URL, stateDirectory: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let excluded = ["/System", "/Library", "/private", "/dev", "/bin", "/sbin", "/usr",
                        stateDirectory.path,
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches").path]
        guard path != "/", path != "/Volumes", path != "/Users",
              !excluded.contains(where: { isWithin(path, $0) }),
              url.resolvingSymlinksInPath().path == path else { return false }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              access(path, R_OK | W_OK | X_OK) == 0 else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isPackageKey, .volumeIsLocalKey, .volumeIsReadOnlyKey]),
              values.isPackage != true, values.volumeIsLocal == true, values.volumeIsReadOnly != true else { return false }
        return true
    }
}
