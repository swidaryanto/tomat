import AppKit
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

/// One display-link run. Intervals are milliseconds between `targetTimestamp`s.
struct GenieRunStats {
    var ticks: Int = 0
    var intervalsMs: [Double] = []
    var handoffGapMs: Double = .nan
    var whiteOutside: Int = 0
    var samplesSaved: Int = 0
    /// Partial-alpha pixels in the t = 0.50 frame. -1 when that frame was not measured.
    var partialAlpha: Int = -1
    /// Interior pixels of the t = 0 render checked against the snapshot. 0 when not measured.
    var t0Samples: Int = 0
    var t0Mismatch: Int = -1
    var t0FlippedMismatch: Int = -1
    /// Alpha at the window's top-left corner in the t = 0 render. 0 when that corner is clear. -1 when not measured.
    var cornerAlpha: Int = -1
    /// Shadow alpha under the window at t = 0. -1 when not measured.
    var shadowAlpha: Int = -1
    /// Largest strip step on the t = 0.50 taper. -1 when not measured. A smooth edge stays under 3.
    var stairJump: Int = -1
    var finished: Bool = false
    /// Why a run never drew. Empty when the clock actually ticked.
    var reason: String = ""

    /// At least one measured gap. A single latch with no second tick does not count.
    var measured: Bool { !intervalsMs.isEmpty }

    func line(prefix: String) -> String {
        let p50 = GenieMesh.FrameStats.percentile(intervalsMs, 0.50)
        let p99 = GenieMesh.FrameStats.percentile(intervalsMs, 0.99)
        let maxDt = intervalsMs.max() ?? 0
        let dropped = GenieMesh.FrameStats.droppedCount(intervalsMs)
        let gap = handoffGapMs.isFinite ? String(format: "gapMs=%.3f", handoffGapMs) : "gapMs=none"
        let p50Text = p50.isFinite ? String(format: "%.3f", p50) : "none"
        let p99Text = p99.isFinite ? String(format: "%.3f", p99) : "none"
        let maxText = String(format: "%.3f", maxDt)
        let state = finished ? "ran" : "skipped"
        let why = reason.isEmpty ? "" : " reason=\(reason)"
        let edge = partialAlpha >= 0 ? " edge=\(partialAlpha)" : ""
        let t0 = t0Mismatch >= 0 ? " t0=\(t0Mismatch)/\(t0Samples) flip=\(t0FlippedMismatch)" : ""
        let corner = cornerAlpha >= 0 ? " corner=\(cornerAlpha)" : ""
        let shadow = shadowAlpha >= 0 ? " shadow=\(shadowAlpha)" : ""
        let stair = stairJump >= 0 ? " stair=\(stairJump)" : ""
        return "\(prefix) frames=\(ticks) p50=\(p50Text) p99=\(p99Text) max=\(maxText) dropped=\(dropped) \(gap) white=\(whiteOutside) samples=\(samplesSaved)\(edge)\(t0)\(corner)\(shadow)\(stair) \(state)\(why)"
    }
}

/// Mesh genie into the side tab.
///
/// The snapshot is taken before the clock starts. Frame 0 is drawn into the overlay, the overlay
/// is ordered in front, the transaction is flushed, and only then is the real window hidden.
/// Open is that motion backwards. The overlay uses the shared window and tab opacity.
@MainActor
final class GenieAnimator: NSObject {
    static let hideDuration: CFTimeInterval = 0.5
    static let showDuration: CFTimeInterval = 0.42
    static let crossfade: CFTimeInterval = 0.2

