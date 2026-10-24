import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Written out by hand: the @Entry shortcut is a macro, and macro plugins only ship with Xcode.
private struct ThemePreviewKey: EnvironmentKey { static let defaultValue = false }
private struct OvertimeDiscardHoverKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Theme picker thumbnails: show a still "12:30" and the theme's name instead of the live timer.
    var isThemePreview: Bool {
        get { self[ThemePreviewKey.self] }
        set { self[ThemePreviewKey.self] = newValue }
    }

    /// Self-test paints the Discard pill in its hover colors without a pointer.
    var overtimeDiscardHover: Bool {
        get { self[OvertimeDiscardHoverKey.self] }
        set { self[OvertimeDiscardHoverKey.self] = newValue }
    }
}

/// The timer "hardware". Each theme picks one of three layouts.
/// `tall` is the timer-only window: same screen as Timer + List at its smallest, growing if the window does.
struct DeviceView: View {
    let theme: Theme
    var tall = false

    var body: some View {
        switch theme.layout {
        case .keys(let shape): KeysDevice(theme: theme, shape: shape, tall: tall)
        case .amp: AmpDevice(theme: theme, tall: tall)
        case .radio: RadioDevice(theme: theme, tall: tall)
        case .stopwatch: StopwatchDevice(theme: theme, tall: tall)
        }
    }
}

// MARK: - Layouts

/// Screen on top, row of keys underneath (Graphite, LED).
private struct KeysDevice: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme
    let shape: Theme.KeyShape
    let tall: Bool
    @State private var rowWidth: CGFloat = 332

    /// LED's speaker is part of the key row. Graphite keeps the three keys in overtime too.
    private var showGrille: Bool { theme.grilleAlways }

    /// Three keys + a grille 1.35× as wide, 2pt gaps.
    private var grilleWidth: CGFloat { max(0, (rowWidth - 3 * 2) / 4.35 * 1.35) }

    /// Overtime draws its own discard/include row; the key row should sit 4pt under it.
    private var overtime: Bool { timer.isOvertime && !preview }

    var body: some View {
        let pill = shape == .pill
        VStack(spacing: overtime ? 4 : (pill ? 10 : 3)) {
            ScreenContent(theme: theme, baseHeight: 181 - 20)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, overtime ? 0 : 10)
                .frame(minHeight: 181, maxHeight: tall ? .infinity : 181)
                .background(ScreenBackground(theme: theme, radius: pill ? 12 : 8))

            HStack(spacing: pill ? 8 : 2) {
                MinusKey(theme: theme, shape: shape)
                PlayKey(theme: theme, shape: shape)
                PlusKey(theme: theme, shape: shape)
                if showGrille {
                    // Same proportion in every view: ~1.35× a key (measured from Timer + List).
                    GrilleKey(theme: theme, shape: shape)
                        .frame(width: grilleWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(height: pill ? 42 : 62)
            .background(GeometryReader { g in Color.clear.onAppear { rowWidth = g.size.width }
                .onChange(of: g.size.width) { _, w in rowWidth = w } })
            .animation(.spring(duration: 0.3), value: timer.isOvertime)
        }
        .padding(pill ? 10 : 2)
        .background(RoundedRectangle(cornerRadius: pill ? 16 : 11, style: .continuous).fill(theme.frame))
    }
}

/// 60s tuning radio (Radio): a dial whose red needle walks across the session, digits with −/+
/// and a knurled tuning knob (play) on one row, speaker holes in a sunken panel underneath.
private struct RadioDevice: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme
    let tall: Bool

    private var overtime: Bool { timer.isOvertime && !preview }

    var body: some View {
        VStack(spacing: 0) {
            TuningDial(theme: theme).frame(height: 40)
            ScreenContent(theme: theme, leading: true, clockSize: 44, showTicks: false, radioKeys: true,
                          baseHeight: 90, showHeader: false)
                // Running keeps the old 10pt under the dial. Overtime pins its label 6pt below it.
                .padding(.top, overtime ? 6 : 10)
                .frame(minHeight: 90, maxHeight: tall ? .infinity : 90)
            // Taller windows share the extra height between the digits and the speaker.
            RadioGrille(theme: theme)
                .padding(.top, overtime ? 4 : 10)
                .frame(minHeight: 44, maxHeight: tall ? .infinity : 44)
        }
        .padding(14)
        .background(RadioShell(theme: theme, radius: 18))
    }
}

/// Radio's cream body, lit slightly from above.
private struct RadioShell: View {
    let theme: Theme
    let radius: CGFloat

    var body: some View {
        let shell = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shell.fill(LinearGradient(colors: [theme.frame.mix(with: .white, by: 0.3), theme.frame], startPoint: .top, endPoint: .bottom))
            .overlay(shell.strokeBorder(.black.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// Frequency-style scale from 0 to the session's length, with a red needle at the elapsed time.
private struct TuningDial: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme

    var body: some View {
        let total = max(5, Int((timer.duration / 60).rounded()))
        let step = total <= 30 ? 5 : total <= 60 ? 10 : 15 // labelled minutes
        let minor = total <= 30 ? 1 : step / 5             // a tick every minute, or every 2–3 on long sessions
        let progress = preview ? 0.45 : (timer.isOvertime ? 1 : timer.progress)
        GeometryReader { g in
            let inset: CGFloat = 14
            let w = g.size.width - inset * 2
            ZStack(alignment: .topLeading) {
                ForEach(Array(stride(from: 0, through: total, by: minor)), id: \.self) { m in
                    let x = inset + w * CGFloat(m) / CGFloat(total)
                    let major = m % step == 0
                    Rectangle().fill(theme.text.opacity(0.7))
                        .frame(width: 1, height: major ? 9 : 5)
                        .position(x: x, y: 28 - (major ? 4.5 : 2.5))
                    if major {
                        Text("\(m)").font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(theme.text.opacity(0.8))
                            .position(x: x, y: 11)
                    }
                }
                Rectangle().fill(Radio.needle).frame(width: 2, height: g.size.height - 6)
                    .position(x: inset + w * progress, y: g.size.height / 2)
                    .animation(.linear(duration: 0.3), value: progress)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [theme.screen, theme.screen.mix(with: Color(red: 0.8, green: 0.6, blue: 0.2), by: 0.2)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.screenStroke, lineWidth: 2))
        )
    }
}

/// Speaker holes in a slightly sunken, darker panel.
private struct RadioGrille: View {
    let theme: Theme

    var body: some View {
        let panel = RoundedRectangle(cornerRadius: 8, style: .continuous)
        DotGrid(dot: theme.text.opacity(0.8), pitch: 7, size: 2.8)
            .padding(.horizontal, 3)
            .background(
                panel.fill(theme.frame.mix(with: .black, by: 0.06))
                    .overlay(panel.strokeBorder(LinearGradient(colors: [.black.opacity(0.18), .white.opacity(0.6)],
                                                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
            )
    }
}

/// Every theme's play control and the hotkey. `start()` is what tucks the window.
@MainActor
enum DevicePlay {
    static let accessibilityID = "tomat-play"

    static func press(_ timer: PomodoroTimer) {
        timer.toggle()
    }
}

private extension View {
    func playControl() -> some View {
        accessibilityIdentifier(DevicePlay.accessibilityID)
            .accessibilityLabel("Start")
    }
}

/// Knurled tuning knob that starts and pauses the timer.
private struct RadioKnob: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme
    var size: CGFloat = 56

    var body: some View {
        Button { DevicePlay.press(timer) } label: {
            Image(systemName: timer.isRunning && !preview ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.25, weight: .bold))
                .foregroundStyle(theme.playIcon)
        }
        .buttonStyle(RadioKnobStyle(theme: theme, size: size))
        .frame(width: size, height: size)
        .playControl()
        .help(timer.isRunning ? "Pause" : "Start")
    }
}

private struct RadioKnobStyle: ButtonStyle {
    let theme: Theme
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let teeth = size < 48 ? 24 : 36
        configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                ZStack {
                    Circle().fill(theme.playFace)
                    ForEach(0..<teeth, id: \.self) { i in // knurled edge
                        Capsule().fill(theme.playFace.mix(with: .white, by: 0.3))
                            .frame(width: 1.5, height: size * 0.09)
                            .offset(y: -size * 0.45)
                            .rotationEffect(.degrees(Double(i) * 360 / Double(teeth)))
                    }
                    Circle().fill(LinearGradient(colors: [.white, Color(white: 0.74)], startPoint: .top, endPoint: .bottom))
                        .padding(size * 0.14)
                }
                .shadow(color: .black.opacity(pressed ? 0.15 : 0.35), radius: 2, y: pressed ? 0 : 2)
            )
            .scaleEffect(pressed ? 0.96 : 1)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.08), value: pressed)
            .onChange(of: pressed) { _, isDown in isDown ? Click.play(.play) : Click.release(.play) }
    }
}

