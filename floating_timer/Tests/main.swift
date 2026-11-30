import Foundation

// Offline tests for the timing logic. Time is a plain variable advanced by
// hand: nothing here sleeps, opens a window, or plays a sound.

struct Failure: Error, CustomStringConvertible {
    let description: String
}

var passed = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw Failure(description: "Assertion: " + message) }
}
func equal<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "") throws {
    guard actual == expected else {
        throw Failure(description: "Expected \(expected), got \(actual). \(message)")
    }
}
func close(_ actual: TimeInterval, _ expected: TimeInterval, _ message: String = "") throws {
    guard abs(actual - expected) < 1e-6 else {
        throw Failure(description: "Expected \(expected), got \(actual). \(message)")
    }
}
func test(_ name: String, _ body: () throws -> Void) {
    do { try body(); passed += 1; print("PASS \(name)") }
    catch { fputs("FAIL \(name): \(error)\n", stderr); exit(1) }
}

/// An engine wired to a clock the test moves forward explicitly.
final class Rig {
    var now: TimeInterval = 1000
    var finishes = 0
    let engine: TimerEngine

    init(mode: TimerMode = .countdown, duration: TimeInterval = 300) {
        var read: () -> TimeInterval = { 0 }
        engine = TimerEngine(mode: mode, duration: duration, clock: { read() })
        read = { [unowned self] in self.now }
        engine.onFinish = { [unowned self] in self.finishes += 1 }
    }

    func advance(_ seconds: TimeInterval) {
        now += seconds
        engine.sync()
    }

    var text: String { engine.display().text }
    var style: DisplayState.Style { engine.display().style }

    func type(_ digits: String) {
        for character in digits { engine.typeDigit(Int(String(character))!) }
    }
}

// MARK: Stopwatch

test("stopwatch starts at zero and counts only while running") {
    var watch = Stopwatch()
    try check(watch.isZero, "fresh stopwatch is zero")
    try close(watch.elapsed(at: 50), 0)
    watch.start(at: 100)
    try check(watch.isRunning, "running after start")
    try close(watch.elapsed(at: 112.5), 12.5)
    watch.pause(at: 112.5)
    try check(!watch.isRunning, "stopped after pause")
    try close(watch.elapsed(at: 500), 12.5, "paused time does not grow")
}

test("stopwatch accumulates across several runs") {
    var watch = Stopwatch()
    watch.start(at: 0); watch.pause(at: 10)
    watch.start(at: 100); watch.pause(at: 105)
    watch.toggle(at: 200)
    try close(watch.elapsed(at: 202), 17)
    watch.toggle(at: 202)
    try close(watch.elapsed(at: 999), 17)
}

test("stopwatch ignores a repeated start or pause") {
    var watch = Stopwatch()
    watch.start(at: 10)
    watch.start(at: 20)
    try close(watch.elapsed(at: 30), 20, "second start must not move the origin")
    watch.pause(at: 30)
    watch.pause(at: 40)
    try close(watch.elapsed(at: 50), 20)
}

test("stopwatch reset clears a running or paused stopwatch") {
    var watch = Stopwatch()
    watch.start(at: 0)
    watch.reset()
    try check(watch.isZero && !watch.isRunning, "reset while running")
    watch.start(at: 5); watch.pause(at: 9); watch.reset()
    try check(watch.isZero, "reset while paused")
}

test("stopwatch never reports negative time if the clock steps back") {
    var watch = Stopwatch()
    watch.start(at: 100)
    try close(watch.elapsed(at: 90), 0)
}

// MARK: Countdown

test("countdown counts down, pauses, and resumes") {
    var timer = Countdown(duration: 60)
    try check(timer.isIdle, "starts idle")
    try close(timer.remaining(at: 0), 60)
    timer.start(at: 100)
    try close(timer.remaining(at: 130), 30)
    timer.pause(at: 130)
    try check(timer.isPaused, "paused")
    try close(timer.remaining(at: 900), 30, "paused time does not shrink")
    timer.start(at: 1000)
    try close(timer.remaining(at: 1010), 20)
}

