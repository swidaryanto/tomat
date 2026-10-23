import AppKit
import QuartzCore

/// Dock-style genie into the side tab, built from public AppKit only.
///
/// One snapshot of the theme frame is sliced into vertical columns. A display link
/// moves those columns: the edge nearest the tab bends first, then the columns
/// slide right into the tab and compress. The real window is ordered out before
/// the overlay is shown, and it stays ordered out when a hide finishes.
@MainActor
final class GenieAnimator {
    /// Vertical columns. Travel is horizontal, toward the tab on the right edge.
    /// Enough slices that a 1px overlap hides the seam instead of reading as bars.
    static let columnCount = 96
    static let duration: CFTimeInterval = 0.45
    static let crossfade: CFTimeInterval = 0.2

    private var overlay: NSWindow?
    private var link: CADisplayLink?
    private var columns: [CALayer] = []
    private var fadeLayer: CALayer?
    private var windowRect = CGRect.zero
    private var tabRect = CGRect.zero
    private var hiding = true
    private var crossfading = false
    private var runDuration: CFTimeInterval = GenieAnimator.duration
    /// Latched from the display link's own clock on the first tick.
    private var startedAt: CFTimeInterval?
    private var running = false
    private var onFinish: (() -> Void)?
    /// Set at launch. Frame dumps stay off unless `TOMAT_GENIE_SELFTEST=1`.
    private let dumpFrames = ProcessInfo.processInfo.environment["TOMAT_GENIE_SELFTEST"] == "1"
    private var dumpTick = 0
    private var dumpLabel = "hide"
    /// One pixel, in points, so neighboring columns overlap instead of leaving a dark gap.
    private var seam: CGFloat = 0

    /// Snapshot, hide the real window, and funnel the snapshot into `tab`.
    /// The completion runs with the window still ordered out. Frame and alpha are not touched.
    func hide(window: NSWindow, into tab: NSRect, reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        guard let shot = Self.capture(window) else {
            if dumpFrames { Self.appendLog("hide capture failed\n") }
            window.alphaValue = CGFloat(0)
            window.orderOut(nil)
            completion()
            return
        }
        play(shot: shot, window: window, tab: tab, hiding: true, reduceMotion: reduceMotion, completion: completion)
    }

