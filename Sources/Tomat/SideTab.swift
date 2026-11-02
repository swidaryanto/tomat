import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The edge tab is on screen only when the user left it enabled and a session is running or paused.
enum SideTabVisibility {
    static func shown(preferenceOn: Bool, sessionActive: Bool) -> Bool {
        preferenceOn && sessionActive
    }
}

/// What the pill depicts. Overtime wins over the phase; a paused session dims the digits and the line.
enum SideTabKind: Equatable {
    case focusRunning, focusPaused
    case breakRunning, breakPaused
    case overtimeRunning, overtimePaused

    /// Paused sessions draw the same marks, held dimmer. Matches the old paused-dot opacity.
    var dimmed: Bool {
        switch self {
        case .focusPaused, .breakPaused, .overtimePaused: true
        default: false
        }
    }

    static let pausedOpacity = 0.45

    static func resolve(phase: Phase, running: Bool, overtime: Bool) -> SideTabKind {
        if overtime { return running ? .overtimeRunning : .overtimePaused }
        switch phase {
        case .focus: return running ? .focusRunning : .focusPaused
        case .shortBreak, .longBreak: return running ? .breakRunning : .breakPaused
        }
    }
}

/// Cream line under the digits. Full at the start of a session, gone once time is up.
enum SideTabProgress {
    static let fullWidth: CGFloat = 18
    static let thickness: CGFloat = 2

    /// 1 when the session has just started, 0 when it is over. Overtime draws nothing.
    static func fraction(remaining: TimeInterval, duration: TimeInterval, isOvertime: Bool) -> Double {
        guard !isOvertime, duration > 0, remaining.isFinite, duration.isFinite else { return 0 }
        return min(1, max(0, remaining / duration))
    }

    static func width(fraction: Double) -> CGFloat {
        guard fraction.isFinite else { return 0 }
        return CGFloat(min(1, max(0, fraction))) * fullWidth
    }
}

/// Minutes over seconds, matching the main clock's round-up. Overtime shows the extra time the same way.
enum SideTabClock {
    struct Readout: Equatable {
        var minutes: String
        var seconds: String
    }

    static func readout(remaining: TimeInterval, overtime: TimeInterval, isOvertime: Bool) -> Readout {
        let total = max(0, Int((isOvertime ? overtime : remaining).rounded(.up)))
        return Readout(minutes: String(format: "%02d", total / 60), seconds: String(format: "%02d", total % 60))
    }
}

/// Same fade as the device window: solid while the pointer is over it, otherwise the float opacity.
enum SideTabOpacity {
    static func alpha(floating: Bool, pointerInside: Bool, floatOpacity: CGFloat) -> CGFloat {
        floating && !pointerInside ? floatOpacity : CGFloat(1)
    }

    /// The float-on-top setting Device and Minimal use to decide whether the window fades.
    /// "always" fades even while paused. "running" fades only while the timer is running. "never" stays solid.
    static func opacityApplies(floatOnTop: String, timerRunning: Bool) -> Bool {
        floatOnTop == "always" || (floatOnTop == "running" && timerRunning)
    }
}

/// The floating mini strip hides while the edge tab is up, unless the user just opened that window.
enum SideTabChrome {
    static func hideMiniTimer(sideTabVisible: Bool, windowIsMini: Bool, userHeldOpen: Bool) -> Bool {
        sideTabVisible && windowIsMini && !userHeldOpen
    }

    /// A click opens the task list. Only a list that is already on screen is dismissed.
    /// A mini strip — visible, or still reporting visible while suppressed — is not that list.
    static func opensExpandedList(expandedListVisible: Bool) -> Bool {
        !expandedListVisible
    }

    /// Timer ticks must keep the opened list. Visibility is not an input: the window is often
    /// not on screen yet when the click sets the layout, and treating that as a dismiss
    /// folded it straight back into the mini strip.
    static func keepsExpandedList(presentingExpandedList: Bool) -> Bool {
        presentingExpandedList
    }
}

/// The main window flies into the edge tab instead of collapsing into the mini strip.
enum SideTabGenie {
    static let duration: TimeInterval = 0.3

    /// Reduce Motion keeps the window where it is and only fades it.
    static func animatesFrame(reduceMotion: Bool) -> Bool { !reduceMotion }

