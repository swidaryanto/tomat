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

    /// `--notch-snapshot <dir>`: the notch in each pulse style, running, for a few themes, then quits.
    private static func renderNotchPulses(to path: String) {
        let dir = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
