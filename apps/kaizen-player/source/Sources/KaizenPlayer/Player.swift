import AVFoundation
import AppKit
import Combine
import KPCore

enum RepeatMode: Int { case off, all, one }

struct SubtitleChoice: Identifiable, Hashable {
    let id: String
    let title: String
    let stream: Int?
    let file: URL?
}

/// The playback engine. FFmpeg decodes on a producer thread; Apple's sample-buffer renderers
/// present the frames, kept in sync by one AVSampleBufferRenderSynchronizer (audio is the clock).
final class Player: NSObject, ObservableObject {
    static let shared = Player()

    let clock = PlaybackClock()
    let displayLayer = AVSampleBufferDisplayLayer()
    let audioRenderer = AVSampleBufferAudioRenderer()
    let synchronizer = AVSampleBufferRenderSynchronizer()
    var videoRenderer: AVSampleBufferVideoRenderer { displayLayer.sampleBufferRenderer }

    @Published private(set) var url: URL?
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var rate: Float = 1
    @Published private(set) var volume: Float = 1
    @Published private(set) var muted = false
    @Published private(set) var hasVideo = false
    @Published private(set) var videoSize = CGSize.zero      // display size, rotation applied
    @Published private(set) var rotation = 0
    @Published private(set) var title = ""
    @Published private(set) var artist: String?
    @Published private(set) var album: String?
    @Published private(set) var cover: NSImage?
    @Published private(set) var audioStreams: [StreamInfo] = []
    @Published private(set) var audioIndex = -1
    @Published private(set) var subtitleChoices: [SubtitleChoice] = []
    @Published private(set) var subtitleID: String?
    @Published private(set) var subtitle: Cue?
    @Published private(set) var subtitleDelay: Double = 0
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var osd: String?
    @Published private(set) var playlist: [URL] = []
    @Published private(set) var index = 0
    @Published var repeatMode: RepeatMode = .off
    @Published var shuffle = false
    @Published private(set) var loopA: Double?
    @Published private(set) var loopB: Double?
    @Published private(set) var audioLabel: String?        // "Lossless · 24-bit / 96 kHz"
    @Published private(set) var isLossless = false
    @Published private(set) var outputRate: Double = 0
    @Published var zoomFill = false
    @Published private(set) var hwDecoding = false
    @Published private(set) var ended = false
    @Published private(set) var streams: [StreamInfo] = []
    @Published private(set) var formatName = ""
    @Published private(set) var bitRate: Int64 = 0

    var onOpened: (() -> Void)?

    private var media: MediaHandle?
    private var videoStream = -1
    private var subStream = -1
    private var fps: Double = 30

    // producer state, guarded by stateLock
    private let stateLock = NSLock()
    private var generation = 0
    private var lastVideoEnd = -1.0
    private var lastAudioEnd = -1.0
    private var reachedEOF = false
    private var levels: [(Double, Float)] = []
    private var producerDone: DispatchSemaphore?

