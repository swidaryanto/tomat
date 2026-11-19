import SwiftUI

#if DEV_TOOLS

/// Dev helper: `Tomat.app/Contents/MacOS/Tomat --snapshot <dir>` renders the popover
/// in every theme to PNGs and quits. Handy for checking themes without clicking around.
/// (Text fields render as placeholders: ImageRenderer can't draw AppKit-backed controls.)
@MainActor
enum Snapshot {
    private static var overrides: [String: Any] = [:]

    /// Highest-priority, never-saved defaults layer (the "argument domain"), so @AppStorage
    /// and Pref reads see these values while the real preferences file stays untouched.
    private static func override(_ key: String, _ value: Any) {
        overrides[key] = value
        UserDefaults.standard.setVolatileDomain(overrides, forName: UserDefaults.argumentDomain)
    }

    /// Views swap AppKit-backed controls (text fields, scroll views) for plain ones while rendering.
    private(set) static var isActive = false

    /// `--beam-clip <dir>`: the running notch with the border beam on Graphite and Graphite Light,
    /// 30 fps for 6.2s (two sweeps), then quits.
    private static func renderBeamClips(to path: String) {
        for id in Theme.all.map(\.id) {
            let theme = Theme.named(id)
            let pal = NotchPalette.for(theme)
            let dir = URL(fileURLWithPath: path).appendingPathComponent(id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<270 {
                let t = Double(i) / 30
                let v = NotchStripFace(title: "Task", time: "24:12", isDefaultTitle: true, isRunning: true,
                                       fill: pal.fill, ink: pal.ink, accent: pal.accent,
                                       beamActive: true, beamDark: theme.isDark, beamAt: t)
                    .padding(8).background(Color(white: theme.isDark ? 0.18 : 0.85))
                let r = ImageRenderer(content: v); r.scale = 4
                if let img = r.nsImage, let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent(String(format: "f%03d.png", i)))
                }
            }
        }
        exit(0)
    }

    /// `--button-clip <dir>`: the add button in every Button style (round and docked pill) on each theme's
    /// panel, 30 fps for 5s, one folder per theme, then quits.
    private static func renderButtonClips(to path: String) {
        for theme in Theme.all {
            let dir = URL(fileURLWithPath: path).appendingPathComponent(theme.id)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            MetalButtonFace.resetStills()
            // Half a second of pre-roll so the halo has faded in by the first saved frame.
            for i in -15..<150 {
                let t = 4 + Double(i) / 30
                let v = HStack(spacing: 30) {
                    ForEach(AddButtonStyle.allCases) { style in
                        VStack(spacing: 18) {
                            AddTaskButtonLabel(style: style, theme: theme, pill: false, snapshotTime: t)
                            AddTaskButtonLabel(style: style, theme: theme, pill: true, snapshotTime: t)
                        }
                    }
                }
                .padding(.horizontal, 26).padding(.vertical, 22)
                .background(theme.panel)
                let r = ImageRenderer(content: v); r.scale = 4
                guard let img = r.nsImage, i >= 0 else { continue }
                if let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent(String(format: "f%03d.png", i)))
                }
            }
        }
        exit(0)
    }

    /// `--music-debug <dir>`: starts Focus music the way a running timer does, logs the player page every
    /// 3s for 45s (state + snapshot), then quits. Uses the real cookie store, so sign-in applies.
    private static func runMusicDebug(to path: String) {
        let dir = URL(fileURLWithPath: path)
        // Optional `TOMAT_MUSIC_DELAY=<seconds>`: sit idle first, like an app left open before the timer starts.
        if let raw = ProcessInfo.processInfo.environment["TOMAT_MUSIC_DELAY"], let delay = Double(raw) {
            RunLoop.main.run(until: Date().addingTimeInterval(delay))
        }
        UserDefaults.standard.set(true, forKey: Pref.focusMusic)
        FocusMusic.shared.followTimer(running: true)
        // `TOMAT_MUSIC_QUIET=1`: no page reads until the end. Every read wakes the web process, which hides
        // the bug where WebKit suspends the hidden player before its audio starts.
        let quiet = ProcessInfo.processInfo.environment["TOMAT_MUSIC_QUIET"] == "1"
        let dumps = Int(ProcessInfo.processInfo.environment["TOMAT_MUSIC_DUMPS"] ?? "") ?? 15
        // `TOMAT_MUSIC_EXERCISE=1`: change the volume at dump 8, switch track at 16, reload at 24. Overrides go
        // in the volatile argument domain, so the user's saved volume and track are never touched.
        let exercise = ProcessInfo.processInfo.environment["TOMAT_MUSIC_EXERCISE"] == "1"
        func override(_ key: String, _ value: Any) {
            var d = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            d[key] = value
            UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
        }
        for i in 0..<dumps {
            if exercise && i == 8 {
                override(Pref.musicVolume, 0.35); FocusMusic.shared.applyVolume()
            }
            if exercise && i == 16 {
                let other = FocusMusic.tracks.first { $0.id != FocusMusic.videoID } ?? FocusMusic.tracks[0]
                override(Pref.focusTrack, other.id); FocusMusic.shared.changeTrack()
            }
            if exercise && i == 24 { FocusMusic.shared.debugReload() }
            RunLoop.main.run(until: Date().addingTimeInterval(3))
            if !quiet || i == dumps - 1 { FocusMusic.shared.debugDump(to: dir, tag: String(format: "%02d", i)) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        exit(0)
    }

    /// `--orb-clip <dir>`: frame sequences of Orb and Dots on Graphite with a synthetic song,
    /// at real speed and at 0.25x (30 fps, 3s each), then quits. Used to make preview clips.
    private static func renderOrbClips(to path: String) {
        let g = NotchPalette.for(Theme.named("console"))
        for st in [OrbState.listening, .breathing] {
            for (tag, rate) in [("1x", 1.0), ("025x", 0.25)] {
                let dir = URL(fileURLWithPath: path).appendingPathComponent("\(st.rawValue)-\(tag)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let clock = OrbClock()
                let preset = resolvePreset(st, .px20)
                for i in 0..<90 {
                    let t = Double(i) / 30 * rate
                    let beat = pow(max(0, cos(t * Double.pi * 2 * 2)), 6)   // 120 bpm kick
                    let bands = (bass: 0.3 + 0.6 * beat, mid: 0.5 + 0.3 * sin(t * 1.7), treble: 0.4 + 0.4 * sin(t * 5.3))
                    let look = clock.step(now: t, live: t < 2.2 * rate || rate < 1, bands: bands, reduceMotion: false,
                                          ring: st == .breathing)
                    let v = Canvas { context, _ in
                        NotchThinkingOrb.draw(&context, state: st, preset: preset, look: look, tint: g.accent)
                    }
                    .frame(width: 26, height: NotchThinkingOrb.side).padding(.vertical, 5).background(g.fill)
                    let r = ImageRenderer(content: v); r.scale = 8
                    if let img = r.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: dir.appendingPathComponent(String(format: "f%03d.png", i)))
                    }
                }
            }
        }
        exit(0)
    }

    /// Synthetic song for the pulse previews: a 120 bpm kick, a slow melody, busy hats.
    static func syntheticSong(_ t: Double) -> [Double] {
        let beat = pow(max(0, cos(t * Double.pi * 2 * 2)), 6)
        return (0..<9).map { b in
            let x = Double(b) / 8
            let kick = (1 - x) * (0.25 + 0.65 * beat)
            let melody = 0.45 * (0.5 + 0.5 * sin(t * 1.7 + x * 3)) * (1 - abs(x - 0.45))
            let hats = x * 0.35 * (0.5 + 0.5 * sin(t * 9.1 + x * 5))
            return min(1, kick + melody + hats)
        }
    }

    /// Bass-heavy signal for the Liquid smoothness check: a 120 bpm kick in bands 0–2,
    /// quiet mids, almost no treble, so the edge is driven by the smoothed bass spring.
    static func bassHeavySong(_ t: Double) -> [Double] {
        let beat = pow(max(0, cos(t * Double.pi * 2 * 2)), 6)
        return (0..<9).map { b in
            if b < 3 { return min(1, 0.28 + 0.72 * beat) }
            if b < 6 { return min(1, 0.08 + 0.12 * beat + 0.08 * (0.5 + 0.5 * sin(t * 1.3))) }
            return 0.04 + 0.05 * (0.5 + 0.5 * sin(t * 3.1))
        }
    }

    /// `--pulse-check <dir>`: Motion's check. 3s of each style (TOMAT_PULSE_STYLES, default liquid)
    /// at 1x and 0.25x, on Graphite (dark) and Graphite Light.
    /// Liquid is 60 fps and renders both music (synthetic song) and the timer wave (idle).
    /// Wave and Glow are 30 fps, music only. Folders `<style>-<mode>-<tag>`.
    private static func renderPulseCheck(to path: String) {
        let names = (ProcessInfo.processInfo.environment["TOMAT_PULSE_STYLES"] ?? "liquid").split(separator: ",")
        let themes = ["console", "consoleLight"]
        for name in names {
            guard let style = PulseStyle(rawValue: String(name)) else { continue }
            let fps = style == .liquid ? 60.0 : 30.0
            let frames = Int(3 * fps)
            let lead = style == .liquid ? 1.0 : 0.5
            let modes: [(String, Bool)] = style == .liquid ? [("music", true), ("idle", false)] : [("music", true)]
            for (mode, withMusic) in modes {
                for (tag, rate) in [("1x", 1.0), ("025x", 0.25)] {
                    let dir = URL(fileURLWithPath: path).appendingPathComponent("\(style.rawValue)-\(mode)-\(tag)")
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let clocks = themes.map { _ in PulseClock() }
                    // Lead-in so the start ramp (and Liquid's 300ms gate) has finished by the first saved frame.
                    for i in -Int(lead * fps / rate)..<frames {
                        let t = lead + Double(i) / fps * rate
                        let rows = VStack(spacing: 6) {
                            ForEach(Array(themes.enumerated()), id: \.offset) { k, id in
                                let theme = Theme.named(id)
                                let p = NotchPalette.for(theme)
                                let music: [Double]? = withMusic ? syntheticSong(t) : nil
                                let look = clocks[k].step(now: t, live: true, music: music, still: false)
                                ZStack {
                                    NotchStripShape().fill(p.fill)
                                    NotchBeam(active: true, dark: theme.isDark, at: t)
                                    HStack(spacing: 8) {
                                        Text("Task").font(.system(size: 11, weight: .semibold))
                                        Spacer(minLength: 0)
                                        Canvas { c, _ in PulseArt.draw(&c, style: style, look: look, tint: p.accent, light: !theme.isDark) }
                                            .frame(width: PulseArt.size.width, height: PulseArt.size.height)
                                        Spacer(minLength: 0)
                                        Text("24:51").font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    }
                                    .foregroundStyle(p.ink)
                                    .padding(.horizontal, NotchStripGeometry.contentInset)
                                }
                                .frame(width: NotchStripGeometry.width, height: NotchStripGeometry.height)
                            }
                        }
                        .padding(8).background(Color(white: 0.5))
                        guard i >= 0 else { continue }
                        let r = ImageRenderer(content: rows); r.scale = 4
                        if let img = r.nsImage, let tiff = img.tiffRepresentation,
                           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                            try? png.write(to: dir.appendingPathComponent(String(format: "f%03d.png", i)))
                        }
                    }
                }
            }
        }
        exit(0)
    }

    /// `--pulse-clip <dir>`: Wave, Glow and Liquid in the notch on all six themes with a synthetic song,
    /// 30 fps for 5s: music to 2.6s, the timer wave to 3.8s, then stopped (eases to still). One folder per
    /// style, each frame the six themes stacked. `TOMAT_PULSE_STYLES=wave,glow` picks styles.
    private static func renderPulseClips(to path: String) {
        let names = (ProcessInfo.processInfo.environment["TOMAT_PULSE_STYLES"] ?? "wave,glow,liquid").split(separator: ",")
        let themes = ["midnight", "console", "consoleLight", "led", "radio", "pocket"]
        for name in names {
            guard let style = PulseStyle(rawValue: String(name)) else { continue }
            let dir = URL(fileURLWithPath: path).appendingPathComponent(style.rawValue)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let clocks = themes.map { _ in PulseClock() }
            for i in 0..<150 {
                let t = Double(i) / 30
                let beat = pow(max(0, cos(t * Double.pi * 2 * 2)), 6)   // 120 bpm kick
                let music: [Double]? = t < 2.6 ? (0..<9).map { b in
                    let x = Double(b) / 8
                    let kick = (1 - x) * (0.25 + 0.65 * beat)
                    let melody = 0.45 * (0.5 + 0.5 * sin(t * 1.7 + x * 3)) * (1 - abs(x - 0.45))
                    let hats = x * 0.35 * (0.5 + 0.5 * sin(t * 9.1 + x * 5))
                    return min(1, kick + melody + hats)
                } : nil
                let live = t < 3.8
                let rows = VStack(spacing: 6) {
                    ForEach(Array(themes.enumerated()), id: \.offset) { k, id in
                        let theme = Theme.named(id)
                        let p = NotchPalette.for(theme)
                        let look = clocks[k].step(now: t, live: live, music: music, still: false)
                        ZStack {
                            NotchStripShape().fill(p.fill)
                            NotchBeam(active: live, dark: theme.isDark, at: t)
                            HStack(spacing: 8) {
                                Text("Task").font(.system(size: 11, weight: .semibold))
                                Spacer(minLength: 0)
                                Canvas { c, _ in PulseArt.draw(&c, style: style, look: look, tint: p.accent, alpha: live ? 1 : 0.45, light: !theme.isDark) }
                                    .frame(width: PulseArt.size.width, height: PulseArt.size.height)
                                Spacer(minLength: 0)
                                Text("24:51").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            }
                            .foregroundStyle(p.ink)
                            .padding(.horizontal, NotchStripGeometry.contentInset)
                        }
                        .frame(width: NotchStripGeometry.width, height: NotchStripGeometry.height)
                    }
                }
                .padding(8).background(Color(white: 0.5))
                let r = ImageRenderer(content: rows); r.scale = 4
                if let img = r.nsImage, let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent(String(format: "f%03d.png", i)))
                }
            }
        }
        exit(0)
    }

    /// `--notch-snapshot <dir>`: the notch in each pulse style, running, for a few themes, then quits.
    private static func renderNotchPulses(to path: String) {
        let dir = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Every thought-orb state at notch size, a few instants each, on Graphite.
        let g = NotchPalette.for(Theme.named("console"))
        for st in OrbState.allCases {
            for (k, t) in [0.4, 1.3, 2.6].enumerated() {
                let p = resolvePreset(st, .px20)
                let v = Canvas { context, _ in
                    let base = OrbSize.px20.value
                    let zoom = NotchThinkingOrb.side / base
                    context.translateBy(x: 13 - base * zoom / 2, y: 5)
                    context.scaleBy(x: zoom, y: zoom)
                    for d in orbFrame(p, size: base, t: t * p.speed).dots {
                        context.fill(Path(ellipseIn: CGRect(x: d.x - d.r, y: d.y - d.r, width: d.r * 2, height: d.r * 2)),
                                     with: .color(g.accent.opacity(d.a * (0.3 + 0.7 * (1 - d.white)))))
                    }
                }
                .frame(width: 26, height: 28).background(g.fill)
                let r = ImageRenderer(content: v); r.scale = 8
                if let img = r.nsImage, let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent("state-\(st.rawValue)-\(k).png"))
                }
            }
        }
        let music: [Double] = [0.9, 0.8, 0.6, 0.5, 0.45, 0.35, 0.3, 0.2, 0.15]
        for style in PulseStyle.allCases {
            override(Pref.pulseStyle, style.rawValue)
            for id in ["console", "midnight", "pocket"] {
                let p = NotchPalette.for(Theme.named(id))
                for (name, levels) in [("timer", nil as [Double]?), ("music", music)] {
                    let face = HStack(spacing: 8) {
                        Text("Task").font(.system(size: 11, weight: .semibold))
                        Spacer(minLength: 0)
                        NotchPulseBars(isRunning: true, reduceMotion: false, color: p.accent, idle: p.accent.opacity(0.45), levels: levels)
                        Spacer(minLength: 0)
                        Text("24:51").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(p.ink)
                    .padding(.horizontal, 14)
                    .frame(width: 186, height: 28)
                    .background(NotchStripShape().fill(p.fill))
                    let r = ImageRenderer(content: face)
                    r.scale = 4
                    if let img = r.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: dir.appendingPathComponent("\(style.rawValue)-\(id)-\(name).png"))
                    }
                }
            }
        }
        exit(0)
    }

    static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--notch-snapshot"), i + 1 < args.count { renderNotchPulses(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--pulse-check"), i + 1 < args.count { renderPulseCheck(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--pulse-clip"), i + 1 < args.count { renderPulseClips(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--orb-clip"), i + 1 < args.count { renderOrbClips(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--music-debug"), i + 1 < args.count { runMusicDebug(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--beam-clip"), i + 1 < args.count { renderBeamClips(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--button-clip"), i + 1 < args.count { renderButtonClips(to: args[i + 1]) }
        if let i = args.firstIndex(of: "--settings-snapshot"), i + 1 < args.count { renderSettingsPages(to: args[i + 1]) }
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        isActive = true
        // Never touch the user's saved data: settings go in a temporary in-memory layer,
        // and the timer gets sample tasks that are not saved.
        PomodoroTimer.shared.useSampleTasks([
            TaskItem(title: "One way", minutes: 25),
            TaskItem(title: "Reply emails", minutes: 45),
            TaskItem(title: "Vitamin", minutes: 5, done: true),
        ])
        for theme in Theme.all {
            for (layout, name) in [(WindowLayout.tasks, "tasks"), (.focus, "focus")] {
                override(Pref.theme, theme.id)
                WindowLayout.forced = layout
                let view = ContentView()
                    .environment(PomodoroTimer.shared)
                    .frame(width: ContentView.listWidth,
                           height: layout == .focus ? nil : ContentView.listDefaultHeight - 28) // focus: natural height
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent("\(theme.id)-\(name).png"))
                }
            }
        }
        // Theme picker thumbnails (still "12:30" previews), laid out like the Themes tab.
        let grid = VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<((Theme.all.count + 1) / 2), id: \.self) { row in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Theme.all[(row * 2)..<min(row * 2 + 2, Theme.all.count)]) { theme in
                        VStack(alignment: .leading, spacing: 8) {
                            DeviceView(theme: theme)
                                .environment(\.isThemePreview, true)
                                .environment(\.colorScheme, theme.isDark ? .dark : .light)
                                .frame(width: 320)
                                .scaleEffect(0.6)
                                .frame(width: 192, height: 150)
                            Text(theme.name).font(.system(size: 13, weight: .medium))
                        }
                    }
                }
            }
        }
        .padding(20)
        .environment(PomodoroTimer.shared)
        .background(Color(nsColor: .windowBackgroundColor))
        let gridRenderer = ImageRenderer(content: grid)
        gridRenderer.scale = 2
        if let image = gridRenderer.nsImage, let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("theme-grid.png"))
        }

        // Mini timer strip ("tuck it in the corner") per theme.
        WindowLayout.forced = .focus
        WindowState.shared.isMini = true
        for theme in Theme.all {
            override(Pref.theme, theme.id)
            let floor = AppDelegate.miniMinSize(for: theme) // worst case: the smallest allowed strip
            let renderer = ImageRenderer(content: ContentView().environment(PomodoroTimer.shared)
                .frame(width: floor.width, height: floor.height))
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("mini-\(theme.id).png"))
            }
        }
        WindowState.shared.isMini = false

        // One enlarged example per fluid layout, to check scaling.
        for themeID in ["midnight", "radio"] {
        override(Pref.theme, themeID)
        for (layout, name, size) in [(WindowLayout.focus, "focus", CGSize(width: 460, height: 560)),
                                     (.tasks, "tasks", CGSize(width: 520, height: 760))] {
            WindowLayout.forced = layout
            let renderer = ImageRenderer(content: ContentView().environment(PomodoroTimer.shared)
                .frame(width: size.width, height: size.height))
            renderer.scale = 1
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("big-\(themeID)-\(name).png"))
            }
        }
        }
        exit(0)
    }
}





extension Snapshot {
    /// Dev helper: `--settings-snapshot <dir>` renders each Settings page to a PNG and quits.
    /// Drawn through a real (off-screen) window so AppKit-backed controls render, which ImageRenderer can't do.
    static func renderSettingsPages(to path: String) {
        let dir = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
        for page in SettingsView.Page.allCases {
            let host = NSHostingView(rootView: SettingsView(page: page, fillsWindow: false).environment(PomodoroTimer.shared))
            let size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4)) // let SwiftUI settle
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: dir.appendingPathComponent("settings-\(page.rawValue.lowercased())\(suffix).png"))
            }
            window.orderOut(nil)
        }
        }
        exit(0)
    }
}

#else

/// App Store builds leave the render flags out; views still ask whether a snapshot is running.
enum Snapshot {
    static let isActive = false
}

#endif
