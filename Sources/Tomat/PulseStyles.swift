import SwiftUI
import AppKit
import Observation

// Three more notch pulse looks, drawn with Canvas. Wave and Glow at up to 30 fps;
// Liquid follows the display refresh (up to 120 Hz on ProMotion), Motion v3 + research notes.
//   Wave:   three Siri-style sine lines, tapered (1−u²)², one per band, over a faint centre line.
//   Glow:   a 30×10pt capsule ring with a bright and a dim arc travelling round it by arc length.
//   Liquid: a nearly-still outline; life comes from colour drifting inside (WhatsApp Live tempo).
// Rules: audio never sets an angle or phase. Every phase is integrated (phase += speed·dt); audio only
// changes speeds and amplitudes, so nothing hops or teleports. Wave/Glow stopping ramps speeds to 0
// over 400ms (ease-out cubic) where they are, never tweening a phase. Liquid speeds decay exponentially
// with τ=300ms and freeze in place.

/// Everything one frame needs: band envelopes, how alive it is, and the integrated phases.
struct PulseLook {
    var bass = 0.0, mid = 0.0, treble = 0.0, energy = 0.0
    /// Liquid-only: energy (mesh speed, 600ms), treble (highlight, 200ms), mid lagged ~100ms behind scale.
    var liqEnergy = 0.0, liqTreble = 0.0, shapeLagMid = 0.0
    /// Liquid speed gate: exponential, τ=300ms. Wave/Glow still use `level`.
    var liqGate = 0.0
    /// 0 stopped … 1 moving. Ease-out cubic over 400ms on every change (Wave / Glow).
    var level = 0.0
    /// 0 timer wave … 1 music, eased so switching never jumps.
    var musicMix = 0.0
    /// Reduce Motion or Low Power: a still frame; bass only changes opacity.
    var reduced = false
    var wave: [Double] = [0, 0.9, 2.1]          // radians
    var waveBreath = 0.0, glowBreath = 0.0, liquidBreath = 0.0
    var glowHead = 0.0                          // fraction of the perimeter, 0…1
    var liquid: [Double] = [0, 1.3, 2.9]        // p2…p4, radians (periods 7, 11, 17s)
    var mesh: [Double] = [0, 1.1, 2.2, 3.4, 4.6, 0.7]  // Ax,Ay,Bx,By,Cx,Cy
    var shapeRot = 0.0                          // whole-outline rotation, 24s
    var shine = -Double.pi * 0.75               // liquid highlight angle, 14s
    var radius = 0.9, radiusV = 0.0             // liquid size (×R) on a spring
    var amp: [Double] = [0, 0, 0]               // a2, a3, a4, sprung
    var ampV: [Double] = [0, 0, 0]
}

/// Band envelopes (50ms attack, 250ms release), the settle ramp, and the phase integrators.
final class PulseClock {
    private var last: Double?
    private var look = PulseLook()
    private var bands = [Double](repeating: 0, count: 9)
    private var levelTarget = -1.0, levelFrom = 0.0, levelStart = 0.0

    func step(now: Double, live: Bool, music: [Double]?, still: Bool) -> PulseLook {
        let dt = last.map { min(0.1, max(0, now - $0)) } ?? 0
        last = now
        let target = (music?.count ?? 0) >= 9 ? music!.map { min(1, max(0, $0)) } : [Double](repeating: 0, count: 9)
        for i in 0..<9 {
            let tau = target[i] > bands[i] ? 0.05 : 0.25
            bands[i] += (target[i] - bands[i]) * (1 - exp(-dt / tau))
        }
        func avg(_ r: Range<Int>) -> Double { r.map { bands[$0] }.reduce(0, +) / Double(r.count) }
        look.bass = avg(0..<3); look.mid = avg(3..<6); look.treble = avg(6..<9); look.energy = avg(0..<9)
        look.musicMix += ((music != nil ? 1.0 : 0.0) - look.musicMix) * (1 - exp(-dt / 0.2))
        look.reduced = still

        // Wave / Glow settle: ease-out cubic over 400ms from wherever it is.
        let want = live ? 1.0 : 0.0
        if want != levelTarget { levelTarget = want; levelFrom = look.level; levelStart = now }
        let p = min(1, max(0, (now - levelStart) / 0.4))
        look.level = levelFrom + (levelTarget - levelFrom) * (1 - pow(1 - p, 3))

        // Liquid speed gate: exponential decay τ=300ms. Still frame under Reduce Motion / Low Power.
        let gateTarget = (still || !live) ? 0.0 : 1.0
        look.liqGate += (gateTarget - look.liqGate) * (1 - exp(-dt / 0.3))
        // Mesh energy, 600ms one-pole. Treble (highlight only), 200ms.
        look.liqEnergy += (look.energy - look.liqEnergy) * (1 - exp(-dt / 0.6))
        look.liqTreble += (look.treble - look.liqTreble) * (1 - exp(-dt / 0.2))
        // Shape follows the bass scale by ~100ms (follow-through). Centre stays fixed.
        look.shapeLagMid += (look.mid - look.shapeLagMid) * (1 - exp(-dt / 0.10))

        let k = still ? 0 : look.level          // Wave / Glow speed scale
        let mix = look.musicMix
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * mix }
        let tau = 2 * Double.pi

