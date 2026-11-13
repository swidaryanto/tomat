import AppKit
import SwiftUI

/// Black strip centered on the top edge of the screen that carries the menu bar.
/// 185×34pt. The top corners flare out by a 6pt quarter circle (the MacBook Air notch),
/// and the bottom corners are an 11pt radius. Both were measured off the mockup at 2×.
enum NotchStripGeometry {
    static let width: CGFloat = 185
    static let height: CGFloat = 28
    /// How far each top corner sticks out past the straight side wall, and how far down that curve runs.
    static let topFlare: CGFloat = 0
    /// Bottom corners. The mockup's curve fits an 11pt circle; "about 10pt" is that corner.
    static let bottomRadius: CGFloat = 11
    /// 10pt inside the straight walls, so the title clears the flare.
    static let contentInset: CGFloat = topFlare + 14

    /// Quarter-circle cubic. `start` and `end` are 90° apart on the circle around `center`.
    private static let circleKappa: CGFloat = 0.5522847498307936

    /// Shape coordinates: origin at the top-left, y increasing downward. Same space SwiftUI fills in.
    static func path(in rect: CGRect) -> CGPath {
        let radii = radii(fitting: rect)
        let flare = radii.flare
        let bottom = radii.bottom
        let left = rect.minX
        let top = rect.minY
        let right = rect.maxX
        let lower = rect.maxY

        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: top))
        path.addLine(to: CGPoint(x: right, y: top))
        // Top-right ear. Center sits where the side wall meets the top edge, so the disk is black
        // and the menu bar shows through the concave corner under it.
        addQuarter(
            path,
            from: CGPoint(x: right, y: top),
            to: CGPoint(x: right - flare, y: top + flare),
            center: CGPoint(x: right - flare, y: top)
        )
        path.addLine(to: CGPoint(x: right - flare, y: lower - bottom))
        addQuarter(
            path,
            from: CGPoint(x: right - flare, y: lower - bottom),
            to: CGPoint(x: right - flare - bottom, y: lower),
            center: CGPoint(x: right - flare - bottom, y: lower - bottom)
        )
        path.addLine(to: CGPoint(x: left + flare + bottom, y: lower))
        addQuarter(
            path,
            from: CGPoint(x: left + flare + bottom, y: lower),
            to: CGPoint(x: left + flare, y: lower - bottom),
            center: CGPoint(x: left + flare + bottom, y: lower - bottom)
        )
        path.addLine(to: CGPoint(x: left + flare, y: top + flare))
        addQuarter(
            path,
            from: CGPoint(x: left + flare, y: top + flare),
            to: CGPoint(x: left, y: top),
            center: CGPoint(x: left + flare, y: top)
        )
        path.closeSubpath()
        return path
    }

    static func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        path(in: rect).contains(point, using: .winding, transform: .identity)
    }

    /// Keep the two curves from crossing on a rect smaller than the real strip.
    private static func radii(fitting rect: CGRect) -> (flare: CGFloat, bottom: CGFloat) {
        let flare = min(topFlare, max(0, rect.width / 4), max(0, rect.height / 2))
        let bottom = min(bottomRadius, max(0, (rect.width - 2 * flare) / 2), max(0, rect.height - flare))
        return (flare, bottom)
    }

    private static func addQuarter(_ path: CGMutablePath, from start: CGPoint, to end: CGPoint, center: CGPoint) {
        let k = circleKappa
        let bx = end.x - center.x
        let by = end.y - center.y
        // Quarter turn of the radius at `end`, back along the arc.
        let turnX = -by
        let turnY = bx
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x + k * bx, y: start.y + k * by),
            control2: CGPoint(x: end.x - k * turnX, y: end.y - k * turnY)
        )
    }
}

