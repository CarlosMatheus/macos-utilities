import AppKit
import ApplicationServices

struct VisibleFolderRows {
    var urls: [URL] = []
    var access = "Accessibility permission required for expanded rows"
    var diagnostics: [String] = []
}

enum FinderRowScope {
    /// Never derive filesystem paths from displayed names, which may be truncated
    /// or localized. Only local file URLs belonging to a known Finder root count.
    static func fileURL(_ value: Any?) -> URL? {
        let url: URL?
        if let value = value as? URL { url = value }
        else if let value = value as? String { url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(string: value) }
        else { url = nil }
        guard let candidate = url, candidate.isFileURL,
              candidate.host == nil || candidate.host == "" || candidate.host == "localhost" else { return nil }
        return ((candidate as NSURL).filePathURL ?? candidate).standardizedFileURL
    }

    static func contains(_ candidate: URL, in root: URL) -> Bool {
        let path = candidate.standardizedFileURL.path
        let parent = root.standardizedFileURL.path
        return path != parent && FolderPolicy.isWithin(path, parent)
    }

    /// Visible rows, including nested ones, take precedence over offscreen
    /// top-level folders. Keeping this stable prevents needless recounts.
    static func prioritize(visible: [URL], topLevel: [URL]) -> [URL] {
        var seen = Set<String>()
        return (visible + topLevel).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}

enum FinderWindowMatcher {
    /// AXDocument is optional and is not a reliable window target in Finder.
    /// Match metadata against actual AppleScript windows; never turn a title
    /// into a filesystem path or guess between different roots.
    static func root(document: URL?, title: String, frame: CGRect?, locations: [FinderLocation]) -> URL? {
        func uniqueRoot(_ matches: [FinderLocation]) -> URL? {
            guard let first = matches.first,
                  Set(matches.map { $0.url.standardizedFileURL.path }).count == 1 else { return nil }
            return first.url
        }
        if let frame = frame {
            let matches = locations.filter { location in
                guard let other = location.bounds else { return false }
                return abs(frame.minX - other.minX) <= 2 && abs(frame.minY - other.minY) <= 2
                    && abs(frame.width - other.width) <= 2 && abs(frame.height - other.height) <= 2
            }
            if !matches.isEmpty { return uniqueRoot(matches) }
        }
        if let document = document,
           let root = uniqueRoot(locations.filter { $0.url.standardizedFileURL.path == document.standardizedFileURL.path }) {
            return root
        }
        return title.isEmpty ? nil : uniqueRoot(locations.filter { $0.title == title })
    }
}

/// Read-only Accessibility access, scoped to Finder's known List-view windows.
/// Runs on a utility queue: slow/hung AX messages never block the app's menu.
final class FinderVisibleRows {
    static var isAuthorized: Bool { AXIsProcessTrusted() }
    static var permissionName: String {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? "Device Control and Data Access" : "Accessibility"
    }

    static func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private var deadline = 0.0
    private var calls = 0
    private var diagnostic: [String] = []
    private var collectDiagnostics = false
    private var exhausted: Bool { calls >= 4000 || ProcessInfo.processInfo.systemUptime >= deadline }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard !exhausted else { return nil }
        calls += 1
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func elements(_ element: AXUIElement, _ name: String, limit: Int = 256) -> [AXUIElement]? {
        guard !exhausted else { return nil }
        calls += 1
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(element, name as CFString, &count) == .success else { return nil }
        if count == 0 { return [] }
        calls += 1
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(element, name as CFString, 0, min(count, limit), &values) == .success else { return nil }
        return values as? [AXUIElement]
    }

    private func log(_ value: String) {
        if collectDiagnostics && diagnostic.count < 160 { diagnostic.append(value) }
    }