private enum Radio {
    static let needle = Color(red: 0.90, green: 0.27, blue: 0.20)
}

/// Sports stopwatch: very rounded body, grey-green LCD in a dark frame, and three pushers
/// sticking out of the top edge (−5, orange START, +5) with their labels printed underneath.
private struct StopwatchDevice: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme
    let tall: Bool

    /// How far the pushers stick out above the body.
    private static let pusherHeight: CGFloat = 13

    private var overtime: Bool { timer.isOvertime && !preview }

    var body: some View {
        let shell = RoundedRectangle(cornerRadius: 30, style: .continuous)
        VStack(spacing: 0) {
            Color.clear.frame(height: 14) // room for the printed labels under the pushers
            ScreenContent(theme: theme, clockSize: 50, baseHeight: 150 - 20)
                .padding(.horizontal, 12)
                .padding(.top, 16) // former 6pt stack spacing + 10pt LCD inset
                .padding(.bottom, overtime ? 0 : 10)
                .frame(minHeight: 150, maxHeight: tall ? .infinity : 150)
                .background(StopwatchScreen(theme: theme, radius: 10))
            Text("TOMAT")
                .font(.system(size: 9, weight: .bold))
                .tracking(3)
                .foregroundStyle(theme.dim)
                // The LCD frame draws 5pt past the screen's layout bounds, so 9pt leaves 4pt of air under it.
                .padding(.top, overtime ? 9 : 6)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            shell.fill(LinearGradient(colors: [theme.frame.mix(with: .white, by: 0.3), theme.frame.mix(with: .black, by: 0.04)],
                                      startPoint: .top, endPoint: .bottom))
                .overlay(shell.strokeBorder(.black.opacity(0.08), lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
        )
        // The tabs stick out of the body, but they have to sit inside this view or the click misses.
        .padding(.top, Self.pusherHeight)
        .overlay(alignment: .top) {
            HStack(alignment: .top) {
                Button { timer.adjust(minutes: -5) } label: { Text("−5") }
                    .buttonStyle(PusherStyle(face: Stopwatch.pusher, width: 52, sound: .minus))
                    .help("−5 minutes")
                Spacer()
                Button { DevicePlay.press(timer) } label: { Text(timer.isRunning && !preview ? "STOP" : "START") }
                    .buttonStyle(PusherStyle(face: theme.playFace, width: 80, sound: .play))
                    .playControl()
                    .help(timer.isRunning ? "Pause" : "Start")
                Spacer()
                Button { timer.adjust(minutes: 5) } label: { Text("+5") }
                    .buttonStyle(PusherStyle(face: Stopwatch.pusher, width: 52, sound: .plus))
                    .help("+5 minutes")
            }
            .padding(.horizontal, 40)
        }
        .padding(.top, 12) // clear of the title bar
    }
}

private enum Stopwatch {
    static let pusher = Color(white: 0.70)
    static let frame = Color(white: 0.30) // dark frame around the LCD
}

/// The LCD set in a dark frame.
private struct StopwatchScreen: View {
    let theme: Theme
    let radius: CGFloat
    /// The dark frame's width: 5pt on the device, thinner on the mini strip.
    var frame: CGFloat = 5

    var body: some View {
        ScreenBackground(theme: theme, radius: radius)
            .padding(frame)
            .background(RoundedRectangle(cornerRadius: radius + frame, style: .continuous).fill(Stopwatch.frame))
            .padding(-frame)
    }
}

/// A stopwatch pusher: a tab sticking out of the body's top edge with its label printed below.
/// Pressing pushes the tab into the body.
private struct PusherStyle: ButtonStyle {
    let face: Color
    let width: CGFloat
    let sound: Click.Sound

    func makeBody(configuration: Configuration) -> some View {
        PusherBody(configuration: configuration, face: face, width: width, sound: sound)
    }
}

private struct PusherBody: View {
    let configuration: ButtonStyleConfiguration
    let face: Color
    let width: CGFloat
    let sound: Click.Sound
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed
        let tab = UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5, style: .continuous)
        let tint = hovering && !pressed ? 0.06 : 0 // a touch darker on hover
        VStack(spacing: 5) {
            tab.fill(LinearGradient(colors: [face.mix(with: .white, by: 0.15).mix(with: .black, by: tint),
                                             face.mix(with: .black, by: 0.10 + tint)],
                                    startPoint: .top, endPoint: .bottom))
                .overlay(tab.strokeBorder(.black.opacity(0.12), lineWidth: 1))
                .frame(width: width, height: pressed ? 8 : 13)
                .frame(height: 13, alignment: .bottom)
            configuration.label
                .font(.system(size: 10, weight: .bold))
                .tracking(1)
                .foregroundStyle(Color(white: 0.45))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.06), value: pressed)
        .onChange(of: pressed) { _, isDown in isDown ? Click.play(sound) : Click.release(sound) }
    }
}