/// AppKit screen coordinates, y up. The top edge is `screen.maxY`, not the visible frame:
/// `visibleFrame` stops under the menu bar, and this strip sits on that bar.
enum NotchStripPlacement {
    static func frame(on screen: CGRect) -> CGRect {
        CGRect(
            x: screen.midX - NotchStripGeometry.width / 2,
            y: screen.maxY - NotchStripGeometry.height,
            width: NotchStripGeometry.width,
            height: NotchStripGeometry.height
        )
    }
}

/// Same readout the menu bar uses: the countdown, or `+` the extra time once the session runs long.
enum NotchStripClock {
    static func text(remaining: TimeInterval, overtime: TimeInterval, isOvertime: Bool) -> String {
        if isOvertime { return "+" + formatClock(overtime) }
        return formatClock(remaining)
    }
}

/// Above the menu bar, on every Space, including over full-screen apps. Exposé leaves it where it is.
enum NotchStripChrome {
    static let level = NSWindow.Level.statusBar
    static let styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
    static let collectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    static let isMovable = false
    static let isMovableByWindowBackground = false
}

/// Filled silhouette. Corners are circular, not the continuous (squircle) corner a rounded rect would use.
struct NotchStripShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(NotchStripGeometry.path(in: rect))
    }
}

/// Task title on the left, countdown on the right. Nothing else.
struct NotchStripFace: View {
    var title: String
    var time: String
    var digits: Theme.Digits = .sans
    var opacity: Double = 1
    /// No task of the user's: show "Task — timer".
    var isDefaultTitle = false
    /// Timer running: soft neon pulse around the edge.
    var isRunning = false
    /// Settings toggle on: "timer | play/pause".
    var showsMusic = false
    var musicPlaying = false
    /// Theme colors: notch body, text, and the pulse/accent.
    var fill: Color = .black
    var ink: Color = .white
    var accent: Color = Color(red: 1.0, green: 0.45, blue: 0.36)
    @State private var hovering = false
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let neon = Color(red: 1.0, green: 0.45, blue: 0.36)

    private var clock: some View {
        Text(time)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var musicControl: some View {
        HStack(spacing: 6) {
            Text("|")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ink.opacity(0.35))
            Button { DevicePlay.press(PomodoroTimer.shared) } label: {
                Image(systemName: isRunning ? "pause.fill" : "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 12, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isRunning ? "Pause" : "Start")
        }
    }

    private func startPulse() {
        guard !reduceMotion else { return }
        pulse = false
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
    }

    var body: some View {
        ZStack {
            NotchStripShape().fill(fill)
            Group {
                if title.isEmpty {
                    clock
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: isDefaultTitle ? nil : .infinity, alignment: .leading)
                        if isDefaultTitle {
                            Spacer(minLength: 0)
                            NotchPulseBars(isRunning: isRunning, reduceMotion: reduceMotion, color: accent, idle: accent.opacity(0.45),
                                           levels: musicPlaying && !reduceMotion ? FocusMusic.shared.levels : nil)
                            Spacer(minLength: 0)
                        }
                        clock
                        if showsMusic { musicControl }
                    }
                }
            }
            .foregroundStyle(ink)
            .padding(.horizontal, NotchStripGeometry.contentInset)
        }
        .frame(width: NotchStripGeometry.width, height: NotchStripGeometry.height)
        .ignoresSafeArea()
        .opacity(hovering ? 1 : opacity)
        .onHover { hovering = $0 }
        .contentShape(NotchStripShape())
        .onTapGesture { AppDelegate.shared?.toggleMainFromNotch() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.isEmpty ? time : "\(title), \(time)")
    }
}

/// Reads the live task name and the running clock. Idle time is the current duration.
struct NotchStripView: View {
    @Environment(PomodoroTimer.self) private var timer
    @AppStorage(Pref.theme) private var themeID = "midnight"
    @AppStorage(Pref.floatOpacity) private var floatOpacity = 0.6
    @AppStorage(Pref.focusMusic) private var focusMusic = false

    private func syncMusic() {
        if focusMusic && timer.isRunning { FocusMusic.shared.play() } else { FocusMusic.shared.pause() }
    }

