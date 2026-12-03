import AppKit
import Combine
import Foundation

enum RemoteSource: String, CaseIterable, Identifiable {
    case appleMusic, spotify
    var id: String { rawValue }
    var bundleID: String { self == .appleMusic ? "com.apple.Music" : "com.spotify.client" }
    var appName: String { self == .appleMusic ? "Music" : "Spotify" }
    var title: String { self == .appleMusic ? "Apple Music" : "Spotify" }
    var symbol: String { self == .appleMusic ? "music.note" : "dot.radiowaves.left.and.right" }
    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
    var losslessHint: String {
        self == .appleMusic
            ? "Lossless and Hi-Res Lossless are switched on in Music › Settings › Playback › Audio Quality."
            : "Lossless is switched on in Spotify › Settings › Audio quality (Premium)."
    }
}

struct RemoteTrack: Equatable {
    var id = ""
    var title = ""
    var artist = ""
    var album = ""
    var duration: Double = 0
    var artworkURL: String?
}

struct RemoteResult: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
}

/// Drives the Apple Music and Spotify apps through their AppleScript dictionaries:
/// now playing, artwork, transport, seek, volume, Apple Music playlists and library search,
/// and Spotify links. Audio stays in their apps (their DRM); StreamTap adds the EQ.
final class RemotePlayer: ObservableObject {
    static let shared = RemotePlayer()

    @Published var source: RemoteSource?
    @Published private(set) var running = false
    @Published private(set) var playing = false
    @Published private(set) var track: RemoteTrack?
    @Published private(set) var position: Double = 0
    @Published private(set) var volume: Double = 50
    @Published private(set) var shuffle = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var playlists: [String] = []
    @Published private(set) var results: [RemoteResult] = []
    @Published private(set) var message: String?

    private let queue = DispatchQueue(label: "kaizen.player.remote", qos: .userInitiated)
    private var timer: Timer?
    private var artworkFor = ""
    private var busy = false

    // MARK: - Showing

    func show(_ s: RemoteSource) {
        if Player.shared.isPlaying { Player.shared.pause() }
        if source != s {
            track = nil
            artwork = nil
            artworkFor = ""
            results = []
            playlists = []
            message = nil
        }
        source = s
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
        poll()
        if s == .appleMusic && s.isRunning { loadPlaylists() }
        if AudioSettings.shared.tapStreaming { StreamTap.shared.start(bundleIDs: [s.bundleID]) }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        source = nil
    }

