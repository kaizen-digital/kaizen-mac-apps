import SwiftUI

/// Start screen: open actions plus "Continue" (recent items with their resume point).
struct HomeView: View {
    @ObservedObject var library: Library

    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Theme.magenta.opacity(0.22), .clear], center: UnitPoint(x: 0.1, y: 0.0),
                           startRadius: 0, endRadius: 620)
            RadialGradient(colors: [Theme.ember.opacity(0.14), .clear], center: UnitPoint(x: 0.95, y: 0.15),
                           startRadius: 0, endRadius: 520)
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    header
                    StreamingCards()
                    if !library.items.isEmpty { recents }
                }
                .padding(.horizontal, 48)
                .padding(.top, 70)
                .padding(.bottom, 40)
                .frame(maxWidth: 1180, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accent)
                Text("KAIZEN PLAYER").font(.system(size: 11.5, weight: .semibold)).tracking(2.4).foregroundStyle(Theme.secondary)
            }
            Text("Plays anything.\nDrop it here.")
                .font(.system(size: 46, weight: .light))
                .lineSpacing(2)
            Text("Video, music, folders and links. MKV, WebM, AVI, FLAC, Opus, HEVC, AV1 and the rest, decoded on the GPU when the Mac can.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
                .frame(maxWidth: 520, alignment: .leading)
            HStack(spacing: 10) {
                Button { AppDelegate.shared?.openPanel(append: false) } label: {
                    Label("Open", systemImage: "folder").padding(.horizontal, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.magenta)
                .keyboardShortcut("o")
                Button { AppDelegate.shared?.openURLPrompt() } label: {
                    Label("Open link", systemImage: "link").padding(.horizontal, 4)
                }
                .buttonStyle(.glass)
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Continue").font(.system(size: 18, weight: .semibold))
                Spacer()
                Button("Clear") { library.clearAll() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 280), spacing: 18)], alignment: .leading, spacing: 22) {
                ForEach(library.items) { item in
                    RecentCard(item: item, library: library)
                }
            }
        }
    }
}

struct RecentCard: View {
    let item: Library.Item
    @ObservedObject var library: Library
    @Keep private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                thumb
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                if item.progress > 0.01 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.25))
                            Capsule().fill(Theme.accent).frame(width: g.size.width * item.progress)
                        }
                    }
                    .frame(height: 3)
                    .padding(10)
                }
                if hover {
                    Image(systemName: "play.fill")
                        .font(.system(size: 18))
                        .frame(width: 46, height: 46)
                        .glassEffect(.regular, in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
            .scaleEffect(hover ? 1.02 : 1)
            .animation(.snappy(duration: 0.2), value: hover)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(subtitle).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.tertiary)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { Player.shared.open(urls: [item.url]) }
        .contextMenu {
            Button("Play") { Player.shared.open(urls: [item.url]) }
            if item.url.isFileURL {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            }
            Button("Remove from list") { library.remove(item) }
        }
    }

    @ViewBuilder private var thumb: some View {
        let file = library.thumbURL(for: item.path)
        if let img = NSImage(contentsOf: file) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: item.isAudio ? .fit : .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(item.isAudio ? AnyView(blurredCover(img)) : AnyView(Color.black))
        } else {
            ZStack {
                LinearGradient(colors: [Color.white.opacity(0.08), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
                Image(systemName: item.isAudio ? "music.note" : "film").font(.system(size: 26, weight: .light))
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private func blurredCover(_ img: NSImage) -> some View {
        Image(nsImage: img).resizable().scaledToFill().blur(radius: 24).opacity(0.6).clipped()
    }

    private var subtitle: String {
        if item.duration > 0 && item.progress > 0.01 {
            return "\(formatTime(max(0, item.duration - item.position))) left"
        }
        return item.duration > 0 ? formatTime(item.duration) : (item.isAudio ? "Audio" : "Video")
    }
}

/// "Apple Music & Spotify" row on the start screen.
struct StreamingCards: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Apple Music & Spotify").font(.system(size: 18, weight: .semibold))
            HStack(spacing: 14) {
                ForEach(RemoteSource.allCases) { s in StreamingCard(source: s) }
            }
        }
    }
}

struct StreamingCard: View {
    let source: RemoteSource
    @Keep private var hover = false

    var body: some View {
        Button { RemotePlayer.shared.show(source) } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(source == .spotify
                              ? AnyShapeStyle(Color(red: 0.11, green: 0.73, blue: 0.33))
                              : AnyShapeStyle(LinearGradient(colors: [Color(red: 0.98, green: 0.24, blue: 0.35), Color(red: 0.98, green: 0.45, blue: 0.3)],
                                                             startPoint: .top, endPoint: .bottom)))
                    Image(systemName: source.symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title).font(.system(size: 14, weight: .semibold))
                    Text(status).font(.system(size: 11.5)).foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.tertiary)
            }
            .padding(12)
            .frame(width: 280)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(hover ? 0.09 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private var status: String {
        if !source.isInstalled { return "Not installed" }
        return source.isRunning ? "Control it here, with the EQ" : "Not open yet"
    }
}
