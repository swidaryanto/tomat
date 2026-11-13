import SwiftUI

// Border Beam, the libraries.dev/beam default ("md" rotate, colorful) by Jakub Antalik (MIT; see
// ThirdPartyLicenses-thinking-orbs.txt). Ported from BorderBeamKit's beamRotateLayer Metal shader to a
// SwiftUI Canvas with the same spec values: nine fixed color blobs around the border revealed by a
// rotating conic window, a white conic highlight, an edge-faded inner glow with an inset shadow, and a
// blurred bloom ring. One turn every 1.96s, hue drifting ±30° over 12s. On only while focus runs.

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
    static let dark = (0.95, 0.6, 0.7, 0.27, 1.2)
    static let light = (0.85, 0.5, 0.45, 0.14, 1.5)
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
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: at == nil && paused)) { ctx in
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

    private static func conic(_ stops: [(Double, Double)], rgb: Color, angle: Double) -> Gradient {
        Gradient(stops: stops.map { .init(color: rgb.opacity($0.1), location: $0.0) })
    }

    static func draw(_ context: inout GraphicsContext, size: CGSize, t: Double, dark: Bool) {
        let W = size.width, H = size.height
        let rect = CGRect(origin: .zero, size: size)
        let center = CGPoint(x: W / 2, y: H / 2)
        let turn = (t / BeamSpecMD.turn).truncatingRemainder(dividingBy: 1)
        // CSS conic gradients start at 12 o'clock; SwiftUI's at 3 o'clock.
        let startAngle = Angle.degrees(-90 + turn * 360)
        let phase = (t / BeamSpecMD.huePeriod).truncatingRemainder(dividingBy: 2)
        let ping = phase < 1 ? phase : 2 - phase
        let hue = -BeamSpecMD.hueRange + 2 * BeamSpecMD.hueRange * ping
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
        func window(_ c: inout GraphicsContext) {
            var m = c
            m.blendMode = .destinationIn
            m.fill(Path(rect), with: .conicGradient(conic(BeamSpecMD.mask, rgb: .white, angle: 0), center: center, angle: startAngle))
        }
        func filters(_ c: inout GraphicsContext, hueShift: Bool) {
            if hueShift { c.addFilter(.hueRotation(.degrees(hue))) }
            c.addFilter(.colorMatrix(matrix))
            c.addFilter(.saturation(op.4))
        }

        // Inner glow: full shape, blobs at 0.9 size / 0.45 alpha, inset shadow, conic window, edge fade.
        context.drawLayer { c in
            c.opacity = op.1
            filters(&c, hueShift: true)
            blobs(&c, scale: 0.9, alpha: 0.45)
            var s = c
            s.addFilter(.blur(radius: BeamSpecMD.innerShadowBlur / 2))
            s.stroke(shape, with: .color(ink.opacity(op.3)), lineWidth: 2)
            window(&c)
            var m = c
            m.blendMode = .destinationIn
            m.drawLayer { e in
                let k = BeamSpecMD.innerEdge
                e.blendMode = .plusLighter
                let solid = Color.white, clear = Color.white.opacity(0)
                e.fill(Path(rect), with: .linearGradient(Gradient(colors: [solid, clear]), startPoint: .zero, endPoint: CGPoint(x: 0, y: k)))
                e.fill(Path(rect), with: .linearGradient(Gradient(colors: [solid, clear]), startPoint: CGPoint(x: 0, y: H), endPoint: CGPoint(x: 0, y: H - k)))
                e.fill(Path(rect), with: .linearGradient(Gradient(colors: [solid, clear]), startPoint: .zero, endPoint: CGPoint(x: k, y: 0)))
                e.fill(Path(rect), with: .linearGradient(Gradient(colors: [solid, clear]), startPoint: CGPoint(x: W, y: 0), endPoint: CGPoint(x: W - k, y: 0)))
            }
        }
        // Stroke ring: blobs under the white conic highlight, in the 1pt border band, conic window.
        context.drawLayer { c in
            c.opacity = op.0
            filters(&c, hueShift: true)
            blobs(&c, scale: 1, alpha: 1)
            c.fill(Path(rect), with: .conicGradient(conic(BeamSpecMD.white[dark]!, rgb: ink, angle: 0), center: center, angle: startAngle))
            window(&c)
            var m = c
            m.blendMode = .destinationIn
            m.stroke(shape, with: .color(.white), lineWidth: 3)
        }
        // Bloom: the bright conic ring in the border band, blurred 8px.
        context.drawLayer { c in
            c.opacity = op.2
            c.addFilter(.blur(radius: BeamSpecMD.bloomBlur))
            c.addFilter(.colorMatrix(matrix))
            c.drawLayer { r in
                r.fill(Path(rect), with: .conicGradient(conic(BeamSpecMD.bloom[dark]!, rgb: ink, angle: 0), center: center, angle: startAngle))
                var m = r
                m.blendMode = .destinationIn
                m.stroke(shape, with: .color(.white), lineWidth: 3)
            }
        }
    }
}
