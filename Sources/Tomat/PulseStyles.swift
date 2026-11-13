import SwiftUI

// Three more notch pulse looks, drawn with Canvas at up to 30 fps:
//   Wave:   Siri-style sine ribbons, tapered at both ends, height from the bass/mid/treble envelopes.
//   Glow:   an Apple Intelligence-style lit ring around a tiny capsule; a soft light sweeps round it.
//   Liquid: Gemini/ChatGPT voice-mode goo; three drops drift and merge, swelling with the music.
// Everything moves continuously (phases only ever advance, sizes follow smoothed envelopes), so nothing
// hops or teleports. Without music the timer drives a slow wave; stopping eases to a still frame.

/// What one frame draws: smoothed bands, how alive it is (0 still … 1 moving) and the running phases.
struct PulseLook {
    var bass = 0.0, mid = 0.0, treble = 0.0
    var activity = 0.0
    var phase = 0.0
    var spin = -Double.pi / 2
}

/// Same envelopes as the orb: 50ms attack, 250ms release on each band; activity eases in over ~200ms and
/// out over ~400ms; phases advance by speed × activity, so a speed change or a stop never jumps.
final class PulseClock {
    private var last: Double?
    private var look = PulseLook()

    func step(now: Double, live: Bool, music: [Double]?, still: Bool) -> PulseLook {
        let dt = last.map { min(0.1, max(0, now - $0)) } ?? 0
        last = now
        var target = (bass: 0.0, mid: 0.0, treble: 0.0)
        if let m = music, m.count >= 9 {
            func avg(_ r: Range<Int>) -> Double { min(1, pow(r.map { m[$0] }.reduce(0, +) / Double(r.count), 0.8) * 1.35) }
            target = (avg(0..<3), avg(3..<6), avg(6..<9))
        } else if live && !still {
            // The timer wave: a slow, even breath in three staggered bands.
            func w(_ p: Double) -> Double { 0.22 + 0.3 * (sin(now * 2.2 - p) + 1) / 2 }
            target = (w(0), w(1.1), w(2.2))
        } else if live {
            target = (0.3, 0.3, 0.3)
        }
        func env(_ v: inout Double, _ to: Double) {
            let tau = to > v ? 0.05 : 0.25
            v += (to - v) * (1 - exp(-dt / tau))
        }
        env(&look.bass, target.bass); env(&look.mid, target.mid); env(&look.treble, target.treble)
        let want = live && !still ? 1.0 : 0.0
        look.activity += (want - look.activity) * (1 - exp(-dt / (want > look.activity ? 0.07 : 0.13)))
        let energy = look.bass * 0.5 + look.mid * 0.3 + look.treble * 0.2
        look.phase += dt * (1.2 + 2.4 * energy) * look.activity
        look.spin += dt * 2 * Double.pi * (0.22 + 0.45 * look.treble) * look.activity
        return look
    }
}

/// The three new looks. `size` is the slot in the notch (30×18pt).
enum PulseArt {
    static let size = CGSize(width: 30, height: 18)

    /// `alpha` dims the whole drawing (idle), so overlapping layers don't show through each other.
    static func draw(_ c: inout GraphicsContext, style: PulseStyle, look: PulseLook, tint: Color, alpha: Double = 1, size: CGSize = size) {
        c.opacity = alpha
        c.drawLayer { layer in
            switch style {
            case .wave: wave(&layer, look, tint, size)
            case .glow: glow(&layer, look, tint, size)
            case .liquid: liquid(&layer, look, tint, size)
            default: break
            }
        }
    }

    // MARK: Wave

