import SwiftUI

// Border Beam, the libraries.dev/beam default ("md" rotate, colorful) by Jakub Antalik (MIT; see
// ThirdPartyLicenses-thinking-orbs.txt). Ported from BorderBeamKit's beamRotateLayer Metal shader to a
// SwiftUI Canvas with the same spec values: nine fixed color blobs around the border revealed by a
// window that travels along the border at constant speed (arc length, tuned with Motion for the 6.6:1 strip), a white conic highlight, an edge-faded inner glow with an inset shadow, and a
// blurred bloom ring. A slow 3s drift then a medium-speed lap (9s cycle), hue drifting ±30° over 12s. Always on.

private enum BeamSpecMD {
    typealias B = (rx: Double, ry: Double, x: Double, y: Double, r: Double, g: Double, b: Double)
    static let blobs: [B] = [
        (rx: 70.0, ry: 40.0, x: 0.33, y: -0.07400000000000001, r: 1.0000, g: 0.1961, b: 0.3922),
        (rx: 60.0, ry: 35.0, x: 0.12, y: -0.05, r: 0.1569, g: 0.5490, b: 1.0000),
        (rx: 40.0, ry: 70.0, x: 0.021, y: 0.6829999999999999, r: 0.1961, g: 0.7843, b: 0.3137),
        (rx: 20.0, ry: 35.0, x: 0.021, y: 0.6829999999999999, r: 0.1176, g: 0.7255, b: 0.6667),
        (rx: 180.0, ry: 32.0, x: 0.7440000000000001, y: 1.0, r: 0.3922, g: 0.2745, b: 1.0000),
        (rx: 85.0, ry: 26.0, x: 0.55, y: 1.0, r: 0.1569, g: 0.5490, b: 1.0000),
        (rx: 74.0, ry: 32.0, x: 0.9390000000000001, y: 0.0, r: 1.0000, g: 0.4706, b: 0.1569),
        (rx: 26.0, ry: 42.0, x: 1.0, y: 0.271, r: 0.9412, g: 0.1961, b: 0.7059),
        (rx: 52.0, ry: 48.0, x: 1.0, y: 0.271, r: 0.7059, g: 0.1569, b: 0.9412)]
    static let mask: [(Double, Double)] = [(0.0000, 0), (0.3000, 0), (0.3600, 0.1), (0.4400, 0.35), (0.5200, 1), (0.8000, 1), (0.8600, 0.35), (0.9200, 0.1), (0.9500, 0), (1.0000, 0)]
    static let white: [Bool: [(Double, Double)]] = [true: [(0.0000, 0), (0.5400, 0), (0.5700, 0.1), (0.6000, 0.3), (0.6300, 0.6), (0.6600, 0.75), (0.6900, 0.6), (0.7200, 0.3), (0.7500, 0.1), (0.7800, 0), (1.0000, 0)],
                                                     false: [(0.0000, 0), (0.5400, 0), (0.5700, 0.08), (0.6000, 0.2), (0.6300, 0.4), (0.6600, 0.55), (0.6900, 0.4), (0.7200, 0.2), (0.7500, 0.08), (0.7800, 0), (1.0000, 0)]]
    static let bloom: [Bool: [(Double, Double)]] = [true: [(0.0000, 0), (0.5800, 0), (0.6200, 0.03), (0.6500, 0.08), (0.6700, 0.2), (0.6900, 0.45), (0.7000, 0.85), (0.7050, 0.85), (0.7150, 0.45), (0.7300, 0.2), (0.7500, 0.08), (0.7800, 0.03), (0.8200, 0)],
                                                     false: [(0.0000, 0), (0.5800, 0), (0.6200, 0.02), (0.6500, 0.08), (0.6700, 0.2), (0.6900, 0.4), (0.7000, 0.6), (0.7050, 0.6), (0.7150, 0.4), (0.7300, 0.2), (0.7500, 0.08), (0.7800, 0.02), (0.8200, 0)]]
    // (stroke, inner, bloom, inset shadow alpha, saturation). Opacities are raised from the web md values
    // (dark 0.26/0.42/0.24, light 0.12/0.26/0.34) because the notch is ~6x smaller than the demo card and
    // the bloom can only spill inward; the stroke band is 1.5pt instead of 1pt for the same reason.
    static let dark = (0.4, 0.7, 0.6, 0.27, 1.2)
    static let light = (0.35, 0.5, 0.4, 0.14, 1.5)
    static let turn = 1.96, hueRange = 30.0, huePeriod = 12.0, brightness = 1.3
    static let innerEdge = 28.0, innerShadowBlur = 9.0, bloomBlur = 8.0
}

