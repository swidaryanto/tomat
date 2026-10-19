# Tomat

A Pomodoro timer that lives in the macOS menu bar. Each theme draws the timer as a small piece of hardware — an amp, a stopwatch, a radio — with a task list underneath.

## Features

- **Pomodoro cycle**: 25 min focus, 5 min short break, and a 15 min long break after every 4th focus session (all adjustable in Settings).
- **Task list**: give each task its own time box; ticking one off moves the timer on to the next.
- **Focus mode**: while a session runs the list folds away to a "Now / Up next" strip. Shrink the window and it becomes a compact mini strip.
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
| `Sources/Tomat/PomodoroTimer.swift` | Timer, phases and tasks |
| `Sources/Tomat/Theme.swift` | Theme colours and layouts |
| `Sources/Tomat/DeviceView.swift` | The timer "hardware" for each theme, and the mini strip |
| `Sources/Tomat/TaskListView.swift` | Task list |
| `Sources/Tomat/SettingsView.swift` | Settings (General, Sounds, Themes) |
| `Sources/Tomat/Snapshot.swift` | The dev render flags |
| `App/` | Info.plist, entitlements, privacy manifest and app icon for the Xcode build |
| `design/` | Reference images, and `design/icon/` (Midnight app icon generator, SVGs, menu bar glyph, `Tomat.icns` copied by `bundle.sh`) |
