import XCTest
@testable import Tomat

/// Day boundary for the stats the task-list tooltip reads (`completedFocus`, `focusedToday`).
final class DailyFocusTests: XCTestCase {
    @MainActor
    func testSameDayKeepsSessionsAndMinutes() {
        let calendar = utcCalendar()
        let stored = DailyFocus(day: "2026-10-22", completedFocus: 3, focusedToday: 1500)
        let noon = date(2026, 10, 22, 12, calendar: calendar)
        XCTAssertEqual(DailyFocus.current(stored: stored, now: noon, calendar: calendar), stored)
        // Tooltip: "3 focus sessions today, 25 min focused".
        XCTAssertEqual(Int(stored.focusedToday / 60), 25)
    }

    @MainActor
    func testAnotherDayResetsToZero() {
        let calendar = utcCalendar()
        let stored = DailyFocus(day: "2026-10-21", completedFocus: 4, focusedToday: 6000)
        let now = date(2026, 10, 22, 9, calendar: calendar)
        XCTAssertEqual(
            DailyFocus.current(stored: stored, now: now, calendar: calendar),
            DailyFocus(day: "2026-10-22", completedFocus: 0, focusedToday: 0)
        )
    }

    @MainActor
    func testMissingRecordIsAnEmptyToday() {
        let calendar = utcCalendar()
        let now = date(2026, 10, 22, 9, calendar: calendar)
        let resolved = DailyFocus.current(stored: nil, now: now, calendar: calendar)
        XCTAssertEqual(resolved, DailyFocus(day: "2026-10-22", completedFocus: 0, focusedToday: 0))
    }

    @MainActor
    func testMidnightIsTheBoundary() {
        let calendar = utcCalendar()
        let before = calendar.date(from: DateComponents(
            calendar: calendar, timeZone: calendar.timeZone,
            year: 2026, month: 10, day: 22, hour: 23, minute: 59, second: 59
        ))!
        let after = calendar.date(from: DateComponents(
            calendar: calendar, timeZone: calendar.timeZone,
            year: 2026, month: 10, day: 23, hour: 0, minute: 0, second: 0
        ))!
        XCTAssertEqual(DailyFocus.stamp(before, calendar: calendar), "2026-10-22")
        XCTAssertEqual(DailyFocus.stamp(after, calendar: calendar), "2026-10-23")
        let stored = DailyFocus(day: "2026-10-22", completedFocus: 2, focusedToday: 3000)
        XCTAssertEqual(DailyFocus.current(stored: stored, now: before, calendar: calendar), stored)
        XCTAssertEqual(
            DailyFocus.current(stored: stored, now: after, calendar: calendar),
            DailyFocus(day: "2026-10-23", completedFocus: 0, focusedToday: 0)
        )
    }
}