        // Wave: 0.5 / 0.7 / 0.9 cycles/s × (1 + 0.8·energy); timer wave 0.2 cycles/s.
        for (i, base) in [0.5, 0.7, 0.9].enumerated() {
            look.wave[i] += tau * lerp(0.2, base * (1 + 0.8 * look.energy)) * k * dt
        }
        look.waveBreath += tau / 4 * k * dt
        // Glow: (0.35 + 0.9·treble) rev/s, max 1.25; timer wave 0.2 rev/s.
        look.glowHead = (look.glowHead + lerp(0.2, min(1.25, 0.35 + 0.9 * look.treble)) * k * dt).truncatingRemainder(dividingBy: 1)
        look.glowBreath += tau / 3 * k * dt

        // Liquid. Outline phase speeds are fixed (periods 7, 11, 17s); audio never changes them.
        let kLiq = still ? 0.0 : look.liqGate
        for (i, period) in [7.0, 11.0, 17.0].enumerated() {
            look.liquid[i] += tau / period * kLiq * dt
        }
        look.shapeRot += tau / 24 * kLiq * dt
        look.shine += tau / 14 * kLiq * dt
        look.liquidBreath += tau / 4.5 * kLiq * dt
        // Inner mesh speed only: ×(1 + 0.9·smoothed energy); idle / timer wave 0.5×.
        let meshSpd = lerp(0.5, 1 + 0.9 * look.liqEnergy) * kLiq
        for (i, period) in [5.3, 7.1, 6.7, 9.4, 8.9, 11.3].enumerated() {
            look.mesh[i] += tau / period * meshSpd * dt
        }

        // Scale leads on bass: R × (1 + 0.06·bass), no-bounce spring (195, 28).
        // Idle / timer wave: ±2% breath on a 4.5s sine. Settles to 0.9.
        let breath = 1 + 0.02 * sin(look.liquidBreath)
        let liveR = lerp(breath, 1 + 0.06 * look.bass)
        let radGoal = still ? 1.0 : 0.9 + (liveR - 0.9) * look.liqGate

        // Outline amps on a critically damped spring (170, 26), retargeted from the current value.
        // a2 0.025…0.045 from lagged mids; a3 0.02; a4 0.012. Idle uses the minima. Soft cap 0.08.
        let gate = look.liqGate
        var ampGoal = [
            (0.025 + 0.020 * look.shapeLagMid * mix) * gate,
            0.020 * gate,
            0.012 * gate]
        let tot = ampGoal.reduce(0, +)
        if tot > 0 {
            let soft = 0.08 * tanh(tot / 0.08)
            ampGoal = ampGoal.map { $0 * soft / tot }
        }

        var left = dt
        while left > 0 {
            let h = min(left, 1.0 / 240)
            look.radiusV += (195 * (radGoal - look.radius) - 28 * look.radiusV) * h
            look.radius += look.radiusV * h
            for i in 0..<3 {
                look.ampV[i] += (170 * (ampGoal[i] - look.amp[i]) - 26 * look.ampV[i]) * h
                look.amp[i] += look.ampV[i] * h
            }
            left -= h
        }
        if dt == 0 { look.radius = radGoal; look.amp = ampGoal }
        return look
    }
}

