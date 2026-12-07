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
    /// Blur is not applied. A SwiftUI blur on a page that was fading rasterized it blank and left it blank.
    static let blur: CGFloat = 0

    static func animation(reduceMotion: Bool) -> Animation {
        .timingCurve(curve.x1, curve.y1, curve.x2, curve.y2, duration: reduceMotion ? reduceDuration : duration)
    }

    static var timingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: Float(curve.x1), Float(curve.y1), Float(curve.x2), Float(curve.y2))
    }
}

extension Notification.Name {
    /// Posted when a Settings form's height changes, e.g. the Focus music card collapsing.
    static let tomatSettingsPageMetricsChanged = Notification.Name("tomat.settingsPageMetricsChanged")
}

/// One page's form. No opacity, offset, or blur — the pager fades the hosting view, not this tree.
struct SettingsPageContent: View {
    var page: SettingsView.Page

    var body: some View {
        Group {
            switch page {
            case .general:
                SettingsForm { GeneralSection() }
                    .fixedSize(horizontal: false, vertical: true)
            case .timer:
                SettingsForm { TimerSection() }
                    .fixedSize(horizontal: false, vertical: true)
            case .sounds:
                SettingsForm { VolumeSection(); ChimeSection() }
                    .fixedSize(horizontal: false, vertical: true)
            case .themes:
                ThemeSettings()
            }
        }
        .modifier(SystemSettingsScheme())
    }
}

/// The segmented control only. Its selection is a class property, so a click updates it before the animation starts.
final class SettingsSelection: ObservableObject {
    @Published var selection: SettingsView.Page = .general
    var choose: ((SettingsView.Page) -> Void)?
}

private struct SettingsTabStrip: View {
    @ObservedObject var model: SettingsSelection

    var body: some View {
        PageTabs(selection: model.selection) { model.choose?($0) }
            .padding(.horizontal, 20)
            .modifier(SystemSettingsScheme())
    }
}

/// Hosting view that stays in the hierarchy for the life of the window. Hits pass through while it is faded out.
final class SettingsPageHost: NSHostingView<AnyView> {
    var allowsHits = true
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard allowsHits, alphaValue > 0.05 else { return nil }
        return super.hitTest(point)
    }
}

/// Page hosts, built and measured once. Tab changes fade those hosts and the window frame together.
/// The stage is not flipped. A flipped clip plus the snapshot's y-flip turned the self-test PNGs upside down.
final class SettingsPager: NSView {
    let selection: SettingsSelection
    private let tabHost: NSHostingView<SettingsTabStrip>
    private let stage = NSView(frame: .zero)
    /// Tall as the tallest form page. Its top stays under the tabs, so page frames do not move when the window height does.
    private let shelf = NSView(frame: .zero)
    private var hosts: [SettingsView.Page: SettingsPageHost] = [:]
    private var pageHeights: [SettingsView.Page: CGFloat] = [:]
    private let topInset: CGFloat
    private var tabHeight: CGFloat = 28
    private(set) var page: SettingsView.Page = .general
    /// Distance from the top of this view to the page area. The self-test counts pixels below it.
    private(set) var contentTop: CGFloat = 0
    private var motionToken = 0
    private var didPlace = false
    private var metricsObserver: NSObjectProtocol?

