import Foundation

/// The three window variants (View menu, ⌃1–⌃3).
enum WindowLayout: String, CaseIterable, Identifiable {
    case timer, timerList, list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .timer: "Timer"
        case .timerList: "Timer + List"
        case .list: "List"
        }
    }

    /// ⌃1 / ⌃2 / ⌃3
    var shortcut: String {
        switch self {
        case .timer: "1"
        case .timerList: "2"
        case .list: "3"
        }
    }

    static var current: WindowLayout { WindowLayout(rawValue: Pref.string(Pref.layout)) ?? .timerList }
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
    static let floatOnTop = "floatOnTop"         // "never" | "running" | "always"
    static let tasks = "tasks"
    static let layout = "windowLayout"          // WindowLayout raw value
    static let timerSize = "timerWindowSize"    // "w,h" the user last resized the timer-only window to
    static let listSize = "listWindowSize"      // "w,h" for the two list layouts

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
            floatOnTop: "running",
            layout: WindowLayout.timerList.rawValue,
        ])
    }

    static func int(_ key: String) -> Int { UserDefaults.standard.integer(forKey: key) }
    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
}
