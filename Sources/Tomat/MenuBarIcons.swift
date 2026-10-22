import AppKit

/// Menu bar mark for a focus session: the app icon reduced to four shapes (pilot light,
/// meter arch, needle, pivot). Template image, 18×18pt, so the menu bar tints it for light
/// and dark. Coordinates match `design/icon/menubarTemplate.svg` with y flipped (AppKit is y-up).
/// Drawn here, rather than loaded from a PDF, because neither build copies loose image resources:
/// SwiftPM has none, and `bundle.sh` only adds the `.icns`.
enum MeterIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()

            // Pilot jewel, top-left, same corner as the app icon.
            NSBezierPath(ovalIn: NSRect(x: 1.5, y: 13.5, width: 3, height: 3)).fill()

            // Arch: semicircle opening downward, diameter on y = 5. 2pt stroke lands on whole pixels.
            let arch = NSBezierPath()
            arch.appendArc(withCenter: NSPoint(x: 9, y: 5), radius: 6, startAngle: 180, endAngle: 0, clockwise: true)
            arch.lineWidth = 2
            arch.lineCapStyle = .round
            arch.stroke()

            // Needle, about 27° left of vertical, stopping short of the arch so the two stay separate.
            let needle = NSBezierPath()
            needle.move(to: NSPoint(x: 9, y: 5))
            needle.line(to: NSPoint(x: 7, y: 9))
            needle.lineWidth = 2
            needle.lineCapStyle = .round
            needle.stroke()

            NSBezierPath(ovalIn: NSRect(x: 7, y: 3, width: 4, height: 4)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tomat"
        return image
    }()
}

/// The time in the menu bar as a filled rounded box with the digits cut out, like the battery
/// percentage. Template image, so it's white on a dark menu bar and black on a light one.
enum TimeBadge {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// `icon` (the meter, or the break cup) is drawn first, with a small gap before the box.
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
