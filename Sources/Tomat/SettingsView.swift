import AppKit
import QuartzCore
import ServiceManagement
import SwiftUI

/// One motion for every Settings tab change. Content, the sliding pill, and the window frame all read these.
enum SettingsPageMotion {
    /// Strong ease-out. Fast at the start, settled at the end. Not ease-in, not linear.
    static let curve = (x1: 0.23, y1: 1.0, x2: 0.32, y2: 1.0)
    static let duration: TimeInterval = 0.22
    static let reduceDuration: TimeInterval = 0.12
    /// Same distance for an adjacent tab and for a skip. Direction comes from the index, not the distance.
    static let offset: CGFloat = 10
    static let blur: CGFloat = 3

    static func animation(reduceMotion: Bool) -> Animation {
        .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: reduceMotion ? reduceDuration : duration)
    }

    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: Float(curve.x1), Float(curve.y1), Float(curve.x2), Float(curve.y2))
    }
}

/// A segmented switch between three short pages, and the page underneath.
/// The window shows "Tomat Settings" in its (transparent) title bar, so there's no header here.
struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general = "General", sounds = "Sounds", themes = "Themes"
        var id: String { rawValue }
        var index: Int {
            switch self {
            case .general: return 0
            case .sounds: return 1
            case .themes: return 2
            }
        }
    }

    @State private var page: Page
    /// Constant gap under the traffic lights. The same on every page, so the tabs cannot jump.
    var topInset: CGFloat
    /// Live window fills the frame. Measurement uses the page's own height.
    var fillsWindow: Bool
    /// Called when the user changes page, so the window can match that page's height.
    var onPage: (Page) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(page: Page = .general, topInset: CGFloat = 0, fillsWindow: Bool = true, onPage: @escaping (Page) -> Void = { _ in }) {
        _page = State(initialValue: page)
        self.topInset = topInset
        self.fillsWindow = fillsWindow
        self.onPage = onPage
    }

    var body: some View {
        VStack(spacing: 0) {
            PageTabs(selection: $page)
                .padding(.horizontal, 20)
                .padding(.top, 6) // just under the title bar
                .padding(.bottom, 8) // scrolled content (Themes) never butts against the tabs

            pageLayer
                .frame(maxWidth: .infinity, maxHeight: fillsWindow ? .infinity : nil, alignment: .top)
                .clipped()
        }
        .frame(width: 480, alignment: .top)
        .padding(.top, topInset)
        // The form must not add its own title-bar inset. That inset was taller on General
        // (~88pt) than on Sounds and Themes, which pushed this control down.
        .ignoresSafeArea()
        // White in light mode, near-black in dark (like System Settings); the form cards sit on it in grey.
        .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
        .onChange(of: page) { _, new in onPage(new) }
    }

    /// Live window keeps every page mounted so a click mid-animation retargets offset and opacity.
    /// Measurement renders one page, so the fitting height stays that page's own height.
    @ViewBuilder private var pageLayer: some View {
        if fillsWindow {
            ZStack(alignment: .top) {
                ForEach(Page.allCases) { candidate in
                    pageBody(candidate)
                        .compositingGroup()
                        .blur(radius: pageBlur(candidate))
                        .offset(x: pageShift(candidate))
                        .opacity(candidate == page ? 1 : 0)
                        .allowsHitTesting(candidate == page)
                        .accessibilityHidden(candidate != page)
                }
            }
            .animation(SettingsPageMotion.animation(reduceMotion: reduceMotion), value: page)
        } else {
            pageBody(page)
        }
    }

    /// Pages on the right sit 10pt right; pages on the left sit 10pt left. The current page sits at 0.
    /// Skipping a tab uses that same 10pt, not a multiple of the gap.
    private func pageShift(_ candidate: Page) -> CGFloat {
        guard !reduceMotion, candidate != page else { return 0 }
        return candidate.index > page.index ? SettingsPageMotion.offset : -SettingsPageMotion.offset
    }

    private func pageBlur(_ candidate: Page) -> CGFloat {
        guard !reduceMotion, candidate != page else { return 0 }
        return SettingsPageMotion.blur
    }

    @ViewBuilder private func pageBody(_ page: Page) -> some View {
        switch page {
        case .general:
            SettingsForm { GeneralSection(); TimerSection() }
                .fixedSize(horizontal: false, vertical: true)
        case .sounds:
            SettingsForm { VolumeSection(); ChimeSection() }
                .fixedSize(horizontal: false, vertical: true)
        case .themes:
            ThemeSettings()
        }
    }
}

