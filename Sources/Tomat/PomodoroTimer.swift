import AppKit
import Observation
import UserNotifications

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

struct TaskItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var minutes: Int
    var done = false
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

    init() {
        Pref.registerDefaults()
        duration = TimeInterval(Phase.focus.minutes * 60)
        tasks = Self.loadTasks()
        if let first = tasks.first(where: { !$0.done }) {
            activeTaskID = first.id
            label = first.title
            duration = TimeInterval(first.minutes * 60)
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
    }

    func pause() {
        guard let start = segmentStart else { return }
        banked += Date().timeIntervalSince(start)
        segmentStart = nil
        stopTicker()
    }

    /// −/+ keys. Adding time while in overtime pulls you back into the countdown.
    /// During focus the active task's time box follows along.
    func adjust(minutes: Int) {
        duration = max(60, duration + TimeInterval(minutes * 60))
        if !isOvertime { lastOvertimeMinute = -1 }
        if phase == .focus, let i = activeIndex { tasks[i].minutes = Int(duration / 60) }
    }

    func select(_ newPhase: Phase) {
        reset()
        phase = newPhase
        let taskMinutes = newPhase == .focus ? tasks.first { $0.id == activeTaskID }?.minutes : nil
        duration = TimeInterval((taskMinutes ?? newPhase.minutes) * 60)
    }

    /// Cup icon: focus → short break, any break → focus.
    func toggleBreak() { select(phase == .focus ? .shortBreak : .focus) }

    /// Picks up changed durations from Settings, unless a session is in progress.
    func refreshIdleDuration() {
        guard !isActive else { return }
        select(phase)
    }

    /// Ends the session. `includeOvertime` decides whether extra minutes count toward today's focus total.
    func finish(includeOvertime: Bool) {
        pause()
        if phase == .focus {
            completedFocus += 1
            focusedToday += includeOvertime ? elapsed : min(elapsed, duration)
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
        activeTaskID = nil
        guard !isActive else { return }
        if let next = openTasks.first { selectTask(next) } else { label = ""; select(.focus) }
    }

    func adjustTask(_ item: TaskItem, minutes: Int) {
        setTaskMinutes(item, item.minutes + minutes)
    }

    func setTaskMinutes(_ item: TaskItem, _ minutes: Int) {
        guard let i = tasks.firstIndex(where: { $0.id == item.id }) else { return }
        tasks[i].minutes = max(5, minutes)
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
        if let data = try? JSONEncoder().encode(tasks) { UserDefaults.standard.set(data, forKey: Pref.tasks) }
    }

    private static func loadTasks() -> [TaskItem] {
        guard let data = UserDefaults.standard.data(forKey: Pref.tasks) else { return [] }
        return (try? JSONDecoder().decode([TaskItem].self, from: data)) ?? []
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
