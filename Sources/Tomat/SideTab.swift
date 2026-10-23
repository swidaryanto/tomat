import AppKit
import SwiftUI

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

/// Midnight edge tab: cream digits and a shrinking line, round on the left only. Colours stay fixed.
struct SideTabView: View {
    @Environment(PomodoroTimer.self) private var timer

    private var kind: SideTabKind {
        SideTabKind.resolve(phase: timer.phase, running: timer.isRunning, overtime: timer.isOvertime)
    }

    private var readout: SideTabClock.Readout {
        SideTabClock.readout(remaining: timer.remaining, overtime: timer.overtime, isOvertime: timer.isOvertime)
    }

    /// Full at the start. The line is centered, so dropping the dot lifts the digits.
    private var progress: Double {
        SideTabProgress.fraction(remaining: timer.remaining, duration: timer.duration, isOvertime: timer.isOvertime)
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: SideTabMidnight.cornerRadius,
            bottomLeadingRadius: SideTabMidnight.cornerRadius,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous
        )
        VStack(spacing: 0) {
            Text(readout.minutes)
            Text(readout.seconds)
                .padding(.top, 1)
            progressLine
                .padding(.top, 4)
        }
        .font(.system(size: 11, weight: .regular).monospacedDigit())
        .foregroundStyle(SideTabMidnight.digits)
        .opacity(kind.dimmed ? SideTabKind.pausedOpacity : 1.0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .padding(.leading, 3)
        .background(shape.fill(SideTabMidnight.body))
        .overlay(shape.strokeBorder(SideTabMidnight.border, lineWidth: 1))
        .animation(.easeOut(duration: 0.2), value: kind.dimmed)
    }

    /// 2pt cream line, rounded caps, no track. Width is the time still left; overtime draws nothing.
    private var progressLine: some View {
        Capsule()
            .fill(SideTabMidnight.line)
            .frame(width: SideTabProgress.width(fraction: progress), height: SideTabProgress.thickness)
            .frame(width: SideTabProgress.fullWidth, height: SideTabProgress.thickness, alignment: .center)
            .opacity(progress > 0 ? 1.0 : 0.0)
            .animation(.linear(duration: 0.25), value: progress)
    }
}

/// Fixed Midnight colours from the mockup. Not the device theme.
private enum SideTabMidnight {
    static let body = Color(red: 24.0 / 255, green: 24.0 / 255, blue: 24.0 / 255)       // #181818
    static let border = Color(red: 60.0 / 255, green: 60.0 / 255, blue: 60.0 / 255)     // #3C3C3C
    static let digits = Color(red: 245.0 / 255, green: 228.0 / 255, blue: 186.0 / 255)  // #F5E4BA
    static let line = digits.opacity(0.8)
    static let cornerRadius: CGFloat = 12
}