    /// Side tab mode has no mini strip at all, so focus layout must not install that frame.
    static func allowsMiniStrip(sideTabMode: Bool) -> Bool { !sideTabMode }

    /// Play puts a visible window away. A list the user opened from the tab stays up.
    static func tucksOnSession(sideTabMode: Bool, sessionActive: Bool, windowVisible: Bool, listHeldOpen: Bool) -> Bool {
        sideTabMode && sessionActive && windowVisible && !listHeldOpen
    }
}

/// Docked to the right edge of a screen. `fraction` is 0 at the top of the travel and 1 at the bottom.
enum SideTabPlacement {
    static let width: CGFloat = 30
    static let height: CGFloat = 60

    /// Missing or non-finite values sit in the middle. Anything else is clamped into 0...1.
    static func fraction(stored: Double?) -> Double {
        guard let stored, stored.isFinite else { return 0.5 }
        return min(1, max(0, stored))
    }

    static func storedFraction(in defaults: UserDefaults = .standard) -> Double {
        guard let number = defaults.object(forKey: Pref.sideTabFraction) as? NSNumber else { return 0.5 }
        return fraction(stored: number.doubleValue)
    }

    /// Flush with `screen.maxX`. `fraction` 0.5 centers the tab in `screen`.
    static func frame(on screen: CGRect, fraction: Double) -> CGRect {
        let travel = max(0, screen.height - height)
        let y = screen.minY + travel * (1 - fraction)
        return CGRect(x: screen.maxX - width, y: y, width: width, height: height)
    }

    /// Same dock, with `originY` clamped so the tab stays fully on `screen`.
    static func frame(on screen: CGRect, originY: CGFloat) -> CGRect {
        let y = min(max(originY, screen.minY), screen.maxY - height)
        return CGRect(x: screen.maxX - width, y: y, width: width, height: height)
    }

    /// Inverse of `frame(on:fraction:)`. A screen with no travel reports the centered default.
    static func fraction(forOriginY originY: CGFloat, on screen: CGRect) -> Double {
        let travel = screen.height - height
        guard travel > 0 else { return 0.5 }
        let top = screen.maxY - height
        return fraction(stored: (top - originY) / travel)
    }
}

/// Always-on-top pill on the right edge of the main screen. Clicking it shows or hides the timer window.
@MainActor
final class SideTabController {
    private let panel: NSPanel
    private let root: SideTabRootView
    private var dragging = false

    init() {
        let size = NSRect(x: 0, y: 0, width: SideTabPlacement.width, height: SideTabPlacement.height)
        panel = NSPanel(contentRect: size, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true

        let host = NSHostingView(rootView: AnyView(SideTabView().environment(PomodoroTimer.shared)))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        root = SideTabRootView(frame: size, host: host)
        panel.contentView = root
        root.onPointerDown = { [weak self] in self?.dragging = true }
        root.onClick = { [weak self] in
            self?.dragging = false
            AppDelegate.shared?.toggleMainFromSideTab()
        }
        root.onDrag = { [weak self] originY in self?.drag(toOriginY: originY) }
        root.onDragEnd = { [weak self] in self?.endDrag() }
        root.onHover = { AppDelegate.shared?.noteSideTabHover() }
    }

    var pointerInside: Bool { root.pointerInside }
    /// Self-test: the pill is on screen.
    var isShowing: Bool { panel.isVisible }

    /// Where the main window shrinks to. Placement math, so it is valid before the panel is shown.
    func anchoredFrame() -> NSRect {
        if let screen = dockScreen() {
            return SideTabPlacement.frame(on: screen.visibleFrame, fraction: SideTabPlacement.storedFraction())
        }
        return panel.frame
    }

    /// Same alpha the device window is using. Called whenever that opacity changes.
    func setOpacity(_ alpha: CGFloat, animated: Bool) {
        let clamped = min(CGFloat(1), max(CGFloat(0), alpha))
        guard abs(panel.alphaValue - clamped) > 0.001 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = clamped
            }
        } else {
            panel.alphaValue = clamped
        }
    }

    /// Show while a session is active and the setting is on; hide when the timer is idle.
    func sync(sessionActive: Bool) {
        let show = SideTabVisibility.shown(preferenceOn: Pref.showsSideTab(), sessionActive: sessionActive)
        guard show else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        if !dragging { place() }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Re-dock after a display change, using the saved fraction on the current main screen.
    func relayout() {
        guard panel.isVisible, !dragging else { return }
        place()
    }

    private func place() {
        guard let screen = dockScreen() else { return }
        let next = SideTabPlacement.frame(on: screen.visibleFrame, fraction: SideTabPlacement.storedFraction())
        guard panel.frame.integral != next.integral else { return }
        panel.setFrame(next, display: true)
    }

    private func drag(toOriginY originY: CGFloat) {
        dragging = true
        guard let screen = dockScreen() else { return }
        panel.setFrame(SideTabPlacement.frame(on: screen.visibleFrame, originY: originY), display: true)
    }

    private func endDrag() {
        dragging = false
        guard let screen = dockScreen() else { return }
        let fraction = SideTabPlacement.fraction(forOriginY: panel.frame.minY, on: screen.visibleFrame)
        UserDefaults.standard.set(fraction, forKey: Pref.sideTabFraction)
    }

    /// The screen that carries the menu bar. Falls back if that display has just gone away.
    private func dockScreen() -> NSScreen? { NSScreen.screens.first ?? NSScreen.main }
}

