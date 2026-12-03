import Foundation
import KPCore

/// `KaizenPlayer --selftest <folder>`: opens every media file in the folder, decodes the first
/// seconds, seeks to the middle, checks the landing time, and makes a thumbnail. No window.
enum SelfTest {
    static func wants(_ args: [String]) -> Bool { args.contains("--selftest") || args.contains("--dsp-test") }

    static func run(_ args: [String]) -> Int32 {
        if args.contains("--dsp-test") { return dspTest() }
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else {
            print("usage: --selftest <folder>")
            return 2
        }
        let folder = URL(fileURLWithPath: args[i + 1])
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { MediaKinds.isMedia($0) || MediaKinds.subtitles.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var failures = 0
        for f in files {
            let (ok, note) = check(f)
            if !ok { failures += 1 }
            print("\(ok ? "PASS" : "FAIL")  \(f.lastPathComponent.padding(toLength: 28, withPad: " ", startingAt: 0))  \(note)")
        }
        print("\(files.count - failures)/\(files.count) passed")
        return failures == 0 ? 0 : 1
    }

    private static func check(_ url: URL) -> (Bool, String) {
        let started = Date()
        let (h, err) = MediaHandle.open(url)
        guard let h else { return (false, "open failed: \(err ?? "?")") }
        let v = h.with { kp_best_stream($0, Int32(KP_VIDEO)) }
        let a = h.with { kp_best_stream($0, Int32(KP_AUDIO)) }
        let s = h.with { kp_best_stream($0, Int32(KP_SUB)) }
        let sel = h.with { kp_select($0, v, a, s, 1) }
        let dur = h.duration
        var f = KPFrame()
        var vCount = 0, aCount = 0, subCount = 0
        var firstV = -1.0, lastA = 0.0
        var outRate: Int32 = 0
        var subText = ""
        let limit = 3.0
        while h.with({ kp_next($0, &f) }) > 0 {
            switch Int(f.kind) {
            case Int(KP_FRAME_VIDEO): vCount += 1; if firstV < 0 { firstV = f.pts }
            case Int(KP_FRAME_AUDIO): aCount += 1; lastA = f.pts + f.duration; outRate = f.sample_rate
            case Int(KP_FRAME_SUBTEXT), Int(KP_FRAME_SUBBITMAP):
                subCount += 1
                if subText.isEmpty, let t = f.text { subText = String(cString: t) }
            default: break
            }
            let reached = max(firstV, lastA)
            kp_frame_free(&f)
            if (v < 0 || vCount > 0) && (a < 0 || lastA >= limit) && reached >= limit { break }
            if v >= 0 && a < 0 && vCount > 90 { break }
            if v < 0 && a < 0 && subCount > 3 { break }
        }
        let hw = h.with { kp_hw_active($0) } != 0
        let openMs = Int(Date().timeIntervalSince(started) * 1000)
        if v >= 0 && vCount == 0 { return (false, "no video frames") }
        if a >= 0 && aCount == 0 { return (false, "no audio frames") }

        var seekNote = ""
        if dur > 4 {
            let target = dur / 2
            h.with { _ = kp_seek($0, target, 1) }
            var landed = -1.0
            while h.with({ kp_next($0, &f) }) > 0 {
                let kind = Int(f.kind)
                if (v >= 0 && kind == Int(KP_FRAME_VIDEO)) || (v < 0 && kind == Int(KP_FRAME_AUDIO)) {
                    landed = f.pts
                    kp_frame_free(&f)
                    break
                }
                kp_frame_free(&f)
            }
            if landed < 0 || abs(landed - target) > 0.6 {
                return (false, String(format: "seek to %.1f landed at %.2f", target, landed))
            }
            seekNote = String(format: "seek %.1f→%.2f", target, landed)
        }
        var thumbNote = ""
        if v >= 0 {
            let img = Thumbnails.frame(url: url, at: dur * 0.3, maxWidth: 240, accurate: false, rotation: nil)
            if img == nil { return (false, "thumbnail failed") }
            thumbNote = "thumb \(img!.width)x\(img!.height)"
        }
        let streams = h.streams()
        let vi = streams.first { $0.id == Int(v) }
        let ai = streams.first { $0.id == Int(a) }
        var parts = [String(format: "%.1fs", dur)]
        if let vi { parts.append("\(vi.codec) \(vi.width)x\(vi.height)\(hw ? " HW" : " SW") \(vCount)f") }
        if let ai {
            parts.append("\(ai.codec) \(ai.channels)ch \(aCount)a")
            if ai.lossless { parts.append("lossless \(ai.bits)-bit") }
            if Int(outRate) != ai.sampleRate { return (false, "resampled \(ai.sampleRate) -> \(outRate)") }
            parts.append("out \(outRate)Hz")
        }
        if s >= 0 { parts.append("subs \(subCount)\(subText.isEmpty ? "" : " \"\(subText.prefix(24))\"")") }
        if (sel & 4) != 0 && subCount == 0 && v < 0 && a < 0 { return (false, "no subtitle cues") }
        parts += [seekNote, thumbNote, "\(openMs)ms"].filter { !$0.isEmpty }
        return (true, parts.joined(separator: "  "))
    }

    /// Measures the EQ: a flat EQ must be bit-identical, Bass boost must lift 64 Hz and leave 4 kHz alone.
    static func dspTest() -> Int32 {
        let rate = 96000.0, n = 96000
        func tone(_ hz: Double, _ amp: Double = 0.25) -> [Float] {
            var s = [Float](repeating: 0, count: n * 2)
            for i in 0..<n { let v = Float(amp * sin(2 * .pi * hz * Double(i) / rate)); s[2 * i] = v; s[2 * i + 1] = v }
            return s
        }
        func rms(_ s: [Float]) -> Double {
            var acc = 0.0
            for i in (n / 2)..<n { acc += Double(s[2 * i] * s[2 * i]) }
            return sqrt(acc / Double(n / 2))
        }
        func run(_ gains: [Float], on: Bool, night: Bool = false, _ hz: Double, amp: Double = 0.25) -> ([Float], [Float]) {
            let d = kp_dsp_create()!
            defer { kp_dsp_free(d) }
            gains.withUnsafeBufferPointer { kp_dsp_configure(d, on ? 1 : 0, $0.baseAddress, 0, night ? 1 : 0, 1) }
            let input = tone(hz, amp)
            var out = input
            out.withUnsafeMutableBufferPointer { p in
                var off = 0
                while off < n {   // process in 512-frame blocks like an audio callback
                    let len = min(512, n - off)
                    _ = kp_dsp_process(d, p.baseAddress! + off * 2, p.baseAddress! + off * 2 + 1, Int32(len), 2, rate)
                    off += len
                }
            }
            return (input, out)
        }
        var fails = 0
        let flat = [Float](repeating: 0, count: 10)
        let (a, b) = run(flat, on: true, 1000)
        let identical = a == b
        print("\(identical ? "PASS" : "FAIL")  flat EQ is bit-identical")
        if !identical { fails += 1 }
        let bass = EQPreset.all.first { $0.name == "Bass boost" }!.gains
        for (hz, lo, hi) in [(64.0, 3.5, 7.0), (4000.0, -0.5, 0.5)] {
            let (i, o) = run(bass, on: true, hz)
            let db = 20 * log10(rms(o) / rms(i))
            let ok = db >= lo && db <= hi
            if !ok { fails += 1 }
            print(String(format: "%@  Bass boost at %.0f Hz: %+.2f dB (want %+.1f…%+.1f)", ok ? "PASS" : "FAIL", hz, db, lo, hi))
        }
        let (ni, no) = run(flat, on: false, night: true, 1000, amp: 0.02)
        let ndb = 20 * log10(rms(no) / rms(ni))
        print(String(format: "%@  Night mode lifts a quiet tone: %+.2f dB", ndb > 1 ? "PASS" : "FAIL", ndb))
        if ndb <= 1 { fails += 1 }
        return fails == 0 ? 0 : 1
    }
}