/// The mini strip's play key: LED's rubber key, toned down for a light body. A slight lift
/// that darkens on hover, and presses down flat (1.5pt) when clicked.
private struct StopwatchPlayKey: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme

    var body: some View {
        Button { DevicePlay.press(timer) } label: {
            Image(systemName: timer.isRunning && !preview ? "pause.fill" : "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(theme.playIcon)
        }
        .buttonStyle(MiniKeyStyle(face: theme.playFace))
        .playControl()
        .help(timer.isRunning ? "Pause" : "Start")
    }
}

private struct MiniKeyStyle: ButtonStyle {
    let face: Color

    func makeBody(configuration: Configuration) -> some View {
        MiniKeyBody(configuration: configuration, face: face)
    }
}

private struct MiniKeyBody: View {
    let configuration: ButtonStyleConfiguration
    let face: Color
    @State private var hovering = false

    var body: some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let tint = pressed ? 0.10 : hovering ? 0.05 : 0 // darker on hover, darker still when pressed
        configuration.label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                shape
                    .fill(LinearGradient(colors: [face.mix(with: .white, by: 0.10).mix(with: .black, by: tint),
                                                  face.mix(with: .black, by: 0.06 + tint)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(shape.strokeBorder(.black.opacity(hovering || pressed ? 0.14 : 0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(pressed ? 0 : 0.12), radius: pressed ? 0 : 1, y: pressed ? 0 : 1.5)
            )
            .offset(y: pressed ? 1.5 : 0)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.06), value: pressed)
            .onChange(of: pressed) { _, isDown in isDown ? Click.play(.play) : Click.release(.play) }
    }
}

// MARK: - Screen

private struct ScreenBackground: View {
    let theme: Theme
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(theme.screen)
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(theme.screenStroke, lineWidth: theme.bezel)
            )
    }
}

private struct ScreenContent: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM dd" // "OCT 08"
        return f
    }()
    let theme: Theme
    var leading = false
    var clockSize: CGFloat = 60
    var showTicks = true
    /// Radio: −/+ and the tuning knob sit on the clock's row instead of below the screen.
    var radioKeys = false
    /// The screen's normal content height; when the window gives it more, the clock grows.
    var baseHeight: CGFloat = 160
    /// Amp: cup and date live on the top panel instead of the screen.
    var showHeader = true
    /// Amp: text sits on a metal grille, so it gets a dark halo to stay readable.
    var onGrille = false

    var body: some View {
        GeometryReader { geo in
            content(scale: scale(for: geo.size), height: geo.size.height)
                .frame(width: geo.size.width, height: geo.size.height,
                       alignment: (radioKeys && showOvertime) ? .top : .center)
        }
    }

    /// Grow with the taller of the two limits: available height, or width the digits can use.
    private func scale(for size: CGSize) -> CGFloat {
        let byHeight = size.height / baseHeight
        let usableWidth = size.width - (radioKeys ? 150 : 0) // leave the keys and knob breathing room
        let byWidth = usableWidth / (clockSize * 2.5) // "25:00" is ~2.3× the font size wide
        // Grow gently: half the extra space goes to the digits, capped at 1.6× (was up to 3×).
        let room = max(1, min(byHeight, byWidth))
        return min(1 + (room - 1) * 0.5, 1.6)
    }

    private var showOvertime: Bool { timer.isOvertime && !preview }

    /// Gap between the overtime label, the digits, and the discard/include row.
    private static let overtimeSpacing: CGFloat = 6
    /// Radio's screen is short. A tighter gap keeps the pills above the speaker grille.
    private static let radioOvertimeSpacing: CGFloat = 4
    /// Gap between discard and include.
    private static let overtimeButtonSpacing: CGFloat = 8
    /// Buttons stay at least this far above the screen's bottom edge.
    private static let overtimeBottomInset: CGFloat = 10
    /// Radio: just enough air that the pill shadow stays off the grille.
    private static let radioOvertimeBottomInset: CGFloat = 4
    private static let pillHeight: CGFloat = 22
    private static let radioPillHeight: CGFloat = 20

    private func content(scale k: CGFloat, height: CGFloat) -> some View {
        let clockSize = self.clockSize * k
        return VStack(alignment: leading ? .leading : .center, spacing: showOvertime ? 0 : 2 * k) {
            // Header always spans the full screen width: cup hard left, date hard right.
            if showHeader {
            HStack {
                Text(Self.dateFormatter.string(from: .now).uppercased())
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .tracking(1.5)
                Spacer()
            }
            .foregroundStyle(theme.dim)
            .frame(maxWidth: .infinity)
            }

            if showOvertime {
                // Date stays put. The label, digits, and buttons are one group, centered in
                // whatever screen is left under the date. The 10pt inset keeps the buttons
                // off the bezel when that leftover space is small. Radio is the short screen:
                // the group stays under the dial instead of centering up into it.
                if !radioKeys { Spacer(minLength: 0) }
                overtimeBlock(clockSize: overtimeFontSize(screenHeight: height, scale: k))
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                if preview {
                    Text(theme.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.label)
                } else {
                    LabelField(theme: theme, leading: leading, size: 15 * min(1 + (k - 1) * 0.3, 1.15),
                               placeholder: onGrille ? Color.white.opacity(0.85) : nil) // label barely grows
                }
                clockRow(ClockText(text: preview ? "12:30" : formatClock(timer.remaining), digits: theme.digits,
                                   size: clockSize, color: theme.text))
                    // Text digits carry built-in line spacing, so pull them in (~14pt);
                    // drawn digits (dots, LCD) have none and need a real gap instead.
                    .padding(.top, (theme.digits == .sans ? -3 : 8) * k)
                if showTicks {
                    TickMarks(progress: preview ? 0.45 : timer.progress, theme: theme, bright: onGrille)
                        .padding(.top, (theme.digits == .sans ? -2 : 10) * k) // ~13pt below the digits
                }
                // Keep content high: free space splits ~1/3 above the label, ~2/3 below.
                // Radio has no ticks under the digits, so it centers instead (1:1).
                Spacer(minLength: 0)
                if !radioKeys { Spacer(minLength: 0) }
            }
        }
        .padding(.bottom, showOvertime ? (radioKeys ? Self.radioOvertimeBottomInset : Self.overtimeBottomInset) : 0)
        .shadow(color: .black.opacity(onGrille ? 0.95 : 0), radius: onGrille ? 3 : 0)
        .frame(maxWidth: .infinity, alignment: leading ? .leading : .center)
    }

    /// Same size as the running clock. Shrink only when the label, digits, and buttons
    /// would not fit under the date. Radio never goes below the running size.
    private func overtimeFontSize(screenHeight: CGFloat, scale k: CGFloat) -> CGFloat {
        let running = clockSize * k
        if radioKeys { return running }
        let header: CGFloat = showHeader ? 20 : 0
        let chrome = header + 20 + Self.pillHeight + Self.overtimeSpacing * 2 + Self.overtimeBottomInset
        let budget = screenHeight - chrome
        let drawn = running * overtimeDigitFactor
        guard budget > 8, drawn > budget, drawn > 0 else { return running }
        return running * (budget / drawn)
    }

    /// How tall this theme's digits are, as a fraction of the font size passed to `ClockText`.
    private var overtimeDigitFactor: CGFloat {
        switch theme.digits {
        case .segments: return 0.8
        case .dots: return CGFloat(7) / CGFloat(11)
        case .sans: return 0.72 // SF digits are ~0.72 of the font size
        }
    }

    /// Speaker + "overtime", the same digits as the running clock, then discard / include.
    private func overtimeBlock(clockSize: CGFloat) -> some View {
        VStack(alignment: leading ? .leading : .center, spacing: radioKeys ? Self.radioOvertimeSpacing : Self.overtimeSpacing) {
            HStack(spacing: 5) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.blue)
                Text("overtime")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(theme.dim)

            overtimeClock(size: clockSize)

            HStack(spacing: Self.overtimeButtonSpacing) {
                Pill(title: "Discard", theme: theme, height: radioKeys ? Self.radioPillHeight : Self.pillHeight, previewsHover: true) {
                    timer.finish(includeOvertime: false)
                }
                Pill(title: "Include", theme: theme, height: radioKeys ? Self.radioPillHeight : Self.pillHeight) {
                    timer.finish(includeOvertime: true)
                }
            }
        }
    }

    /// Radio lays the sans clock out at its glyph height. The font size stays the running
    /// size; the extra line box was pushing the pills down into the speaker grille.
    @ViewBuilder
    private func overtimeClock(size clockSize: CGFloat) -> some View {
        let row = clockRow(ClockText(text: formatClock(timer.overtime),
                                     digits: theme.digits,
                                     size: clockSize, color: theme.text),
                           floatControls: true)
        if radioKeys {
            row.frame(height: clockSize * overtimeDigitFactor)
        } else {
            row
        }
    }

    @ViewBuilder
    private func clockRow<Clock: View>(_ clock: Clock, floatControls: Bool = false) -> some View {
        if radioKeys {
            if floatControls {
                // The knurled knob is 56pt. Letting it set the row height would pad the readout.
                // The controls hang off the digits instead, so the stack gaps land on the clock.
                clock
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) { radioControls }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    clock.layoutPriority(1)
                    Spacer(minLength: 4)
                    radioControls
                }
            }
        } else {
            clock
        }
    }

    private var radioControls: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                MinusKey(theme: theme, shape: .capsule)
                PlusKey(theme: theme, shape: .capsule)
            }
            RadioKnob(theme: theme)
        }
    }
}