/// Launch, session completion, and `NSCalendarDayChanged` all go through the timer.
final class DailyStatsTimerTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        calendar = utcCalendar()
    }

    @MainActor
    func testLaunchRestoresToday() throws {
        let today = date(2026, 10, 22, 15, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-22", completedFocus: 2, focusedToday: 1500), to: box.store)
        let timer = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        XCTAssertEqual(timer.completedFocus, 2)
        XCTAssertEqual(timer.focusedToday, 1500)
        XCTAssertEqual(Int(timer.focusedToday / 60), 25)
    }

    @MainActor
    func testLaunchDropsAnotherDay() throws {
        let today = date(2026, 10, 22, 15, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-21", completedFocus: 4, focusedToday: 6000), to: box.store)
        let timer = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        XCTAssertEqual(timer.completedFocus, 0)
        XCTAssertEqual(timer.focusedToday, 0)
        let again = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        XCTAssertEqual(again.completedFocus, 0)
        XCTAssertEqual(again.focusedToday, 0)
    }

    @MainActor
    func testLaunchIgnoresUndecodableStats() {
        let today = date(2026, 10, 22, 15, calendar: calendar)
        let box = IsolatedDefaults()
        box.store.set(Data("nope".utf8), forKey: Pref.dailyStats)
        let timer = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        XCTAssertEqual(timer.completedFocus, 0)
        XCTAssertEqual(timer.focusedToday, 0)
    }

    @MainActor
    func testSameDayCompletionIsSavedAndReloaded() throws {
        let today = date(2026, 10, 22, 15, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-22", completedFocus: 2, focusedToday: 1500), to: box.store)
        let timer = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        timer.finish(includeOvertime: true) // elapsed is 0; the stored minutes must stay
        XCTAssertEqual(timer.completedFocus, 3)
        XCTAssertEqual(timer.focusedToday, 1500)
        XCTAssertEqual(timer.phase, .shortBreak)
        let saved = try readDaily(box.store)
        XCTAssertEqual(saved, DailyFocus(day: "2026-10-22", completedFocus: 3, focusedToday: 1500))
        let reloaded = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        XCTAssertEqual(reloaded.completedFocus, 3)
        XCTAssertEqual(reloaded.focusedToday, 1500)
    }

    @MainActor
    func testSessionFinishedAfterMidnightCountsForTheNewDay() throws {
        let yesterday = date(2026, 10, 21, 23, calendar: calendar)
        let today = date(2026, 10, 22, 0, 5, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-21", completedFocus: 4, focusedToday: 6000), to: box.store)
        var now = yesterday
        let timer = PomodoroTimer(defaults: box.store, clock: { now }, calendar: calendar)
        XCTAssertEqual(timer.completedFocus, 4)
        XCTAssertEqual(timer.focusedToday, 6000)
        now = today
        timer.finish(includeOvertime: false)
        XCTAssertEqual(timer.completedFocus, 1)
        XCTAssertEqual(timer.focusedToday, 0)
        let saved = try readDaily(box.store)
        XCTAssertEqual(saved.day, "2026-10-22")
        XCTAssertEqual(saved.completedFocus, 1)
        XCTAssertEqual(saved.focusedToday, 0)
    }

    @MainActor
    func testBreakFinishedAfterMidnightClearsYesterdaysFocus() throws {
        let yesterday = date(2026, 10, 21, 23, calendar: calendar)
        let today = date(2026, 10, 22, 0, 5, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-21", completedFocus: 3, focusedToday: 4000), to: box.store)
        var now = yesterday
        let timer = PomodoroTimer(defaults: box.store, clock: { now }, calendar: calendar)
        timer.select(.shortBreak)
        now = today
        timer.finish(includeOvertime: false)
        XCTAssertEqual(timer.completedFocus, 0)
        XCTAssertEqual(timer.focusedToday, 0)
        XCTAssertEqual(timer.phase, .focus)
        let saved = try readDaily(box.store)
        XCTAssertEqual(saved, DailyFocus(day: "2026-10-22", completedFocus: 0, focusedToday: 0))
    }

    @MainActor
    func testRollDayIfNeededZerosAStaleDay() throws {
        let yesterday = date(2026, 10, 21, 12, calendar: calendar)
        let today = date(2026, 10, 22, 12, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-21", completedFocus: 4, focusedToday: 6000), to: box.store)
        let timer = PomodoroTimer(defaults: box.store, clock: { yesterday }, calendar: calendar)
        XCTAssertEqual(timer.completedFocus, 4)
        timer.rollDayIfNeeded(at: today)
        XCTAssertEqual(timer.completedFocus, 0)
        XCTAssertEqual(timer.focusedToday, 0)
        timer.rollDayIfNeeded(at: today) // second call is a no-op
        XCTAssertEqual(timer.completedFocus, 0)
        let saved = try readDaily(box.store)
        XCTAssertEqual(saved, DailyFocus(day: "2026-10-22", completedFocus: 0, focusedToday: 0))
    }

    @MainActor
    func testDayChangeNotificationResetsAndPersists() throws {
        let yesterday = date(2026, 10, 21, 12, calendar: calendar)
        let today = date(2026, 10, 22, 0, 1, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-21", completedFocus: 4, focusedToday: 6000), to: box.store)
        var now = yesterday
        let timer = PomodoroTimer(defaults: box.store, clock: { now }, calendar: calendar)
        XCTAssertEqual(timer.completedFocus, 4)
        now = today
        postDayChange()
        XCTAssertEqual(timer.completedFocus, 0)
        XCTAssertEqual(timer.focusedToday, 0)
        let saved = try readDaily(box.store)
        XCTAssertEqual(saved, DailyFocus(day: "2026-10-22", completedFocus: 0, focusedToday: 0))
    }

    @MainActor
    func testDayChangeNotificationOnTheSameDayDoesNotReset() throws {
        let today = date(2026, 10, 22, 18, calendar: calendar)
        let box = IsolatedDefaults()
        try write(DailyFocus(day: "2026-10-22", completedFocus: 4, focusedToday: 6000), to: box.store)
        let timer = PomodoroTimer(defaults: box.store, clock: { today }, calendar: calendar)
        postDayChange()
        XCTAssertEqual(timer.completedFocus, 4)
        XCTAssertEqual(timer.focusedToday, 6000)
    }
}

final class TaskHandoffTests: XCTestCase {
    @MainActor
    func testTickingOffTheCurrentTaskWhileRunningMovesToTheNext() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.addTask("Review")
        timer.setTaskMinutes(timer.tasks[0], 25)
        timer.setTaskMinutes(timer.tasks[1], 45)
        timer.start()
        defer { timer.pause() }
        timer.toggleDone(timer.tasks[0])
        XCTAssertTrue(timer.isRunning)
        XCTAssertEqual(timer.label, "Review")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[1].id)
        XCTAssertEqual(timer.duration, TimeInterval(25 * 60), "a running session keeps its countdown")
        XCTAssertTrue(timer.tasks[0].done)
        XCTAssertFalse(timer.tasks[1].done)
    }

    @MainActor
    func testTickingOffAMiddleTaskMovesForwardNotBackward() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("First")
        timer.addTask("Second")
        timer.addTask("Third")
        timer.selectTask(timer.tasks[1])
        timer.start()
        defer { timer.pause() }
        timer.toggleDone(timer.tasks[1])
        XCTAssertTrue(timer.isRunning)
        XCTAssertEqual(timer.label, "Third")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[2].id)
        XCTAssertFalse(timer.tasks[0].done)
    }

    @MainActor
    func testTickingOffTheLastOpenTaskWrapsToAnEarlierOne() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("First")
        timer.addTask("Second")
        timer.selectTask(timer.tasks[1])
        timer.start()
        defer { timer.pause() }
        timer.toggleDone(timer.tasks[1])
        XCTAssertTrue(timer.isRunning)
        XCTAssertEqual(timer.label, "First")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[0].id)
    }

    @MainActor
    func testTickingOffTheOnlyTaskWhileRunningClearsTheName() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Only")
        timer.setTaskMinutes(timer.tasks[0], 40)
        timer.start()
        defer { timer.pause() }
        timer.toggleDone(timer.tasks[0])
        XCTAssertTrue(timer.isRunning)
        XCTAssertEqual(timer.phase, .focus)
        XCTAssertEqual(timer.label, "")
        XCTAssertNil(timer.activeTaskID)
        XCTAssertEqual(timer.duration, TimeInterval(40 * 60))
        XCTAssertTrue(timer.tasks[0].done)
    }

    @MainActor
    func testTickingOffWhileIdleAdoptsTheNextTask() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.addTask("Review")
        timer.setTaskMinutes(timer.tasks[1], 45)
        timer.toggleDone(timer.tasks[0])
        XCTAssertFalse(timer.isRunning)
        XCTAssertEqual(timer.label, "Review")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[1].id)
        XCTAssertEqual(timer.duration, TimeInterval(45 * 60))
    }

    @MainActor
    func testTickingOffTheLastTaskWhileIdleClearsTheName() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Only")
        timer.setTaskMinutes(timer.tasks[0], 50)
        timer.toggleDone(timer.tasks[0])
        XCTAssertEqual(timer.label, "")
        XCTAssertNil(timer.activeTaskID)
        XCTAssertFalse(timer.isActive)
        XCTAssertNotEqual(timer.duration, TimeInterval(50 * 60))
        XCTAssertEqual(timer.duration, TimeInterval(Phase.focus.minutes * 60))
    }

    @MainActor
    func testTickingOffADifferentTaskLeavesTheCurrentOne() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.addTask("Review")
        timer.start()
        defer { timer.pause() }
        timer.toggleDone(timer.tasks[1])
        XCTAssertTrue(timer.isRunning)
        XCTAssertEqual(timer.label, "Write")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[0].id)
        XCTAssertTrue(timer.tasks[1].done)
        XCTAssertFalse(timer.tasks[0].done)
    }

    @MainActor
    func testUntickingATaskDoesNotMoveTheTimer() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.addTask("Review")
        timer.toggleDone(timer.tasks[1])
        timer.toggleDone(timer.tasks[1])
        XCTAssertFalse(timer.tasks[1].done)
        XCTAssertEqual(timer.label, "Write")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[0].id)
    }
}

