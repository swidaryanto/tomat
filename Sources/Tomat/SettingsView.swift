import AppKit
import ServiceManagement
import SwiftUI

/// A segmented switch between three short pages, and the page underneath.
/// The window shows "Tomat Settings" in its (transparent) title bar, so there's no header here.
struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general = "General", sounds = "Sounds", themes = "Themes"
        var id: String { rawValue }
    }

    @State private var page: Page
    /// System light/dark, copied from this window's AppKit appearance. Not the timer theme.
    /// Nil until the window exists, so a snapshot can force aqua or darkAqua before SwiftUI locks a scheme.
    @State private var systemScheme: ColorScheme?

    /// `systemScheme` is nil for snapshots, which pin the window themselves and then
    /// let `SettingsSchemeMirror` copy that appearance. The real window passes the
    /// system scheme so the first frame is already locked.
    init(page: Page = .general, systemScheme: ColorScheme? = nil) {
        _page = State(initialValue: page)
        _systemScheme = State(initialValue: systemScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            PageTabs(selection: $page)
                .padding(.horizontal, 20)
                .padding(.top, 6) // just under the title bar
                .padding(.bottom, 8) // scrolled content (Themes) never butts against the tabs

            switch page {
            case .general: SettingsForm { GeneralSection(); TimerSection() }
            case .sounds: SettingsForm { VolumeSection(); ChimeSection() }
            case .themes: ThemeSettings()
            }
        }
        // Height follows the main window (set by AppDelegate.showSettings); pages scroll if it's short.
        .frame(width: 480)
        .frame(minHeight: 392, maxHeight: .infinity)
        // System control background (light gray / near-black), including under the transparent title bar.
        // Not Theme.panel and not a fixed white — Settings follows macOS Appearance, like System Settings.
        .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
        // Concrete scheme matching the window. A light timer theme must not leave this nil:
        // SwiftUI would keep system-dark labels on a light page (white on white).
        .preferredColorScheme(systemScheme)
        .background(SettingsSchemeMirror(scheme: $systemScheme))
    }
}

/// Tabs in a light track; the selected one fills with the accent color, like System Settings.
private struct PageTabs: View {
    @Binding var selection: SettingsView.Page

