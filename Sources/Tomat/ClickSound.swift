import AppKit

/// Sounds, synthesized once as in-memory WAVs.
/// - The three device keys (−, +, ▶) sound like game-controller buttons: a crisp plastic tick on
///   press and a softer one on release. Respects the Sound toggle and button volume.
/// - Alarms (time up, overtime) stay 8-bit melodies; the focus chime is a kitchen timer's ticks. All always play.
@MainActor
enum Click {
    static var isEnabled: Bool { Pref.bool(Pref.clickSound) }

    enum Sound: CaseIterable {
        case minus, plus, play               // keys
        case focusDone, breakDone, overtime, chime // alarms

        fileprivate var isAlarm: Bool { !(self == .minus || self == .plus || self == .play) }

        /// Plastic shell resonances (Hz, ring time s, level). − a touch lower, + higher,
        /// ▶ fuller like a big face button.
        fileprivate var shell: [Resonance] {
            switch self {
            case .minus: [(1700, 0.006, 0.6), (3100, 0.004, 0.4), (520, 0.010, 0.25)]
            case .plus: [(2100, 0.006, 0.6), (3700, 0.004, 0.4), (620, 0.009, 0.20)]
            default: [(1450, 0.008, 0.6), (2700, 0.005, 0.4), (420, 0.014, 0.35)]
            }
        }

        /// Center of the dome "snap" noise.
        fileprivate var snap: Double {
            switch self {
            case .minus: 3500
            case .plus: 4200
            default: 3000
            }
        }

        fileprivate func render() -> NSSound? {
            switch self {
            case .minus, .plus, .play: controllerTick(shell: shell, snap: snap, release: false)

            // Focus over: "level clear" fanfare, C-E-G-C up, pause, then a held high C.
            case .focusDone: melody([(523, 0.09), (659, 0.09), (784, 0.09), (1047, 0.09), (0, 0.06),
                                     (784, 0.09), (1047, 0.35)], volume: 0.42)
            // Break over: wake-up beep-beep, then a higher note to get you moving.
            case .breakDone: melody([(988, 0.08), (0, 0.07), (988, 0.08), (0, 0.07), (1319, 0.25)], volume: 0.42)
            // Every overtime minute: soft two-note ping.
            case .overtime: melody([(1319, 0.06), (988, 0.14)], volume: 0.24)
            // Focus interval chime: three wind-up kitchen timer ticks, the last one a bit lower.
            case .chime: kitchenTicks(peak: 0.35)
            }
        }
    }

    private static let cache: [Sound: NSSound] = Dictionary(
        uniqueKeysWithValues: Sound.allCases.compactMap { s in s.render().map { (s, $0) } }
    )

    /// The softer tick when a key springs back up.
    private static let releaseCache: [Sound: NSSound] = Dictionary(
        uniqueKeysWithValues: [Sound.minus, .plus, .play].compactMap { s in
            controllerTick(shell: s.shell, snap: s.snap, release: true).map { (s, $0) }
        }
    )

    /// Key pressed; respects the Sound toggle and the button volume slider.
    static func play(_ sound: Sound) {
        let volume = UserDefaults.standard.double(forKey: Pref.buttonVolume)
        guard isEnabled, volume > 0 else { return }
        start(sound, volume: volume)
    }

    /// Key released.
    static func release(_ sound: Sound) {
        let volume = UserDefaults.standard.double(forKey: Pref.buttonVolume)
        guard isEnabled, volume > 0, let ns = releaseCache[sound] else { return }
        ns.volume = Float(volume)
        ns.stop()
        ns.play()
    }

    /// Alarms always play, even when key sounds are muted.
    static func alarm(_ sound: Sound) { start(sound, volume: 1) }

    private static func start(_ sound: Sound, volume: Double) {
        guard let ns = cache[sound] else { return }
        ns.volume = Float(volume)
        ns.stop() // NSSound won't restart while still playing
        ns.play()
    }
}

// MARK: - Synthesis

private let sampleRate = 44_100.0

typealias Resonance = (freq: Double, ring: Double, level: Double)