    /// Reverse of `hide`. The window must already be ordered in at alpha 0 and laid out;
    /// this snapshots that frame, animates from the tab, then calls `completion` and
    /// removes the overlay in the same turn so the real window can be shown without a flicker.
    func show(window: NSWindow, from tab: NSRect, reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        window.displayIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        guard let shot = Self.capture(window) else {
            if dumpFrames { Self.appendLog("open capture failed\n") }
            completion()
            return
        }
        play(shot: shot, window: window, tab: tab, hiding: false, reduceMotion: reduceMotion, completion: completion)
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
        completion: @escaping () -> Void
    ) {
        let screen = Self.screenBounds(window: window, tab: tab)
        guard screen.width > 1, screen.height > 1, window.frame.width > 1, window.frame.height > 1 else {
            if dumpFrames { Self.appendLog(hiding ? "hide skipped: empty frame\n" : "open skipped: empty frame\n") }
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
            if dumpFrames { Self.appendLog(hiding ? "hide skipped: no layer\n" : "open skipped: no layer\n") }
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

        let localWindow = Self.viewRect(window.frame, overlayFrame: panel.frame, flipped: host.isFlipped, viewHeight: host.bounds.height)
        let localTab = Self.viewRect(tab, overlayFrame: panel.frame, flipped: host.isFlipped, viewHeight: host.bounds.height)

        self.hiding = hiding
        self.crossfading = reduceMotion
        self.windowRect = localWindow
        self.tabRect = localTab
        self.onFinish = completion
        self.running = true
        runDuration = Self.seconds(reduceMotion ? Self.crossfade : Self.duration)
        seam = CGFloat(1) / max(shot.scale, CGFloat(1))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reduceMotion {
            let layer = Self.imageLayer(shot.image, scale: shot.scale, rect: localWindow)
            hostLayer.addSublayer(layer)
            fadeLayer = layer
            columns = []
            layer.opacity = hiding ? 1 : 0
        } else {
            fadeLayer = nil
            columns = Self.makeColumns(shot.image, scale: shot.scale, count: Self.columnCount)
            for column in columns { hostLayer.addSublayer(column) }
            applyPose(hiding ? CGFloat(0) : CGFloat(1))
        }
        // Captured before orderOut. An ordered-out window can lose its screen.
        let dumpedWindow = window.frame
        let dumpedScreen = (window.screen ?? NSScreen.main)?.frame ?? .zero
        // The real window is gone before the overlay is ordered in, so the two never composite together.
        window.alphaValue = CGFloat(0)
        window.orderOut(nil)
        panel.orderFrontRegardless()
        hostLayer.isGeometryFlipped = false
        CATransaction.commit()

        overlay = panel
        startedAt = nil
        if dumpFrames {
            beginDump(shot: shot, windowFrame: dumpedWindow, screenFrame: dumpedScreen, tab: tab, panel: panel, hiding: hiding)
        }
        // macOS has no CADisplayLink(target:selector:). The view vends it (macOS 14+; deployment is 15).
        let link = host.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        guard running else { return }
        let now = link.timestamp
        // Ignore a zero timestamp; latching it would skip the whole effect on the next tick.
        guard now > 1 else { return }
        guard let startedAt else {
            self.startedAt = now
            if dumpFrames {
                let pose = crossfading ? (hiding ? CGFloat(1) : CGFloat(0)) : (hiding ? CGFloat(0) : CGFloat(1))
                recordDump(raw: CGFloat(0), eased: CGFloat(0), pose: pose)
            }
            return
        }
        let elapsed = max(0, now - startedAt)
        let raw = runDuration > 0 ? min(CGFloat(1), CGFloat(elapsed / runDuration)) : CGFloat(1)
        // One curve only. The pose blend does not ease time a second time.
        let eased = Self.ease(raw)
        let pose: CGFloat
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if crossfading {
            pose = hiding ? (CGFloat(1) - eased) : eased
            fadeLayer?.opacity = Float(pose)
        } else {
            // Hide eases in slightly (slow start). Open is that same curve run backwards.
            pose = hiding ? eased : Self.ease(CGFloat(1) - raw)
            applyPose(pose)
        }
        CATransaction.commit()
        if dumpFrames { recordDump(raw: raw, eased: eased, pose: pose) }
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
        fadeLayer = nil
    }

    // MARK: - Pose

    /// `t` is 0 at the window and 1 inside the tab. Phase 1 bends the near edge; phase 2 slides in.
    private func applyPose(_ t: CGFloat) {
        let count = columns.count
        guard count > 0 else { return }
        let n = CGFloat(count)
        for index in 0..<count {
            let leftU = CGFloat(index) / n
            let rightU = CGFloat(index + 1) / n
            let midU = (CGFloat(index) + CGFloat(0.5)) / n
            let left = Self.edgeX(index, of: count, u: leftU, t: t, window: windowRect, tab: tabRect)
            let right = Self.edgeX(index + 1, of: count, u: rightU, t: t, window: windowRect, tab: tabRect)
            let width = max(right - left, CGFloat(0.5))
            let drawn = width + seam
            let srcH = windowRect.height
            let dstH = tabRect.height
            let bend = Self.smoothstep(midU)
            let midH = Self.lerp(srcH, dstH, bend)
            let midY = Self.lerp(windowRect.midY, tabRect.midY, bend)
            let height = max(Self.mix(u: midU, t: t, from: srcH, mid: midH, to: dstH), CGFloat(0.5))
            let y = Self.mix(u: midU, t: t, from: windowRect.midY, mid: midY, to: tabRect.midY)
            let column = columns[index]
            column.bounds = CGRect(x: 0, y: 0, width: drawn, height: height)
            column.position = CGPoint(x: left + width / 2, y: y)
        }
    }

    /// Horizontal edge `index` of the column grid (0 is the left edge, `count` is the right edge).
    private static func edgeX(_ index: Int, of count: Int, u: CGFloat, t: CGFloat, window: CGRect, tab: CGRect) -> CGFloat {
        let n = CGFloat(max(count, 1))
        let src = window.minX + CGFloat(index) * (window.width / n)
        let dst = tab.minX + CGFloat(index) * (tab.width / n)
        let mid = lerp(src, dst, smoothstep(u) * CGFloat(0.4))
        return mix(u: u, t: t, from: src, mid: mid, to: dst)
    }

    /// Two-phase blend. `u` is 0 at the far (left) edge and 1 next to the tab.
    private static func mix(u: CGFloat, t: CGFloat, from a: CGFloat, mid: CGFloat, to b: CGFloat) -> CGFloat {
        if t <= 0 { return a }
        if t >= 1 { return b }
        let lag = CGFloat(1) - min(CGFloat(1), max(CGFloat(0), u))
        if t <= CGFloat(0.5) {
            let p = t / CGFloat(0.5)
            let influence = smoothstep((p - lag * CGFloat(0.7)) / CGFloat(0.3))
            return lerp(a, mid, influence)
        }
        let p = (t - CGFloat(0.5)) / CGFloat(0.5)
        let slide = smoothstep((p - lag * CGFloat(0.5)) / CGFloat(0.5))
        return lerp(mid, b, slide)
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    /// cubic-bezier(0.4, 0, 0.2, 1). One ease-in-out; hide uses it forward, so the start is a slight ease-in.
    private static func ease(_ x: CGFloat) -> CGFloat {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let x1 = CGFloat(0.4)
        let y1 = CGFloat(0)
        let x2 = CGFloat(0.2)
        let y2 = CGFloat(1)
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
            Self.plainEdges(layer)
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
        Self.plainEdges(layer)
        return layer
    }

    /// Soften the funnel's top and bottom. Left and right stay hard so the 1px overlap
    /// doesn't pick up a dark antialiased seam.
    private static func plainEdges(_ layer: CALayer) {
        layer.allowsEdgeAntialiasing = true
        layer.edgeAntialiasingMask = [.layerTopEdge, .layerBottomEdge]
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

    private static func screenBounds(window: NSWindow, tab: NSRect) -> NSRect {
        let screen = (window.screen ?? NSScreen.main)?.frame ?? window.frame
        return screen.union(window.frame).union(tab)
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

    /// Clears a previous run's PNGs. No-op unless the self-test env var is set.
    static func prepareSelfTestOutput() {
        guard ProcessInfo.processInfo.environment["TOMAT_GENIE_SELFTEST"] == "1" else { return }
        try? FileManager.default.removeItem(at: dumpDirectory)
        try? FileManager.default.createDirectory(at: dumpDirectory, withIntermediateDirectories: true)
        logAscenderProbe()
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

            """
        )
        writePNG(shot.image, name: hiding ? "snapshot-hide.png" : "snapshot-open.png")
    }

    /// Counts display-link ticks. Every third one renders the overlay, after the pose for that tick.
    private func recordDump(raw: CGFloat, eased: CGFloat, pose: CGFloat) {
        dumpTick += 1
        Self.appendLog(String(
            format: "tick %d raw %.4f eased %.4f pose %.4f\n",
            dumpTick, Double(raw), Double(eased), Double(pose)
        ))
        guard dumpTick % 3 == 0 else { return }
        // PNG encoding is slow. Give that time back so the curve stays on the 0.45s clock.
        let before = CACurrentMediaTime()
        renderOverlay(index: dumpTick / 3)
        if let startedAt {
            self.startedAt = startedAt + (CACurrentMediaTime() - before)
        }
    }

    private func renderOverlay(index: Int) {
        guard let host = overlay?.contentView, let layer = host.layer else {
            Self.appendLog("tick \(dumpTick) render skipped: no layer\n")
            return
        }
        let bounds = host.bounds
        let scale = max(overlay?.backingScaleFactor ?? CGFloat(1), CGFloat(1))
        let pixelsWide = Int(ceil(Double(bounds.width * scale)))
        let pixelsHigh = Int(ceil(Double(bounds.height * scale)))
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
        // Point space, origin bottom-left, same as the unflipped overlay. Clear pixels keep the gray.
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(NSColor(white: 0.5, alpha: 1).cgColor)
        context.fill(bounds)
        layer.render(in: context)
        guard let image = context.makeImage() else {
            Self.appendLog("tick \(dumpTick) render skipped: no image\n")
            return
        }
        let name = "\(dumpLabel)-\(String(format: "%03d", index)).png"
        writePNG(image, name: name)
    }

    private func writePNG(_ image: CGImage, name: String) {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            Self.appendLog("failed to encode \(name)\n")
            return
        }
        let url = Self.dumpDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
        } catch {
            Self.appendLog("failed to write \(name)\n")
        }
    }

    /// One line in `/tmp/tomat-genie/log.txt`. Used by the self-test only.
    static func noteSelfTest(_ text: String) {
        guard ProcessInfo.processInfo.environment["TOMAT_GENIE_SELFTEST"] == "1" else { return }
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

    /// Draws "T" the same way the window is snapshotted and logs whether the top row
    /// holds the cap bar. An upside-down glyph puts that ink on the bottom row instead.
    private static func logAscenderProbe() {
        let font = NSFont.systemFont(ofSize: 72)
        let text = NSAttributedString(string: "T", attributes: [
            .font: font,
            .foregroundColor: NSColor.black,
        ])
        // Cap line on the top edge, baseline on the bottom, so an upright T puts its bar in the top rows.
        let height = ceil(font.capHeight)
        let width = ceil(text.size().width) + 2
        guard height > 1, width > 1 else {
            appendLog("text probe: capture failed\n")
            return
        }
        let view = GlyphProbeView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.text = text
        view.baseline = 0
        view.wantsLayer = true
        let window = NSWindow(
            contentRect: view.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        view.display()
        let scale = max(NSScreen.main?.backingScaleFactor ?? CGFloat(2), CGFloat(1))
        guard let image = snapshotView(view, scale: scale) else {
            appendLog("text probe: capture failed\n")
            window.orderOut(nil)
            return
        }
        window.orderOut(nil)
        if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? data.write(to: dumpDirectory.appendingPathComponent("text-probe.png"))
        }
        let top = inkCount(image, fromTop: true)
        let bottom = inkCount(image, fromTop: false)
        let upright = top > bottom * 2 && top >= 8
        appendLog("text probe: ascender ink on top row: \(upright ? "yes" : "no") (top \(top) px, bottom \(bottom) px)\n")
    }

    /// Dark pixels in the first or last few rows. Row 0 is the top of the PNG.
    private static func inkCount(_ image: CGImage, fromTop: Bool) -> Int {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return 0 }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return 0 }
        let bytesPerRow = image.bytesPerRow
        let channels = max(image.bitsPerPixel / 8, 4)
        let band = min(3, height)
        var count = 0
        for offset in 0..<band {
            let row = fromTop ? offset : (height - 1 - offset)
            let base = row * bytesPerRow
            let rowEnd = base + width * channels
            guard rowEnd <= CFDataGetLength(data) else { continue }
            for x in 0..<width {
                let p = base + x * channels
                let r = Int(ptr[p])
                let g = Int(ptr[p + 1])
                let b = Int(ptr[p + 2])
                let a = channels > 3 ? Int(ptr[p + 3]) : 255
                if a > 20 && (r + g + b) < 600 { count += 1 }
            }
        }
        return count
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

/// One "T". Baseline on the bottom edge, so the cap bar is the top row when the glyph is upright.
private final class GlyphProbeView: NSView {
    var text = NSAttributedString()
    var baseline: CGFloat = 0
    override var isFlipped: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        text.draw(at: NSPoint(x: CGFloat(1), y: baseline))
    }
}
