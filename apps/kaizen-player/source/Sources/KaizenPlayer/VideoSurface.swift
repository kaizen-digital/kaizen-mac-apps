import AVFoundation
import AppKit
import SwiftUI

/// Hosts the AVSampleBufferDisplayLayer. Also owns the mouse on the picture:
/// click = play/pause, double-click = full screen, drag = move window, trackpad = scrub/volume.
final class VideoHostView: NSView {
    private let player = Player.shared
    private var pendingClick: DispatchWorkItem?
    private var dragStart: NSPoint?
    private var dragged = false
    private var scrubTarget: Double?
    private var lastScrubSeek = Date.distantPast
    private var volumeAccum: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(player.displayLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        updateLayer(animated: false)
    }

    func updateLayer(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        let b = bounds
        let rot = player.rotation
        let dl = player.displayLayer
        dl.videoGravity = player.zoomFill ? .resizeAspectFill : .resizeAspect
        dl.setAffineTransform(.identity)
        if rot == 90 || rot == 270 {
            dl.bounds = CGRect(x: 0, y: 0, width: b.height, height: b.width)
        } else {
            dl.bounds = CGRect(origin: .zero, size: b.size)
        }
        dl.position = CGPoint(x: b.midX, y: b.midY)
        if rot != 0 { dl.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(rot) * .pi / 180)) }
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        UIState.shared.poke()
        if event.clickCount == 2 {
            pendingClick?.cancel()
            window?.toggleFullScreen(nil)
            return
        }
        dragStart = NSEvent.mouseLocation
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, !dragged else { return }
        let p = NSEvent.mouseLocation
        if hypot(p.x - start.x, p.y - start.y) > 3, let window, !window.styleMask.contains(.fullScreen) {
            dragged = true
            window.performDrag(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard !dragged, event.clickCount == 1, player.isOpen else { return }
        pendingClick?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.player.togglePlay() }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    override func scrollWheel(with event: NSEvent) {
        guard player.isOpen else { return }
        UIState.shared.poke()
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if abs(dx) > abs(dy) * 1.2 {
            // horizontal: scrub
            let base = scrubTarget ?? player.currentTime
            let secondsPerPoint = precise ? max(0.05, player.duration / 2400) : 2.0
            var t = base - Double(dx) * secondsPerPoint
            t = max(0, player.duration > 0 ? min(t, player.duration - 0.1) : t)
            scrubTarget = t
            player.showOSD("\(formatTime(t)) / \(formatTime(player.duration))")
            if Date().timeIntervalSince(lastScrubSeek) > 0.08 {
                lastScrubSeek = Date()
                player.seek(to: t, accurate: false)
            }
            if event.phase == .ended || event.momentumPhase == .ended || (!precise) {
                player.seek(to: t, accurate: true)
                scrubTarget = nil
            }
        } else if abs(dy) > 0 {
            volumeAccum += precise ? dy : dy * 6
            if abs(volumeAccum) >= 4 {
                let steps = (volumeAccum / 4).rounded(.towardZero)
                volumeAccum -= steps * 4
                player.setVolume(player.volume + Float(steps) * 0.01)
            }
        }
        if event.phase == .ended || event.momentumPhase == .ended { scrubTarget = nil }
    }
}

struct VideoSurface: NSViewRepresentable {
    @ObservedObject var player: Player

    func makeNSView(context: Context) -> VideoHostView { VideoHostView() }

    func updateNSView(_ view: VideoHostView, context: Context) {
        _ = player.rotation
        _ = player.zoomFill
        view.updateLayer(animated: true)
    }
}
