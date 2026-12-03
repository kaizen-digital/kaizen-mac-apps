import SwiftUI

/// Apple Music / Spotify screen: now playing, transport, library or links, EQ routing.
struct StreamingView: View {
    @ObservedObject var remote: RemotePlayer
    @ObservedObject var ui: UIState
    @ObservedObject var settings = AudioSettings.shared
    @ObservedObject var tap = StreamTap.shared
    let source: RemoteSource
    @Keep private var query = ""
    @Keep private var link = ""
    @Keep private var scrub: Double?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                backdrop(geo.size)
                HStack(spacing: 28) {
                    nowPlaying(width: min(geo.size.width * 0.42, 420))
                        .frame(maxWidth: .infinity)
                    sidePanel
                        .frame(width: 340)
                        .padding(.vertical, 60)
                }
                .padding(.horizontal, 36)
                VStack {
                    topBar
                    Spacer()
                }
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Parts

    private func backdrop(_ size: CGSize) -> some View {
        ZStack {
            Theme.background
            if let art = remote.artwork {
                Image(nsImage: art).resizable().scaledToFill().frame(width: size.width, height: size.height)
                    .blur(radius: 80).saturation(1.3).opacity(0.5).clipped()
            } else {
                RadialGradient(colors: [(source == .spotify ? Color.green : Theme.magenta).opacity(0.25), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 700)
            }
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { remote.hide() } label: {
                Label("Back", systemImage: "chevron.left").font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.glass)
            HStack(spacing: 2) {
                ForEach(RemoteSource.allCases) { s in
                    Button { remote.show(s) } label: {
                        Text(s.title).font(.system(size: 12, weight: s == source ? .semibold : .regular))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Capsule().fill(s == source ? Color.white.opacity(0.18) : .clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .glassEffect(.regular, in: Capsule())
            Spacer()
            Button { ui.showEQ = true } label: {
                Label(settings.eqOn ? "EQ · \(settings.presetName)" : "EQ", systemImage: "slider.vertical.3")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.glass)
        }
        .padding(.leading, 84)
        .padding(.trailing, 20)
        .padding(.top, 10)
    }

    @ViewBuilder private func nowPlaying(width: CGFloat) -> some View {
        if !source.isInstalled {
            placeholder("\(source.title) isn't installed",
                        "Install the \(source.appName) app, then come back here to control it and run it through the EQ.",
                        button: "Get \(source.appName)") {
                if let u = URL(string: source == .spotify ? "https://www.spotify.com/download/mac/" : "macappstore://") {
                    NSWorkspace.shared.open(u)
                }
            }
        } else if !remote.running {
            placeholder("\(source.appName) isn't open", "Open it here and keep it running in the background.",
                        button: "Open \(source.appName)") { remote.launch() }
        } else {
            VStack(spacing: 20) {
                artwork(width)
                VStack(spacing: 4) {
                    Text(remote.track?.title ?? "Nothing playing").font(.system(size: 24, weight: .semibold))
                        .lineLimit(2).multilineTextAlignment(.center)
                    if let t = remote.track {
                        Text(t.artist).font(.system(size: 15)).foregroundStyle(Theme.secondary).lineLimit(1)
                        Text(t.album).font(.system(size: 12.5)).foregroundStyle(Theme.tertiary).lineLimit(1)
                    }
                }
                transport.frame(maxWidth: width + 40)
                badges
            }
        }
    }

    private func artwork(_ side: CGFloat) -> some View {
        Group {
            if let art = remote.artwork {
                Image(nsImage: art).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: source == .spotify ? [Color(red: 0.11, green: 0.73, blue: 0.33), .black]
                                   : [Theme.magenta, Theme.ember], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: side * 0.28, weight: .ultraLight))
                }
            }
        }
        .frame(width: side * 0.78, height: side * 0.78)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 34, y: 18)
        .scaleEffect(1 + CGFloat(min(tap.level, 1)) * 0.02)
        .animation(.easeOut(duration: 0.3), value: tap.level)
    }

    private var transport: some View {
        VStack(spacing: 10) {
            let dur = max(remote.track?.duration ?? 0, 1)
            let pos = scrub ?? remote.position
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2)).frame(height: 5)
                    Capsule().fill(Theme.accent).frame(width: max(5, CGFloat(pos / dur) * g.size.width), height: 5)
                }
                .frame(height: 18)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { scrub = Double(min(max(0, $0.location.x / g.size.width), 1)) * dur }
                    .onEnded { _ in if let s = scrub { remote.seek(to: s) }; scrub = nil })
            }
            .frame(height: 18)
            HStack {
                Text(formatTime(pos)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
                Spacer()
                Text(formatTime(dur)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
            }
            HStack(spacing: 18) {
                IconButton(symbol: "shuffle", size: 13, help: "Shuffle", active: remote.shuffle) { remote.toggleShuffle() }
                IconButton(symbol: "backward.fill", size: 17, help: "Previous") { remote.previous() }
                IconButton(symbol: remote.playing ? "pause.fill" : "play.fill", size: 26, help: "Play / Pause") { remote.playPause() }
                IconButton(symbol: "forward.fill", size: 17, help: "Next") { remote.next() }
                IconButton(symbol: "arrow.up.forward.app", size: 13, help: "Show \(source.appName)") { remote.bringAppForward() }
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(Theme.tertiary)
                Slider(value: Binding(get: { remote.volume }, set: { remote.setVolume($0) }), in: 0...100)
                    .controlSize(.small).tint(.white)
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(Theme.tertiary)
            }
            .frame(maxWidth: 240)
        }
    }

    private var badges: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                badge(settings.tapStreaming && tap.active ? "Kaizen EQ on" : "Kaizen EQ off",
                      on: settings.tapStreaming && tap.active)
                if settings.night && settings.tapStreaming { badge("Night mode", on: true) }
            }
            Text(tap.status.isEmpty || tap.active ? source.losslessHint : tap.status)
                .font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center).frame(maxWidth: 360)
        }
    }

    private func badge(_ text: String, on: Bool) -> some View {
        Button { ui.showEQ = true } label: {
            Text(text).font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.white.opacity(0.1))))
        }
        .buttonStyle(.plain)
    }

    private func placeholder(_ title: String, _ detail: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: source.symbol).font(.system(size: 44, weight: .ultraLight)).foregroundStyle(Theme.secondary)
            Text(title).font(.system(size: 22, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 340)
            Button(button, action: action).buttonStyle(.glassProminent).tint(Theme.magenta).controlSize(.large).padding(.top, 6)
        }
    }

    // MARK: - Side panel

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if source == .appleMusic {
                Text("Your library").font(.system(size: 15, weight: .semibold))
                field("Search songs in your library", text: $query) { remote.searchLibrary(query) }
                Button("Search the Apple Music catalogue in Music ↗") { remote.openCatalogSearch(query) }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .disabled(query.isEmpty)
            } else {
                Text("Play from Spotify").font(.system(size: 15, weight: .semibold))
                field("Paste a Spotify link (track, album, playlist)", text: $link) { remote.openLink(link) }
                field("Search Spotify", text: $query) { remote.openCatalogSearch(query) }
                Text("Search results open in the Spotify app; links play straight away.")
                    .font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            }
            if let m = remote.message {
                Text(m).font(.system(size: 11.5)).foregroundStyle(Theme.ember).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(remote.results) { r in
                        row(r.title, r.subtitle, symbol: "music.note") { remote.playResult(r) }
                    }
                    if source == .appleMusic && !remote.playlists.isEmpty {
                        Text("Playlists").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .padding(.top, remote.results.isEmpty ? 0 : 12).padding(.bottom, 4)
                        ForEach(remote.playlists, id: \.self) { p in
                            row(p, nil, symbol: "music.note.list") { remote.playPlaylist(p) }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .glassEffect(.regular.tint(Color.black.opacity(0.3)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func field(_ placeholder: String, text: Binding<String>, submit: @escaping () -> Void) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
            .onSubmit(submit)
    }

    private func row(_ title: String, _ subtitle: String?, symbol: String, action: @escaping () -> Void) -> some View {
        StreamRow(title: title, subtitle: subtitle, symbol: symbol, action: action)
    }
}

struct StreamRow: View {
    let title: String
    let subtitle: String?
    let symbol: String
    let action: () -> Void
    @Keep private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: hover ? "play.fill" : symbol).font(.system(size: 11))
                    .foregroundStyle(hover ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.tertiary)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5)).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