/// Draws the pill and tracks a vertical drag. Hits stay on this view so SwiftUI doesn't eat the click.
final class SideTabRootView: NSView {
    var onPointerDown: @MainActor () -> Void = {}
    var onClick: @MainActor () -> Void = {}
    var onDrag: @MainActor (CGFloat) -> Void = { _ in }
    var onDragEnd: @MainActor () -> Void = {}
    var onHover: @MainActor () -> Void = {}

    private let host: NSHostingView<AnyView>
    private let hover = HoverWatcher()
    private var tracking: NSTrackingArea?
    private var dragOriginY: CGFloat = 0
    private var dragMouseY: CGFloat = 0
    private var dragged = false

    var pointerInside: Bool { hover.inside }

    init(frame: NSRect, host: NSHostingView<AnyView>) {
        self.host = host
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Show Tomat")
        // Same tracker the device window uses: entered/exited, active even when the app is in the background.
        hover.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.onHover() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: hover, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseDown(with event: NSEvent) {
        dragged = false
        dragMouseY = NSEvent.mouseLocation.y
        dragOriginY = window?.frame.origin.y ?? 0
        // Hold the saved position still for the whole press, so a timer tick can't snap it back mid-drag.
        MainActor.assumeIsolated { self.onPointerDown() }
    }

    override func mouseDragged(with event: NSEvent) {
        let dy = NSEvent.mouseLocation.y - dragMouseY
        if abs(dy) >= 3 { dragged = true }
        guard dragged else { return }
        let originY = dragOriginY + dy
        MainActor.assumeIsolated { self.onDrag(originY) }
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = self.dragged
        MainActor.assumeIsolated {
            if dragged { self.onDragEnd() } else { self.onClick() }
        }
    }
}

/// How one device theme paints the edge tab. Size, corner, and progress rules stay shared.
struct SideTabStyle {
    enum Chrome {
        /// Body colour only.
        case fill
        /// Midnight: faint speaker grain over the whole tab. The image is cached.
        case grain
        /// Graphite and LED: a screen set in from the body. `recessed` darkens the inner edge.
        case screen(inset: CGFloat, screen: Color, stroke: Color?, recessed: Bool)
    }

    enum Marks {
        case text
        /// LED dot-matrix. `pitch` is the dot spacing; the glow matches the dots.
        case matrix(pitch: CGFloat, glow: Color)
        case segments
    }

    enum Meter {
        /// 18×2pt line at 80% of this colour. Width is the time still left.
        case line(Color)
        /// Radio: a ~20×5pt dial. The needle sits at the remaining-time fraction.
        case dial(glass: Color, needle: Color)
    }

    var body: Color
    var digits: Color
    var chrome: Chrome
    var marks: Marks
    var meter: Meter