    private var palette: NotchPalette { NotchPalette.for(Theme.named(themeID)) }

    var body: some View {
        NotchStripFace(
            title: timer.label.isEmpty ? "Task" : timer.label,
            time: NotchStripClock.text(
                remaining: timer.remaining,
                overtime: timer.overtime,
                isOvertime: timer.isOvertime
            ),
            digits: Theme.named(themeID).digits,
            opacity: Pref.snappedFloatOpacity(floatOpacity),
            isDefaultTitle: timer.label.isEmpty,
            isRunning: timer.isRunning,
            showsMusic: focusMusic,
            musicPlaying: FocusMusic.shared.isPlaying,
            fill: palette.fill,
            ink: palette.ink,
            accent: palette.accent
        )
        // The song follows the timer: running plays it, paused or stopped pauses it.
        .onAppear { syncMusic() }
        .onChange(of: timer.isRunning) { _, _ in syncMusic() }
        .onChange(of: focusMusic) { _, _ in syncMusic() }
    }
}

/// Borderless panel. `constrainFrameRect` is what would otherwise drop it under the menu bar.
private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Always visible. The SwiftUI view follows `PomodoroTimer` on its own, so ticks don't come through here.
@MainActor
final class NotchStripController {
    private let panel: NotchPanel
    private var defaultsObserver: NSObjectProtocol?

    init() {
        let initial = Self.currentFrame()
        panel = NotchPanel(contentRect: initial, styleMask: NotchStripChrome.styleMask, backing: .buffered, defer: false)
        // Setting the floating-panel flag rewrites the level. Do that first, then pin `.statusBar`,
        // which is what sits above the menu bar. `.floating` would leave the strip underneath it.
        panel.isFloatingPanel = false
        panel.level = NotchStripChrome.level
        panel.collectionBehavior = NotchStripChrome.collectionBehavior
        panel.isMovable = NotchStripChrome.isMovable
        panel.isMovableByWindowBackground = NotchStripChrome.isMovableByWindowBackground
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true

        let host = NotchHostingView(rootView: AnyView(NotchStripView().environment(PomodoroTimer.shared)))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: initial.size)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.layer?.isOpaque = false
        panel.contentView = host
        relayout()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    /// Display connect, disconnect, or a resolution change. The menu-bar screen may have moved.
    func relayout() {
        let next = Self.currentFrame()
        if panel.frame.integral != next.integral {
            panel.setFrame(next, display: true)
        }
        let wanted = Pref.MiniStyle.showsNotch(UserDefaults.standard.string(forKey: Pref.miniStyle) ?? "")
        if wanted, !panel.isVisible {
            panel.orderFrontRegardless()
        } else if !wanted, panel.isVisible {
            panel.orderOut(nil)
        }
    }

    /// The screen with the menu bar. `NSScreen.main` follows the key window and would drag the strip around.
    private static func currentFrame() -> NSRect {
        let screen = (NSScreen.screens.first ?? NSScreen.main)?.frame
            ?? NSRect(x: 0, y: 0, width: NotchStripGeometry.width, height: NotchStripGeometry.height)
        return NotchStripPlacement.frame(on: screen)
    }
}


/// The notch pulse look, picked in Settings › General.
enum PulseStyle: String, CaseIterable {
    case bars, orb, dots
    var name: String {
        switch self {
        case .bars: "Bars"
        case .orb: "Orb"
        case .dots: "Dots"
        }
    }
}

/// The notch pulse in the chosen style. Bars, Orb and Dots all follow the same nine
/// bass-to-treble levels while music plays, and a gentle timer wave otherwise.
struct NotchPulseBars: View {
    let isRunning: Bool
    let reduceMotion: Bool
    let color: Color
    var idle: Color = Color.white.opacity(0.5)
    /// Live band levels (0…1, bass to treble) while focus music plays. Nil: the timer wave.
    var levels: [Double]? = nil
    @AppStorage(Pref.pulseStyle) private var style = PulseStyle.bars.rawValue

