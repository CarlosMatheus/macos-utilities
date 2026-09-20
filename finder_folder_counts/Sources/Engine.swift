import AppKit

/// All scheduling and state writes happen on the main queue. Only directory
/// enumeration runs on utility queues, one recursive scan at a time.
final class CountsEngine {
    let store: StateStore
    let finder = FinderBridge()
    lazy var writer = CommentWriter(store: store, finder: finder)
    let watcher = DirectoryWatcher()
    var onStatus: ((String) -> Void)?
    private(set) var status = "Starting…"
    private var timer: Timer?
    private var locations: [FinderLocation] = []
    private var targets: [URL] = []
    private var pending: [String: Date] = [:]
    private var checked: [String: Date] = [:]
    private var retryAfter: [String: Date] = [:]
    private var busy: (url: URL, cancel: Cancellation)?
    private var listing = false
    private var listDirty = true
    private var listAfter = Date.distantPast
    private var lastPoll = Date.distantPast
    private var lastReconcile = Date.distantPast
    private var sleeping = false
    private var cleaning = false
    private var permissionBlocked = false
    private var nextFinderAttempt = Date.distantPast
    private var visibleRows: [URL] = []
    private var inspectingRows = false
    private(set) var expandedRowsStatus = "Accessibility permission required for expanded rows"
    private var lastReportedRowsStatus = ""
    private var lastReportedRowCount = -1
    private let scans = DispatchQueue(label: "local.macos-utilities.folder-counts.scan", qos: .utility)
    private let discovery = DispatchQueue(label: "local.macos-utilities.folder-counts.discovery", qos: .utility)
    private let accessibility = DispatchQueue(label: "local.macos-utilities.folder-counts.accessibility", qos: .utility)

    init(store: StateStore) {
        self.store = store
        watcher.changed = { [weak self] paths, all in self?.changed(paths: paths, all: all) }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 0.5
        tick()
    }

    func stop() {
        timer?.invalidate(); timer = nil; watcher.stop(); busy?.cancel.cancel()
    }

