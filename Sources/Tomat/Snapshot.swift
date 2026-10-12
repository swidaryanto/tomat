import SwiftUI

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

    static func runIfRequested() {
        let args = CommandLine.arguments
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
            for layout in WindowLayout.allCases {
                override(Pref.theme, theme.id)
                override(Pref.layout, layout.rawValue)
                let size = ContentView.size(for: layout)
                let view = ContentView()
                    .environment(PomodoroTimer.shared)
                    .frame(width: size.width, height: layout == .timer ? nil : size.height - 28) // timer: natural height
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent("\(theme.id)-\(layout.rawValue).png"))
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
        override(Pref.layout, WindowLayout.timer.rawValue)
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
        for (layout, size) in [(WindowLayout.timer, CGSize(width: 460, height: 560)),
                               (WindowLayout.timerList, CGSize(width: 520, height: 760))] {
            override(Pref.layout, layout.rawValue)
            let renderer = ImageRenderer(content: ContentView().environment(PomodoroTimer.shared)
                .frame(width: size.width, height: size.height))
            renderer.scale = 1
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("big-\(themeID)-\(layout.rawValue).png"))
            }
        }
        }
        exit(0)
    }
}




