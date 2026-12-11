# Tomat

A Pomodoro timer that lives in the macOS menu bar. Each theme draws the timer as a small piece of hardware — an amp, a stopwatch, a radio — with a task list underneath.

## Features

- **Pomodoro cycle**: 25 min focus, 5 min short break, and a 15 min long break after every 4th focus session (all adjustable on the Timer tab).
- **Task list**: give each task its own time box; ticking one off moves the timer on to the next. A finished focus session ticks the current task off too (on by default). The list's tooltip shows how many focus sessions and minutes you've logged today; that count resets at midnight.
- **Focus mode**: while a session runs the list folds away to a "Now / Up next" strip. Shrink the window and it becomes a compact mini strip.
- **Side tab**: while a session is running or paused, a small tab sits on the right edge of the screen (the default mini strip; Device, Minimal, and Notch are the others). Click it to open the task list; click again to hide the window. The floating mini strip stays hidden while the tab is up.
- **Notch**: with the mini strip set to Notch, a strip in the theme's colours sits centered on the top edge, task on the left and timer on the right. It stays above the menu bar, on every Space, and over full-screen apps. With no task name, a pulse between them follows focus music, or a quiet wave with the timer: Bars, Orb, Dots, Wave, Glow, or Liquid. The notch beam travels the edge (on by default; off in Low Power Mode and with Reduce Motion).
- **Focus music**: lofi from YouTube while the timer runs, pausing when the timer does (off by default). Tracks are Morning frog, Windy puppy, Frog therapy, Autumn kitty, and Autumn paws. Sign in to YouTube in Settings to skip ads.
- **Overtime**: when time runs out the timer keeps counting, so you can discard or include the extra minutes.
- **Themes**: Midnight, Graphite, Graphite Light, LED, Radio and Stopwatch.
- **Global shortcut**: ⌃⌥Space starts and pauses the timer from anywhere (⇧⌘Space, ⌃⌥P, or Off in Settings).

Settings (⌘,) has four tabs: General, Timer, Sounds, and Themes. General is the hotkey, float on top (while the timer runs, at 60% until you hover), the mini strip, button style, the pulse, the notch beam, the menu-bar task, ticking off a finished task, launch at login, and focus music (track, volume, and YouTube sign-in). Timer is the session lengths, the new-task duration, and overtime. Sounds is button volume and the focus chime (on, every 5 minutes), plus a separate overtime chime; the speaker under the list mutes key clicks, not chimes or alarms. Themes is the six looks above.

The notch pulse listens to Tomat's own focus music, so macOS asks once for audio capture. The prompt is `NSAudioCaptureUsageDescription` in `App/Info.plist` ("Tomat listens to its focus music so the notch pulse can follow the song."). `./bundle.sh` writes the same key. The sandboxed build also sets `com.apple.security.device.audio-input` in `App/Tomat.entitlements`.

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

Render the UI to PNGs without clicking around. `./bundle.sh` keeps these flags (`-DDEV_TOOLS`); the App Store build leaves them out. Each one takes a directory, writes into it, and quits. They leave saved settings and tasks alone, except `--music-debug`, which turns Focus music on in your settings so the player starts the way a running timer does.

```shbuild/Tomat.app/Contents/MacOS/Tomat --snapshot <dir>           # every theme × {tasks, focus}, theme grid, mini strips
build/Tomat.app/Contents/MacOS/Tomat --settings-snapshot <dir>  # each Settings page, light and dark
build/Tomat.app/Contents/MacOS/Tomat --notch-snapshot <dir>     # each pulse style, timer and music, on Graphite, Midnight, and Stopwatch
build/Tomat.app/Contents/MacOS/Tomat --pulse-clip <dir>         # Wave, Glow, and Liquid, 30 fps for 5s, six themes stacked
build/Tomat.app/Contents/MacOS/Tomat --pulse-check <dir>        # 3s at 1× and 0.25× on Graphite and Graphite Light (default: Liquid)
build/Tomat.app/Contents/MacOS/Tomat --orb-clip <dir>           # Orb and Dots on Graphite, 30 fps for 3s, at 1× and 0.25×
build/Tomat.app/Contents/MacOS/Tomat --beam-clip <dir>          # border beam on every theme, 30 fps for 9s
build/Tomat.app/Contents/MacOS/Tomat --button-clip <dir>        # every button style, round and pill, 30 fps for 5s
build/Tomat.app/Contents/MacOS/Tomat --music-debug <dir>        # play Focus music and log the player every 3s for 45s
build/Tomat.app/Contents/MacOS/Tomat --concepts <dir>           # static icon mock-ups; nothing here is wired to the app
```

The snapshot has no title bar, so the ••• menu appears to overlap the device's top-right corner. In the real window it sits in the title bar.

## Project layout

| Path | What's in it |
|---|---|
| `Sources/Tomat/AppDelegate.swift` | Menu bar item, main window, window sizing |
| `Sources/Tomat/NotchStrip.swift` | The top-edge strip, its pulse, and the beam |
| `Sources/Tomat/FocusMusic.swift` | Lofi from YouTube while the timer runs |
| `Sources/Tomat/MusicTap.swift` | Listens to that playback for the notch pulse |
| `Sources/Tomat/PomodoroTimer.swift` | Timer, phases and tasks |
| `Sources/Tomat/Theme.swift` | Theme colours and layouts |
| `Sources/Tomat/DeviceView.swift` | The timer "hardware" for each theme, and the mini strip |
| `Sources/Tomat/TaskListView.swift` | Task list |
| `Sources/Tomat/SettingsView.swift` | Settings (General, Timer, Sounds, Themes) |
| `Sources/Tomat/Snapshot.swift` | The dev render flags |
| `Tests/TomatTests/` | Unit tests (`swift test`) |
| `Package.swift` | SwiftPM package (macOS 15, Swift tools 6.0) |
| `bundle.sh` | Release build that writes `build/Tomat.app` |
| `Tomat.xcodeproj` | Sandboxed App Store archive |
| `App/` | Info.plist, entitlements, privacy manifest and app icon for the Xcode build |
| `design/` | Reference images, and `design/icon/` (Midnight app icon generator, SVGs, menu bar glyph, `Tomat.icns` copied by `bundle.sh`) |
