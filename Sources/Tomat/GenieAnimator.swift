import AppKit
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

/// Dock-style genie into the side tab, built from public AppKit only.
///
/// One snapshot is sliced into vertical columns. A display link moves those
/// columns, and a shape-layer mask cuts them to the smooth funnel so the edge
/// is a vector curve rather than the columns' flat tops. The overlay is ordered
/// in and its first frame is drawn before the real window is ordered out, in
/// the same turn. A hide leaves the real window ordered out.
@MainActor
final class GenieAnimator {
    /// Vertical columns. Travel is horizontal, toward the tab on the right edge.
    /// Fine enough that minification stays soft; the mask, not the column count, draws the edge.
    static let columnCount = 120
    /// Short travel, both directions. A far window adds `farExtra` (never past ~0.6s).
    /// Open uses the same length so it is the hide played backwards.
    static let hideDuration: CFTimeInterval = 0.5
    static let showDuration: CFTimeInterval = 0.5
    /// Added across `shortTravel`...`farTravel`. 0.5s beside the tab, 0.6s from the far edge.
    private static let farExtra: CFTimeInterval = 0.10
    private static let shortTravel: CGFloat = 240
    private static let farTravel: CGFloat = 1200
    static let crossfade: CFTimeInterval = 0.2
    /// First portion of the tuck: the window stays put and the near edge necks toward the tab.
    private static let phaseBendEnd: CGFloat = 0.40
    /// How far the near edge may creep toward the tab during the bend, in points.
    private static let maxCreep: CGFloat = 28
    /// How far each column sticks out past the curve, so the mask cuts the edge and the column's flat end never shows.
    private static let maskBleed: CGFloat = 8
    /// Pose at which the funnel starts dissolving into the real side tab. Last 6% only.
    private static let tipFadeStart: CGFloat = 0.94
    /// Room around the window and the tab for the shadow blur. The layers stay this size, not screen size.
    private static let shadowPad: CGFloat = 28

