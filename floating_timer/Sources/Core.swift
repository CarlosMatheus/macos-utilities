import Foundation

// Pure timing logic: no AppKit, no real clock. Everything takes "now" as a
// number of seconds from an arbitrary origin, so tests can drive time by hand.

enum TimerMode: String {
    case stopwatch
    case countdown
}

enum Limits {
    static let minDuration: TimeInterval = 1
    static let maxDuration: TimeInterval = 99 * 3600 + 59 * 60 + 59
    static let defaultDuration: TimeInterval = 5 * 60
}

/// Seconds since boot, including time the Mac spent asleep, and unaffected by
/// wall-clock changes (time zone, NTP, manual edits).
enum MonotonicClock {
    static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}

struct Stopwatch: Equatable {
    private(set) var accumulated: TimeInterval = 0
    private(set) var startedAt: TimeInterval?

    var isRunning: Bool { startedAt != nil }
    var isZero: Bool { accumulated == 0 && startedAt == nil }

    func elapsed(at now: TimeInterval) -> TimeInterval {
        guard let startedAt else { return accumulated }
        return accumulated + max(0, now - startedAt)
    }

    mutating func start(at now: TimeInterval) {
        guard startedAt == nil else { return }
        startedAt = now
    }

    mutating func pause(at now: TimeInterval) {
        guard startedAt != nil else { return }
        accumulated = elapsed(at: now)
        startedAt = nil
    }

    mutating func toggle(at now: TimeInterval) {
        if isRunning { pause(at: now) } else { start(at: now) }
    }

    mutating func reset() {
        accumulated = 0
        startedAt = nil
    }
}

struct Countdown: Equatable {
    enum State: Equatable {
        case idle
        case running(endsAt: TimeInterval)
        case paused(remaining: TimeInterval)
        case finished
    }

    /// The configured length. Reset always returns to this value.
    private(set) var duration: TimeInterval
    private(set) var state: State = .idle

    init(duration: TimeInterval) {
        self.duration = Countdown.clamp(duration)
    }

    static func clamp(_ duration: TimeInterval) -> TimeInterval {
        guard duration.isFinite else { return Limits.defaultDuration }
        return min(max(duration.rounded(), Limits.minDuration), Limits.maxDuration)
    }

    var isIdle: Bool { state == .idle }
    var isFinished: Bool { state == .finished }
    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }
    var isPaused: Bool {
        if case .paused = state { return true }
        return false
    }

    func remaining(at now: TimeInterval) -> TimeInterval {
        switch state {
        case .idle: return duration
        case .running(let endsAt): return max(0, endsAt - now)
        case .paused(let remaining): return remaining
        case .finished: return 0
        }
    }

    /// Moves a running countdown to `.finished` once its end has passed.
    /// Returns true exactly once: on the call that makes that transition.
    mutating func update(at now: TimeInterval) -> Bool {
        if case .running(let endsAt) = state, now >= endsAt {
            state = .finished
            return true
        }
        return false
    }

    mutating func start(at now: TimeInterval) {
        switch state {
        case .idle: state = .running(endsAt: now + duration)
        case .paused(let remaining): state = .running(endsAt: now + remaining)
        case .running, .finished: break
        }
    }

    mutating func pause(at now: TimeInterval) {
        guard case .running(let endsAt) = state else { return }
        let remaining = endsAt - now
        // An expired countdown is left for update(at:) so the alarm still fires.
        guard remaining > 0 else { return }
        state = .paused(remaining: remaining)
    }

    /// Start or resume, pause, or (when the alarm is ringing) dismiss.
    mutating func toggle(at now: TimeInterval) {
        switch state {
        case .idle, .paused: start(at: now)
        case .running: pause(at: now)
        case .finished: reset()
        }
    }

    mutating func reset() {
        state = .idle
    }

    mutating func setDuration(_ newDuration: TimeInterval) {
        duration = Countdown.clamp(newDuration)
        state = .idle
    }

    /// Adds or removes time. Idle: changes the configured duration. Running or
    /// paused: changes only the time left. Finished: a positive amount restarts
    /// the countdown with that much time (a snooze). A change that would leave
    /// less than one second, or exceed the maximum, is ignored.
    @discardableResult
    mutating func adjust(by delta: TimeInterval, at now: TimeInterval) -> Bool {
        func allowed(_ value: TimeInterval) -> Bool {
            value >= Limits.minDuration && value <= Limits.maxDuration
        }
        switch state {
        case .idle:
            guard allowed(duration + delta) else { return false }
            duration += delta
        case .running(let endsAt):
            guard allowed(endsAt - now + delta) else { return false }
            state = .running(endsAt: endsAt + delta)
        case .paused(let remaining):
            guard allowed(remaining + delta) else { return false }
            state = .paused(remaining: remaining + delta)
        case .finished:
            guard allowed(delta) else { return false }
            state = .running(endsAt: now + delta)
        }
        return true
    }
}