/// "100%" in the body font. The old 34pt frame was narrower than this, so the percent wrapped.
enum OpacityReadout {
    static let sliderWidth: CGFloat = 96
    static let width: CGFloat = {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        return ceil(("100%" as NSString).size(withAttributes: [.font: font]).width) + 6
    }()
}

/// Tabs in a light track; the selected one fills with the accent color, like System Settings.
private struct PageTabs: View {
    @Binding var selection: SettingsView.Page
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pages = SettingsView.Page.allCases
        HStack(spacing: 0) {
            ForEach(pages) { page in
                let selected = page == selection
                Button {
                    guard page != selection else { return }
                    selection = page
                } label: {
                    Text(page.rawValue)
                        .font(.system(size: 13))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .frame(height: 24)
        .background { tabChrome(pages: pages) }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
        .animation(SettingsPageMotion.animation(reduceMotion: reduceMotion), value: selection)
    }

    /// Sliding accent pill and the hairlines behind it. The control itself does not move.
    private func tabChrome(pages: [SettingsView.Page]) -> some View {
        GeometryReader { geo in
            let segment = geo.size.width / CGFloat(pages.count)
            ZStack(alignment: .leading) {
                ForEach(1..<pages.count, id: \.self) { i in
                    let covered = pages[i - 1] == selection || pages[i] == selection
                    Rectangle()
                        .fill(Color.primary.opacity(0.15))
                        .frame(width: 1, height: 14)
                        .opacity(covered ? 0 : 1)
                        .frame(maxHeight: .infinity)
                        .offset(x: segment * CGFloat(i) - 0.5)
                }
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: segment, height: geo.size.height)
                    .offset(x: segment * CGFloat(selection.index))
            }
        }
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
    @AppStorage(Pref.autoCompleteTasks) private var autoCompleteTasks = true
    @AppStorage(Pref.floatOnTop) private var floatOnTop = "running"
    @AppStorage(Pref.floatOpacity) private var floatOpacity = 0.6
    @AppStorage(Pref.miniStyle) private var miniStyle = Pref.MiniStyle.device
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
                    Slider(value: Binding(
                        get: { Pref.snappedFloatOpacity(floatOpacity) },
                        set: { floatOpacity = Pref.snappedFloatOpacity($0) }
                    ), in: 0.2...1, step: 0.4)
                        .frame(width: OpacityReadout.sliderWidth)
                    Text("\(Int((Pref.snappedFloatOpacity(floatOpacity) * 100).rounded()))%")
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(width: OpacityReadout.width, alignment: .trailing)
                }
            } label: {
                Label("Opacity while floating", systemImage: "circle.lefthalf.filled")
                Text("Back to solid when you hover over it.")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .disabled(floatOnTop == "never")
            Picker(selection: $miniStyle) {
                Text("Device").tag(Pref.MiniStyle.device)
                Text("Minimal").tag(Pref.MiniStyle.minimal)
                Text("Side tab").tag(Pref.MiniStyle.sideTab)
            } label: {
                Label("Mini strip", systemImage: "rectangle.compress.vertical")
                Text("Minimal shows only the screen; Side tab tucks the timer on the screen edge.")
            }
            Toggle(isOn: $menuBarTask) {
                Label("Show task in menu bar", systemImage: "menubar.rectangle")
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

