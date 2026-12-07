import AppKit
import Observation
import UserNotifications

/// One segment of a Pomodoro cycle. `minutes` is that segment's length from Settings.
enum Phase: String, CaseIterable, Identifiable {
    case focus, shortBreak, longBreak

    var id: String { rawValue }

    var title: String {
        switch self {
        case .focus: "Focus"
        case .shortBreak: "Short"
        case .longBreak: "Long"
        }
    }

    var badge: String {
        switch self {
        case .focus: "FOCUS"
        case .shortBreak: "SHORT BREAK"
        case .longBreak: "LONG BREAK"
        }
    }

    /// Configured in Settings.
    var minutes: Int {
        switch self {
        case .focus: Pref.int(Pref.focus)
        case .shortBreak: Pref.int(Pref.short)
        case .longBreak: Pref.int(Pref.long)
        }
    }
}

/// A task-list row. `minutes` is its time box; `done` means it has been ticked off.
struct TaskItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var minutes: Int
    var done = false
}

/// Focus sessions and minutes for one local calendar day.
/// A stored record from any other day resolves to an empty today, which is the midnight reset.
struct DailyFocus: Codable, Equatable {
    var day: String
    var completedFocus: Int
    var focusedToday: TimeInterval

    static func stamp(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func current(stored: DailyFocus?, now: Date, calendar: Calendar) -> DailyFocus {
        let today = stamp(now, calendar: calendar)
        if let stored, stored.day == today { return stored }
        return DailyFocus(day: today, completedFocus: 0, focusedToday: 0)
    }
}

/// Elapsed-time based timer: we store when the current run segment started plus time
/// banked from earlier segments, so pausing/sleeping never drifts the countdown.
@MainActor
@Observable
final class PomodoroTimer {
    static let shared = PomodoroTimer()

    private(set) var phase: Phase = .focus
    /// Text on the screen and in the menu bar; mirrors the active task's title.
    private(set) var label = ""
    private(set) var duration: TimeInterval
    private(set) var completedFocus = 0
    private(set) var focusedToday: TimeInterval = 0
    private(set) var tasks: [TaskItem] { didSet { saveTasks() } }
    private(set) var activeTaskID: UUID?

    private(set) var now = Date()
    private var segmentStart: Date?
    private var banked: TimeInterval = 0
    private var lastOvertimeMinute = -1 // -1 = time-up alarm not played yet
    private var lastChimeMinute = 0
    private var ticker: Timer?

    private let defaults: UserDefaults
    /// Nil in the app, so day checks follow the live calendar (time zone changes included). Tests pin one.
    private let calendarOverride: Calendar?
    private var calendar: Calendar { calendarOverride ?? .current }
    private let clock: () -> Date
    @ObservationIgnored private var stats = DailyFocus(day: "", completedFocus: 0, focusedToday: 0)
    /// Not actor-isolated so `deinit` can drop the observer token.
    @ObservationIgnored private nonisolated(unsafe) var dayChangeObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = { Date() }, calendar: Calendar? = nil) {
        self.defaults = defaults
        self.clock = clock
        self.calendarOverride = calendar
        Pref.registerDefaults()
        duration = TimeInterval(Phase.focus.minutes * 60)
        tasks = Self.loadTasks(from: defaults)
        applyStats(DailyFocus.current(stored: Self.storedDailyStats(from: defaults), now: clock(), calendar: self.calendar), save: false)
        if let first = tasks.first(where: { !$0.done }) {
            activeTaskID = first.id
            label = first.title
            duration = TimeInterval(first.minutes * 60)
        }
        watchDayChanges()
    }

    deinit {
        if let dayChangeObserver {
            NotificationCenter.default.removeObserver(dayChangeObserver)
        }
    }

    var elapsed: TimeInterval { banked + (segmentStart.map { now.timeIntervalSince($0) } ?? 0) }
    var remaining: TimeInterval { max(0, duration - elapsed) }
    var overtime: TimeInterval { max(0, elapsed - duration) }
    var isOvertime: Bool { elapsed >= duration }
    var isRunning: Bool { segmentStart != nil }
    var isActive: Bool { isRunning || elapsed > 0 }
    var progress: Double { duration > 0 ? min(1, elapsed / duration) : 0 }
    /// Focus mode: the task list folds away while a focus session runs.
    var isFocusing: Bool { isRunning && phase == .focus }
    /// 1...4: which focus session of the current long-break cycle this is.
    var sessionInCycle: Int { completedFocus % 4 + 1 }

    var openTasks: [TaskItem] { tasks.filter { !$0.done } }
    var doneTasks: [TaskItem] { tasks.filter(\.done) }
    private var activeIndex: Int? { tasks.firstIndex { $0.id == activeTaskID } }

    // MARK: - Timer

