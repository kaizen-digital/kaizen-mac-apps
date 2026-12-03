import AppKit
import SwiftUI

/// SDK 27's @State is a macro that needs Xcode's plugin; the property wrapper itself still works.
typealias Keep<V> = SwiftUICore.State<V>

enum Theme {
    static let background = Color(red: 0.035, green: 0.035, blue: 0.043)
    static let magenta = Color(red: 0.91, green: 0.28, blue: 0.50)
    static let ember = Color(red: 1.0, green: 0.55, blue: 0.25)
    static let accent = LinearGradient(colors: [magenta, ember], startPoint: .leading, endPoint: .trailing)
    static let secondary = Color.white.opacity(0.62)
    static let tertiary = Color.white.opacity(0.38)
    static let hairline = Color.white.opacity(0.10)
}

/// UI-only state: overlays, auto-hide, drop targeting.
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var controlsVisible = true
    @Published var showPlaylist = false
    @Published var showInfo = false
    @Published var showHelp = false
    @Published var showEQ = false
    @Published var dropTargeted = false
    @Published var isFullScreen = false
    var pointerOverControls = false
    var menuOpen = false
    private var hideWork: DispatchWorkItem?

    func poke() {
        if !controlsVisible { controlsVisible = true }
        scheduleHide()
    }

    func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let p = Player.shared
            if p.isPlaying && p.hasVideo && !self.pointerOverControls && !self.menuOpen && !self.showPlaylist && !self.showEQ {
                self.controlsVisible = false
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }
}

/// A plain icon button used across the glass bars.
struct IconButton: View {
    let symbol: String
    var size: CGFloat = 15
    var help: String = ""
    var active = false
    let action: () -> Void
    @Keep private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.white.opacity(hover ? 1 : 0.86)))
                .frame(width: size + 19, height: size + 17)
                .background(Circle().fill(Color.white.opacity(hover ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}
