import SwiftUI

// Border Beam "line" type (Libraries.dev by Jakub Antalik, MIT; see ThirdPartyLicenses-thinking-orbs.txt),
// ported from BorderBeamKit's Metal shader to a SwiftUI Canvas with the same keyframes, blobs and
// opacities (mono palette), tinted with the theme accent. A soft glow travels along the notch's bottom
// edge while a focus session runs. Picked with Motion: line, accent-tinted mono, focus-only, 3.1s.

private struct Blob { let w, h, dx, dy, grey: Double; let stops: [(Double, Double)] }
private struct BloomBlob { let xPct: Double?; let dy, w: Double; let wMult: String; let h: Double; let hMult: String; let grey: Double; let stops: [(Double, Double)] }

private enum BeamLine {
    static let travelX: [(Double, Double)] = [(0, 0.06), (10, 0.15), (20, 0.25), (30, 0.35), (40, 0.44), (50, 0.5), (60, 0.56), (70, 0.65), (80, 0.75), (90, 0.85), (100, 0.94)]
    static let travelW: [(Double, Double)] = [(0, 0.5), (10, 0.8), (20, 1.1), (30, 1.3), (40, 1.45), (50, 1.5), (60, 1.45), (70, 1.3), (80, 1.1), (90, 0.8), (100, 0.5)]
    static let edgeFade: [(Double, Double)] = [(0, 0), (12.5, 0), (32.5, 1), (67.5, 1), (87.5, 0), (100, 0)]
    static let breathe: [(Double, Double)] = [(0, 0.8), (25, 1.25), (55, 0.85), (80, 1.3), (100, 0.8)]
    static let spike: [(Double, Double)] = [(0, 0.8), (25, 1.3), (50, 0.9), (75, 1.4), (100, 0.8)]
    static let spike2: [(Double, Double)] = [(0, 1.2), (25, 0.7), (50, 1.4), (75, 0.8), (100, 1.2)]
    static let stroke: [Bool: [Blob]] = [
        true: [
            Blob(w: 36, h: 36, dx: 0, dy: 2, grey: 0.784, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 30, h: 32, dx: 39, dy: 0, grey: 0.667, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 33, h: 28, dx: -36, dy: 2, grey: 0.608, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 29, h: 34, dx: -54, dy: 0, grey: 0.725, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 27, h: 30, dx: 51, dy: -1, grey: 0.647, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 36, h: 24, dx: 21, dy: 1, grey: 0.706, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 30, h: 22, dx: -21, dy: 0, grey: 0.627, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 25, h: 28, dx: 66, dy: 1, grey: 0.686, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 23, h: 30, dx: -66, dy: -1, grey: 0.745, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)])],
        false: [
            Blob(w: 45, h: 36, dx: 0, dy: 2, grey: 0.392, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 35, h: 32, dx: 65, dy: 0, grey: 0.314, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 40, h: 28, dx: -60, dy: 2, grey: 0.353, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 35, h: 34, dx: -90, dy: 0, grey: 0.275, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 38, h: 30, dx: 85, dy: -1, grey: 0.333, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 50, h: 24, dx: 35, dy: 1, grey: 0.373, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 40, h: 22, dx: -35, dy: 0, grey: 0.294, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 35, h: 28, dx: 110, dy: 1, grey: 0.412, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)]),
            Blob(w: 30, h: 30, dx: -110, dy: -1, grey: 0.255, stops: [(0, 1), (0.3333, 0.6667), (0.6667, 0.3333), (1, 0)])]]
    static let inner: [Blob] = [
            Blob(w: 33, h: 30, dx: 0, dy: 0, grey: 0.784, stops: [(0, 0.48), (0.3333, 0.3200), (0.6667, 0.1600), (1, 0)]),
            Blob(w: 24, h: 26, dx: 39, dy: -3, grey: 0.667, stops: [(0, 0.42), (0.3333, 0.2800), (0.6667, 0.1400), (1, 0)]),
            Blob(w: 27, h: 24, dx: -36, dy: 0, grey: 0.608, stops: [(0, 0.48), (0.3333, 0.3200), (0.6667, 0.1600), (1, 0)]),
            Blob(w: 23, h: 28, dx: -54, dy: -2, grey: 0.725, stops: [(0, 0.42), (0.3333, 0.2800), (0.6667, 0.1400), (1, 0)]),
            Blob(w: 24, h: 24, dx: 51, dy: -1, grey: 0.647, stops: [(0, 0.5), (0.3333, 0.3333), (0.6667, 0.1667), (1, 0)]),
            Blob(w: 30, h: 20, dx: 21, dy: 0, grey: 0.706, stops: [(0, 0.45), (0.3333, 0.3000), (0.6667, 0.1500), (1, 0)]),
            Blob(w: 25, h: 18, dx: -21, dy: -2, grey: 0.627, stops: [(0, 0.4), (0.3333, 0.2667), (0.6667, 0.1333), (1, 0)]),
            Blob(w: 21, h: 24, dx: 66, dy: 0, grey: 0.686, stops: [(0, 0.45), (0.3333, 0.3000), (0.6667, 0.1500), (1, 0)]),
            Blob(w: 18, h: 26, dx: -66, dy: -1, grey: 0.745, stops: [(0, 0.52), (0.3333, 0.3467), (0.6667, 0.1733), (1, 0)])]
    static let bloom: [Bool: [BloomBlob]] = [
        true: [
            BloomBlob(xPct: 8, dy: -2, w: 12, wMult: "spike", h: 42, hMult: "h", grey: 0.784, stops: [(0.0000, 0.1400), (0.3000, 0.0900), (0.5900, 0.0450), (0.8800, 0.0000)]),
            BloomBlob(xPct: 22, dy: -4, w: 10, wMult: "spike2", h: 35, hMult: "h", grey: 0.667, stops: [(0.0000, 0.1200), (0.5000, 0.0600), (0.7250, 0.0300), (0.9500, 0.0000)]),
            BloomBlob(xPct: 36, dy: -3, w: 14, wMult: "inv-spike", h: 38, hMult: "h", grey: 0.784, stops: [(0.0000, 0.1400), (0.4000, 0.0980), (0.6500, 0.0490), (0.9000, 0.0000)]),
            BloomBlob(xPct: 50, dy: -2, w: 14, wMult: "spike2", h: 28, hMult: "h", grey: 0.706, stops: [(0.0000, 0.0826), (0.5500, 0.0284), (0.7550, 0.0142), (0.9600, 0.0000)]),
            BloomBlob(xPct: 64, dy: -4, w: 12, wMult: "inv-spike2", h: 40, hMult: "h", grey: 0.745, stops: [(0.0000, 0.1400), (0.3500, 0.0980), (0.6200, 0.0490), (0.8900, 0.0000)]),
            BloomBlob(xPct: 78, dy: -2, w: 7, wMult: "spike", h: 45, hMult: "h", grey: 0.667, stops: [(0.0000, 0.1274), (0.4800, 0.0441), (0.7100, 0.0221), (0.9400, 0.0000)]),
            BloomBlob(xPct: 92, dy: -3, w: 10, wMult: "inv-spike", h: 32, hMult: "h", grey: 0.725, stops: [(0.0000, 0.1400), (0.4200, 0.0980), (0.6650, 0.0490), (0.9100, 0.0000)]),
            BloomBlob(xPct: nil, dy: 1, w: 21, wMult: "spike", h: 15, hMult: "spike2", grey: 1.000, stops: [(0.0000, 0.5000), (0.2000, 0.4500), (0.5000, 0.2500), (1.0000, 0.0000)]),
            BloomBlob(xPct: nil, dy: 0, w: 42, wMult: "w", h: 40, hMult: "h", grey: 1.000, stops: [(0.0000, 0.1500), (0.2500, 0.0600), (0.5500, 0.0150), (0.8000, 0.0000)])],
        false: [
            BloomBlob(xPct: 8, dy: -2, w: 12, wMult: "spike", h: 42, hMult: "h", grey: 0.314, stops: [(0.0000, 0.1400), (0.3000, 0.1100), (0.5900, 0.0550), (0.8800, 0.0000)]),
            BloomBlob(xPct: 22, dy: -4, w: 10, wMult: "spike2", h: 35, hMult: "h", grey: 0.471, stops: [(0.0000, 0.1200), (0.5000, 0.0900), (0.7250, 0.0450), (0.9500, 0.0000)]),
            BloomBlob(xPct: 36, dy: -3, w: 14, wMult: "inv-spike", h: 38, hMult: "h", grey: 0.314, stops: [(0.0000, 0.1400), (0.4000, 0.0784), (0.6500, 0.0392), (0.9000, 0.0000)]),
            BloomBlob(xPct: 50, dy: -2, w: 14, wMult: "spike2", h: 28, hMult: "h", grey: 0.392, stops: [(0.0000, 0.0980), (0.5500, 0.0451), (0.7550, 0.0226), (0.9600, 0.0000)]),
            BloomBlob(xPct: 64, dy: -4, w: 12, wMult: "inv-spike2", h: 40, hMult: "h", grey: 0.275, stops: [(0.0000, 0.1400), (0.3500, 0.0804), (0.6200, 0.0402), (0.8900, 0.0000)]),
            BloomBlob(xPct: 78, dy: -2, w: 7, wMult: "spike", h: 45, hMult: "h", grey: 0.353, stops: [(0.0000, 0.1400), (0.4800, 0.0686), (0.7100, 0.0343), (0.9400, 0.0000)]),
            BloomBlob(xPct: 92, dy: -3, w: 12, wMult: "inv-spike", h: 32, hMult: "h", grey: 0.333, stops: [(0.0000, 0.1400), (0.4200, 0.0764), (0.6650, 0.0382), (0.9100, 0.0000)]),
            BloomBlob(xPct: nil, dy: 0, w: 50, wMult: "w", h: 32, hMult: "h", grey: 0.000, stops: [(0.0000, 0.5000), (0.3000, 0.1800), (0.6000, 0.0300), (0.8500, 0.0000)])]]
    // Theme opacities (stroke, inner, bloom).
    static let dark = (1.14, 0.7, 0.8)
    static let light = (0.16, 0.32, 0.3)

    static func sample(_ t: [(Double, Double)], _ p: Double, ease: Bool) -> Double {
        let pct = p * 100
        if pct <= t[0].0 { return t[0].1 }
        for i in 1..<t.count where pct <= t[i].0 {
            let f = (pct - t[i - 1].0) / max(0.0001, t[i].0 - t[i - 1].0)
            let e = ease ? easeInOut(f) : f
            return t[i - 1].1 + (t[i].1 - t[i - 1].1) * e
        }
        return t[t.count - 1].1
    }
    /// CSS ease-in-out, cubic-bezier(0.42, 0, 0.58, 1).
    static func easeInOut(_ x: Double) -> Double {
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<12 {
            let mt = 1 - t
            let bx = 3 * mt * mt * t * 0.42 + 3 * mt * t * t * 0.58 + t * t * t
            if bx < x { lo = t } else { hi = t }
            t = (lo + hi) / 2
        }
        let mt = 1 - t
        return 3 * mt * t * t + t * t * t - 0 * mt
    }
}

