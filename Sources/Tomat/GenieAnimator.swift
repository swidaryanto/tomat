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
    static let columnCount = 48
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

    /// Snapshot, hide the real window, and funnel the snapshot into `tab`.
    /// The completion runs with the window still ordered out. Frame and alpha are not touched.
    func hide(window: NSWindow, into tab: NSRect, reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        guard let shot = Self.capture(window) else {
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

        let localWindow = Self.viewRect(window.frame, overlayFrame: panel.frame, flipped: host.isFlipped, viewHeight: host.bounds.height)
        let localTab = Self.viewRect(tab, overlayFrame: panel.frame, flipped: host.isFlipped, viewHeight: host.bounds.height)

        self.hiding = hiding
        self.crossfading = reduceMotion
        self.windowRect = localWindow
        self.tabRect = localTab
        self.onFinish = completion
        self.running = true
        runDuration = Self.seconds(reduceMotion ? Self.crossfade : Self.duration)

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
        // The real window is gone before the overlay is ordered in, so the two never composite together.
        window.alphaValue = CGFloat(0)
        window.orderOut(nil)
        panel.orderFrontRegardless()
        hostLayer.isGeometryFlipped = false
        CATransaction.commit()

        overlay = panel
        startedAt = nil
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
            return
        }
        let elapsed = max(0, now - startedAt)
        let raw = runDuration > 0 ? min(CGFloat(1), CGFloat(elapsed / runDuration)) : CGFloat(1)
        let eased = Self.easeInOut(raw)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if crossfading {
            let opacity = hiding ? (CGFloat(1) - eased) : eased
            fadeLayer?.opacity = Float(opacity)
        } else {
            // Hide runs 0 → 1. Open is the same poses backwards.
            applyPose(hiding ? eased : (CGFloat(1) - eased))
        }
        CATransaction.commit()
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
            let srcH = windowRect.height
            let dstH = tabRect.height
            let bend = Self.smoothstep(midU)
            let midH = Self.lerp(srcH, dstH, bend)
            let midY = Self.lerp(windowRect.midY, tabRect.midY, bend)
            let height = max(Self.mix(u: midU, t: t, from: srcH, mid: midH, to: dstH), CGFloat(0.5))
            let y = Self.mix(u: midU, t: t, from: windowRect.midY, mid: midY, to: tabRect.midY)
            let column = columns[index]
            column.bounds = CGRect(x: 0, y: 0, width: width, height: height)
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

    /// Cubic ease-in-out, the same shape as `CAMediaTimingFunction.easeInEaseOut`.
    private static func easeInOut(_ t: CGFloat) -> CGFloat {
        let x = min(CGFloat(1), max(CGFloat(0), t))
        if x < CGFloat(0.5) { return 4 * x * x * x }
        let f = -2 * x + 2
        return CGFloat(1) - (f * f * f) / 2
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
            // Unit coordinates, not points. Each column shows one vertical slice.
            layer.contentsRect = CGRect(x: CGFloat(index) * unit, y: CGFloat(0), width: unit, height: CGFloat(1))
            layer.anchorPoint = CGPoint(x: CGFloat(0.5), y: CGFloat(0.5))
            layer.masksToBounds = true
            layer.magnificationFilter = .linear
            layer.minificationFilter = .linear
            layers.append(layer)
        }
        return layers
    }

    private static func imageLayer(_ image: CGImage, scale: CGFloat, rect: CGRect) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.anchorPoint = CGPoint(x: CGFloat(0.5), y: CGFloat(0.5))
        layer.bounds = CGRect(x: 0, y: 0, width: rect.width, height: rect.height)
        layer.position = CGPoint(x: rect.midX, y: rect.midY)
        return layer
    }

    // MARK: - Snapshot and coordinates

    /// Theme frame (content view's top ancestor): chrome included. The window-server shadow
    /// is not part of any view, and `CGWindowListCreateImage` / `CGWindowListCreateImageFromArray`
    /// are unavailable on this SDK ("use ScreenCaptureKit"), so this is the snapshot.
    private static func capture(_ window: NSWindow) -> Shot? {
        window.displayIfNeeded()
        guard let view = themeFrame(of: window) else { return nil }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        guard let image = rep.cgImage, image.width > 0, image.height > 0 else { return nil }
        let scale = max(window.screen?.backingScaleFactor ?? window.backingScaleFactor, CGFloat(1))
        return Shot(image: forLayerContents(image), scale: scale)
    }

    /// `contentView.superview` when AppKit hasn't wrapped it; otherwise the real theme frame.
    private static func themeFrame(of window: NSWindow) -> NSView? {
        guard let content = window.contentView else { return nil }
        var view = content
        while let parent = view.superview { view = parent }
        return view
    }

    /// CALayer treats the first scanline of a CGImage as the bottom. Flip once so the window is upright.
    private static func forLayerContents(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: CGFloat(-1))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return context.makeImage() ?? image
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
}

/// Overlay content. y increases upward, matching screen coordinates.
private final class GenieSurface: NSView {
    override var isFlipped: Bool { false }
}