final class DurationLimitTests: XCTestCase {
    @MainActor
    func testAdjustAndTaskMinutesClampAtFiveMinutes() {
        XCTAssertEqual(DurationLimit.minimumMinutes, 5)
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.setTaskMinutes(timer.tasks[0], 25)
        timer.adjust(minutes: 5)
        XCTAssertEqual(timer.tasks[0].minutes, 30)
        XCTAssertEqual(timer.duration, TimeInterval(30 * 60))
        timer.adjust(minutes: -100)
        XCTAssertEqual(timer.tasks[0].minutes, DurationLimit.minimumMinutes)
        XCTAssertEqual(timer.duration, DurationLimit.minimumSeconds)
        timer.setTaskMinutes(timer.tasks[0], 1)
        XCTAssertEqual(timer.tasks[0].minutes, DurationLimit.minimumMinutes)
        XCTAssertEqual(timer.duration, DurationLimit.minimumSeconds)
    }

    @MainActor
    func testAdjustDuringABreakDoesNotShrinkTheTask() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.setTaskMinutes(timer.tasks[0], 25)
        timer.select(.shortBreak)
        timer.adjust(minutes: -100)
        XCTAssertEqual(timer.duration, DurationLimit.minimumSeconds)
        XCTAssertEqual(timer.tasks[0].minutes, 25)
    }
}

