import Foundation
import CoreServices

final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    var changed: (([String], Bool) -> Void)?

    func start(paths: [String]) -> Bool {
        stop()
        guard !paths.isEmpty else { return true }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        stream = FSEventStreamCreate(nil, { _, context, count, rawPaths, rawFlags, _ in
            guard let context = context else { return }
            let owner = Unmanaged<DirectoryWatcher>.fromOpaque(context).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as! [String]
            var relevant: [String] = []
            var rescan = false
            let mustRescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
            let structural = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemChangeOwner)
            for index in 0..<count {
                if rawFlags[index] & mustRescan != 0 { rescan = true }
                // Comment writes are xattr/Finder-info events, not additions or
                // removals. Do not turn our own writes into an endless rescan loop.
                if rawFlags[index] & structural != 0 && URL(fileURLWithPath: paths[index]).lastPathComponent != ".DS_Store" {
                    relevant.append(paths[index])
                }
            }
            if rescan || !relevant.isEmpty { owner.changed?(relevant, rescan) }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, flags)
        guard let stream = stream else { return false }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        if !FSEventStreamStart(stream) { stop(); return false }
        return true
    }

    func stop() {
        if let stream = stream {
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        }
        stream = nil
    }
    deinit { stop() }
}