test("countdown reports finishing exactly once") {
    var timer = Countdown(duration: 10)
    timer.start(at: 0)
    try check(!timer.update(at: 9.99), "not finished early")
    try check(timer.update(at: 10), "finishes at the deadline")
    try check(timer.isFinished, "state is finished")
    try check(!timer.update(at: 11), "second update stays quiet")
    try close(timer.remaining(at: 50), 0)
}

test("countdown that expired during sleep still finishes on the next update") {
    var timer = Countdown(duration: 10)
    timer.start(at: 0)
    timer.pause(at: 5000)
    try check(timer.isRunning, "pause after expiry must not swallow the alarm")
    try check(timer.update(at: 5000), "alarm fires")
}

test("countdown toggle dismisses a finished alarm back to the set duration") {
    var timer = Countdown(duration: 10)
    timer.start(at: 0)
    _ = timer.update(at: 10)
    timer.toggle(at: 11)
    try check(timer.isIdle, "dismissed")
    try close(timer.remaining(at: 11), 10)
}

test("countdown reset returns to the configured duration") {
    var timer = Countdown(duration: 90)
    timer.start(at: 0)
    timer.adjust(by: 60, at: 10)
    timer.reset()
    try check(timer.isIdle, "idle after reset")
    try close(timer.remaining(at: 20), 90, "extension does not change the preset")
}

test("countdown durations are clamped to whole seconds within limits") {
    try close(Countdown(duration: 0).duration, 1)
    try close(Countdown(duration: -50).duration, 1)
    try close(Countdown(duration: 12.4).duration, 12)
    try close(Countdown(duration: 1e9).duration, Limits.maxDuration)
    try close(Countdown(duration: .nan).duration, Limits.defaultDuration)
    try close(Countdown(duration: .infinity).duration, Limits.defaultDuration)
}

test("countdown adjust while idle edits the duration and refuses to reach zero") {
    var timer = Countdown(duration: 60)
    try check(timer.adjust(by: 60, at: 0), "add a minute")
    try close(timer.duration, 120)
    try check(timer.adjust(by: -60, at: 0), "remove a minute")
    try check(!timer.adjust(by: -60, at: 0), "cannot go to zero")
    try close(timer.duration, 60)
    try check(timer.adjust(by: -50, at: 0), "ten seconds is fine")
    try check(!timer.adjust(by: -10, at: 0), "zero is refused")
    try close(timer.duration, 10)
}

test("countdown adjust respects the maximum") {
    var timer = Countdown(duration: Limits.maxDuration - 30)
    try check(!timer.adjust(by: 60, at: 0), "over the maximum")
    try check(timer.adjust(by: 30, at: 0), "exactly the maximum")
    try close(timer.duration, Limits.maxDuration)
}

test("countdown adjust while running or paused changes only the time left") {
    var timer = Countdown(duration: 60)
    timer.start(at: 0)
    try check(timer.adjust(by: 60, at: 10), "extend while running")
    try close(timer.remaining(at: 10), 110)
    try check(!timer.adjust(by: -120, at: 10), "cannot remove more than is left")
    timer.pause(at: 20)
    try check(timer.adjust(by: -60, at: 20), "shorten while paused")
    try close(timer.remaining(at: 20), 40)
    try close(timer.duration, 60, "preset untouched")
}

test("countdown adjust on a finished alarm snoozes") {
    var timer = Countdown(duration: 5)
    timer.start(at: 0)
    _ = timer.update(at: 5)
    try check(!timer.adjust(by: -60, at: 6), "negative snooze is meaningless")
    try check(timer.isFinished, "still ringing")
    try check(timer.adjust(by: 60, at: 6), "snooze a minute")
    try check(timer.isRunning, "running again")
    try close(timer.remaining(at: 6), 60)
    try close(timer.duration, 5)
}