    @MainActor
    init(timer: PomodoroTimer, topInset: CGFloat) {
        let selection = SettingsSelection()
        self.selection = selection
        self.topInset = topInset
        tabHost = NSHostingView(rootView: SettingsTabStrip(model: selection))
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 480))
        wantsLayer = true
        // layout() places the tab and the stage. Autoresizing would also move the pages and cancel the slide.
        autoresizesSubviews = false
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        stage.wantsLayer = true
        stage.autoresizesSubviews = false
        stage.layer?.masksToBounds = true
        stage.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        shelf.wantsLayer = true
        shelf.autoresizesSubviews = false
        stage.addSubview(shelf)
        tabHost.safeAreaRegions = []
        addSubview(tabHost)
        addSubview(stage)
        buildPages(timer: timer)
        selection.choose = { [weak self] page in
            self?.show(page, animated: true)
        }
        tabHost.sizingOptions = [.intrinsicContentSize]
        tabHost.frame.size.width = 480
        tabHost.layoutSubtreeIfNeeded()
        let fittedTab = tabHost.fittingSize.height
        if fittedTab.isFinite, fittedTab > 1 { tabHeight = fittedTab }
        tabHost.sizingOptions = []
        metricsObserver = NotificationCenter.default.addObserver(
            forName: .tomatSettingsPageMetricsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.relayoutForContentChange()
        }
    }

    deinit {
        if let metricsObserver { NotificationCenter.default.removeObserver(metricsObserver) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let color = NSColor.controlBackgroundColor.cgColor
        layer?.backgroundColor = color
        stage.layer?.backgroundColor = color
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let tabY = bounds.height - topInset - 6 - tabHeight
        tabHost.frame = NSRect(x: 0, y: tabY, width: width, height: tabHeight)
        let stageHeight = max(0, tabY - 8)
        stage.frame = NSRect(x: 0, y: 0, width: width, height: stageHeight)
        contentTop = bounds.height - stage.frame.maxY
        let shelfHeight = max(self.shelfHeight, 1)
        // Negative y when the window is the shorter Sounds page. The stage clips it. Hosts stay put.
        shelf.frame = NSRect(x: 0, y: stageHeight - shelfHeight, width: width, height: shelfHeight)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !didPlace else { return }
        didPlace = true
        layoutSubtreeIfNeeded()
        // One more measure now that the hosts are in the window. Clicks do not measure again.
        let width = bounds.width > 1 ? bounds.width : 480
        for candidate in SettingsView.Page.allCases {
            guard let host = hosts[candidate] else { continue }
            pageHeights[candidate] = measuredBodyHeight(host, width: width)
        }
        applyPageFrames(width: width)
        for candidate in SettingsView.Page.allCases {
            place(candidate, x: 0, alpha: candidate == .general ? 1 : 0, hits: candidate == .general)
        }
    }

    private var didWarm = false

    /// Draws every page once, while the window is up, so a later fade reveals pixels that already exist.
    /// Hidden pages stay at alpha 0. `displayIgnoringOpacity` still commits their layer trees.
    /// Screen updates are held so nothing flashes. Clicks do not build, measure, or display these again.
    func warmPages() {
        guard !didWarm else { return }
        didWarm = true
        window?.disableScreenUpdatesUntilFlush()
        for candidate in SettingsView.Page.allCases {
            guard let host = hosts[candidate] else { continue }
            let show = candidate == page
            host.alphaValue = show ? 1 : 0
            host.layoutSubtreeIfNeeded()
            if show {
                host.displayIfNeeded()
            } else {
                host.displayIgnoringOpacity(host.bounds)
            }
        }
    }

    /// Puts the window at the cached height of the current page. No animation.
    func applyRestingFrame() {
        guard let window, let frame = frameByChangingHeight(to: windowHeight(for: page)) else { return }
        window.setFrame(frame, display: true, animate: false)
    }

    /// Re-measure every form page and resize the window so tabs-to-first-card stays 8pt.
    /// The Focus music card posts `tomatSettingsPageMetricsChanged` when it expands or collapses.
    func relayoutForContentChange() {
        let width = bounds.width > 1 ? bounds.width : 480
        for candidate in SettingsView.Page.allCases {
            guard let host = hosts[candidate] else { continue }
            pageHeights[candidate] = measuredBodyHeight(host, width: width)
        }
        applyPageFrames(width: width)
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard let window, let frame = frameByChangingHeight(to: windowHeight(for: page)) else { return }
        if abs(window.frame.height - frame.height) > 0.5 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = SettingsPageMotion.duration
                context.timingFunction = SettingsPageMotion.timingFunction
                window.animator().setFrame(frame, display: true)
            }
        }
    }

    /// Full window height for a page, from the heights measured when the window was created.
    /// Themes is never taller than the tallest form page; past that it scrolls.
    func windowHeight(for target: SettingsView.Page) -> CGFloat {
        let body = target == .themes ? themesViewport : (pageHeights[target] ?? 0)
        let raw = topInset + 6 + tabHeight + 8 + body
        let height = raw.isFinite && raw > 1 ? raw : 480
        return min(max(ceil(height), 200), 4000)
    }

    /// Opacity and horizontal offset of the page that should be on screen, from the layer on screen.
    func visiblePose() -> (opacity: Double, offset: Double) {
        guard let host = hosts[page] else { return (0, 0) }
        let presented = host.layer?.presentation()
        let opacity = Double(presented?.opacity ?? Float(host.alphaValue))
        let x = presented.map { Double($0.frame.origin.x) } ?? Double(host.frame.origin.x)
        return (opacity, x)
    }

    /// Same path as a click on the segmented control. Selection changes before anything animates.
    func show(_ target: SettingsView.Page, animated: Bool) {
        guard target != page, let incoming = hosts[target], let outgoing = hosts[page] else { return }
        let from = page
        page = target
        // The pill reads this directly. It must move on the click, not when the fade finishes.
        selection.selection = target
        tabHost.layoutSubtreeIfNeeded()
        tabHost.displayIfNeeded()

        motionToken += 1
        let token = motionToken
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let distance: CGFloat = animated && !reduce ? SettingsPageMotion.offset : 0
        let travel: CGFloat = target.index >= from.index ? 1 : -1
        let duration = animated ? (reduce ? SettingsPageMotion.reduceDuration : SettingsPageMotion.duration) : 0
        // Cached from window open. Measuring here is what stalled the click for 200–400ms.
        let height = windowHeight(for: target)
        let resized = frameByChangingHeight(to: height)

        for candidate in SettingsView.Page.allCases where candidate != from && candidate != target {
            place(candidate, x: 0, alpha: 0, hits: false)
        }
        if !animated {
            place(target, x: 0, alpha: 1, hits: true)
            place(from, x: 0, alpha: 0, hits: false)
            if let window, let resized {
                window.setFrame(resized, display: true, animate: false)
            }
            return
        }

        // Drop a half-finished fade so a second click cannot leave the arriving page at alpha 0.
        incoming.layer?.removeAllAnimations()
        outgoing.layer?.removeAllAnimations()
        let incomingY = incoming.frame.origin.y
        let outgoingY = outgoing.frame.origin.y
        let incomingBox = NSRect(x: travel * distance, y: incomingY, width: incoming.frame.width, height: incoming.frame.height)
        let arrivedBox = NSRect(x: 0, y: incomingY, width: incoming.frame.width, height: incoming.frame.height)
        let leavingBox = NSRect(x: -travel * distance, y: outgoingY, width: outgoing.frame.width, height: outgoing.frame.height)

        // Commit the from-pose before the animation. Setting alpha 0 and animating it to 1 in one
        // uncommitted turn collapses both writes, and the page stays transparent.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        incoming.frame = incomingBox
        incoming.alphaValue = 0
        incoming.allowsHits = true
        outgoing.allowsHits = false
        CATransaction.commit()

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = SettingsPageMotion.timingFunction
            context.allowsImplicitAnimation = false
            if !reduce, let window, let resized, abs(window.frame.height - resized.height) > 0.5 {
                window.animator().setFrame(resized, display: false)
            }
            incoming.animator().alphaValue = 1
            incoming.animator().frame = arrivedBox
            outgoing.animator().alphaValue = 0
            outgoing.animator().frame = leavingBox
        }, completionHandler: { [weak self] in
            self?.commit(token)
        })

        if reduce, let window, let resized {
            window.setFrame(resized, display: true, animate: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { [weak self] in
            self?.commit(token)
        }
    }

    @MainActor
    private func buildPages(timer: PomodoroTimer) {
        // Images first, so the Themes host's first layout never builds a live clock.
        ThemePreviewCache.prepare(timer: timer)
        let width: CGFloat = 480
        for candidate in SettingsView.Page.allCases {
            let host = SettingsPageHost(rootView: AnyView(SettingsPageContent(page: candidate).environment(timer)))
            host.safeAreaRegions = []
            host.autoresizingMask = []
            host.wantsLayer = true
            // Alpha and window-resize passes must not redraw the page. SwiftUI still updates on a real change.
            host.layerContentsRedrawPolicy = .onSetNeedsDisplay
            pageHeights[candidate] = measuredBodyHeight(host, width: width)
            hosts[candidate] = host
            shelf.addSubview(host)
        }
        applyPageFrames(width: width)
        for candidate in SettingsView.Page.allCases {
            place(candidate, x: 0, alpha: candidate == .general ? 1 : 0, hits: candidate == .general)
        }
    }

    /// `fittingSize` while the host still tracks its SwiftUI ideal size. Empty sizing options
    /// afterwards, so the view does not resize itself during the fade. NSHostingView has no sizeThatFits.
    private func measuredBodyHeight(_ host: SettingsPageHost, width: CGFloat) -> CGFloat {
        host.sizingOptions = [.intrinsicContentSize]
        host.frame.size.width = width
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize.height
        host.sizingOptions = []
        return fitted.isFinite && fitted > 1 ? ceil(fitted) : 320
    }

    /// Themes is only as tall as its grid, never taller than General (then it scrolls),
    /// so no empty space sits under the last row.
    private var themesViewport: CGFloat {
        min(shelfHeight, ThemeSettings.contentHeight)
    }

    /// The tallest form page. Every page hangs from the top of a shelf this tall.
    private var shelfHeight: CGFloat {
        SettingsView.Page.allCases.filter { $0 != .themes }.compactMap { pageHeights[$0] }.max() ?? 320
    }

    /// Pages sit at the top of the shelf (higher y).
    private func applyPageFrames(width: CGFloat) {
        let top = shelfHeight
        for candidate in SettingsView.Page.allCases {
            guard let host = hosts[candidate] else { continue }
            let viewport = candidate == .themes ? themesViewport : (pageHeights[candidate] ?? top)
            let y = max(0, top - viewport)
            host.frame = NSRect(x: host.frame.origin.x, y: y, width: width, height: viewport)
        }
    }

    private func place(_ candidate: SettingsView.Page, x: CGFloat, alpha: CGFloat, hits: Bool) {
        guard let host = hosts[candidate] else { return }
        host.frame.origin.x = x
        host.alphaValue = alpha
        host.allowsHits = hits
    }

    /// Top edge stays put. Nil when the window is missing or the frame would not be finite.
    private func frameByChangingHeight(to height: CGFloat) -> NSRect? {
        guard let window else { return nil }
        var frame = window.frame
        let width = max(frame.size.width.isFinite ? frame.size.width : 0, 480)
        let oldHeight = frame.size.height.isFinite ? frame.size.height : height
        frame.size = NSSize(width: width, height: height)
        frame.origin.y += oldHeight - height
        guard frame.origin.x.isFinite, frame.origin.y.isFinite else { return nil }
        return frame
    }

    private func commit(_ token: Int) {
        guard token == motionToken, let incoming = hosts[page] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        incoming.alphaValue = 1
        incoming.frame.origin.x = 0
        incoming.allowsHits = true
        for candidate in SettingsView.Page.allCases where candidate != page {
            place(candidate, x: 0, alpha: 0, hits: false)
        }
        CATransaction.commit()
    }
}