/// Settings lets a short break be 1–4 minutes, under the five-minute floor the −/+ keys use.
final class ShortBreakAdjustTests: XCTestCase {
    @MainActor
    func testMinusOnAOneMinuteShortBreakDoesNotLengthenIt() {
        let timer = shortBreak(seconds: 60)
        timer.adjust(minutes: -5)
        XCTAssertEqual(timer.duration, 60)
        XCTAssertEqual(timer.phase, .shortBreak)
    }

    @MainActor
    func testMinusOnAFourMinuteShortBreakStaysPut() {
        let timer = shortBreak(seconds: 4 * 60)
        timer.adjust(minutes: -5)
        XCTAssertEqual(timer.duration, 4 * 60)
    }

    @MainActor
    func testPlusOnAOneMinuteShortBreakAddsFiveMinutes() {
        let timer = shortBreak(seconds: 60)
        timer.adjust(minutes: 5)
        XCTAssertEqual(timer.duration, 6 * 60)
    }

    @MainActor
    func testMinusOnASixMinuteBreakClampsAtFive() {
        let timer = shortBreak(seconds: 6 * 60)
        timer.adjust(minutes: -5)
        XCTAssertEqual(timer.duration, DurationLimit.minimumSeconds)
    }

    @MainActor
    func testShortBreakAdjustLeavesTheTaskTimeBoxAlone() {
        let box = IsolatedDefaults()
        let timer = makeTimer(box)
        timer.addTask("Write")
        timer.setTaskMinutes(timer.tasks[0], 25)
        timer.select(.shortBreak)
        timer.pose(duration: 60, elapsed: 0, running: false, label: "Write")
        timer.adjust(minutes: -5)
        timer.adjust(minutes: 5)
        XCTAssertEqual(timer.tasks[0].minutes, 25)
        XCTAssertEqual(timer.duration, 6 * 60)
    }

    @MainActor
    private func shortBreak(seconds: TimeInterval) -> PomodoroTimer {
        let timer = makeTimer(IsolatedDefaults())
        timer.select(.shortBreak)
        timer.pose(duration: seconds, elapsed: 0, running: false, label: "")
        return timer
    }
}