// MARK: Duration typing

test("typed digits shift in from the right") {
    var entry = DurationEntry()
    try check(entry.isEmpty, "starts empty")
    entry.append(5)
    try equal(entry.display, "00:05")
    entry.append(0); entry.append(0)
    try equal(entry.display, "05:00")
    try close(entry.seconds, 300)
    entry.append(0); entry.append(0)
    try equal(entry.display, "5:00:00")
    try close(entry.seconds, 5 * 3600)
}

test("typed fields may overflow and still add up") {
    var entry = DurationEntry()
    entry.append(9); entry.append(0)
    try equal(entry.display, "00:90")
    try close(entry.seconds, 90)
    entry.append(0); entry.append(0)
    try equal(entry.display, "90:00")
    try close(entry.seconds, 5400)
}

test("typing rejects a leading zero, non-digits, and a seventh digit") {
    var entry = DurationEntry()
    try check(!entry.append(0), "leading zero")
    try check(!entry.append(10) && !entry.append(-1), "out of range")
    for digit in [1, 2, 3, 4, 5, 6] { try check(entry.append(digit), "digit \(digit)") }
    try check(!entry.append(7), "seventh digit")
    try equal(entry.display, "12:34:56")
    try close(entry.seconds, 12 * 3600 + 34 * 60 + 56)
}

test("delete removes the last typed digit") {
    var entry = DurationEntry()
    entry.append(1); entry.append(2); entry.append(3)
    entry.deleteLast()
    try equal(entry.display, "00:12")
    entry.deleteLast(); entry.deleteLast(); entry.deleteLast()
    try check(entry.isEmpty, "empty, and deleting further is harmless")
}

// MARK: Formatting

test("clock formatting switches to hours at one hour") {
    try equal(TimeFormat.clock(0), "00:00")
    try equal(TimeFormat.clock(59), "00:59")
    try equal(TimeFormat.clock(600), "10:00")
    try equal(TimeFormat.clock(3599), "59:59")
    try equal(TimeFormat.clock(3600), "1:00:00")
    try equal(TimeFormat.clock(359_999), "99:59:59")
    try equal(TimeFormat.clock(-5), "00:00")
}

test("stopwatch formatting truncates to tenths") {
    func text(_ elapsed: TimeInterval) -> String {
        let parts = TimeFormat.stopwatch(elapsed)
        return parts.main + parts.fraction
    }
    try equal(text(0), "00:00.0")
    try equal(text(0.09), "00:00.0")
    try equal(text(0.1), "00:00.1")
    try equal(text(0.3), "00:00.3")
    try equal(text(59.99), "00:59.9")
    try equal(text(83.45), "01:23.4")
    try equal(text(3600), "1:00:00.0")
    try equal(text(-3), "00:00.0")
}

test("countdown formatting rounds up so zero means finished") {
    try equal(TimeFormat.countdown(300), "05:00")
    try equal(TimeFormat.countdown(299.5), "05:00")
    try equal(TimeFormat.countdown(299), "04:59")
    try equal(TimeFormat.countdown(0.01), "00:01")
    try equal(TimeFormat.countdown(0), "00:00")
    try equal(TimeFormat.countdown(-2), "00:00")
    try equal(TimeFormat.countdown(3600.2), "1:00:01")
}

// MARK: Engine

test("engine shows the stopwatch with a fraction and the right style") {
    let rig = Rig(mode: .stopwatch)
    try equal(rig.text, "00:00.0")
    try equal(rig.style, .idle)
    rig.engine.toggle()
    rig.advance(83.45)
    try equal(rig.text, "01:23.4")
    try equal(rig.style, .running)
    rig.engine.toggle()
    rig.advance(100)
    try equal(rig.text, "01:23.4")
    try equal(rig.style, .paused)
    rig.engine.reset()
    try equal(rig.text, "00:00.0")
    try equal(rig.style, .idle)
}