/// Task name on the screen. At rest it is the same text as before; a click turns it into a field.
/// Return or clicking away commits through `setLabel` (which also renames the active task). Escape reverts.
private struct LabelField: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    var leading = false
    var size: CGFloat = 15
    /// Custom placeholder color (Midnight's grille wants it white); nil = system grey.
    var placeholder: Color? = nil
    @State private var editing = false

    private var placeholderText: String { "What are you working on?" }

    private var placeholderColor: Color { placeholder ?? Color(nsColor: .placeholderTextColor) }

    var body: some View {
        content
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(theme.label)
    }

    @ViewBuilder private var content: some View {
        if Snapshot.isActive {
            // ImageRenderer can't draw text fields; show the text they'd contain.
            Text(timer.label.isEmpty ? placeholderText : timer.label)
                .foregroundStyle(timer.label.isEmpty ? (placeholder ?? theme.label.opacity(0.6)) : theme.label)
                .lineLimit(1)
        } else if timer.phase != .focus {
            Text(timer.phase == .shortBreak ? "Take a breather" : "Long rest, step away")
        } else if editing {
            InlineLabelEditor(
                text: timer.label,
                alignment: leading ? .left : .center,
                fontSize: size,
                textColor: NSColor(theme.label),
                placeholder: placeholderText,
                placeholderColor: NSColor(placeholderColor),
                onCommit: { text in
                    timer.setLabel(text)
                    editing = false
                },
                onCancel: { editing = false }
            )
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            // Same line as the old field: full width, centered or leading, no chrome.
            // The overlay takes the click. The window is movable by its background, and a plain
            // TextField never became first responder, so the click has to land on our own view.
            Text(timer.label.isEmpty ? placeholderText : timer.label)
                .foregroundStyle(timer.label.isEmpty ? placeholderColor : theme.label)
                .lineLimit(1)
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, alignment: leading ? .leading : .center)
                .overlay {
                    LabelHitArea { editing = true }
                }
        }
    }
}

/// Clear view over the title. `mouseDownCanMoveWindow` is false so the click edits instead of dragging.
private struct LabelHitArea: NSViewRepresentable {
    var onClick: () -> Void

    func makeNSView(context: Context) -> HitView {
        let view = HitView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: HitView, context: Context) {
        view.onClick = onClick
    }

    final class HitView: NSView {
        var onClick: () -> Void = {}

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            // Take the whole title line, not a zero-size intrinsic box.
            setContentHuggingPriority(.defaultLow, for: .horizontal)
            setContentHuggingPriority(.defaultLow, for: .vertical)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

        override func mouseDown(with event: NSEvent) {
            // Swap the title for a field after this mouseDown returns. Replacing the view mid-event crashes.
            let click = onClick
            DispatchQueue.main.async { click() }
        }
    }
}

/// One-line field that opens focused with the text selected. Resigning commits; Escape cancels.
private struct InlineLabelEditor: NSViewRepresentable {
    var text: String
    var alignment: NSTextAlignment
    var fontSize: CGFloat
    var textColor: NSColor
    var placeholder: String
    var placeholderColor: NSColor
    var onCommit: (String) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EditorField {
        let field = EditorField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        (field.cell as? NSCell)?.focusRingType = .none
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.required, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        if let cell = field.cell as? NSTextFieldCell {
            cell.isScrollable = true
            cell.wraps = false
        }
        apply(field)
        context.coordinator.bind(field, onCommit: onCommit, onCancel: onCancel)
        return field
    }

    func updateNSView(_ field: EditorField, context: Context) {
        apply(field)
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
        // Don't stomp text the user is in the middle of typing.
        if field.currentEditor() == nil, field.stringValue != text {
            field.stringValue = text
        }
    }

    private func apply(_ field: NSTextField) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        field.font = font
        field.textColor = textColor
        field.alignment = alignment
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: font,
            .foregroundColor: placeholderColor,
        ])
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onCommit: (String) -> Void = { _ in }
        var onCancel: () -> Void = {}
        private weak var field: EditorField?
        private var finished = false

        func bind(_ field: EditorField, onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
            self.field = field
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                end(commit: false, text: "", resign: true)
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                end(commit: true, text: textView.string, resign: true)
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if Self.movement(in: obj) == NSTextMovement.cancel.rawValue {
                end(commit: false, text: "", resign: false)
            } else {
                end(commit: true, text: field.stringValue, resign: false)
            }
        }

        /// Return and Escape still need to drop first responder. Click-away is already ending, so it must not resign again.
        /// Resigning is deferred: AppKit is still inside the field editor when Return or Escape arrives.
        private func end(commit: Bool, text: String, resign: Bool) {
            guard !finished else { return }
            finished = true
            let commitAction = onCommit
            let cancelAction = onCancel
            let field = field
            DispatchQueue.main.async {
                if resign { field?.window?.makeFirstResponder(nil) }
                if commit { commitAction(text) } else { cancelAction() }
            }
        }

        private static func movement(in notification: Notification) -> Int {
            let raw = notification.userInfo?["NSTextMovement"]
            if let number = raw as? NSNumber { return number.intValue }
            if let value = raw as? Int { return value }
            return NSTextMovement.other.rawValue
        }
    }
}

