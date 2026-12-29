import Foundation

// In-memory observations only. A queue occurrence ID and a library persistent
// ID are not catalogue IDs. Never derive a playback time from the wall clock.
struct MusicObservation: Equatable {
    let catalogue: String?
    let duration: Double?
    let position: Double?
    let row: Int?

    init(storeID: String?, duration: Double?, position: Double?, index: Int?) {
        if let storeID, (1...20).contains(storeID.utf8.count), storeID.first != "0",
           storeID.utf8.allSatisfy({ (48...57).contains($0) }) {
            catalogue = storeID
        } else { catalogue = nil }
        let length = duration.flatMap { $0.isFinite && $0 > 0 && $0 <= 86400 ? $0 : nil }
        self.duration = length
        if let position, position.isFinite, (0...(length ?? 86400)).contains(position) {
            self.position = position
        } else { self.position = nil }
        if let index, index >= 0, index < Int.max, index != NSNotFound {
            row = index + 1
        } else { row = nil }
    }

    struct ClockCheck {
        private var first: (key: String, time: Double, sampled: Double)?
        mutating func read(key: String?, position: Double?, now: Double) -> String {
            guard let key, let position else {
                first = nil
                return "Unavailable"
            }
            guard let start = first, start.key == key, now >= start.sampled else {
                first = (key, position, now)
                return "Checking…"
            }
            let elapsed = now - start.sampled
            let delta = position - start.time
            if delta < -0.25 || delta > elapsed + 2 {
                first = (key, position, now)
                return "Position changed"
            }
            if elapsed < 2 { return "Checking…" }
            if elapsed >= 4 { first = (key, position, now) }
            return delta > 0.25 ? "Advancing" : "Still"
        }
    }
}

struct SongTransfer: Encodable, Equatable {
    let id: String
    let ms: Int

    init?(_ reading: MusicObservation) {
        guard let id = reading.catalogue, let seconds = reading.position,
              let duration = reading.duration, seconds + 1 < duration else { return nil }
        self.id = id
        ms = Int((seconds * 1000).rounded(.down))
    }

    func settled(after previous: SongTransfer) -> Bool {
        id == previous.id && abs(ms - previous.ms) <= 80
    }

    func matches(_ reading: MusicObservation, row: Int?) -> Bool {
        guard let fresh = SongTransfer(reading), row == reading.row else { return false }
        return id == fresh.id && abs(fresh.ms - ms) <= 4500
    }
}