test("engine runs a countdown to the alarm and dismisses it") {
    let rig = Rig(duration: 60)
    try equal(rig.text, "01:00")
    rig.engine.toggle()
    rig.advance(59.5)
    try equal(rig.text, "00:01")
    try equal(rig.finishes, 0)
    rig.advance(0.5)
    try equal(rig.finishes, 1)
    try equal(rig.style, .finished)
    try check(rig.engine.isAlarmActive, "alarm active")
    rig.advance(30)
    try equal(rig.finishes, 1, "alarm fires once")
    rig.engine.toggle()
    try check(!rig.engine.isAlarmActive, "space dismisses")
    try equal(rig.text, "01:00")
    try equal(rig.style, .idle)
}

test("engine keeps the stopwatch and timer independent") {
    let rig = Rig(mode: .stopwatch, duration: 120)
    rig.engine.toggle()
    rig.advance(10)
    rig.engine.switchMode()
    try equal(rig.engine.mode, .countdown)
    rig.engine.toggle()
    rig.advance(20)
    try equal(rig.text, "01:40")
    rig.engine.reset()
    try equal(rig.text, "02:00", "reset only affects the visible mode")
    rig.engine.switchMode()
    try equal(rig.text, "00:30.0", "stopwatch kept running in the background")
}

test("engine brings the timer forward when it finishes behind the stopwatch") {
    let rig = Rig(duration: 5)
    rig.engine.toggle()
    rig.engine.setMode(.stopwatch)
    rig.advance(5)
    try equal(rig.finishes, 1)
    try equal(rig.engine.mode, .countdown)
    try equal(rig.style, .finished)
}

test("engine fires the alarm even if an action arrives before the tick") {
    let rig = Rig(duration: 5)
    rig.engine.toggle()
    rig.now += 60
    rig.engine.toggle()
    try equal(rig.finishes, 1, "the action must not skip the alarm")
    try check(!rig.engine.isAlarmActive, "and that same press dismisses it")
}

test("engine types a duration: Return sets it, Space sets and starts") {
    let rig = Rig(duration: 300)
    rig.type("130")
    try equal(rig.text, "01:30")
    try equal(rig.style, .entry)
    try check(rig.engine.commitEntry(), "commit")
    try equal(rig.style, .idle)
    try close(rig.engine.countdown.duration, 90)

    rig.type("45")
    rig.engine.toggle()
    try check(rig.engine.countdown.isRunning, "space starts the typed time")
    try close(rig.engine.countdown.duration, 45)
    rig.advance(5)
    try equal(rig.text, "00:40")
}

test("engine normalizes overflowing typed fields") {
    let rig = Rig()
    rig.type("90")
    try equal(rig.text, "00:90")
    rig.engine.commitEntry()
    try equal(rig.text, "01:30")
    rig.type("999999")
    rig.engine.commitEntry()
    try close(rig.engine.countdown.duration, Limits.maxDuration)
}

test("engine typing leaves a running timer alone until committed") {
    let rig = Rig(duration: 60)
    rig.engine.toggle()
    rig.advance(10)
    rig.type("5")
    try equal(rig.text, "00:05")
    rig.advance(10)
    rig.engine.cancelEntry()
    try equal(rig.text, "00:40", "kept counting underneath")
    try check(rig.engine.countdown.isRunning, "still running")
}

test("engine delete and escape edit the typed digits") {
    let rig = Rig()
    rig.type("12")
    rig.engine.deleteDigit()
    try equal(rig.text, "00:01")
    rig.engine.deleteDigit()
    try check(!rig.engine.isEnteringDuration, "deleting the last digit ends typing")
    try check(!rig.engine.commitEntry(), "nothing to commit")
    rig.engine.deleteDigit()
    try equal(rig.text, "05:00")
}

