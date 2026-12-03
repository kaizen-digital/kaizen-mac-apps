import SwiftUI

/// Music mode: the cover art fills the room, breathing with the audio level.
struct MusicView: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: PlaybackClock

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width * 0.42, geo.size.height * 0.52, 420)
            let pulse = 1 + CGFloat(min(clock.level, 1)) * 0.025
            ZStack {
                if let cover = player.cover {
                    Image(nsImage: cover).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 70).saturation(1.3).opacity(0.55).clipped()
                } else {
                    RadialGradient(colors: [Theme.magenta.opacity(0.35), .clear], center: .topLeading, startRadius: 0, endRadius: 700)
                    RadialGradient(colors: [Theme.ember.opacity(0.25), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 650)
                }
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                VStack(spacing: 22) {
                    Group {
                        if let cover = player.cover {
                            Image(nsImage: cover).resizable().scaledToFill()
                        } else {
                            ZStack {
                                LinearGradient(colors: [Theme.magenta, Theme.ember], startPoint: .topLeading, endPoint: .bottomTrailing)
                                Image(systemName: "music.note").font(.system(size: side * 0.3, weight: .ultraLight))
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                        }
                    }
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.06, style: .continuous))
                    .shadow(color: .black.opacity(0.55), radius: 40, y: 20)
                    .scaleEffect(pulse)
                    .animation(.easeOut(duration: 0.12), value: clock.level)
                    VStack(spacing: 5) {
                        Text(player.title).font(.system(size: 26, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                        if let artist = player.artist {
                            Text(artist).font(.system(size: 16)).foregroundStyle(Theme.secondary)
                        }
                        if let album = player.album {
                            Text(album).font(.system(size: 13)).foregroundStyle(Theme.tertiary)
                        }
                        if let label = player.audioLabel {
                            Text(label + (player.isLossless && !player.outputNote.isEmpty ? "  ·  " + player.outputNote : ""))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 11).padding(.vertical, 4)
                                .background(Capsule().fill(player.isLossless ? AnyShapeStyle(Theme.accent.opacity(0.85))
                                                                            : AnyShapeStyle(Color.white.opacity(0.1))))
                                .padding(.top, 8)
                        }
                    }
                    .padding(.horizontal, 40)
                }
                .padding(.bottom, 110)
            }
        }
        .ignoresSafeArea()
    }
}

