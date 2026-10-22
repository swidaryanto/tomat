import Foundation

/// What the main window shows. Not a user setting: focus mode picks it automatically.
/// `.focus` while a focus session runs (timer + "Now / Up next" strip, or the mini strip when shrunk),
/// `.tasks` otherwise (timer + task list).
@MainActor
enum WindowLayout: Equatable {
    case focus, tasks

    /// Snapshots and the side tab force a layout instead of following the timer.
    /// Stored on `WindowState` so SwiftUI redraws when it changes.
    static var forced: WindowLayout? {
        get { WindowState.shared.forcedLayout }
        set { WindowState.shared.forcedLayout = newValue }
    }

    static var current: WindowLayout { forced ?? (PomodoroTimer.shared.isFocusing ? .focus : .tasks) }
}

/// UserDefaults keys shared by @AppStorage in views and plain reads in the model.
enum Pref {
    static let theme = "theme"
    static let focus = "focusMinutes"
    static let short = "shortMinutes"
    static let long = "longMinutes"
    static let newTask = "newTaskMinutes"
    static let clickSound = "clickSound"
    static let buttonVolume = "buttonVolume"
    static let chime = "chimeEnabled"
    static let chimeInterval = "chimeInterval"
    static let overtime = "overtimeEnabled"
    static let overtimeChime = "overtimeChime"   // "off" | "gentle" | "minute"
    static let hotkey = "hotkey"
    static let menuBarTask = "menuBarShowsTask"
    static let showSideTab = "showSideTab"      // edge tab while a session is running or paused
    static let sideTabFraction = "sideTabFraction" // 0 top … 1 bottom along the screen edge
    static let floatOnTop = "floatOnTop"         // "never" | "running" | "always"
    static let miniStyle = "miniStyle"           // "device" | "minimal": the mini strip's look
    static let floatOpacity = "floatOpacity"     // 0.2–1: the window's opacity while it floats, until hovered
    static let tasks = "tasks"
    static let dailyStats = "dailyStats"     // DailyFocus for the current calendar day
    static let autoCompleteTasks = "autoCompleteTasks" // tick off the active task when its focus session ends
    static let focusSize = "focusWindowSize"    // "w,h" the user last gave the window while focusing
    static let listSize = "listWindowSize"      // "w,h" with the task list showing

    /// Registered defaults are what plain reads return before the user changes anything.
    /// Keep them in sync with the @AppStorage defaults in the views.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            theme: "midnight",
            focus: 25, short: 5, long: 15, newTask: 25,
            clickSound: true, buttonVolume: 0.4,
            chime: true, chimeInterval: 5,
            overtime: true, overtimeChime: "gentle",
            hotkey: HotkeyPreset.ctrlOptSpace.rawValue,
            menuBarTask: true,
            showSideTab: true,
            autoCompleteTasks: true,
            floatOnTop: "running",
            floatOpacity: 0.6,
            miniStyle: "device",
        ])
    }

    static func int(_ key: String) -> Int { UserDefaults.standard.integer(forKey: key) }
    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
}

/// Smallest focus session or task time box. Shared by the −/+ keys, task time boxes,
/// and the Settings steppers for focus, long break, and new tasks.
enum DurationLimit {
    static let minimumMinutes = 5
    static var minimumSeconds: TimeInterval { TimeInterval(minimumMinutes * 60) }
}