/// Static page used by the off-screen snapshot tool. The live window uses `SettingsPager`.
struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case general = "General", timer = "Timer", sounds = "Sounds", themes = "Themes"
        var id: String { rawValue }
        var index: Int {
            switch self {
            case .general: return 0
            case .timer: return 1
            case .sounds: return 2
            case .themes: return 3
            }
        }
    }

    var page: Page
    /// Constant gap under the traffic lights.
    var topInset: CGFloat
    /// Live window fills the frame. Measurement uses the page's own height.
    var fillsWindow: Bool

    init(page: Page = .general, topInset: CGFloat = 0, fillsWindow: Bool = true) {
        self.page = page
        self.topInset = topInset
        self.fillsWindow = fillsWindow
    }

    var body: some View {
        VStack(spacing: 0) {
            PageTabs(selection: page) { _ in }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 8)

            SettingsPageContent(page: page)
                .frame(maxWidth: .infinity, maxHeight: fillsWindow ? .infinity : nil, alignment: .top)
        }
        .frame(width: 480, alignment: .top)
        .padding(.top, topInset)
        .ignoresSafeArea()
        .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
        .modifier(SystemSettingsScheme())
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
    var selection: SettingsView.Page
    var onSelect: (SettingsView.Page) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pages = SettingsView.Page.allCases
        HStack(spacing: 0) {
            ForEach(pages) { page in
                let selected = page == selection
                Button {
                    guard page != selection else { return }
                    onSelect(page)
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
    static var formTopInset: CGFloat { 20 }
    @ViewBuilder let content: Content
    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // The pager already leaves 8pt under the tabs. The grouped form adds its own fixed
            // 20pt top inset; pull it up so tabs-to-first-card is 8pt however many rows a page has.
            .padding(.top, -Self.formTopInset)
    }
}

private struct GeneralSection: View {
    @AppStorage(Pref.hotkey) private var hotkey = HotkeyPreset.ctrlOptSpace.rawValue
    @AppStorage(Pref.menuBarTask) private var menuBarTask = true
    @AppStorage(Pref.autoCompleteTasks) private var autoCompleteTasks = true
    @AppStorage(Pref.floatOnTop) private var floatOnTop = "running"
    @AppStorage(Pref.floatOpacity) private var floatOpacity = 0.6
    @AppStorage(Pref.miniStyle) private var miniStyle = Pref.MiniStyle.device
    @AppStorage(Pref.focusMusic) private var focusMusic = false
    @AppStorage(Pref.youtubeHandle) private var youtubeHandle = ""
    @AppStorage(Pref.focusTrack) private var focusTrack = FocusMusic.tracks[0].id
    @AppStorage(Pref.musicVolume) private var musicVolume = 0.6
    @AppStorage(Pref.pulseStyle) private var pulseStyle = PulseStyle.bars.rawValue
    @AppStorage(Pref.notchBeam) private var notchBeam = true
    @AppStorage(Pref.addButtonStyle) private var addButtonStyle = AddButtonStyle.classic.rawValue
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
                Text("Notch").tag(Pref.MiniStyle.notch)
            } label: {
                Label("Mini strip", systemImage: "rectangle.compress.vertical")
                Text("Minimal shows only the screen; Side tab tucks the timer on the screen edge.")
            }
            Picker(selection: $addButtonStyle) {
                ForEach(AddButtonStyle.allCases) { Text($0.title).tag($0.rawValue) }
            } label: {
                Label("Button style", systemImage: "plus.circle")
                Text("The look of the round add button.")
            }
            Picker(selection: $pulseStyle) {
                ForEach(PulseStyle.allCases, id: \.rawValue) { style in
                    Text(style.name).tag(style.rawValue)
                }
            } label: {
                Label("Pulse", systemImage: "waveform")
                Text("How the notch moves with the timer and music.")
            }
            Toggle(isOn: $notchBeam) {
                Label("Notch beam", systemImage: "light.max")
                Text("A colorful glow travels around the notch edge.")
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
        // Focus music and everything that belongs to it, in a card of its own.
        Section {
            Toggle(isOn: $focusMusic) {
                Label("Focus music", systemImage: "music.note")
                Text("Lofi plays while the timer runs.")
            }
            .onChange(of: focusMusic) { _, on in
                if !on { FocusMusic.shared.stop() }
                // After the card has expanded or collapsed, re-measure so the window
                // height follows the page and the 8pt gap under the tabs stays put.
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .tomatSettingsPageMetricsChanged, object: nil)
                }
            }
            .onAppear { if focusMusic { FocusMusic.shared.refreshAccount() } }
            if focusMusic {
                Picker(selection: $focusTrack) {
                    ForEach(FocusMusic.tracks, id: \.id) { track in
                        Text(track.name).tag(track.id)
                    }
                } label: {
                    Label("Track", systemImage: "music.note.list")
                }
                .onChange(of: focusTrack) { _, _ in FocusMusic.shared.changeTrack() }
                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(value: $musicVolume, in: 0...1)
                            .frame(width: OpacityReadout.sliderWidth)
                        Text("\(Int((musicVolume * 100).rounded()))%")
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(width: OpacityReadout.width, alignment: .trailing)
                    }
                } label: {
                    Label("Volume", systemImage: "speaker.wave.2")
                }
                .onChange(of: musicVolume) { _, _ in FocusMusic.shared.applyVolume() }
                if youtubeHandle.isEmpty {
                    Button("Sign in to YouTube for no ads") { FocusMusic.shared.showSignIn() }
                } else {
                    HStack {
                        Text("Signed in as \(youtubeHandle)").foregroundStyle(.secondary)
                        Spacer()
                        Button("Change") { FocusMusic.shared.showSignIn() }
                    }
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
        Section {
            minutesStepper("Focus", systemImage: "timer", value: $focus, range: DurationLimit.minimumMinutes...120, step: 5)
            minutesStepper("Short break", systemImage: "cup.and.saucer", value: $short, range: 1...30, step: 1)
            minutesStepper("Long break", systemImage: "bed.double", value: $long, range: DurationLimit.minimumMinutes...60, step: 5)
            minutesStepper("New task duration", systemImage: "plus.circle", value: $newTask, range: DurationLimit.minimumMinutes...180, step: 5)
            Toggle(isOn: $overtime) {
                Label("Overtime", systemImage: "forward.end")
                Text("Keep counting after zero instead of ending the session.")
            }
        }
        .onChange(of: focus) { timer.refreshIdleDuration(for: .focus) }
        .onChange(of: short) { timer.refreshIdleDuration(for: .shortBreak) }
        .onChange(of: long) { timer.refreshIdleDuration(for: .longBreak) }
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

/// One still image per theme, drawn when the settings window is created. The page shows these,
/// not a live `DeviceView`, so opening Themes does not build the clocks again.
/// `ImageRenderer` and `GenieAnimator.snapshotView` are main-actor.
@MainActor
private enum ThemePreviewCache {
    static let renderWidth: CGFloat = 320
    private static var images: [String: NSImage] = [:]

    static func image(for theme: Theme) -> NSImage? { images[theme.id] }

    static func prepare(timer: PomodoroTimer) {
        guard images.isEmpty else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        for theme in Theme.all {
            let content = DeviceView(theme: theme)
                .environment(\.isThemePreview, true)
                .environment(\.colorScheme, theme.isDark ? .dark : .light)
                .environment(timer)
                .frame(width: renderWidth)
            if let image = render(content, scale: scale) {
                images[theme.id] = image
            }
        }
    }

    private static func render<V: View>(_ content: V, scale: CGFloat) -> NSImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(width: renderWidth, height: nil)
        if let image = renderer.nsImage, image.size.width > 1, image.size.height > 1 {
            return image
        }
        let host = NSHostingView(rootView: content)
        host.frame.size.width = renderWidth
        host.sizingOptions = [.intrinsicContentSize]
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let height = fitted.height > 1 ? ceil(fitted.height) : 250
        host.frame = NSRect(x: 0, y: 0, width: renderWidth, height: height)
        host.sizingOptions = []
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIgnoringOpacity(host.bounds)
        guard let cg = GenieAnimator.snapshotView(host, scale: scale) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: renderWidth, height: height))
    }
}

