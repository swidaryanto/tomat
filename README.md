# Tomat

A Pomodoro timer that lives in the macOS menu bar. Each theme draws the timer as a small piece of hardware — an amp, a stopwatch, a radio — with a task list underneath.

## Features

- **Pomodoro cycle**: 25 min focus, 5 min short break, and a 15 min long break after every 4th focus session (all adjustable in Settings).
- **Task list**: give each task its own time box; ticking one off moves the timer on to the next. The list's tooltip shows how many focus sessions and minutes you've logged today; that count resets at midnight.
- **Focus mode**: while a session runs the list folds away to a "Now / Up next" strip. Shrink the window and it becomes a compact mini strip.
- **Side tab**: while a session is running or paused, a small tab sits on the right edge of the screen (on by default; turn it off in Settings). Click it to open the task list; click again to hide the window. The floating mini strip stays hidden while the tab is up.
- **Notch strip**: a black strip centered on the top edge of the screen, with the current task on the left and the timer on the right. It stays above the menu bar, on every Space, and over full-screen apps.
- **Overtime**: when time runs out the timer keeps counting, so you can discard or include the extra minutes.
- **Themes**: Midnight, Graphite, Graphite Light, LED, Radio and Stopwatch.
- **Global shortcut**: ⌃⌥Space starts and pauses the timer from anywhere (⇧⌘Space or ⌃⌥P in Settings).

## Requirements

- macOS 15 or later
- Xcode, or the Command Line Tools with a macOS 26 SDK

## Build and run

```sh
./bundle.sh               # swift build -c release, then wraps it into build/Tomat.app (ad-hoc signed)
open build/Tomat.app
```

Quit the running copy first (`pkill -x Tomat`), otherwise `open` just brings the old one forward.

Tomat has no Dock icon: click its timer icon in the menu bar to open it (it shows the task and time left while running), and use ⌘, for Settings.

### Tests

```sh
swift test
```

Same toolchain as `./bundle.sh`. The suite covers the timer (phases, task handoff, the 5 minute minimum, auto-complete, and today's stats resetting at midnight), the side tab (when it shows, where it sits, and how it shares the screen with the mini strip), and the notch strip (where it sits, and the shape of its corners).

### App Store build

`Tomat.xcodeproj` builds the sandboxed App Store version (App Sandbox, privacy manifest, app icon, Info.plist from `App/`). Open it in Xcode, set your team under Signing & Capabilities, then Product → Archive. The Release configuration leaves the dev flags out; `./bundle.sh` keeps them in (`-DDEV_TOOLS`).

## Dev flags

Render the UI to PNGs without clicking around. Neither flag touches your saved settings or tasks.

```sh
build/Tomat.app/Contents/MacOS/Tomat --snapshot <dir>           # every theme × {tasks, focus}, theme grid, mini strips
build/Tomat.app/Contents/MacOS/Tomat --settings-snapshot <dir>  # each Settings page, light and dark
```

The snapshot has no title bar, so the ••• menu appears to overlap the device's top-right corner. In the real window it sits in the title bar.

## Project layout

| Path | What's in it |
|---|---|
| `Sources/Tomat/AppDelegate.swift` | Menu bar item, main window, window sizing |
| `Sources/Tomat/NotchStrip.swift` | The black strip on the top edge of the screen |
| `Sources/Tomat/PomodoroTimer.swift` | Timer, phases and tasks |
| `Sources/Tomat/Theme.swift` | Theme colours and layouts |
| `Sources/Tomat/DeviceView.swift` | The timer "hardware" for each theme, and the mini strip |
| `Sources/Tomat/TaskListView.swift` | Task list |
| `Sources/Tomat/SettingsView.swift` | Settings (General, Sounds, Themes) |
| `Sources/Tomat/Snapshot.swift` | The dev render flags |
| `Tests/TomatTests/` | Unit tests (`swift test`) |
| `Package.swift` | SwiftPM package (macOS 15, Swift tools 6.0) |
| `bundle.sh` | Release build that writes `build/Tomat.app` |
| `Tomat.xcodeproj` | Sandboxed App Store archive |
| `App/` | Info.plist, entitlements, privacy manifest and app icon for the Xcode build |
| `design/` | Reference images, and `design/icon/` (Midnight app icon generator, SVGs, menu bar glyph, `Tomat.icns` copied by `bundle.sh`) |