    var body: some View {
        let pages = SettingsView.Page.allCases
        HStack(spacing: 0) {
            ForEach(Array(pages.enumerated()), id: \.element) { i, page in
                let selected = page == selection
                // Hairline between two unselected tabs only.
                if i > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.15))
                        .frame(width: 1, height: 14)
                        .opacity(selected || pages[i - 1] == selection ? 0 : 1)
                }
                Button { selection = page } label: {
                    Text(page.rawValue)
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(selected ? Color.accentColor : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

/// Grouped form on the window background, shared by every page.
private struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

private struct GeneralSection: View {
    @AppStorage(Pref.hotkey) private var hotkey = HotkeyPreset.ctrlOptSpace.rawValue
    @AppStorage(Pref.menuBarTask) private var menuBarTask = true
    @AppStorage(Pref.showSideTab) private var showSideTab = true
    @AppStorage(Pref.autoCompleteTasks) private var autoCompleteTasks = true
    @AppStorage(Pref.floatOnTop) private var floatOnTop = "running"
    @AppStorage(Pref.floatOpacity) private var floatOpacity = 0.6
    @AppStorage(Pref.miniStyle) private var miniStyle = "device"
    /// Bumped after a register/unregister so the toggle re-reads SMAppService.
    @State private var launchAtLoginRevision = 0
    @State private var launchAtLoginError: String?

    var body: some View {
        Section {
            Picker(selection: $hotkey) {
                ForEach(HotkeyPreset.allCases) { Text($0.title).tag($0.rawValue) }
            } label: {
                Label("Quick start hotkey", systemImage: "command")
            }
            Picker(selection: $floatOnTop) {
                Text("Never").tag("never")
                Text("While timer runs").tag("running")
                Text("Always").tag("always")
            } label: {
                Label("Float on top", systemImage: "macwindow.on.rectangle")
            }
            LabeledContent {
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { floatOpacity }, set: { floatOpacity = ($0 * 10).rounded() / 10 }),
                           in: 0.2...1, step: 0.1)
                        .frame(width: 130)
                    Text("\(Int((floatOpacity * 100).rounded()))%").monospacedDigit().frame(width: 34, alignment: .trailing)
                }
            } label: {
                Label("Opacity while floating", systemImage: "circle.lefthalf.filled")
                Text("Back to solid when you hover over it.")
            }
            .disabled(floatOnTop == "never")
            Picker(selection: $miniStyle) {
                Text("Device").tag("device")
                Text("Minimal").tag("minimal")
            } label: {
                Label("Mini strip", systemImage: "rectangle.compress.vertical")
                Text("Minimal shows only the screen; pause appears on hover.")
            }
            Toggle(isOn: $menuBarTask) {
                Label("Show task in menu bar", systemImage: "menubar.rectangle")
            }
            Toggle(isOn: $showSideTab) {
                Label("Show side tab", systemImage: "sidebar.right")
            }
            Toggle(isOn: $autoCompleteTasks) {
                Label("Tick off task when its session ends", systemImage: "checkmark.circle")
            }
            // SMAppService.mainApp (macOS 13+). Status is read from the service, not stored in Prefs.
            Toggle(isOn: launchAtLogin) {
                Label("Launch at login", systemImage: "power")
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                } else if launchAtLoginStatus == .requiresApproval {
                    Text("Approve Tomat in System Settings → General → Login Items.")
                }
            }
        }
        .onChange(of: hotkey) { _, new in HotKeyCenter.shared.apply(HotkeyPreset(rawValue: new) ?? .off) }
        .onAppear { launchAtLoginRevision += 1 }
    }

    /// Live registration status. `launchAtLoginRevision` is read so SwiftUI refreshes after we change it.
    private var launchAtLoginStatus: SMAppService.Status {
        _ = launchAtLoginRevision
        return SMAppService.mainApp.status
    }

    private var launchAtLogin: Binding<Bool> {
        Binding(
            get: { launchAtLoginStatus == .enabled || launchAtLoginStatus == .requiresApproval },
            set: { setLaunchAtLogin($0) }
        )
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            launchAtLoginError = nil
        } catch {
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            launchAtLoginError = message.isEmpty ? "Couldn't update the login item." : message
        }
        launchAtLoginRevision += 1
    }
}

private struct TimerSection: View {
    @Environment(PomodoroTimer.self) private var timer
    @AppStorage(Pref.focus) private var focus = 25
    @AppStorage(Pref.short) private var short = 5
    @AppStorage(Pref.long) private var long = 15
    @AppStorage(Pref.newTask) private var newTask = 25
    @AppStorage(Pref.overtime) private var overtime = true

    var body: some View {
        Section("Timer") {
            minutesStepper("Focus", systemImage: "timer", value: $focus, range: DurationLimit.minimumMinutes...120, step: 5)
            minutesStepper("Short break", systemImage: "cup.and.saucer", value: $short, range: 1...30, step: 1)
            minutesStepper("Long break", systemImage: "bed.double", value: $long, range: DurationLimit.minimumMinutes...60, step: 5)
            minutesStepper("New task duration", systemImage: "plus.circle", value: $newTask, range: DurationLimit.minimumMinutes...180, step: 5)
            Toggle(isOn: $overtime) {
                Label("Overtime", systemImage: "forward.end")
                Text("Keep counting after zero instead of ending the session.")
            }
        }
        .onChange(of: focus) { timer.refreshIdleDuration() }
        .onChange(of: short) { timer.refreshIdleDuration() }
        .onChange(of: long) { timer.refreshIdleDuration() }
    }

    private func minutesStepper(_ title: String, systemImage: String, value: Binding<Int>,
                                range: ClosedRange<Int>, step: Int) -> some View {
        Stepper(value: value, in: range, step: step) {
            LabeledContent {
                Text("\(value.wrappedValue) min").monospacedDigit()
            } label: {
                Label(title, systemImage: systemImage)
            }
        }
    }
}