    static let cornerRadius: CGFloat = 12
    /// Graphite, Graphite Light, and LED: screen sits this far inside the frame.
    static let screenInset: CGFloat = 3
    /// Space between the minutes row and the seconds row. Same stack in every theme.
    static let digitRowSpacing: CGFloat = 2
    /// Space between the bottom of the digit block and the progress line or radio dial.
    static let meterGap: CGFloat = 3
    /// LED dots. About the size of the 11pt digits: 1.3pt pitch, seven rows, smaller dots.
    static let ledPitch: CGFloat = 1.3
    /// Lit-dot diameter as a fraction of `ledPitch`. Smaller than the device face (0.62).
    static let ledDotScale: CGFloat = 0.45
    /// Side tab only. The device face stays amber; the tab's digits and line are white.
    static let ledInk = Color.white
    static let radioNeedle = Color(red: 200.0 / 255, green: 48.0 / 255, blue: 42.0 / 255) // #C8302A

    static func make(_ theme: Theme) -> SideTabStyle {
        switch theme.id {
        case "midnight":
            return SideTabStyle(body: theme.frame, digits: theme.text, chrome: .grain, marks: .text, meter: .line(theme.playFace))
        case "console":
            return SideTabStyle(
                body: theme.frame, digits: theme.text,
                chrome: .screen(inset: screenInset, screen: theme.screen, stroke: nil, recessed: false),
                marks: .text, meter: .line(.white)
            )
        case "consoleLight":
            return SideTabStyle(
                body: theme.frame, digits: theme.text,
                chrome: .screen(inset: screenInset, screen: theme.screen, stroke: theme.screenStroke, recessed: false),
                marks: .text, meter: .line(theme.text)
            )
        case "led":
            return SideTabStyle(
                body: theme.frame, digits: Self.ledInk,
                chrome: .screen(inset: screenInset, screen: theme.screen, stroke: nil, recessed: true),
                marks: .matrix(pitch: ledPitch, glow: ledInk), meter: .line(ledInk)
            )
        case "radio":
            return SideTabStyle(
                body: theme.frame, digits: theme.text, chrome: .fill, marks: .text,
                meter: .dial(glass: theme.screen, needle: radioNeedle)
            )
        default: // pocket / Stopwatch, and anything new, prints on the body
            return SideTabStyle(body: theme.frame, digits: theme.text, chrome: .fill, marks: .segments, meter: .line(theme.text))
        }
    }
}

/// Left-rounded 30×60 outline. The right edge stays square so the tab sits flush on the screen.
@MainActor
private func sideTabShape(radius: CGFloat) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(
        topLeadingRadius: radius,
        bottomLeadingRadius: radius,
        bottomTrailingRadius: 0,
        topTrailingRadius: 0,
        style: .continuous
    )
}

/// The edge tab for the selected device theme. Updates when that theme changes.
struct SideTabView: View {
    @Environment(PomodoroTimer.self) private var timer
    @AppStorage(Pref.theme) private var themeID = "midnight"

    private var kind: SideTabKind {
        SideTabKind.resolve(phase: timer.phase, running: timer.isRunning, overtime: timer.isOvertime)
    }

    private var readout: SideTabClock.Readout {
        SideTabClock.readout(remaining: timer.remaining, overtime: timer.overtime, isOvertime: timer.isOvertime)
    }

    /// Full at the start. Overtime is zero, so the line and the radio dial both hide.
    private var progress: Double {
        SideTabProgress.fraction(remaining: timer.remaining, duration: timer.duration, isOvertime: timer.isOvertime)
    }

    var body: some View {
        SideTabFace(
            style: SideTabStyle.make(Theme.named(themeID)),
            minutes: readout.minutes,
            seconds: readout.seconds,
            fraction: progress,
            dimmed: kind.dimmed
        )
    }
}

/// One painted tab. The live view and the self-test both use this, so a snapshot matches the screen.
struct SideTabFace: View {
    var style: SideTabStyle
    var minutes: String
    var seconds: String
    /// Remaining-time fraction, 1 at the start. Zero hides the progress mark (overtime, or time's up).
    var fraction: Double
    var dimmed: Bool
    /// The live tab eases. The self-test draws the settled frame on the first display.
    var animates = true

