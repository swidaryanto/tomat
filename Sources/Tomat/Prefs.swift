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
    /// Legacy toggle. Read once by `migrateSideTabPreference`, then removed. Defaulted on.
    static let showSideTab = "showSideTab"
    /// Set after that migration so a later Mini strip choice is not overwritten.
    static let miniStripSideTabMigrated = "miniStripSideTabMigrated"
    static let sideTabFraction = "sideTabFraction" // 0 top … 1 bottom along the screen edge
    static let floatOnTop = "floatOnTop"         // "never" | "running" | "always"
    static let miniStyle = "miniStyle"           // MiniStyle.device | .minimal | .sideTab | .notch

    /// What the shrunk timer is.
    /// Device and Minimal are the floating strip. Side tab replaces it with the edge tab,
    /// and Notch replaces it with the top-edge strip.
    enum MiniStyle {
        static let device = "device"
        static let minimal = "minimal"
        static let sideTab = "sideTab"
        static let notch = "notch"

        static func showsNotch(_ style: String) -> Bool { style == notch }

        static func showsSideTab(_ style: String) -> Bool { style == sideTab }
    }

    static let focusMusic = "focusMusic"       // YouTube lofi while the timer runs
    static let addButtonStyle = "addButtonStyle" // AddButtonStyle: "classic", "chromatic", "silver", "gold"
    static let notchBeam = "notchBeam"         // edge glow while the notch is up; hidden in Low Power Mode and with Reduce Motion
    static let pulseStyle = "pulseStyle"       // notch pulse: "bars", "orb", "dots", "wave", "glow" or "liquid"
    static let musicVolume = "musicVolume"     // Focus music volume, 0…1
    static let focusTrack = "focusTrack"       // YouTube video ID of the chosen focus track
    static let youtubeHandle = "youtubeHandle" // "@handle" once signed in to YouTube, else ""
    static let floatOpacity = "floatOpacity"     // 0.2, 0.6, or 1: opacity while floating, until hovered
    /// The only opacities the slider allows. Older saved values snap to the nearest of these on read.
    static let floatOpacityStops: [Double] = [0.2, 0.6, 1.0]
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
            showSideTab: true, // legacy default, so the one-time migration still sees "on"
            autoCompleteTasks: true,
            floatOnTop: "running",
            floatOpacity: 0.6,
            miniStyle: MiniStyle.device,
            focusMusic: false,
            musicVolume: 0.6,
        ])
        migrateSideTabPreference(in: .standard)
    }

    /// The old Show side tab toggle defaulted on. Fold a `true` into Mini strip → Side tab once,
    /// then drop the key so later picker changes stick.
    static func migrateSideTabPreference(in defaults: UserDefaults) {
        guard defaults.object(forKey: miniStripSideTabMigrated) == nil else { return }
        if defaults.bool(forKey: showSideTab) {
            defaults.set(MiniStyle.sideTab, forKey: miniStyle)
        }
        defaults.set(true, forKey: miniStripSideTabMigrated)
        defaults.removeObject(forKey: showSideTab)
    }

    /// Edge tab is on only when Mini strip is Side tab.
    /// Device and Minimal keep the floating strip. Notch hides that window and uses the top-edge strip.
    static func showsSideTab(in defaults: UserDefaults = .standard) -> Bool {
        MiniStyle.showsSideTab(defaults.string(forKey: miniStyle) ?? MiniStyle.device)
    }

    static func int(_ key: String) -> Int { UserDefaults.standard.integer(forKey: key) }
    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func double(_ key: String) -> Double { UserDefaults.standard.double(forKey: key) }
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }

    /// Stored float opacity, snapped to 20%, 60%, or 100%. A tie lands on the higher stop.
    static func floatOpacityValue(in defaults: UserDefaults = .standard) -> Double {
        snappedFloatOpacity(defaults.double(forKey: floatOpacity))
    }

    static func snappedFloatOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 0.6 }
        let percent = Int((value * 100).rounded())
        var best = floatOpacityStops[1]
        var bestDistance = Int.max
        for stop in floatOpacityStops {
            let distance = abs(Int((stop * 100).rounded()) - percent)
            if distance < bestDistance || (distance == bestDistance && stop > best) {
                best = stop
                bestDistance = distance
            }
        }
        return best
    }
}

/// Smallest focus session or task time box. Shared by the −/+ keys, task time boxes,
/// and the Settings steppers for focus, long break, and new tasks.
enum DurationLimit {
    static let minimumMinutes = 5
    static var minimumSeconds: TimeInterval { TimeInterval(minimumMinutes * 60) }
}