private struct VolumeSection: View {
    @AppStorage(Pref.buttonVolume) private var volume = 0.4

    var body: some View {
        Section {
            LabeledContent {
                HStack {
                    Slider(value: $volume, in: 0...1, step: 0.1).frame(width: 150)
                    Text(String(format: "%.1f", volume)).monospacedDigit().frame(width: 26)
                    Button("Test") { Click.play(.play) }
                }
            } label: {
                Label("Button volume", systemImage: "speaker.wave.2")
            }
        }
    }
}

private struct ChimeSection: View {
    @AppStorage(Pref.chime) private var chime = true
    @AppStorage(Pref.chimeInterval) private var chimeInterval = 5
    @AppStorage(Pref.overtimeChime) private var overtimeChime = "gentle"

    var body: some View {
        Section("Chime") {
            Toggle(isOn: $chime) {
                Label("Chime", systemImage: "bell")
                Text("A soft sound at intervals while focusing, so you notice time passing.")
            }
            Picker(selection: $chimeInterval) {
                ForEach([5, 10, 15, 20, 25], id: \.self) { Text("\($0) min").tag($0) }
            } label: {
                Label("Chime interval", systemImage: "clock.arrow.circlepath")
            }
            .disabled(!chime)
            Picker(selection: $overtimeChime) {
                Text("Off").tag("off")
                Text("Gentle (every 5 min)").tag("gentle")
                Text("Every minute").tag("minute")
            } label: {
                Label("Chime during overtime", systemImage: "alarm")
            }
            HStack {
                Spacer()
                Button("Play chime") { Click.alarm(.chime) }
                Button("Play alarm") { Click.alarm(.focusDone) }
            }
        }
    }
}

/// Still, scaled-down previews of every theme ("12:30" + theme name); click to apply.
private struct ThemeSettings: View {
    @AppStorage(Pref.theme) private var themeID = "midnight"

    private let scale: CGFloat = 0.6
    private let previewSize = CGSize(width: 320, height: 250)

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 18) {
                ForEach(Theme.all) { theme in
                    VStack(alignment: .leading, spacing: 8) {
                        // Just the device on the window background; a ring marks the selected one.
                        DeviceView(theme: theme)
                            .environment(\.isThemePreview, true)
                            .environment(\.colorScheme, theme.isDark ? .dark : .light)
                            .frame(width: previewSize.width)
                            .scaleEffect(scale)
                            .frame(width: previewSize.width * scale, height: previewSize.height * scale)
                            .padding(5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.accentColor, lineWidth: 3)
                                    .opacity(themeID == theme.id ? 1 : 0)
                            )
                            .allowsHitTesting(false)

                        HStack(spacing: 6) {
                            Text(theme.name).font(.system(size: 13, weight: .medium))
                            Image(systemName: theme.isDark ? "moon.fill" : "sun.max")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        themeID = theme.id
                    }
                }
            }
            .padding(20)
        }
    }
}

/// Size of the Settings window. Anything under 100pt on an edge is the collapsed
/// 0×0 window and is recentered; a visible window keeps its top edge.
enum SettingsWindowSize {
    static let width: CGFloat = 480
    static let minimumHeight: CGFloat = 392
    /// Below this, the frame is treated as missing (CGWindowList reported 0×0).
    static let collapsedEdge: CGFloat = 100

    struct Placement: Equatable {
        var size: CGSize
        /// A collapsed window has no meaningful top edge, so center it.
        var recenter: Bool
    }

    static func isCollapsed(_ size: CGSize) -> Bool {
        size.width < collapsedEdge || size.height < collapsedEdge
    }

    /// 480pt wide, as tall as the main window (at least `minimumHeight`).
    /// A 0×0 window is recentered; a visible one keeps its top edge.
    static func placement(current: CGSize, mainHeight: CGFloat) -> Placement {
        let collapsed = isCollapsed(current)
        let height = max(mainHeight, minimumHeight)
        let width = collapsed ? Self.width : max(current.width, Self.width)
        return Placement(size: CGSize(width: width, height: height), recenter: collapsed)
    }
}