    private var videoFormat: CMVideoFormatDescription?
    private var audioFormat: CMAudioFormatDescription?
    private var audioFormatRate: Int32 = 0
    let dsp: OpaquePointer = kp_dsp_create()!
    private let embeddedCues = CueTrack()
    private var externalCues: [URL: CueTrack] = [:]
    private var tickTimer: Timer?
    private var osdWork: DispatchWorkItem?
    private var prebufferToken = 0
    private var lastResumeSave = Date.distantPast
    private var flushObserver: NSObjectProtocol?
    private let sleepGuard = SleepGuard()

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        synchronizer.addRenderer(videoRenderer)
        synchronizer.addRenderer(audioRenderer)
        audioRenderer.audioTimePitchAlgorithm = .spectral
        AudioSettings.shared.register(dsp) { [weak self] in max(self?.volume ?? 1, 1) }
        flushObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: audioRenderer, queue: .main
        ) { [weak self] _ in
            guard let self, self.media != nil else { return }
            self.seek(to: self.currentTime)   // output device changed: refill from here
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
        restoreSettings()
    }

    var currentTime: Double {
        let t = CMTimeGetSeconds(synchronizer.currentTime())
        guard t.isFinite else { return 0 }
        return duration > 0 ? min(max(0, t), duration) : max(0, t)
    }

    var isOpen: Bool { media != nil }

    // MARK: - Opening

    /// Opens files or folders: one file plays with its folder siblings queued after it.
    func open(urls: [URL], append: Bool = false) {
        if !append { RemotePlayer.shared.hide() }
        var files: [URL] = []
        var subs: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            if u.isFileURL, FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                files += MediaKinds.files(in: u)
            } else if u.isFileURL, MediaKinds.subtitles.contains(u.pathExtension.lowercased()) {
                subs.append(u)
            } else {
                files.append(u)
            }
        }
        if files.isEmpty, let sub = subs.first, isOpen {
            loadExternalSubtitle(sub, select: true)
            return
        }
        guard !files.isEmpty else { return }
        if append, !playlist.isEmpty {
            playlist += files
            showOSD("Added \(files.count) to playlist")
            return
        }
        if files.count == 1, let f = files.first, f.isFileURL {
            let siblings = MediaKinds.files(in: f.deletingLastPathComponent())
                .filter { MediaKinds.isAudio($0) == MediaKinds.isAudio(f) }
            if siblings.count > 1, siblings.count <= 400, let i = siblings.firstIndex(of: f) {
                playlist = siblings
                play(at: i)
                return
            }
        }
        playlist = files
        play(at: 0)
    }

    func play(at i: Int) {
        guard playlist.indices.contains(i) else { return }
        index = i
        load(playlist[i])
    }

    private func load(_ url: URL) {
        saveResume()
        stopProducer()
        media = nil
        let (handle, err) = MediaHandle.open(url)
        guard let handle else {
            showOSD("Can't open \(url.lastPathComponent)" + (err.map { ": \($0)" } ?? ""))
            if playlist.count > 1, index < playlist.count - 1 { DispatchQueue.main.async { self.next() } }
            return
        }
        media = handle
        self.url = url
        ended = false
        let all = handle.streams()
        streams = all
        let v = handle.with { kp_best_stream($0, Int32(KP_VIDEO)) }
        let a = handle.with { kp_best_stream($0, Int32(KP_AUDIO)) }
        audioStreams = all.filter { $0.type == kAudio }
        let subs = all.filter { $0.type == kSub }
        var choices = subs.map { SubtitleChoice(id: "s\($0.id)", title: $0.label, stream: $0.id, file: nil) }
        externalCues = [:]
        embeddedCues.clear()
        let sidecars = url.isFileURL ? sidecarSubtitles(for: url) : []
        choices += sidecars.map { SubtitleChoice(id: "f" + $0.path, title: $0.lastPathComponent, stream: nil, file: $0) }
        subtitleChoices = choices
        let defaultSub = subs.first { $0.isDefault && !$0.title.map { $0.lowercased().contains("sdh") }.orFalse }
        videoStream = Int(v)
        audioIndex = Int(a)
        subStream = defaultSub?.id ?? -1
        subtitleID = defaultSub.map { "s\($0.id)" }
        handle.with {
            kp_attach_dsp($0, dsp)
            _ = kp_select($0, Int32(videoStream), Int32(audioIndex), Int32(subStream), 1)
        }
        if subtitleID == nil, let first = sidecars.first { loadExternalSubtitle(first, select: true) }

        let vinfo = all.first { $0.id == videoStream }
        hasVideo = vinfo != nil
        updateAudioOutput(all.first { $0.id == audioIndex })
        fps = vinfo?.fps ?? 30
        rotation = Int(handle.with { kp_rotation($0) })
        if let vinfo {
            let w = Double(vinfo.width) * vinfo.sar, h = Double(vinfo.height)
            videoSize = rotation % 180 == 0 ? CGSize(width: w, height: h) : CGSize(width: h, height: w)
        } else {
            videoSize = .zero
        }
        duration = handle.duration
        formatName = handle.with { String(cString: kp_format_name($0)) }
        bitRate = handle.with { kp_bit_rate($0) }
        let metaTitle = handle.meta("title")
        title = (metaTitle?.isEmpty == false ? metaTitle! : url.deletingPathExtension().lastPathComponent)
        if !url.isFileURL && metaTitle == nil { title = url.absoluteString }
        artist = handle.meta("artist") ?? handle.meta("album_artist")
        album = handle.meta("album")
        cover = handle.coverData().flatMap { NSImage(data: $0) }
        chapters = handle.chapters()
        loopA = nil
        loopB = nil
        hwDecoding = false
        applyVolume()

        let resume = Library.shared.resumePosition(for: url, duration: duration)
        videoFormat = nil
        videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        audioRenderer.flush()
        if resume > 0 { handle.with { _ = kp_seek($0, resume, 1) } }
        synchronizer.setRate(0, time: CMTime(seconds: resume, preferredTimescale: 90000))
        clock.time = resume
        startProducer()
        isPlaying = true
        prebufferThenRun(from: resume)
        if resume > 0 { showOSD("Resumed at \(formatTime(resume))  ·  press 0 to start over") }
        Library.shared.record(url: url, title: title, isAudio: !hasVideo, duration: duration)
        NowPlaying.shared.update(self)
        sleepGuard.set(active: hasVideo)
        onOpened?()
    }

    func close() {
        saveResume()
        stopProducer()
        synchronizer.setRate(0, time: .zero)
        videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        audioRenderer.flush()
        media = nil
        url = nil
        isPlaying = false
        hasVideo = false
        videoSize = .zero
        playlist = []
        subtitle = nil
        sleepGuard.set(active: false)
        OutputDevice.restore()
        outputRate = 0
        NowPlaying.shared.clear()
        onOpened?()
    }

    /// Describes the source audio and, for lossless sources, switches the output device to the
    /// file's own sample rate so nothing gets resampled on the way out.
    private func updateAudioOutput(_ a: StreamInfo?) {
        guard let a else {
            audioLabel = nil
            isLossless = false
            return
        }
        isLossless = a.lossless
        let khz = a.sampleRate % 1000 == 0 ? "\(a.sampleRate / 1000)" : String(format: "%.1f", Double(a.sampleRate) / 1000)
        if a.lossless {
            audioLabel = "Lossless · " + (a.bits > 0 ? "\(a.bits)-bit / " : "") + "\(khz) kHz"
        } else {
            audioLabel = "\(a.codec.uppercased()) · \(khz) kHz"
        }
        if AudioSettings.shared.matchSampleRate && (a.lossless || !hasVideo) {
            outputRate = OutputDevice.match(Double(a.sampleRate))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.outputRate > 0 else { return }
                self.outputRate = OutputDevice.rate(OutputDevice.defaultID)
            }
        } else {
            OutputDevice.restore()
            outputRate = OutputDevice.rate(OutputDevice.defaultID)
        }
    }

    var outputNote: String {
        guard outputRate > 0 else { return "" }
        let r = outputRate.truncatingRemainder(dividingBy: 1000) == 0 ? String(format: "%.0f", outputRate / 1000)
            : String(format: "%.1f", outputRate / 1000)
        return "Output \(r) kHz"
    }

    private func sidecarSubtitles(for url: URL) -> [URL] {
        let base = url.deletingPathExtension().lastPathComponent.lowercased()
        let folder = url.deletingLastPathComponent()
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found = items.filter {
            MediaKinds.subtitles.contains($0.pathExtension.lowercased()) && $0.pathExtension.lowercased() != "sup"
                && $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(base)
        }
        for sub in ["Subs", "Subtitles", "subs"] {
            let dir = folder.appendingPathComponent(sub)
            let inner = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            found += inner.filter { MediaKinds.subtitles.contains($0.pathExtension.lowercased()) }
        }
        return found.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Producer

    private func startProducer() {
        guard let media else { return }
        stateLock.lock()
        generation += 1
        let gen = generation
        reachedEOF = false
        lastVideoEnd = -1
        lastAudioEnd = -1
        levels.removeAll()
        stateLock.unlock()
        let hasV = videoStream >= 0, hasA = audioIndex >= 0
        let big = videoSize.width * videoSize.height > 2560 * 1440
        let horizon = big ? 0.35 : 0.7
        let done = DispatchSemaphore(value: 0)
        producerDone = done
        let thread = Thread { [weak self] in
            self?.produce(media, gen: gen, hasV: hasV, hasA: hasA, horizon: horizon)
            done.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "Kaizen Player decode"
        thread.start()
    }

    private func stopProducer() {
        guard let done = producerDone else { return }
        stateLock.lock()
        generation += 1
        stateLock.unlock()
        if let media { kp_abort(media.raw, 1) }
        done.wait()
        if let media { kp_abort(media.raw, 0) }
        producerDone = nil
    }

    private func alive(_ gen: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return gen == generation
    }

    private func produce(_ media: MediaHandle, gen: Int, hasV: Bool, hasA: Bool, horizon: Double) {
        var frame = KPFrame()
        while true {
            stateLock.lock()
            let live = gen == generation
            let ends = [hasV ? lastVideoEnd : nil, hasA ? lastAudioEnd : nil].compactMap { $0 }
            stateLock.unlock()
            if !live { return }
            if let lo = ends.min(), let hi = ends.max(), lo >= 0 {
                let now = CMTimeGetSeconds(synchronizer.currentTime())
                if lo - now > horizon || hi - now > 4 {
                    usleep(4000)
                    continue
                }
            }
            let r = media.with { kp_next($0, &frame) }
            if r <= 0 {
                if r == 0 {
                    stateLock.lock()
                    if gen == generation { reachedEOF = true }
                    stateLock.unlock()
                }
                return
            }
            deliver(&frame, gen: gen)
            kp_frame_free(&frame)
        }
    }

    private func deliver(_ f: inout KPFrame, gen: Int) {
        switch Int(f.kind) {
        case Int(KP_FRAME_VIDEO):
            guard let raw = f.pixbuf else { return }
            let pb = Unmanaged<CVPixelBuffer>.fromOpaque(raw).takeRetainedValue()
            f.pixbuf = nil
            if let sb = videoSample(pb, pts: f.pts, duration: f.duration) { videoRenderer.enqueue(sb) }
            stateLock.lock()
            lastVideoEnd = f.pts + f.duration
            stateLock.unlock()
        case Int(KP_FRAME_AUDIO):
            if let sb = audioSample(f) { audioRenderer.enqueue(sb) }
            stateLock.lock()
            lastAudioEnd = f.pts + f.duration
            levels.append((f.pts, f.peak))
            if levels.count > 400 { levels.removeFirst(levels.count - 400) }
            stateLock.unlock()
        case Int(KP_FRAME_SUBTEXT):
            let text = f.text.map { String(cString: $0) } ?? ""
            let cue = Cue(start: f.pts, end: f.duration > 0 ? f.pts + f.duration : -1, text: text,
                          image: nil, rect: .zero, canvas: .zero)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive(gen) else { return }
                self.embeddedCues.insert(cue)
            }
        case Int(KP_FRAME_SUBBITMAP):
            guard let rgba = f.rgba, f.w > 0, f.h > 0 else { return }
            let data = Data(bytes: rgba, count: Int(f.w * f.h * 4))
            guard let provider = CGDataProvider(data: data as CFData),
                  let img = CGImage(width: Int(f.w), height: Int(f.h), bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: Int(f.w) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return }
            let cue = Cue(start: f.pts, end: f.duration > 0 ? f.pts + f.duration : -1, text: "", image: img,
                          rect: CGRect(x: Int(f.x), y: Int(f.y), width: Int(f.w), height: Int(f.h)),
                          canvas: CGSize(width: Int(f.canvas_w), height: Int(f.canvas_h)))
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive(gen) else { return }
                self.embeddedCues.insert(cue)
            }
        default:
            break
        }
    }

    private func videoSample(_ pb: CVPixelBuffer, pts: Double, duration: Double) -> CMSampleBuffer? {
        if videoFormat == nil || !CMVideoFormatDescriptionMatchesImageBuffer(videoFormat!, imageBuffer: pb) {
            var fd: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &fd)
            videoFormat = fd
        }
        guard let fd = videoFormat else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(seconds: duration, preferredTimescale: 90000),
                                        presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 90000),
                                        decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: fd,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        return sb
    }

    private func audioSample(_ f: KPFrame) -> CMSampleBuffer? {
        guard let samples = f.samples, f.nb_samples > 0, f.sample_rate > 0 else { return nil }
        if audioFormat == nil || audioFormatRate != f.sample_rate {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(f.sample_rate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            var fd: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
            audioFormat = fd
            audioFormatRate = f.sample_rate
        }
        guard let fmt = audioFormat else { return nil }
        let bytes = Int(f.nb_samples) * 8
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var sb: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue((f.pts * Double(f.sample_rate)).rounded()), timescale: CMTimeScale(f.sample_rate))
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: fmt,
                                                             sampleCount: CMItemCount(f.nb_samples),
                                                             presentationTimeStamp: pts, packetDescriptions: nil,
                                                             sampleBufferOut: &sb)
        return sb
    }

    /// Waits (briefly) for the first buffers so playback starts without a gap, then runs the clock.
    private func prebufferThenRun(from t: Double) {
        prebufferToken += 1
        let token = prebufferToken
        let started = Date()
        func check() {
            guard token == prebufferToken else { return }
            stateLock.lock()
            let v = lastVideoEnd, a = lastAudioEnd, eof = reachedEOF
            stateLock.unlock()
            let vOK = videoStream < 0 || v >= t + 0.05
            let aOK = audioIndex < 0 || a >= t + 0.15
            if (vOK && aOK) || eof || Date().timeIntervalSince(started) > 0.5 {
                if isPlaying { synchronizer.rate = rate }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: check)
        }
        check()
    }

    // MARK: - Transport

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard media != nil else { return }
        if ended {
            ended = false
            isPlaying = true
            seek(to: 0)
            return
        }
        isPlaying = true
        synchronizer.rate = rate
        sleepGuard.set(active: hasVideo)
        NowPlaying.shared.update(self)
    }

    func pause() {
        isPlaying = false
        synchronizer.rate = 0
        sleepGuard.set(active: false)
        saveResume()
        NowPlaying.shared.update(self)
    }

    func seek(to t: Double, accurate: Bool = true) {
        guard let media else { return }
        var target = max(0, t)
        if duration > 0 { target = min(target, max(0, duration - 0.05)) }
        stopProducer()
        synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 90000))
        videoRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
        audioRenderer.flush()
        media.with { _ = kp_seek($0, target, accurate ? 1 : 0) }
        clock.time = target
        ended = false
        startProducer()
        prebufferThenRun(from: target)
        NowPlaying.shared.update(self)
    }

    func seek(by delta: Double) {
        guard media != nil else { return }
        let t = currentTime + delta
        seek(to: t)
        showOSD("\(delta > 0 ? "+" : "−")\(Int(abs(delta)))s   \(formatTime(max(0, t))) / \(formatTime(duration))")
    }

    func stepFrame(_ dir: Int) {
        guard hasVideo else { return }
        if isPlaying { pause() }
        seek(to: currentTime + Double(dir) / max(fps, 1))
    }

    func setRate(_ r: Float) {
        rate = min(4, max(0.25, (r * 100).rounded() / 100))
        if isPlaying { synchronizer.rate = rate }
        showOSD("Speed \(rateLabel(rate))")
        NowPlaying.shared.update(self)
        UserDefaults.standard.set(rate, forKey: "rate")
    }

    func next() {
        guard !playlist.isEmpty else { return }
        if repeatMode == .one, ended { seek(to: 0); return }
        if shuffle, playlist.count > 1 {
            var i = index
            while i == index { i = Int.random(in: 0..<playlist.count) }
            play(at: i)
        } else if index + 1 < playlist.count {
            play(at: index + 1)
        } else if repeatMode == .all {
            play(at: 0)
        } else {
            showOSD("End of playlist")
        }
    }

    func previous() {
        if currentTime > 3 || index == 0 { seek(to: 0); return }
        play(at: index - 1)
    }

    func jump(toFraction f: Double) {
        guard duration > 0 else { return }
        seek(to: duration * f)
        showOSD(formatTime(duration * f))
    }

    // MARK: - Volume & audio

    func setVolume(_ v: Float, osd: Bool = true) {
        volume = min(2, max(0, (v * 100).rounded() / 100))
        muted = false
        applyVolume()
        if osd { showOSD(volume > 1 ? "Volume \(Int(volume * 100))%  boost" : "Volume \(Int(volume * 100))%") }
        UserDefaults.standard.set(volume, forKey: "volume")
    }

    func toggleMute() {
        muted.toggle()
        applyVolume()
        showOSD(muted ? "Muted" : "Volume \(Int(volume * 100))%")
    }

    private func applyVolume() {
        audioRenderer.volume = muted ? 0 : min(volume, 1)
        AudioSettings.shared.push()
    }

    private func restoreSettings() {
        let d = UserDefaults.standard
        if d.object(forKey: "volume") != nil { volume = d.float(forKey: "volume") }
        if d.object(forKey: "rate") != nil { rate = max(0.25, d.float(forKey: "rate")) }
        repeatMode = RepeatMode(rawValue: d.integer(forKey: "repeat")) ?? .off
    }

    // MARK: - Tracks

    func selectAudio(_ stream: Int) {
        guard stream != audioIndex else { return }
        audioIndex = stream
        reselect()
        showOSD("Audio: " + (audioStreams.first { $0.id == stream }?.label ?? "Track"))
    }

    func cycleAudio() {
        guard audioStreams.count > 1, let i = audioStreams.firstIndex(where: { $0.id == audioIndex }) else {
            showOSD("Only one audio track")
            return
        }
        selectAudio(audioStreams[(i + 1) % audioStreams.count].id)
    }

    func selectSubtitle(_ choice: SubtitleChoice?) {
        subtitleID = choice?.id
        subtitle = nil
        if let s = choice?.stream {
            subStream = s
            embeddedCues.clear()
            reselect()
        } else {
            if subStream >= 0 {
                subStream = -1
                reselect()
            }
            if let file = choice?.file, externalCues[file] == nil { loadExternalSubtitle(file, select: false) }
        }
        showOSD("Subtitles: " + (choice?.title ?? "Off"))
    }

    func cycleSubtitle() {
        let all: [SubtitleChoice?] = [nil] + subtitleChoices.map { Optional($0) }
        let i = all.firstIndex { $0?.id == subtitleID } ?? 0
        selectSubtitle(all[(i + 1) % all.count])
    }

    func adjustSubtitleDelay(_ d: Double) {
        subtitleDelay = ((subtitleDelay + d) * 10).rounded() / 10
        showOSD(String(format: "Subtitle delay %+.1fs", subtitleDelay))
    }

    func loadExternalSubtitle(_ file: URL, select: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let track = Self.readSubtitleFile(file)
            DispatchQueue.main.async {
                guard let self else { return }
                guard let track else {
                    self.showOSD("Couldn't read \(file.lastPathComponent)")
                    return
                }
                self.externalCues[file] = track
                let id = "f" + file.path
                if !self.subtitleChoices.contains(where: { $0.id == id }) {
                    self.subtitleChoices.append(SubtitleChoice(id: id, title: file.lastPathComponent, stream: nil, file: file))
                }
                if select {
                    if self.subStream >= 0 {
                        self.subStream = -1
                        self.reselect()
                    }
                    self.subtitleID = id
                    self.showOSD("Subtitles: \(file.lastPathComponent)")
                }
            }
        }
    }

    private static func readSubtitleFile(_ file: URL) -> CueTrack? {
        let (h, _) = MediaHandle.open(file)
        guard let h else { return nil }
        let s = h.with { kp_best_stream($0, Int32(KP_SUB)) }
        guard s >= 0 else { return nil }
        h.with { _ = kp_select($0, -1, -1, s, 0) }
        let track = CueTrack()
        var f = KPFrame()
        while h.with({ kp_next($0, &f) }) > 0 {
            if Int(f.kind) == Int(KP_FRAME_SUBTEXT), let t = f.text {
                track.insert(Cue(start: f.pts, end: f.duration > 0 ? f.pts + f.duration : -1,
                                 text: String(cString: t), image: nil, rect: .zero, canvas: .zero))
            }
            kp_frame_free(&f)
        }
        return track.cues.isEmpty ? nil : track
    }

    private func reselect() {
        guard let media else { return }
        let t = currentTime
        stopProducer()
        media.with { _ = kp_select($0, Int32(videoStream), Int32(audioIndex), Int32(subStream), 1) }
        applyVolume()
        seek(to: t)
    }

    // MARK: - A-B loop, screenshot, misc

    func cycleABLoop() {
        if loopA == nil {
            loopA = currentTime
            showOSD("Loop start A  \(formatTime(loopA!))  ·  press L again for B")
        } else if loopB == nil {
            let b = currentTime
            if b <= loopA! + 0.2 { loopA = nil; showOSD("Loop cleared"); return }
            loopB = b
            showOSD("Looping \(formatTime(loopA!)) → \(formatTime(b))")
            seek(to: loopA!)
        } else {
            loopA = nil
            loopB = nil
            showOSD("Loop off")
        }
    }

    func takeScreenshot() {
        guard let url, hasVideo else { return }
        let t = currentTime
        let rot = rotation
        let name = url.deletingPathExtension().lastPathComponent
        showOSD("Saving screenshot…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = Thumbnails.frame(url: url, at: t, maxWidth: 0, accurate: true, rotation: rot)
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Screenshots")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let stamp = formatTime(t, forceHours: true).replacingOccurrences(of: ":", with: "-")
            let out = dir.appendingPathComponent("\(name) \(stamp).png")
            var ok = false
            if let image, let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, nil)
                ok = CGImageDestinationFinalize(dest)
            }
            DispatchQueue.main.async {
                self?.showOSD(ok ? "Screenshot saved to Downloads › Screenshots" : "Screenshot failed")
            }
        }
    }

    func showOSD(_ text: String) {
        osd = text
        osdWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.osd = nil }
        osdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    func removeFromPlaylist(_ i: Int) {
        guard playlist.indices.contains(i) else { return }
        if i == index { return }
        playlist.remove(at: i)
        if i < index { index -= 1 }
    }

    func movePlaylist(from: IndexSet, to: Int) {
        let current = playlist[index]
        playlist.move(fromOffsets: from, toOffset: to)
        index = playlist.firstIndex(of: current) ?? 0
    }

    func clearPlaylistExceptCurrent() {
        guard playlist.indices.contains(index) else { return }
        playlist = [playlist[index]]
        index = 0
    }

    // MARK: - Tick

    private func tick() {
        guard media != nil else { return }
        let t = currentTime
        if abs(clock.time - t) > 0.001 { clock.time = t }

        stateLock.lock()
        let eof = reachedEOF
        let endT = max(lastVideoEnd, lastAudioEnd)
        let lvl = levels.last { $0.0 <= t }?.1 ?? 0
        stateLock.unlock()
        clock.level = isPlaying ? lvl : 0

        if !hwDecoding, let media, hasVideo { hwDecoding = kp_hw_active(media.raw) != 0 }
        updateSubtitle(at: t - subtitleDelay)

        if let a = loopA, let b = loopB, t >= b { seek(to: a) }

        if isPlaying, eof, t >= endT - 0.03 {
            handleEnd()
        }
        if videoRenderer.status == .failed {
            videoRenderer.flush()
            seek(to: t)
        }
        if isPlaying, Date().timeIntervalSince(lastResumeSave) > 5 { saveResume() }
    }

    private func updateSubtitle(at t: Double) {
        var cue: Cue?
        if let id = subtitleID {
            if id.hasPrefix("s") {
                cue = embeddedCues.active(at: t)
            } else if let choice = subtitleChoices.first(where: { $0.id == id }), let file = choice.file {
                cue = externalCues[file]?.active(at: t)
            }
        }
        if cue?.start != subtitle?.start || cue?.text != subtitle?.text || (cue == nil) != (subtitle == nil) {
            subtitle = cue
        }
    }

    private func handleEnd() {
        ended = true
        if let url { Library.shared.setPosition(0, for: url, duration: duration) }
        if repeatMode == .one {
            seek(to: 0)
            return
        }
        if index + 1 < playlist.count || repeatMode == .all || (shuffle && playlist.count > 1) {
            next()
        } else {
            isPlaying = false
            synchronizer.rate = 0
            sleepGuard.set(active: false)
            NowPlaying.shared.update(self)
        }
    }

    private func saveResume() {
        guard let url, media != nil, !ended else { return }
        lastResumeSave = Date()
        Library.shared.setPosition(currentTime, for: url, duration: duration)
    }

    func shutdown() {
        saveResume()
        stopProducer()
        OutputDevice.restore()
        Library.shared.flush()
    }
}

func rateLabel(_ r: Float) -> String {
    r == r.rounded() ? "\(Int(r))×" : String(format: "%g×", r)
}

extension Optional where Wrapped == Bool {
    var orFalse: Bool { self ?? false }
}