    private var overlay: NSWindow?
    private var link: CADisplayLink?
    private var columns: [CALayer] = []
    private var fadeLayer: CALayer?
    /// Holds the columns. Masked by `outline`. Only as big as the genie, not the screen.
    private var sheet: CALayer?
    private var outline: CAShapeLayer?
    /// Shadow drawn from the outline path, behind the columns. Not a pixel shadow of the masked sheet.
    private var shadowShape: CAShapeLayer?
    /// Host of the columns and the shadow. Its opacity is the window/tab fade, so both scale together.
    private var hostLayer: CALayer?
    /// Intact snapshot, shown only until the first display-link tick. Covers the handoff if the
    /// column tree is not on the screen yet. Removed while the pose is still the window.
    private var holdLayer: CALayer?
    /// Shared chrome opacity for this run. The window's alpha is 0 while we capture, so these are passed in.
    private var windowOpacity: CGFloat = 1
    private var tabOpacity: CGFloat = 1
    private var windowRect = CGRect.zero
    private var tabRect = CGRect.zero
    /// Column and path coordinates are local to the sheet. This is the sheet's origin in the overlay.
    private var stageOrigin = CGPoint.zero
    /// Self-test captures this rect, not the full overlay.
    private var captureRect = CGRect.zero
    /// Reused across ticks so the outline sample does not allocate.
    private var sampleBuffer: [Edge] = []
    /// Window corner radius used on whichever end of the funnel is still the window's shape.
    private var cornerRadius: CGFloat = 16
    private var hiding = true
    private var crossfading = false
    private var runDuration: CFTimeInterval = GenieAnimator.hideDuration
    /// Latched from `CADisplayLink.targetTimestamp` on the first tick.
    private var startedAt: CFTimeInterval?
    /// Previous tick's target timestamp, so the log can show the gap between frames.
    private var previousStamp: CFTimeInterval?
    private var running = false
    /// A hide that started the funnel, not a capture miss that only ordered the window out.
    private(set) var lastHidePlayed = false
    /// Overlay first-frame time minus `orderOut`, in milliseconds. Negative means the overlay was drawn first.
    /// NaN when this hide never reached that handoff.
    private(set) var lastHideGapMs = Double.nan
    /// Longest display-link gap in the run that just played, in milliseconds.
    private(set) var lastMaxFrameMs: Double = 0
    /// Window-center to tab-center distance for the run that just played, in points.
    private(set) var lastTravelDistance: CGFloat = 0
    /// Duration of the run that just played, in seconds (already scaled, including the slow-motion multiplier).
    private(set) var lastRunDuration: CFTimeInterval = 0
    /// `TOMAT_GENIE_SELFTEST` position tag. Mid-frames land in `/tmp/tomat-genie/<name>-t25.png` and the same for 50 and 75.
    private var positionName: String?
    private var savedQuarter = false
    private var savedHalf = false
    private var savedThreeQuarter = false
    private var onFinish: (() -> Void)?
    /// Frame dumps. Off when timing mode is on, so the bitmap copy cannot skew the clock.
    private let dumpFrames: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["TOMAT_GENIE_TIMING"] != "1" && env["TOMAT_GENIE_SELFTEST"] == "1"
    }()
    /// `TOMAT_GENIE_TIMING=1` runs the same hide/open and logs frame gaps only.
    private let timingOnly = ProcessInfo.processInfo.environment["TOMAT_GENIE_TIMING"] == "1"
    private var dumpTick = 0
    private var dumpLabel = "hide"
    /// Frame gaps for the timing summary. Reserved before the display link starts.
    private var tickDts: [CFTimeInterval] = []
    /// One pixel, in points, so neighboring columns overlap instead of leaving a dark gap.
    private var seam: CGFloat = 0
    /// PNG encoding stays off the display-link callback.
    private static let encodeQueue = DispatchQueue(label: "tomat.genie.png", qos: .utility)

    /// Either diagnostic launch: hide, then open, then quit.
    static var diagnosticsEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["TOMAT_GENIE_SELFTEST"] == "1" || env["TOMAT_GENIE_TIMING"] == "1"
    }

    private var logs: Bool { timingOnly || dumpFrames }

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
        // A stuck run used to return here and leave the window on screen.
        if running { cancel() }
        lastHidePlayed = false
        lastHideGapMs = Double.nan
        lastMaxFrameMs = 0
        guard let shot = Self.capture(window) else {
            if logs { Self.appendLog("hide capture failed\n") }
            window.alphaValue = CGFloat(0)
            window.orderOut(nil)
            completion()
            return
        }
        play(
            shot: shot,
            window: window,
            tab: tab,
            hiding: true,
            reduceMotion: reduceMotion,
            windowOpacity: windowOpacity,
            tabOpacity: tabOpacity,
            completion: completion
        )
    }

    /// Reverse of `hide`. The window must already be ordered in at alpha 0 and laid out;
    /// this snapshots that frame, animates from the tab, then calls `completion` and
    /// removes the overlay in the same turn so the real window can be shown without a flicker.
    func show(
        window: NSWindow,
        from tab: NSRect,
        reduceMotion: Bool,
        windowOpacity: CGFloat,
        tabOpacity: CGFloat,
        completion: @escaping () -> Void
    ) {
        guard !running else { return }
        lastMaxFrameMs = 0
        window.displayIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        guard let shot = Self.capture(window) else {
            if logs { Self.appendLog("open capture failed\n") }
            completion()
            return
        }
        play(
            shot: shot,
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
        running = false
        onFinish = nil
        stopLink()
        removeOverlay()
    }

    // MARK: - Playback

    private struct Shot {
        let image: CGImage
        let scale: CGFloat
    }

    private func play(
        shot: Shot,
        window: NSWindow,
        tab: NSRect,
        hiding: Bool,
        reduceMotion: Bool,
        windowOpacity: CGFloat,
        tabOpacity: CGFloat,
        completion: @escaping () -> Void
    ) {
        let screen = Self.screenBounds(window: window, tab: tab)
        guard screen.width > 1, screen.height > 1, window.frame.width > 1, window.frame.height > 1 else {
            if logs { Self.appendLog(hiding ? "hide skipped: empty frame\n" : "open skipped: empty frame\n") }
            if hiding {
                window.alphaValue = CGFloat(0)
                window.orderOut(nil)
            }
            completion()
            return
        }

        let panel = NSPanel(
            contentRect: screen,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.setFrame(screen, display: false)

        let host = GenieSurface(frame: NSRect(origin: .zero, size: panel.frame.size))
        host.wantsLayer = true
        host.layerContentsRedrawPolicy = .never
        panel.contentView = host
        guard let hostLayer = host.layer else {
            if logs { Self.appendLog(hiding ? "hide skipped: no layer\n" : "open skipped: no layer\n") }
            if hiding {
                window.alphaValue = CGFloat(0)
                window.orderOut(nil)
            }
            completion()
            return
        }
        hostLayer.isGeometryFlipped = false
        hostLayer.backgroundColor = NSColor.clear.cgColor
        hostLayer.isOpaque = false
        hostLayer.masksToBounds = false
        hostLayer.shadowOpacity = 0
        hostLayer.borderWidth = 0
        hostLayer.shouldRasterize = false
        Self.suppressActions(hostLayer)

        let localWindow = Self.viewRect(window.frame, overlayFrame: panel.frame, flipped: host.isFlipped, viewHeight: host.bounds.height)
        let localTab = Self.viewRect(tab, overlayFrame: panel.frame, flipped: host.isFlipped, viewHeight: host.bounds.height)

        self.hiding = hiding
        self.crossfading = reduceMotion
        self.windowRect = localWindow
        self.tabRect = localTab
        self.cornerRadius = Self.cornerRadius(of: window)
        self.windowOpacity = min(CGFloat(1), max(CGFloat(0), windowOpacity))
        self.tabOpacity = min(CGFloat(1), max(CGFloat(0), tabOpacity))
        self.hostLayer = hostLayer
        self.onFinish = completion
        self.running = true
        let dx = tab.midX - window.frame.midX
        let dy = tab.midY - window.frame.midY
        let distance = (dx * dx + dy * dy).squareRoot()
        lastTravelDistance = distance
        let travel = Self.travelSeconds(hiding: hiding, distance: distance)
        runDuration = Self.seconds(reduceMotion ? Self.crossfade : travel)
        lastRunDuration = runDuration
        lastMaxFrameMs = 0
        seam = CGFloat(1) / max(shot.scale, CGFloat(1))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reduceMotion {
            let layer = Self.imageLayer(shot.image, scale: shot.scale, rect: localWindow)
            hostLayer.addSublayer(layer)
            fadeLayer = layer
            columns = []
            sheet = nil
            outline = nil
            shadowShape = nil
            captureRect = localWindow
            layer.opacity = hiding ? 1 : 0
            // Hide starts on the window, open starts on the tab. The fade pose is how much of the window image is showing.
            applyChromeOpacity(imageAmount: hiding ? CGFloat(1) : CGFloat(0))
        } else {
            fadeLayer = nil
            let stage = stageRect(in: hostLayer.bounds)
            stageOrigin = stage.origin
            captureRect = stage
            let maxSamples = Int(ceil(Double(stage.width / 2))) + 4
            if sampleBuffer.capacity < maxSamples {
                sampleBuffer.reserveCapacity(maxSamples)
            }
            let sheet = CALayer()
            sheet.frame = stage
            sheet.isOpaque = false
            sheet.masksToBounds = false
            sheet.shouldRasterize = false
            sheet.allowsGroupOpacity = false
            Self.suppressActions(sheet)
            let mask = CAShapeLayer()
            mask.frame = sheet.bounds
            mask.fillColor = NSColor.black.cgColor
            mask.contentsScale = shot.scale
            mask.shouldRasterize = false
            Self.suppressActions(mask)
            sheet.mask = mask
            let shadow = CAShapeLayer()
            shadow.frame = stage
            shadow.fillColor = NSColor.clear.cgColor
            shadow.shadowColor = NSColor.black.cgColor
            shadow.shadowRadius = 12
            shadow.shadowOffset = CGSize(width: 0, height: -3)
            shadow.shadowOpacity = 0
            shadow.masksToBounds = false
            shadow.shouldRasterize = false
            Self.suppressActions(shadow)
            hostLayer.addSublayer(shadow)
            // Hide only. Pose 0 is the window, so this picture matches the columns. Open starts
            // on the tab; a full-window hold there would flash the window at the start of the restore.
            if hiding {
                let hold = Self.imageLayer(shot.image, scale: shot.scale, rect: localWindow)
                hostLayer.addSublayer(hold)
                self.holdLayer = hold
            }
            hostLayer.addSublayer(sheet)
            self.sheet = sheet
            self.outline = mask
            self.shadowShape = shadow
            columns = Self.makeColumns(shot.image, scale: shot.scale, count: Self.columnCount)
            for column in columns { sheet.addSublayer(column) }
            applyPose(hiding ? CGFloat(0) : CGFloat(1))
        }
        hostLayer.isGeometryFlipped = false
        CATransaction.commit()
        // The first pose is already in the layer tree. Draw it into the overlay and put that
        // window on screen before the real one leaves. Screen updates stay off until this turn
        // ends, so the two changes land on the same refresh. An ordered-out window can lose its
        // screen, so the self-test rects are read first.
        let dumpedWindow = window.frame
        let dumpedScreen = (window.screen ?? NSScreen.main)?.frame ?? .zero
        window.disableScreenUpdatesUntilFlush()
        panel.disableScreenUpdatesUntilFlush()
        panel.alphaValue = CGFloat(1)
        panel.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        hostLayer.layoutIfNeeded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let imageAmount: CGFloat = reduceMotion ? (hiding ? CGFloat(1) : CGFloat(0)) : Self.tipFade(hiding ? CGFloat(0) : CGFloat(1))
        applyChromeOpacity(imageAmount: imageAmount)
        CATransaction.commit()
        host.needsDisplay = true
        host.display()
        panel.display()
        CATransaction.flush()
        let overlayShownAt = CACurrentMediaTime()
        window.alphaValue = CGFloat(0)
        window.orderOut(nil)
        let windowHiddenAt = CACurrentMediaTime()
        if hiding {
            lastHideGapMs = (overlayShownAt - windowHiddenAt) * 1000
        }
        CATransaction.flush()

        overlay = panel
        startedAt = nil
        previousStamp = nil
        dumpLabel = hiding ? "hide" : "open"
        if dumpFrames {
            beginDump(shot: shot, windowFrame: dumpedWindow, screenFrame: dumpedScreen, tab: tab, panel: panel, hiding: hiding)
        }
        if timingOnly {
            tickDts.removeAll(keepingCapacity: true)
            if tickDts.capacity < 512 { tickDts.reserveCapacity(512) }
        }
        // One link only. A second link, or the same link in both .default and .common, fires twice per frame.
        stopLink()
        // macOS has no CADisplayLink(target:selector:). The view vends it (macOS 14+; deployment is 15).
        let link = host.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        if hiding { lastHidePlayed = true }
    }

    /// Self-test: save hide frames at t = 0.25, 0.50, and 0.75 under this position name.
    func beginPositionFrames(_ name: String) {
        positionName = name
        savedQuarter = false
        savedHalf = false
        savedThreeQuarter = false
    }

    /// Stop naming mid-frames. The next genie keeps the every-third-tick dump, if that dump is on.
    func endPositionFrames() {
        positionName = nil
    }

    /// Self-test reads whether the last hide started the funnel, then clears the flag.
    func consumeHidePlayed() -> Bool {
        let played = lastHidePlayed
        lastHidePlayed = false
        return played
    }

    @objc private func step(_ link: CADisplayLink) {
        guard running, link === self.link else { return }
        // targetTimestamp is the time this frame will be shown. timestamp is the previous frame,
        // and CACurrentMediaTime is whenever the callback happened to run.
        let now = link.targetTimestamp
        guard now > 1 else { return }
        guard let startedAt else {
            self.startedAt = now
            self.previousStamp = now
            releaseHoldLayer()
            if dumpFrames, positionName == nil {
                let pose = crossfading ? (hiding ? CGFloat(1) : CGFloat(0)) : (hiding ? CGFloat(0) : CGFloat(1))
                recordDump(dt: 0, raw: CGFloat(0), eased: CGFloat(0), pose: pose)
            }
            return
        }
        let dt = now - (previousStamp ?? now)
        previousStamp = now
        let elapsed = max(0, now - startedAt)
        let raw = runDuration > 0 ? min(CGFloat(1), CGFloat(elapsed / runDuration)) : CGFloat(1)
        let pose: CGFloat
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if crossfading {
            let eased = Self.ease(raw)
            pose = hiding ? (CGFloat(1) - eased) : eased
            fadeLayer?.opacity = Float(pose)
            applyChromeOpacity(imageAmount: pose)
        } else {
            // Linear clock. Bend and slide carry their own curves, and open is that motion backwards.
            pose = hiding ? raw : (CGFloat(1) - raw)
            applyPose(pose)
        }
        CATransaction.commit()
        if timingOnly {
            tickDts.append(dt)
        } else if dumpFrames {
            if positionName != nil {
                capturePositionFrame(raw: raw)
            } else {
                let travel = crossfading ? pose : Self.easeInTravel(Self.segment(pose, from: Self.phaseBendEnd, to: CGFloat(1)))
                recordDump(dt: dt, raw: raw, eased: travel, pose: pose)
            }
        }
        if logs {
            let ms = dt * 1000
            if ms.isFinite, ms > lastMaxFrameMs { lastMaxFrameMs = ms }
        }
        if raw >= 1 { finish() }
    }

    private func finish() {
        guard running else { return }
        running = false
        stopLink()
        let done = onFinish
        onFinish = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hiding {
            // Stay ordered out. The caller must not put the window back.
            removeOverlay()
            done?()
        } else {
            // Show the real window and drop the overlay before the next frame.
            done?()
            overlay?.alphaValue = CGFloat(0)
            removeOverlay()
        }
        CATransaction.commit()
        if timingOnly { reportTiming() }
        // The self-test quits as soon as the open finishes. Wait until the PNGs land, but only
        // after the display link is gone so this wait cannot bunch up the animation.
        if dumpFrames {
            Self.encodeQueue.sync {}
        }
    }

    private func releaseHoldLayer() {
        holdLayer?.removeFromSuperlayer()
        holdLayer = nil
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    private func removeOverlay() {
        overlay?.orderOut(nil)
        overlay?.contentView?.layer?.sublayers = nil
        overlay = nil
        columns = []
        releaseHoldLayer()
        fadeLayer = nil
        sheet = nil
        outline = nil
        shadowShape = nil
        hostLayer = nil
    }

    // MARK: - Pose

    /// One sample of the funnel. `x` is the vertical line, `top` and `bottom` are the curve.
    private struct Edge {
        var x: CGFloat
        var top: CGFloat
        var bottom: CGFloat
    }

    /// `t` is 0 at the window and 1 inside the tab. Phase 1 bends the near edge; phase 2 slides in.
    /// Columns run past the curve; the shape mask is the edge the user sees.
    private func applyPose(_ t: CGFloat) {
        let clamped = min(CGFloat(1), max(CGFloat(0), t))
        let count = columns.count
        if count > 0 {
            let n = CGFloat(count)
            for index in 0..<count {
                let leftU = CGFloat(index) / n
                let rightU = CGFloat(index + 1) / n
                let midU = (CGFloat(index) + CGFloat(0.5)) / n
                let left = edge(u: leftU, t: clamped)
                let right = edge(u: rightU, t: clamped)
                let mid = edge(u: midU, t: clamped)
                let width = max(right.x - left.x, CGFloat(0.5))
                let drawn = width + seam
                let height = max(mid.top - mid.bottom, CGFloat(0.5))
                let column = columns[index]
                column.bounds = CGRect(x: 0, y: 0, width: drawn, height: height + Self.maskBleed * 2)
                column.position = CGPoint(
                    x: left.x + width / 2 - stageOrigin.x,
                    y: (mid.top + mid.bottom) / 2 - stageOrigin.y
                )
                // The extra height is stretched edge pixels, so the mask can cut the curve without scaling the picture.
                let pad = Self.maskBleed / height
                let unit = CGFloat(1) / n
                column.contentsRect = CGRect(x: CGFloat(index) * unit, y: -pad, width: unit, height: CGFloat(1) + pad * 2)
            }
        }
        let path = outlinePath(t: clamped)
        outline?.path = path
        shadowShape?.path = path
        shadowShape?.shadowPath = path
        // The shadow eases off across the whole tuck. The pixels dissolve only in the last 6%, into the tab.
        let fade = Self.tipFade(clamped)
        shadowShape?.shadowOpacity = Float(CGFloat(0.25) * (CGFloat(1) - clamped))
        sheet?.opacity = Float(fade)
        // Host opacity covers the columns and the shadow, and follows the same dissolve toward the tab.
        applyChromeOpacity(imageAmount: fade)
    }

    /// `imageAmount` is 1 on the window and 0 on the tab. One opacity on the host scales the columns and the shadow together.
    private func applyChromeOpacity(imageAmount: CGFloat) {
        let amount = min(CGFloat(1), max(CGFloat(0), imageAmount))
        let alpha = windowOpacity * amount + tabOpacity * (CGFloat(1) - amount)
        hostLayer?.opacity = Float(min(CGFloat(1), max(CGFloat(0), alpha)))
    }

    /// `u` is 0 at the far (left) edge and 1 on the side toward the tab.
    /// `t` is 0 on the window and 1 inside the tab. Open plays the same curve backwards.
    ///
    /// Phase 1 (t = 0...0.40): x stays on the window, apart from a few points of creep at the
    /// near edge. That edge necks down to the tab's height and bends toward the tab's y.
    /// Phase 2: the shape streams into the tab. X travel is a strong ease-in. The near edge
    /// leads a little, and the width is capped at the window's width so the funnel cannot
    /// stretch across the gap. Vertical shear is capped so a row stays close to horizontal;
    /// the whole shape translates to the tab's y instead of shearing into a diagonal.
    private func edge(u: CGFloat, t: CGFloat) -> Edge {
        let uu = min(CGFloat(1), max(CGFloat(0), u))
        let tt = min(CGFloat(1), max(CGFloat(0), t))
        let bend = Self.easeOutBend(Self.segment(tt, from: CGFloat(0), to: Self.phaseBendEnd))
        let slide = Self.easeInTravel(Self.segment(tt, from: Self.phaseBendEnd, to: CGFloat(1)))
        let neck = Self.neckCurve(uu)

        let farX = Self.lerp(windowRect.minX, tabRect.minX, slide)
        let nearCreep = Self.directedCreep(from: windowRect.maxX, to: tabRect.maxX, amount: bend)
        let nearStart = windowRect.maxX + nearCreep
        var nearX = Self.lerp(nearStart, tabRect.maxX, Self.leadSlide(slide))
        var leftX = farX
        let minSpan = max(tabRect.width, CGFloat(1))
        if nearX < leftX + minSpan { nearX = leftX + minSpan }
        let maxWidth = max(windowRect.width, tabRect.width) + Self.maxCreep
        if nearX - leftX > maxWidth { leftX = nearX - maxWidth }
        let x = Self.lerp(leftX, nearX, uu)

        let dstH = max(tabRect.height, CGFloat(0.5))
        let phase1H = Self.lerp(windowRect.height, dstH, bend * neck)
        let height = max(Self.lerp(phase1H, dstH, slide), CGFloat(0.5))

        let travelY = Self.lerp(windowRect.midY, tabRect.midY, slide)
        var offset = (tabRect.midY - windowRect.midY) * bend * neck
        let shear = min(Self.skewLimit(windowHeight: windowRect.height), max(windowRect.width, CGFloat(1)) * CGFloat(0.22))
        if offset > shear { offset = shear }
        if offset < -shear { offset = -shear }
        let y = travelY + offset * (CGFloat(1) - slide)
        return Edge(x: x, top: y + height / 2, bottom: y - height / 2)
    }

    /// Smooth outline in the sheet's local coordinates. Sampled every ~2pt from the same curve
    /// as the columns, with the window's corner radius on an end that is still window-shaped.
    /// At t = 1 the path is the tab rect.
    private func outlinePath(t: CGFloat) -> CGPath {
        let left = edge(u: 0, t: t)
        let right = edge(u: 1, t: t)
        let span = max(right.x - left.x, CGFloat(1))
        let steps = max(Int(ceil(Double(span / 2))), 1)
        sampleBuffer.removeAll(keepingCapacity: true)
        if sampleBuffer.capacity < steps + 1 {
            sampleBuffer.reserveCapacity(steps + 1)
        }
        for i in 0...steps {
            sampleBuffer.append(edge(u: CGFloat(i) / CGFloat(steps), t: t))
        }
        var leftR = min(endRadius(height: left.top - left.bottom), (left.top - left.bottom) / 2, span / 2)
        var rightR = min(endRadius(height: right.top - right.bottom), (right.top - right.bottom) / 2, span / 2)
        if leftR + rightR > span, leftR + rightR > 0 {
            let scale = span / (leftR + rightR)
            leftR *= scale
            rightR *= scale
        }
        let topStart = left.x + leftR
        let topEnd = right.x - rightR
        let ox = stageOrigin.x
        let oy = stageOrigin.y
        let path = CGMutablePath()
        path.move(to: CGPoint(x: topStart - ox, y: left.top - oy))
        for pt in sampleBuffer where pt.x > topStart + 0.01 && pt.x < topEnd - 0.01 {
            path.addLine(to: CGPoint(x: pt.x - ox, y: pt.top - oy))
        }
        path.addLine(to: CGPoint(x: topEnd - ox, y: right.top - oy))
        if rightR > 0.5 {
            path.addArc(
                center: CGPoint(x: right.x - rightR - ox, y: right.top - rightR - oy),
                radius: rightR,
                startAngle: CGFloat.pi / 2,
                endAngle: 0,
                clockwise: true
            )
            path.addLine(to: CGPoint(x: right.x - ox, y: right.bottom + rightR - oy))
            path.addArc(
                center: CGPoint(x: right.x - rightR - ox, y: right.bottom + rightR - oy),
                radius: rightR,
                startAngle: 0,
                endAngle: -CGFloat.pi / 2,
                clockwise: true
            )
        } else {
            path.addLine(to: CGPoint(x: right.x - ox, y: right.bottom - oy))
        }
        for pt in sampleBuffer.reversed() where pt.x > topStart + 0.01 && pt.x < topEnd - 0.01 {
            path.addLine(to: CGPoint(x: pt.x - ox, y: pt.bottom - oy))
        }
        path.addLine(to: CGPoint(x: topStart - ox, y: left.bottom - oy))
        if leftR > 0.5 {
            path.addArc(
                center: CGPoint(x: left.x + leftR - ox, y: left.bottom + leftR - oy),
                radius: leftR,
                startAngle: -CGFloat.pi / 2,
                endAngle: -CGFloat.pi,
                clockwise: true
            )
            path.addLine(to: CGPoint(x: left.x - ox, y: left.top - leftR - oy))
            path.addArc(
                center: CGPoint(x: left.x + leftR - ox, y: left.top - leftR - oy),
                radius: leftR,
                startAngle: CGFloat.pi,
                endAngle: CGFloat.pi / 2,
                clockwise: true
            )
        } else {
            path.addLine(to: CGPoint(x: left.x - ox, y: left.top - oy))
        }
        path.closeSubpath()
        return path
    }

    /// Union of the window and the tab, plus room for the shadow. Clipped to the overlay.
    private func stageRect(in hostBounds: CGRect) -> CGRect {
        var stage = windowRect.union(tabRect).insetBy(dx: -Self.shadowPad, dy: -Self.shadowPad)
        let clipped = stage.intersection(hostBounds)
        if clipped.width > 2, clipped.height > 2 { stage = clipped }
        if stage.width < 2 || stage.height < 2 { return hostBounds }
        return stage
    }

    /// Full window radius while this end is still window-tall. Zero once it has reached the tab, so the tip lands on the tab rect.
    private func endRadius(height: CGFloat) -> CGFloat {
        let span = windowRect.height - tabRect.height
        let likeness: CGFloat
        if span.magnitude <= 1 {
            likeness = height >= windowRect.height - 0.5 ? 1 : 0
        } else {
            likeness = min(CGFloat(1), max(CGFloat(0), (height - tabRect.height) / span))
        }
        return cornerRadius * likeness
    }

    /// 1 until the last 6% of the tuck, then down to 0 so the funnel dissolves into the tab.
    private static func tipFade(_ t: CGFloat) -> CGFloat {
        if t <= tipFadeStart { return 1 }
        if t >= 1 { return 0 }
        return (1 - t) / (1 - tipFadeStart)
    }

    /// Theme-frame layers usually report 0; the window server does the clipping. 16pt matches the compact toolbar window.
    private static func cornerRadius(of window: NSWindow) -> CGFloat {
        var view: NSView? = window.contentView
        while let current = view {
            if let radius = current.layer?.cornerRadius, radius > 1 { return radius }
            view = current.superview
        }
        return 16
    }

    /// Flat on the far side of the window, then a neck into the edge that faces the tab.
    private static func neckCurve(_ u: CGFloat) -> CGFloat {
        let x = min(CGFloat(1), max(CGFloat(0), u))
        let shifted = (x - CGFloat(0.35)) / CGFloat(0.65)
        return smoothstep(shifted)
    }

    /// Points of motion from `src` toward `dst`, never more than `maxCreep`.
    private static func directedCreep(from src: CGFloat, to dst: CGFloat, amount: CGFloat) -> CGFloat {
        let delta = dst - src
        if amount <= 0 || delta == 0 { return 0 }
        let cap = min(abs(delta), maxCreep)
        let sign: CGFloat = delta > 0 ? CGFloat(1) : CGFloat(-1)
        return sign * cap * amount
    }

    /// Near edge runs slightly ahead of `slide` and still finishes at 1 with it.
    private static func leadSlide(_ slide: CGFloat) -> CGFloat {
        if slide <= 0 { return 0 }
        if slide >= 1 { return 1 }
        return CGFloat(pow(Double(slide), 0.65))
    }

    /// Largest vertical shear across the window during the bend, in points.
    private static func skewLimit(windowHeight: CGFloat) -> CGFloat {
        let cap = windowHeight * CGFloat(0.35)
        if cap < CGFloat(36) { return CGFloat(36) }
        if cap > CGFloat(96) { return CGFloat(96) }
        return cap
    }

    /// 0.5s when the window is already near the tab, up to 0.6s from the far side of the screen.
    private static func travelSeconds(hiding: Bool, distance: CGFloat) -> CFTimeInterval {
        let span = farTravel - shortTravel
        let t = span > CGFloat(1) ? min(CGFloat(1), max(CGFloat(0), (distance - shortTravel) / span)) : CGFloat(0)
        let base = hiding ? hideDuration : showDuration
        return base + farExtra * CFTimeInterval(t)
    }

    private static func segment(_ t: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        let span = end - start
        if span <= CGFloat(0.0001) { return t >= end ? 1 : 0 }
        if t <= start { return 0 }
        if t >= end { return 1 }
        return (t - start) / span
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    /// Reduce-motion crossfade. cubic-bezier(0.4, 0, 0.2, 1).
    private static func ease(_ x: CGFloat) -> CGFloat {
        unitBezier(x, x1: 0.4, y1: 0, x2: 0.2, y2: 1)
    }

    /// Bend: fast at first, then it settles. cubic-bezier(0.16, 1, 0.3, 1).
    private static func easeOutBend(_ x: CGFloat) -> CGFloat {
        unitBezier(x, x1: 0.16, y1: 1, x2: 0.3, y2: 1)
    }

    /// Slide into the tab: slow, then it rushes. Stronger ease-in than a plain ease.
    /// cubic-bezier(0.7, 0, 0.9, 0.3).
    private static func easeInTravel(_ x: CGFloat) -> CGFloat {
        unitBezier(x, x1: 0.7, y1: 0, x2: 0.9, y2: 0.3)
    }

    private static func unitBezier(_ x: CGFloat, x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat) -> CGFloat {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var t = x
        for _ in 0..<8 {
            let delta = bezier(t, c1: x1, c2: x2) - x
            if delta.magnitude < CGFloat(0.0001) { break }
            let slope = bezierSlope(t, c1: x1, c2: x2)
            if slope.magnitude < CGFloat(0.000001) { break }
            t = min(CGFloat(1), max(CGFloat(0), t - delta / slope))
        }
        if (bezier(t, c1: x1, c2: x2) - x).magnitude > CGFloat(0.001) {
            var lo = CGFloat(0)
            var hi = CGFloat(1)
            for _ in 0..<16 {
                let mid = (lo + hi) / 2
                if bezier(mid, c1: x1, c2: x2) < x { lo = mid } else { hi = mid }
            }
            t = (lo + hi) / 2
        }
        return bezier(t, c1: y1, c2: y2)
    }

    /// Cubic bezier component from (0,0) through controls `c1`, `c2` to (1,1).
    private static func bezier(_ t: CGFloat, c1: CGFloat, c2: CGFloat) -> CGFloat {
        let u = CGFloat(1) - t
        return (3 * u * u * t * c1) + (3 * u * t * t * c2) + (t * t * t)
    }

    private static func bezierSlope(_ t: CGFloat, c1: CGFloat, c2: CGFloat) -> CGFloat {
        let u = CGFloat(1) - t
        return (3 * u * u * c1) + (6 * u * t * (c2 - c1)) + (3 * t * t * (CGFloat(1) - c2))
    }

    private static func smoothstep(_ t: CGFloat) -> CGFloat {
        let x = min(CGFloat(1), max(CGFloat(0), t))
        return x * x * (3 - 2 * x)
    }

    private static func seconds(_ base: CFTimeInterval) -> CFTimeInterval {
        ProcessInfo.processInfo.environment["TOMAT_GENIE_SLOW"] == "1" ? base * 5 : base
    }

    // MARK: - Layers

    private static func makeColumns(_ image: CGImage, scale: CGFloat, count: Int) -> [CALayer] {
        let n = CGFloat(count)
        let unit = CGFloat(1) / n
        var layers: [CALayer] = []
        layers.reserveCapacity(count)
        for index in 0..<count {
            let layer = CALayer()
            layer.contents = image
            layer.contentsScale = scale
            layer.contentsGravity = .resize
            // Upright capture: y = 0 is the bottom of the window.
            layer.contentsRect = CGRect(x: CGFloat(index) * unit, y: CGFloat(0), width: unit, height: CGFloat(1))
            layer.anchorPoint = CGPoint(x: CGFloat(0.5), y: CGFloat(0.5))
            layer.magnificationFilter = .linear
            layer.minificationFilter = .linear
            layer.isOpaque = false
            layer.shouldRasterize = false
            Self.plainEdges(layer)
            Self.suppressActions(layer)
            layers.append(layer)
        }
        return layers
    }

    private static func imageLayer(_ image: CGImage, scale: CGFloat, rect: CGRect) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        layer.anchorPoint = CGPoint(x: CGFloat(0.5), y: CGFloat(0.5))
        layer.bounds = CGRect(x: 0, y: 0, width: rect.width, height: rect.height)
        layer.position = CGPoint(x: rect.midX, y: rect.midY)
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
        layer.isOpaque = false
        layer.shouldRasterize = false
        Self.plainEdges(layer)
        Self.suppressActions(layer)
        return layer
    }

    /// Core Animation's default action is a 0.25s implicit animation. NSNull in the actions
    /// dictionary tells it to leave the property alone. `setValue` is how Swift can store
    /// NSNull there; the typed dictionary only accepts CAAction.
    private static func suppressActions(_ layer: CALayer) {
        layer.setValue([
            "position": NSNull(),
            "bounds": NSNull(),
            "contentsRect": NSNull(),
            "path": NSNull(),
            "opacity": NSNull(),
            "shadowOpacity": NSNull(),
            "shadowPath": NSNull(),
        ] as [String: Any], forKey: "actions")
    }

    /// Soften the funnel's top and bottom. Left and right stay hard so the 1px overlap
    /// doesn't pick up a dark antialiased seam.
    private static func plainEdges(_ layer: CALayer) {
        layer.allowsEdgeAntialiasing = true
        layer.edgeAntialiasingMask = [.layerTopEdge, .layerBottomEdge]
        layer.shouldRasterize = false
        layer.shadowOpacity = 0
        layer.shadowRadius = 0
        layer.borderWidth = 0
        layer.masksToBounds = false
    }

    // MARK: - Snapshot and coordinates

    /// The hosting view's layer, not `cacheDisplay` on the theme frame. cacheDisplay redraws
    /// CoreText into a context whose flippedness doesn't match, so glyphs come out upside
    /// down while the layout stays put. The bitmap is not flipped again after this render.
    private static func capture(_ window: NSWindow) -> Shot? {
        window.displayIfNeeded()
        guard let view = window.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        if ProcessInfo.processInfo.environment["TOMAT_GENIE_SELFTEST"] == "1" {
            appendLog("capture: contentView.isFlipped \(view.isFlipped)\n")
        }
        let scale = max(window.screen?.backingScaleFactor ?? window.backingScaleFactor, CGFloat(1))
        guard let image = snapshotView(view, scale: scale) else { return nil }
        return Shot(image: image, scale: scale)
    }

    /// `layer.render(in:)` with the context flipped once (translate by height, scale y by -1)
    /// so the top of the view is the top row of the image.
    static func snapshotView(_ view: NSView, scale: CGFloat) -> CGImage? {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1,
              bounds.width.isFinite, bounds.height.isFinite else { return nil }
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return nil }
        let longest = max(bounds.width, bounds.height)
        guard longest > 0 else { return nil }
        // A theme that resized the window past a few thousand points still has to snapshot.
        var safeScale = max(scale, CGFloat(1))
        let maxEdge = CGFloat(4096)
        if longest * safeScale > maxEdge {
            safeScale = maxEdge / longest
        }
        guard safeScale.isFinite, safeScale > 0 else { return nil }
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

    /// The window ∪ the tab, plus shadow room, clipped to the displays that contain them.
    /// Not the whole screen: a full-screen panel is slow to back, so the first frames after
    /// `orderOut` used to be empty, and the mask then spanned that entire rect.
    private static func screenBounds(window: NSWindow, tab: NSRect) -> NSRect {
        let windowScreen = (window.screen ?? NSScreen.main)?.frame ?? window.frame
        let base: NSRect
        if Self.usable(window.frame) {
            base = Self.usable(tab) ? window.frame.union(tab) : window.frame
        } else if Self.usable(tab) {
            base = tab
        } else {
            return Self.usable(windowScreen) ? windowScreen : window.frame
        }
        var bounds = base.insetBy(dx: -shadowPad, dy: -shadowPad)
        var clip = CGRect.null
        for screen in NSScreen.screens {
            let frame = screen.frame
            guard Self.usable(frame), frame.intersects(base) else { continue }
            clip = clip.isNull ? frame : clip.union(frame)
        }
        if !Self.usable(clip), Self.usable(windowScreen) { clip = windowScreen }
        if Self.usable(clip) {
            let cropped = bounds.intersection(clip)
            if Self.usable(cropped) { bounds = cropped }
        }
        if Self.usable(bounds) { return bounds }
        return Self.usable(windowScreen) ? windowScreen : window.frame
    }

    /// A non-finite frame (a bad theme measure) must not become the overlay's size.
    private static func usable(_ rect: NSRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
            && rect.size.width > 1 && rect.size.height > 1
    }

    /// Screen points (origin bottom-left) into the overlay view. Subtracts the overlay frame origin.
    /// A flipped view measures y from its top; `GenieSurface` is not flipped.
    private static func viewRect(_ screenRect: NSRect, overlayFrame: NSRect, flipped: Bool, viewHeight: CGFloat) -> CGRect {
        let x = screenRect.minX - overlayFrame.minX
        let y = flipped
            ? viewHeight - (screenRect.maxY - overlayFrame.minY)
            : screenRect.minY - overlayFrame.minY
        return CGRect(x: x, y: y, width: screenRect.width, height: screenRect.height)
    }

    // MARK: - Self-test frames

    private static let dumpDirectory = URL(fileURLWithPath: "/tmp/tomat-genie", isDirectory: true)

    /// Clears a previous run's output. No-op unless a diagnostic env var is set.
    static func prepareSelfTestOutput() {
        guard diagnosticsEnabled else { return }
        try? FileManager.default.removeItem(at: dumpDirectory)
        try? FileManager.default.createDirectory(at: dumpDirectory, withIntermediateDirectories: true)
    }

    private func beginDump(shot: Shot, windowFrame: NSRect, screenFrame: NSRect, tab: NSRect, panel: NSWindow, hiding: Bool) {
        dumpTick = 0
        dumpLabel = hiding ? "hide" : "open"
        try? FileManager.default.createDirectory(at: Self.dumpDirectory, withIntermediateDirectories: true)
        let scale = max(panel.backingScaleFactor, CGFloat(1))
        Self.appendLog(
            """
            \(dumpLabel)
            window: \(Self.rectString(windowFrame))
            tab: \(Self.rectString(tab))
            overlay: \(Self.rectString(panel.frame))
            screen: \(Self.rectString(screenFrame))
            backingScale: \(String(format: "%.2f", Double(scale)))
            capture: \(Self.rectString(captureRect))

            """
        )
        writePNG(shot.image, name: hiding ? "snapshot-hide.png" : "snapshot-open.png")
    }

    /// Counts display-link ticks. Every third one copies the overlay; PNG encoding happens off this callback.
    /// `dt` is the gap since the previous target timestamp, in seconds.
    private func recordDump(dt: CFTimeInterval, raw: CGFloat, eased: CGFloat, pose: CGFloat) {
        dumpTick += 1
        Self.appendLog(String(
            format: "tick %d dt %.4f raw %.4f eased %.4f pose %.4f\n",
            dumpTick, dt, Double(raw), Double(eased), Double(pose)
        ))
        guard dumpTick % 3 == 0 else { return }
        renderOverlay(named: "\(dumpLabel)-\(String(format: "%03d", dumpTick / 3)).png")
    }

    /// One PNG when hide time crosses 0.25, 0.50, and 0.75. Encoding stays off this callback.
    private func capturePositionFrame(raw: CGFloat) {
        guard let positionName else { return }
        if !savedQuarter, raw >= CGFloat(0.25) {
            savedQuarter = true
            renderOverlay(named: "\(positionName)-t25.png")
        }
        if !savedHalf, raw >= CGFloat(0.50) {
            savedHalf = true
            renderOverlay(named: "\(positionName)-t50.png")
        }
        if !savedThreeQuarter, raw >= CGFloat(0.75) {
            savedThreeQuarter = true
            renderOverlay(named: "\(positionName)-t75.png")
        }
    }

    private func renderOverlay(named name: String) {
        guard let host = overlay?.contentView, let layer = host.layer else {
            Self.appendLog("tick \(dumpTick) render skipped: no layer\n")
            return
        }
        let rect = captureRect.width > 2 ? captureRect : host.bounds
        let scale = max(overlay?.backingScaleFactor ?? CGFloat(1), CGFloat(1))
        let pixelsWide = Int(ceil(Double(rect.width * scale)))
        let pixelsHigh = Int(ceil(Double(rect.height * scale)))
        guard pixelsWide > 0, pixelsHigh > 0 else { return }
        guard let context = CGContext(
            data: nil,
            width: pixelsWide,
            height: pixelsHigh,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Self.appendLog("tick \(dumpTick) render skipped: no context\n")
            return
        }
        // Point space, origin bottom-left, same as the unflipped overlay. Only the genie rect is copied.
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(NSColor(white: 0.5, alpha: 1).cgColor)
        context.fill(CGRect(origin: .zero, size: rect.size))
        context.translateBy(x: -rect.minX, y: -rect.minY)
        layer.render(in: context)
        guard let image = context.makeImage() else {
            Self.appendLog("tick \(dumpTick) render skipped: no image\n")
            return
        }
        writePNG(image, name: name)
    }

    private func writePNG(_ image: CGImage, name: String) {
        let url = Self.dumpDirectory.appendingPathComponent(name)
        // The bitmap is already copied. Encoding and the disk write used to run on the display-link
        // callback and bunch the next tick up against this one.
        Self.encodeQueue.async {
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
    }

    /// Writes the timing-mode summary. Called after the display link has stopped.
    private func reportTiming() {
        let count = tickDts.count
        let maxDt = tickDts.max() ?? 0
        let over = tickDts.reduce(into: 0) { $0 += $1 > 0.020 ? 1 : 0 }
        let rest = tickDts.dropFirst()
        let maxAfter = rest.max() ?? 0
        let overAfter = rest.reduce(into: 0) { $0 += $1 > 0.020 ? 1 : 0 }
        var text = "\(dumpLabel)\n"
        text.reserveCapacity(count * 16 + 160)
        for dt in tickDts {
            text += String(format: "dt %.4f\n", dt)
        }
        text += String(
            format: "max dt %.4f\ndts over 20ms: %d\nmax dt after first %.4f\ndts over 20ms after first: %d\n",
            maxDt, over, maxAfter, overAfter
        )
        Self.appendLog(text)
        if let data = text.data(using: .utf8) {
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    /// One line in `/tmp/tomat-genie/log.txt`. Used by the diagnostic launches only.
    static func noteSelfTest(_ text: String) {
        guard diagnosticsEnabled else { return }
        appendLog(text)
    }

    private static func appendLog(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: Self.dumpDirectory, withIntermediateDirectories: true)
        let url = Self.dumpDirectory.appendingPathComponent("log.txt")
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

    private static func rectString(_ rect: NSRect) -> String {
        String(
            format: "%.2f,%.2f %.2fx%.2f",
            Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height)
        )
    }
}

/// Overlay content. y increases upward, matching screen coordinates.
private final class GenieSurface: NSView {
    override var isFlipped: Bool { false }
}