struct PlaylistPanel: View {
    @ObservedObject var player: Player
    @ObservedObject var ui: UIState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Up next").font(.system(size: 15, weight: .semibold))
                    Text("\(player.playlist.count) items").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                IconButton(symbol: "shuffle", size: 12, help: "Shuffle", active: player.shuffle) {
                    player.shuffle.toggle()
                }
                IconButton(symbol: player.repeatMode == .one ? "repeat.1" : "repeat", size: 12,
                           help: "Repeat: off / all / one", active: player.repeatMode != .off) {
                    player.repeatMode = RepeatMode(rawValue: (player.repeatMode.rawValue + 1) % 3) ?? .off
                    UserDefaults.standard.set(player.repeatMode.rawValue, forKey: "repeat")
                }
                IconButton(symbol: "xmark", size: 11, help: "Close") {
                    withAnimation(.snappy(duration: 0.25)) { ui.showPlaylist = false }
                }
            }
            List {
                ForEach(Array(player.playlist.enumerated()), id: \.offset) { i, url in
                    PlaylistRow(index: i, url: url, current: i == player.index, playing: player.isPlaying) {
                        player.play(at: i)
                    } remove: {
                        player.removeFromPlaylist(i)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                }
                .onMove { player.movePlaylist(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            HStack {
                Button("Add files…") { AppDelegate.shared?.openPanel(append: true) }
                Spacer()
                Button("Clear others") { player.clearPlaylistExceptCurrent() }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.secondary)
        }
        .padding(14)
        .frame(width: 320)
        .glassEffect(.regular.tint(Color.black.opacity(0.3)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onHover { ui.pointerOverControls = $0 }
    }
}

struct PlaylistRow: View {
    let index: Int
    let url: URL
    let current: Bool
    let playing: Bool
    let play: () -> Void
    let remove: () -> Void
    @Keep private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if current {
                    Image(systemName: playing ? "speaker.wave.2.fill" : "pause.fill")
                        .font(.system(size: 10)).foregroundStyle(Theme.accent)
                } else {
                    Text("\(index + 1)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.tertiary)
                }
            }
            .frame(width: 22)
            Text(url.isFileURL ? url.deletingPathExtension().lastPathComponent : url.absoluteString)
                .font(.system(size: 12.5, weight: current ? .semibold : .regular))
                .foregroundStyle(current ? .white : Color.white.opacity(0.82))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if hover && !current {
                Button(action: remove) {
                    Image(systemName: "minus.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(current ? 0.12 : hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: play)
        .onHover { hover = $0 }
        .help("Double-click to play")
    }
}

struct InfoPanel: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: PlaybackClock

    init(player: Player) {
        self.player = player
        self.clock = player.clock
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Media info").font(.system(size: 13, weight: .semibold)).padding(.bottom, 3)
            ForEach(lines, id: \.0) { k, v in
                HStack(alignment: .top, spacing: 10) {
                    Text(k).foregroundStyle(Theme.tertiary).frame(width: 74, alignment: .leading)
                    Text(v).foregroundStyle(.white.opacity(0.9))
                }
            }
        }
        .font(.system(size: 11.5).monospacedDigit())
        .padding(14)
        .frame(width: 330, alignment: .leading)
        .glassEffect(.regular.tint(Color.black.opacity(0.35)), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var lines: [(String, String)] {
        var out: [(String, String)] = []
        if let url = player.url { out.append(("File", url.isFileURL ? url.lastPathComponent : url.absoluteString)) }
        out.append(("Container", player.formatName))
        for s in player.streams where !s.isCover {
            switch s.type {
            case kVideo:
                var v = "\(s.codec.uppercased())  \(s.width)×\(s.height)"
                if s.fps > 0 { v += String(format: "  %.3g fps", s.fps) }
                out.append(("Video", v))
            case kAudio:
                out.append(("Audio", "\(s.label)  \(s.sampleRate / 1000) kHz"))
            default:
                break
            }
        }
        if player.hasVideo {
            out.append(("Decoding", player.hwDecoding ? "Hardware (VideoToolbox)" : "Software (FFmpeg)"))
            if player.rotation != 0 { out.append(("Rotation", "\(player.rotation)°")) }
        }
        if player.bitRate > 0 { out.append(("Bitrate", String(format: "%.2f Mb/s", Double(player.bitRate) / 1_000_000))) }
        let subs = player.subtitleChoices.count
        if subs > 0 { out.append(("Subtitles", "\(subs) track\(subs == 1 ? "" : "s")")) }
        if let a = player.audioLabel { out.append(("Source", a)) }
        if !player.outputNote.isEmpty { out.append(("Output", player.outputNote.replacingOccurrences(of: "Output ", with: ""))) }
        out.append(("Sound", AudioSettings.shared.summary))
        out.append(("Position", "\(formatTime(clock.time)) of \(formatTime(player.duration))"))
        return out
    }
}

struct HelpOverlay: View {
    @ObservedObject var ui: UIState
    private let keys: [(String, String)] = [
        ("Space", "Play / pause"), ("← →", "Back / forward 5 s"), ("⇧← ⇧→", "Back / forward 30 s"),
        ("↑ ↓", "Volume (up to 200%)"), ("M", "Mute"), ("[  ]", "Slower / faster"), ("\\", "Normal speed"),
        (",  .", "Frame step back / forward"), ("0–9", "Jump to 0–90%"), ("N  P", "Next / previous"),
        ("F", "Full screen"), ("Z", "Zoom to fill"), ("V", "Cycle subtitles"), ("B", "Cycle audio tracks"),
        ("G  H", "Subtitle earlier / later"), ("L", "A-B loop (press twice, then off)"), ("S", "Screenshot"),
        ("I", "Media info"), ("T", "Float on top"), ("Q", "Playlist"), ("Trackpad", "Swipe sideways to scrub, up/down for volume"),
        ("⌘O  ⌘U", "Open file / open link"),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture { ui.showHelp = false }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Keyboard & trackpad").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    IconButton(symbol: "xmark", size: 11) { ui.showHelp = false }
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                    ForEach(keys, id: \.0) { k, v in
                        GridRow {
                            Text(k).font(.system(size: 12, weight: .semibold).monospaced()).foregroundStyle(Theme.ember)
                            Text(v).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.88))
                        }
                    }
                }
            }
            .padding(22)
            .frame(width: 460)
            .glassEffect(.regular.tint(Color.black.opacity(0.4)), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
    }
}