/// Finishing a focus session ticks off the task on the timer when the setting is on.
final class AutoCompleteTaskTests: XCTestCase {
    @MainActor
    func testAutoCompleteOnTicksOffTheActiveTaskAndPersistsIt() throws {
        let box = IsolatedDefaults()
        box.store.set(true, forKey: Pref.autoCompleteTasks)
        let timer = makeTimer(box)
        timer.addTask("coba explore")
        timer.setTaskMinutes(timer.tasks[0], 5)
        timer.start()
        timer.finish(includeOvertime: false) // discard path, and the automatic end when overtime is off
        XCTAssertTrue(timer.tasks[0].done)
        XCTAssertEqual(timer.label, "")
        XCTAssertNil(timer.activeTaskID)
        XCTAssertEqual(timer.phase, .shortBreak)
        XCTAssertEqual(timer.completedFocus, 1)
        let saved = try savedTasks(box.store)
        XCTAssertEqual(saved.map(\.title), ["coba explore"])
        XCTAssertTrue(saved[0].done)
    }

    @MainActor
    func testAutoCompleteOffLeavesTheTaskUnticked() {
        let box = IsolatedDefaults()
        box.store.set(false, forKey: Pref.autoCompleteTasks)
        let timer = makeTimer(box)
        timer.addTask("coba explore")
        let id = timer.activeTaskID
        timer.start()
        timer.finish(includeOvertime: true)
        XCTAssertFalse(timer.tasks[0].done)
        XCTAssertEqual(timer.label, "coba explore")
        XCTAssertEqual(timer.activeTaskID, id)
        XCTAssertEqual(timer.phase, .shortBreak)
        XCTAssertEqual(timer.completedFocus, 1)
    }

    @MainActor
    func testAutoCompleteAdvancesToTheNextUnfinishedTask() {
        let box = IsolatedDefaults()
        box.store.set(true, forKey: Pref.autoCompleteTasks)
        let timer = makeTimer(box)
        timer.addTask("coba explore")
        timer.addTask("Write up")
        timer.addTask("Ship")
        timer.selectTask(timer.tasks[1]) // middle task, so "next" is Ship rather than the first
        timer.start()
        timer.finish(includeOvertime: true)
        XCTAssertFalse(timer.tasks[0].done)
        XCTAssertTrue(timer.tasks[1].done)
        XCTAssertFalse(timer.tasks[2].done)
        XCTAssertEqual(timer.label, "Ship")
        XCTAssertEqual(timer.activeTaskID, timer.tasks[2].id)
        XCTAssertEqual(timer.phase, .shortBreak)
        // Ending the break must not tick off the task now waiting on the timer.
        timer.finish(includeOvertime: false)
        XCTAssertFalse(timer.tasks[2].done)
        XCTAssertEqual(timer.label, "Ship")
        XCTAssertEqual(timer.phase, .focus)
    }

    @MainActor
    func testResetDoesNotTickOffTheTask() {
        let box = IsolatedDefaults()
        box.store.set(true, forKey: Pref.autoCompleteTasks)
        let timer = makeTimer(box)
        timer.addTask("coba explore")
        timer.start()
        timer.reset()
        XCTAssertFalse(timer.tasks[0].done)
        XCTAssertEqual(timer.label, "coba explore")
        XCTAssertEqual(timer.phase, .focus)
    }
}

// MARK: - Fixtures

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(
        calendar: calendar, timeZone: calendar.timeZone,
        year: year, month: month, day: day, hour: hour, minute: minute
    ))!
}

private func write(_ stats: DailyFocus, to defaults: UserDefaults) throws {
    defaults.set(try JSONEncoder().encode(stats), forKey: Pref.dailyStats)
}

private func savedTasks(_ defaults: UserDefaults, file: StaticString = #filePath, line: UInt = #line) throws -> [TaskItem] {
    let data = try XCTUnwrap(defaults.data(forKey: Pref.tasks), file: file, line: line)
    return try JSONDecoder().decode([TaskItem].self, from: data)
}

private func readDaily(_ defaults: UserDefaults, file: StaticString = #filePath, line: UInt = #line) throws -> DailyFocus {
    let data = try XCTUnwrap(defaults.data(forKey: Pref.dailyStats), file: file, line: line)
    return try JSONDecoder().decode(DailyFocus.self, from: data)
}