struct NotchBeam: View {
    let active: Bool
    let dark: Bool
    let tint: Color
    var duration: Double = 3.1
    /// Frozen time for snapshots.
    var at: Double? = nil
    @State private var paused = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: at == nil && paused)) { ctx in
            let t = at ?? ctx.date.timeIntervalSinceReferenceDate
            Canvas { context, size in Self.draw(&context, size: size, t: t, duration: duration, dark: dark, tint: tint) }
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

    static func draw(_ context: inout GraphicsContext, size: CGSize, t: Double, duration: Double, dark: Bool, tint: Color) {
        func cyc(_ s: Double) -> Double { (t / (duration * s)).truncatingRemainder(dividingBy: 1) }
        let x = BeamLine.sample(BeamLine.travelX, cyc(1), ease: false)
        let w = BeamLine.sample(BeamLine.travelW, cyc(1), ease: false)
        let edge = BeamLine.sample(BeamLine.edgeFade, cyc(1), ease: false)
        let h = BeamLine.sample(BeamLine.breathe, cyc(1.3), ease: true)
        let sp = BeamLine.sample(BeamLine.spike, cyc(1.33), ease: true)
        let sp2 = BeamLine.sample(BeamLine.spike2, cyc(1.7), ease: true)
        func mult(_ m: String) -> Double {
            switch m { case "spike": sp; case "spike2": sp2; case "inv-spike": 2 - sp; case "inv-spike2": 2 - sp2; case "h": h; case "w": w; default: 1 }
        }
        let W = size.width, H = size.height
        // The web line beam is tuned for a ~360pt-wide card; the notch is ~186pt and 28pt tall.
        let kx = W / 360, ky = 0.6
        let bx = x * W
        // Motion's strength. Mono's extra 0.5 is dropped: the beam is tinted, not grey, and read too faint at notch size.
        let strength = dark ? 0.8 : 1.0
        let base = edge * strength
        let op = dark ? BeamLine.dark : (BeamLine.light.0 * 3, BeamLine.light.1 * 2, BeamLine.light.2 * 2)

        func blob(_ c: inout GraphicsContext, cx: Double, cy: Double, rx: Double, ry: Double, grey: Double, stops: [(Double, Double)]) {
            guard rx > 0.1, ry > 0.1 else { return }
            var g = c
            g.translateBy(x: cx, y: cy)
            g.scaleBy(x: rx, y: ry)
            let lum = dark ? 0.55 + 0.45 * grey : 0.55 + 0.45 * (1 - grey)
            let grad = Gradient(stops: stops.map { .init(color: tint.opacity($0.1 * lum), location: $0.0) })
            g.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                   with: .radialGradient(grad, center: .zero, startRadius: 0, endRadius: 1))
        }
        func ellipseMask(_ c: inout GraphicsContext, rx: Double, ry: Double, soft: Double) {
            var m = c
            m.blendMode = .destinationIn
            m.translateBy(x: bx, y: H)
            m.scaleBy(x: max(1, rx), y: max(1, ry))
            m.fill(Path(CGRect(x: -W, y: -H * 4, width: W * 4, height: H * 8)),
                   with: .radialGradient(Gradient(stops: [.init(color: .white, location: 0), .init(color: .white.opacity(soft), location: 0.45),
                                                          .init(color: .clear, location: 1)]), center: .zero, startRadius: 0, endRadius: 1))
        }
        let shape = NotchStripShape().path(in: CGRect(origin: .zero, size: size))

        // Inner glow hugging the bottom edge.
        context.drawLayer { c in
            c.opacity = base * op.1
            for b in BeamLine.inner {
                blob(&c, cx: bx + b.dx * kx, cy: H - abs(b.dy) * ky, rx: b.w * w * kx, ry: b.h * h * ky, grey: b.grey, stops: b.stops)
            }
            ellipseMask(&c, rx: 78 * w * kx, ry: 60 * h * ky, soft: 0.5)
            var m = c
            m.blendMode = .destinationIn
            m.fill(Path(CGRect(origin: .zero, size: size)),
                   with: .linearGradient(Gradient(colors: [.clear, .white]), startPoint: CGPoint(x: 0, y: H - 28 * ky), endPoint: CGPoint(x: 0, y: H)))
        }
        // Bright stroke riding the border.
        context.drawLayer { c in
            c.opacity = min(1, base * op.0)
            for b in BeamLine.stroke[dark]! {
                blob(&c, cx: bx + b.dx * kx, cy: H + b.dy * ky, rx: b.w * w * kx, ry: b.h * h * ky, grey: b.grey, stops: b.stops)
            }
            // The travelling highlight at the beam's head.
            blob(&c, cx: bx, cy: H + 2 * ky, rx: (dark ? 24 : 35) * w * kx, ry: 28 * h * ky, grey: dark ? 1 : 0,
                 stops: dark ? [(0, 0.38), (0.3, 0.12), (0.65, 0), (1, 0)] : [(0, 0.6), (0.35, 0.25), (0.7, 0), (1, 0)])
            ellipseMask(&c, rx: 78 * w * kx, ry: 60 * h * ky, soft: 0.5)
            var m = c
            m.blendMode = .destinationIn
            m.stroke(shape, with: .color(.white), lineWidth: 3)
        }
        // Soft bloom, blurred.
        context.drawLayer { c in
            c.opacity = base * op.2
            c.addFilter(.blur(radius: 6 * kx * 1.4))
            for b in BeamLine.bloom[dark]! {
                let cx = b.xPct.map { $0 / 100 * W } ?? bx
                blob(&c, cx: cx, cy: H + b.dy * ky, rx: b.w * mult(b.wMult) * kx, ry: b.h * mult(b.hMult) * ky, grey: b.grey, stops: b.stops)
            }
            ellipseMask(&c, rx: 84 * w * kx, ry: 110 * h * ky, soft: 0.5)
        }
    }
}