    private var renderer: GenieRenderer?
    private var rendererScale: CGFloat = 0
    private var overlay: NSWindow?
    private var metalLayer: CAMetalLayer?
    private var link: CADisplayLink?
    /// Backup clock. A transparent overlay's display link can stay silent; this still ticks in `.common`.
    private var pulse: Timer?
    private var clock: GenieClock?
    /// The metal host. Kept alive for `NSView.displayLink`, which stops if the view is released.
    private var surface: NSView?
    /// The display link has invoked us, so the backup timer must not also advance the pose.
    private var sawLink = false
    /// Padded rect the mesh covers, including the shadow.
    private var windowRect = CGRect.zero
    /// The real window, without the shadow padding. Corner and shadow checks use this.
    private var contentRect = CGRect.zero
    private var tabRect = CGRect.zero
    private var overlayPointSize = CGSize.zero
    private var windowOpacity: CGFloat = 1
    private var tabOpacity: CGFloat = 1
    private var hiding = true
    private var crossfading = false
    /// 0 is the window, 1 is the tab.
    private var pose: CGFloat = 0
    private var poseStart: CGFloat = 0
    private var poseEnd: CGFloat = 1
    private var runDuration: CFTimeInterval = GenieAnimator.hideDuration
    private var startedAt: CFTimeInterval?
    private var previousStamp: CFTimeInterval?
    private var running = false
    /// False while the link is priming and the drawable pool is filled. Those callbacks are not frames.
    private var measuring = false
    /// When measuring began. The backup timer waits past this so it cannot race the link.
    private var measuringSince: CFTimeInterval = 0
    /// A hide that started the display link, not a capture miss that only ordered the window out.
    private(set) var lastHidePlayed = false
    private var onFinish: (() -> Void)?
    private var runStats = GenieRunStats()
    /// `TOMAT_GENIE_SELFTEST` position tag. Frames land in `/tmp/tomat-genie/<name>-t25.png` and the same for 50 and 75.
    private var positionName: String?
    /// The bitmap uploaded for this run. The t = 0 frame is compared against it after the animation.
    private var snapshot: CGImage?

