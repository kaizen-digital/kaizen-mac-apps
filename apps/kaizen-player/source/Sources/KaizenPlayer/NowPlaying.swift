import AVKit
import AppKit
import MediaPlayer

/// Media keys, Control Center "Now Playing" and AirPods controls.
final class NowPlaying {
    static let shared = NowPlaying()
    private var wired = false

    private func wire(_ p: Player) {
        guard !wired else { return }
        wired = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { _ in p.play(); return .success }
        c.pauseCommand.addTarget { _ in p.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { _ in p.togglePlay(); return .success }
        c.nextTrackCommand.addTarget { _ in p.next(); return .success }
        c.previousTrackCommand.addTarget { _ in p.previous(); return .success }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.addTarget { _ in p.seek(by: 10); return .success }
        c.skipBackwardCommand.addTarget { _ in p.seek(by: -10); return .success }
        c.changePlaybackPositionCommand.addTarget { e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            p.seek(to: e.positionTime)
            return .success
        }
    }

    func update(_ p: Player) {
        wire(p)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: p.title,
            MPMediaItemPropertyPlaybackDuration: p.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: p.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: p.isPlaying ? Double(p.rate) : 0,
            MPNowPlayingInfoPropertyMediaType: p.hasVideo ? MPNowPlayingInfoMediaType.video.rawValue
                : MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let a = p.artist { info[MPMediaItemPropertyArtist] = a }
        if let a = p.album { info[MPMediaItemPropertyAlbumTitle] = a }
        if let cover = p.cover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = p.isPlaying ? .playing : .paused
    }

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}

/// Picture in Picture straight from the sample-buffer layer.
final class PiP: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    static let shared = PiP()
    private var controller: AVPictureInPictureController?
    private var player: Player { Player.shared }

    func toggle() {
        if controller == nil {
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: player.displayLayer,
                                                                    playbackDelegate: self)
            controller = AVPictureInPictureController(contentSource: source)
            controller?.delegate = self
        }
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.invalidatePlaybackState()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if controller.isPictureInPicturePossible {
                    controller.startPictureInPicture()
                } else {
                    self.player.showOSD("Picture in Picture isn't available right now")
                }
            }
        }
    }

    func refresh() { controller?.invalidatePlaybackState() }

    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {
        playing ? player.play() : player.pause()
        c.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        let d = player.duration > 0 ? player.duration : .infinity
        return CMTimeRange(start: .zero, duration: d.isFinite ? CMTime(seconds: d, preferredTimescale: 600) : .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { !player.isPlaying }

    func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        player.seek(by: CMTimeGetSeconds(skipInterval))
        completionHandler()
    }
}
