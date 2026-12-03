import AudioToolbox
import CoreAudio
import Foundation
import KPCore

/// Routes Apple Music / Spotify audio through Kaizen Player's EQ.
/// A Core Audio process tap captures (and mutes) the app's own output; a private aggregate
/// device reads the tap, runs it through the DSP and plays it on the current output device.
/// macOS asks once for "System Audio Recording" permission.
final class StreamTap: ObservableObject {
    static let shared = StreamTap()

    @Published private(set) var active = false
    @Published private(set) var status = ""
    @Published private(set) var level: Float = 0

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let dsp: OpaquePointer = kp_dsp_create()!
    private var bundles: [String] = []
    private var tappedProcesses: [AudioObjectID] = []
    private var outputDevice = AudioObjectID(0)
    private var rate: Double = 48000
    private var watcher: Timer?
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 16384 * 2)
    private var peak: Float = 0

    private init() {
        AudioSettings.shared.register(dsp) { 1 }
    }

    // MARK: - Public

    func start(bundleIDs: [String]) {
        stop()
        bundles = bundleIDs
        do {
            try build()
            active = true
            status = "EQ is processing \(names)"
            startWatcher()
        } catch {
            teardown()
            active = false
            status = (error as? TapError)?.message ?? "Couldn't start the audio tap"
        }
    }

    func stop() {
        watcher?.invalidate()
        watcher = nil
        teardown()
        if active { status = "" }
        active = false
    }

    private var names: String {
        bundles.map { $0 == RemoteSource.spotify.bundleID ? "Spotify" : "Apple Music" }.joined(separator: " and ")
    }

    // MARK: - Building the tap

    private struct TapError: Error { let message: String }

    private func build() throws {
        let procs = Self.processObjects(matching: bundles)
        tappedProcesses = procs
        let desc = CATapDescription(stereoMixdownOfProcesses: procs)
        desc.bundleIDs = bundles
        desc.isProcessRestoreEnabled = true
        desc.name = "Kaizen Player EQ"
        desc.uuid = UUID()
        desc.muteBehavior = .muted
        desc.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else {
            throw TapError(message: "macOS refused the audio tap (\(err)). Allow Kaizen Player under System Settings › Privacy & Security › Screen & System Audio Recording.")
        }
        tapID = tap

        outputDevice = OutputDevice.defaultID
        guard let outUID = OutputDevice.uid(outputDevice) else { throw TapError(message: "No output device") }
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Kaizen Player EQ",
            kAudioAggregateDeviceUIDKey: "com.kaizen.player.eq." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard err == noErr else { throw TapError(message: "Couldn't create the EQ output device (\(err))") }
        aggregateID = agg
        rate = OutputDevice.rate(agg)
        if rate <= 0 { rate = 48000 }

        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, nil) { [unowned self] _, inData, _, outData, _ in
            self.render(inData, outData)
        }
        guard err == noErr, let proc else { throw TapError(message: "Couldn't attach to the EQ device (\(err))") }
        procID = proc
        err = AudioDeviceStart(agg, proc)
        guard err == noErr else {
            throw TapError(message: "Audio capture was blocked (\(err)). Allow Kaizen Player under System Settings › Privacy & Security › Screen & System Audio Recording.")
        }
    }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Rebuilds the tap when the output device changes or the app starts new audio helper processes.
    private func startWatcher() {
        watcher = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.active else { return }
            let procs = Self.processObjects(matching: self.bundles)
            DispatchQueue.main.async { self.level = self.peak }
            if OutputDevice.defaultID != self.outputDevice || Set(procs) != Set(self.tappedProcesses) {
                self.start(bundleIDs: self.bundles)
            }
        }
    }

    // MARK: - Audio thread

    private func render(_ inData: UnsafePointer<AudioBufferList>, _ outData: UnsafeMutablePointer<AudioBufferList>) {
        let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        let output = UnsafeMutableAudioBufferListPointer(outData)
        guard let firstOut = output.first, firstOut.mNumberChannels > 0 else { return }
        let outCh = Int(firstOut.mNumberChannels)
        let frames = min(16384, Int(firstOut.mDataByteSize) / (4 * outCh))
        guard frames > 0 else { return }

        // gather tap input into interleaved stereo scratch
        var gathered = 0
        var chIndex = 0
        for buf in input {
            guard let data = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = Int(buf.mNumberChannels)
            let bf = min(frames, Int(buf.mDataByteSize) / (4 * max(n, 1)))
            for c in 0..<n where chIndex < 2 {
                for i in 0..<bf { scratch[i * 2 + chIndex] = data[i * n + c] }
                if bf < frames { for i in bf..<frames { scratch[i * 2 + chIndex] = 0 } }
                chIndex += 1
            }
            gathered = max(gathered, bf)
        }
        if chIndex == 0 {
            for b in output { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
            return
        }
        if chIndex == 1 { for i in 0..<frames { scratch[i * 2 + 1] = scratch[i * 2] } }

        let p = kp_dsp_process(dsp, scratch, scratch + 1, Int32(frames), 2, rate)
        peak = max(p, peak * 0.9)

        // write to output: first two channels get L/R, the rest silence
        var written = 0
        for b in output {
            guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = Int(b.mNumberChannels)
            for c in 0..<n {
                let src = written < 2 ? written : -1
                for i in 0..<frames { data[i * n + c] = src >= 0 ? scratch[i * 2 + src] : 0 }
                written += 1
            }
        }
    }

    // MARK: - Process lookup

    static func processObjects(matching bundleIDs: [String]) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids.filter { id in
            guard let b = bundleID(of: id) else { return false }
            return bundleIDs.contains { b == $0 || b.hasPrefix($0 + ".") }
        }
    }

    private static func bundleID(of process: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(process, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }
}