    var body: some View {
        switch PulseStyle(rawValue: style) ?? .bars {
        case .bars: bars
        case .orb: NotchPulseOrb(isRunning: isRunning, reduceMotion: reduceMotion, color: color, idle: idle, levels: levels)
        case .dots: NotchPulseDots(isRunning: isRunning, reduceMotion: reduceMotion, color: color, idle: idle, levels: levels)
        }
    }

    @ViewBuilder private var bars: some View {
        if let levels, levels.count >= 9 {
            HStack(spacing: 1.5) {
                ForEach(0..<9, id: \.self) { i in
                    let w = min(1, pow(levels[i], 0.8) * 1.35)
                    Capsule()
                        .fill(color)
                        .frame(width: 1.5, height: 3 + 7 * w)
                        .opacity(0.45 + 0.55 * w)
                        .shadow(color: color.opacity(0.9 * w), radius: 3 * w)
                }
            }
            .frame(height: 10)
            .animation(.linear(duration: 0.06), value: levels)
        } else {
            wave
        }
    }

    private var wave: some View {
        TimelineView(.animation(paused: !isRunning || reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 1.5) {
                ForEach(0..<9, id: \.self) { i in
                    let w = isRunning && !reduceMotion ? (sin(t * 3.4 - Double(i) * 0.55) + 1) / 2 : 0.5
                    Capsule()
                        .fill(isRunning ? color : idle)
                        .frame(width: 1.5, height: 3 + 7 * w)
                        .opacity(isRunning ? 0.5 + 0.5 * w : 1)
                        .shadow(color: isRunning ? color.opacity(0.9 * w) : .clear, radius: 3 * w)
                }
            }
            .frame(height: 10)
        }
    }
}


/// Music energy in three bands (bass, mid, treble), 0…1, from the nine levels.
/// Without music: a soft breathing wave while the timer runs, still at rest.
private func pulseBands(_ levels: [Double]?, t: Double, running: Bool, still: Bool) -> (bass: Double, mid: Double, treble: Double) {
    if let levels, levels.count >= 9 {
        func avg(_ r: Range<Int>) -> Double { min(1, pow(r.map { levels[$0] }.reduce(0, +) / Double(r.count), 0.8) * 1.35) }
        return (avg(0..<3), avg(3..<6), avg(6..<9))
    }
    guard running, !still else { return (0.35, 0.35, 0.35) }
    func w(_ phase: Double) -> Double { (sin(t * 3.4 - phase) + 1) / 2 }
    return (w(0), w(1.1), w(2.2))
}

/// A glowing orb: it swells with the bass, its halo flares with the mids, and a bright
/// highlight swirls around it, faster with the treble.
struct NotchPulseOrb: View {
    let isRunning: Bool
    let reduceMotion: Bool
    let color: Color
    let idle: Color
    let levels: [Double]?

    var body: some View {
        let live = levels != nil || (isRunning && !reduceMotion)
        TimelineView(.animation(paused: !live)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let b = pulseBands(levels, t: t, running: isRunning, still: reduceMotion)
            let tint = live ? color : idle
            let size = 6.5 + 3.5 * b.bass
            let spin = Angle.degrees((t * (90 + 260 * b.treble)).truncatingRemainder(dividingBy: 360))
            ZStack {
                Circle()
                    .fill(tint.opacity(0.35 * b.mid + 0.1))
                    .frame(width: size + 6 * b.mid, height: size + 6 * b.mid)
                    .blur(radius: 2.5)
                Circle()
                    .fill(RadialGradient(colors: [tint.opacity(1), tint.opacity(0.55)],
                                         center: .center, startRadius: 0, endRadius: size / 2))
                    .frame(width: size, height: size)
                // A soft glint that circles inside the orb, faster with the treble.
                Circle()
                    .fill(.white.opacity(0.8))
                    .frame(width: size * 0.42, height: size * 0.42)
                    .blur(radius: size * 0.09)
                    .offset(x: cos(spin.radians) * size * 0.2, y: sin(spin.radians) * size * 0.2)
                    .frame(width: size, height: size)
                    .mask(Circle())
                    .blendMode(.plusLighter)
                    .opacity(live ? 0.35 + 0.5 * b.treble : 0)
            }
            .shadow(color: live ? tint.opacity(0.8 * b.bass) : .clear, radius: 3 * b.bass)
            .frame(width: 26, height: 10)
        }
    }
}

