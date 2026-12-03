import Foundation
import KPCore

/// Swift-side wrapper around KPMedia. Every call into C goes through `lock` so the
/// producer thread and the main thread never use the demuxer at the same time.
final class MediaHandle {
    let raw: OpaquePointer
    let lock = NSLock()

    init(raw: OpaquePointer) { self.raw = raw }

    static func open(_ url: URL) -> (MediaHandle?, String?) {
        var err = [CChar](repeating: 0, count: 256)
        let path = url.isFileURL ? url.path : url.absoluteString
        guard let m = kp_open(path, &err, Int32(err.count)) else {
            return (nil, String(cString: err))
        }
        return (MediaHandle(raw: m), nil)
    }

    func with<T>(_ body: (OpaquePointer) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(raw)
    }

    deinit { kp_close(raw) }

    var duration: Double { with { kp_duration($0) } }

    func streams() -> [StreamInfo] {
        with { m in
            (0..<kp_stream_count(m)).compactMap { i -> StreamInfo? in
                var s = KPStreamInfo()
                guard kp_stream_info(m, i, &s) == 0 else { return nil }
                return StreamInfo(raw: s)
            }
        }
    }

    func meta(_ key: String) -> String? {
        with { m in kp_meta(m, key).map { String(cString: $0) } }
    }

    func coverData() -> Data? {
        with { m in
            var p: UnsafePointer<UInt8>?
            var size: Int32 = 0
            guard kp_cover(m, &p, &size) == 1, let p, size > 0 else { return nil }
            return Data(bytes: p, count: Int(size))
        }
    }

    func chapters() -> [Chapter] {
        with { m in
            (0..<kp_chapter_count(m)).map { i in
                let title = kp_chapter_title(m, i).map { String(cString: $0) } ?? "Chapter \(i + 1)"
                return Chapter(start: kp_chapter_start(m, i), title: title)
            }
        }
    }
}

struct StreamInfo: Identifiable, Hashable {
    let id: Int
    let type: Int32
    let codec: String
    let language: String?
    let title: String?
    let width: Int, height: Int
    let sar: Double
    let fps: Double
    let channels: Int, sampleRate: Int
    let isDefault: Bool, isBitmap: Bool, isCover: Bool
    let lossless: Bool
    let bits: Int
    let bitRate: Int64

    init(raw s: KPStreamInfo) {
        id = Int(s.index)
        type = s.type
        codec = s.codec.map { String(cString: $0) } ?? "?"
        language = s.lang.map { String(cString: $0) }
        title = s.title.map { String(cString: $0) }
        width = Int(s.width); height = Int(s.height)
        sar = s.sar > 0 ? s.sar : 1
        fps = s.fps
        channels = Int(s.channels); sampleRate = Int(s.sample_rate)
        isDefault = s.is_default != 0; isBitmap = s.is_bitmap != 0; isCover = s.is_cover != 0
        lossless = s.lossless != 0
        bits = Int(s.bits)
        bitRate = s.bit_rate
    }

    var label: String {
        var parts: [String] = []
        if let language, language != "und" {
            parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language.uppercased())
        }
        if let title, !title.isEmpty, !title.lowercased().contains("handler") { parts.append(title) }
        if type == kAudio {
            let ch = channels == 6 ? "5.1" : channels == 8 ? "7.1" : channels == 2 ? "Stereo" : channels == 1 ? "Mono" : "\(channels) ch"
            parts.append("\(codec.uppercased()) \(ch)")
        } else if type == kSub {
            parts.append(codec.uppercased())
        }
        return parts.isEmpty ? "Track \(id + 1)" : parts.joined(separator: " · ")
    }
}

let kVideo = Int32(KP_VIDEO), kAudio = Int32(KP_AUDIO), kSub = Int32(KP_SUB)

struct Chapter: Hashable {
    let start: Double
    let title: String
}

enum MediaKinds {
    static let video: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi", "wmv", "flv", "f4v", "ts", "m2ts", "mts",
                                     "mpg", "mpeg", "m2v", "vob", "ogv", "3gp", "3g2", "divx", "xvid", "rm", "rmvb",
                                     "asf", "mxf", "dv", "y4m", "hevc", "h264", "264", "265", "av1", "ivf", "gif", "qt"]
    static let audio: Set<String> = ["mp3", "m4a", "m4b", "aac", "flac", "wav", "aif", "aiff", "aifc", "alac", "ogg",
                                     "oga", "opus", "wma", "ape", "wv", "mka", "ac3", "eac3", "dts", "dsf", "dff",
                                     "mpc", "tta", "caf", "amr", "au", "mid", "midi", "spx", "tak", "mp2", "w64"]
    static let subtitles: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "smi", "sup"]

    static func isMedia(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return video.contains(e) || audio.contains(e)
    }

    static func isAudio(_ url: URL) -> Bool { audio.contains(url.pathExtension.lowercased()) }

    /// Media files directly inside a folder, in Finder order.
    static func files(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])) ?? []
        return items.filter(isMedia).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }
}

func formatTime(_ t: Double, forceHours: Bool = false) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t.rounded(.down))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    if h > 0 || forceHours { return String(format: "%d:%02d:%02d", h, m, sec) }
    return String(format: "%d:%02d", m, sec)
}
