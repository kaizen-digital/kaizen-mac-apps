import SwiftUI

/// 10-band equalizer with presets, preamp, night mode and lossless options.
struct EQPanel: View {
    @ObservedObject var settings: AudioSettings
    @ObservedObject var ui: UIState
    @ObservedObject var player: Player
    @ObservedObject var tap = StreamTap.shared
    @ObservedObject var remote = RemotePlayer.shared

    var body: some View {
        ZStack {
            Color.black.opacity(0.3).ignoresSafeArea().onTapGesture { ui.showEQ = false }
            VStack(alignment: .leading, spacing: 16) {
                header
                presets
                bands
                Divider().overlay(Theme.hairline)
                options
            }
            .padding(22)
            .frame(width: 600)
            .glassEffect(.regular.tint(Color.black.opacity(0.42)), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .onHover { ui.pointerOverControls = $0 }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Equalizer").font(.system(size: 18, weight: .semibold))
                Text(settings.eqOn ? settings.presetName : "Off — audio passes through untouched")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Toggle("", isOn: $settings.eqOn).toggleStyle(.switch).labelsHidden().tint(Theme.magenta)
            IconButton(symbol: "xmark", size: 11, help: "Close (E)") { ui.showEQ = false }
        }
    }

    private var presets: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(EQPreset.all) { p in
                    let on = settings.eqOn && settings.presetName == p.name
                    Button { settings.apply(p) } label: {
                        Text(p.name)
                            .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background(Capsule().fill(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.white.opacity(0.08))))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var bands: some View {
        HStack(alignment: .bottom, spacing: 0) {
            BandSlider(label: "PRE", value: settings.preamp, tint: Color.white.opacity(0.7)) { settings.preamp = $0 }
                .padding(.trailing, 10)
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 170).padding(.trailing, 6)
            ForEach(0..<AudioSettings.bandLabels.count, id: \.self) { i in
                BandSlider(label: AudioSettings.bandLabels[i], value: settings.gains[i], tint: nil) {
                    settings.setBand(i, $0)
                    if !settings.eqOn { settings.eqOn = true }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .opacity(settings.eqOn ? 1 : 0.45)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 11) {
            option("Night mode", "Evens out loud and quiet parts for late-night listening.", $settings.night)
            option("Lossless output", "Switches your Mac's output to the file's own sample rate (e.g. 96 kHz) so lossless music isn't resampled. "
                + (player.audioLabel.map { "Now: \($0)" + (player.outputNote.isEmpty ? "" : " → \(player.outputNote)") } ?? ""),
                   $settings.matchSampleRate)
            option("Apply to Apple Music & Spotify",
                   tap.status.isEmpty ? "Routes their sound through this EQ. macOS asks once for audio recording permission." : tap.status,
                   Binding(get: { settings.tapStreaming }, set: { on in
                       settings.tapStreaming = on
                       if on {
                           let ids = remote.source.map { [$0.bundleID] } ?? RemoteSource.allCases.map(\.bundleID)
                           StreamTap.shared.start(bundleIDs: ids)
                       } else {
                           StreamTap.shared.stop()
                       }
                   }))
        }
    }

    private func option(_ title: String, _ detail: String, _ binding: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: binding).toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Theme.magenta)
        }
    }
}

/// One vertical ±12 dB slider; double-click resets it to 0.
struct BandSlider: View {
    let label: String
    let value: Float
    let tint: Color?
    let onChange: (Float) -> Void
    private let height: CGFloat = 150

    var body: some View {
        VStack(spacing: 6) {
            Text(value == 0 ? "0" : String(format: "%+.0f", value))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(value == 0 ? Theme.tertiary : .white)
            GeometryReader { geo in
                let h = geo.size.height
                let y = CGFloat(1 - (value + 12) / 24) * h
                let mid = h / 2
                ZStack(alignment: .top) {
                    Capsule().fill(Color.white.opacity(0.12)).frame(width: 4)
                    Rectangle().fill(Color.white.opacity(0.25)).frame(width: 12, height: 1).offset(y: mid)
                    Capsule()
                        .fill(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(LinearGradient(colors: [Theme.ember, Theme.magenta], startPoint: .top, endPoint: .bottom)))
                        .frame(width: 4, height: abs(y - mid))
                        .offset(y: min(y, mid))
                    Circle().fill(.white).frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.4), radius: 3)
                        .offset(y: y - 7)
                }
                .frame(width: geo.size.width, height: h)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let v = Float(1 - min(max(0, g.location.y), h) / h) * 24 - 12
                    onChange(abs(v) < 0.6 ? 0 : v)
                })
                .onTapGesture(count: 2) { onChange(0) }
            }
            .frame(height: height)
            Text(label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.secondary)
        }
        .frame(minWidth: 40)
    }
}