    private func report(_ message: String) {
        let display = message + (FinderVisibleRows.isAuthorized ? "" : " — allow expanded-row access")
        let changed = status != display || lastReportedRowsStatus != expandedRowsStatus || lastReportedRowCount != visibleRows.count
        status = display; onStatus?(display)
        if changed {
            lastReportedRowsStatus = expandedRowsStatus; lastReportedRowCount = visibleRows.count
            let snapshot: [String: Any] = ["status": display, "updatedAt": Date().timeIntervalSince1970,
                                           "pid": ProcessInfo.processInfo.processIdentifier,
                                           "browsedFolders": targets.count, "paused": store.value.paused,
                                           "visibleRows": visibleRows.count, "expandedRowsStatus": expandedRowsStatus]
            if let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys]) {
                try? StateStore.atomicWrite(data, to: store.directory.appendingPathComponent("runtime.json"))
            }
        }
    }

    func setPaused(_ paused: Bool) throws {
        let previous = store.value.paused
        store.value.paused = paused
        do { try store.save() } catch { store.value.paused = previous; throw error }
        busy?.cancel.cancel()
        watcher.stop(); pending.removeAll(); checked.removeAll(); locations = []; targets = []
        visibleRows = []
        listDirty = true; lastPoll = .distantPast
        report(paused ? "Paused — displayed counts may be stale" : "Resuming…")
        if !paused { refresh() }
    }

    func sleep() { sleeping = true; watcher.stop(); busy?.cancel.cancel() }
    func wake() { sleeping = false; locations = []; refresh() }

    func refresh() {
        permissionBlocked = false
        nextFinderAttempt = .distantPast
        lastPoll = .distantPast; lastReconcile = .distantPast
        retryAfter.removeAll(); checked.removeAll(); listDirty = true
        changed(paths: [], all: true)
        tick()
    }

    private func changed(paths: [String], all: Bool) {
        guard !store.value.paused, !cleaning, !sleeping else { return }
        let due = Date().addingTimeInterval(2)
        listDirty = true; listAfter = due
        for target in targets {
            if all || paths.contains(where: { FolderPolicy.isWithin($0, target.path) || FolderPolicy.isWithin(target.path, $0) }) {
                pending[target.path] = due
                checked.removeValue(forKey: target.path)
                if busy?.url == target { busy?.cancel.cancel() }
            }
        }
    }

    private func tick() {
        guard !cleaning, !sleeping else { return }
        if store.value.paused { report("Paused — displayed counts may be stale"); return }
        guard !permissionBlocked, Date() >= nextFinderAttempt else { return }
        let now = Date()
        let finderIsActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        if now.timeIntervalSince(lastPoll) >= (finderIsActive ? 3 : 10) {
            lastPoll = now
            do {
                let current = try finder.locations()
                // Also repair a hidden Comments column while this helper is enabled.
                for location in current { try finder.showColumn(location) }
                if current != locations {
                    locations = current
                    visibleRows = []
                    busy?.cancel.cancel()
                    targets = []; pending.removeAll(); checked.removeAll()
                    listDirty = true; listAfter = now
                    // Subscribe BEFORE scanning so concurrent changes invalidate results.
                    let paths = Array(Set(current.filter { FolderPolicy.eligible($0.url, stateDirectory: store.directory) }.map { $0.url.path }))
                    if !watcher.start(paths: paths) { report("Change watcher unavailable; using periodic reconciliation") }
                }
                inspectRows()
            } catch {
                report(error.localizedDescription)
                // Do not repeatedly ask for denied Automation permission.
                permissionBlocked = error.localizedDescription.contains("Automation")
                nextFinderAttempt = now.addingTimeInterval(30)
                return
            }
        }
        // Correct missed events, changed permissions, and cached partial results.
        if now.timeIntervalSince(lastReconcile) >= 300 {
            lastReconcile = now; listDirty = true
            for target in targets where pending[target.path] == nil { pending[target.path] = now }
        }
        if listDirty && !listing && now >= listAfter { discover() }
        guard busy == nil, !listing else { return }
        if let target = targets.first(where: { url in
            guard let due = pending[url.path] else { return false }
            return due <= now && (retryAfter[url.path] ?? .distantPast) <= now
        }) {
            pending.removeValue(forKey: target.path)
            beginScan(target)
        } else if pending.isEmpty {
            report(targets.isEmpty ? "Waiting for folders in a Finder List-view window" : "Up to date — \(targets.count) browsed folders")
        }
    }

    /// Expansion/collapse/scroll changes are UI events, not filesystem events.
    /// Poll row visibility alongside Finder locations, independently of rescans.
    private func inspectRows() {
        guard !inspectingRows else { return }
        inspectingRows = true
        let snapshot = locations
        accessibility.async { [weak self] in
            let result = FinderVisibleRows().read(locations: snapshot)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.inspectingRows = false
                guard snapshot == self.locations, !self.store.value.paused, !self.sleeping, !self.cleaning else { return }
                self.expandedRowsStatus = result.access
                if result.urls != self.visibleRows {
                    self.visibleRows = result.urls
                    self.listDirty = true; self.listAfter = Date()
                }
            }
        }
    }

    func inspectRowsForDiagnostics() {
        let snapshot = locations
        let directory = store.directory
        accessibility.async {
            let result = FinderVisibleRows().read(locations: snapshot, diagnostics: true)
            let report: [String: Any] = ["access": result.access, "urls": result.urls.map { $0.path },
                                         "diagnostics": result.diagnostics, "updatedAt": Date().timeIntervalSince1970]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? StateStore.atomicWrite(data, to: directory.appendingPathComponent("finder-rows-debug.json"))
            }
        }
    }

    private func discover() {
        listing = true; listDirty = false
        let snapshot = locations
        let rowSnapshot = visibleRows
        let stateDirectory = store.directory
        discovery.async { [weak self] in
            var found: [URL] = []
            var seen = Set<String>()
            for location in snapshot where FolderPolicy.eligible(location.url, stateDirectory: stateDirectory) {
                // Lists the immediate folder rows in each open window, not the
                // whole disk. Offscreen rows are included; closed tabs are not.
                guard let children = try? FileManager.default.contentsOfDirectory(at: location.url,
                    includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
                for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    if FolderPolicy.eligible(child, stateDirectory: stateDirectory), seen.insert(child.path).inserted { found.append(child) }
                }
            }
            let eligibleRows = rowSnapshot.filter { url in
                snapshot.contains(where: { FolderPolicy.eligible($0.url, stateDirectory: stateDirectory) && FinderRowScope.contains(url, in: $0.url) })
                    && FolderPolicy.eligible(url, stateDirectory: stateDirectory)
            }
            let discovered = FinderRowScope.prioritize(visible: eligibleRows, topLevel: found)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.listing = false
                guard snapshot == self.locations, rowSnapshot == self.visibleRows,
                      !self.store.value.paused, !self.cleaning, !self.sleeping else { return }
                self.targets = discovered
                let wanted = Set(discovered.map { $0.path })
                self.pending = self.pending.filter { wanted.contains($0.key) }
                self.checked = self.checked.filter { wanted.contains($0.key) }
                self.retryAfter = self.retryAfter.filter { wanted.contains($0.key) }
                if let running = self.busy, !wanted.contains(running.url.path) { running.cancel.cancel() }
                for target in discovered where self.checked[target.path] == nil && self.pending[target.path] == nil && self.busy?.url != target {
                    self.pending[target.path] = Date()
                }
            }
        }
    }

    private func beginScan(_ url: URL) {
        let cancellation = Cancellation()
        busy = (url, cancellation)
        report("Counting \(url.lastPathComponent)…")
        scans.async { [weak self] in
            let result: Result<(CountResult, FileIdentity), Error> = Result {
                let identity = try FileIdentity.read(url)
                let count = try FolderScanner.scan(url, cancellation: cancellation)
                return (count, identity)
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.busy = nil
                guard !cancellation.isCancelled, !self.store.value.paused, !self.sleeping, !self.cleaning,
                      self.targets.contains(url) else { return }
                do {
                    let (count, identity) = try result.get()
                    guard FolderPolicy.eligible(url, stateDirectory: self.store.directory) else { return }
                    try self.writer.write(count, to: url, identity: identity)
                    self.checked[url.path] = Date()
                    self.retryAfter[url.path] = Date().addingTimeInterval(count.complete ? 0 : 300)
                    self.report(count.complete ? "Updated \(url.lastPathComponent)" : "Partial count: \(url.lastPathComponent) — \(count.reason ?? "scan limit")")
                } catch {
                    self.retryAfter[url.path] = Date().addingTimeInterval(300)
                    self.pending[url.path] = Date().addingTimeInterval(300)
                    self.report(error.localizedDescription)
                }
            }
        }
    }

    /// Cleanup is opt-in, works only from our journal, and keeps unresolved entries.
    /// One record per run-loop turn keeps the menu responsive between Apple events.
    func removeComments(completion: @escaping (Int) -> Void) {
        guard !cleaning else { return }
        do { try setPaused(true) } catch { report(error.localizedDescription); completion(store.value.records.count); return }
        cleaning = true
        let keys = Array(store.value.records.keys)
        func next(_ index: Int) {
            if index == keys.count {
                cleaning = false
                let remaining = store.value.records.count
                report(remaining == 0 ? "Counts removed; helper paused" : "\(remaining) comments could not be restored; recovery records retained")
                completion(remaining)
                return
            }
            do { try writer.restore(key: keys[index]) } catch { report(error.localizedDescription) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { next(index + 1) }
        }
        next(0)
    }
}