test("engine ignores digits and adjustments in stopwatch mode") {
    let rig = Rig(mode: .stopwatch, duration: 300)
    try check(!rig.engine.typeDigit(5), "digit ignored")
    try check(!rig.engine.adjust(by: 60), "adjust ignored")
    try close(rig.engine.countdown.duration, 300)
}

test("engine ignores adjustments while typing, and other actions end typing") {
    let rig = Rig(duration: 300)
    rig.type("7")
    try check(!rig.engine.adjust(by: 60), "no adjust while typing")
    rig.engine.reset()
    try check(!rig.engine.isEnteringDuration, "reset cancels typing")
    rig.type("7")
    rig.engine.switchMode()
    try check(!rig.engine.isEnteringDuration, "mode switch cancels typing")
    rig.engine.switchMode()
    rig.type("7")
    rig.engine.setDuration(600)
    try equal(rig.text, "10:00")
}

test("engine preset switches to the timer and replaces a running one") {
    let rig = Rig(mode: .stopwatch, duration: 60)
    rig.engine.setDuration(1500)
    try equal(rig.engine.mode, .countdown)
    try equal(rig.text, "25:00")
    rig.engine.toggle()
    rig.advance(10)
    rig.engine.setDuration(600)
    try equal(rig.style, .idle)
    try equal(rig.text, "10:00")
}

test("engine arrow adjustments and snooze") {
    let rig = Rig(duration: 60)
    try check(rig.engine.adjust(by: 60), "idle")
    try equal(rig.text, "02:00")
    rig.engine.toggle()
    rig.advance(120)
    try equal(rig.finishes, 1)
    try check(rig.engine.adjust(by: 60), "snooze")
    try equal(rig.style, .running)
    rig.advance(60)
    try equal(rig.finishes, 2, "the snoozed minute rings again")
}

test("engine asks for ticks only while something on screen is moving") {
    let rig = Rig(mode: .stopwatch, duration: 5)
    try check(rig.engine.tickInterval == nil, "idle needs no ticks")
    rig.engine.toggle()
    try equal(rig.engine.tickInterval, 0.05)
    rig.engine.switchMode()
    try check(rig.engine.tickInterval == nil, "hidden stopwatch needs no redraw")
    rig.engine.toggle()
    try equal(rig.engine.tickInterval, 0.1)
    rig.advance(5)
    try equal(rig.engine.tickInterval, 0.1, "the alarm keeps pulsing")
    rig.engine.toggle()
    try check(rig.engine.tickInterval == nil, "dismissed")
}

// MARK: Clock and settings

test("monotonic clock moves forward") {
    let first = MonotonicClock.now()
    let second = MonotonicClock.now()
    try check(first > 0 && second >= first, "non-decreasing and positive")
}

test("settings have sensible defaults and round-trip") {
    let suite = "local.macos-utilities.floating-timer.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Settings(defaults: defaults)
    try equal(settings.mode, .stopwatch)
    try close(settings.timerDuration, 300)
    try check(settings.floatsOnTop, "floats by default")
    try equal(settings.soundName, "Glass")

    settings.mode = .countdown
    settings.timerDuration = 1500
    settings.floatsOnTop = false
    settings.soundName = ""
    let reread = Settings(defaults: defaults)
    try equal(reread.mode, .countdown)
    try close(reread.timerDuration, 1500)
    try check(!reread.floatsOnTop, "stored false survives")
    try equal(reread.soundName, "")
}

test("settings repair corrupt stored values") {
    let suite = "local.macos-utilities.floating-timer.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("sundial", forKey: "mode")
    defaults.set(-40.0, forKey: "timerDuration")
    let settings = Settings(defaults: defaults)
    try equal(settings.mode, .stopwatch)
    try close(settings.timerDuration, 1)
    defaults.set(1e12, forKey: "timerDuration")
    try close(settings.timerDuration, Limits.maxDuration)
}

print("\(passed) tests passed")