/// Borderless field that accepts the click and selects its text when it becomes first responder.
/// The hit area already shows the I-beam. The system insertion cursor that AppKit adds on focus
/// is a second cursor, so it stays hidden. The I-beam remains.
private final class EditorField: NSTextField {
    private var didFocus = false
    private var hidingCursor = false
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !didFocus else { return }
        didFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeKey()
            window.makeFirstResponder(self)
            self.currentEditor()?.selectAll(nil)
            self.hideClickCursor()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            currentEditor()?.selectAll(nil)
            hideClickCursor()
            // The indicator is attached after focus returns. Hide it on the next turn too.
            DispatchQueue.main.async { [weak self] in self?.hideClickCursor() }
        }
        return ok
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        hideClickCursor()
    }

    override func layout() {
        super.layout()
        hideClickCursor()
    }

    /// AppKit inserts `NSTextInsertionIndicator` when the field editor focuses. Hide that bar.
    /// The mouse I-beam from the title's cursor rect is unchanged.
    private func hideClickCursor() {
        guard !hidingCursor else { return }
        hidingCursor = true
        defer { hidingCursor = false }
        if let editor = currentEditor() as? NSTextView {
            editor.focusRingType = .none
            Self.hideInsertionIndicators(in: editor)
        }
        Self.hideInsertionIndicators(in: self)
    }

    private static func hideInsertionIndicators(in view: NSView) {
        if let indicator = view as? NSTextInsertionIndicator, indicator.displayMode != .hidden {
            indicator.displayMode = .hidden
        }
        for subview in view.subviews {
            hideInsertionIndicators(in: subview)
        }
    }
}

/// Row of small ticks; the brighter, taller one walks left→right as time passes.
private struct TickMarks: View {
    let progress: Double
    let theme: Theme
    /// On the amp's metal grille: brighter, slightly bolder ticks so they don't vanish in the weave.
    var bright = false
    private let count = 7

    var body: some View {
        let current = min(count - 1, Int(progress * Double(count)))
        HStack(spacing: 21) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? theme.text : (bright ? Color.white.opacity(0.6) : theme.dim.opacity(0.45)))
                    .frame(width: bright ? 2 : 1.5, height: i == current ? 6 : 4)
            }
        }
        .frame(height: 6)
    }
}

/// Discard / include. A macOS capsule: light on the light devices, dark on the dark ones.
/// Hover lives here because `ButtonStyle` cannot see the pointer.
private struct Pill: View {
    let title: String
    let theme: Theme
    var height: CGFloat = 22
    /// Discard only: the self-test can force the hover colors.
    var previewsHover = false
    let action: () -> Void
    @State private var isHovered = false
    @State private var cursorPushed = false
    @Environment(\.overtimeDiscardHover) private var discardHoverPreview

    private var hovered: Bool { isHovered || (previewsHover && discardHoverPreview) }

    var body: some View {
        Button(action: action) {
            Text(title)
        }
        .buttonStyle(OvertimePillStyle(dark: theme.isDark, height: height, hovered: hovered))
        .onHover { applyHover($0) }
        .onDisappear { applyHover(false) }
    }

    /// Push the hand cursor once per hover, and pop it on leave or when the pill goes away.
    private func applyHover(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            guard !cursorPushed else { return }
            NSCursor.pointingHand.push()
            cursorPushed = true
        } else if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}

private struct OvertimePillStyle: ButtonStyle {
    let dark: Bool
    var height: CGFloat = 22
    var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let showHover = hovered && !pressed
        let fillTop: Color
        let fillBottom: Color
        let border: Color
        let label: Color
        if dark {
            if pressed {
                fillTop = Color.white.opacity(0.10)
                fillBottom = Color.white.opacity(0.07)
                border = Color.white.opacity(0.15)
                label = Color.white.opacity(0.9)
            } else if showHover {
                fillTop = Color.white.opacity(0.20)
                fillBottom = Color.white.opacity(0.16)
                border = Color.white.opacity(0.25)
                label = Color.white
            } else {
                fillTop = Color.white.opacity(0.14)
                fillBottom = Color.white.opacity(0.10)
                border = Color.white.opacity(0.15)
                label = Color.white.opacity(0.9)
            }
        } else if pressed {
            fillTop = Color(white: 0.94)
            fillBottom = Color(white: 0.90)
            border = Color.black.opacity(0.12)
            label = Color.black.opacity(0.85)
        } else if showHover {
            fillTop = Color.white
            fillBottom = Color.white
            border = Color.black.opacity(0.18)
            label = Color.black.opacity(0.85)
        } else {
            fillTop = Color(white: 0.99)
            fillBottom = Color(white: 0.95)
            border = Color.black.opacity(0.12)
            label = Color.black.opacity(0.85)
        }
        let shadowOpacity: Double
        let shadowRadius: CGFloat
        let shadowY: CGFloat
        if pressed {
            shadowOpacity = 0.06
            shadowRadius = 1.0
            shadowY = 0.5
        } else if showHover && !dark {
            shadowOpacity = 0.16
            shadowRadius = 4.0
            shadowY = 1.5
        } else {
            shadowOpacity = 0.12
            shadowRadius = 2.5
            shadowY = 1.0
        }
        let lift: CGFloat = (showHover && !dark && !reduceMotion) ? -0.5 : 0.0
        return configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(label)
            .padding(.horizontal, 12)
            .frame(height: height)
            .background {
                Capsule()
                    .fill(LinearGradient(colors: [fillTop, fillBottom], startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(border, lineWidth: 1))
                    .shadow(color: Color.black.opacity(shadowOpacity), radius: shadowRadius, y: shadowY)
            }
            .offset(y: lift)
            .scaleEffect((pressed && !reduceMotion) ? 0.97 : 1.0)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: hovered)
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

// MARK: - Keys

private struct MinusKey: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    let shape: Theme.KeyShape

    var body: some View {
        Button { timer.adjust(minutes: -5) } label: {
            Image(systemName: "minus").foregroundStyle(theme.keyIcon)
        }
        .keyStyle(face: theme.key, theme: theme, shape: shape, sound: .minus)
        .help("−5 minutes")
    }
}

private struct PlusKey: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    let shape: Theme.KeyShape

    var body: some View {
        Button { timer.adjust(minutes: 5) } label: {
            Image(systemName: "plus").foregroundStyle(theme.keyIcon)
        }
        .keyStyle(face: theme.key, theme: theme, shape: shape, sound: .plus)
        .help("+5 minutes")
    }
}