/// Still, scaled-down previews of every theme ("12:30" + theme name); click to apply.
private struct ThemeSettings: View {
    @AppStorage(Pref.theme) private var themeID = "midnight"

    private let scale: CGFloat = 0.6
    private let previewSize = CGSize(width: 320, height: 250)

    /// Full grid height: rows of preview (150 + 10 padding) + 8 + label (~18), 18 between rows, 20 top and bottom.
    static var contentHeight: CGFloat {
        let rows = CGFloat((Theme.all.count + 1) / 2)
        return rows * (250 * 0.6 + 10 + 8 + 18) + (rows - 1) * 18 + 40
    }

    var body: some View {
        let themes = Theme.all
        ScrollView {
            VStack(spacing: 18) {
                ForEach(Array(stride(from: 0, to: themes.count, by: 2)), id: \.self) { index in
                    HStack(alignment: .top, spacing: 16) {
                        cell(themes[index])
                        if index + 1 < themes.count {
                            cell(themes[index + 1])
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    /// The device is a cached image. The ring is the only thing that changes when the selection does.
    private func cell(_ theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let image = ThemePreviewCache.image(for: theme) {
                    Image(nsImage: image)
                } else {
                    Color.clear
                }
            }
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { themeID = theme.id }
    }
}

/// Settings follows macOS Appearance, not the timer theme. The main window locks
/// `.preferredColorScheme`; without this pin, a light theme leaves Settings on a white
/// page while its labels stay system-dark.
private struct SystemSettingsScheme: ViewModifier {
    @State private var scheme: ColorScheme?

    init() {
        let initial = SettingsChrome.colorScheme(matching: NSApp.effectiveAppearance)
        _scheme = State(initialValue: initial)
    }

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(scheme)
            .background(SettingsSchemeMirror(scheme: $scheme))
    }
}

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

enum SettingsChrome {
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

    static func resolvedName(of appearance: NSAppearance) -> NSAppearance.Name? {
        let known: [NSAppearance.Name] = [
            .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastAqua,
            .darkAqua,
            .aqua,
        ]
        // Prefer the appearance's own name. On macOS 26 a high-contrast
        // appearance is stored as Aqua or Dark Aqua, and bestMatch agrees.
        if known.contains(appearance.name) {
            return appearance.name
        }
        return appearance.bestMatch(from: known)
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

    /// `effectiveAppearance` is the system interface while `NSApp.appearance` is unset.
    /// A theme lock on the app object would make it lie, so then read `AppleInterfaceStyle`.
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
    @MainActor
    @discardableResult
    static func pin(_ window: NSWindow, force: Bool = false) -> NSAppearance.Name {
        let name = systemInterfaceName()
        let current = window.appearance.flatMap(resolvedName(of:))
        if !force, current == name { return name }
        if let appearance = NSAppearance(named: name) {
            window.appearance = appearance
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

        func publish() {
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

