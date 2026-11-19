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
        guard !processes.isEmpty else {
            Self.log("start: no owned WebKit audio process yet")
            return false
        }

        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &tap)
        guard tapStatus == noErr else {
            // Permission denial or unsupported: don't retry this launch, so the
            // system prompt (if any) is shown once. The user has to click Allow.
            Self.log("CreateProcessTap failed status=\(tapStatus) processes=\(processes)")
            gaveUp = true
            return true
        }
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
        let aggStatus = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &dev)
        guard aggStatus == noErr else {
            Self.log("CreateAggregateDevice failed status=\(aggStatus)")
            stop(); gaveUp = true; return true
        }
        deviceID = dev

        var pid: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&pid, dev, queue) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard status == noErr, let pid else {
            Self.log("CreateIOProcID failed status=\(status)")
            stop(); gaveUp = true; return true
        }
        procID = pid
        let startStatus = AudioDeviceStart(dev, pid)
        guard startStatus == noErr else {
            Self.log("AudioDeviceStart failed status=\(startStatus)")
            stop(); gaveUp = true; return true
        }
        Self.log("started tap processes=\(processes)")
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

    /// WebKit plays the song in a GPU/WebContent helper, not in Tomat's pid. Those helpers
    /// are often parented to launchd, so a responsible-pid check alone can miss them.
    /// Take any Core Audio process object Tomat owns: responsible pid or process-tree descendant.
    private static func ownedWebKitAudioProcesses() -> [AudioObjectID] {
        let me = getpid()
        let descendants = descendantPIDs(of: me)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }

        var owned: [AudioObjectID] = []
        var dump: [String] = []
        for id in ids {
            guard let pid = processPID(id), pid != me else { continue }
            let resp = responsible?(pid)
            let child = descendants.contains(pid)
            let name = processName(pid)
            // WebKit XPC helpers have ppid 1 (launchd). Their responsible pid is
            // Tomat when the app is opened normally, but the process that launched
            // Tomat if we were started from a terminal or another app. Treat a
            // WebKit helper as ours when it shares Tomat's responsible pid and
            // started with or after us — not Safari, Chrome, or older helpers.
            let inherited = isWebKitHelper(name)
                && resp != nil && resp! > 0
                && resp == (responsible?(me) ?? me)
                && processStart(pid) >= processStart(me)
            let mine = resp == me || child || (resp.map(descendants.contains) ?? false) || inherited
            if debugEnabled {
                dump.append("id=\(id) pid=\(pid) name=\(name) resp=\(resp.map(String.init) ?? "nil") child=\(child) own=\(mine)")
            }
            if mine { owned.append(id) }
        }
        if debugEnabled {
            log("audio-process objects \(ids.count), owned \(owned.count) me=\(me)")
            dump.forEach { log($0) }
        }
        return owned
    }

    private static func processPID(_ id: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = 0
        var s = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &s, &pid) == noErr else { return nil }
        return pid
    }

    private static func processName(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 64)
        proc_name(pid, &buf, UInt32(buf.count))
        return String(cString: buf)
    }

    private static func isWebKitHelper(_ name: String) -> Bool {
        name.hasPrefix("com.apple.WebKit")
    }

    private static func processStart(_ pid: pid_t) -> UInt64 {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return n > 0 ? info.pbi_start_tvsec : 0
    }


    /// All pids whose parent chain leads to `root` (WebKit helpers spawned for our WKWebView).
    private static func descendantPIDs(of root: pid_t) -> Set<pid_t> {
        let bufSize = proc_listallpids(nil, 0)
        guard bufSize > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bufSize))
        let n = proc_listallpids(&pids, Int32(MemoryLayout<pid_t>.stride * pids.count))
        guard n > 0 else { return [] }
        var parent: [pid_t: pid_t] = [:]
        for pid in pids.prefix(Int(n)) where pid > 0 {
            var info = proc_bsdshortinfo()
            let bytes = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size))
            if bytes > 0 { parent[pid] = pid_t(info.pbsi_ppid) }
        }
        var owned: Set<pid_t> = []
        for pid in parent.keys where pid != root {
            var cur = pid
            var hops = 0
            while hops < 16, let p = parent[cur], p > 0 {
                if p == root { owned.insert(pid); break }
                if p == cur { break }
                cur = p
                hops += 1
            }
        }
        return owned
    }

    // MARK: - Debug

    private static var debugEnabled: Bool {
        ProcessInfo.processInfo.environment["TOMAT_MUSIC_DEBUG"]?.isEmpty == false
    }

    private static func log(_ line: String) {
        guard debugEnabled, let dir = ProcessInfo.processInfo.environment["TOMAT_MUSIC_DEBUG"], !dir.isEmpty else { return }
        let text = "\(Date()) [MusicTap] \(line)\n"
        let url = URL(fileURLWithPath: dir).appendingPathComponent("tap.log")
        try? FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