/// Microwave-style duration typing: digits shift in from the right as HHMMSS,
/// so "5", "0", "0" reads 05:00 and "9", "0" reads 00:90 (ninety seconds).
struct DurationEntry: Equatable {
    static let maxDigits = 6
    private(set) var digits = ""

    var isEmpty: Bool { digits.isEmpty }

    @discardableResult
    mutating func append(_ digit: Int) -> Bool {
        guard (0...9).contains(digit), digits.count < DurationEntry.maxDigits else { return false }
        if digits.isEmpty && digit == 0 { return false }
        digits.append(String(digit))
        return true
    }

    mutating func deleteLast() {
        if !digits.isEmpty { digits.removeLast() }
    }

    private var fields: (hours: Int, minutes: Int, seconds: Int) {
        let padded = String(repeating: "0", count: DurationEntry.maxDigits - digits.count) + digits
        let value = Int(padded) ?? 0
        return (value / 10_000, (value / 100) % 100, value % 100)
    }

    /// Total seconds, unclamped: fields may overflow (90 seconds, 75 minutes).
    var seconds: TimeInterval {
        let f = fields
        return TimeInterval(f.hours * 3600 + f.minutes * 60 + f.seconds)
    }

    /// The digits exactly as typed, laid out as a clock.
    var display: String {
        let f = fields
        if digits.count > 4 {
            return String(format: "%d:%02d:%02d", f.hours, f.minutes, f.seconds)
        }
        return String(format: "%02d:%02d", f.minutes, f.seconds)
    }
}