    static var diagnosticsEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["TOMAT_GENIE_SELFTEST"] == "1" || env["TOMAT_GENIE_TIMING"] == "1"
    }

    /// Frame dumps whenever the self-test is on, including a timing run.
    /// The readback runs after the clock stops, so it is not one of the measured gaps.
    static var savesFrames: Bool {
        ProcessInfo.processInfo.environment["TOMAT_GENIE_SELFTEST"] == "1"
    }

    /// Snapshot, hide the real window, and funnel the snapshot into `tab`.
    /// The completion runs with the window still ordered out. Frame and alpha are not touched.
    /// `windowOpacity` and `tabOpacity` are the shared chrome alphas (not `window.alphaValue`, which is about to be 0).
    func hide(
        window: NSWindow,
        into tab: NSRect,
        reduceMotion: Bool,
        windowOpacity: CGFloat,
        tabOpacity: CGFloat,
        completion: @escaping () -> Void
    ) {
        if running, !hiding {
            reverse(toHide: true, reduceMotion: reduceMotion, completion: completion)
            return
        }
        guard !running else { return }
        lastHidePlayed = false
        play(
            window: window,
            tab: tab,
            hiding: true,
            reduceMotion: reduceMotion,
            windowOpacity: windowOpacity,
            tabOpacity: tabOpacity,
            completion: completion
        )
    }

    /// Reverse of `hide`. The window must already be ordered in at alpha 0 and laid out.
    func show(
        window: NSWindow,
        from tab: NSRect,
        reduceMotion: Bool,
        windowOpacity: CGFloat,
        tabOpacity: CGFloat,
        completion: @escaping () -> Void
    ) {
        if running, hiding {
            reverse(toHide: false, reduceMotion: reduceMotion, completion: completion)
            return
        }
        guard !running else { return }
        window.displayIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        play(
            window: window,
            tab: tab,
            hiding: false,
            reduceMotion: reduceMotion,
            windowOpacity: windowOpacity,
            tabOpacity: tabOpacity,
            completion: completion
        )
    }

    /// Drop the overlay. The in-flight completion does not run.
    func cancel() {
        if running, runStats.ticks == 0, runStats.reason.isEmpty {
            runStats.reason = "link"
        }
        running = false
        onFinish = nil
        stopLink()
        removeOverlay()
    }

    /// Self-test reads whether the last hide started the funnel, then clears the flag.
    func consumeHidePlayed() -> Bool {
        let played = lastHidePlayed
        lastHidePlayed = false
        return played
    }

    /// Self-test reads the display-link record for the run that just finished, then clears it.
    func consumeRunStats() -> GenieRunStats {
        let stats = runStats
        runStats = GenieRunStats()
        return stats
    }

    /// Save hide frames at t = 0, 0.25, 0.50, and 0.75 under this position name.
    func beginPositionFrames(_ name: String) {
        positionName = name
    }

    func endPositionFrames() {
        positionName = nil
    }

    private func reverse(toHide: Bool, reduceMotion: Bool, completion: @escaping () -> Void) {
        hiding = toHide
        crossfading = reduceMotion
        poseStart = pose
        poseEnd = toHide ? CGFloat(1) : CGFloat(0)
        let distance = Double(abs(poseEnd - poseStart))
        let full: CFTimeInterval = reduceMotion ? Self.crossfade : (toHide ? Self.hideDuration : Self.showDuration)
        runDuration = Self.seconds(full * distance)
        startedAt = nil
        previousStamp = nil
        onFinish = completion
        if toHide { lastHidePlayed = true }
        if runDuration <= 0.0001 {
            pose = poseEnd
            finish()
        }
    }

    private func play(
        window: NSWindow,
        tab: NSRect,
        hiding: Bool,
        reduceMotion: Bool,
        windowOpacity: CGFloat,
        tabOpacity: CGFloat,
        completion: @escaping () -> Void
    ) {
        runStats = GenieRunStats()
        let screen = window.screen ?? NSScreen.main
        let frame = Self.overlayFrame(window: window.frame, tab: tab, screen: screen)
        guard frame.width > 1, frame.height > 1, window.frame.width > 1, window.frame.height > 1 else {
            giveUp(reason: "frame", window: window, hiding: hiding, completion: completion)
            return
        }
        guard let image = Self.captureWindow(window) else {
            giveUp(reason: "capture", window: window, hiding: hiding, completion: completion)
            return
        }
        let scale = max(window.screen?.backingScaleFactor ?? window.backingScaleFactor, CGFloat(1))
        if renderer == nil || abs(rendererScale - scale) > CGFloat(0.01) {
            renderer = GenieRenderer(scale: scale)
            rendererScale = scale
        }
        guard let renderer else {
            let reason = GenieRenderer.lastBootError.isEmpty ? "renderer" : GenieRenderer.lastBootError
            giveUp(reason: reason, window: window, hiding: hiding, completion: completion)
            return
        }
        guard renderer.upload(
            image,
            cornerRadius: Self.windowCornerRadius(window),
            pointWidth: window.frame.width
        ) else {
            giveUp(reason: "upload", window: window, hiding: hiding, completion: completion)
            return
        }
        snapshot = image
        guard let host = ensureOverlay(frame: frame), let metal = metalLayer else {
            giveUp(reason: "frame", window: window, hiding: hiding, completion: completion)
            return
        }

        self.hiding = hiding
        self.crossfading = reduceMotion
        self.contentRect = Self.local(window.frame, overlay: frame)
        self.windowRect = GenieChrome.padded(contentRect)
        self.tabRect = Self.local(tab, overlay: frame)
        self.overlayPointSize = frame.size
        self.windowOpacity = min(CGFloat(1), max(CGFloat(0), windowOpacity))
        self.tabOpacity = min(CGFloat(1), max(CGFloat(0), tabOpacity))
        self.onFinish = completion
        self.running = true
        self.pose = hiding ? CGFloat(0) : CGFloat(1)
        self.poseStart = pose
        self.poseEnd = hiding ? CGFloat(1) : CGFloat(0)
        let full: CFTimeInterval = reduceMotion ? Self.crossfade : (hiding ? Self.hideDuration : Self.showDuration)
        runDuration = Self.seconds(full)

        // On screen before the first drawable. Frame 0 is flushed before the real window goes away.
        // The link runs during that wait so its first irregular interval is not a measured frame,
        // and the real column grid is drawn once here so the clock does not build it.
        overlay?.alphaValue = CGFloat(1)
        overlay?.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        renderer.configure(metal, pointSize: frame.size)
        measuring = false
        startedAt = nil
        previousStamp = nil
        startClock(on: host, screen: overlay?.screen ?? screen)
        let explicit: Int? = reduceMotion ? 1 : nil
        if renderer.needsWarm(pointSize: frame.size) {
            let blank = GenieMesh.columns(window: windowRect, tab: tabRect, t: 0, columns: explicit, scale: renderer.scale)
            renderer.warm(blank, on: metal, pointSize: frame.size)
            CATransaction.flush()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawPose(sync: true)
        CATransaction.commit()
        CATransaction.flush()
        // The handoff frame waited on the window server. Animation frames must not, and
        // changing the flag inside the first clock callback was a one-frame hitch.
        metal.presentsWithTransaction = false
        let overlayShown = CACurrentMediaTime()
        window.alphaValue = CGFloat(0)
        window.orderOut(nil)
        let windowHidden = CACurrentMediaTime()
        runStats.handoffGapMs = (overlayShown - windowHidden) * 1000

        startedAt = nil
        previousStamp = nil
        measuringSince = CACurrentMediaTime()
        measuring = true
        if hiding { lastHidePlayed = true }
    }

    /// One metal window per screen size. Rebuilding it per position allocates a drawable
    /// and `nextDrawable` then blocks the main thread for a few hundred milliseconds.
    private func ensureOverlay(frame: NSRect) -> NSView? {
        if let overlay, let surface, let metalLayer, overlay.frame.size == frame.size {
            if overlay.frame != frame {
                overlay.setFrame(frame, display: false)
            }
            surface.frame = NSRect(origin: .zero, size: frame.size)
            metalLayer.frame = surface.bounds
            return surface
        }
        overlay?.orderOut(nil)
        let panel = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setFrame(frame, display: false)
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        let metal = CAMetalLayer()
        host.layer = metal
        host.layerContentsRedrawPolicy = .never
        panel.contentView = host
        metal.isOpaque = false
        metal.backgroundColor = nil
        metal.frame = host.bounds
        self.overlay = panel
        self.metalLayer = metal
        self.surface = host
        renderer?.invalidateWarm()
        return host
    }

    /// Display link from the on-screen host, plus a 60Hz timer so a silent link still draws.
    private func startClock(on host: NSView, screen: NSScreen?) {
        stopLink()
        sawLink = false
        let clock = GenieClock()
        clock.owner = self
        self.clock = clock
        if host.window != nil {
            let next = host.displayLink(target: clock, selector: #selector(GenieClock.step(_:)))
            next.add(to: .main, forMode: .common)
            next.isPaused = false
            link = next
        } else if let screen {
            let next = screen.displayLink(target: clock, selector: #selector(GenieClock.step(_:)))
            next.add(to: .main, forMode: .common)
            next.isPaused = false
            link = next
        }
        let timer = Timer(timeInterval: 1.0 / 60.0, target: clock, selector: #selector(GenieClock.pulse(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        pulse = timer
    }

    nonisolated fileprivate func advanceFromLink(target: CFTimeInterval, stamp: CFTimeInterval) {
        MainActor.assumeIsolated {
            self.advanceFromLinkOnMain(target: target, stamp: stamp)
        }
    }

    nonisolated fileprivate func advanceFromPulse(_ now: CFTimeInterval) {
        MainActor.assumeIsolated {
            self.advanceFromPulseOnMain(now)
        }
    }

    private func advanceFromLinkOnMain(target: CFTimeInterval, stamp: CFTimeInterval) {
        guard running else { return }
        sawLink = true
        // Callbacks during warmup are how the link settles. They are not animation frames.
        guard measuring else { return }
        let now = target > 1 ? target : (stamp > 1 ? stamp : CACurrentMediaTime())
        advance(now: now)
    }

    private func advanceFromPulseOnMain(_ now: CFTimeInterval) {
        guard running, measuring, !sawLink else { return }
        // Give the link a few vsyncs. A timer sample before that opens a fake long gap.
        if now - measuringSince < 0.12 { return }
        advance(now: now)
    }

    private func advance(now: CFTimeInterval) {
        guard running, now > 1 else { return }
        runStats.ticks += 1
        guard let startedAt else {
            self.startedAt = now
            self.previousStamp = now
            return
        }
        let dt = now - (previousStamp ?? now)
        previousStamp = now
        if dt > 0 {
            runStats.intervalsMs.append(dt * 1000)
        }
        let elapsed = max(0, now - startedAt)
        let raw: CGFloat = runDuration > 0 ? min(CGFloat(1), CGFloat(elapsed / runDuration)) : CGFloat(1)
        pose = poseStart + (poseEnd - poseStart) * raw
        drawPose()
        if raw >= 1 { finish() }
    }

    private func giveUp(reason: String, window: NSWindow, hiding: Bool, completion: () -> Void) {
        runStats.reason = reason
        let detail = GenieRenderer.lastBootDetail
        if detail.isEmpty {
            Self.noteSelfTest("skip \(reason)\n")
        } else {
            Self.noteSelfTest("skip \(reason) \(detail)\n")
        }
        if hiding {
            window.alphaValue = CGFloat(0)
            window.orderOut(nil)
        }
        completion()
    }

    private func finish() {
        guard running else { return }
        running = false
        stopLink()
        runStats.finished = true
        let done = onFinish
        onFinish = nil
        if hiding {
            // Drop the overlay and show the tab before the readback. The capture stays off the
            // display link, and the self-test reads stats only after this returns to the run loop.
            let shot = snapshot
            let name = positionName
            removeOverlay()
            done?()
            if Self.savesFrames, let name {
                savePositionSamples(name, snapshot: shot)
            }
        } else {
            // The caller orders the real window in. Drop the overlay in the same turn.
            done?()
            removeOverlay()
            CATransaction.flush()
        }
    }

    private func drawPose(sync: Bool = false) {
        guard let renderer, let metalLayer else { return }
        let amount = crossfading ? (CGFloat(1) - pose) : Self.tipFade(pose)
        let alpha = windowOpacity * amount + tabOpacity * (CGFloat(1) - amount)
        let scale = renderer.scale
        let mesh: [GenieColumn]
        if crossfading {
            mesh = GenieMesh.columns(window: windowRect, tab: tabRect, t: 0, columns: 1, scale: scale)
        } else {
            mesh = GenieMesh.columns(window: windowRect, tab: tabRect, t: pose, scale: scale)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.present(mesh, on: metalLayer, pointSize: overlayPointSize, opacity: alpha, sync: sync)
        CATransaction.commit()
    }

    private func savePositionSamples(_ name: String, snapshot shot: CGImage?) {
        guard let renderer else { return }
        let marks: [(CGFloat, String)] = [
            (CGFloat(0), "t00"),
            (CGFloat(0.25), "t25"),
            (CGFloat(0.50), "t50"),
            (CGFloat(0.75), "t75"),
        ]
        try? FileManager.default.createDirectory(at: Self.dumpDirectory, withIntermediateDirectories: true)
        if name == "left" {
            let text = GenieMesh.dump(window: windowRect, tab: tabRect)
            try? Data(text.utf8).write(to: Self.dumpDirectory.appendingPathComponent("mesh.txt"))
        }
        for mark in marks {
            let mesh = GenieMesh.columns(window: windowRect, tab: tabRect, t: mark.0, scale: renderer.scale)
            // t = 0 is compared with the snapshot at full opacity. Later frames keep the genie fade.
            let alpha: CGFloat
            if mark.0 <= 0 {
                alpha = CGFloat(1)
            } else {
                let amount = Self.tipFade(mark.0)
                alpha = windowOpacity * amount + tabOpacity * (CGFloat(1) - amount)
            }
            let corner: CGRect? = mark.0 <= 0 ? contentRect : nil
            guard let rendered = renderer.renderOffscreen(mesh, pointSize: overlayPointSize, opacity: alpha, corner: corner) else { continue }
            runStats.whiteOutside += rendered.whiteOutside
            if abs(mark.0 - CGFloat(0.5)) < CGFloat(0.001) {
                runStats.partialAlpha = rendered.partialAlpha
                runStats.stairJump = rendered.stairJump
            }
            if mark.0 <= 0 {
                runStats.cornerAlpha = rendered.cornerAlpha
                runStats.shadowAlpha = rendered.shadowAlpha
                if let shot {
                    writePNG(shot, name: "\(name)-snapshot.png")
                    let match = GenieRenderer.orientationMatch(
                        snapshot: shot,
                        rendered: rendered.image
                    )
                    runStats.t0Samples = match.samples
                    // 1 means the upright pose did not match. The log prints the pose that did.
                    runStats.t0Mismatch = match.samples > 0 && match.upright == 0 ? 1 : 0
                    runStats.t0FlippedMismatch = match.flipped
                    Self.noteSelfTest("\(name) t0 samples=\(match.samples) upright=\(match.upright) flipped=\(match.flipped) corner=\(rendered.cornerAlpha) shadow=\(rendered.shadowAlpha)\n")
                }
            }
            writePNG(rendered.image, name: "\(name)-\(mark.1).png")
            if mark.1 != "t00", let crop = rendered.crop {
                writePNG(crop, name: "\(name)-\(mark.1)-crop.png")
            }
            runStats.samplesSaved += 1
        }
        if runStats.partialAlpha >= 0 {
            Self.noteSelfTest("\(name) edge=\(runStats.partialAlpha) stair=\(runStats.stairJump)\n")
        }
        if name == "left" {
            let uprightFlag = runStats.t0Samples > 0 && runStats.t0Mismatch == 0 ? 1 : 0
            let extra = "t0 upright=\(uprightFlag) flipped=\(runStats.t0FlippedMismatch) samples=\(runStats.t0Samples)\ncorner=\(runStats.cornerAlpha)\nshadow=\(runStats.shadowAlpha)\nedge=\(runStats.partialAlpha)\nstair=\(runStats.stairJump)\n"
            if let data = extra.data(using: .utf8) {
                let url = Self.dumpDirectory.appendingPathComponent("mesh.txt")
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            }
        }
    }

    /// The system window clips to its own curve. `cacheDisplay` often fills that curve with
    /// opaque pixels, so the mesh keeps a 16pt corner when the layer does not report one.
    private static func windowCornerRadius(_ window: NSWindow) -> CGFloat {
        var view: NSView? = window.contentView
        while let current = view {
            if let radius = current.layer?.cornerRadius, radius > 1 { return radius }
            view = current.superview
        }
        return 16
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        pulse?.invalidate()
        pulse = nil
        clock = nil
    }

    private func removeOverlay() {
        overlay?.orderOut(nil)
        snapshot = nil
    }

    /// 1 until the last 6% of the tuck, then down to 0 so the overlay meets the tab's opacity.
    private static func tipFade(_ t: CGFloat) -> CGFloat {
        let start = CGFloat(0.94)
        if t <= start { return 1 }
        if t >= 1 { return 0 }
        return (CGFloat(1) - t) / (CGFloat(1) - start)
    }

    private static func seconds(_ base: CFTimeInterval) -> CFTimeInterval {
        ProcessInfo.processInfo.environment["TOMAT_GENIE_SLOW"] == "1" ? base * 5 : base
    }

    /// Stable for every position on a screen, so the metal drawable is not resized mid-test.
    private static func overlayFrame(window: NSRect, tab: NSRect, screen: NSScreen?) -> NSRect {
        guard let screen else {
            return window.union(tab).insetBy(dx: CGFloat(-4), dy: CGFloat(-4))
        }
        var frame = screen.frame
        if !frame.intersects(window) { frame = frame.union(window) }
        if !frame.intersects(tab) { frame = frame.union(tab) }
        return frame
    }

    /// Screen points (origin bottom-left) into the overlay, which is not flipped.
    private static func local(_ rect: CGRect, overlay: CGRect) -> CGRect {
        CGRect(
            x: rect.minX - overlay.minX,
            y: rect.minY - overlay.minY,
            width: rect.width,
            height: rect.height
        )
    }

    /// `cacheDisplay` on the content view's superview. That view is not the flipped theme frame,
    /// and the bitmap is not flipped again. No screen-capture permission.
    private static func captureWindow(_ window: NSWindow) -> CGImage? {
        window.displayIfNeeded()
        guard let content = window.contentView else { return nil }
        let view = content.superview ?? content
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        if let rep = view.bitmapImageRepForCachingDisplay(in: bounds) {
            view.cacheDisplay(in: bounds, to: rep)
            if let image = rep.cgImage { return image }
            var proposed = NSRect(x: 0, y: 0, width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
            if let image = rep.cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
                return image
            }
        }
        let scale = max(window.backingScaleFactor, CGFloat(1))
        return snapshotView(view, scale: scale)
    }

    /// `layer.render(in:)` with the context flipped once (translate by height, scale y by -1)
    /// so the top of the view is the top row of the image. Settings theme previews use this.
    static func snapshotView(_ view: NSView, scale: CGFloat) -> CGImage? {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return nil }
        let safeScale = max(scale, CGFloat(1))
        let pixelsWide = Int(ceil(Double(bounds.width * safeScale)))
        let pixelsHigh = Int(ceil(Double(bounds.height * safeScale)))
        guard pixelsWide > 0, pixelsHigh > 0 else { return nil }
        guard let context = CGContext(
            data: nil,
            width: pixelsWide,
            height: pixelsHigh,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(pixelsHigh))
        context.scaleBy(x: safeScale, y: -safeScale)
        layer.render(in: context)
        return context.makeImage()
    }

    // MARK: - Self-test log

    private static let dumpDirectory = URL(fileURLWithPath: "/tmp/tomat-genie", isDirectory: true)

    static func prepareSelfTestOutput() {
        guard diagnosticsEnabled else { return }
        try? FileManager.default.removeItem(at: dumpDirectory)
        try? FileManager.default.createDirectory(at: dumpDirectory, withIntermediateDirectories: true)
    }

    static func noteSelfTest(_ text: String) {
        guard diagnosticsEnabled else { return }
        appendLog(text)
    }

    private func writePNG(_ image: CGImage, name: String) {
        let url = Self.dumpDirectory.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    private static func appendLog(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: dumpDirectory, withIntermediateDirectories: true)
        let url = dumpDirectory.appendingPathComponent("log.txt")
        if FileManager.default.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            do {
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                return
            }
        } else {
            try? data.write(to: url)
        }
    }
}

/// Not `@MainActor`. The display link and the backup timer both call this.
/// An `@objc` method on the animator itself was isolated, and the link never arrived.
final class GenieClock: NSObject {
    nonisolated(unsafe) weak var owner: GenieAnimator?

    @objc func step(_ link: CADisplayLink) {
        owner?.advanceFromLink(target: link.targetTimestamp, stamp: link.timestamp)
    }

    @objc func pulse(_ timer: Timer) {
        owner?.advanceFromPulse(CACurrentMediaTime())
    }
}