    var body: some View {
        let shape = sideTabShape(radius: SideTabStyle.cornerRadius)
        ZStack {
            shape.fill(style.body)
            chrome(shape)
            VStack(spacing: SideTabStyle.meterGap) {
                VStack(spacing: SideTabStyle.digitRowSpacing) {
                    digitLine(minutes)
                    digitLine(seconds)
                }
                meter
            }
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .opacity(dimmed ? SideTabKind.pausedOpacity : 1)
            .animation(animates ? .easeOut(duration: 0.2) : nil, value: dimmed)
        }
        .frame(width: SideTabPlacement.width, height: SideTabPlacement.height)
        .clipShape(shape)
    }

    @ViewBuilder private func chrome(_ shape: UnevenRoundedRectangle) -> some View {
        switch style.chrome {
        case .fill:
            EmptyView()
        case .grain:
            if let grain = SideTabTexture.midnightGrain() {
                Image(decorative: grain, scale: 2)
                    .frame(width: SideTabPlacement.width, height: SideTabPlacement.height)
                    .clipShape(shape)
            }
        case .screen(let inset, let screen, let stroke, let recessed):
            // `inset(by:)` draws the screen inside the full tab. A second `.padding` made the
            // light bezel about twice the Graphite one.
            let outer = sideTabShape(radius: SideTabStyle.cornerRadius)
            ZStack {
                outer.inset(by: inset).fill(screen)
                if recessed {
                    ZStack {
                        outer.inset(by: inset).strokeBorder(Color.black.opacity(0.55), lineWidth: 1)
                        outer.inset(by: inset + 1).strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    }
                }
                if let stroke {
                    outer.inset(by: inset).strokeBorder(stroke, lineWidth: 1)
                }
            }
        }
    }

    @ViewBuilder private func digitLine(_ text: String) -> some View {
        switch style.marks {
        case .text:
            Text(text)
                .font(.system(size: 11, weight: .regular).monospacedDigit())
                .foregroundStyle(style.digits)
                .lineLimit(1)
        case .matrix(let pitch, let glow):
            DotMatrixText(text: text, pitch: pitch, color: style.digits, dotScale: SideTabStyle.ledDotScale)
                .shadow(color: glow.opacity(0.35), radius: 0.6)
        case .segments:
            // Full digit cells, so a leading "1" (right-hand segments only) shares its center with the other row.
            SegmentText(text: text, height: 11, color: style.digits, showsGhosts: false, slanted: false)
        }
    }

    @ViewBuilder private var meter: some View {
        switch style.meter {
        case .line(let color):
            Capsule()
                .fill(color.opacity(0.8))
                .frame(width: SideTabProgress.width(fraction: fraction), height: SideTabProgress.thickness)
                .frame(width: SideTabProgress.fullWidth, height: SideTabProgress.thickness, alignment: .center)
                .opacity(fraction > 0 ? 1 : 0)
                .animation(animates ? .linear(duration: 0.25) : nil, value: fraction)
        case .dial(let glass, let needle):
            SideTabDial(fraction: fraction, glass: glass, needle: needle)
                .opacity(fraction > 0 ? 1 : 0)
                .animation(animates ? .linear(duration: 0.25) : nil, value: fraction)
        }
    }
}

/// Tiny dial-glass window. Tick marks across the top, needle at the remaining-time fraction.
private struct SideTabDial: View {
    var fraction: Double
    var glass: Color
    var needle: Color

    var body: some View {
        Canvas { ctx, size in
            let ticks = 7
            let span = max(1, size.width - 3)
            for i in 0..<ticks {
                let x = 1.5 + span * CGFloat(i) / CGFloat(ticks - 1)
                let h: CGFloat = i % 2 == 0 ? 2.2 : 1.3
                ctx.fill(Path(CGRect(x: x, y: 0.4, width: 0.6, height: h)), with: .color(Color(red: 0.22, green: 0.19, blue: 0.15).opacity(0.55)))
            }
            let x = 1.5 + span * CGFloat(min(1, max(0, fraction)))
            ctx.fill(Path(CGRect(x: x - 0.5, y: 0.3, width: 1, height: size.height - 0.6)), with: .color(needle))
        }
        .frame(width: 20, height: 5)
        .background(RoundedRectangle(cornerRadius: 1, style: .continuous).fill(glass))
        .overlay(RoundedRectangle(cornerRadius: 1, style: .continuous).strokeBorder(Color(white: 0.62), lineWidth: 0.5))
    }
}

