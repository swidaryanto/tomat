import AppKit
import QuartzCore

/// Dock-style genie built from public Core Animation only.
/// The window is sliced into vertical strips that stagger into the side tab.
@MainActor
final class GenieAnimator {
    static let stripCount = 40
    /// Whole effect, including the stagger.
    static let duration: CFTimeInterval = 0.45
    /// Spread of strip start times. Strips nearest the tab start first.
    static let stagger: CFTimeInterval = 0.2
    /// Opacity moves only during this tail (hide) or head (show) of `duration`.
    static let fadePortion: CFTimeInterval = 0.15
    static let crossfade: CFTimeInterval = 0.3

    private static weak var active: GenieAnimator?

    private var overlay: NSWindow?
    private var generation = 0
    private var running = false
    private var onFinish: (() -> Void)?
    /// Last on-screen snapshot, reused when opening so the fly-out isn't blank.
    private var remembered: (image: CGImage, scale: CGFloat)?

    /// Snapshot, hide the real window, and funnel it into `tab`.
    func hide(window: NSWindow, into tab: NSRect, reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        let shot = Self.capture(window)
        if let shot { remembered = (shot.image, shot.scale) }
        guard let shot else {
            window.alphaValue = CGFloat(0)
            window.orderOut(nil)
            completion()
            return
        }
        play(
            image: shot.image,
            scale: shot.scale,
            windowRect: window.frame,
            tabRect: tab,
            hiding: true,
            reduceMotion: reduceMotion,
            window: window,
            completion: completion
        )
    }

    /// Strips fly out of `tab` into the window's current frame, then the caller shows the real window.
    func show(window: NSWindow, from tab: NSRect, reduceMotion: Bool, completion: @escaping () -> Void) {
        guard !running else { return }
        // The hide snapshot was taken while the window was on screen. A fresh capture here is
        // often blank (the window is transparent), so prefer the one we already have.
        let shot: Shot?
        if let remembered {
            shot = Shot(image: remembered.image, scale: remembered.scale)
        } else {
            shot = Self.capture(window)
        }
        guard let shot else {
            completion()
            return
        }
        play(
            image: shot.image,
            scale: shot.scale,
            windowRect: window.frame,
            tabRect: tab,
            hiding: false,
            reduceMotion: reduceMotion,
            window: window,
            completion: completion
        )
    }

    /// Drop the overlay. The in-flight completion will not run.
    func cancel() {
        generation += 1
        running = false
        onFinish = nil
        removeOverlay()
    }

    // MARK: - Playback