/// System appearance for the Settings window — the same idea as System Settings.
///
/// The main window locks `.preferredColorScheme` to the timer theme. A Settings
/// window left appearance-unowned then inherits that (a light theme → a white
/// `controlBackgroundColor`) while its labels stay on the system scheme
/// (Dark → white `Color.primary`). Pinning both the NSWindow and SwiftUI to
/// aqua / darkAqua, including Increased Contrast, keeps them on one scheme.
enum SettingsChrome {
    /// Aqua vs Dark Aqua, with Increased Contrast when the user asked for it.
    static func interfaceName(dark: Bool, increaseContrast: Bool) -> NSAppearance.Name {
        switch (dark, increaseContrast) {
        case (true, true): .accessibilityHighContrastDarkAqua
        case (true, false): .darkAqua
        case (false, true): .accessibilityHighContrastAqua
        case (false, false): .aqua
        }
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Closest standard interface name, so a pinned window can be compared next time.
    static func resolvedName(of appearance: NSAppearance) -> NSAppearance.Name? {
        appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastAqua,
            .darkAqua,
            .aqua,
        ])
    }

    static func colorScheme(interface name: NSAppearance.Name) -> ColorScheme {
        switch name {
        case .darkAqua, .accessibilityHighContrastDarkAqua: .dark
        default: .light
        }
    }

    static func colorScheme(matching appearance: NSAppearance) -> ColorScheme {
        isDark(appearance) ? .dark : .light
    }

    /// System Settings' interface, not the timer theme.
    /// `effectiveAppearance` is that interface while `NSApp.appearance` is unset.
    /// A theme lock on the app object would make it lie, so then read
    /// `AppleInterfaceStyle` (Dark, or absent for light) instead.
    @MainActor
    static func systemIsDark() -> Bool {
        if NSApp.appearance == nil {
            return isDark(NSApp.effectiveAppearance)
        }
        let style = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String
        return style == "Dark"
    }

    @MainActor
    static func systemInterfaceName() -> NSAppearance.Name {
        interfaceName(
            dark: systemIsDark(),
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    /// Point `window` at the system interface. `force` re-applies it even when the
    /// name already matches, so a theme change can't quietly replace the pin.
    /// Returns the interface name that was requested.
    @MainActor
    @discardableResult
    static func pin(_ window: NSWindow, force: Bool = false) -> NSAppearance.Name {
        let name = systemInterfaceName()
        let current = window.appearance.flatMap(resolvedName(of:))
        if !force, current == name { return name }
        if let appearance = NSAppearance(named: name) {
            window.appearance = appearance
            // Catalog color: AppKit re-resolves it for the appearance above, including
            // the strip behind the transparent title bar. Not a fixed white.
            window.backgroundColor = .controlBackgroundColor
        }
        return name
    }
}

/// Copies the Settings window's AppKit appearance into SwiftUI's color scheme.
/// Theme previews set their own `.environment(\.colorScheme)` on `DeviceView` only.
private struct SettingsSchemeMirror: NSViewRepresentable {
    @Binding var scheme: ColorScheme?

    func makeNSView(context: Context) -> MirrorView {
        let view = MirrorView()
        view.onChange = { scheme = $0 }
        return view
    }

    func updateNSView(_ view: MirrorView, context: Context) {
        view.onChange = { scheme = $0 }
    }

    final class MirrorView: NSView {
        var onChange: (ColorScheme) -> Void = { _ in }
        private var applied: ColorScheme?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            publish()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            publish()
        }

        /// Next turn, so a state write during the hosting view's first layout isn't dropped.
        func publish() {
            // The window pin is the source of truth. A child view's effective
            // appearance can still be the timer theme; don't copy that back.
            guard let window else { return }
            let appearance = window.appearance ?? window.effectiveAppearance
            let next = SettingsChrome.colorScheme(matching: appearance)
            guard next != applied else { return }
            applied = next
            let onChange = onChange
            DispatchQueue.main.async { onChange(next) }
        }
    }
}

