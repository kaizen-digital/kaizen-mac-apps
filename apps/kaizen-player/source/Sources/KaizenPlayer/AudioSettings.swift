import Combine
import CoreAudio
import Foundation
import KPCore

struct EQPreset: Identifiable, Hashable {
    let name: String
    let gains: [Float]
    var id: String { name }

    static let all: [EQPreset] = [
        EQPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Bass reducer", gains: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Treble boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EQPreset(name: "Vocal", gains: [-3, -2, -1, 0, 2, 4, 4, 3, 1, 0]),
        EQPreset(name: "Pop", gains: [-1, 1, 3, 4, 3, 0, -1, -1, 1, 2]),
        EQPreset(name: "Rock", gains: [5, 4, 2, -1, -2, -1, 2, 3, 4, 4]),
        EQPreset(name: "Hip-hop", gains: [5, 5, 3, 1, -1, -1, 1, 0, 2, 3]),
        EQPreset(name: "Electronic", gains: [5, 4, 1, 0, -2, 2, 1, 2, 4, 5]),
        EQPreset(name: "Acoustic", gains: [4, 3, 2, 1, 2, 2, 3, 3, 2, 1]),
        EQPreset(name: "Classical", gains: [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
        EQPreset(name: "Jazz", gains: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        EQPreset(name: "Loudness", gains: [6, 4, 0, 0, -1, 0, -1, -3, 3, 1]),
        EQPreset(name: "Small speakers", gains: [-4, -1, 3, 3, 1, 0, 1, 2, 2, 1]),
        EQPreset(name: "Headphones", gains: [3, 2, 0, -1, -1, 0, 1, 2, 3, 2]),
    ]
}

/// Equalizer, night mode and lossless settings, shared by local playback and the streaming tap.
final class AudioSettings: ObservableObject {
    static let shared = AudioSettings()
    static let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]

    @Published var eqOn: Bool { didSet { changed() } }
    @Published var gains: [Float] { didSet { changed() } }
    @Published var preamp: Float { didSet { changed() } }
    @Published var night: Bool { didSet { changed() } }
    @Published var presetName: String
    @Published var matchSampleRate: Bool { didSet { save() } }
    @Published var tapStreaming: Bool { didSet { save() } }

    /// Every DSP that should follow these settings, with the extra gain (volume boost) it wants.
    private var targets: [(OpaquePointer, () -> Float)] = []
    private var loading = true

    init() {
        let d = UserDefaults.standard
        eqOn = d.object(forKey: "eqOn") as? Bool ?? false
        gains = (d.array(forKey: "eqGains") as? [Float]) ?? Array(repeating: 0, count: Int(KP_EQ_BANDS))
        preamp = d.object(forKey: "eqPreamp") as? Float ?? 0
        night = d.bool(forKey: "nightMode")
        presetName = d.string(forKey: "eqPreset") ?? "Flat"
        matchSampleRate = d.object(forKey: "matchSampleRate") as? Bool ?? true
        tapStreaming = d.bool(forKey: "tapStreaming")
        if gains.count != Int(KP_EQ_BANDS) { gains = Array(repeating: 0, count: Int(KP_EQ_BANDS)) }
        loading = false
    }

    func register(_ dsp: OpaquePointer, extraGain: @escaping () -> Float) {
        targets.append((dsp, extraGain))
        push()
    }

    func unregister(_ dsp: OpaquePointer) {
        targets.removeAll { $0.0 == dsp }
    }

    func push() {
        for (dsp, gain) in targets {
            gains.withUnsafeBufferPointer { g in
                kp_dsp_configure(dsp, eqOn ? 1 : 0, g.baseAddress, preamp, night ? 1 : 0, gain())
            }
        }
    }

    func apply(_ preset: EQPreset) {
        presetName = preset.name
        gains = preset.gains
        preamp = min(0, -(preset.gains.max() ?? 0) * 0.5)   // headroom so boosts don't clip
        if preset.name != "Flat" { eqOn = true }
        save()
    }

    func setBand(_ i: Int, _ db: Float) {
        var g = gains
        g[i] = min(12, max(-12, (db * 2).rounded() / 2))
        gains = g
        presetName = EQPreset.all.first { $0.gains == g }?.name ?? "Custom"
    }

    var summary: String {
        var parts: [String] = []
        if eqOn { parts.append("EQ: \(presetName)") }
        if night { parts.append("Night mode") }
        return parts.isEmpty ? "EQ off" : parts.joined(separator: " · ")
    }

    private func changed() {
        guard !loading else { return }
        push()
        save()
    }

    private func save() {
        guard !loading else { return }
        let d = UserDefaults.standard
        d.set(eqOn, forKey: "eqOn")
        d.set(gains, forKey: "eqGains")
        d.set(preamp, forKey: "eqPreamp")
        d.set(night, forKey: "nightMode")
        d.set(presetName, forKey: "eqPreset")
        d.set(matchSampleRate, forKey: "matchSampleRate")
        d.set(tapStreaming, forKey: "tapStreaming")
    }
}

/// The default output device: read/switch its sample rate so lossless files play without resampling.
enum OutputDevice {
    private static var original: (AudioObjectID, Double)?

    static var defaultID: AudioObjectID {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    static func uid(_ dev: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func name(_ dev: AudioObjectID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &value) == noErr, let v = value else { return "Output" }
        return v.takeRetainedValue() as String
    }

    static func rate(_ dev: AudioObjectID) -> Double {
        var r = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &r)
        return r
    }

    static func supports(_ dev: AudioObjectID, _ rate: Double) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(dev, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &ranges)
        return ranges.contains { rate >= $0.mMinimum - 0.5 && rate <= $0.mMaximum + 0.5 }
    }

    @discardableResult
    static func set(_ dev: AudioObjectID, _ rate: Double) -> Bool {
        var r = Float64(rate)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &r) == noErr
    }

    /// Switches the output to `rate` if the device can; remembers the first rate so it can be put back.
    static func match(_ rate: Double) -> Double {
        let dev = defaultID
        let current = Self.rate(dev)
        guard dev != 0, rate > 0, abs(current - rate) > 0.5, supports(dev, rate) else { return current }
        if original == nil || original?.0 != dev {
            original = (dev, current)
            UserDefaults.standard.set(["uid": uid(dev) ?? "", "rate": current], forKey: "pendingRateRestore")
        }
        return set(dev, rate) ? rate : Self.rate(dev)
    }

    static func restore() {
        guard let (dev, rate) = original else { return }
        if abs(Self.rate(dev) - rate) > 0.5 { set(dev, rate) }
        original = nil
        UserDefaults.standard.removeObject(forKey: "pendingRateRestore")
    }

    /// After a crash or force-quit: put back the sample rate the app changed last time.
    static func restoreAfterCrash() {
        guard let saved = UserDefaults.standard.dictionary(forKey: "pendingRateRestore"),
              let savedUID = saved["uid"] as? String, let rate = saved["rate"] as? Double else { return }
        let dev = defaultID
        if uid(dev) == savedUID, abs(Self.rate(dev) - rate) > 0.5 { set(dev, rate) }
        UserDefaults.standard.removeObject(forKey: "pendingRateRestore")
    }
}
