import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Owns the menu bar item, the timer windows, and the notch strip.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSWindowDelegate {
    private(set) static weak var shared: AppDelegate?

    private let timer = PomodoroTimer.shared
    private var statusItem: NSStatusItem!
    private let hover = HoverWatcher()
    private var mainWindow: NSWindow!
    private var mainContent: NSHostingController<AnyView>!
    private var settingsWindow: NSWindow?
    private var settingsPager: SettingsPager?
    /// Compact title-bar overlap, measured once before any page's form can change it.
    private var settingsChromeInset: CGFloat = 38
    /// Theme id last time Settings was pinned to the system appearance.
    private var settingsPinnedTheme: String?
    private var systemAppearanceObservation: NSKeyValueObservation?
    /// Retained so the block-based appearance observers stay registered.
    private var settingsAppearanceObservers: [NSObjectProtocol] = []
    private let settingsToolbar = SettingsTitleToolbar()
    private var sideTab: SideTabController?
    private var notch: NotchStripController?
    /// The mini strip was hidden because the side tab took its place.
    private var miniSuppressed = false
    /// The user opened the window from the side tab, so the next tick must not hide it again.
    private var miniHeldOpen = false
    /// Side-tab open is the full task list, not the floating mini strip, until that window hides.
    private var presentingExpandedList = false
    private var appliedLook: (layout: WindowLayout, theme: String)?
    /// Genie into or out of the side tab. A newer token cancels the in-flight completion.
    private enum GeniePhase { case idle, tucking, revealing }
    private var geniePhase: GeniePhase = .idle
    private var genieToken = 0
    private let genieAnimator = GenieAnimator()
    /// Window opacity the in-flight open genie is heading toward. The handoff uses this, not a solid 1.
    private var genieWindowOpacity: CGFloat = 1
    /// `TOMAT_GENIE_SELFTEST=1` records frames and gaps. `TOMAT_GENIE_TIMING=1` records gaps only.
    /// Either one hides from the left, the center, and the right, opens back out, then quits.
    /// Nil in normal launches.
    private enum GenieSelfTest { case hideThenOpen, quitAfterOpen }
    private var genieSelfTest: GenieSelfTest?
    /// The position self-test forces the mesh even when Reduce Motion is on.
    private var genieReduceMotionOverride: Bool?
    /// Position and all-themes self-tests step on the app run loop. `RunLoop.run(mode: .common)` is illegal.
    private var genieTestQueue: [String] = []
    private var genieTestLines: [String] = []
    private var genieThemeQueue: [Theme] = []
    private var genieThemeLines: [String] = []
    private var genieSavedTheme: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        Pref.registerDefaults()
        // Keep Settings' "Signed in as @handle" current.
        if UserDefaults.standard.bool(forKey: Pref.focusMusic) { FocusMusic.shared.refreshAccount() }
        #if DEV_TOOLS
        Snapshot.runIfRequested()
        ConceptRenderer.runIfRequested()
        // `TOMAT_DEBUG_TIMER=<seconds>`: start the timer 4s after launch the way a play control does,
        // reset it after <seconds>. For checking Focus music without touching the UI.
        if let raw = ProcessInfo.processInfo.environment["TOMAT_DEBUG_TIMER"], let seconds = Double(raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { PomodoroTimer.shared.start() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4 + seconds) { PomodoroTimer.shared.reset() }
        }
        #endif

        NSApp.mainMenu = makeMainMenu()
        setUpStatusItem()
        mainWindow = makeMainWindow()
        sideTab = SideTabController()
        notch = NotchStripController()
        watchTitleBarDoubleClicks()
        watchHover()
        observeTimer()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppDelegate.shared?.defaultsChanged() }
        }
        watchSystemAppearance()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppDelegate.shared?.sideTab?.relayout()
                AppDelegate.shared?.notch?.relayout()
            }
        }

        timer.onSessionStart = { [weak self] in self?.noteSessionStarted() }
        HotKeyCenter.shared.onPress = {
            DevicePlay.press(PomodoroTimer.shared)
        }
        HotKeyCenter.shared.apply(HotkeyPreset(rawValue: Pref.string(Pref.hotkey)) ?? .off)

        showMain()
        scheduleGenieSelfTestIfRequested()
        scheduleSettingsSelfTestIfRequested()
        scheduleSideTabSelfTestIfRequested()
        scheduleMainSelfTestIfRequested()

        #if DEV_TOOLS
        if ProcessInfo.processInfo.environment["TOMAT_DEBUG_CHROME"] != nil {
            // Dev aid: print where the window chrome ended up, then quit.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let w = self.mainWindow!
                for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    if let b = w.standardWindowButton(kind) {
                        let f = b.convert(b.bounds, to: nil)
                        print(kind.rawValue, "center from top-left:", f.midX, w.frame.height - f.midY)
                    }
                }
                print("titlebar height:", w.frame.height - w.contentLayoutRect.height, "window:", w.frame.size)
                exit(0)
            }
        }
        #endif

        // UNUserNotificationCenter crashes when run as a bare binary (no bundle), e.g. `swift run`.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }

    // Banners even though the app is "active"; the 8-bit alarm is our sound.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }

    // MARK: - Windows

    func showMain() {
        if geniePhase != .idle { return }
        // The mini strip never shares the screen with the side tab. Open the task list instead.
        if SideTabVisibility.shown(preferenceOn: Pref.showsSideTab(), sessionActive: timer.isActive) {
            showExpandedList()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
    }

    /// Notch click: the full main window (clock, controls, tasks), never the shrunk device. Click again hides it.
    func toggleMainFromNotch() {
        guard geniePhase == .idle else { return }
        if mainWindow.isVisible, mainWindow.alphaValue > CGFloat(0.5) {
            if presentingExpandedList { releaseExpandedList() }
            mainWindow.orderOut(nil)
            return
        }
        holdListOpen()
        withoutAnimation {
            self.mainWindow.alphaValue = CGFloat(1)
            self.applyLayout(animate: false)
        }
        updateMiniState()
        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
    }

    /// Side tab click: the full task list if it isn't already up, otherwise hide that window.
    /// Clicks during the genie are ignored so a second effect can't start on top of the first.
    func toggleMainFromSideTab() {
        guard geniePhase == .idle else { return }
        // A visible full window hides. A mini strip (if one is ever up) still opens the list.
        let listIsUp = mainWindow.isVisible && (presentingExpandedList || !WindowState.shared.isMini)
        if SideTabChrome.opensExpandedList(expandedListVisible: listIsUp) {
            showExpandedList()
        } else {
            dismissExpandedList()
        }
    }

    /// Clock, controls, and the TASKS list, growing out of the side tab.
    private func showExpandedList() {
        revealFromSideTab()
    }

    /// Hide the window. In side-tab mode it genies into the tab; otherwise it just closes.
    private func dismissExpandedList() {
        if geniePhase != .idle { return }
        if Pref.showsSideTab(), timer.isActive, mainWindow.isVisible {
            presentingExpandedList = false
            miniHeldOpen = false
            tuckIntoSideTab()
            return
        }
        releaseExpandedList()
        guard mainWindow.isVisible else { return }
        mainWindow.orderOut(nil)
    }

    private func releaseExpandedList() {
        presentingExpandedList = false
        miniHeldOpen = false
        miniSuppressed = false
        if WindowLayout.forced != nil { WindowLayout.forced = nil }
    }

    /// Keep the task list mounted and the window off the floating level.
    private func holdListOpen() {
        presentingExpandedList = true
        miniHeldOpen = true
        miniSuppressed = false
        let tasks: WindowLayout? = .tasks
        if WindowLayout.forced != tasks { WindowLayout.forced = .tasks }
        mainWindow.level = .normal
    }

    /// Play, the hotkey, and any other `start()`. Side-tab mode genies a window that is actually on screen.
    /// A list the user opened from the tab stays up. The theme id is not an input.
    private func noteSessionStarted() {
        // Before SwiftUI can fold the list into focus layout. The genie snapshots this frame.
        if Pref.showsSideTab() {
            let tasks: WindowLayout? = .tasks
            if WindowLayout.forced != tasks { WindowLayout.forced = .tasks }
        }
        sideTab?.sync(sessionActive: timer.isActive)
        guard geniePhase == .idle else { return }
        guard SideTabGenie.tucksOnSession(
            sideTabMode: Pref.showsSideTab(),
            sessionActive: timer.isActive,
            windowVisible: windowCanGenie,
            listHeldOpen: presentingExpandedList
        ) else { return }
        tuckIntoSideTab()
    }

    /// On screen with a real frame. Opacity is not a gate: a faded window still genies.
    private var windowCanGenie: Bool {
        let frame = mainWindow.frame
        return mainWindow.isVisible
            && frame.width.isFinite && frame.height.isFinite
            && frame.width > 1 && frame.height > 1
    }

    /// Funnel the open window into the side tab. Focus layout's frame is the mini strip, so it is never applied.
    private func tuckIntoSideTab() {
        guard geniePhase == .idle, windowCanGenie else { return }
        genieToken += 1
        let token = genieToken
        geniePhase = .tucking
        // Stay on the task list. Focus layout's saved frame is the mini strip.
        let tasks: WindowLayout? = .tasks
        if WindowLayout.forced != tasks { WindowLayout.forced = .tasks }
        // Level is about to drop to normal, which would make the window formula report solid.
        // Read it now, while hover still matches the window on screen, and put that alpha on the tab
        // before it is ordered in. The genie blends to this same value.
        let chrome = chromeOpacity(pointerInsideWindow: hover.inside)
        sideTab?.setOpacity(chrome.tab, animated: false)
        mainWindow.level = .normal
        presentingExpandedList = false
        miniHeldOpen = false
        updateMiniState()
        sideTab?.sync(sessionActive: timer.isActive)
        suspendFrameAutosave()
        let reduceMotion = genieReduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        genieAnimator.hide(
            window: mainWindow,
            into: sideTabFrame(),
            reduceMotion: reduceMotion,
            windowOpacity: chrome.window,
            tabOpacity: chrome.tab
        ) {
            guard let app = AppDelegate.shared, app.genieToken == token else { return }
            app.finishTuck()
        }
        // Order-out does not deliver mouseExited. A stuck hover would make the next open solid.
        hover.clear()
    }

    /// Grow the task list out of the side tab.
    private func revealFromSideTab() {
        guard geniePhase == .idle else { return }
        // Already on screen and opaque: menu bar focusing it. Alpha 0 still counts as
        // hidden — ordering that front here skipped the reverse genie and popped the window.
        if mainWindow.isVisible && mainWindow.alphaValue > CGFloat(0.5) {
            let chrome = chromeOpacity(pointerInsideWindow: hover.inside)
            holdListOpen()
            mainWindow.alphaValue = chrome.window
            NSApp.activate(ignoringOtherApps: true)
            mainWindow.makeKeyAndOrderFront(nil)
            updateMiniState()
            return
        }
        genieToken += 1
        let token = genieToken
        // The window is not on screen, so a hover flag left over from the hide must not count.
        let chrome = chromeOpacity(pointerInsideWindow: false)
        genieWindowOpacity = chrome.window
        holdListOpen()
        geniePhase = .revealing
        updateMiniState()
        sideTab?.sync(sessionActive: timer.isActive)
        // Ordered in at alpha 0 so layout and the snapshot see the real list frame,
        // without a visible window. The animator draws the overlay, then orders this window out.
        withoutAnimation {
            self.mainWindow.alphaValue = CGFloat(0)
            self.suspendFrameAutosave()
            self.mainWindow.orderFront(nil)
            self.mainWindow.alphaValue = CGFloat(0)
            self.applyLayout(animate: false)
            self.mainWindow.contentView?.layoutSubtreeIfNeeded()
            self.mainWindow.displayIfNeeded()
            self.mainWindow.alphaValue = CGFloat(0)
        }
        let reduceMotion = genieReduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        genieAnimator.show(
            window: mainWindow,
            from: sideTabFrame(),
            reduceMotion: reduceMotion,
            windowOpacity: chrome.window,
            tabOpacity: chrome.tab
        ) {
            guard let app = AppDelegate.shared, app.genieToken == token else { return }
            app.finishReveal()
        }
    }

    /// The hide genie already ordered the window out and left its frame and alpha alone.
    /// Putting either back here is what made the timer pop on screen and cover the side tab.
    private func finishTuck() {
        guard geniePhase == .tucking else { return }
        if mainWindow.isVisible {
            mainWindow.alphaValue = CGFloat(0)
            mainWindow.orderOut(nil)
        }
        geniePhase = .idle
        miniSuppressed = true
        presentingExpandedList = false
        miniHeldOpen = false
        sideTab?.sync(sessionActive: timer.isActive)
        guard genieSelfTest == .hideThenOpen else { return }
        genieSelfTest = .quitAfterOpen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                guard let app = AppDelegate.shared, app.genieSelfTest == .quitAfterOpen else { return }
                app.revealFromSideTab()
                if app.geniePhase != .revealing {
                    app.genieSelfTest = nil
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func finishReveal() {
        guard geniePhase == .revealing else { return }
        let testing = genieSelfTest == .quitAfterOpen
        withoutAnimation {
            self.mainWindow.alphaValue = self.genieWindowOpacity
            self.mainWindow.level = .normal
            NSApp.activate(ignoringOtherApps: true)
            self.mainWindow.makeKeyAndOrderFront(nil)
            self.applyLayout(animate: false)
            // The self-test must not write the autosaved frame back over the user's window.
            if !testing { self.restoreFrameAutosave() }
        }
        geniePhase = .idle
        guard testing else { return }
        genieSelfTest = nil
        // The animator still has to drop the overlay after this returns.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    /// `TOMAT_GENIE_ALLTHEMES=1`: press each theme's play control, log the genie, then quit.
    /// Otherwise `TOMAT_GENIE_SELFTEST=1` or `TOMAT_GENIE_TIMING=1` hides from the left, center, and right, then opens.
    /// Compiled in every build. Does nothing otherwise.
    private func scheduleGenieSelfTestIfRequested() {
        if ProcessInfo.processInfo.environment["TOMAT_GENIE_ALLTHEMES"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { AppDelegate.shared?.runGenieAllThemesSelfTest() }
            }
            return
        }
        guard GenieAnimator.diagnosticsEnabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { AppDelegate.shared?.runGenieSelfTest() }
        }
    }

    private func runGenieSelfTest() {
        GenieAnimator.prepareSelfTestOutput()
        if timer.tasks.isEmpty {
            timer.useSampleTasks([
                TaskItem(title: "One way", minutes: 25),
                TaskItem(title: "Reply emails", minutes: 45),
                TaskItem(title: "Vitamin", minutes: 5, done: true),
            ])
        }
        forceSideTabInMemory()
        // Each position drives its own hide and open. hideThenOpen would schedule a second open.
        genieSelfTest = nil
        genieReduceMotionOverride = false
        let tasksLayout: WindowLayout? = .tasks
        if WindowLayout.forced != tasksLayout { WindowLayout.forced = .tasks }
        genieTestLines = []
        genieTestQueue = ["left", "center", "right"]
        startNextGeniePosition()
    }

    /// Place the window, return to the app run loop so the display link can fire, then hide and open.
    private func startNextGeniePosition() {
        guard let name = genieTestQueue.first else {
            finishGeniePositionTest()
            return
        }
        genieTestQueue.removeFirst()
        settleGenieForNextTheme()
        applyLayout(animate: false)
        let screen = mainWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? mainWindow.frame
        let frame = Self.genieTestFrame(name, size: mainWindow.frame.size, visible: visible)
        suspendFrameAutosave()
        mainWindow.level = .normal
        mainWindow.alphaValue = CGFloat(1)
        mainWindow.setFrame(frame, display: true, animate: false)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
        mainWindow.contentView?.layoutSubtreeIfNeeded()
        mainWindow.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated {
                guard let app = AppDelegate.shared else { return }
                // A chrome pass during that wait can put the saved origin back. The genie must start here.
                app.mainWindow.setFrame(frame, display: true, animate: false)
                app.mainWindow.alphaValue = CGFloat(1)
                app.mainWindow.displayIfNeeded()
                app.genieAnimator.beginPositionFrames(name)
                app.timer.pinIdleDuration(minutes: 5)
                app.timer.start()
                if app.geniePhase == .idle { app.tuckIntoSideTab() }
                app.afterGenieIdle(seconds: 2) {
                    if app.geniePhase != .idle {
                        app.genieAnimator.cancel()
                        app.genieToken += 1
                        app.geniePhase = .idle
                    }
                    let hide = app.genieAnimator.consumeRunStats()
                    app.revealFromSideTab()
                    app.afterGenieIdle(seconds: 2) {
                        if app.geniePhase != .idle {
                            app.genieAnimator.cancel()
                            app.genieToken += 1
                            app.geniePhase = .idle
                        }
                        let open = app.genieAnimator.consumeRunStats()
                        if app.mainWindow.isVisible {
                            app.mainWindow.alphaValue = CGFloat(0)
                            app.mainWindow.orderOut(nil)
                        }
                        app.genieTestLines.append(Self.geniePositionLine(name: name, hide: hide, open: open))
                        app.startNextGeniePosition()
                    }
                }
            }
        }
    }

    private func finishGeniePositionTest() {
        genieAnimator.endPositionFrames()
        genieReduceMotionOverride = nil
        let failed = genieTestLines.contains { $0.contains(" FAIL") }
        let text = genieTestLines.joined(separator: "\n") + "\n"
        GenieAnimator.noteSelfTest(text)
        let root = URL(fileURLWithPath: "/tmp/tomat-genie", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: root.appendingPathComponent("positions.txt"))
        try? Data(text.utf8).write(to: root.appendingPathComponent("summary.txt"))
        // Putting the name back loads the user's frame. Quitting with the name cleared
        // would save the test position over it.
        if mainWindow.frameAutosaveName != "TomatMain" {
            mainWindow.setFrameAutosaveName("TomatMain")
        }
        if failed {
            exit(1)
        }
        NSApp.terminate(nil)
    }

    /// Come back on the app run loop until the genie is idle. Do not call `RunLoop.run`.
    private func afterGenieIdle(seconds: TimeInterval, then: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                AppDelegate.shared?.pollGenieIdle(until: deadline, then: then)
            }
        }
    }

    private func pollGenieIdle(until deadline: Date, then: @escaping () -> Void) {
        if geniePhase == .idle || Date() >= deadline {
            then()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                AppDelegate.shared?.pollGenieIdle(until: deadline, then: then)
            }
        }
    }

    /// `left` is the far edge, `right` sits just clear of the side tab. All three sit above center
    /// so the tab (mid-screen) is not on the window's horizontal midline.
    private static func genieTestFrame(_ name: String, size: NSSize, visible: NSRect) -> NSRect {
        let margin = CGFloat(8)
        let width = min(size.width, max(visible.width, CGFloat(1)))
        let height = min(size.height, max(visible.height, CGFloat(1)))
        var y = visible.minY + (visible.height - height) * CGFloat(0.72)
        if y < visible.minY { y = visible.minY }
        if y + height > visible.maxY { y = max(visible.minY, visible.maxY - height) }
        let x: CGFloat
        if name == "left" {
            x = visible.minX + margin
        } else if name == "right" {
            x = visible.maxX - width - CGFloat(30) - margin
        } else {
            x = visible.midX - width / CGFloat(2)
        }
        let clampedX = min(max(x, visible.minX), max(visible.minX, visible.maxX - width))
        return NSRect(x: clampedX, y: y, width: width, height: height)
    }

    private static func geniePositionLine(name: String, hide: GenieRunStats, open: GenieRunStats) -> String {
        var reasons: [String] = []
        if !hide.measured { reasons.append("no-frames") }
        if !open.finished || !open.measured { reasons.append("open-skipped") }
        if hide.whiteOutside > 0 { reasons.append("white") }
        if GenieAnimator.savesFrames && hide.samplesSaved < 4 { reasons.append("no-render") }
        if hide.partialAlpha == 0 { reasons.append("edge") }
        // 0 means the traffic lights (or the digits) sit at the same height as the snapshot.
        if hide.t0Samples > 0, hide.t0Mismatch > 0 {
            reasons.append("t0")
        }
        // 0 is a clear rounded corner. The feather is reported as 0. A square corner is opaque.
        if hide.cornerAlpha > 64 { reasons.append("corner") }
        if hide.shadowAlpha >= 0 && hide.shadowAlpha < 8 { reasons.append("shadow") }
        // A strip holds a flat edge, then jumps. A continuous taper stays under 3.
        if hide.stairJump > 3 { reasons.append("stair") }
        let hideDropped = GenieMesh.FrameStats.droppedCount(hide.intervalsMs)
        let openDropped = GenieMesh.FrameStats.droppedCount(open.intervalsMs)
        if hideDropped > 0 || openDropped > 0 { reasons.append("dropped") }
        let verdict = reasons.isEmpty ? "ok" : "FAIL " + reasons.joined(separator: ",")
        return "\(hide.line(prefix: name)) \(open.line(prefix: "open")) \(verdict)"
    }

    /// One line per theme in `/tmp/tomat-genie/summary.txt`. Does not write the user's theme or tasks.
    private func runGenieAllThemesSelfTest() {
        let root = URL(fileURLWithPath: "/tmp/tomat-genie", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        genieSavedTheme = UserDefaults.standard.object(forKey: Pref.theme)
        if timer.tasks.isEmpty {
            timer.useSampleTasks([TaskItem(title: "Notes", minutes: 5)])
        }
        forceSideTabInMemory()
        genieSelfTest = nil
        genieThemeLines = []
        genieThemeQueue = Theme.all
        startNextGenieTheme()
    }

    private func startNextGenieTheme() {
        guard let theme = genieThemeQueue.first else {
            finishGenieAllThemes()
            return
        }
        genieThemeQueue.removeFirst()
        settleGenieForNextTheme()
        timer.pinIdleDuration(minutes: 5)
        UserDefaults.standard.set(theme.id, forKey: Pref.theme)
        mainWindow.alphaValue = CGFloat(1)
        mainWindow.level = .normal
        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
        applyLayout(animate: false)
        mainWindow.contentView?.layoutSubtreeIfNeeded()
        mainWindow.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MainActor.assumeIsolated {
                guard let app = AppDelegate.shared else { return }
                app.mainWindow.displayIfNeeded()
                _ = app.genieAnimator.consumeHidePlayed()
                let control = app.pressThemePlayControl()
                app.afterGenieIdle(seconds: 2.5) {
                    let played = app.genieAnimator.consumeHidePlayed()
                    let hidden = !app.mainWindow.isVisible
                    let tab = app.sideTab?.isShowing ?? false
                    app.genieThemeLines.append(
                        "\(theme.id) control=\(control) genie=\(played ? "ran" : "skipped") window=\(hidden ? "hidden" : "visible") tab=\(tab ? "shown" : "hidden")"
                    )
                    app.startNextGenieTheme()
                }
            }
        }
    }

    private func finishGenieAllThemes() {
        settleGenieForNextTheme()
        let text = genieThemeLines.joined(separator: "\n") + "\n"
        let root = URL(fileURLWithPath: "/tmp/tomat-genie", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: root.appendingPathComponent("summary.txt"))
        if let genieSavedTheme {
            UserDefaults.standard.set(genieSavedTheme, forKey: Pref.theme)
        } else {
            UserDefaults.standard.removeObject(forKey: Pref.theme)
        }
        self.genieSavedTheme = nil
        NSApp.terminate(nil)
    }

    /// Idle, on screen, side tab still forced. The next theme can press play again.
    private func settleGenieForNextTheme() {
        if geniePhase != .idle {
            genieAnimator.cancel()
            genieToken += 1
            geniePhase = .idle
        }
        timer.reset()
        miniSuppressed = false
        presentingExpandedList = false
        miniHeldOpen = false
        mainWindow.alphaValue = CGFloat(1)
        if !mainWindow.isVisible {
            mainWindow.orderFront(nil)
        }
        sideTab?.sync(sessionActive: false)
    }

    /// The action every theme's play control calls. `NSObject` has no accessibility press on this SDK.
    private func pressThemePlayControl() -> String {
        DevicePlay.press(timer)
        return timer.isRunning ? "pressed" : "idle"
    }

    /// `TOMAT_SIDETAB_SELFTEST=1`: paint the edge tab for every theme and state, then quit.
    /// Skipped when a genie diagnostic launch is already going to quit the process.
    private func scheduleSideTabSelfTestIfRequested() {
        guard ProcessInfo.processInfo.environment["TOMAT_SIDETAB_SELFTEST"] == "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_MAIN_SELFTEST"] != "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_GENIE_ALLTHEMES"] != "1" else { return }
        guard !GenieAnimator.diagnosticsEnabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                SideTabSelfTest.renderAll()
                NSApp.terminate(nil)
            }
        }
    }

    /// `TOMAT_MAIN_SELFTEST=1`: paint the device for every theme in running, paused, and overtime, then quit.
    private func scheduleMainSelfTestIfRequested() {
        guard ProcessInfo.processInfo.environment["TOMAT_MAIN_SELFTEST"] == "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_SIDETAB_SELFTEST"] != "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_SETTINGS_SELFTEST"] != "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_GENIE_ALLTHEMES"] != "1" else { return }
        guard !GenieAnimator.diagnosticsEnabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                MainSelfTest.renderAll()
                NSApp.terminate(nil)
            }
        }
    }

    /// `TOMAT_SETTINGS_SELFTEST=1`: open Settings, run every tab change, write frames, quit.
    /// Skipped when a genie diagnostic launch is already going to quit the process.
    private func scheduleSettingsSelfTestIfRequested() {
        guard ProcessInfo.processInfo.environment["TOMAT_SETTINGS_SELFTEST"] == "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_GENIE_ALLTHEMES"] != "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_SIDETAB_SELFTEST"] != "1" else { return }
        guard ProcessInfo.processInfo.environment["TOMAT_MAIN_SELFTEST"] != "1" else { return }
        guard !GenieAnimator.diagnosticsEnabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            MainActor.assumeIsolated { AppDelegate.shared?.runSettingsSelfTest() }
        }
    }

    private var settingsFrameWatch: SettingsFrameWatch?
    private let settingsEncodeQueue = DispatchQueue(label: "tomat.settings.png", qos: .utility)

    private func runSettingsSelfTest() {
        let root = URL(fileURLWithPath: "/tmp/tomat-settings", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        appendSettingsLog("settings self-test\n\n")
        showSettings()
        settingsWindow?.displayIfNeeded()
        // Let General paint before the first click. SwiftUI has to commit the hosting view.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            MainActor.assumeIsolated { self.playSettingsSteps(from: 0) }
        }
    }

    /// Six transitions, 0.6s apart, then General → Sounds → Themes inside 80ms.
    private func playSettingsSteps(from index: Int) {
        let steps: [(String, [SettingsView.Page])] = [
            ("01-general-to-sounds", [.sounds]),
            ("02-sounds-to-themes", [.themes]),
            ("03-themes-to-general", [.general]),
            ("04-general-to-themes", [.themes]),
            ("05-themes-to-sounds", [.sounds]),
            ("06-sounds-to-general", [.general]),
            ("07-general-to-sounds-to-themes", [.sounds, .themes]),
        ]
        guard index < steps.count else {
            appendSettingsLog("done\n")
            // PNG writes run off the animation thread. Wait until those files are on disk.
            settingsEncodeQueue.sync {}
            DispatchQueue.main.async {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            return
        }
        let step = steps[index]
        let secondClick: TimeInterval = step.1.count > 1 ? 0.04 : 0
        playSettingsStep(name: step.0, pages: step.1, secondClick: secondClick) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated { self.playSettingsSteps(from: index + 1) }
            }
        }
    }

    /// Captures the settings content at the click, then at 0.08s, 0.15s, and the settled 0.5s.
    private func playSettingsStep(name: String, pages: [SettingsView.Page], secondClick: TimeInterval, done: @escaping () -> Void) {
        guard let window = settingsWindow, let first = pages.first else {
            appendSettingsLog("\(name)\nno settings window\n\n")
            done()
            return
        }
        let startHeight = window.frame.height
        let watch = SettingsFrameWatch()
        settingsFrameWatch?.stop()
        settingsFrameWatch = watch
        if let view = window.contentView {
            watch.start(on: view)
        }
        let note = SettingsStepNote()
        if pages.count > 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + secondClick) {
                MainActor.assumeIsolated {
                    if let next = pages.last { self.settingsPager?.show(next, animated: true) }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            MainActor.assumeIsolated {
                note.segmentAt008 = self.settingsPager?.page.rawValue ?? "(none)"
                self.captureSettings(name: "\(name)-t008", note: nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MainActor.assumeIsolated { self.captureSettings(name: "\(name)-t015", note: nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.50) {
            MainActor.assumeIsolated { self.captureSettings(name: "\(name)-t050", note: note) }
        }
        settingsPager?.show(first, animated: true)
        captureSettings(name: "\(name)-t000", note: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.50) {
            MainActor.assumeIsolated {
                let gaps = watch.stop()
                let endHeight = window.frame.height
                let pose = self.settingsPager?.visiblePose() ?? (opacity: -1, offset: 0)
                let pixels = self.contentPixelCount(note.settledImage, top: note.contentTop, scale: note.scale)
                var line = "\(name)\n"
                line += String(format: "height start %.2f\nheight end %.2f\n", Double(startHeight), Double(endHeight))
                line += "segment at t008 \(note.segmentAt008)\n"
                line += String(
                    format: "settle page %@ opacity %.3f offset %.2f blur %.2f\n",
                    self.settingsPager?.page.rawValue ?? "(none)",
                    pose.opacity,
                    pose.offset,
                    0.0
                )
                line += "content pixels at t050 \(pixels)\n"
                if gaps.isEmpty {
                    line += "frame intervals >20ms: none\n\n"
                } else {
                    let list = gaps.map { String(format: "%.4f", $0) }.joined(separator: " ")
                    line += "frame intervals >20ms: \(list)\n\n"
                }
                self.appendSettingsLog(line)
                if self.settingsFrameWatch === watch { self.settingsFrameWatch = nil }
                done()
            }
        }
    }

    /// `layer.render(in:)` with one flip, same path as the genie snapshot. Not `cacheDisplay`.
    /// The settings view is not flipped; a second flip (a flipped child, or flipping this bitmap again) turns it upside down.
    /// The settled capture keeps its image so the log can count content pixels after the frame watch stops.
    private func captureSettings(name: String, note: SettingsStepNote?) {
        guard let window = settingsWindow, let view = window.contentView else {
            appendSettingsLog("capture \(name) skipped: no window\n")
            return
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let scale = max(window.backingScaleFactor, CGFloat(1))
        guard let image = GenieAnimator.snapshotView(view, scale: scale) else {
            appendSettingsLog("capture \(name) skipped: no image\n")
            return
        }
        if let note {
            note.settledImage = image
            note.contentTop = settingsPager?.contentTop ?? 0
            note.scale = scale
        }
        let url = URL(fileURLWithPath: "/tmp/tomat-settings/\(name).png")
        // The bitmap is already a copy. Encoding stays off this turn so it does not stall the transition.
        settingsEncodeQueue.async {
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
    }

    /// Pixels below the segmented control that are not the flat page background.
    /// A blank page counts near zero. -1 means the bitmap could not be read.
    private func contentPixelCount(_ image: CGImage?, top: CGFloat, scale: CGFloat) -> Int {
        guard let image, image.bitsPerPixel == 32, let data = image.dataProvider?.data else { return -1 }
        guard let bytes = CFDataGetBytePtr(data) else { return -1 }
        let width = image.width
        let height = image.height
        let rowBytes = image.bytesPerRow
        guard width > 8, height > 8, rowBytes >= width * 4 else { return -1 }
        guard CFDataGetLength(data) >= rowBytes * height else { return -1 }
        let start = min(max(Int((top * scale).rounded(.up)), 0), height - 1)
        let sampleY = min(start + 4, height - 1)
        let sample = bytes.advanced(by: rowBytes * sampleY + (width - 4) * 4)
        let br = Int(sample[0]), bg = Int(sample[1]), bb = Int(sample[2])
        var count = 0
        for y in start..<height {
            let row = bytes.advanced(by: rowBytes * y)
            for x in 0..<width {
                let pixel = row.advanced(by: x * 4)
                let delta = abs(Int(pixel[0]) - br) + abs(Int(pixel[1]) - bg) + abs(Int(pixel[2]) - bb)
                if delta > 30 { count += 1 }
            }
        }
        return count
    }

    private func appendSettingsLog(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/tomat-settings/log.txt")
        if FileManager.default.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    /// Argument-domain value. Reads see Side tab; the preferences file is not written.
    private func forceSideTabInMemory() {
        let name = UserDefaults.argumentDomain
        var domain = UserDefaults.standard.volatileDomain(forName: name)
        domain[Pref.miniStyle] = Pref.MiniStyle.sideTab
        UserDefaults.standard.setVolatileDomain(domain, forName: name)
    }

    private func sideTabFrame() -> NSRect {
        let screen = mainWindow.screen ?? NSScreen.screens.first ?? NSScreen.main
        let visible = screen?.visibleFrame ?? mainWindow.frame
        let besideWindow = SideTabPlacement.frame(on: visible, fraction: SideTabPlacement.storedFraction())
        guard let anchored = sideTab?.anchoredFrame(), anchored.width > 1, anchored.height > 1 else {
            return besideWindow
        }
        // An unplaced panel sits at the origin, left of the window, and the funnel
        // collapses that way. The tab the user sees is flush with the right edge.
        if anchored.midX + 1 < mainWindow.frame.minX {
            return besideWindow
        }
        return anchored
    }

    /// The tab-sized frame must not be written as TomatMain. Empty name stops autosave.
    private func suspendFrameAutosave() {
        mainWindow.setFrameAutosaveName("")
    }

    /// Re-enable autosave without letting the previously saved frame replace the current one.
    private func restoreFrameAutosave() {
        let frame = mainWindow.frame
        mainWindow.setFrameAutosaveName("TomatMain")
        mainWindow.setFrame(frame, display: false)
        mainWindow.saveFrame(usingName: "TomatMain")
    }

    private func withoutAnimation(_ changes: () -> Void) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        changes()
        NSAnimationContext.endGrouping()
    }

    /// Used when a page's fitting height cannot be measured. Tall enough to show General.
    private static let settingsFallbackHeight: CGFloat = 480
    /// Below this the window is a sliver. Real pages are taller; Sounds can still be shorter than the fallback.
    private static let settingsMinimumHeight: CGFloat = 200

    func showSettings() {
        if settingsWindow == nil {
            settingsWindow = makeSettingsWindow()
        }
        guard let window = settingsWindow else { return }
        // Reopen uses the same window. A failed first measure must not leave it invisible.
        window.alphaValue = 1
        window.contentView?.alphaValue = 1
        if !Self.settingsFrameIsUsable(window.frame) {
            settingsPager?.applyRestingFrame()
            if !Self.settingsFrameIsUsable(window.frame) {
                window.setContentSize(NSSize(width: 480, height: Self.settingsFallbackHeight))
                window.center()
            }
        }
        window.level = mainWindow.level // don't open behind a floating timer
        NSApp.activate(ignoringOtherApps: true)
        // Activation can refresh the system appearance for an LSUIElement app.
        pinSettingsAppearance()
        window.makeKeyAndOrderFront(nil)
        // Draw every page once the window has a backing store. Held screen updates hide the extra pages.
        settingsPager?.warmPages()
    }

    private func makeSettingsWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: Self.settingsFallbackHeight),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Tomat Settings"
        window.titleVisibility = .hidden // macOS 26 draws window.title large; the toolbar draws 13pt
        window.titlebarAppearsTransparent = true // one continuous background with the page
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unifiedCompact
        window.toolbar = settingsToolbar.makeToolbar()
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.alphaValue = 1
        // Give the window a real content size before measuring. Swapping in an empty
        // content view off-screen collapsed the frame, and a 0 probe then left it there.
        window.setContentSize(NSSize(width: 480, height: Self.settingsFallbackHeight))
        window.layoutIfNeeded()
        // Before the pager's hosting views load, so they don't inherit the timer's color scheme.
        SettingsChrome.pin(window, force: true)
        settingsPinnedTheme = Pref.string(Pref.theme)
        let measured = window.frame.height - window.contentLayoutRect.height
        let mainBar = mainWindow.frame.height - mainWindow.contentLayoutRect.height
        let candidate = (20...70).contains(measured) ? measured : mainBar
        settingsChromeInset = (20...70).contains(candidate) ? candidate : 38
        let pager = SettingsPager(timer: timer, topInset: settingsChromeInset)
        window.contentView = pager
        settingsPager = pager
        let minimum = NSSize(width: 480, height: Self.settingsMinimumHeight)
        window.contentMinSize = minimum
        window.minSize = minimum // content == frame with fullSizeContentView
        settingsWindow = window
        pager.applyRestingFrame()
        if !Self.settingsFrameIsUsable(window.frame) {
            window.setContentSize(NSSize(width: 480, height: Self.settingsFallbackHeight))
        }
        window.center()
        return window
    }

    private static func settingsFrameIsUsable(_ frame: NSRect) -> Bool {
        frame.width.isFinite && frame.height.isFinite
            && frame.width >= 400 && frame.height >= settingsMinimumHeight
    }

    private func makeMainWindow() -> NSWindow {
        let controller = NSHostingController(rootView: AnyView(ContentView().environment(timer)))
        controller.sizingOptions = [] // sized by applyLayout(); the task list scrolls instead
        mainContent = controller
        let window = NSWindow(contentViewController: controller)
        window.delegate = self
        window.title = "Tomat"
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        // An empty compact toolbar: on macOS 26 this gives the window its rounder
        // corners and sets the traffic lights further in from the corner.
        window.toolbar = NSToolbar(identifier: "TomatMain")
        window.toolbarStyle = .unifiedCompact
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false // red button just hides it
        // Hover on the overtime pills has to arrive while the window is floating and not key.
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.setContentSize(NSSize(width: ContentView.listWidth, height: ContentView.listDefaultHeight))

        if !window.setFrameUsingName("TomatMain"), let anchor = statusItem.button?.window?.frame {
            // First launch: drop it just under the menu bar item.
            window.layoutIfNeeded()
            let width = window.frame.width
            let screenMaxX = (NSScreen.main?.visibleFrame.maxX ?? anchor.maxX) - 8
            let x = min(anchor.midX - width / 2, screenMaxX - width)
            window.setFrameTopLeftPoint(NSPoint(x: x, y: anchor.minY - 6))
        }
        window.setFrameAutosaveName("TomatMain")
        mainWindow = window
        applyLayout() // a saved frame may be from another layout; keep its position, fix its size
        return window
    }

    // MARK: - Focus mode (timer only while focusing, timer + tasks otherwise)

    /// Smallest size the focus layout can show without clipping (measured per theme and width).
    private var timerNaturalSize = NSSize(width: ContentView.timerWidth, height: 353)
    /// Frame to go back to after a double-click "enlarge".
    private var enlargedFrom: NSRect?
    /// Hard floor for the current layout, enforced in windowWillResize (contentMinSize alone
    /// didn't stop the window collapsing to a title-bar strip).
    private var minimumSize = NSSize(width: 280, height: 353)

    private func applyLayoutIfChanged() {
        // The genie owns the frame until it finishes. A layout pass here would snap it to the mini strip.
        guard geniePhase == .idle else { return }
        let look = (layoutForChrome(), Pref.string(Pref.theme) + "|" + Pref.string(Pref.miniStyle))
        guard let applied = appliedLook else { return applyLayout() }
        guard applied.layout != look.0 || applied.theme != look.1 else { return }
        // Folding the list away (or back) slides; a theme change just snaps.
        // Side tab mode never runs that fold — the window genies into the tab instead.
        let animate = SideTabGenie.allowsMiniStrip(sideTabMode: Pref.showsSideTab()) && applied.layout != look.0
        applyLayout(animate: animate)
    }

    /// Side tab mode stays on the task list. Focus mode's saved frame is the mini strip.
    private func layoutForChrome() -> WindowLayout {
        if !SideTabGenie.allowsMiniStrip(sideTabMode: Pref.showsSideTab()) { return .tasks }
        return WindowLayout.current
    }

    /// Both layouts are fluid: drag any edge. Each restores the size the user last gave it,
    /// never smaller than what it needs. The top-left corner stays put when switching.
    private func applyLayout(animate: Bool = false) {
        let layout = layoutForChrome()
        appliedLook = (layout, Pref.string(Pref.theme) + "|" + Pref.string(Pref.miniStyle))
        enlargedFrom = nil
        let topLeft = NSPoint(x: mainWindow.frame.minX, y: mainWindow.frame.maxY)
        let theme = Theme.named(Pref.string(Pref.theme))

        let measuredBar = mainWindow.frame.height - mainWindow.contentLayoutRect.height
        let titleBar: CGFloat
        if measuredBar.isFinite && measuredBar >= 0 && measuredBar <= 80 {
            titleBar = measuredBar
        } else {
            titleBar = 38
        }
        let minSize: NSSize
        let defaultSize: NSSize
        if layout == .focus {
            // Keep the window's width; measure the device + focus strip's *ideal* height at that width
            // with an off-window probe. (sizeThatFits with a huge proposal returns the proposal itself,
            // which once made the window 10,000pt tall.)
            let width = savedSize(for: .focus)?.width ?? mainWindow.frame.width
            let probe = NSHostingView(rootView: FocusLayout(theme: theme)
                .frame(width: max(width, ContentView.timerWidth)).environment(timer))
            timerNaturalSize = NSSize(width: ContentView.timerWidth,
                                      height: min(probe.fittingSize.height, 900) + titleBar)
            // Below the full device it becomes the mini strip, so the floor is the strip's size.
            minSize = Self.miniMinSize(for: theme)
            defaultSize = NSSize(width: width, height: timerNaturalSize.height)
        } else {
            // Whole device + "TASKS" header + one task row + toolbar must stay visible.
            // Cap the probe. An unbounded fitting height (some themes' flexible frames) used to
            // resize the window past anything the genie snapshot can back, and the tuck was skipped.
            let probe = NSHostingView(rootView: DeviceView(theme: theme)
                .frame(width: ContentView.listWidth - 30).environment(timer))
            probe.layoutSubtreeIfNeeded()
            let measured = probe.fittingSize.height
            let device: CGFloat
            if measured.isFinite && measured > 1 {
                device = min(measured, CGFloat(900))
            } else {
                device = 240
            }
            minSize = NSSize(width: ContentView.listMinSize.width,
                             height: titleBar + 8 + device + 14 + 28 + 6 + 36 + 70)
            defaultSize = NSSize(width: ContentView.listWidth, height: ContentView.listDefaultHeight)
        }
        minimumSize = minSize

        let saved = savedSize(for: layout) ?? defaultSize
        let size = NSSize(width: max(saved.width, minSize.width), height: max(saved.height, minSize.height))
        mainWindow.styleMask.insert(.resizable)
        mainWindow.contentMinSize = minSize
        mainWindow.minSize = minSize // content == frame here (full-size content view)
        mainWindow.contentMaxSize = NSSize(width: 4_000, height: 4_000)
        let frame = NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        mainWindow.setFrame(frame, display: true, animate: animate && mainWindow.isVisible)
        updateMiniState()
        snapToMinimalStrip(animate: false)
    }

    private func sizeKey(for layout: WindowLayout) -> String { layout == .focus ? Pref.focusSize : Pref.listSize }

    private func savedSize(for layout: WindowLayout) -> NSSize? {
        let parts = Pref.string(sizeKey(for: layout)).split(separator: ",").compactMap { Double($0) }
        return parts.count == 2 ? NSSize(width: parts[0], height: parts[1]) : nil
    }

    /// Smallest mini strip: the same size in every theme, so the digits sit close to the key.
    static let miniMinWidth: CGFloat = 190

    static func miniMinSize(for theme: Theme) -> NSSize {
        guard Pref.string(Pref.miniStyle) == Pref.MiniStyle.minimal else { return NSSize(width: miniMinWidth, height: 72) }
        // Minimal: exactly the screen around the digits (plus the window's 5pt margin).
        let strip = NSHostingView(rootView: MinimalStrip(theme: theme).padding(5).environment(PomodoroTimer.shared))
        let fit = strip.fittingSize
        return NSSize(width: ceil(fit.width), height: ceil(fit.height))
    }

    /// The minimal strip hugs its digits: whenever it's showing, the window snaps to its size,
    /// keeping the side nearest the screen edge so a strip tucked in a corner stays there.
    private func snapToMinimalStrip(animate: Bool) {
        guard Pref.string(Pref.miniStyle) == Pref.MiniStyle.minimal, WindowState.shared.isMini else { return }
        let size = Self.miniMinSize(for: Theme.named(Pref.string(Pref.theme)))
        let f = mainWindow.frame
        guard abs(f.width - size.width) > 0.5 || abs(f.height - size.height) > 0.5 else { return }
        let screen = (mainWindow.screen ?? NSScreen.main)?.visibleFrame ?? f
        let keepRight = screen.maxX - f.maxX < f.minX - screen.minX
        let frame = NSRect(x: keepRight ? f.maxX - size.width : f.minX, y: f.maxY - size.height,
                           width: size.width, height: size.height)
        mainWindow.setFrame(frame, display: true, animate: animate)
    }

    /// Never smaller than the layout needs, whatever edge is dragged.
    /// Focus layout: tall enough for the full device → it also needs the device's width.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender === mainWindow else { return frameSize }
        var minWidth = minimumSize.width
        if WindowLayout.current == .focus, frameSize.height >= timerNaturalSize.height { minWidth = timerNaturalSize.width }
        return NSSize(width: max(frameSize.width, minWidth),
                      height: max(frameSize.height, minimumSize.height))
    }

    func windowDidResize(_ notification: Notification) {
        guard notification.object as? NSWindow === mainWindow else { return }
        updateMiniState()
    }

    /// Red button. orderOut (side tab, menu bar) does not come through here.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        // Drop the in-flight completion so it can't show the window again.
        genieAnimator.cancel()
        genieToken += 1
        geniePhase = .idle
        if mainWindow.frameAutosaveName != "TomatMain" {
            restoreFrameAutosave()
        }
        releaseExpandedList()
        updateMiniState()
    }

    /// Mini strip when the focus window is shorter than the full device; it hides the
    /// traffic lights so the strip is all you see (they come back when it grows).
    /// The side-tab task list is never that strip, even for a frame before the resize lands.
    private func updateMiniState() {
        let mini = SideTabGenie.allowsMiniStrip(sideTabMode: Pref.showsSideTab())
            && geniePhase == .idle
            && !presentingExpandedList
            && WindowLayout.current == .focus
            && mainWindow.frame.height < timerNaturalSize.height - 0.5
        // Notch mode: the notch is the mini strip, so the floating one never shows.
        if mini, Pref.MiniStyle.showsNotch(UserDefaults.standard.string(forKey: Pref.miniStyle) ?? ""), mainWindow.isVisible {
            mainWindow.orderOut(nil)
        }
        guard WindowState.shared.isMini != mini else { return }
        WindowState.shared.isMini = mini
        // The strip has no title bar (its buttons are hidden): cancel the title bar's inset so
        // SwiftUI lays the strip out over the whole window instead of pushing it down.
        let titleBar = mainWindow.frame.height - mainWindow.contentLayoutRect.height
        mainContent.view.additionalSafeAreaInsets = NSEdgeInsets(top: mini ? -titleBar : 0, left: 0, bottom: 0, right: 0)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            mainWindow.standardWindowButton(kind)?.isHidden = mini
        }
    }

    /// Remember the size after the user drags an edge.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard geniePhase == .idle else { return }
        guard notification.object as? NSWindow === mainWindow else { return }
        enlargedFrom = nil
        snapToMinimalStrip(animate: true)
        let f = mainWindow.frame
        UserDefaults.standard.set("\(Int(f.width)),\(Int(f.height))", forKey: sizeKey(for: WindowLayout.current))
    }

    /// Double-click the title bar strip: grow to a big centered window; again: back to where it was.
    func toggleEnlarged() {
        guard geniePhase == .idle else { return }
        if let previous = enlargedFrom {
            enlargedFrom = nil
            mainWindow.animator().setFrame(previous, display: true)
            return
        }
        guard let screen = (mainWindow.screen ?? NSScreen.main)?.visibleFrame else { return }
        let target: NSSize
        if WindowLayout.current == .focus {
            // Keep the device's proportions; fill most of the screen height.
            let height = screen.height * 0.75
            target = NSSize(width: height * timerNaturalSize.width / timerNaturalSize.height, height: height)
        } else {
            target = NSSize(width: min(620, screen.width * 0.5), height: screen.height * 0.9)
        }
        enlargedFrom = mainWindow.frame
        let frame = NSRect(x: screen.midX - target.width / 2, y: screen.midY - target.height / 2,
                           width: target.width, height: target.height)
        mainWindow.animator().setFrame(frame, display: true)
    }

    @objc private func toggleEnlargedAction() { toggleEnlarged() }

    /// Double-clicks in the empty title bar strip (not the traffic lights or the ••• menu).
    private func watchTitleBarDoubleClicks() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            // Read the event out here: NSEvent isn't Sendable, so it can't go into the closure below.
            guard event.clickCount == 2 else { return event }
            let p = event.locationInWindow
            let clicked = event.window
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let delegate = AppDelegate.shared, let window = delegate.mainWindow,
                      clicked === window else { return false }
                let titleBar = window.frame.height - window.contentLayoutRect.height
                let inStrip = p.y >= window.frame.height - titleBar
                    && p.x > 80 && p.x < window.frame.width - 50
                guard inStrip else { return false }
                delegate.toggleEnlarged()
                return true
            }
            return handled ? nil : event
        }
    }

    // MARK: - Menu bar item

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            // Right-click: small menu. Attach it only for this click so left-click keeps toggling.
            statusItem.menu = makeStatusMenu()
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        if mainWindow.isVisible && mainWindow.isKeyWindow {
            dismissExpandedList()
        } else {
            showMain()
        }
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Tomat", action: #selector(showMainAction), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Tomat", action: #selector(quitAction), keyEquivalent: "q").target = self
        return menu
    }

    @objc private func showMainAction() { showMain() }
    @objc private func showSettingsAction() { showSettings() }

    @objc private func quitAction() {
        // Let the "game over" jingle finish before the app disappears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
    }

    // MARK: - Keeping chrome in sync

    /// True while a `withObservationTracking` pass is still armed. The callback fires once.
    private var timerObservationArmed = false
    private var timerObservationGeneration = 0

    /// Theme changes post `UserDefaults.didChangeNotification` and used to call `refreshChrome`
    /// without re-arming the one-shot tracker. A `start()` in that gap never reached the tuck.
    private func defaultsChanged() {
        if timerObservationArmed {
            refreshChrome()
        } else {
            observeTimer()
        }
        // After SwiftUI applies the theme lock, put Settings back on the system appearance.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AppDelegate.shared?.pinSettingsAppearance() }
        }
    }

    /// Keep Settings on macOS Appearance. KVO covers a live flip. The distributed notification
    /// is the same Appearance change. Contrast has its own notice.
    private func watchSystemAppearance() {
        guard systemAppearanceObservation == nil else { return }
        systemAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { AppDelegate.shared?.pinSettingsAppearance() }
            }
        }
        let themeChanged = DistributedNotificationCenter.default.addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main,
            using: { _ in
                MainActor.assumeIsolated { AppDelegate.shared?.pinSettingsAppearance() }
            }
        )
        let contrastChanged = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { AppDelegate.shared?.pinSettingsAppearance() }
        }
        settingsAppearanceObservers.append(contentsOf: [themeChanged, contrastChanged])
    }

    /// Re-pin when the timer theme changes, so Settings stays on the system appearance.
    private func pinSettingsAppearance() {
        guard let settingsWindow else { return }
        let theme = Pref.string(Pref.theme)
        let themeChanged = settingsPinnedTheme != nil && settingsPinnedTheme != theme
        settingsPinnedTheme = theme
        SettingsChrome.pin(settingsWindow, force: themeChanged)
    }

    /// Re-runs whenever anything the menu bar/window depends on changes (4×/s while running).
    private func observeTimer() {
        timerObservationGeneration += 1
        let generation = timerObservationGeneration
        timerObservationArmed = true
        withObservationTracking {
            refreshChrome()
        } onChange: {
            MainActor.assumeIsolated {
                guard let app = AppDelegate.shared, app.timerObservationGeneration == generation else { return }
                app.timerObservationArmed = false
            }
            Task { @MainActor in
                guard let app = AppDelegate.shared, app.timerObservationGeneration == generation else { return }
                app.observeTimer()
            }
        }
    }

    private func refreshChrome() {
        FocusMusic.shared.followTimer(running: timer.isRunning)
        // Running or paused (elapsed banked). Idle — including a break that hasn't been started — hides it.
        let sideMode = Pref.showsSideTab()
        let tabVisible = SideTabVisibility.shown(preferenceOn: sideMode, sessionActive: timer.isActive)
        // Don't key this off isVisible. The click sets the list before (and while) the window
        // is ordered in; a "not visible" check here used to drop the list on the next tick
        // and the autosaved mini strip came back.
        if sideMode {
            // Keep the task list mounted so focus mode cannot install the mini-strip frame.
            let tasks: WindowLayout? = .tasks
            if WindowLayout.forced != tasks { WindowLayout.forced = .tasks }
        } else if presentingExpandedList && !tabVisible
                    && !Pref.MiniStyle.showsNotch(UserDefaults.standard.string(forKey: Pref.miniStyle) ?? "") {
            // Notch mode has no side tab, so a list opened from the notch stays open.
            releaseExpandedList()
        } else if SideTabChrome.keepsExpandedList(presentingExpandedList: presentingExpandedList) {
            let tasks: WindowLayout? = .tasks
            if WindowLayout.forced != tasks { WindowLayout.forced = .tasks }
        } else if WindowLayout.forced != nil, geniePhase == .idle {
            // Left side-tab mode. Let focus layout return once the genie isn't using the frame.
            WindowLayout.forced = nil
        }
        if SideTabGenie.tucksOnSession(
            sideTabMode: sideMode,
            sessionActive: timer.isActive,
            windowVisible: mainWindow.isVisible,
            listHeldOpen: presentingExpandedList
        ), geniePhase == .idle {
            sideTab?.sync(sessionActive: timer.isActive)
            if miniSuppressed {
                // Already genied away. A later tick must not play it again or order it front.
                mainWindow.orderOut(nil)
            } else {
                tuckIntoSideTab()
            }
        }
        updateStatusButton()
        applyLayoutIfChanged() // focus mode: fold the list away while a focus session runs

        // Side tab mode keeps the list off the floating level. The tab panel is always floating,
        // so its fade uses opacityApplies directly inside chromeOpacity.
        let windowFloats = sideMode == false
            && geniePhase == .idle
            && !presentingExpandedList
            && SideTabOpacity.opacityApplies(floatOnTop: Pref.string(Pref.floatOnTop), timerRunning: timer.isRunning)
        mainWindow.level = windowFloats ? .floating : .normal
        mainWindow.backgroundColor = NSColor(Theme.named(Pref.string(Pref.theme)).panel)
        if geniePhase == .idle { applyOpacity() }
        // Session running in side-tab mode, list not held open: stay ordered out.
        // Layout and frame autosave run above and must not leave the window up.
        if sideMode, timer.isActive, !presentingExpandedList, geniePhase == .idle, mainWindow.isVisible {
            mainWindow.orderOut(nil)
        }
        sideTab?.sync(sessionActive: timer.isActive)
        syncMiniTimer(sideTabVisible: tabVisible)
    }

    /// The floating mini strip and the side tab never share the screen. Closing the tab, or ending
    /// the session, puts the strip back the way it was.
    private func syncMiniTimer(sideTabVisible: Bool) {
        if Pref.showsSideTab() {
            // The genie hides the window. Never order the mini strip back in.
            if !sideTabVisible {
                miniHeldOpen = false
                miniSuppressed = false
            }
            return
        }
        if !sideTabVisible { miniHeldOpen = false }
        // The opened task list stays put across ticks, even if the frame is still the strip's for a moment.
        if presentingExpandedList {
            miniSuppressed = false
            return
        }
        let hide = SideTabChrome.hideMiniTimer(
            sideTabVisible: sideTabVisible,
            windowIsMini: WindowState.shared.isMini,
            userHeldOpen: miniHeldOpen
        )
        if hide {
            guard mainWindow.isVisible else { return }
            miniSuppressed = true
            mainWindow.orderOut(nil)
            return
        }
        guard miniSuppressed else { return }
        miniSuppressed = false
        guard !mainWindow.isVisible else { return }
        mainWindow.orderFrontRegardless()
    }

    /// Side tab pointer entered or left. Same 0.2s fade the device window uses.
    func noteSideTabHover() {
        applyOpacity(animated: true)
    }

    /// Same alphas `applyOpacity` writes onto the window and the side tab.
    /// `pointerInsideWindow` is the live hover while the window is on screen, and false once it has been ordered out.
    /// The window fades only while its level is floating. The tab panel is always floating, so it follows
    /// `SideTabOpacity.opacityApplies` — the same float-on-top rule — even when side-tab mode holds the window at `.normal`.
    private func chromeOpacity(pointerInsideWindow: Bool) -> (window: CGFloat, tab: CGFloat) {
        let pref = CGFloat(Pref.floatOpacityValue())
        let window = SideTabOpacity.alpha(
            floating: mainWindow.level == .floating,
            pointerInside: pointerInsideWindow,
            floatOpacity: pref
        )
        let tab = SideTabOpacity.alpha(
            floating: SideTabOpacity.opacityApplies(floatOnTop: Pref.string(Pref.floatOnTop), timerRunning: timer.isRunning),
            pointerInside: sideTab?.pointerInside ?? false,
            floatOpacity: pref
        )
        return (window, tab)
    }

    /// While floating over other windows the timer fades to the chosen opacity,
    /// and turns solid again while the pointer is over it. The side tab takes the same alpha.
    private func applyOpacity(animated: Bool = false) {
        // The genie sampled both alphas when it started. Updating either mid-flight
        // makes the crossfade land on a different opacity than the tab on screen.
        guard geniePhase == .idle else { return }
        let chrome = chromeOpacity(pointerInsideWindow: hover.inside)
        sideTab?.setOpacity(chrome.tab, animated: animated)
        // A finished hide leaves the window at alpha 0 until open.
        if Pref.showsSideTab(), miniSuppressed, !presentingExpandedList, !mainWindow.isVisible { return }
        guard abs(mainWindow.alphaValue - chrome.window) > 0.001 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; mainWindow.animator().alphaValue = chrome.window }
        } else {
            mainWindow.alphaValue = chrome.window
        }
    }

    /// Tracks the pointer over the whole window, title bar included.
    private func watchHover() {
        hover.onChange = { [weak self] in self?.applyOpacity(animated: true) }
        guard let frameView = mainWindow.contentView?.superview else { return }
        frameView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                 owner: hover, userInfo: nil))
    }

    /// "Task | 25:00" like a tiny status display, or icon + time, or just the icon when idle.
    private func updateStatusButton() {
        guard let button = statusItem.button else { return }
        let time = timer.isOvertime ? "+" + formatClock(timer.overtime) : formatClock(timer.remaining)

        if Pref.bool(Pref.menuBarTask), timer.phase == .focus, !timer.label.isEmpty {
            // "Task [23:54]": the time sits in a filled box after the title.
            let label = timer.label.count > 18 ? String(timer.label.prefix(17)) + "…" : timer.label
            button.imagePosition = .imageTrailing
            button.image = TimeBadge.image(time)
            button.title = label + " "
        } else {
            let icon = timer.phase == .focus
                ? MeterIcon.image
                : NSImage(systemSymbolName: "cup.and.saucer", accessibilityDescription: "Tomat")!
            button.imagePosition = .imageLeading
            button.image = timer.isActive ? TimeBadge.image(time, after: icon) : icon
            button.title = ""
        }
    }

    // MARK: - App menu

    /// Never visible (no Dock icon), but gives the windows ⌘C/⌘V/⌘Z, ⌘W, ⌘, and ⌘Q.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "Settings…", action: #selector(showSettingsAction), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Tomat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenuItem(app))

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenuItem(edit))


        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Enlarge / Restore", action: #selector(toggleEnlargedAction), keyEquivalent: "").target = self
        main.addItem(submenuItem(window))

        return main
    }

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.submenu = menu
        return item
    }
}

