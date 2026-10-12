import SwiftUI

/// The main window in one of three layouts (Timer, Timer + List, List).
struct ContentView: View {
    static let listWidth: CGFloat = 362
    static let timerWidth: CGFloat = 280

    static let listDefaultHeight: CGFloat = 537
    static let listMinSize = CGSize(width: 320, height: 300)

    /// Default window size per layout (the timer's height is measured from its content).
    static func size(for layout: WindowLayout) -> CGSize {
        switch layout {
        case .timer: CGSize(width: timerWidth, height: 0)
        case .timerList, .list: CGSize(width: listWidth, height: listDefaultHeight)
        }
    }

    @Environment(PomodoroTimer.self) private var timer
    @AppStorage(Pref.theme) private var themeID = "midnight"
    @AppStorage(Pref.layout) private var layoutID = WindowLayout.timerList.rawValue
    @AppStorage(Pref.clickSound) private var clickSound = true
    @State private var adding = false
    @State private var listCrowded = false

    private var theme: Theme { Theme.named(themeID) }
    private var layout: WindowLayout { WindowLayout(rawValue: layoutID) ?? .timerList }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch layout {
            case .timer:
                if WindowState.shared.isMini {
                    // Shrunk below the full device: compact strip filling the whole window
                    // (title bar buttons are hidden in this state).
                    MiniDevice(theme: theme)
                        .padding(5)
                        .ignoresSafeArea()
                } else {
                    DeviceView(theme: theme, tall: true)
                        .padding(.horizontal, 12)
                        .padding(.top, -2) // title bar is 38pt (compact toolbar); device starts 36pt down
                        .padding(.bottom, 12)
                        .frame(maxHeight: .infinity)
                }

            case .timerList:
                VStack(spacing: 0) {
                    DeviceView(theme: theme)
                        .padding(.horizontal, 15)
                        .padding(.top, -2)
                    TaskListView(theme: theme, adding: $adding, crowded: $listCrowded)
                        .padding(.top, 14)
                        .frame(maxHeight: .infinity, alignment: .top)
                    toolbar
                }

            case .list:
                VStack(spacing: 0) {
                    TaskListView(theme: theme, adding: $adding, crowded: $listCrowded)
                        .padding(.top, -6)
                        .frame(maxHeight: .infinity, alignment: .top)
                    toolbar
                }
            }

            MoreMenu(theme: theme)
                .opacity(WindowState.shared.isMini && layout == .timer ? 0 : 1)
                .padding(.top, 9) // centered on the traffic lights (19pt)
                .padding(.trailing, 14)
                .ignoresSafeArea(edges: .top) // sits in the title bar, across from the traffic lights
        }
        // Fluid: fills whatever size the user drags the window to (minimums are set on the window).
        .frame(minWidth: layout == .timer ? (WindowState.shared.isMini ? 0 : Self.timerWidth) : Self.listMinSize.width,
               maxWidth: .infinity, maxHeight: .infinity)
        // A background (not a ZStack layer) so the timer-only window can size to its content.
        .background(theme.panel.ignoresSafeArea()) // also behind the transparent title bar
        .preferredColorScheme(theme.isDark ? .dark : .light)
    }

    private var hairline: some View {
        Rectangle()
            .fill(theme.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
            .frame(height: 1)
    }

    private var soundButton: some View {
        IconButton(symbol: clickSound ? "speaker.wave.2.fill" : "speaker.slash.fill", theme: theme, help: "Click sounds") {
            clickSound.toggle()
        }
    }

    private var settingsButton: some View {
        IconButton(symbol: "gearshape.fill", theme: theme, help: "Settings") { AppDelegate.shared?.showSettings() }
    }

    /// Round tomato "+" with Sound + Settings as small icons. Adapts to the space:
    /// with room below the list the button floats in the corner; when the list fills the window
    /// it shrinks into a tomato "Add" pill on a footer bar, so it never sits on top of the last task.
    private var toolbar: some View {
        let tomato = LinearGradient(colors: [Color(red: 0.96, green: 0.38, blue: 0.30), Color(red: 0.82, green: 0.22, blue: 0.17)],
                                    startPoint: .top, endPoint: .bottom)
        return Group {
            if listCrowded {
                VStack(spacing: 0) {
                    hairline
                    HStack(spacing: 2) {
                        soundButton
                        settingsButton
                        Spacer()
                        Button { adding = true } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                                Text("Add").font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .background(Capsule().fill(tomato))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Add task")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                }
                .background(theme.isDark ? Color(white: 0.135) : Color(white: 0.935))
            } else {
                HStack(spacing: 2) {
                    soundButton
                    settingsButton
                    Spacer()
                    Button { adding = true } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(
                                Circle().fill(tomato)
                                    .shadow(color: Color(red: 0.6, green: 0.1, blue: 0.05).opacity(0.45), radius: 5, y: 2)
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Add task")
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .animation(.easeOut(duration: 0.2), value: listCrowded)
    }
}

/// "•••" in the title bar: Show… layouts plus timer actions that don't need a permanent button.
private struct MoreMenu: View {
    @Environment(PomodoroTimer.self) private var timer
    @AppStorage(Pref.layout) private var layoutID = WindowLayout.timerList.rawValue
    let theme: Theme

    var body: some View {
        Menu {
            Section("Show…") {
                ForEach(WindowLayout.allCases) { layout in
                    Toggle(layout.title, isOn: Binding(
                        get: { layoutID == layout.rawValue },
                        set: { _ in
                            layoutID = layout.rawValue
                        }
                    ))
                    .keyboardShortcut(KeyEquivalent(Character(layout.shortcut)), modifiers: .control)
                }
            }
            Divider()
            Button("Reset Timer") { timer.reset() }
            Button("Focus") { timer.select(.focus) }
            Button("Short Break") { timer.select(.shortBreak) }
            Button("Long Break") { timer.select(.longBreak) }
            Divider()
            Button("Settings…") { AppDelegate.shared?.showSettings() }
            Button("Quit Tomat") {
                // Let the "game over" jingle finish before the app disappears.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(theme.inkDim)
                .frame(width: 26, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Icon-only round button with a hover circle (toolbar).
private struct IconButton: View {
    let symbol: String
    let theme: Theme
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.inkDim)
                .frame(width: 30, height: 30)
                .background(Circle().fill(hovering ? theme.chip.opacity(1.6) : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovering = $0 }
    }
}