    private static func wave(_ c: inout GraphicsContext, _ l: PulseLook, _ tint: Color, _ s: CGSize) {
        let w = s.width - 2, x0 = 1.0, cy = s.height / 2
        let maxA = s.height / 2 - 1.5
        // Back to front: treble (thin, fast), mid, bass (main line). Rest height keeps a calm ripple when still.
        let curves: [(band: Double, freq: Double, speed: Double, offset: Double, width: CGFloat, alpha: Double)] = [
            (l.treble, 2.6, 1.7, 2.1, 0.8, 0.32),
            (l.mid, 1.9, -1.25, 0.9, 0.9, 0.55),
            (l.bass, 1.35, 1.0, 0, 1.4, 1.0)]
        // A faint guide line, like Siri's support wave.
        var guide = Path(); guide.move(to: CGPoint(x: x0, y: cy)); guide.addLine(to: CGPoint(x: x0 + w, y: cy))
        c.stroke(guide, with: .color(tint.opacity(0.18)), lineWidth: 0.6)
        for k in curves {
            let amp = maxA * (0.16 + 0.84 * min(1, k.band * (0.35 + 0.65 * l.activity)))
            var p = Path()
            let n = 48
            for i in 0...n {
                let u = Double(i) / Double(n)
                let taper = pow(sin(Double.pi * u), 2)
                let y = cy + amp * taper * sin(2 * Double.pi * k.freq * u - l.phase * k.speed * 2.2 + k.offset)
                let pt = CGPoint(x: x0 + w * u, y: y)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            if k.alpha == 1.0 {
                var glow = c
                glow.addFilter(.blur(radius: 1.6))
                glow.stroke(p, with: .color(tint.opacity(0.35 + 0.4 * l.bass)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            }
            c.stroke(p, with: .color(tint.opacity(k.alpha)), style: StrokeStyle(lineWidth: k.width, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: Glow

    private static func glow(_ c: inout GraphicsContext, _ l: PulseLook, _ tint: Color, _ s: CGSize) {
        let breathe = 1.2 * l.bass
        let rect = CGRect(x: 3.5 - breathe / 2, y: 4.5 - breathe / 2, width: s.width - 7 + breathe, height: s.height - 9 + breathe)
        let shape = Path(roundedRect: rect, cornerRadius: rect.height / 2)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let lift = 0.55 + 0.45 * l.mid
        // A lit arc that travels round the ring: bright head, long fading tail, a dimmer twin opposite.
        let stops: [Gradient.Stop] = [
            .init(color: tint.opacity(lift), location: 0),
            .init(color: tint.opacity(0.7 * lift), location: 0.04),
            .init(color: tint.opacity(0.25), location: 0.16),
            .init(color: tint.opacity(0.1), location: 0.34),
            .init(color: tint.opacity(0.65 * lift), location: 0.5),
            .init(color: tint.opacity(0.1), location: 0.66),
            .init(color: tint.opacity(0.1), location: 0.84),
            .init(color: tint.opacity(0.4 * lift), location: 0.96),
            .init(color: tint.opacity(lift), location: 1)]
        let shading = GraphicsContext.Shading.conicGradient(Gradient(stops: stops), center: center, angle: .radians(l.spin))
        // Soft inner light, then the bloom, then the crisp ring.
        c.fill(shape, with: .color(tint.opacity(0.05 + 0.2 * l.bass * max(0.3, l.activity))))
        var bloom = c
        bloom.addFilter(.blur(radius: 2.4 + 1.4 * l.bass))
        bloom.stroke(shape, with: shading, lineWidth: 3 + 2.2 * l.bass)
        bloom.stroke(shape, with: shading, lineWidth: 1.5)
        c.stroke(shape, with: .color(tint.opacity(0.18)), lineWidth: 1)
        c.stroke(shape, with: shading, lineWidth: 1.4)
    }

    // MARK: Liquid

    private static func liquid(_ c: inout GraphicsContext, _ l: PulseLook, _ tint: Color, _ s: CGSize) {
        let cx = s.width / 2, cy = s.height / 2
        // Three drops on slow, different orbits (no shared period, so it never looks looped), kept close
        // enough that they always stay joined: one wobbling liquid shape, never separate dots.
        // Radius follows one band each.
        let drops: [(band: Double, rx: Double, ry: Double, w: Double, o: Double, r: Double)] = [
            (l.bass, 4.2, 0.8, 0.7, 0, 4.1),
            (l.mid, 5.4, 1.0, -0.55, 2.2, 3.7),
            (l.treble, 5.0, 0.9, 1.0, 4.1, 3.4)]
        var balls: [CGRect] = []
        for d in drops {
            let a = l.phase * d.w * 0.9 + d.o
            // Going still, the drops flow together into one calm blob.
            let spread = 0.35 + 0.65 * l.activity
            let x = cx + d.rx * spread * sin(a), y = cy + d.ry * spread * sin(a * 1.7 + d.o)
            let r = d.r * (0.95 + 0.35 * d.band)
            balls.append(CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        // Halo under the goo.
        var halo = c
        halo.addFilter(.blur(radius: 3))
        for b in balls { halo.fill(Path(ellipseIn: b.insetBy(dx: -1, dy: -1)), with: .color(tint.opacity(0.22 + 0.2 * l.bass))) }
        // Metaballs: blur the drops together, then cut at half alpha for one smooth liquid outline.
        c.drawLayer { layer in
            layer.addFilter(.alphaThreshold(min: 0.5, color: tint))
            layer.addFilter(.blur(radius: 2.6))
            for b in balls { layer.fill(Path(ellipseIn: b), with: .color(.black)) }
        }
    }
}

/// The notch slot for Wave, Glow and Liquid: live at up to 30 fps, a still frame otherwise.
struct NotchPulseArt: View {
    let style: PulseStyle
    let isRunning: Bool
    let reduceMotion: Bool
    let color: Color
    let idle: Color
    let levels: [Double]?
    @State private var clock = PulseClock()
    @State private var settled = false

    var body: some View {
        let live = levels != nil || isRunning
        let still = reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: (!live || still) && settled)) { ctx in
            let look = clock.step(now: ctx.date.timeIntervalSinceReferenceDate, live: live, music: levels, still: still)
            Canvas(rendersAsynchronously: false) { context, _ in
                PulseArt.draw(&context, style: style, look: look, tint: color, alpha: live ? 1 : 0.45)
            }
        }
        .frame(width: PulseArt.size.width, height: PulseArt.size.height)
        // Ticks for 0.6s after any change so the ease to still (or to live) finishes, then rests if it can.
        .onAppear { settle() }
        .onChange(of: live) { _, _ in settle() }
        .onChange(of: reduceMotion) { _, _ in settle() }
    }
}

extension NotchPulseArt {
    fileprivate func settle() {
        settled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled = true }
    }
}
