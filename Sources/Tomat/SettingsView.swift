import SwiftUI

struct SettingsView: View {
    private enum Tab: String, CaseIterable {
        case general = "General", themes = "Themes"
        var icon: String { self == .general ? "gearshape" : "paintbrush" }
    }

    @State private var tab = Tab.general

    var body: some View {
        // One continuous background: icon tabs on top, content underneath, no boxed panel.
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Button { tab = t } label: {
                        VStack(spacing: 3) {
                            Image(systemName: t.icon).font(.system(size: 18))
                            Text(t.rawValue).font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(tab == t ? Color.accentColor : .secondary)
                        .frame(width: 72, height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tab == t ? Color.primary.opacity(0.08) : .clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8)

            switch tab {
            case .general: GeneralSettings()
            case .themes: ThemeSettings()
            }
        }
        .frame(width: 480, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct GeneralSettings: View {
    @Environment(PomodoroTimer.self) private var timer
    @AppStorage(Pref.hotkey) private var hotkey = HotkeyPreset.ctrlOptSpace.rawValue
    @AppStorage(Pref.menuBarTask) private var menuBarTask = true
    @AppStorage(Pref.floatOnTop) private var floatOnTop = "running"
    @AppStorage(Pref.focus) private var focus = 25
    @AppStorage(Pref.short) private var short = 5
    @AppStorage(Pref.long) private var long = 15
    @AppStorage(Pref.newTask) private var newTask = 25
    @AppStorage(Pref.overtime) private var overtime = true
    @AppStorage(Pref.buttonVolume) private var volume = 0.4
    @AppStorage(Pref.chime) private var chime = true
    @AppStorage(Pref.chimeInterval) private var chimeInterval = 5
    @AppStorage(Pref.overtimeChime) private var overtimeChime = "gentle"

    var body: some View {
        Form {
            Section("General") {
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
                Toggle(isOn: $menuBarTask) {
                    Label("Show task in menu bar", systemImage: "menubar.rectangle")
                }
            }

            Section("Timer") {
                minutesStepper("Focus", systemImage: "timer", value: $focus, range: 5...120, step: 5)
                minutesStepper("Short break", systemImage: "cup.and.saucer", value: $short, range: 1...30, step: 1)
                minutesStepper("Long break", systemImage: "bed.double", value: $long, range: 5...60, step: 5)
                minutesStepper("New task duration", systemImage: "plus.circle", value: $newTask, range: 5...180, step: 5)
                Toggle(isOn: $overtime) {
                    Label("Overtime", systemImage: "forward.end")
                    Text("Keep counting after zero instead of ending the session.")
                }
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
        .formStyle(.grouped)
        .scrollContentBackground(.hidden) // same background as the tab bar
        .onChange(of: hotkey) { _, new in HotKeyCenter.shared.apply(HotkeyPreset(rawValue: new) ?? .off) }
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
