import AppKit

/// Menu bar icon for focus: a round tomato with a small stem and two leaves, and a timer wedge
/// inside like the app icon. Template image (18×18pt), so the menu bar tints it for light and dark.
enum TomatoIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            // Ring centered in the image so it lines up with the system circle icons beside it.
            let center = NSPoint(x: 9, y: 9), radius: CGFloat = 6.4

            // Ring with a gap at the top where the stem sits; same weight as SF Symbols at this size.
            let ring = NSBezierPath()
            ring.appendArc(withCenter: center, radius: radius, startAngle: 118, endAngle: 62, clockwise: false)
            ring.lineWidth = 1.25
            ring.lineCapStyle = .round
            ring.stroke()

            let top = NSPoint(x: 9, y: center.y + radius)
            NSBezierPath(roundedRect: NSRect(x: 8.4, y: top.y - 0.2, width: 1.2, height: 2.4), xRadius: 0.6, yRadius: 0.6).fill()
            for angle: CGFloat in [160, 20] {
                leaf(from: top, angle: angle, length: 3.4, width: 1.0).fill()
            }

            // Dial wedge: a slice of time, from 12 o'clock clockwise.
            let wedge = NSBezierPath()
            wedge.move(to: center)
            wedge.appendArc(withCenter: center, radius: 3.4, startAngle: 90, endAngle: -15, clockwise: true)
            wedge.close()
            wedge.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tomat"
        return image
    }()

    /// A pointed leaf from `origin`, pointing along `angle` (degrees).
    private static func leaf(from origin: NSPoint, angle: CGFloat, length: CGFloat, width: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: .zero)
        path.curve(to: NSPoint(x: length, y: 0), controlPoint1: NSPoint(x: length * 0.3, y: width),
                   controlPoint2: NSPoint(x: length * 0.75, y: width * 0.8))
        path.curve(to: .zero, controlPoint1: NSPoint(x: length * 0.75, y: -width * 0.8),
                   controlPoint2: NSPoint(x: length * 0.3, y: -width))
        var transform = AffineTransform(translationByX: origin.x, byY: origin.y)
        transform.rotate(byDegrees: angle)
        path.transform(using: transform)
        return path
    }
}

/// The time in the menu bar as a filled rounded box with the digits cut out, like the battery
/// percentage. Template image, so it's white on a dark menu bar and black on a light one.
enum TimeBadge {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// `icon` (e.g. the tomato) is drawn first, with a small gap before the box.
    static func image(_ time: String, after icon: NSImage? = nil) -> NSImage {
        let text = NSAttributedString(string: time, attributes: [.font: font, .foregroundColor: NSColor.black])
        let textSize = text.size()
        let box = NSSize(width: ceil(textSize.width) + 8, height: 15)
        let iconWidth = icon.map { $0.size.width + 4 } ?? 0
        let size = NSSize(width: iconWidth + box.width, height: 18)

        let image = NSImage(size: size, flipped: false) { _ in
            icon?.draw(in: NSRect(x: 0, y: (18 - icon!.size.height) / 2, width: icon!.size.width, height: icon!.size.height))
            let rect = NSRect(x: iconWidth, y: (18 - box.height) / 2, width: box.width, height: box.height)
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            // Cut the digits out of the box so the menu bar shows through them.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = time
        return image
    }
}
