import AppKit
import SwiftUI

/// The edge tab is on screen only when the user left it enabled and a session is running or paused.
enum SideTabVisibility {
    static func shown(preferenceOn: Bool, sessionActive: Bool) -> Bool {
        preferenceOn && sessionActive
    }
}

/// What the pill depicts. Overtime wins over the phase; a paused session keeps its colour and stops pulsing.
enum SideTabKind: Equatable {
    case focusRunning, focusPaused
    case breakRunning, breakPaused
    case overtimeRunning, overtimePaused

    var pulses: Bool {
        switch self {
        case .focusRunning, .breakRunning, .overtimeRunning: true
        default: false
        }
    }

    /// Paused is the same pill, held still and dimmer.
    var dimmed: Bool { !pulses }

    static func resolve(phase: Phase, running: Bool, overtime: Bool) -> SideTabKind {
        if overtime { return running ? .overtimeRunning : .overtimePaused }
        switch phase {
        case .focus: return running ? .focusRunning : .focusPaused
        case .shortBreak, .longBreak: return running ? .breakRunning : .breakPaused
        }
    }
}

/// Docked to the right edge of a screen. `fraction` is 0 at the top of the travel and 1 at the bottom.
enum SideTabPlacement {
    static let width: CGFloat = 22
    static let height: CGFloat = 70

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

/// Always-on-top pill on the right edge of the main screen. Clicking it opens the timer window.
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
        panel.hasShadow = false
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
            AppDelegate.shared?.showMain()
        }
        root.onDrag = { [weak self] originY in self?.drag(toOriginY: originY) }
        root.onDragEnd = { [weak self] in self?.endDrag() }
    }

    /// Show while a session is active and the setting is on; hide when the timer is idle.
    func sync(sessionActive: Bool) {
        let show = SideTabVisibility.shown(preferenceOn: Pref.bool(Pref.showSideTab), sessionActive: sessionActive)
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

    private let host: NSHostingView<AnyView>
    private var dragOriginY: CGFloat = 0
    private var dragMouseY: CGFloat = 0
    private var dragged = false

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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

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

/// Light or dark panel, round on the left, flush on the right. The pill follows the session.
struct SideTabView: View {
    @Environment(PomodoroTimer.self) private var timer
    @Environment(\.colorScheme) private var scheme
    @State private var pulse = false

    private var kind: SideTabKind {
        SideTabKind.resolve(phase: timer.phase, running: timer.isRunning, overtime: timer.isOvertime)
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: SideTabPlacement.width / 2,
            bottomLeadingRadius: SideTabPlacement.width / 2,
            bottomTrailingRadius: 0,
            topTrailingRadius: 0,
            style: .continuous
        )
        ZStack {
            shape.fill(Color(nsColor: scheme == .dark ? .windowBackgroundColor : .controlBackgroundColor))
            progress
            pill
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.28 : 0.12), lineWidth: 1))
        .onAppear { pulse = kind.pulses }
        .onChange(of: kind.pulses) { _, pulses in pulse = pulses }
    }

    private var pill: some View {
        Capsule()
            .fill(color)
            .frame(width: 8, height: 28)
            .opacity(kind.dimmed ? 0.4 : (kind.pulses && pulse ? 1 : 0.72))
            .scaleEffect(kind.pulses && pulse ? 1 : 0.9)
            .animation(kind.pulses ? .easeInOut(duration: 1.15).repeatForever(autoreverses: true) : .easeOut(duration: 0.2),
                       value: pulse)
    }

    /// Thin column of time still left, sitting on the rounded edge. Overtime fills it in the overtime colour.
    private var progress: some View {
        GeometryReader { geo in
            let inset: CGFloat = 8
            let track = max(0, geo.size.height - inset * 2)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Capsule()
                    .fill(color.opacity(kind.dimmed ? 0.28 : 0.55))
                    .frame(width: 3, height: max(3, track * remainingFraction))
            }
            .padding(.leading, 4)
            .padding(.vertical, inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .allowsHitTesting(false)
    }

    private var remainingFraction: CGFloat {
        guard timer.duration > 0 else { return 0 }
        if timer.isOvertime { return 1 }
        return CGFloat(min(1, max(0, timer.remaining / timer.duration)))
    }

    private var color: Color {
        switch kind {
        case .focusRunning, .focusPaused:
            Color(red: 0.95, green: 0.55, blue: 0.22) // orange accent
        case .breakRunning, .breakPaused:
            Color(red: 0.29, green: 0.56, blue: 0.89)
        case .overtimeRunning, .overtimePaused:
            Color(red: 0.86, green: 0.27, blue: 0.24)
        }
    }
}
