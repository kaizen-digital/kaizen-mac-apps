import AppKit
import CryptoKit
import Foundation
import IOKit.pwr_mgt
import KPCore

/// Recently played items, resume positions and their thumbnails, kept in Application Support.
final class Library: ObservableObject {
    static let shared = Library()

    struct Item: Codable, Identifiable, Hashable {
        var id: String { path }
        let path: String
        var title: String
        var isAudio: Bool
        var duration: Double
        var position: Double
        var opened: Date
        var url: URL { path.contains("://") ? URL(string: path)! : URL(fileURLWithPath: path) }
        var progress: Double { duration > 0 ? min(1, position / duration) : 0 }
    }

    @Published private(set) var items: [Item] = []
    let folder: URL
    private var dirty = false

    init() {
        let base = ProcessInfo.processInfo.environment["KAIZEN_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Kaizen Player")
        folder = base
        try? FileManager.default.createDirectory(at: base.appendingPathComponent("thumbs"), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: base.appendingPathComponent("library.json")),
           let decoded = try? JSONDecoder().decode([Item].self, from: data) {
            items = decoded
        }
    }

    private func key(_ url: URL) -> String { url.isFileURL ? url.path : url.absoluteString }

    func thumbURL(for path: String) -> URL {
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent("thumbs/\(hash).jpg")
    }

    func record(url: URL, title: String, isAudio: Bool, duration: Double) {
        let k = key(url)
        var item = items.first { $0.path == k } ?? Item(path: k, title: title, isAudio: isAudio, duration: duration,
                                                        position: 0, opened: Date())
        item.title = title
        item.isAudio = isAudio
        item.duration = duration
        item.opened = Date()
        items.removeAll { $0.path == k }
        items.insert(item, at: 0)
        if items.count > 60 { items.removeLast(items.count - 60) }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        makeThumb(for: item)
        save()
    }

    func resumePosition(for url: URL, duration: Double) -> Double {
        guard UserDefaults.standard.object(forKey: "resume") == nil || UserDefaults.standard.bool(forKey: "resume"),
              let item = items.first(where: { $0.path == key(url) }) else { return 0 }
        let p = item.position
        guard duration > 120, p > 15, p < duration - 20 else { return 0 }
        return p
    }

    func setPosition(_ t: Double, for url: URL, duration: Double) {
        let k = key(url)
        guard let i = items.firstIndex(where: { $0.path == k }) else { return }
        items[i].position = t
        items[i].duration = duration
        dirty = true
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.path == item.path }
        try? FileManager.default.removeItem(at: thumbURL(for: item.path))
        save()
    }

    func clearAll() {
        for item in items { try? FileManager.default.removeItem(at: thumbURL(for: item.path)) }
        items = []
        save()
    }

    func flush() { save() }

    private func save() {
        let data = try? JSONEncoder().encode(items)
        try? data?.write(to: folder.appendingPathComponent("library.json"), options: .atomic)
        dirty = false
    }

    private func makeThumb(for item: Item) {
        let out = thumbURL(for: item.path)
        guard !FileManager.default.fileExists(atPath: out.path) else { return }
        let url = item.url
        let isAudio = item.isAudio
        let dur = item.duration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var image: CGImage?
            if isAudio || dur <= 0 {
                image = Thumbnails.cover(url: url)
            }
            if image == nil, !isAudio {
                image = Thumbnails.frame(url: url, at: max(1, dur * 0.12), maxWidth: 480, accurate: false, rotation: nil)
            }
            guard let image, let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil)
            else { return }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
            CGImageDestinationFinalize(dest)
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }
    }
}

enum Thumbnails {
    /// One decoded frame as a CGImage. `rotation` nil = read it from the file.
    static func frame(url: URL, at t: Double, maxWidth: Int, accurate: Bool, rotation: Int?) -> CGImage? {
        let path = url.isFileURL ? url.path : url.absoluteString
        guard let th = kp_thumb_open(path) else { return nil }
        defer { kp_thumb_close(th) }
        let rot = rotation ?? Int(kp_thumb_rotation(th))
        return image(from: th, at: t, maxWidth: maxWidth, accurate: accurate, rotation: rot)
    }

    static func image(from th: OpaquePointer, at t: Double, maxWidth: Int, accurate: Bool, rotation: Int) -> CGImage? {
        var w: Int32 = 0, h: Int32 = 0, stride: Int32 = 0
        guard let px = kp_thumb_at(th, t, Int32(maxWidth), accurate ? 1 : 0, &w, &h, &stride) else { return nil }
        let data = Data(bytes: px, count: Int(stride * h))
        kp_free(px)
        guard let provider = CGDataProvider(data: data as CFData),
              let img = CGImage(width: Int(w), height: Int(h), bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: Int(stride), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return rotate(img, degrees: rotation)
    }

    static func rotate(_ img: CGImage, degrees: Int) -> CGImage {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0 else { return img }
        let w = img.width, h = img.height
        let (ow, oh) = d == 180 ? (w, h) : (h, w)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return img }
        ctx.translateBy(x: CGFloat(ow) / 2, y: CGFloat(oh) / 2)
        ctx.rotate(by: -CGFloat(d) * .pi / 180)   // clockwise
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage() ?? img
    }

    static func cover(url: URL) -> CGImage? {
        let (h, _) = MediaHandle.open(url)
        guard let data = h?.coverData(), let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480,
        ] as CFDictionary)
    }
}

/// Seek-bar hover previews for the current file: one decoder, newest request wins, 1 s buckets cached.
final class PreviewThumbs: ObservableObject {
    static let shared = PreviewThumbs()
    @Published private(set) var image: CGImage?
    @Published private(set) var imageTime: Double = -1

    private let queue = DispatchQueue(label: "kaizen.player.preview", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: (URL, Double, Int)?
    private var busy = false
    private var handle: OpaquePointer?
    private var handleURL: URL?
    private var cache: [Int: CGImage] = [:]

    func request(url: URL, time: Double, rotation: Int) {
        lock.lock()
        pending = (url, time, rotation)
        let start = !busy
        busy = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let (url, t, rot) = pending else {
                busy = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            if handleURL != url {
                if let handle { kp_thumb_close(handle) }
                let path = url.isFileURL ? url.path : url.absoluteString
                handle = kp_thumb_open(path)
                handleURL = url
                cache.removeAll()
            }
            guard let handle else { continue }
            let bucket = Int(t)
            var img = cache[bucket]
            if img == nil {
                img = Thumbnails.image(from: handle, at: Double(bucket), maxWidth: 288, accurate: false, rotation: rot)
                if let img { cache[bucket] = img }
                if cache.count > 600 { cache.removeAll() }
            }
            DispatchQueue.main.async {
                self.image = img
                self.imageTime = t
            }
        }
    }
}

/// Keeps the display awake while a video plays.
final class SleepGuard {
    private var assertion: IOPMAssertionID = 0
    private var held = false

    func set(active: Bool) {
        if active && !held {
            held = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                               IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "Kaizen Player is playing video" as CFString, &assertion) == kIOReturnSuccess
        } else if !active && held {
            IOPMAssertionRelease(assertion)
            held = false
        }
    }
}
