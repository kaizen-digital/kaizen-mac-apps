import SwiftUI

/// Bottom transport bar: one Liquid Glass slab over the picture.
struct ControlBar: View {
    @ObservedObject var player: Player
    @ObservedObject var ui: UIState

    var body: some View {
        VStack(spacing: 6) {
            SeekBar(player: player, clock: player.clock)
            HStack(spacing: 4) {
                IconButton(symbol: "backward.end.fill", size: 13, help: "Previous (P)") { player.previous() }
                IconButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", size: 20, help: "Play / Pause (Space)") {
                    player.togglePlay()
                }
                IconButton(symbol: "forward.end.fill", size: 13, help: "Next (N)") { player.next() }
                TimeLabel(player: player, clock: player.clock)
                    .padding(.leading, 6)
                Spacer(minLength: 8)
                SpeedMenu(player: player, ui: ui)
                VolumeControl(player: player)
                IconButton(symbol: "slider.vertical.3", size: 14, help: "Equalizer (E)", active: AudioSettings.shared.eqOn) {
                    withAnimation(.snappy(duration: 0.2)) { ui.showEQ.toggle() }
                }
                TracksMenu(player: player, ui: ui)
                if player.playlist.count > 1 || ui.showPlaylist {
                    IconButton(symbol: "list.bullet", size: 14, help: "Playlist", active: ui.showPlaylist) {
                        withAnimation(.snappy(duration: 0.25)) { ui.showPlaylist.toggle() }
                    }
                }
                if player.hasVideo {
                    IconButton(symbol: "pip.enter", size: 14, help: "Picture in Picture") { PiP.shared.toggle() }
                    IconButton(symbol: ui.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               size: 13, help: "Full screen (F)") {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .glassEffect(.regular.tint(Color.black.opacity(0.22)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .frame(maxWidth: 880)
        .onHover { ui.pointerOverControls = $0; ui.poke() }
    }
}

struct TimeLabel: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: PlaybackClock
    @Keep private var showRemaining = false

    var body: some View {
        let hours = player.duration >= 3600
        let right = showRemaining ? "−" + formatTime(max(0, player.duration - clock.time), forceHours: hours)
            : formatTime(player.duration, forceHours: hours)
        HStack(spacing: 5) {
            Text(formatTime(clock.time, forceHours: hours)).foregroundStyle(.white)
            Text("/").foregroundStyle(Theme.tertiary)
            Text(player.duration > 0 ? right : "Live").foregroundStyle(Theme.secondary)
        }
        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
        .onTapGesture { showRemaining.toggle() }
        .help("Click to show time remaining")
    }
}

/// Seek bar with chapter ticks, A-B loop band and a live thumbnail preview on hover.
struct SeekBar: View {
    @ObservedObject var player: Player
    @ObservedObject var clock: PlaybackClock
    @ObservedObject var preview = PreviewThumbs.shared
    @Keep private var hoverX: CGFloat?
    @Keep private var scrubTime: Double?
    @Keep private var lastSeek = Date.distantPast

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let dur = max(player.duration, 0.001)
            let shown = scrubTime ?? clock.time
            let frac = CGFloat(min(1, max(0, shown / dur)))
            let active = hoverX != nil || scrubTime != nil
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: active ? 7 : 4)
                if let a = player.loopA {
                    let b = player.loopB ?? shown
                    Rectangle().fill(Theme.ember.opacity(0.35))
                        .frame(width: max(2, CGFloat((b - a) / dur) * w), height: active ? 7 : 4)
                        .offset(x: CGFloat(a / dur) * w)
                }
                Capsule().fill(Theme.accent).frame(width: max(active ? 7 : 4, frac * w), height: active ? 7 : 4)
                ForEach(Array(player.chapters.enumerated()), id: \.offset) { _, ch in
                    if ch.start > 0.5 {
                        Rectangle().fill(Color.black.opacity(0.55)).frame(width: 2, height: active ? 7 : 4)
                            .offset(x: CGFloat(ch.start / dur) * w - 1)
                    }
                }
                Circle().fill(.white).frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .offset(x: frac * w - 6.5)
                    .opacity(active ? 1 : 0)
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .overlay(alignment: .bottomLeading) {
                if let x = hoverX, player.duration > 0 {
                    HoverPreview(player: player, preview: preview, time: Double(x / w) * dur)
                        .offset(x: min(max(0, x - 80), w - 160), y: -30)
                        .allowsHitTesting(false)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hoverX = min(max(0, p.x), w)
                    if let url = player.url, player.hasVideo {
                        preview.request(url: url, time: Double(hoverX! / w) * dur, rotation: player.rotation)
                    }
                case .ended:
                    hoverX = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let t = Double(min(max(0, g.location.x), w) / w) * dur
                        scrubTime = t
                        hoverX = min(max(0, g.location.x), w)
                        if Date().timeIntervalSince(lastSeek) > 0.1 {
                            lastSeek = Date()
                            player.seek(to: t, accurate: false)
                        }
                    }
                    .onEnded { g in
                        let t = Double(min(max(0, g.location.x), w) / w) * dur
                        player.seek(to: t, accurate: true)
                        scrubTime = nil
                    }
            )
        }
        .frame(height: 20)
        .animation(.easeOut(duration: 0.15), value: hoverX != nil)
    }
}

struct HoverPreview: View {
    @ObservedObject var player: Player
    @ObservedObject var preview: PreviewThumbs
    let time: Double