/// Phase lengths are read from the standard store, not the timer's suite.
/// Put the key back afterwards so later tests still see the registered default.
@MainActor
private func withDefault(_ key: String, _ value: Int, _ body: @MainActor () -> Void) {
    let previous = UserDefaults.standard.object(forKey: key)
    UserDefaults.standard.set(value, forKey: key)
    defer {
        if let previous {
            UserDefaults.standard.set(previous, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    body()
}

/// Posted on the main thread, where `NSCalendarDayChanged` is delivered, so the timer's observer runs before this returns.
private func postDayChange() {
    let post = { NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil) }
    if Thread.isMainThread {
        post()
    } else {
        DispatchQueue.main.sync(execute: post)
    }
}

final class SessionStartTests: XCTestCase {
    @MainActor
    func testStartNotifiesOnceAndPauseDoesNot() {
        let timer = makeTimer(IsolatedDefaults())
        var starts = 0
        timer.onSessionStart = { starts += 1 }
        timer.pinIdleDuration(minutes: 5)
        XCTAssertEqual(timer.duration, TimeInterval(5 * 60))
        timer.start()
        timer.start()
        XCTAssertEqual(starts, 1)
        timer.pause()
        XCTAssertEqual(starts, 1)
        timer.toggle()
        XCTAssertEqual(starts, 2)
        timer.pause()
    }
}

/// Settings steppers re-read the idle session. Only the stepper for the phase
/// on screen may replace a +/− nudge; a running or paused session is left alone.
final class IdleDurationRefreshTests: XCTestCase {
    @MainActor
    func testDifferentPhaseStepperKeepsAnIdleNudge() {
        let timer = makeTimer(IsolatedDefaults())
        timer.select(.shortBreak)
        let start = timer.duration
        timer.adjust(minutes: 5)
        XCTAssertEqual(timer.duration, start + 5 * 60)
        timer.refreshIdleDuration(for: .focus)
        timer.refreshIdleDuration(for: .longBreak)
        XCTAssertEqual(timer.duration, start + 5 * 60)
        XCTAssertEqual(timer.phase, .shortBreak)
        XCTAssertEqual(timer.elapsed, 0)
    }

    @MainActor
    func testMatchingPhaseStepperReplacesAnIdleNudge() {
        let timer = makeTimer(IsolatedDefaults())
        timer.select(.shortBreak)
        timer.adjust(minutes: 5)
        withDefault(Pref.short, 12) {
            timer.refreshIdleDuration(for: .shortBreak)
            XCTAssertEqual(timer.duration, 12 * 60)
            XCTAssertEqual(timer.phase, .shortBreak)
        }
    }

    @MainActor
    func testFocusStepperUpdatesAnIdleTimerWithNoTask() {
        let timer = makeTimer(IsolatedDefaults())
        XCTAssertNil(timer.activeTaskID)
        timer.adjust(minutes: 5)
        withDefault(Pref.focus, 50) {
            timer.refreshIdleDuration(for: .focus)
            XCTAssertEqual(timer.duration, 50 * 60)
        }
    }

    @MainActor
    func testFocusStepperDoesNotOverrideTheTaskTimeBox() {
        let timer = makeTimer(IsolatedDefaults())
        timer.addTask("Write")
        timer.setTaskMinutes(timer.tasks[0], 25)
        timer.adjust(minutes: 5)
        XCTAssertEqual(timer.tasks[0].minutes, 30)
        withDefault(Pref.focus, 40) {
            timer.refreshIdleDuration(for: .focus)
            XCTAssertEqual(timer.tasks[0].minutes, 30)
            XCTAssertEqual(timer.duration, 30 * 60)
        }
    }

    @MainActor
    func testPausedSessionKeepsItsLength() {
        let timer = makeTimer(IsolatedDefaults())
        timer.pose(duration: 25 * 60, elapsed: 60, running: false, label: "")
        XCTAssertTrue(timer.isActive)
        XCTAssertFalse(timer.isRunning)
        withDefault(Pref.focus, 40) {
            timer.refreshIdleDuration(for: .focus)
            XCTAssertEqual(timer.duration, 25 * 60)
            XCTAssertEqual(timer.elapsed, 60)
        }
    }
}

@MainActor
private func makeTimer(_ box: IsolatedDefaults) -> PomodoroTimer {
    PomodoroTimer(defaults: box.store, calendar: utcCalendar())
}

private final class IsolatedDefaults {
    let name: String
    let store: UserDefaults

    init() {
        name = "TomatTests.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: name) else {
            preconditionFailure("Could not create UserDefaults suite \(name)")
        }
        self.store = store
        store.removePersistentDomain(forName: name)
    }

    deinit {
        store.removePersistentDomain(forName: name)
    }
}
