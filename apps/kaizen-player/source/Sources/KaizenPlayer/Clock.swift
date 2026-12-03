import Combine
import CoreGraphics
import Foundation

/// Fast-changing playback state lives here so only the seek bar and time labels redraw 10x a second.
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var level: Float = 0
}

/// Subtitle cue (text or bitmap). `end < 0` means "until the next cue".
struct Cue {
    let start: Double
    var end: Double
    let text: String
    let image: CGImage?
    let rect: CGRect      // bitmap position on the subtitle canvas
    let canvas: CGSize
}

final class CueTrack {
    private(set) var cues: [Cue] = []
    private var seen = Set<String>()

    func insert(_ cue: Cue) {
        let key = "\(Int(cue.start * 1000))|\(cue.text)|\(cue.image == nil ? 0 : Int(cue.rect.minY))"
        guard !seen.contains(key) else { return }
        seen.insert(key)
        let i = cues.firstIndex { $0.start > cue.start } ?? cues.count
        if i > 0, cues[i - 1].end < 0 { cues[i - 1].end = cue.start }
        var c = cue
        if i < cues.count, c.end < 0 { c.end = cues[i].start }
        cues.insert(c, at: i)
    }

    func clear() {
        cues.removeAll()
        seen.removeAll()
    }

    func active(at t: Double) -> Cue? {
        // binary search for the last cue starting at or before t
        var lo = 0, hi = cues.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        var i = found
        while i >= 0 && i > found - 4 {
            let c = cues[i]
            let end = c.end < 0 ? c.start + 8 : c.end
            if t >= c.start && t < end && (!c.text.isEmpty || c.image != nil) { return c }
            i -= 1
        }
        return nil
    }
}