struct NotchBeam: View {
    let active: Bool
    let dark: Bool
    /// Frozen time for snapshots.
    var at: Double? = nil
    @State private var paused = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: at == nil && paused)) { ctx in
            let t = at ?? ctx.date.timeIntervalSinceReferenceDate
            Canvas { context, size in Self.draw(&context, size: size, t: t, dark: dark) }
        }
        .clipShape(NotchStripShape())
        .opacity(active ? 1 : 0)
        .animation(active ? .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.6) : .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.5), value: active)
        .allowsHitTesting(false)
        .onAppear { paused = !active }
        .onChange(of: active) { _, on in
            if on { paused = false } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { if !active { paused = true } } }
        }
    }

    /// Strokes the beam window along the notch path by arc length: `stops` (the reference's conic tables,
    /// window 30%..95% of a turn) are laid along a 25% stretch of the perimeter whose head sits at `head`.
    private static func strokeWindow(_ c: inout GraphicsContext, path: Path, head: Double, stops: [(Double, Double)],
                                     color: Color, width: CGFloat) {
        let span = 0.28, n = 96
        let lo = 0.30, hi = 0.95
        for i in 0..<n {
            let u0 = Double(i) / Double(n), u1 = Double(i + 1) / Double(n)
            let a = stopsAlpha(stops, lo + (hi - lo) * (u0 + u1) / 2)
            if a <= 0.002 { continue }
            var s0 = head - span + span * u0, s1 = head - span + span * u1
            s0 -= floor(s0); s1 -= floor(s1)
            let seg: Path
            if s1 > s0 { seg = path.trimmedPath(from: s0, to: s1) }
            else { var p = path.trimmedPath(from: s0, to: 1); p.addPath(path.trimmedPath(from: 0, to: s1)); seg = p }
            c.stroke(seg, with: .color(color.opacity(a)), style: StrokeStyle(lineWidth: width, lineCap: .butt))
        }
    }

    private static func stopsAlpha(_ stops: [(Double, Double)], _ t: Double) -> Double {
        if t <= stops[0].0 { return stops[0].1 }
        for i in 1..<stops.count where t <= stops[i].0 {
            let (p0, a0) = stops[i - 1], (p1, a1) = stops[i]
            return p1 > p0 ? a0 + (a1 - a0) * (t - p0) / (p1 - p0) : a1
        }
        return stops[stops.count - 1].1
    }

    /// Lap fraction of the head at time t. Each 9s cycle cruises slowly for 3s (a quarter lap), then a
    /// raised-cosine speed bump adds one full lap over 6s (medium, peak ~0.4 laps/s), so speed rises and falls with no jerk.
    static func headPosition(_ t: Double) -> Double {
        let P = 9.0, D = 6.0, a = P - D, slow = 0.25 / a
        let cycle = floor(t / P), u = t - cycle * P
        var pos = cycle * (slow * P + 1) + slow * u
        if u > a { let x = u - a; pos += (2 / D) * (x / 2 - D / (4 * .pi) * sin(2 * .pi * x / D)) }
        return pos - floor(pos)
    }

    static func draw(_ context: inout GraphicsContext, size: CGSize, t: Double, dark: Bool) {
        let W = size.width, H = size.height
        let rect = CGRect(origin: .zero, size: size)
        // Head position along the perimeter: a slow cruise, then a medium-speed lap, every 9s (see headPosition).
        let head = headPosition(t)
        // Hue ping-pong ±30° over 12s, eased (sine) at the turnarounds.
        let phase = (t / BeamSpecMD.huePeriod).truncatingRemainder(dividingBy: 2)
        let hue = -BeamSpecMD.hueRange + 2 * BeamSpecMD.hueRange * (1 - cos(.pi * phase)) / 2
        let op = dark ? BeamSpecMD.dark : BeamSpecMD.light
        let shape = NotchStripShape().path(in: rect)
        let ink: Color = dark ? .white : .black

        var matrix = ColorMatrix()
        matrix.r1 = Float(BeamSpecMD.brightness); matrix.g2 = Float(BeamSpecMD.brightness); matrix.b3 = Float(BeamSpecMD.brightness)

        func blobs(_ c: inout GraphicsContext, scale: Double, alpha: Double) {
            for b in BeamSpecMD.blobs.reversed() {
                var g = c
                g.translateBy(x: b.x * W, y: b.y * H)
                g.scaleBy(x: b.rx * scale, y: b.ry * scale)
                let col = Color(red: b.r, green: b.g, blue: b.b)
                g.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                       with: .radialGradient(Gradient(colors: [col.opacity(alpha), col.opacity(0)]), center: .zero, startRadius: 0, endRadius: 1))
            }
        }
        func filters(_ c: inout GraphicsContext) {
            c.addFilter(.hueRotation(.degrees(hue)))
            c.addFilter(.colorMatrix(matrix))
            c.addFilter(.saturation(op.4))
        }
        // Inner glow reaches ~0.5 × height (balanced: a soft glow near the edge, the middle stays clear) so the light spreads into the strip as a soft glow, not an edge line;
        // the crisp stroke is kept faint (user preference).
        let fade = max(8, H * 0.5)

        // Inner glow: blobs at 0.9 size / 0.45 alpha plus inset shadow, kept to a feathered band along the
        // border under the same arc-length window.
        context.drawLayer { c in
            c.opacity = op.1
            filters(&c)
            blobs(&c, scale: 0.9, alpha: 0.7)
            var s = c
            s.addFilter(.blur(radius: BeamSpecMD.innerShadowBlur / 3))
            s.stroke(shape, with: .color(ink.opacity(op.3)), lineWidth: 2)
            var m = c
            m.blendMode = .destinationIn
            m.drawLayer { e in
                e.addFilter(.blur(radius: fade / 2))
                strokeWindow(&e, path: shape, head: head, stops: BeamSpecMD.mask, color: .white, width: fade * 2)
            }
        }
        // Stroke: blobs under the white highlight, in the border band, windowed by arc length.
        context.drawLayer { c in
            c.opacity = op.0
            filters(&c)
            blobs(&c, scale: 1, alpha: 1)
            strokeWindow(&c, path: shape, head: head, stops: BeamSpecMD.white[dark]!, color: ink, width: 3)
            var m = c
            m.blendMode = .destinationIn
            m.drawLayer { e in
                strokeWindow(&e, path: shape, head: head, stops: BeamSpecMD.mask, color: .white, width: 3)
            }
        }
        // Bloom: the bright ring at the head, blurred 8px (spills inward; the top edge sits under the bezel).
        context.drawLayer { c in
            c.opacity = op.2
            c.addFilter(.blur(radius: BeamSpecMD.bloomBlur))
            c.addFilter(.colorMatrix(matrix))
            strokeWindow(&c, path: shape, head: head, stops: BeamSpecMD.bloom[dark]!, color: ink, width: 10)
        }
    }
}
