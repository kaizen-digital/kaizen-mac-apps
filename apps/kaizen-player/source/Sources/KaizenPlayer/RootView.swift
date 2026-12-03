import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var player: Player
    @ObservedObject var ui: UIState
    @ObservedObject var remote = RemotePlayer.shared

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VideoSurface(player: player)
                .opacity(player.hasVideo ? 1 : 0)
                .ignoresSafeArea()
            if player.isOpen && !player.hasVideo {
                MusicView(player: player, clock: player.clock).allowsHitTesting(false)
            }
            if let source = remote.source {
                StreamingView(remote: remote, ui: ui, source: source)
            } else if !player.isOpen {
                HomeView(library: Library.shared)
            } else {
                SubtitleView(player: player, ui: ui).allowsHitTesting(false)
                overlays
            }
            OSDView(player: player)
            if ui.showEQ {
                EQPanel(settings: AudioSettings.shared, ui: ui, player: player)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            if ui.showHelp { HelpOverlay(ui: ui) }
            if ui.dropTargeted { DropHint() }
        }
        .ignoresSafeArea()
        .onContinuousHover { _ in ui.poke() }
        .onDrop(of: [.fileURL, .url], isTargeted: $ui.dropTargeted) { providers in
            handleDrop(providers)
        }
        .preferredColorScheme(.dark)
    }

    private var overlays: some View {
        ZStack {
            VStack(spacing: 0) {
                TitlePill(player: player)
                    .padding(.top, ui.isFullScreen ? 18 : 12)
                Spacer()
                ControlBar(player: player, ui: ui)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)
            }
            .opacity(ui.controlsVisible || !player.hasVideo ? 1 : 0)
            .animation(.easeOut(duration: 0.25), value: ui.controlsVisible)
            HStack(alignment: .top) {
                if ui.showInfo {
                    InfoPanel(player: player)
                        .padding(.leading, 20)
                        .padding(.top, 56)
                        .transition(.opacity)
                }
                Spacer()
                if ui.showPlaylist {
                    PlaylistPanel(player: player, ui: ui)
                        .padding(.trailing, 16)
                        .padding(.top, 52)
                        .padding(.bottom, 120)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let append = NSEvent.modifierFlags.contains(.option)
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !urls.isEmpty else { return }
            if let first = urls.first, !first.isFileURL,
               first.absoluteString.contains("spotify") || first.absoluteString.contains("music.apple.com") {
                RemotePlayer.shared.openLink(first.absoluteString)
                return
            }
            RemotePlayer.shared.hide()
            Player.shared.open(urls: urls, append: append)
        }
        return true
    }
}

struct TitlePill: View {
    @ObservedObject var player: Player

    var body: some View {
        HStack(spacing: 8) {
            Text(player.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            if player.playlist.count > 1 {
                Text("\(player.index + 1) of \(player.playlist.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            if player.hasVideo && player.loopA != nil {
                Image(systemName: "repeat").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ember)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .glassEffect(.regular.tint(Color.black.opacity(0.25)), in: Capsule())
        .frame(maxWidth: 520)
        .opacity(player.hasVideo ? 1 : 0)
    }
}

struct DropHint: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 7]))
                .padding(28)
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.circle").font(.system(size: 40, weight: .light))
                Text("Drop to play").font(.system(size: 22, weight: .light))
                Text("Hold ⌥ to add to the playlist instead").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct OSDView: View {
    @ObservedObject var player: Player

    var body: some View {
        VStack {
            if let text = player.osd {
                Text(text)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect(.regular.tint(Color.black.opacity(0.3)), in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .padding(.top, 54)
            }
            Spacer()
        }
        .animation(.easeOut(duration: 0.18), value: player.osd)
        .allowsHitTesting(false)
    }
}

struct SubtitleView: View {
    @ObservedObject var player: Player
    @ObservedObject var ui: UIState

    var body: some View {
        GeometryReader { geo in
            if let cue = player.subtitle {
                if let img = cue.image, cue.canvas.width > 0 {
                    let video = fitted(player.videoSize, in: geo.size)
                    let s = video.width / cue.canvas.width
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .frame(width: cue.rect.width * s, height: cue.rect.height * s)
                        .position(x: video.minX + (cue.rect.midX) * s, y: video.minY + cue.rect.midY * s)
                } else {
                    VStack {
                        Spacer()
                        Text(cue.text)
                            .font(.system(size: max(15, min(44, geo.size.height * 0.043)), weight: .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .shadow(color: .black, radius: 1.5, x: 0, y: 1)
                            .shadow(color: .black.opacity(0.7), radius: 6)
                            .padding(.horizontal, 40)
                            .padding(.bottom, ui.controlsVisible ? 128 : max(28, geo.size.height * 0.06))
                            .frame(maxWidth: .infinity)
                    }
                    .animation(.easeOut(duration: 0.25), value: ui.controlsVisible)
                }
            }
        }
    }

    private func fitted(_ size: CGSize, in box: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: box) }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }
}
