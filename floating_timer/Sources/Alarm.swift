import AppKit

/// Rings a system alert sound repeatedly until stopped or the repeat budget
/// runs out (about a minute), so a forgotten alarm does not ring forever.
final class AlarmPlayer {
    private static let interval: TimeInterval = 2
    private static let maxRings = 30

    private var timer: Timer?
    private var sound: NSSound?
    private var ringsLeft = 0

    /// Alert sounds installed on this Mac, by name, without duplicates.
    static var availableSounds: [String] {
        let folders = [
            URL(fileURLWithPath: "/System/Library/Sounds"),
            URL(fileURLWithPath: "/Library/Sounds"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds"),
        ]
        var names = Set<String>()
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where ["aiff", "aif", "wav", "caf", "m4a", "mp3"].contains(file.pathExtension.lowercased()) {
                names.insert(file.deletingPathExtension().lastPathComponent)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var isRinging: Bool { timer != nil }

    /// An empty name means a silent alarm: the window still flashes.
    func start(named name: String) {
        stop()
        guard !name.isEmpty else { return }
        sound = NSSound(named: name)
        ringsLeft = AlarmPlayer.maxRings
        ring()
        let timer = Timer(timeInterval: AlarmPlayer.interval, repeats: true) { [weak self] _ in
            self?.ring()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func preview(named name: String) {
        guard !isRinging, !name.isEmpty else { return }
        sound?.stop()
        sound = NSSound(named: name)
        sound?.play()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        sound?.stop()
        sound = nil
        ringsLeft = 0
    }

    private func ring() {
        guard ringsLeft > 0 else {
            timer?.invalidate()
            timer = nil
            return
        }
        ringsLeft -= 1
        if let sound {
            sound.stop()
            sound.play()
        } else {
            // The chosen sound is no longer installed: fall back to the alert beep.
            NSSound.beep()
        }
    }
}