private struct PlayKey: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme
    let shape: Theme.KeyShape

    var body: some View {
        Button { DevicePlay.press(timer) } label: {
            Image(systemName: timer.isRunning && !preview ? "pause.fill" : "play.fill").foregroundStyle(theme.playIcon)
        }
        .keyStyle(face: theme.playFace, theme: theme, shape: shape, sound: .play)
        .playControl()
        .help(timer.isRunning ? "Pause" : "Start")
    }
}

private struct GrilleKey: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    var shape: Theme.KeyShape? = nil

    var body: some View {
        Button { if timer.isOvertime { timer.finish(includeOvertime: false) } } label: { Color.clear }
            .buttonStyle(GrilleStyle(theme: theme, active: timer.isOvertime, raised: shape == .rubber))
            .help(timer.isOvertime ? "Stop alarm and finish" : "Speaker")
    }
}

private extension View {
    @ViewBuilder
    func keyStyle(face: Color, theme: Theme, shape: Theme.KeyShape, sound: Click.Sound) -> some View {
        if shape == .rubber {
            buttonStyle(RubberKeyStyle(face: face, sound: sound))
        } else {
            buttonStyle(KeyStyle(face: face, theme: theme, shape: shape, sound: sound))
        }
    }
}

/// Rubber key shared by the keys and the speaker that sits beside them.
private enum Rubber {
    static let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    static let inset = EdgeInsets(top: 6, leading: 3, bottom: 6, trailing: 3)

    static func shadow(pressed: Bool) -> (opacity: Double, radius: CGFloat, y: CGFloat) {
        pressed ? (0.3, 0.5, 0.5) : (0.7, 1.5, 2.5)
    }
}

/// Soft raised rubber key with a gap around it, like a calculator. Presses down ~1.5pt.
private struct RubberKeyStyle: ButtonStyle {
    let face: Color
    let sound: Click.Sound

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let shadow = Rubber.shadow(pressed: pressed)
        configuration.label
            .font(.system(size: 15, weight: .bold))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                Rubber.shape
                    .fill(LinearGradient(colors: [face.mix(with: .white, by: 0.08), face.mix(with: .black, by: 0.18)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(Rubber.shape.strokeBorder(.white.opacity(0.07), lineWidth: 1))
                    .shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, y: shadow.y)
            )
            .offset(y: pressed ? 1.5 : 0)
            .padding(Rubber.inset)
            .contentShape(Rectangle())
            .onChange(of: pressed) { _, isDown in isDown ? Click.play(sound) : Click.release(sound) }
    }
}

private struct KeyStyle: ButtonStyle {
    let face: Color
    let theme: Theme
    let shape: Theme.KeyShape
    let sound: Click.Sound

    private var outline: AnyShape {
        switch shape {
        case .pill: AnyShape(Capsule())
        case .capsule: AnyShape(Capsule())
        case .small: AnyShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        case .rubber: AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: shape == .small || shape == .capsule ? 11 : 15, weight: .bold))
            .frame(maxWidth: fixedSize?.width ?? .infinity, maxHeight: fixedSize?.height ?? .infinity)
            .frame(width: fixedSize?.width, height: fixedSize?.height)
            .background(
                outline
                    .fill(face.gradient)
                    .overlay(outline.stroke(theme.keyHighlight, lineWidth: 1))
                    .shadow(color: .black.opacity(pressed ? 0.12 : 0.4), radius: pressed ? 0.5 : 2, y: pressed ? 0 : 1.5)
            )
            .scaleEffect(pressed ? 0.95 : 1)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.08), value: pressed)
            .onChange(of: pressed) { _, isDown in isDown ? Click.play(sound) : Click.release(sound) }
    }

    private var fixedSize: CGSize? {
        switch shape {
        case .capsule: CGSize(width: 30, height: 22)
        case .small: CGSize(width: 32, height: 24)
        default: nil
        }
    }
}

/// Orange speaker grille. `raised`: shaped and lit like a rubber key, sitting in the key row.
private struct GrilleStyle: ButtonStyle {
    let theme: Theme
    let active: Bool
    var raised = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && active
        if raised {
            let shadow = Rubber.shadow(pressed: pressed)
            DotGrid(dot: .black.opacity(0.45))
                .background(LinearGradient(colors: [theme.alarm.mix(with: .white, by: 0.06), theme.alarm.mix(with: .black, by: 0.12)],
                                           startPoint: .top, endPoint: .bottom))
                .clipShape(Rubber.shape)
                .overlay(Rubber.shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .background(Rubber.shape.fill(theme.alarm).shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, y: shadow.y))
                .offset(y: pressed ? 1.5 : 0)
                .padding(Rubber.inset)
                .contentShape(Rectangle())
        } else {
            DotGrid(dot: .black.opacity(0.45))
                .background(theme.alarm)
                .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                .brightness(pressed ? -0.08 : 0)
                .contentShape(Rectangle())
        }
    }
}


// MARK: - Mini timer ("tuck it in the corner")

/// Compact strip for a small Timer window, built from each theme's own parts:
/// its screen, digits and play key (pill, rubber, round or small) plus its speaker.
struct MiniDevice: View {
    let theme: Theme
    @AppStorage(Pref.miniStyle) private var miniStyle = Pref.MiniStyle.device

    var body: some View {
        if miniStyle == Pref.MiniStyle.minimal {
            MinimalStrip(theme: theme)
        } else {
            device
        }
    }

    private var device: some View {
        GeometryReader { geo in
            let digits = max(22, min(geo.size.height * 0.4, geo.size.width * 0.16))
            let keyWidth = max(44, min(geo.size.height * 0.62, 70))
            switch theme.layout {
            case .amp:
                HStack(spacing: 10) {
                    MiniScreen(theme: theme, digits: digits, onGrille: true)
                        .background(GrilleWindow(radius: 7))
                    BrassKnob(size: min(40, geo.size.height - 24))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Tolex(radius: 12))

            case .keys(let shape):
                let pill = shape == .pill
                HStack(spacing: pill ? 8 : 2) {
                    MiniScreen(theme: theme, digits: digits)
                        .background(ScreenBackground(theme: theme, radius: pill ? 10 : 6))
                    PlayKey(theme: theme, shape: shape)
                        .frame(width: keyWidth, height: pill ? min(40, geo.size.height - 20) : nil)
                    if theme.grilleAlways {
                        GrilleKey(theme: theme, shape: shape).frame(width: keyWidth * 0.8)
                    }
                }
                .padding(pill ? 8 : 2)
                .background(RoundedRectangle(cornerRadius: pill ? 14 : 9, style: .continuous).fill(theme.frame))

            case .radio:
                // Digits on the cream body with a smaller tuning knob as play.
                HStack(spacing: 6) {
                    MiniScreen(theme: theme, digits: digits)
                    RadioKnob(theme: theme, size: min(44, geo.size.height - 20))
                }
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RadioShell(theme: theme, radius: 12))

            case .stopwatch:
                HStack(spacing: 10) {
                    MiniScreen(theme: theme, digits: digits)
                        .background(StopwatchScreen(theme: theme, radius: 8, frame: 3).padding(3))
                    StopwatchPlayKey(theme: theme).frame(width: 44, height: 32)
                }
                .padding(7) // no body behind: screen and key sit straight on the window
            }
        }
        .clipped() // never spill outside the strip, whatever the window size
    }
}