    func launch() {
        guard let s = source, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundleID) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self?.poll()
                if s == .appleMusic { self?.loadPlaylists() }
            }
        }
    }

    func bringAppForward() {
        guard let s = source else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: s.bundleID).first?.activate()
    }

    // MARK: - Transport

    func playPause() { command("playpause"); playing.toggle() }
    func next() { command("next track"); later() }
    func previous() { command("previous track"); later() }

    func seek(to t: Double) {
        position = t
        command("set player position to \(Int(t))")
    }

    func setVolume(_ v: Double) {
        volume = v
        command("set sound volume to \(Int(v))")
    }

    func toggleShuffle() {
        guard let s = source else { return }
        shuffle.toggle()
        command(s == .appleMusic ? "set shuffle enabled to \(shuffle)" : "set shuffling to \(shuffle)")
    }

    // MARK: - Apple Music library

    func loadPlaylists() {
        guard source == .appleMusic else { return }
        run("""
        tell application "Music"
            set AppleScript's text item delimiters to linefeed
            set n to name of every user playlist
            return n as text
        end tell
        """) { [weak self] out in
            self?.playlists = (out ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        }
    }

    func playPlaylist(_ name: String) {
        command("play user playlist \"\(escape(name))\"")
        later()
    }

    func searchLibrary(_ q: String) {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard source == .appleMusic, !query.isEmpty else { results = []; return }
        run("""
        tell application "Music"
            set res to search playlist "Library" for "\(escape(query))" only songs
            set out to ""
            set n to count of res
            if n > 60 then set n to 60
            repeat with i from 1 to n
                set t to item i of res
                set out to out & (persistent ID of t) & tab & (name of t) & tab & (artist of t) & " · " & (album of t) & linefeed
            end repeat
            return out
        end tell
        """) { [weak self] out in
            self?.results = (out ?? "").split(separator: "\n").compactMap { line in
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                return f.count >= 3 ? RemoteResult(id: f[0], title: f[1], subtitle: f[2]) : nil
            }
            if self?.results.isEmpty == true { self?.message = "Nothing in your library matches “\(query)”." }
            else { self?.message = nil }
        }
    }

    func playResult(_ r: RemoteResult) {
        guard let s = source else { return }
        if s == .appleMusic {
            command("play (some track of playlist \"Library\" whose persistent ID is \"\(escape(r.id))\")")
        } else {
            command("play track \"\(escape(r.id))\"")
        }
        later()
    }

    func openCatalogSearch(_ q: String) {
        guard let s = source else { return }
        let term = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let link = s == .appleMusic ? "music://music.apple.com/search?term=\(term)" : "spotify:search:\(term)"
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    // MARK: - Links

    /// Plays a Spotify link (open.spotify.com/... or spotify:...) or opens an Apple Music link in Music.
    func openLink(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uri = Self.spotifyURI(from: t) {
            if source != .spotify { show(.spotify) }
            guard RemoteSource.spotify.isInstalled else { message = "Spotify isn't installed on this Mac."; return }
            command("play track \"\(uri)\"")
            later()
        } else if t.contains("music.apple.com"), let url = URL(string: t),
                  let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RemoteSource.appleMusic.bundleID) {
            if source != .appleMusic { show(.appleMusic) }
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            message = "Opened in Music. Press play there or here."
        } else {
            message = "That doesn't look like a Spotify or Apple Music link."
        }
    }

    static func spotifyURI(from s: String) -> String? {
        if s.hasPrefix("spotify:") { return s }
        guard let url = URL(string: s), url.host?.contains("spotify.com") == true else { return nil }
        let parts = url.path.split(separator: "/").map(String.init).filter { !$0.hasPrefix("intl-") }
        let kinds = ["track", "album", "playlist", "artist", "episode", "show"]
        guard parts.count >= 2, kinds.contains(parts[0]) else { return nil }
        return "spotify:\(parts[0]):\(parts[1])"
    }

    // MARK: - Polling

    private func poll() {
        guard let s = source else { return }
        let isRunning = s.isRunning
        if running != isRunning { running = isRunning }
        guard isRunning, !busy else { return }
        busy = true
        let script = s == .appleMusic ? """
        tell application "Music"
            set st to player state as string
            if st is "stopped" then return st
            set t to current track
            return st & tab & (persistent ID of t) & tab & (name of t) & tab & (artist of t) & tab & (album of t) & tab & (duration of t) & tab & (player position) & tab & (sound volume) & tab & (shuffle enabled) & tab & ""
        end tell
        """ : """
        tell application "Spotify"
            set st to player state as string
            if st is "stopped" then return st
            set t to current track
            return st & tab & (id of t) & tab & (name of t) & tab & (artist of t) & tab & (album of t) & tab & ((duration of t) / 1000) & tab & (player position) & tab & (sound volume) & tab & (shuffling) & tab & (artwork url of t)
        end tell
        """
        run(script) { [weak self] out in
            guard let self else { return }
            self.busy = false
            guard let out, self.source == s else { return }
            let f = out.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.count < 10 {
                self.playing = false
                if out.contains("stopped") { self.track = nil }
                return
            }
            self.playing = f[0] == "playing"
            let tr = RemoteTrack(id: f[1], title: f[2], artist: f[3], album: f[4], duration: Self.num(f[5]),
                                 artworkURL: f[9].isEmpty ? nil : f[9])
            if self.track != tr { self.track = tr }
            self.position = Self.num(f[6])
            self.volume = Self.num(f[7])
            self.shuffle = f[8] == "true"
            if tr.id != self.artworkFor { self.loadArtwork(for: tr, source: s) }
        }
    }

    private func loadArtwork(for t: RemoteTrack, source s: RemoteSource) {
        artworkFor = t.id
        if s == .spotify, let u = t.artworkURL, let url = URL(string: u) {
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                let img = data.flatMap { NSImage(data: $0) }
                DispatchQueue.main.async { if self?.artworkFor == t.id { self?.artwork = img } }
            }.resume()
            return
        }
        queue.async { [weak self] in
            let script = NSAppleScript(source: "tell application \"Music\" to get raw data of artwork 1 of current track")
            var err: NSDictionary?
            let d = script?.executeAndReturnError(&err)
            let img = d.flatMap { NSImage(data: $0.data) }
            DispatchQueue.main.async { if self?.artworkFor == t.id { self?.artwork = img } }
        }
    }

    // MARK: - AppleScript plumbing

    private func later() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.poll() }
    }

    private func command(_ body: String) {
        guard let s = source, s.isRunning else {
            message = source.map { "Open \($0.appName) first." }
            return
        }
        run("tell application \"\(s.appName)\" to \(body)") { _ in }
    }

    private func run(_ source: String, done: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            var err: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
            let text = result?.stringValue
            DispatchQueue.main.async {
                if let err, let code = err[NSAppleScript.errorNumber] as? Int {
                    if code == -1743 {
                        self?.message = "Allow Kaizen Player to control \(self?.source?.appName ?? "the app") in System Settings › Privacy & Security › Automation."
                    } else if code != -1728 {
                        self?.message = (err[NSAppleScript.errorMessage] as? String) ?? "Script error \(code)"
                    }
                }
                done(text)
            }
        }
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func num(_ s: String) -> Double {
        Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
    }
}
