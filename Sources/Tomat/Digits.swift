import SwiftUI

/// The big clock, drawn in the theme's digit style.
struct ClockText: View {
    let text: String
    let digits: Theme.Digits
    let size: CGFloat
    let color: Color

    var body: some View {
        switch digits {
        case .sans:
            Text(text)
                .font(.system(size: size, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize() // never wrap "25:00" onto two lines in narrow windows
        case .dots:
            DotMatrixText(text: text, pitch: size / 11, color: color)
        case .segments:
            SegmentText(text: text, height: size * 0.8, color: color)
        }
    }
}

/// LED dot-matrix digits (5×7 font). Unlit dots are drawn faintly for the LED look.
struct DotMatrixText: View {
    let text: String
    var pitch: CGFloat = 5.5
    var color: Color
    /// Lit-dot diameter as a fraction of `pitch`. The device face uses 0.62.
    var dotScale: CGFloat = 0.62
    /// Square pixels and no unlit dots: a crisp pixel font instead of an LED panel.
    var pixel = false

    private static let glyphs: [Character: [String]] = [
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        ":": ["0", "0", "1", "0", "1", "0", "0"],
        " ": ["0", "0", "0", "0", "0", "0", "0"],
        "T": ["11111", "00100", "00100", "00100", "00100", "00100", "00100"],
        "O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
        "D": ["11110", "10001", "10001", "10001", "10001", "10001", "11110"],
        "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
        "Y": ["10001", "10001", "01010", "00100", "00100", "00100", "00100"],
        "S": ["01111", "10000", "10000", "01110", "00001", "00001", "11110"],
        "K": ["10001", "10010", "10100", "11000", "10100", "10010", "10001"],
    ]

    private var rows: [[Bool]] {
        var result = Array(repeating: [Bool](), count: 7)
        for (i, ch) in text.enumerated() {
            guard let glyph = Self.glyphs[ch] else { continue }
            for r in 0..<7 {
                if i > 0 { result[r].append(false) } // 1-column gap between glyphs
                result[r] += glyph[r].map { $0 == "1" }
            }
        }
        return result
    }

    var body: some View {
        let grid = rows
        let cols = grid.first?.count ?? 0
        Canvas { ctx, _ in
            let d = pixel ? pitch : pitch * dotScale
            for (r, row) in grid.enumerated() {
                for (c, on) in row.enumerated() {
                    let rect = CGRect(
                        x: CGFloat(c) * pitch + (pitch - d) / 2,
                        y: CGFloat(r) * pitch + (pitch - d) / 2,
                        width: d, height: d
                    )
                    if pixel {
                        if on { ctx.fill(Path(rect), with: .color(color)) }
                    } else {
                        ctx.fill(Path(ellipseIn: rect), with: .color(on ? color : color.opacity(0.035)))
                    }
                }
            }
        }
        .frame(width: CGFloat(cols) * pitch, height: 7 * pitch)
    }
}

/// LCD 7-segment digits with faint "ghost" segments, slightly slanted like a real display.
struct SegmentText: View {
    let text: String
    let height: CGFloat
    let color: Color
    /// Faint unlit segments. The device LCD keeps them; the side tab turns them off.
    var showsGhosts = true
    /// The device LCD shears slightly. The side tab stays upright so both rows share a center.
    var slanted = true

    //  a
    // f b
    //  g
    // e c
    //  d
    private static let map: [Character: Set<Character>] = [
        "0": ["a", "b", "c", "d", "e", "f"], "1": ["b", "c"], "2": ["a", "b", "g", "e", "d"],
        "3": ["a", "b", "g", "c", "d"], "4": ["f", "g", "b", "c"], "5": ["a", "f", "g", "c", "d"],
        "6": ["a", "f", "g", "e", "d", "c"], "7": ["a", "b", "c"], "8": ["a", "b", "c", "d", "e", "f", "g"],
        "9": ["a", "b", "c", "d", "f", "g"],
    ]

    private var digitWidth: CGFloat { height * 0.52 }
    private var gap: CGFloat { height * 0.13 }
    private var colonWidth: CGFloat { height * 0.22 }

    private var totalWidth: CGFloat {
        text.reduce(0) { $0 + ($1 == ":" ? colonWidth : digitWidth) } + gap * CGFloat(max(0, text.count - 1))
    }

    var body: some View {
        Canvas { ctx, _ in
            let t = height * 0.12
            var x: CGFloat = 0
            for ch in text {
                if ch == ":" {
                    for y in [height * 0.3, height * 0.66] {
                        ctx.fill(Path(CGRect(x: x + (colonWidth - t) / 2, y: y - t / 2, width: t, height: t)),
                                 with: .color(color))
                    }
                    x += colonWidth + gap
                    continue
                }
                let lit = Self.map[ch] ?? []
                let w = digitWidth, h = height, half = h / 2
                let segments: [(Character, CGRect)] = [
                    ("a", CGRect(x: x + t * 0.6, y: 0, width: w - t * 1.2, height: t)),
                    ("g", CGRect(x: x + t * 0.6, y: half - t / 2, width: w - t * 1.2, height: t)),
                    ("d", CGRect(x: x + t * 0.6, y: h - t, width: w - t * 1.2, height: t)),
                    ("f", CGRect(x: x, y: t * 0.6, width: t, height: half - t * 0.9)),
                    ("b", CGRect(x: x + w - t, y: t * 0.6, width: t, height: half - t * 0.9)),
                    ("e", CGRect(x: x, y: half + t * 0.3, width: t, height: half - t * 0.9)),
                    ("c", CGRect(x: x + w - t, y: half + t * 0.3, width: t, height: half - t * 0.9)),
                ]
                for (name, rect) in segments {
                    let on = lit.contains(name)
                    if !on && !showsGhosts { continue }
                    let path = Path(roundedRect: rect, cornerRadius: t * 0.35)
                    ctx.fill(path, with: .color(on ? color : color.opacity(0.07)))
                }
                x += w + gap
            }
        }
        .frame(width: totalWidth, height: height)
        .transformEffect(slanted
            ? CGAffineTransform(a: 1, b: 0, c: -0.08, d: 1, tx: height * 0.04, ty: 0)
            : .identity)
    }
}

/// Grid of round holes: speaker grilles and the alarm key.
struct DotGrid: View {
    let dot: Color
    var pitch: CGFloat = 5
    var size: CGFloat = 2.2

    var body: some View {
        Canvas { ctx, canvas in
            var y = pitch
            while y < canvas.height - pitch / 2 {
                var x = pitch
                while x < canvas.width - pitch / 2 {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)),
                             with: .color(dot))
                    x += pitch
                }
                y += pitch
            }
        }
    }
}