/// Every theme's mini digits come out as tall as LED's dot-matrix digits (7 dots at size / 11).
private func miniClockSize(_ style: Theme.Digits, digits: CGFloat) -> CGFloat {
    let height = digits * 0.8 * 7 / 11
    switch style {
    case .dots: return height * 11 / 7
    case .segments: return height / 0.8 // drawn at size × 0.8
    case .sans: return height / 0.72     // SF digits are ~0.72 of the font size
    }
}

/// "Minimal" mini strip: only the theme's screen with the task name and digits, as narrow as
/// the digits (the name is cut short). Hovering dims it and shows pause / play in the middle.
struct MinimalStrip: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    @State private var hovering = false

    var body: some View {
        let style = timer.isOvertime && theme.digits == .sans ? .dots : theme.digits
        let onGrille = theme.layout == .amp
        VStack(alignment: .leading, spacing: style == .sans ? 0 : 5) {
            Color.clear.frame(height: 15) // the task name sits here, as an overlay that never widens the strip
            ClockText(text: formatClock(timer.isOvertime ? timer.overtime : timer.remaining), digits: style,
                      size: miniClockSize(style, digits: 28.8), color: theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topLeading) {
            Text(caption)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.label)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .shadow(color: .black.opacity(onGrille ? 0.95 : 0), radius: onGrille ? 2.5 : 0)
        .padding(12)
        .frame(maxHeight: .infinity)
        .background(screen)
        .overlay {
            if hovering {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.45))
                        .allowsHitTesting(false) // the rest of the strip still drags the window
                    Button { DevicePlay.press(timer) } label: {
                        Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .playControl()
                    .help(timer.isRunning ? "Pause" : "Start")
                }
                .transition(.opacity)
            }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    @ViewBuilder private var screen: some View {
        switch theme.layout {
        case .amp: GrilleWindow(radius: 8)
        case .stopwatch: StopwatchScreen(theme: theme, radius: 8, frame: 3).padding(3)
        default: ScreenBackground(theme: theme, radius: 8)
        }
    }

    private var caption: String {
        if timer.isOvertime { return "overtime" }
        if timer.phase != .focus { return timer.phase == .shortBreak ? "Short break" : "Long break" }
        return timer.label.isEmpty ? "Focus" : timer.label
    }
}

/// Task name + digits, left-aligned, in the theme's digit style.
private struct MiniScreen: View {
    @Environment(PomodoroTimer.self) private var timer
    let theme: Theme
    let digits: CGFloat
    var onGrille = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.digits == .sans ? 0 : 5) {
            Text(caption)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.label)
                .lineLimit(1)
            ClockText(text: formatClock(timer.isOvertime ? timer.overtime : timer.remaining),
                      digits: style, size: size(for: style), color: theme.text)
        }
        .shadow(color: .black.opacity(onGrille ? 0.95 : 0), radius: onGrille ? 2.5 : 0)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var style: Theme.Digits { timer.isOvertime && theme.digits == .sans ? .dots : theme.digits }

    private func size(for style: Theme.Digits) -> CGFloat { miniClockSize(style, digits: digits) }

    private var caption: String {
        if timer.isOvertime { return "overtime" }
        if timer.phase != .focus { return timer.phase == .shortBreak ? "Short break" : "Long break" }
        return timer.label.isEmpty ? "Focus" : timer.label
    }
}


// MARK: - Amp (Midnight): retro portable-speaker look

private enum Brass {
    static let light = Color(red: 0.98, green: 0.87, blue: 0.60)
    static let mid = Color(red: 0.83, green: 0.66, blue: 0.36)
    static let deep = Color(red: 0.50, green: 0.36, blue: 0.15)
}

/// Black body with a subtle leather grain and a soft top highlight.
struct Tolex: View {
    var radius: CGFloat = 11 // same corner as the device frame in the earlier Midnight

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color(white: 0.075))
            .overlay(
                Canvas { ctx, size in
                    var seed: UInt32 = 0xC0FFEE
                    let count = Int(size.width * size.height / 12)
                    for _ in 0..<count {
                        seed = seed &* 1_664_525 &+ 1_013_904_223
                        let x = CGFloat(seed % 10_000) / 10_000 * size.width
                        seed = seed &* 1_664_525 &+ 1_013_904_223
                        let y = CGFloat(seed % 10_000) / 10_000 * size.height
                        let light = seed % 3 == 0
                        ctx.fill(Path(CGRect(x: x, y: y, width: 1, height: 1)),
                                 with: .color(.white.opacity(light ? 0.06 : 0.03)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            )
            .overlay(
                // Black rim + inner bevel, the same edge as the grille window and the earlier Midnight.
                RimAndBevel(radius: radius)
            )
    }
}

/// Woven metal speaker grille: two layers of diagonal wires, lit from the top.
struct WovenGrille: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.05)))
            let step: CGFloat = 5
            var d: CGFloat = -size.height
            while d < size.width + size.height {
                var under = Path()
                under.move(to: CGPoint(x: d, y: 0))
                under.addLine(to: CGPoint(x: d + size.height, y: size.height))
                ctx.stroke(under, with: .color(Color(white: 0.30)), lineWidth: 1.3)
                var over = Path()
                over.move(to: CGPoint(x: d, y: size.height))
                over.addLine(to: CGPoint(x: d + size.height, y: 0))
                ctx.stroke(over, with: .color(Color(white: 0.52)), style: StrokeStyle(lineWidth: 1.3, dash: [2.6, 2.4]))
                d += step
            }
        }
        .overlay(LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.35)],
                                startPoint: .top, endPoint: .bottom))
    }
}

/// The grille set into the body with a dark rim.
struct GrilleWindow: View {
    var radius: CGFloat = 10

    var body: some View {
        WovenGrille()
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RimAndBevel(radius: radius))
    }
}

/// The edge measured from the earlier Midnight screen: a 2pt black rim, then just inside it
/// a light bevel that fades inward over ~3pt (20% → 12% → 8% grey), brighter on the left
/// than along the top, as if lit from the side.
struct RimAndBevel: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            // Measured ring brightness (1pt each), slightly brighter toward the left edge.
            ForEach(Array([(2.0, 0.19), (3.0, 0.12), (4.0, 0.085)].enumerated()), id: \.offset) { _, ring in
                shape
                    .inset(by: ring.0 + 0.5)
                    .stroke(
                        LinearGradient(colors: [Color(white: ring.1 * 1.12), Color(white: ring.1 * 0.82)],
                                       startPoint: .leading, endPoint: .trailing),
                        lineWidth: 1)
            }
            shape.strokeBorder(Color.black, lineWidth: 2)
        }
    }
}