    private func describe(_ element: AXUIElement, role: String) {
        guard collectDiagnostics, diagnostic.count < 160, !exhausted else { return }
        calls += 1
        var names: CFArray?
        if AXUIElementCopyAttributeNames(element, &names) == .success {
            log("\(role): \((names as? [String] ?? []).joined(separator: ", "))")
        }
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    func read(locations: [FinderLocation], diagnostics: Bool = false) -> VisibleFolderRows {
        guard Self.isAuthorized else { return VisibleFolderRows(access: "Allow Folder Counts in \(Self.permissionName) for expanded rows") }
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        calls = 0; diagnostic = []; collectDiagnostics = diagnostics
        var output = VisibleFolderRows(access: "Expanded-row access enabled")
        guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return output }
        let application = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.15)
        for location in locations {
            log("Finder window \(location.windowID): title=\(location.title), root=\(location.url.path), bounds=\(String(describing: location.bounds))")
        }
        var seen = Set<String>()
        var matchedWindows = 0
        var outlines = 0
        var exposedRows = 0
        for window in elements(application, kAXWindowsAttribute, limit: 32) ?? [] {
            guard !exhausted else { break }
            if (attribute(window, kAXMinimizedAttribute) as? NSNumber)?.boolValue == true { continue }
            let document = attribute(window, kAXDocumentAttribute)
            let title = attribute(window, kAXTitleAttribute) as? String ?? ""
            let bounds = frame(window)
            log("AX window: title=\(title), document=\(String(describing: document)), bounds=\(String(describing: bounds))")
            guard let root = FinderWindowMatcher.root(document: FinderRowScope.fileURL(document), title: title,
                                                      frame: bounds, locations: locations) else {
                describe(window, role: "Unmatched window"); continue
            }
            matchedWindows += 1
            // Search containers only. Never walk entire row trees while looking
            // for outlines, or inspect toolbar/sidebar controls as file rows.
            var containers: [(AXUIElement, Int)] = [(window, 0)]
            var visitedContainers = 0
            while !containers.isEmpty && !exhausted && visitedContainers < 160 {
                let (element, depth) = containers.removeFirst()
                visitedContainers += 1
                let role = attribute(element, kAXRoleAttribute) as? String ?? ""
                if role == kAXOutlineRole {
                    let subrole = attribute(element, kAXSubroleAttribute) as? String ?? ""
                    if subrole == "AXSourceList" { continue }
                    outlines += 1
                    describe(element, role: role)
                    let rows = elements(element, kAXVisibleRowsAttribute, limit: 512)
                        ?? elements(element, kAXRowsAttribute, limit: 512) ?? []
                    exposedRows += rows.count
                    log("Outline exposes \(rows.count) rows")
                    for row in rows {
                        guard !exhausted else { break }
                        for url in urls(in: row) where FinderRowScope.contains(url, in: root) {
                            if seen.insert(url.path).inserted { output.urls.append(url) }
                        }
                    }
                    continue
                }
                if depth < 10 && role != kAXRowRole && role != kAXToolbarRole && role != kAXMenuRole {
                    containers += (elements(element, kAXChildrenAttribute) ?? []).map { ($0, depth + 1) }
                }
            }
        }
        if exhausted { output.access = "Expanded-row inspection reached its time/work budget; will retry" }
        else if !locations.isEmpty && (matchedWindows == 0 || outlines == 0) {
            output.access = "Finder did not expose a matching file outline; using top-level folders"
        } else if exposedRows > 0 && output.urls.isEmpty {
            output.access = "Finder exposed rows without usable file paths; using top-level folders"
        }
        log("Matched windows: \(matchedWindows); outlines: \(outlines); file URLs: \(output.urls.count); AX calls: \(calls)")
        output.diagnostics = diagnostic
        return output
    }

    private func urls(in row: AXUIElement) -> [URL] {
        var queue: [(AXUIElement, Int)] = [(row, 0)]
        var found: [URL] = []
        var inspected = 0
        while !queue.isEmpty && !exhausted && inspected < 48 {
            let (element, depth) = queue.removeFirst()
            inspected += 1
            if let url = FinderRowScope.fileURL(attribute(element, kAXURLAttribute))
                ?? FinderRowScope.fileURL(attribute(element, kAXFilenameAttribute)) {
                found.append(url)
                continue
            }
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            describe(element, role: role)
            // Only walk this row's cells/text/image elements, not disclosed rows
            // returned via relationships or another row's parent links.
            if depth < 4 {
                queue += (elements(element, kAXChildrenAttribute, limit: 16) ?? []).map { ($0, depth + 1) }
            }
        }
        return found
    }
}