/// 8-bit sky icon for the task list header: a sun from 06:00 to 18:00, a moon the rest of the day.
/// Re-checks the clock every minute so it flips on its own.
struct PixelSky: View {
    var pixel: CGFloat = 1.6
    /// Light themes get deeper colors so the pale moon doesn't vanish on a light panel.
    var dark = true

    var body: some View {
        TimelineView(.everyMinute) { context in
            let hour = Calendar.current.component(.hour, from: context.date)
            let isDay = (6..<18).contains(hour)
            PixelIcon(grid: isDay ? Self.sun : Self.moon,
                      colors: isDay ? Self.sunColors : (dark ? Self.moonColors : Self.moonColorsLight),
                      pixel: pixel)
                .help(isDay ? "Day" : "Night")
        }
    }

    // 0 = empty; other digits index into the color list (1 = first color).
    private static let sun = [
        "000020000",
        "020000020",
        "000111000",
        "001111100",
        "201111102",
        "001111100",
        "000111000",
        "020000020",
        "000020000",
    ]
    private static let sunColors = [Color(red: 0.98, green: 0.78, blue: 0.16),  // disc
                                     Color(red: 0.96, green: 0.52, blue: 0.16)]  // rays

    private static let moon = [
        "000111000",
        "001110002",
        "011100000",
        "011100000",
        "011100020",
        "011100000",
        "011100000",
        "001110000",
        "000111000",
    ]
    private static let moonColorsLight = [Color(red: 0.80, green: 0.60, blue: 0.12),  // crescent
                                          Color(red: 0.36, green: 0.45, blue: 0.82)]  // stars
    private static let moonColors = [Color(red: 0.95, green: 0.92, blue: 0.76),  // crescent
                                     Color(red: 0.62, green: 0.70, blue: 0.95)]  // stars
}

/// Draws a small bitmap as square pixels.
struct PixelIcon: View {
    let grid: [String]
    let colors: [Color]
    var pixel: CGFloat = 1.6

    var body: some View {
        let cols = grid.first?.count ?? 0
        Canvas { ctx, _ in
            for (r, row) in grid.enumerated() {
                for (c, ch) in row.enumerated() {
                    guard let i = ch.wholeNumberValue, i > 0, i <= colors.count else { continue }
                    let rect = CGRect(x: CGFloat(c) * pixel, y: CGFloat(r) * pixel, width: pixel, height: pixel)
                    ctx.fill(Path(rect), with: .color(colors[i - 1]))
                }
            }
        }
        .frame(width: CGFloat(cols) * pixel, height: CGFloat(grid.count) * pixel)
    }
}