/// Brass play/pause knob.
private struct BrassKnob: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    var size: CGFloat = 38

    var body: some View {
        Button { DevicePlay.press(timer) } label: {
            Image(systemName: timer.isRunning && !preview ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.32, weight: .bold))
                .foregroundStyle(Color(red: 0.27, green: 0.18, blue: 0.06))
        }
        .buttonStyle(KnobStyle(size: size))
        .playControl()
        .help(timer.isRunning ? "Pause" : "Start")
    }
}

private struct KnobStyle: ButtonStyle {
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(RadialGradient(colors: [Brass.light, Brass.mid, Brass.deep],
                                         center: UnitPoint(x: 0.35, y: 0.3), startRadius: 1, endRadius: size * 0.7))
                    .overlay(Circle().strokeBorder(Brass.deep.opacity(0.7), lineWidth: 1))
                    .shadow(color: .black.opacity(pressed ? 0.3 : 0.7), radius: pressed ? 1 : 2.5, y: pressed ? 0.5 : 1.5)
            )
            .brightness(pressed ? -0.06 : 0)
            .contentShape(Circle())
            .onChange(of: pressed) { _, isDown in isDown ? Click.play(.play) : Click.release(.play) }
    }
}

/// Small round buttons pressed into the top panel (− / +).
private struct EngravedStyle: ButtonStyle {
    let sound: Click.Sound

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color(white: pressed ? 0.85 : 0.65))
            .frame(width: 26, height: 26)
            .background(
                Circle().fill(Color(white: pressed ? 0.09 : 0.12))
                    .overlay(Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(0.6), radius: 1, y: pressed ? 0 : 1)
            )
            .contentShape(Circle())
            .onChange(of: pressed) { _, isDown in isDown ? Click.play(sound) : Click.release(sound) }
    }
}

private struct AmpDevice: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.isThemePreview) private var preview
    let theme: Theme
    let tall: Bool

    var body: some View {
        VStack(spacing: 0) {
            // Top strip: just the date, left; right side intentionally empty.
            HStack {
                Text(ScreenContent.dateFormatter.string(from: .now).uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(Color(white: 0.5))
                Spacer()
            }
            .frame(height: 30)
            .padding(.horizontal, 16)

            ScreenContent(theme: theme, baseHeight: 181 - 24, showHeader: false, onGrille: true)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                // Overtime keeps its own 10pt inset inside the grille; other states keep 12.
                .padding(.bottom, timer.isOvertime && !preview ? 0 : 12)
                .frame(minHeight: 181, maxHeight: tall ? .infinity : 181)
                .background(GrilleWindow())
                .padding(.horizontal, 10)

            bottomPanel
                .frame(height: 56)
                .padding(.horizontal, 16)
        }
        .background(Tolex())
    }

    /// Like the speaker's control side: red LED bar, then − / brass knob / + centered.
    private var bottomPanel: some View {
        ZStack {
            HStack {
                LEDBar(progress: preview ? 0.4 : timer.progress, lit: preview || timer.isActive, glowing: timer.isRunning && !preview,
                       color: theme.alarm)
                Spacer()
            }
            HStack(spacing: 14) {
                Button { timer.adjust(minutes: -5) } label: { Image(systemName: "minus") }
                    .buttonStyle(EngravedStyle(sound: .minus))
                    .help("−5 minutes")
                BrassKnob()
                Button { timer.adjust(minutes: 5) } label: { Image(systemName: "plus") }
                    .buttonStyle(EngravedStyle(sound: .plus))
                    .help("+5 minutes")
            }
        }
    }
}

/// Segmented red LED meter in a dark housing; fills up as the session runs.
private struct LEDBar: View {
    let progress: Double
    let lit: Bool
    let glowing: Bool
    let color: Color
    private let segments = 10

    var body: some View {
        let on = lit ? max(1, Int((progress * Double(segments)).rounded(.up))) : 0
        HStack(spacing: 1.5) {
            ForEach(0..<segments, id: \.self) { i in
                RoundedRectangle(cornerRadius: 0.8)
                    .fill(i < on ? color : color.opacity(0.18))
                    .frame(width: 2.5, height: 8)
            }
        }
        .shadow(color: color.opacity(glowing ? 0.8 : 0), radius: 3)
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black).overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1)))
        .help("Session progress")
    }
}

/// `TOMAT_MAIN_SELFTEST=1`: the device for every theme in running, paused, and overtime.
@MainActor
enum MainSelfTest {
    private static let width: CGFloat = ContentView.listWidth - 30

    static func renderAll() {
        let root = URL(fileURLWithPath: "/tmp/tomat-main", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let timer = PomodoroTimer()
        let minute: TimeInterval = 60
        // Running and paused show 18:24 left of 25:00. Overtime shows 30:27.
        let states: [(String, TimeInterval, TimeInterval, Bool)] = [
            ("running", 25 * minute, 6 * minute + 36.0, true),
            ("paused", 25 * minute, 6 * minute + 36.0, false),
            ("overtime", 25 * minute, 55 * minute + 27.0, true),
        ]
        let window = NSWindow(
            contentRect: NSRect(x: -4_000, y: -4_000, width: width, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.acceptsMouseMovedEvents = true
        window.orderFrontRegardless()
        for theme in Theme.all {
            for state in states {
                timer.pose(duration: state.1, elapsed: state.2, running: state.3, label: "Notes")
                writeFrame(theme: theme, timer: timer, window: window, root: root, name: state.0, hover: false)
            }
            writeFrame(theme: theme, timer: timer, window: window, root: root, name: "overtime-hover", hover: true)
        }
        window.orderOut(nil)
    }

    /// One device image. `hover` forces the Discard pill into its hover colors.
    private static func writeFrame(theme: Theme, timer: PomodoroTimer, window: NSWindow, root: URL, name: String, hover: Bool) {
        let host = NSHostingView(rootView: DeviceView(theme: theme)
            .environment(timer)
            .environment(\.overtimeDiscardHover, hover)
            .frame(width: width))
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = []
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize.height
        let height: CGFloat = fitted > 1 ? fitted : 400
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.setContentSize(NSSize(width: width, height: height))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let scale = max(window.backingScaleFactor, 2)
        let url = root.appendingPathComponent("\(theme.id)-\(name).png")
        guard let image = snapshot(host, scale: scale) else { return }
        write(image, to: url)
    }

    /// AppKit caches the view into a bitmap that is already upright. A layer render plus a
    /// y-flip was turning the pill labels upside down while the rest of the device stayed put.
    private static func snapshot(_ host: NSView, scale: CGFloat) -> CGImage? {
        host.layoutSubtreeIfNeeded()
        host.needsDisplay = true
        host.displayIfNeeded()
        host.displayIgnoringOpacity(host.bounds)
        let bounds = host.bounds
        let safeScale = max(scale, CGFloat(1))
        guard bounds.width * safeScale > 1, bounds.height * safeScale > 1 else { return nil }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        guard rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
        host.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    private static func write(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}