/// Five glowing dots that bounce and brighten, bass on the left to treble on the right.
struct NotchPulseDots: View {
    let isRunning: Bool
    let reduceMotion: Bool
    let color: Color
    let idle: Color
    let levels: [Double]?

    var body: some View {
        let live = levels != nil || (isRunning && !reduceMotion)
        TimelineView(.animation(paused: !live)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    let w = level(i, t: t)
                    Circle()
                        .fill(live ? color : idle)
                        .frame(width: 2.5 + 1.8 * w, height: 2.5 + 1.8 * w)
                        .offset(y: live ? -3 * w + 1.5 : 0)
                        .opacity(live ? 0.45 + 0.55 * w : 1)
                        .shadow(color: live ? color.opacity(0.9 * w) : .clear, radius: 2.5 * w)
                }
            }
            .frame(width: 26, height: 10)
        }
    }

    /// Pairs of the nine bands per dot while music plays; a travelling hop on the timer.
    private func level(_ i: Int, t: Double) -> Double {
        if let levels, levels.count >= 9 {
            let a = levels[min(8, i * 2)], b = levels[min(8, i * 2 + 1)]
            return min(1, pow((a + b) / 2, 0.8) * 1.35)
        }
        guard isRunning, !reduceMotion else { return 0.4 }
        return max(0, sin(t * 4.2 - Double(i) * 0.7))
    }
}

/// The notch in each theme's colors: its body, its text, and the accent the bars pulse in.
struct NotchPalette {
    let fill: Color
    let ink: Color
    let accent: Color

    /// Background is a lighter tint of the theme's base; the pulse and text are deeper shades of that same base.
    /// Dark themes: a near-black body, with text and pulse in the theme's main-window button color
    /// (red on Graphite, brass on Midnight). A button too dark to read on black uses its icon color.
    static func `for`(_ theme: Theme) -> NotchPalette {
        if theme.isDark {
            let button = brightness(theme.playFace) > 0.35 ? theme.playFace : theme.playIcon
            return NotchPalette(fill: Color(white: 0.035), ink: button, accent: button)
        }
        let base: Color = switch theme.id {
        case "pocket": theme.screen
        case "midnight", "console", "consoleLight", "led", "radio": theme.frame
        default: .black
        }
        let fill = mix(base, .white, 0.3)
        // Same hue as the background, richer and darker: dark yellow on light yellow, not black.
        return NotchPalette(fill: fill, ink: shade(fill, darker: 0.33), accent: shade(fill, darker: 0.58))
    }

    private static func brightness(_ c: Color) -> CGFloat {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .black
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        return b
    }

    private static func shade(_ c: Color, darker k: CGFloat) -> Color {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .black
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        // Pale tints carry little saturation; boost it so the dark shade still reads as the hue.
        let richer = sat < 0.04 ? sat : min(1, sat * 2.6 + 0.15)
        return Color(NSColor(hue: h, saturation: richer, brightness: b * k, alpha: 1))
    }

    private static func mix(_ a: Color, _ b: Color, _ t: CGFloat) -> Color {
        let ca = NSColor(a).usingColorSpace(.sRGB) ?? .black
        let cb = NSColor(b).usingColorSpace(.sRGB) ?? .black
        return Color(ca.blended(withFraction: t, of: cb) ?? ca)
    }
}

/// Takes the first click even though the panel never becomes key.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