/// Notes collected during one self-test transition and read when the log line is written.
final class SettingsStepNote {
    var segmentAt008 = "(none)"
    var settledImage: CGImage?
    var contentTop: CGFloat = 0
    var scale: CGFloat = 1
}

/// Display-link gaps during one settings transition. Intervals over 20ms are logged.
private final class SettingsFrameWatch: NSObject {
    private var link: CADisplayLink?
    private var previous: CFTimeInterval?
    private var gaps: [CFTimeInterval] = []

    func start(on view: NSView) {
        stop()
        gaps.removeAll(keepingCapacity: true)
        previous = nil
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() -> [CFTimeInterval] {
        link?.invalidate()
        link = nil
        previous = nil
        let found = gaps
        gaps.removeAll(keepingCapacity: true)
        return found
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        guard now > 1 else { return }
        if let previous {
            let dt = now - previous
            if dt > 0.020 { gaps.append(dt) }
        }
        previous = now
    }
}

/// "Tomat Settings" at 13pt semibold, centered in the compact toolbar.
/// The system title is hidden, so this label is the window title and the bar stays one height.
private final class SettingsTitleToolbar: NSObject, NSToolbarDelegate {
    static let titleID = NSToolbarItem.Identifier("tomatSettingsTitle")

    func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "TomatSettingsChrome")
        toolbar.delegate = self
        toolbar.centeredItemIdentifier = Self.titleID
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
        return toolbar
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard itemIdentifier == Self.titleID else { return nil }
        let label = NSTextField(labelWithString: "Tomat Settings")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = label
        item.label = "Tomat Settings"
        item.visibilityPriority = .high
        return item
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.titleID] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.titleID] }
}

/// Receives the main window's mouse-entered/exited events.
final class HoverWatcher: NSResponder {
    private(set) var inside = false
    var onChange: () -> Void = {}

    override func mouseEntered(with event: NSEvent) { inside = true; onChange() }
    override func mouseExited(with event: NSEvent) { inside = false; onChange() }

    /// Drop a hover that survived order-out. Does not notify, so opacity is not recomputed from it.
    func clear() { inside = false }
}