/// Midnight's speaker grain, drawn once. Later ticks reuse the image.
@MainActor
enum SideTabTexture {
    private static var grain: CGImage?
    private static let scale: CGFloat = 2

    static func midnightGrain() -> CGImage? {
        if let grain { return grain }
        let width = Int(SideTabPlacement.width * scale)
        let height = Int(SideTabPlacement.height * scale)
        guard width > 1, height > 1 else { return nil }
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        var seed: UInt32 = 0x51DE7AB
        let specks = width * height / 14
        for _ in 0..<specks {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = CGFloat(seed % UInt32(width))
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let y = CGFloat(seed % UInt32(height))
            let strong = seed % 5 == 0
            let dot: CGFloat = strong ? 1.4 : 1
            ctx.setFillColor(NSColor.white.withAlphaComponent(strong ? 0.11 : 0.045).cgColor)
            ctx.fill(CGRect(x: x, y: y, width: dot, height: dot))
        }
        // A loose grid of slightly larger holes, the speaker texture under the grain.
        let step = Int(3.5 * scale)
        var y = step
        while y < height - step / 2 {
            var x = step
            while x < width - step / 2 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.07).cgColor)
                ctx.fillEllipse(in: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.6, height: 1.6))
                x += step
            }
            y += step
        }
        grain = ctx.makeImage()
        return grain
    }
}

/// `TOMAT_SIDETAB_SELFTEST=1`: one upright PNG per theme and state, then the caller quits.
@MainActor
enum SideTabSelfTest {
    static func renderAll() {
        let root = URL(fileURLWithPath: "/tmp/tomat-sidetab", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let window = NSWindow(
            contentRect: NSRect(x: -4_000, y: -4_000, width: SideTabPlacement.width, height: SideTabPlacement.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.orderFrontRegardless()
        let states: [(String, String, String, Double, Bool)] = [
            ("running", "18", "24", 0.62, false),
            ("paused", "18", "24", 0.62, true),
            ("overtime", "02", "05", 0, false),
        ]
        for theme in Theme.all {
            for state in states {
                let face = SideTabFace(
                    style: SideTabStyle.make(theme),
                    minutes: state.1, seconds: state.2, fraction: state.3, dimmed: state.4, animates: false
                )
                let host = NSHostingView(rootView: face)
                host.frame = NSRect(x: 0, y: 0, width: SideTabPlacement.width, height: SideTabPlacement.height)
                host.sizingOptions = []
                host.safeAreaRegions = []
                host.wantsLayer = true
                host.layer?.backgroundColor = NSColor.clear.cgColor
                // The host is the window content, so its layer is actually in a window. Rendering a
                // wrapper's layer stayed empty: the SwiftUI pixels live on this hosting layer.
                window.contentView = host
                host.frame = NSRect(x: 0, y: 0, width: SideTabPlacement.width, height: SideTabPlacement.height)
                let scale = max(window.backingScaleFactor, 2)
                let url = root.appendingPathComponent("\(theme.id)-\(state.0).png")
                guard let image = snapshotHost(host, scale: scale) else { continue }
                write(image, to: url)
            }
        }
        window.orderOut(nil)
    }

    /// Lay out and display the hosting view, then `layer.render(in:)` with one y-flip
    /// (translate by the pixel height, scale y by -1) so the top of the tab is the top
    /// row. Digits stay upright and the meter stays under them.
    private static func snapshotHost(_ host: NSView, scale: CGFloat) -> CGImage? {
        host.layoutSubtreeIfNeeded()
        host.needsDisplay = true
        host.displayIfNeeded()
        // Offscreen SwiftUI hosts often skip displayIfNeeded. This paints the layer anyway.
        host.displayIgnoringOpacity(host.bounds)
        let bounds = host.bounds
        guard bounds.width > 1, bounds.height > 1, let layer = host.layer else { return nil }
        let safeScale = max(scale, CGFloat(1))
        let pixelsWide = Int(ceil(Double(bounds.width * safeScale)))
        let pixelsHigh = Int(ceil(Double(bounds.height * safeScale)))
        guard pixelsWide > 0, pixelsHigh > 0 else { return nil }
        guard let context = CGContext(
            data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixelsHigh))
        context.scaleBy(x: safeScale, y: -safeScale)
        layer.render(in: context)
        return context.makeImage()
    }

    private static func write(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