    var body: some View {
        VStack(spacing: 6) {
            if player.hasVideo, let img = preview.image {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 160, height: 90)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.25), lineWidth: 1))
            }
            VStack(spacing: 1) {
                Text(formatTime(time)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                if let ch = player.chapters.last(where: { $0.start <= time }) {
                    Text(ch.title).font(.system(size: 10.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .glassEffect(.regular.tint(Color.black.opacity(0.35)), in: Capsule())
        }
        .frame(width: 160)
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

struct VolumeControl: View {
    @ObservedObject var player: Player
    @Keep private var hover = false
    @Keep private var dragging = false

    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: icon, size: 14, help: "Mute (M)") { player.toggleMute() }
            if hover || dragging {
                GeometryReader { geo in
                    let w = geo.size.width
                    let v = CGFloat(player.muted ? 0 : player.volume) / 2
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18)).frame(height: 4)
                        Capsule().fill(player.volume > 1 ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.white))
                            .frame(width: max(4, v * w), height: 4)
                        Rectangle().fill(Color.white.opacity(0.5)).frame(width: 1.5, height: 9).offset(x: w / 2)
                        Circle().fill(.white).frame(width: 11, height: 11).offset(x: v * w - 5.5)
                    }
                    .frame(height: 22)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            dragging = true
                            var nv = Float(min(max(0, g.location.x / w), 1) * 2)
                            if abs(nv - 1) < 0.04 { nv = 1 }   // detent at 100%
                            player.setVolume(nv)
                        }
                        .onEnded { _ in dragging = false })
                }
                .frame(width: 92, height: 22)
                .transition(.opacity.combined(with: .move(edge: .leading)))
            }
        }
        .onHover { h in withAnimation(.snappy(duration: 0.2)) { hover = h } }
    }

    private var icon: String {
        if player.muted || player.volume == 0 { return "speaker.slash.fill" }
        if player.volume < 0.34 { return "speaker.wave.1.fill" }
        if player.volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

struct SpeedMenu: View {
    @ObservedObject var player: Player
    @ObservedObject var ui: UIState
    private let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4]

    var body: some View {
        Menu {
            ForEach(speeds, id: \.self) { s in
                Button { player.setRate(s) } label: {
                    if s == player.rate { Label(rateLabel(s), systemImage: "checkmark") } else { Text(rateLabel(s)) }
                }
            }
        } label: {
            Text(rateLabel(player.rate))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(player.rate == 1 ? AnyShapeStyle(Color.white.opacity(0.86)) : AnyShapeStyle(Theme.accent))
                .frame(minWidth: 34, minHeight: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Playback speed ( [ and ] )")
    }
}

struct TracksMenu: View {
    @ObservedObject var player: Player
    @ObservedObject var ui: UIState

    var body: some View {
        Menu {
            if player.audioStreams.count > 0 {
                Section("Audio track") {
                    ForEach(player.audioStreams) { s in
                        Button { player.selectAudio(s.id) } label: { check(s.label, s.id == player.audioIndex) }
                    }
                }
            }
            Section("Sound") {
                Button("Equalizer…") { ui.showEQ = true }
                Button { AudioSettings.shared.night.toggle() } label: { check("Night mode", AudioSettings.shared.night) }
            }
            Section("Subtitles") {
                Button { player.selectSubtitle(nil) } label: { check("Off", player.subtitleID == nil) }
                ForEach(player.subtitleChoices) { c in
                    Button { player.selectSubtitle(c) } label: { check(c.title, c.id == player.subtitleID) }
                }
                Button("Load subtitle file…") { AppDelegate.shared?.chooseSubtitle() }
                if player.subtitleID != nil {
                    Button("Show earlier (G)") { player.adjustSubtitleDelay(-0.1) }
                    Button("Show later (H)") { player.adjustSubtitleDelay(0.1) }
                }
            }
        } label: {
            Image(systemName: "captions.bubble")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(player.subtitleID != nil ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.white.opacity(0.86)))
                .frame(width: 33, height: 31)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Audio & subtitles")
    }

    @ViewBuilder private func check(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}
