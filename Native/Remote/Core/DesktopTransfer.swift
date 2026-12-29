import Foundation

// Only a confirmed, paused PC reading can become the phone's start time.
// Never transfer the interpolated value used to draw the progress slider.
struct DesktopTransfer: Equatable {
    let context: String
    let song: SongTransfer
    let duration: Double
    let row: Int?
    let playing: Bool

    init?(_ item: Snapshot) {
        guard let context = item.context, !context.isEmpty,
              item.state == .playing || item.state == .paused,
              item.state != .playing || item.tickets["pause"] != nil,
              let duration = item.duration,
              let song = SongTransfer(MusicObservation(storeID: item.desktopSongID, duration: duration,
                                                       position: item.time, index: nil)) else { return nil }
        self.context = context
        self.song = song
        self.duration = duration
        row = item.assets?.queue?.position
        playing = item.state == .playing
    }

    func sameRecording(as other: Self) -> Bool {
        context == other.context && song.id == other.song.id && duration == other.duration &&
            (row == nil || other.row == nil || row == other.row)
    }

    func canStart(from shown: Self) -> Bool {
        sameRecording(as: shown) && playing == shown.playing &&
            (playing || song.settled(after: shown.song))
    }

    func pausedPosition(after previous: Self) -> SongTransfer? {
        guard !playing, !previous.playing, sameRecording(as: previous),
              song.settled(after: previous.song) else { return nil }
        return song
    }
}

extension SongTransfer {
    var seconds: Double { Double(ms) / 1000 }

    func canSeek(_ observation: MusicObservation) -> Bool {
        guard let duration = observation.duration else { return false }
        return observation.catalogue == id && seconds + 1 < duration
    }

    func playingNearTarget(_ observation: MusicObservation, elapsed: Double) -> Bool {
        guard canSeek(observation), let time = observation.position,
              elapsed.isFinite, elapsed >= 0 else { return false }
        return time >= seconds - 0.55 && time <= seconds + elapsed + 0.8
    }
}