    /// Set by the app. `start()` calls it so every play control and the hotkey tuck the same way.
    var onSessionStart: (@MainActor () -> Void)?

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        now = Date()
        segmentStart = now
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // .common so the clock keeps moving while the menu bar window is being interacted with.
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        onSessionStart?()
    }

    /// Self-test length. Does not rewrite a saved task.
    func pinIdleDuration(minutes: Int) {
        guard !isActive else { return }
        duration = TimeInterval(max(DurationLimit.minimumMinutes, minutes) * 60)
    }

    func pause() {
        guard let start = segmentStart else { return }
        banked += Date().timeIntervalSince(start)
        segmentStart = nil
        stopTicker()
    }

    /// −/+ keys. Adding time while in overtime pulls you back into the countdown.
    /// During focus the active task's time box follows along, never below `DurationLimit`.
    /// A short break can already sit under that floor (Settings allows 1 minute).
    /// Shortening it leaves the length alone instead of raising it to five minutes.
    func adjust(minutes: Int) {
        let floor = DurationLimit.minimumSeconds
        // Already under the floor: "−" must not clamp upward.
        guard minutes > 0 || duration >= floor else { return }
        duration = max(floor, duration + TimeInterval(minutes * 60))
        if !isOvertime { lastOvertimeMinute = -1 }
        if phase == .focus, let i = activeIndex {
            tasks[i].minutes = max(DurationLimit.minimumMinutes, Int(duration / 60))
        }
    }

    func select(_ newPhase: Phase) {
        reset()
        phase = newPhase
        let taskMinutes = newPhase == .focus ? tasks.first { $0.id == activeTaskID }?.minutes : nil
        duration = TimeInterval((taskMinutes ?? newPhase.minutes) * 60)
    }

    /// Cup icon: focus → short break, any break → focus.
    func toggleBreak() { select(phase == .focus ? .shortBreak : .focus) }

    /// Picks up a changed duration from Settings, unless a session is in progress.
    /// `changed` is the stepper that moved. A different phase must not wipe a +/−
    /// nudge on the idle session that is showing.
    func refreshIdleDuration(for changed: Phase) {
        guard !isActive, changed == phase else { return }
        select(phase)
    }

    /// Ends the session. `includeOvertime` decides whether extra minutes count toward today's focus total.
    /// A session that ends after midnight counts toward the new day.
    func finish(includeOvertime: Bool) {
        pause()
        rollDayIfNeeded()
        if phase == .focus {
            let seconds = includeOvertime ? elapsed : min(elapsed, duration)
            var updated = stats
            updated.completedFocus += 1
            updated.focusedToday += seconds
            applyStats(updated, save: true)
            // Include, discard, and the automatic end (overtime off) all come through here.
            // Reset and skipping to a break do not, so they leave the task unticked.
            if autoCompletesFinishedTask { completeActiveTask() }
            select(completedFocus % 4 == 0 ? .longBreak : .shortBreak)
        } else {
            select(.focus)
        }
    }

    func reset() {
        stopTicker()
        segmentStart = nil
        banked = 0
        lastOvertimeMinute = -1
        lastChimeMinute = 0
        now = Date()
    }

    /// Pins the clock for `TOMAT_MAIN_SELFTEST`. Does not start the ticker or save tasks.
    func pose(duration: TimeInterval, elapsed: TimeInterval, running: Bool, label: String) {
        stopTicker()
        self.duration = max(duration, 1)
        self.label = label
        now = Date()
        banked = max(0, elapsed)
        segmentStart = running ? now : nil
        lastOvertimeMinute = 1
    }

    // MARK: - Tasks

    func setLabel(_ text: String) {
        label = text
        if let i = activeIndex { tasks[i].title = text }
    }

    func addTask(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let item = TaskItem(title: trimmed, minutes: Pref.int(Pref.newTask))
        tasks.append(item)
        if activeTaskID == nil, !isActive { selectTask(item) }
    }

    /// Makes a task the one on the timer. Mid-session only the label changes, so a running clock is never lost.
    func selectTask(_ item: TaskItem) {
        activeTaskID = item.id
        label = item.title
        if !isActive { select(.focus) }
    }

    func toggleDone(_ item: TaskItem) {
        guard let i = tasks.firstIndex(where: { $0.id == item.id }) else { return }
        tasks[i].done.toggle()
        guard tasks[i].done, item.id == activeTaskID else { return }
        advanceAfterCompleting(item.id)
    }

    /// Marks the task on the timer done and moves to the next unfinished one.
    /// `tasks` persists itself. A running session only changes label; with nothing left, the name clears.
    private func completeActiveTask() {
        guard let id = activeTaskID, let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        if !tasks[i].done { tasks[i].done = true }
        advanceAfterCompleting(id)
    }

    /// The unfinished task after `id` takes the timer. With none left, the name clears.
    /// selectTask keeps a running countdown; an idle timer adopts the next task's time box.
    private func advanceAfterCompleting(_ id: UUID) {
        if let next = nextUnfinishedTask(after: id) {
            selectTask(next)
        } else {
            activeTaskID = nil
            label = ""
            if !isActive { select(.focus) }
        }
    }

    /// ON by default. The timer's own defaults win when the key is set there, so tests can pin it;
    /// otherwise the registered default (and the Settings toggle) on the standard store apply.
    private var autoCompletesFinishedTask: Bool {
        if defaults.object(forKey: Pref.autoCompleteTasks) != nil {
            return defaults.bool(forKey: Pref.autoCompleteTasks)
        }
        return Pref.bool(Pref.autoCompleteTasks)
    }

    /// The unfinished task after `id`, or the first unfinished one if none follows.
    private func nextUnfinishedTask(after id: UUID) -> TaskItem? {
        guard let start = tasks.firstIndex(where: { $0.id == id }) else { return openTasks.first }
        if let next = tasks[(start + 1)...].first(where: { !$0.done }) { return next }
        return tasks[..<start].first(where: { !$0.done })
    }

    func adjustTask(_ item: TaskItem, minutes: Int) {
        setTaskMinutes(item, item.minutes + minutes)
    }

    func setTaskMinutes(_ item: TaskItem, _ minutes: Int) {
        guard let i = tasks.firstIndex(where: { $0.id == item.id }) else { return }
        tasks[i].minutes = max(DurationLimit.minimumMinutes, minutes)
        if item.id == activeTaskID, !isActive, phase == .focus { duration = TimeInterval(tasks[i].minutes * 60) }
    }

    func deleteTask(_ item: TaskItem) {
        tasks.removeAll { $0.id == item.id }
        guard item.id == activeTaskID else { return }
        activeTaskID = nil
        if !isActive { label = ""; select(phase) }
    }

    func clearDone() { tasks.removeAll(where: \.done) }

    private var persistTasks = true

    /// Snapshot mode: show sample tasks without ever writing them to the user's saved list.
    func useSampleTasks(_ samples: [TaskItem]) {
        persistTasks = false
        tasks = samples
        if let first = samples.first { activeTaskID = first.id; label = first.title }
    }

    private func saveTasks() {
        guard persistTasks else { return }
        if let data = try? JSONEncoder().encode(tasks) { defaults.set(data, forKey: Pref.tasks) }
    }

    private static func loadTasks(from defaults: UserDefaults) -> [TaskItem] {
        guard let data = defaults.data(forKey: Pref.tasks) else { return [] }
        return (try? JSONDecoder().decode([TaskItem].self, from: data)) ?? []
    }

    // MARK: - Today's stats

    /// Zeros the counters when `now` falls on a different calendar day than the stored record.
    /// Checked on launch (via `init`), when a session ends, and on `NSCalendarDayChanged`.
    func rollDayIfNeeded(at now: Date? = nil) {
        let resolved = DailyFocus.current(stored: stats, now: now ?? clock(), calendar: calendar)
        guard resolved != stats else { return }
        applyStats(resolved, save: true)
    }

    private func applyStats(_ next: DailyFocus, save: Bool) {
        stats = next
        completedFocus = next.completedFocus
        focusedToday = next.focusedToday
        if save { saveDailyStats() }
    }

    private func saveDailyStats() {
        guard persistTasks else { return } // snapshot mode must not write the user's day either
        if let data = try? JSONEncoder().encode(stats) { defaults.set(data, forKey: Pref.dailyStats) }
    }

    private static func storedDailyStats(from defaults: UserDefaults) -> DailyFocus? {
        guard let data = defaults.data(forKey: Pref.dailyStats) else { return nil }
        return try? JSONDecoder().decode(DailyFocus.self, from: data)
    }

    /// `NSCalendarDayChanged` is posted on the main thread at local midnight (and when a time-zone change crosses a day).
    private func watchDayChanges() {
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.rollDayIfNeeded() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.rollDayIfNeeded() }
                }
            }
        }
    }

    // MARK: - Ticking

    private func tick() {
        now = Date()

        // Soft chime every N focus minutes to fight time blindness.
        if phase == .focus, !isOvertime, Pref.bool(Pref.chime) {
            let minute = Int(elapsed / 60), every = max(1, Pref.int(Pref.chimeInterval))
            if minute > lastChimeMinute, minute % every == 0 {
                lastChimeMinute = minute
                Click.alarm(.chime)
            }
        }

        guard isOvertime else { return }
        if lastOvertimeMinute == -1 {
            lastOvertimeMinute = 0
            Click.alarm(phase == .focus ? .focusDone : .breakDone)
            notifyTimeUp()
            if !Pref.bool(Pref.overtime) { finish(includeOvertime: false) }
            return
        }
        let minute = Int(overtime / 60)
        guard minute != lastOvertimeMinute else { return }
        lastOvertimeMinute = minute
        switch Pref.string(Pref.overtimeChime) {
        case "minute": Click.alarm(.overtime)
        case "gentle" where minute % 5 == 0: Click.alarm(.overtime)
        default: break
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func notifyTimeUp() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = phase == .focus ? "Focus done 🍅" : "Break is over"
        content.body = phase == .focus
            ? (label.isEmpty ? "Time for a break." : "“\(label)” — time for a break.")
            : "Back to work. Pick one task and start."
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
