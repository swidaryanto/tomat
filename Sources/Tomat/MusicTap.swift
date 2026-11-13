import Accelerate
import AppKit
import CoreAudio

/// Listens to the focus music Tomat's own web view plays (a Core Audio process tap on the
/// WebKit process Tomat owns) and turns it into 9 band levels for the notch pulse.
/// macOS asks once for audio recording permission.
final class MusicTap: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "tomat.musictap")
    private let onLevels: @Sendable ([Double]) -> Void

    private let n = 1024
    private var ring = [Float](repeating: 0, count: 1024)
    private var filled = 0
    private var smooth = [Double](repeating: 0, count: 9)
    private lazy var fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)
    private lazy var window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 1024, isHalfWindow: false)
    private var lastPost = CFAbsoluteTimeGetCurrent()

    var isRunning: Bool { procID != nil }
    /// Set when macOS refuses the tap (permission not given). No more tries this launch,
    /// so the permission prompt shows once instead of on every retry.
    private(set) var gaveUp = false

    init(onLevels: @escaping @Sendable ([Double]) -> Void) { self.onLevels = onLevels }

    /// Returns false while the WebKit audio process isn't playing yet; call again shortly.
    @discardableResult
    func start() -> Bool {
        guard procID == nil else { return true }
        guard !gaveUp else { return true }
        let processes = Self.ownedWebKitAudioProcesses()
        guard !processes.isEmpty else { return false }

        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr else { gaveUp = true; return true }
        tapID = tap

        let uid = UUID().uuidString
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Tomat Music Tap",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var dev = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(dict as CFDictionary, &dev) == noErr else { stop(); gaveUp = true; return true }
        deviceID = dev

        var pid: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&pid, dev, queue) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard status == noErr, let pid else { stop(); gaveUp = true; return true }
        procID = pid
        guard AudioDeviceStart(dev, pid) == noErr else { stop(); gaveUp = true; return true }
        return true
    }

    func stop() {
        if let procID, deviceID != kAudioObjectUnknown {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        procID = nil
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        deviceID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        filled = 0
        smooth = Array(repeating: 0, count: 9)
    }

    // MARK: - Analysis

    private func consume(_ list: UnsafePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let buf = abl.first, let data = buf.mData else { return }
        let channels = Int(max(1, buf.mNumberChannels))
        let frames = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let samples = data.assumingMemoryBound(to: Float.self)
        for f in 0..<frames {
            var m: Float = 0
            for c in 0..<channels { m += samples[f * channels + c] }
            ring[filled] = m / Float(channels)
            filled += 1
            if filled == n { filled = 0; analyse() }
        }
    }

    // Log-spaced bands over ~47 Hz bins (48 kHz / 1024), bass to treble.
    private static let edges = [1, 2, 4, 7, 12, 20, 34, 60, 110, 220]

    private func analyse() {
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        let windowed = vDSP.multiply(ring, window)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                fft?.forward(input: split, output: &split)
                vDSP.absolute(split, result: &mags)
            }
        }
        var out = [Double](repeating: 0, count: 9)
        for b in 0..<9 {
            let lo = Self.edges[b], hi = Self.edges[b + 1]
            var peak: Float = 0
            for i in lo..<hi where mags[i] > peak { peak = mags[i] }
            // Scaled magnitude to dB, tilted up toward treble (lofi is soft up there), then -50…0 dB onto 0…1.
            let db = 20 * log10(max(Double(peak) / Double(n), 1e-7)) + Double(b) * 4.5
            let v = min(1, max(0, (db + 50) / 50))
            // Fast attack, slower release, so it reads like a meter.
            smooth[b] = v > smooth[b] ? v : smooth[b] * 0.75 + v * 0.25
            out[b] = smooth[b]
        }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPost >= 0.045 else { return }
        lastPost = now
        onLevels(out)
    }

    // MARK: - Finding Tomat's WebKit audio process

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsible: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    private static func ownedWebKitAudioProcesses() -> [AudioObjectID] {
        let me = getpid()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var pidAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var pid: pid_t = 0
            var s = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &s, &pid) == noErr else { return false }
            // Tomat itself is silent; the song plays from WebKit's GPU process, which Tomat is responsible for.
            return pid != me && responsible?(pid) == me
        }
    }
}
