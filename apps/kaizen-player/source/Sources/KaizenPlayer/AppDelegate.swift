import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?
    private(set) var window: NSWindow!
    private let player = Player.shared
    private let ui = UIState.shared
    private var keyMonitor: Any?
    private var bag = Set<AnyCancellable>()
    private var openedFromLaunch = false
    private var termSource: DispatchSourceSignal?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.regular)
        OutputDevice.restoreAfterCrash()
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        termSource = term
        NSApp.mainMenu = MenuBuilder.build(target: self)
        makeWindow()
        installKeyMonitor()
        player.onOpened = { [weak self] in self?.mediaChanged() }
        ui.$controlsVisible.sink { [weak self] visible in self?.setTitlebarVisible(visible) }.store(in: &bag)
        NSApp.activate(ignoringOtherApps: true)
        let files = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            if AudioSettings.shared.tapStreaming {
                let running = RemoteSource.allCases.filter(\.isRunning).map(\.bundleID)
                if !running.isEmpty { StreamTap.shared.start(bundleIDs: running) }
            }
            guard !self.openedFromLaunch, !files.isEmpty else { return }
            self.player.open(urls: files)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedFromLaunch = true
        RemotePlayer.shared.hide()
        player.open(urls: urls)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        StreamTap.shared.stop()
        player.shutdown()
    }

    // MARK: - Window

    private func makeWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.backgroundColor = .black
        w.minSize = NSSize(width: 520, height: 320)
        w.collectionBehavior = [.fullScreenPrimary]
        w.isReleasedWhenClosed = false
        w.title = "Kaizen Player"
        w.delegate = self
        w.contentView = PlayerHostingView(rootView: RootView(player: player, ui: ui))
        w.setFrameAutosaveName("KaizenPlayerMain")
        if w.frame.width < 600 { w.center() }
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    private func mediaChanged() {
        guard let window else { return }
        window.title = player.isOpen ? player.title : "Kaizen Player"
        if let url = player.url, url.isFileURL { window.representedURL = url } else { window.representedURL = nil }
        ui.poke()
        PiP.shared.refresh()
        guard !window.styleMask.contains(.fullScreen) else { return }
        if player.hasVideo, player.videoSize.width > 0 {
            fit(window, to: player.videoSize)
        } else {
            window.contentResizeIncrements = NSSize(width: 1, height: 1)
        }
    }

    /// Sizes the window to the video's shape, keeping its centre where it was.
    private func fit(_ window: NSWindow, to video: CGSize) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        var w = video.width, h = video.height
        let maxW = area.width * 0.78, maxH = area.height * 0.82
        let scaleDown = min(1, maxW / w, maxH / h)
        w *= scaleDown
        h *= scaleDown
        if w < 760 {
            let up = min(760 / w, maxH / h)
            w *= up
            h *= up
        }
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        var frame = NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        frame.origin.x = min(max(area.minX, frame.origin.x), area.maxX - w)
        frame.origin.y = min(max(area.minY, frame.origin.y), area.maxY - h)
        window.contentAspectRatio = NSSize(width: video.width, height: video.height)
        window.setFrame(frame, display: true, animate: true)
    }

    private func setTitlebarVisible(_ visible: Bool) {
        guard let close = window?.standardWindowButton(.closeButton)?.superview else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            close.animator().alphaValue = visible || !player.hasVideo ? 1 : 0
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { ui.isFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { ui.isFullScreen = false }

    // MARK: - Actions

    func openPanel(append: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = append ? "Add to the playlist" : "Choose videos, music or folders"
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let self else { return }
            self.player.open(urls: panel.urls, append: append)
        }
    }

    func openURLPrompt() {
        let alert = NSAlert()
        alert.messageText = "Open a link"
        alert.informativeText = "Paste a direct media link or a stream address (http, https, rtsp, rtmp, HLS .m3u8)."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "https://…"
        if let s = NSPasteboard.general.string(forType: .string), s.contains("://") { field.stringValue = s }
        alert.accessoryView = field
        alert.addButton(withTitle: "Play")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: text), url.scheme != nil else { return }
            self?.player.open(urls: [url])
        }
    }

    func chooseSubtitle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MediaKinds.subtitles.compactMap { UTType(filenameExtension: $0) }
        panel.allowsOtherFileTypes = true
        panel.message = "Choose a subtitle file"
        if let url = player.url, url.isFileURL { panel.directoryURL = url.deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            self?.player.loadExternalSubtitle(url, select: true)
        }
    }

    func toggleFloat() {
        guard let window else { return }
        window.level = window.level == .floating ? .normal : .floating
        player.showOSD(window.level == .floating ? "Floating on top" : "Normal window")
    }

    // MARK: - Keys

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if NSApp.modalWindow != nil || self.window.attachedSheet != nil { return e }
            if self.window.firstResponder is NSTextView { return e }
            let mods = e.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty else { return e }
            return self.handleKey(e) ? nil : e
        }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        let p = player
        let shift = e.modifierFlags.contains(.shift)
        switch e.keyCode {
        case 123: p.seek(by: shift ? -30 : -5); return true          // ←
        case 124: p.seek(by: shift ? 30 : 5); return true            // →
        case 126: p.setVolume(p.volume + 0.05); return true          // ↑
        case 125: p.setVolume(p.volume - 0.05); return true          // ↓
        case 53:                                                      // esc
            if ui.showHelp { ui.showHelp = false; return true }
            if ui.showEQ { ui.showEQ = false; return true }
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil); return true }
            return false
        default: break
        }
        guard let ch = e.charactersIgnoringModifiers?.lowercased(), let c = ch.first else { return false }
        if c == "e" {
            withAnimation(.snappy(duration: 0.2)) { ui.showEQ.toggle() }
            return true
        }
        let remote = RemotePlayer.shared
        if remote.source != nil {
            switch c {
            case " ", "k": remote.playPause()
            case "n": remote.next()
            case "p": remote.previous()
            default: return false
            }
            return true
        }
        if !p.isOpen && c != "?" && c != "/" { return false }
        switch c {
        case " ", "k": p.togglePlay()
        case "f": window.toggleFullScreen(nil)
        case "m": p.toggleMute()
        case "[": p.setRate(p.rate - (p.rate <= 1 ? 0.25 : 0.25))
        case "]": p.setRate(p.rate + 0.25)
        case "\\", "=": p.setRate(1)
        case ",": p.stepFrame(-1)
        case ".": p.stepFrame(1)
        case "n": p.next()
        case "p": p.previous()
        case "s": p.takeScreenshot()
        case "v": p.cycleSubtitle()
        case "b": p.cycleAudio()
        case "g": p.adjustSubtitleDelay(-0.1)
        case "h": p.adjustSubtitleDelay(0.1)
        case "l": p.cycleABLoop()
        case "z":
            p.zoomFill.toggle()
            p.showOSD(p.zoomFill ? "Zoom to fill" : "Fit to window")
        case "i": withAnimation { ui.showInfo.toggle() }
        case "t": toggleFloat()
        case "q": withAnimation(.snappy(duration: 0.25)) { ui.showPlaylist.toggle() }
        case "?", "/": ui.showHelp.toggle()
        case "0"..."9":
            guard let d = Int(String(c)) else { return false }
            p.jump(toFraction: Double(d) / 10)
        default: return false
        }
        ui.poke()
        return true
    }

    // MARK: - Menu actions

    @objc func menuOpen(_ s: Any?) { openPanel(append: false) }
    @objc func menuAdd(_ s: Any?) { openPanel(append: true) }
    @objc func menuOpenURL(_ s: Any?) { openURLPrompt() }
    @objc func menuSubtitle(_ s: Any?) { if player.isOpen { chooseSubtitle() } }
    @objc func menuClose(_ s: Any?) {
        if player.isOpen { player.close() } else { window.performClose(nil) }
    }
    @objc func menuPlay(_ s: Any?) { player.togglePlay() }
    @objc func menuNext(_ s: Any?) { player.next() }
    @objc func menuPrev(_ s: Any?) { player.previous() }
    @objc func menuFwd(_ s: Any?) { player.seek(by: 10) }
    @objc func menuBack(_ s: Any?) { player.seek(by: -10) }
    @objc func menuFaster(_ s: Any?) { player.setRate(player.rate + 0.25) }
    @objc func menuSlower(_ s: Any?) { player.setRate(player.rate - 0.25) }
    @objc func menuNormalSpeed(_ s: Any?) { player.setRate(1) }
    @objc func menuLoop(_ s: Any?) { player.cycleABLoop() }
    @objc func menuVolUp(_ s: Any?) { player.setVolume(player.volume + 0.1) }
    @objc func menuVolDown(_ s: Any?) { player.setVolume(player.volume - 0.1) }
    @objc func menuMute(_ s: Any?) { player.toggleMute() }
    @objc func menuEQ(_ s: Any?) { withAnimation(.snappy(duration: 0.2)) { ui.showEQ.toggle() } }
    @objc func menuNight(_ s: Any?) {
        AudioSettings.shared.night.toggle()
        player.showOSD(AudioSettings.shared.night ? "Night mode on" : "Night mode off")
    }
    @objc func menuAppleMusic(_ s: Any?) { RemotePlayer.shared.show(.appleMusic) }
    @objc func menuSpotify(_ s: Any?) { RemotePlayer.shared.show(.spotify) }
    @objc func menuStreamLink(_ s: Any?) {
        let alert = NSAlert()
        alert.messageText = "Play a Spotify or Apple Music link"
        alert.informativeText = "Paste a link to a song, album or playlist."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "https://open.spotify.com/… or https://music.apple.com/…"
        if let s = NSPasteboard.general.string(forType: .string), s.contains("spotify") || s.contains("music.apple.com") {
            field.stringValue = s
        }
        alert.accessoryView = field
        alert.addButton(withTitle: "Play")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            RemotePlayer.shared.openLink(field.stringValue)
        }
    }
    @objc func menuCycleAudio(_ s: Any?) { player.cycleAudio() }
    @objc func menuCycleSubs(_ s: Any?) { player.cycleSubtitle() }
    @objc func menuFullscreen(_ s: Any?) { window.toggleFullScreen(nil) }
    @objc func menuFloat(_ s: Any?) { toggleFloat() }
    @objc func menuZoom(_ s: Any?) { player.zoomFill.toggle() }
    @objc func menuPiP(_ s: Any?) { if player.hasVideo { PiP.shared.toggle() } }
    @objc func menuShot(_ s: Any?) { player.takeScreenshot() }
    @objc func menuInfo(_ s: Any?) { withAnimation { ui.showInfo.toggle() } }
    @objc func menuPlaylist(_ s: Any?) { withAnimation { ui.showPlaylist.toggle() } }
    @objc func menuHelp(_ s: Any?) { ui.showHelp.toggle() }
    @objc func menuResume(_ s: NSMenuItem) {
        let on = !(UserDefaults.standard.object(forKey: "resume") as? Bool ?? true)
        UserDefaults.standard.set(on, forKey: "resume")
        s.state = on ? .on : .off
    }
}

/// Clicks on an inactive window act immediately (seek bar, controls) instead of only focusing it.
final class PlayerHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