    private func play(
        image: CGImage,
        scale: CGFloat,
        windowRect: NSRect,
        tabRect: NSRect,
        hiding: Bool,
        reduceMotion: Bool,
        window: NSWindow,
        completion: @escaping () -> Void
    ) {
        let picture = Self.forLayerContents(image)
        let box = windowRect.union(tabRect).integral
        guard box.width > 1, box.height > 1, windowRect.width > 1, windowRect.height > 1 else {
            completion()
            return
        }

        let panel = NSPanel(
            contentRect: box,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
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

        let host = NSView(frame: NSRect(origin: .zero, size: box.size))
        host.wantsLayer = true
        host.layerContentsRedrawPolicy = .never
        panel.contentView = host
        guard let hostLayer = host.layer else {
            completion()
            return
        }
        hostLayer.backgroundColor = NSColor.clear.cgColor
        hostLayer.isOpaque = false
        hostLayer.masksToBounds = false

        let localWindow = Self.local(windowRect, in: box)
        let localTab = Self.local(tabRect, in: box)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reduceMotion {
            hostLayer.addSublayer(Self.fullLayer(image: picture, scale: scale, frame: localWindow))
        } else {
            Self.addStrips(
                to: hostLayer,
                image: picture,
                scale: scale,
                window: localWindow,
                tab: localTab,
                hiding: hiding
            )
        }
        // Opening fades in. Start invisible so the first frame isn't a pop.
        if !hiding { hostLayer.opacity = 0 }
        CATransaction.commit()

        // Alpha first so the real window doesn't flash, then the overlay takes its place.
        window.alphaValue = CGFloat(0)
        panel.orderFrontRegardless()
        window.orderOut(nil)
        overlay = panel

        generation += 1
        let expected = generation
        running = true
        onFinish = completion
        Self.active = self

        let total = reduceMotion ? Self.crossfade : Self.duration
        let now = hostLayer.convertTime(CACurrentMediaTime(), from: nil)

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                GenieAnimator.active?.end(expected: expected)
            }
        }
        CATransaction.setAnimationDuration(total)
        if reduceMotion {
            addCrossfade(on: hostLayer, hiding: hiding, now: now, duration: total)
        } else {
            addStripAnimations(
                on: hostLayer,
                window: localWindow,
                tab: localTab,
                hiding: hiding,
                now: now
            )
            addOpacityTail(on: hostLayer, hiding: hiding, now: now, total: total)
        }
        addDriver(on: hostLayer, now: now, duration: total)
        CATransaction.commit()
    }

    private func end(expected: Int) {
        guard expected == generation else { return }
        generation += 1
        running = false
        let done = onFinish
        onFinish = nil
        done?()
        removeOverlay()
    }

    private func removeOverlay() {
        overlay?.orderOut(nil)
        overlay?.contentView?.layer?.sublayers = nil
        overlay = nil
    }

    // MARK: - Strips

    /// Travel is horizontal (tab on the right), so each slice is a vertical strip.
    private static func addStrips(
        to host: CALayer,
        image: CGImage,
        scale: CGFloat,
        window: CGRect,
        tab: CGRect,
        hiding: Bool
    ) {
        let count = CGFloat(stripCount)
        let stripWidth = window.width / count
        let slot = tab.width / count
        for index in 0..<stripCount {
            let i = CGFloat(index)
            let src = CGPoint(
                x: window.minX + (i + 0.5) * stripWidth,
                y: window.midY
            )
            let dst = CGPoint(
                x: tab.minX + (i + 0.5) * slot,
                y: tab.midY
            )
            let strip = CALayer()
            strip.contents = image
            strip.contentsScale = scale
            strip.contentsGravity = .resize
            strip.contentsRect = CGRect(x: i / count, y: 0, width: 1 / count, height: 1)
            strip.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            let start = hiding ? src : dst
            let startHeight = hiding ? window.height : tab.height
            strip.bounds = CGRect(x: 0, y: 0, width: stripWidth, height: startHeight)
            strip.position = start
            strip.name = "\(index)"
            host.addSublayer(strip)
        }
    }

    private func addStripAnimations(on host: CALayer, window: CGRect, tab: CGRect, hiding: Bool, now: CFTimeInterval) {
        let count = CGFloat(Self.stripCount)
        let stripWidth = window.width / count
        let slot = tab.width / count
        let last = CGFloat(Self.stripCount - 1)
        let curveName: CAMediaTimingFunctionName = hiding ? .easeIn : .easeOut
        let curve = CAMediaTimingFunction(name: curveName)
        let fast: CFTimeInterval = 0.18
        let slow = Self.duration - Self.stagger
        guard let strips = host.sublayers else { return }
        for strip in strips {
            guard let index = strip.name.flatMap(Int.init) else { continue }
            let i = CGFloat(index)
            // 0 = left edge (far from the tab), 1 = right edge (nearest).
            let proximity = last > 0 ? i / last : CGFloat(1)
            let delay = CFTimeInterval(1 - proximity) * Self.stagger
            let stripDuration = fast + CFTimeInterval(1 - proximity) * (slow - fast)
            let src = CGPoint(
                x: window.minX + (i + 0.5) * stripWidth,
                y: window.midY
            )
            let dst = CGPoint(
                x: tab.minX + (i + 0.5) * slot,
                y: tab.midY
            )
            let start = hiding ? src : dst
            let end = hiding ? dst : src
            let startHeight = hiding ? window.height : tab.height
            let endHeight = hiding ? tab.height : window.height

            let position = CAKeyframeAnimation(keyPath: "position")
            position.values = [NSValue(point: start), NSValue(point: end)]
            position.keyTimes = [NSNumber(value: 0), NSNumber(value: 1)]
            position.timingFunctions = [curve]
            position.duration = stripDuration
            position.beginTime = now + delay
            position.fillMode = .both
            position.isRemovedOnCompletion = false
            strip.add(position, forKey: "position")

            let height = CABasicAnimation(keyPath: "bounds.size.height")
            height.fromValue = NSNumber(value: Double(startHeight))
            height.toValue = NSNumber(value: Double(endHeight))
            height.timingFunction = curve
            height.duration = stripDuration
            height.beginTime = now + delay
            height.fillMode = .both
            height.isRemovedOnCompletion = false
            strip.add(height, forKey: "height")
        }
    }

    private func addOpacityTail(on host: CALayer, hiding: Bool, now: CFTimeInterval, total: CFTimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        let portion = total * Self.fadePortion
        if hiding {
            fade.fromValue = NSNumber(value: 1)
            fade.toValue = NSNumber(value: 0)
            fade.beginTime = now + total * (1 - Self.fadePortion)
        } else {
            fade.fromValue = NSNumber(value: 0)
            fade.toValue = NSNumber(value: 1)
            fade.beginTime = now
        }
        fade.duration = portion
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        host.add(fade, forKey: "opacity")
    }

    private func addCrossfade(on host: CALayer, hiding: Bool, now: CFTimeInterval, duration: CFTimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = NSNumber(value: hiding ? 1 : 0)
        fade.toValue = NSNumber(value: hiding ? 0 : 1)
        fade.beginTime = now
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        host.add(fade, forKey: "opacity")
    }

    /// Keeps the transaction alive until the longest strip has finished.
    private func addDriver(on host: CALayer, now: CFTimeInterval, duration: CFTimeInterval) {
        let driver = CALayer()
        driver.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        driver.opacity = 0
        host.addSublayer(driver)
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = NSNumber(value: 0)
        anim.toValue = NSNumber(value: 1)
        anim.beginTime = now
        anim.duration = duration
        anim.isRemovedOnCompletion = true
        driver.add(anim, forKey: "genieDriver")
    }

    private static func fullLayer(image: CGImage, scale: CGFloat, frame: CGRect) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.bounds = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        return layer
    }

    // MARK: - Snapshot

    private struct Shot {
        let image: CGImage
        let scale: CGFloat
    }

    /// Upright snapshot of the window, including the title bar when the frame view will draw.
    private static func capture(_ window: NSWindow) -> Shot? {
        guard let view = window.contentView?.superview ?? window.contentView else { return nil }
        window.displayIfNeeded()
        view.layoutSubtreeIfNeeded()
        let scale = max(window.backingScaleFactor, CGFloat(1))
        if let image = render(view, scale: scale) {
            return Shot(image: image, scale: scale)
        }
        if window.isVisible, window.alphaValue > 0.5, let image = screenImage(window) {
            let fitted = window.frame.width > 1 ? CGFloat(image.width) / window.frame.width : scale
            return Shot(image: image, scale: max(fitted, CGFloat(1)))
        }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage else { return nil }
        let fitted = view.bounds.width > 1 ? CGFloat(image.width) / view.bounds.width : scale
        return Shot(image: image, scale: max(fitted, CGFloat(1)))
    }

    /// Layer tree into an upright CGImage (row 0 is the top of the window).
    private static func render(_ view: NSView, scale: CGFloat) -> CGImage? {
        guard let layer = view.layer else { return nil }
        let bounds = view.bounds
        let width = Int(ceil(bounds.width * scale))
        let height = Int(ceil(bounds.height * scale))
        guard width > 0, height > 0 else { return nil }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // Points into a pixel buffer, flipped so row 0 of the CGImage is the top of the view.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: CGFloat(1), y: CGFloat(-1))
        layer.render(in: context)
        return context.makeImage()
    }

    private static func screenImage(_ window: NSWindow) -> CGImage? {
        let number = window.windowNumber
        guard number > 0 else { return nil }
        return CGWindowListCreateImage(
            CGRect.null,
            .optionIncludingWindow,
            CGWindowID(UInt32(number)),
            [.boundsIgnoreFraming, .bestResolution]
        )
    }

    /// CALayer treats a CGImage's first scanline as the bottom. Flip so the window is upright.
    private static func forLayerContents(_ image: CGImage) -> CGImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: CGFloat(-1))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        return context.makeImage() ?? image
    }

    /// Borderless overlay: view origin matches the window's screen origin, y up.
    private static func local(_ screenRect: NSRect, in overlay: NSRect) -> CGRect {
        CGRect(
            x: screenRect.minX - overlay.minX,
            y: screenRect.minY - overlay.minY,
            width: screenRect.width,
            height: screenRect.height
        )
    }
}