enum TimeFormat {
    /// "MM:SS" below one hour, "H:MM:SS" from one hour up.
    static func clock(_ totalSeconds: Int) -> String {
        let total = max(0, totalSeconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// Elapsed time truncated to tenths: the clock part and a ".t" fraction.
    static func stopwatch(_ elapsed: TimeInterval) -> (main: String, fraction: String) {
        let tenths = Int((max(0, elapsed) * 10 + 1e-6).rounded(.down))
        return (clock(tenths / 10), ".\(tenths % 10)")
    }

    /// Remaining time rounded up, so a fresh 5:00 shows 05:00 and the display
    /// reaches 00:00 at the moment the countdown ends.
    static func countdown(_ remaining: TimeInterval) -> String {
        clock(Int((max(0, remaining) - 1e-6).rounded(.up)))
    }
}

struct DisplayState: Equatable {
    enum Style: Equatable {
        case idle, running, paused, entry, finished
    }
    var main: String
    var fraction: String
    var style: Style

    var text: String { main + fraction }
}

/// One stopwatch and one countdown that run independently, plus the typing
/// buffer. The window shows whichever one `mode` selects.
final class TimerEngine {
    private(set) var mode: TimerMode
    private(set) var stopwatch = Stopwatch()
    private(set) var countdown: Countdown
    private(set) var entry: DurationEntry?
    private let clock: () -> TimeInterval

    /// Called once each time the countdown reaches zero.
    var onFinish: (() -> Void)?

    init(mode: TimerMode = .stopwatch,
         duration: TimeInterval = Limits.defaultDuration,
         clock: @escaping () -> TimeInterval = MonotonicClock.now) {
        self.mode = mode
        self.countdown = Countdown(duration: duration)
        self.clock = clock
    }

    var isAlarmActive: Bool { countdown.isFinished }
    var isEnteringDuration: Bool { entry != nil }

    /// How often the display needs refreshing, or nil when nothing is moving.
    var tickInterval: TimeInterval? {
        if mode == .stopwatch && stopwatch.isRunning { return 0.05 }
        if countdown.isRunning || countdown.isFinished { return 0.1 }
        return nil
    }

    /// Advances the countdown to the present. Call from the display tick; every
    /// action below also calls it first so no action can skip past the alarm.
    func sync() {
        if countdown.update(at: clock()) {
            entry = nil
            mode = .countdown
            onFinish?()
        }
    }

    /// Space: start, pause, resume, dismiss the alarm, or commit typed digits
    /// and start them.
    func toggle() {
        sync()
        if entry != nil {
            commitEntry()
            countdown.start(at: clock())
            return
        }
        switch mode {
        case .stopwatch: stopwatch.toggle(at: clock())
        case .countdown: countdown.toggle(at: clock())
        }
    }

    func reset() {
        sync()
        entry = nil
        switch mode {
        case .stopwatch: stopwatch.reset()
        case .countdown: countdown.reset()
        }
    }

    func setMode(_ newMode: TimerMode) {
        sync()
        entry = nil
        mode = newMode
    }

    func switchMode() {
        setMode(mode == .stopwatch ? .countdown : .stopwatch)
    }

    /// Picks a preset: shows the timer, ready to start at that length.
    func setDuration(_ duration: TimeInterval) {
        sync()
        entry = nil
        mode = .countdown
        countdown.setDuration(duration)
    }

    @discardableResult
    func adjust(by delta: TimeInterval) -> Bool {
        sync()
        guard mode == .countdown, entry == nil else { return false }
        return countdown.adjust(by: delta, at: clock())
    }

    @discardableResult
    func typeDigit(_ digit: Int) -> Bool {
        sync()
        guard mode == .countdown else { return false }
        var buffer = entry ?? DurationEntry()
        guard buffer.append(digit) else { return false }
        entry = buffer
        return true
    }

    func deleteDigit() {
        guard var buffer = entry else { return }
        buffer.deleteLast()
        entry = buffer.isEmpty ? nil : buffer
    }

    func cancelEntry() {
        entry = nil
    }

    /// Return: make the typed digits the new duration without starting.
    @discardableResult
    func commitEntry() -> Bool {
        sync()
        guard let buffer = entry else { return false }
        entry = nil
        countdown.setDuration(buffer.seconds)
        return true
    }

    func display() -> DisplayState {
        let now = clock()
        if let entry {
            return DisplayState(main: entry.display, fraction: "", style: .entry)
        }
        switch mode {
        case .stopwatch:
            let parts = TimeFormat.stopwatch(stopwatch.elapsed(at: now))
            let style: DisplayState.Style =
                stopwatch.isRunning ? .running : (stopwatch.isZero ? .idle : .paused)
            return DisplayState(main: parts.main, fraction: parts.fraction, style: style)
        case .countdown:
            let style: DisplayState.Style
            switch countdown.state {
            case .idle: style = .idle
            case .running: style = .running
            case .paused: style = .paused
            case .finished: style = .finished
            }
            return DisplayState(main: TimeFormat.countdown(countdown.remaining(at: now)),
                                fraction: "", style: style)
        }
    }
}

/// Preferences that survive a relaunch. Running state is deliberately not
/// saved: quitting the app stops the stopwatch and the timer.
final class Settings {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var mode: TimerMode {
        get { TimerMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .stopwatch }
        set { defaults.set(newValue.rawValue, forKey: "mode") }
    }

    var timerDuration: TimeInterval {
        get {
            guard defaults.object(forKey: "timerDuration") != nil else { return Limits.defaultDuration }
            return Countdown.clamp(defaults.double(forKey: "timerDuration"))
        }
        set { defaults.set(Countdown.clamp(newValue), forKey: "timerDuration") }
    }

    var floatsOnTop: Bool {
        get { defaults.object(forKey: "floatsOnTop") == nil ? true : defaults.bool(forKey: "floatsOnTop") }
        set { defaults.set(newValue, forKey: "floatsOnTop") }
    }

    /// Name of a system alert sound, or an empty string for a silent alarm.
    var soundName: String {
        get { defaults.string(forKey: "soundName") ?? "Glass" }
        set { defaults.set(newValue, forKey: "soundName") }
    }
}