enum PulseArt {
    /// The slot in the notch: Wave is 36pt across, the others sit centred in it.
    /// Integer size so the slot centres on a whole point; path points stay fractional (no snapping).
    static let size = CGSize(width: 36, height: 18)

    /// `light`: light theme (glow opacity ×0.6). `alpha` dims the whole drawing.
    static func draw(_ c: inout GraphicsContext, style: PulseStyle, look: PulseLook, tint: Color,
                     alpha: Double = 1, light: Bool = false, size: CGSize = size) {
        c.opacity = alpha * (look.reduced ? 0.8 + 0.2 * look.bass : 1)
        c.drawLayer { layer in
            switch style {
            case .wave: wave(&layer, look, tint, light, size)
            case .glow: glow(&layer, look, tint, light, size)
            case .liquid: liquid(&layer, look, tint, light, size)
            default: break
            }
        }
    }

    // MARK: Wave

    private static func wave(_ c: inout GraphicsContext, _ l: PulseLook, _ tint: Color, _ light: Bool, _ s: CGSize) {
        let w = 36.0, x0 = (s.width - w) / 2, cy = s.height / 2
        var centre = Path(); centre.move(to: CGPoint(x: x0, y: cy)); centre.addLine(to: CGPoint(x: x0 + w, y: cy))
        c.stroke(centre, with: .color(tint.opacity(0.2)), lineWidth: 0.5)
        let k = l.reduced ? 1 : l.level
        let mix = l.reduced ? 0 : l.musicMix
        let breath = l.reduced ? 1 : 1 + 0.3 * sin(l.waveBreath)
        // Back to front: treble, mids, bass.
        let layers: [(band: Double, cycles: Double, stroke: CGFloat, op: Double, idle: Double, phase: Double)] = [
            (l.treble, 2.6, 0.6, 0.4, 0.6, l.wave[2]),
            (l.mid, 1.8, 0.9, 0.6, 1.0, l.wave[1]),
            (l.bass, 1.2, 1.2, 1.0, 1.5, l.wave[0])]
        for x in layers {
            let music = min(5, 0.8 + 4.2 * x.band)
            let amp = (x.idle * breath + (music - x.idle * breath) * mix) * k
            let op = 0.5 + (x.op - 0.5) * k        // settles onto one flat line at 0.5
            var p = Path()
            let n = 60
            for i in 0...n {
                let u = -1 + 2 * Double(i) / Double(n)
                let taper = pow(1 - u * u, 2)
                let y = cy - amp * sin(2 * Double.pi * x.cycles * u - x.phase) * taper
                let pt = CGPoint(x: x0 + (u + 1) / 2 * w, y: y)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            c.stroke(p, with: .color(tint.opacity(op)), style: StrokeStyle(lineWidth: x.stroke, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: Glow

    /// Point at fraction `f` of a capsule's perimeter, by arc length, starting top-centre, clockwise.
    private static func capsulePoint(_ f: Double, rect: CGRect) -> CGPoint {
        let r = rect.height / 2, straight = rect.width - 2 * r
        let per = 2 * straight + 2 * Double.pi * r
        var d = (f - floor(f)) * per
        let top = rect.minY, bottom = rect.maxY, left = rect.minX + r, right = rect.maxX - r
        // top-centre → top-right
        if d < straight / 2 { return CGPoint(x: rect.midX + d, y: top) }
        d -= straight / 2
        let arc = Double.pi * r
        if d < arc { let a = -Double.pi / 2 + d / r; return CGPoint(x: right + r * cos(a), y: rect.midY + r * sin(a)) }
        d -= arc
        if d < straight { return CGPoint(x: right - d, y: bottom) }
        d -= straight
        if d < arc { let a = Double.pi / 2 + d / r; return CGPoint(x: left + r * cos(a), y: rect.midY + r * sin(a)) }
        d -= arc
        return CGPoint(x: left + d, y: top)
    }

    private static func glow(_ c: inout GraphicsContext, _ l: PulseLook, _ tint: Color, _ light: Bool, _ s: CGSize) {
        let rect = CGRect(x: (s.width - 30) / 2, y: (s.height - 10) / 2, width: 30, height: 10)
        let k = l.reduced ? 1 : l.level
        let mix = l.reduced ? 0 : l.musicMix
        let base = 0.35 + (0.25 - 0.35) * k                 // settles to a uniform ring at 0.35
        let bright = 0.75 + 0.25 * l.mid
        let stroke = 1.0 + 0.4 * l.mid
        let n = 144
        func gauss(_ d: Double, _ sigma: Double) -> Double { exp(-0.5 * (d / sigma) * (d / sigma)) }
        func dist(_ a: Double, _ b: Double) -> Double { let x = abs(a - b).truncatingRemainder(dividingBy: 1); return min(x, 1 - x) }
        var arcs: [(Path, Double)] = []
        for i in 0..<n {
            let f0 = Double(i) / Double(n), f1 = Double(i + 1) / Double(n), fm = (f0 + f1) / 2
            // Bright arc: 30% of the perimeter, peak 1. Dim arc: opposite, 18%, peak 0.45.
            let a = gauss(dist(fm, l.glowHead), 0.30 / 4) + 0.45 * gauss(dist(fm, l.glowHead + 0.5), 0.18 / 4)
            var p = Path(); p.move(to: capsulePoint(f0, rect: rect)); p.addLine(to: capsulePoint(f1 + 0.002, rect: rect))
            arcs.append((p, min(1, a * bright) * k))
        }
        // Glow: blur 1.5…4pt and opacity 0.3…0.7 from bass; timer wave 0.3…0.45 on a 3s sine. ×0.6 on light.
        let glowOp = ((0.375 + 0.075 * sin(l.glowBreath)) + ((0.3 + 0.4 * l.bass) - (0.375 + 0.075 * sin(l.glowBreath))) * mix) * k * (light ? 0.6 : 1)
        if glowOp > 0.01 {
            var g = c
            g.addFilter(.blur(radius: min(4, 1.5 + 2.5 * l.bass)))
            g.opacity = glowOp
            for (p, a) in arcs where a > 0.02 { g.stroke(p, with: .color(tint.opacity(a)), lineWidth: stroke + 1.5) }
        }
        let ring = Path(roundedRect: rect, cornerRadius: rect.height / 2)
        c.stroke(ring, with: .color(tint.opacity(base)), lineWidth: 1)
        for (p, a) in arcs where a > base {
            c.stroke(p, with: .color(tint.opacity(a)), style: StrokeStyle(lineWidth: stroke, lineCap: .butt))
        }
    }

    // MARK: Liquid (v3)

    /// Accent shifted in hue / lightness. Grey or white accents use a lightness-only offset.
    private static func meshColor(_ tint: Color, hueShift: Double, light: Double, grayLight: Double) -> Color {
        let ns = NSColor(tint).usingColorSpace(.sRGB) ?? NSColor(white: 0.5, alpha: 1)
        var h: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &sat, brightness: &bri, alpha: &a)
        let grey = Double(sat) < 0.08
        var nh = Double(h) + (grey ? 0 : hueShift / 360)
        nh -= floor(nh)
        let nb = min(1, max(0, Double(bri) + (grey ? grayLight : light)))
        return Color(nsColor: NSColor(calibratedHue: CGFloat(nh), saturation: sat, brightness: CGFloat(nb), alpha: a))
    }

    private static func liquid(_ c: inout GraphicsContext, _ l: PulseLook, _ tint: Color, _ lightTheme: Bool, _ s: CGSize) {
        // Slot centred on a whole point; the blob's centre never moves. Path points stay subpixel.
        let center = CGPoint(x: (s.width / 2).rounded(), y: (s.height / 2).rounded())
        let gate = l.reduced ? 0.0 : l.liqGate
        let mix = l.reduced ? 0.0 : l.musicMix
        let R = 5 * (l.reduced ? 1 : l.radius)
        var a = l.reduced ? [0.0, 0.0, 0.0] : l.amp
        let total = a.reduce(0, +)
        if total > 0 {
            let soft = 0.08 * tanh(total / 0.08)
            a = a.map { $0 * soft / total }
        }
        let n = 64
        var pts: [CGPoint] = []
        pts.reserveCapacity(n)
        for i in 0..<n {
            let th = Double(i) / Double(n) * 2 * Double.pi + l.shapeRot
            var d = 1.0
            for j in 0..<3 { d += a[j] * sin(Double(j + 2) * th + l.liquid[j]) }
            pts.append(CGPoint(x: center.x + R * d * cos(th), y: center.y + R * d * sin(th)))
        }
        var blob = Path()
        blob.move(to: pts[0])
        for i in 0..<n {
            let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            blob.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        blob.closeSubpath()

        // Settles to a clean 0.9R circle at 0.65 opacity, keeping the gradient.
        c.opacity *= l.reduced ? 1 : 0.65 + 0.35 * gate

        let glowOp = ((0.30 + 0.20 * l.bass * mix) * (l.reduced ? 1 : max(gate, 0.35))) * (lightTheme ? 0.6 : 1)
        // Single blur ≤2.5pt for the outer glow and the feathered edge. No extra blur passes.
        var glow = c
        glow.addFilter(.blur(radius: 2.5))
        glow.fill(blob, with: .color(tint.opacity(glowOp)))

        let colA = tint
        let colB = meshColor(tint, hueShift: 20, light: 0.10, grayLight: 0.12)
        let colC = meshColor(tint, hueShift: -15, light: -0.15, grayLight: -0.18)
        // Bass lifts the centre by up to +15% brightness.
        let colCenter = meshColor(tint, hueShift: 0, light: 0.15 * l.bass * mix, grayLight: 0.15 * l.bass * mix)

        var inner = c
        inner.clip(to: blob)
        // Opaque base so the beam behind cannot flash through, then three drifting radial spots (0.8R).
        // Softness comes from the gradient falloff (no second blur, so 120 Hz can keep up).
        inner.fill(blob, with: .color(tint))
        let phi = [0.0, 2 * Double.pi / 3, 4 * Double.pi / 3]
        let colors = [colA, colB, colC]
        for sIdx in 0..<3 {
            let px = center.x + 0.35 * R * sin(l.mesh[sIdx * 2])
            let py = center.y + 0.30 * R * sin(l.mesh[sIdx * 2 + 1] + phi[sIdx])
            let rad = 0.8 * R
            let spot = Path(ellipseIn: CGRect(x: px - rad, y: py - rad, width: rad * 2, height: rad * 2))
            inner.fill(spot, with: .radialGradient(
                Gradient(colors: [colors[sIdx], colors[sIdx].opacity(0)]),
                center: CGPoint(x: px, y: py), startRadius: 0, endRadius: rad))
        }
        // Centre brightness (bass), a soft wash at the fixed centre.
        let cRad = 0.45 * R
        inner.fill(Path(ellipseIn: CGRect(x: center.x - cRad, y: center.y - cRad, width: cRad * 2, height: cRad * 2)),
                   with: .radialGradient(Gradient(colors: [colCenter.opacity(0.55), colCenter.opacity(0)]),
                                         center: center, startRadius: 0, endRadius: cRad))

        func softSpot(_ at: CGPoint, rx: Double, ry: Double, color: Color) {
            let rect = CGRect(x: at.x - rx, y: at.y - ry, width: rx * 2, height: ry * 2)
            inner.fill(Path(ellipseIn: rect),
                       with: .radialGradient(Gradient(colors: [color, color.opacity(0)]),
                                             center: at, startRadius: 0, endRadius: max(rx, ry)))
        }
        // Studio volume: soft white upper-left (25–35%), faint darker lower-right inner edge.
        softSpot(CGPoint(x: center.x - 0.28 * R, y: center.y - 0.28 * R),
                 rx: 0.50 * R, ry: 0.38 * R, color: .white.opacity(lightTheme ? 0.25 : 0.32))
        let darker = meshColor(tint, hueShift: 0, light: -0.15, grayLight: -0.18)
        softSpot(CGPoint(x: center.x + 0.28 * R, y: center.y + 0.30 * R),
                 rx: 0.42 * R, ry: 0.32 * R, color: darker.opacity(lightTheme ? 0.18 : 0.22))

        // Rotating highlight, 14s, offset 0.30R; opacity 0.25…0.45 from smoothed treble.
        let hop = 0.25 + 0.20 * l.liqTreble * mix
        softSpot(CGPoint(x: center.x + 0.30 * R * cos(l.shine), y: center.y + 0.30 * R * sin(l.shine)),
                 rx: 0.42 * R, ry: 0.30 * R, color: .white.opacity(hop * (lightTheme ? 0.85 : 1)))

        // Soft 0.6pt inner rim, 15% darker — a faint stroke, no hard rim and no extra blur.
        let rim = meshColor(tint, hueShift: 0, light: -0.15, grayLight: -0.15)
        inner.stroke(blob, with: .color(rim.opacity(0.35)), lineWidth: 0.6)
    }
}

/// Ticks on the main run loop's common mode. `TimelineView(.animation)` does not fire
/// inside the non-key notch NSPanel, so Wave, Glow and Liquid froze or ignored the song.
@Observable
final class PulseTicker {
    var now = Date().timeIntervalSinceReferenceDate
    private var timer: Timer?

    func setRunning(_ running: Bool, fps: Double) {
        timer?.invalidate()
        timer = nil
        guard running, fps > 0 else { return }
        let t = Timer(timeInterval: 1.0 / fps, repeats: true) { [weak self] _ in
            self?.now = Date().timeIntervalSinceReferenceDate
        }
        t.tolerance = 1.0 / fps * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        now = Date().timeIntervalSinceReferenceDate
    }

    deinit { timer?.invalidate() }
}

/// The notch slot for Wave, Glow and Liquid. Liquid at 120 fps, Wave and Glow at 30.
/// Low Power and Reduce Motion show a still frame.
struct NotchPulseArt: View {
    let style: PulseStyle
    let isRunning: Bool
    let reduceMotion: Bool
    let color: Color
    let idle: Color
    let levels: [Double]?
    @AppStorage(Pref.theme) private var themeID = "midnight"
    @State private var clock = PulseClock()
    @State private var ticker = PulseTicker()
    @State private var settled = false

    var body: some View {
        let live = levels != nil || isRunning
        let still = reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        let light = !Theme.named(themeID).isDark
        let look = clock.step(now: ticker.now, live: live, music: levels, still: still)
        Canvas(rendersAsynchronously: false) { context, _ in
            PulseArt.draw(&context, style: style, look: look, tint: color, light: light)
        }
        .frame(width: PulseArt.size.width, height: PulseArt.size.height)
        .onAppear { settle(); syncTicker(live: live, still: still) }
        .onDisappear { ticker.setRunning(false, fps: 0) }
        .onChange(of: live) { _, v in settle(); syncTicker(live: v, still: still) }
        .onChange(of: reduceMotion) { _, _ in settle(); syncTicker(live: live, still: still) }
        .onChange(of: settled) { _, _ in syncTicker(live: live, still: still) }
#if DEV_TOOLS
        .onChange(of: ticker.now) { _, _ in Self.trace(look: look, levels: levels) }
#endif
    }

    private func syncTicker(live: Bool, still: Bool) {
        let running = !((!live || still) && settled)
        let fps = (style == .liquid && !still) ? 120.0 : 30.0
        ticker.setRunning(running, fps: fps)
    }
}

extension NotchPulseArt {
    fileprivate func settle() {
        settled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { settled = true }
    }

#if DEV_TOOLS
    /// When `TOMAT_MUSIC_DEBUG` is set, append the levels the pulse actually saw (throttled).
    private static var lastTrace = 0.0
    fileprivate static func trace(look: PulseLook, levels: [Double]?) {
        guard let dir = ProcessInfo.processInfo.environment["TOMAT_MUSIC_DEBUG"], !dir.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastTrace >= 0.1 else { return }
        lastTrace = now
        let maxv = levels?.max() ?? -1
        let bands = levels?.map { String(format: "%.2f", $0) }.joined(separator: ",") ?? "nil"
        let line = String(format: "%.3f max=%.3f energy=%.3f bass=%.3f mid=%.3f treble=%.3f bands=%@\n",
                          now, maxv, look.energy, look.bass, look.mid, look.treble, bands)
        let url = URL(fileURLWithPath: dir).appendingPathComponent("levels.log")
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
#endif
}