/// A game-controller button click (~50ms): band-passed noise for the rubber dome's snap,
/// plus a few short sine rings for the plastic shell. The release version is quieter,
/// shorter and a bit higher, the way a button sounds when it springs back.
private func controllerTick(shell: [Resonance], snap: Double, release: Bool) -> NSSound? {
    let length = 0.06
    let count = Int(sampleRate * length)
    let pitch = release ? 1.15 : 1
    let ringScale = release ? 0.7 : 1
    let level = release ? 0.35 : 1

    // Biquad band-pass for the snap.
    let w0 = 2 * Double.pi * snap * pitch / sampleRate
    let alpha = sin(w0) / (2 * 1.2)
    let a0 = 1 + alpha
    let (b0, b2) = (alpha / a0, -alpha / a0)
    let (a1, a2) = (-2 * cos(w0) / a0, (1 - alpha) / a0)
    var (x1, x2, y1, y2) = (0.0, 0.0, 0.0, 0.0)
    var seed: UInt32 = release ? 0x0BAD_F00D : 0x1234_5678

    var samples = [Double](repeating: 0, count: count)
    for i in 0..<count {
        let t = Double(i) / sampleRate
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let x = Double(seed >> 8) / Double(1 << 24) * 2 - 1
        let y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2
        (x2, x1, y2, y1) = (x1, x, y1, y)
        let snapPart = y * 2.2 * exp(-t / (0.0025 * ringScale))

        var shellPart = 0.0
        for r in shell {
            shellPart += sin(2 * .pi * r.freq * pitch * t) * r.level * exp(-t / (r.ring * ringScale))
        }

        let fadeIn = min(1, t / 0.0004)
        samples[i] = (snapPart + shellPart * 0.5) * fadeIn
    }
    return NSSound(data: wav(samples, peak: 0.9 * level))
}

/// 8-bit triangle melody for alarms: 4-bit steps, ~11 kHz hold, stepped decay per note.
/// A frequency of 0 is a rest.
private func melody(_ notes: [(freq: Double, length: Double)], volume: Double) -> NSSound? {
    var samples = [Double]()
    for note in notes {
        let count = Int(sampleRate * note.length)
        var phase = 0.0, held = 0.0
        for i in 0..<count {
            phase += note.freq / sampleRate
            phase -= phase.rounded(.down)
            if note.freq == 0 {
                held = 0
            } else if i % 4 == 0 {
                let triangle = 1 - 4 * abs(phase - 0.5)
                let stepped = (((triangle + 1) / 2 * 15).rounded() / 15) * 2 - 1
                let envelope = ((1 - Double(i) / Double(count)) * 8).rounded(.up) / 8
                held = stepped * envelope
            }
            let edgeFade = min(1, Double(min(i, count - i)) / 40) // no pops between notes
            samples.append(held * volume * edgeFade)
        }
    }
    return NSSound(data: wav(samples, peak: nil))
}

/// Mechanical ticks (~35ms each, 160ms apart): a noise click for the escapement plus a short metal ring.
private func kitchenTicks(peak: Double) -> NSSound? {
    var samples = [Double]()
    var seed: UInt32 = 0x7A5C_0FFE
    for (n, ring) in [2600.0, 2600, 2200].enumerated() {
        let count = Int(sampleRate * 0.035)
        for i in 0..<count {
            let t = Double(i) / sampleRate
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Double(seed >> 8) / Double(1 << 24) * 2 - 1
            samples.append(noise * exp(-t / 0.0015) + 0.6 * sin(2 * .pi * ring * t) * exp(-t / 0.006))
        }
        if n < 2 { samples += [Double](repeating: 0, count: Int(sampleRate * 0.16)) }
    }
    return NSSound(data: wav(samples, peak: peak))
}

/// 16-bit mono WAV. `peak` normalizes the loudest sample to that level.
private func wav(_ samples: [Double], peak: Double?) -> Data {
    let gain = peak.map { $0 / max(samples.map(abs).max() ?? 1, 0.0001) } ?? 1
    var d = Data()
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let dataSize = samples.count * 2
    d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + dataSize))
    d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
    put(UInt32(sampleRate)); put(UInt32(sampleRate * 2)); put(UInt16(2)); put(UInt16(16))
    d.append(contentsOf: Array("data".utf8)); put(UInt32(dataSize))
    for s in samples { put(Int16(max(-1, min(1, s * gain)) * Double(Int16.max))) }
    return d
}
