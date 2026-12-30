import Foundation

struct Pairing {
    let origin: URL
    let claim: String
    let remember: Bool

    init?(_ raw: String) {
        // A permanent code has an explicit marker. Trial codes are never stored.
        remember = raw.contains("/#save=")
        let pattern = #"\Ahttps://[a-z0-9][a-z0-9-]{0,62}\.[a-z0-9-]{1,63}\.ts\.net:[1-9][0-9]{0,4}/#(?:save=)?[0-9a-f]{64}\z"#
        guard raw.utf8.count < 240, raw.range(of: pattern, options: .regularExpression) != nil,
              let base = URL(string: String(raw.dropLast(remember ? 71 : 66))),
              let port = base.port, (1024...65535).contains(port) else { return nil }
        origin = base
        claim = String(raw.suffix(64))
    }

    func request(_ path: String, cookie: String? = nil, body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: origin.appendingPathComponent(path),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 18)
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
            request.setValue(path == "claim" ? "application/x-www-form-urlencoded" : "application/json",
                             forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    static func sessionCookie(_ header: String?) -> String? {
        guard let header, let prefix = header.split(separator: ";").first else { return nil }
        let first = String(prefix)
        guard first.range(of: #"\A__Host-sc0=[0-9a-f]{64}\z"#, options: .regularExpression) != nil else { return nil }
        let attributes = header.lowercased().split(separator: ";").dropFirst().map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard ["secure","httponly","path=/","samesite=strict"].allSatisfy(attributes.contains),
              !attributes.contains(where: { $0.hasPrefix("domain=") }) else { return nil }
        return first
    }
}

// Persist the endpoint and the independent device credential, never the QR or RPC grant.
struct SavedPC {
    let endpoint: Pairing
    let token: String

    init?(_ code: Pairing, token: String) {
        guard code.remember, token.utf8.count == 64,
              token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let endpoint = Pairing(code.origin.absoluteString + "/#save=" + String(repeating: "0", count: 64))
        else { return nil }
        self.endpoint = endpoint
        self.token = token
    }

    var data: Data { Data((endpoint.origin.absoluteString + "\n" + token).utf8) }

    init?(data: Data) {
        guard data.count <= 240, let text = String(data: data, encoding: .utf8) else { return nil }
        let parts = text.components(separatedBy: "\n")
        guard parts.count == 2,
              let code = Pairing(parts[0] + "/#save=" + String(repeating: "0", count: 64)) else { return nil }
        self.init(code, token: parts[1])
    }

    func request(_ path: String, body: Data? = nil) -> URLRequest {
        var request = endpoint.request(path, body: body)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }
}

// Six RMS levels, bass first. The presence bit keeps a measured rest distinct
// from an absent or expired frame. No sample data crosses the bridge.
struct BandFrame: Equatable, Sendable {
    let packed: UInt64

    init?(_ line: String) {
        guard line.hasPrefix(": bands "), (19...31).contains(line.utf8.count) else { return nil }
        let fields = line.dropFirst(8).split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 6 else { return nil }
        var value: UInt64 = 1 << 48
        for (index, field) in fields.enumerated() {
            guard (1...3).contains(field.utf8.count),
                  field.utf8.allSatisfy({ (48...57).contains($0) }),
                  let level = UInt8(field) else { return nil }
            value |= UInt64(level) << (8 * index)
        }
        packed = value
    }

    var levels: [Double] {
        (0..<6).map { Double((packed >> (8 * $0)) & 255) / 255.0 }
    }
}

// Read on the UI's animation clock. Meter frames never invalidate the player,
// replace tickets or start API reads.
final class MusicEnvelope {
    private var last: Double?
    private var spectrum: (frame: BandFrame, time: Double)?
    // Older helpers deliver only a short peak history, oldest on the left.
    private var bars = Array(repeating: 0.0, count: 7)

    func acceptBands(_ frame: BandFrame, at time: Double) {
        guard time.isFinite else { return }
        spectrum = (frame, time)
    }

    func bands(at time: Double) -> BandFrame? {
        guard let spectrum, time >= spectrum.time, time - spectrum.time < 0.18 else { return nil }
        return spectrum.frame
    }

    func waveform(at time: Double) -> [Double] {
        if let frame = bands(at: time) { return frame.levels }
        guard fresh(at: time), let last else { return Array(repeating: 0, count: bars.count) }
        let decay = exp(-max(0, time - last - 0.06) / 0.08)
        return bars.map { $0 * decay }
    }

    private var floorLevel = 0.0
    private var peak = 0.0
    private var smooth = 0.0
    private(set) var phase = 0.0

    static func parse(_ line: String) -> UInt8? {
        guard line.hasPrefix(": level "), (9...11).contains(line.utf8.count) else { return nil }
        let digits = line.dropFirst(8)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt8(digits)
    }

    func fresh(at time: Double) -> Bool {
        guard let last else { return false }
        return time >= last && time - last < 0.55
    }

    func reset() {
        spectrum = nil
        resetHistory()
    }

    private func resetHistory() {
        last = nil
        peak = 0
        smooth = 0
        floorLevel = 0
        bars = Array(repeating: 0, count: 7)
    }

    func accept(_ value: UInt8, at time: Double) {
        if !fresh(at: time) { resetHistory() }
        let dt = min(0.1, max(0.001, time - (last ?? (time - 0.033))))
        last = time
        let x = Double(value) / 255
        // Track the local loudness floor so a kick stands out even in a loud mix.
        let rise = max(0, x - floorLevel) / max(0.065, floorLevel)
        floorLevel += (x - floorLevel) * (1 - exp(-dt / 0.42))
        let gate = min(1, x / 0.05)
        let energy = gate * min(1, 0.35 * sqrt(x) + 1.12 * rise)
        bars.removeFirst()
        bars.append(min(1, 0.62 * sqrt(x) + 0.52 * energy))
        peak = max(energy, peak * exp(-dt / 0.15))
        smooth += (peak - smooth) * (1 - exp(-dt / 0.035))
        phase += dt * gate * (0.18 + 0.94 * smooth)
    }

    func strength(at time: Double) -> Double {
        guard fresh(at: time), let last else { return 0 }
        return smooth * exp(-max(0, time - last - 0.05) / 0.10)
    }
}

struct EventHint: Decodable {
    let id: Int
    let online: Bool

    static func parse(_ line: String) -> Self? {
        guard line.hasPrefix("data: "), line.utf8.count < 128 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(line.dropFirst(6).utf8))
    }
}

struct ClockPoint: Decodable {
    let context: String
    let time, ageMS, rate: Double

    static func parse(_ line: String) -> Self? {
        guard line.hasPrefix(": sync "), line.utf8.count <= 220,
              let p = try? JSONDecoder().decode(Self.self, from: Data(line.dropFirst(7).utf8)),
              p.context.utf8.count == 48, (0...86400).contains(p.time),
              (0...350).contains(p.ageMS), p.rate > 0, p.rate <= 4 else { return nil }
        return p
    }
}

// Uptime is local to each device. Exchange elapsed durations, never compare wall clocks.
struct PlaybackClock {
    private var base: Double?
    private var at = 0.0
    private var rate = 0.0
    private var context: String?
    private var correction = 0.0
    private var correctionInterval = 0.4
    private var synced = -Double.infinity
    private(set) var transit = 0.0

    func locked(_ now: Double) -> Bool { now - synced < 3.5 }

    func position(at now: Double, duration: Double?) -> Double? {
        guard let base else { return nil }
        let elapsed = min(10, max(0, now - at))
        let portion = min(1, elapsed / correctionInterval)
        let eased = portion * portion * (3 - 2 * portion)
        let value = base + elapsed * rate + correction * eased
        return min(duration ?? 86400, max(0, value))
    }

    mutating func snapshot(_ state: Snapshot, now: Double, roundTrip: Double,
                           workMS: Double?, sampleMS: Double?, event: Bool, reset: Bool) {
        let speed = state.state == .playing ? (state.rate ?? 1) : 0
        let continuous = !reset && context != nil && context == state.context && speed == rate && speed > 0
        if !continuous { synced = -.infinity }
        if let workMS, (0...18000).contains(workMS) {
            let estimate = min(0.25, max(0, roundTrip - workMS / 1000) / 2)
            transit = transit == 0 ? estimate : min(estimate, transit * 0.8 + estimate * 0.2)
        }
        context = state.context
        guard let t = state.time else { base = nil; rate = 0; return }
        let age = min(2.4, max(0, (sampleMS ?? 0) / 1000)) + transit
        let target = t + speed * age
        if continuous, !event, let projected = position(at: now, duration: nil),
           target < projected, projected - target < 1.35 * speed, now - at < 8 {
            // A repeated coarse reading must not pull the words back between ticks.
            base = projected
            correction = 0
            at = now
            return
        }
        if event && speed > 0 { synced = now }
        align(target, now: now, speed: speed, continuous: continuous)
    }

    mutating func tick(_ point: ClockPoint, now: Double) {
        guard point.context == context, rate > 0, point.rate == rate else { return }
        let target = point.time + rate * (transit + point.ageMS / 1000)
        align(target, now: now, speed: rate, continuous: true)
        synced = now
    }

    private mutating func align(_ target: Double, now: Double, speed: Double, continuous: Bool) {
        let current = position(at: now, duration: nil) ?? target
        let error = target - current
        // Blend late network ticks into the syllable sweep. Even a trailing
        // tick must never reverse the highlight. A seek still lands at once.
        correction = continuous && abs(error) < min(0.26, speed * 0.26) ? error : 0
        correctionInterval = speed > 0 ? max(0.32, 4 * abs(correction) / speed) : 0.4
        base = target - correction
        at = now
        rate = speed
    }

    static func lyricTime(_ time: Double?, offsetMS: Double, rate: Double) -> Double? {
        time.map { $0 + min(1000, max(-1000, offsetMS)) * rate / 1000 }
    }
}

struct StreamDetails {
    let mode: String
    let quality: String

    init(flavor: String?, route: String?) {
        switch flavor {
        case "bin_256", "bin_64":
            mode = "Binaural"
            quality = flavor == "bin_256" ? "AAC · 256 kbps" : "AAC · 64 kbps"
        case "atmos":
            switch route {
            case "passthrough": mode = "Passthrough"
            case "standard": mode = "Standard"
            default: mode = "Multichannel"
            }
            // Cider reports no numeric bitrate for this stream.
            quality = "Dolby Atmos"
        case "256", "64":
            mode = "Stereo"
            quality = flavor == "256" ? "AAC · 256 kbps" : "AAC · 64 kbps"
        default:
            mode = "Unknown"
            quality = "Unavailable"
        }
    }

    static func output(_ values: [String: String]) -> String? {
        var parts = [String]()
        if let raw = values["sampleRate"], let hz = Int(raw), (8000...768000).contains(hz) {
            parts.append("\((Double(hz) / 1000).formatted()) kHz")
        }
        if let raw = values["channels"], let count = Int(raw), (1...32).contains(count) {
            parts.append("\(count) ch")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct Snapshot: Decodable {
    enum State: String, Decodable { case playing, paused, stopped }
    let state: State
    let title, artist, album: String
    let time, duration, volume, rate: Double?
    let shuffle, autoplay: Bool?
    let `repeat`: String?
    let tickets: [String:String]
    let revision, context: String?
    let moveBlocked: Bool
    var assets: Assets?
    var queueVersion: String?
    var queuePending: Bool?
    var currentCover: String?
    var favourite: Bool?
    var dolbyAtmos: Bool?
    var atmosAvailable: Bool?
    var audioFlavor: String?
    var lyricsPending: Bool?

    var atmosLabel: String? {
        guard state != .stopped else { return nil }
        if dolbyAtmos == true { return "Dolby Atmos" }
        return atmosAvailable == true ? "Dolby Atmos available" : nil
    }

    var qualityLabel: String? {
        guard state != .stopped else { return nil }
        if let atmosLabel { return atmosLabel }
        guard audioFlavor == "256" || audioFlavor == "64" else { return nil }
        return StreamDetails(flavor: audioFlavor, route: nil).quality
    }

    var desktopSongID: String?
    var motionURL: String?
    var motionSquareURL: String?

    var squareCover: URL? {
        motionSquareURL.flatMap { ArtworkPlaylist.url($0) }
    }

    var animatedCover: URL? {
        motionURL.flatMap { ArtworkPlaylist.url($0) }
    }

    func transferAction(_ song: SongTransfer) -> String? {
        guard context != nil else { return nil }
        if desktopSongID != song.id {
            guard tickets["continueNext"] != nil, queueVersion != nil,
                  queuePending != true, state == .paused || state == .playing else { return nil }
            return "continueNext"
        }
        return accepts(song) ? "handoff" : nil
    }

    func accepts(_ song: SongTransfer) -> Bool {
        guard state == .paused, desktopSongID == song.id, let duration, time != nil,
              tickets["handoff"] != nil, context != nil else { return false }
        return Double(song.ms) / 1000 + 1 < duration
    }

    // A queue hint for the transition only. It cannot change the confirmed player or issue commands.
    func preview(for action: String, value: Command.Value?) -> QueuePage.Row? {
        guard context != nil, queuePending != true, let page = assets?.queue else { return nil }
        let index: Int
        switch action {
        case "next" where shuffle == false && page.position < Int.max: index = page.position + 1
        case "previous" where shuffle == false && page.position > 0: index = page.position - 1
        case "jump":
            guard case let .number(target)? = value else { return nil }
            index = target
        default: return nil
        }
        return page.items.first { $0.index == index && $0.selectable && !$0.title.isEmpty }
    }

    mutating func merge(_ old: Self?) {
        if assets == nil, let revision, let context, revision == old?.revision, context == old?.context {
            assets = old?.assets
        }
    }

    func position(after delta: Double) -> Double? {
        guard let time else { return nil }
        let advance = state == .playing ? min(10, max(delta, 0)) * (rate ?? 1) : 0
        return max(0, min(duration ?? 86400, time + advance))
    }

    func permits(_ action: String, from before: Self) -> Bool {
        guard context != nil, context == before.context, state == before.state,
              before.tickets[action] != nil, tickets[action] != nil else { return false }
        switch action {
        case "startSelection", "shuffleSelection":
            return queueVersion == before.queueVersion
        case "jump", "move", "libraryNext", "libraryLast", "playlistNext", "playlistLast", "collectionNext", "collectionLast":
            guard assets?.queue != nil, before.assets?.queue != nil, queuePending != true,
                  before.queuePending != true else { return false }
            if let queueVersion { return queueVersion == before.queueVersion }
            return revision != nil && revision == before.revision
        case "continueNext":
            return queueVersion != nil && queueVersion == before.queueVersion &&
                desktopSongID == before.desktopSongID && (state == .playing || time == before.time)
        case "handoff":
            return state == .paused && desktopSongID != nil && desktopSongID == before.desktopSongID &&
                time == before.time && queueVersion == before.queueVersion
        case "seek": return duration == before.duration
        case "volume": return volume == before.volume
        case "rate": return rate == before.rate
        case "repeat": return self.repeat == before.repeat
        case "shuffle": return shuffle == before.shuffle
        case "favourite": return favourite != nil && favourite == before.favourite &&
            desktopSongID != nil && desktopSongID == before.desktopSongID
        case "autoplay": return autoplay == before.autoplay
        case "play", "pause", "next", "previous": return true
        default: return false
        }
    }
}

struct Assets: Decodable {
    let queue: QueuePage?
    let lyrics: Lyrics?
    let artwork: String?

    var imageData: Data? { Self.decodeImage(artwork) }

    static func decodeImage(_ artwork: String?) -> Data? {
        guard let artwork, let split = artwork.firstIndex(of: ","),
              ["data:image/jpeg;base64","data:image/png;base64","data:image/webp;base64"]
                .contains(String(artwork[..<split])),
              artwork.utf8.count < 801000 else { return nil }
        return Data(base64Encoded: String(artwork[artwork.index(after: split)...]))
    }
}

struct QueuePage: Decodable {
    struct Row: Decodable, Identifiable {
        let index: Int
        let title, artist: String
        let selectable: Bool
        var cover: String?
        var id: Int { index }
    }
    let offset, position: Int
    let total: Int?
    let mode: String
    let items: [Row]

    func canMove(_ from: Int, to: Int, in state: Snapshot) -> Bool {
        guard mode == "off", !state.moveBlocked, state.tickets["move"] != nil,
              min(from, to) > position, abs(from - to) == 1 else { return false }
        return [from, to].allSatisfy { i in items.contains { $0.index == i && $0.selectable } }
    }
}

struct Lyrics: Decodable {
    struct Word: Decodable {
        let start, end: Double
        let index, until: Int

        // JavaScript indices count UTF-16 code units. Never split a grapheme.
        func range(in text: String) -> Range<String.Index>? {
            guard index >= 0, until > index, until <= text.utf16.count,
                  let range = Range(NSRange(location: index, length: until - index), in: text),
                  range.lowerBound.samePosition(in: text) != nil,
                  range.upperBound.samePosition(in: text) != nil else { return nil }
            return range
        }
    }
    struct Line: Decodable {
        let text: String
        let start, end: Double?
        let spans: [(word: Word, range: Range<String.Index>)]

        private enum CodingKeys: CodingKey { case text, start, words }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(text: values.decode(String.self, forKey: .text),
                          start: values.decodeIfPresent(Double.self, forKey: .start),
                          words: values.decodeIfPresent([Word].self, forKey: .words))
        }

        init(text: String, start: Double?, words: [Word]?) {
            self.text = text
            // Simultaneous vocals can share timestamps. Resolve each word by
            // its own text offsets once, independently of the playback clock.
            var next = text.startIndex
            spans = (words ?? []).sorted { $0.index < $1.index }.compactMap { word in
                guard word.end > word.start, let range = word.range(in: text),
                      range.lowerBound >= next else { return nil }
                next = range.upperBound
                return (word, range)
            }
            let first = spans.lazy.map { $0.word.start }.min()
            self.start = [start, first].compactMap { $0 }.min()
            end = spans.lazy.map { $0.word.end }.max()
        }

        func seekTarget(duration: Double?) -> Double? {
            guard let target = start,
                  let duration, target.isFinite, target >= 0, target < duration, target < 86400 else { return nil }
            return target
        }

        func highlight(at time: Double) -> Range<String.Index>? {
            spans.first { $0.word.start <= time && time < $0.word.end }?.range
        }
    }
    let timed: Bool
    let wordLines, spanLines: Int
    let lines: [Line]
    private let changes: [(time: Double, rows: IndexSet)]
    private enum CodingKeys: CodingKey { case timed, wordLines, spanLines, lines }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(timed: values.decode(Bool.self, forKey: .timed),
                      wordLines: values.decode(Int.self, forKey: .wordLines),
                      spanLines: values.decode(Int.self, forKey: .spanLines),
                      lines: values.decode([Line].self, forKey: .lines))
    }

    init(timed: Bool, wordLines: Int, spanLines: Int, lines: [Line]) {
        self.timed = timed
        self.wordLines = wordLines
        self.spanLines = spanLines
        self.lines = lines
        self.changes = timed ? Self.boundaries(lines) : []
    }

    // Both the scroll lead and word clock query the active voices. Compute
    // changes once, including simultaneous starts and out-of-order backing parts.
    private static func boundaries(_ lines: [Line]) -> [(Double, IndexSet)] {
        var events = [(time: Double, row: Int, isStart: Bool)]()
        for (i, line) in lines.enumerated() {
            guard let start = line.start else { continue }
            events.append((start, i, true))
            if let end = line.end { events.append((end, i, false)) }
        }
        events.sort { $0.time < $1.time }
        var result = [(Double, IndexSet)]()
        var active = IndexSet()
        var lastStarted = -1
        var lastFinished: Int?
        var i = 0
        while i < events.count {
            let time = events[i].time
            var finished: Int?
            repeat {
                let event = events[i]
                if event.isStart {
                    lastStarted = max(lastStarted, event.row)
                    if lines[event.row].end != nil { active.insert(event.row) }
                } else {
                    active.remove(event.row)
                    finished = min(finished ?? event.row, event.row)
                }
                i += 1
            } while i < events.count && events[i].time == time
            lastFinished = finished ?? lastFinished
            var selected = active
            if lastStarted >= 0, lines[lastStarted].end == nil { selected.insert(lastStarted) }
            if selected.isEmpty, let lastFinished { selected.insert(lastFinished) }
            if result.last?.1 != selected { result.append((time, selected)) }
        }
        return result
    }

    var label: String {
        if wordLines > 0 { return "Word timing" }
        if spanLines > 0 { return "Timed spans" }
        return timed ? "Line timing" : "Plain text"
    }

    // Keep each voice selected through its last word, including pauses
    // between words. The first selected row anchors scrolling.
    func activeLines(at time: Double?) -> IndexSet {
        guard let time else { return [] }
        var low = 0, high = changes.count
        while low < high {
            let mid = (low + high) / 2
            if changes[mid].time <= time { low = mid + 1 }
            else { high = mid }
        }
        return low == 0 ? [] : changes[low - 1].rows
    }

    func current(at time: Double?) -> Int? {
        activeLines(at: time).first
    }
}

struct Command: Encodable {
    enum Value: Encodable {
        case number(Int)
        case seconds(Double)
        case handoff(SongTransfer)
        case library(String)
        case move(Int, Int)

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .library(let handle): try container.encode(handle)
            case .handoff(let song): try container.encode(song)
            case .seconds(let seconds): try container.encode(seconds)
            case .number(let n): try container.encode(n)
            case .move(let from, let to): try container.encode(["from": from, "to": to])
            }
        }
    }
    let action, ticket: String
    let value: Value?
}

struct Reply: Decodable {
    let result: String
    var message: String? {
        switch result {
        case "confirmed": return nil
        case "checkFavourite": return "Couldn’t confirm the favourite change. Check Cider before trying again."
        case "playlistAddedNext": return "Playlist added to Play Next"
        case "playlistAddedLast": return "Playlist added to the end of the queue"
        case "playlistUnavailable": return "Couldn’t read this playlist. Refresh Playlists before trying again."
        case "checkPlaylist": return "Couldn’t verify the entire playlist. Check Cider’s queue before adding again."
        case "started": return nil
        case "checkSelection": return "Cider couldn’t confirm the selection. Check Now Playing."
        case "unavailable": return "This selection isn’t available. Refresh or try a different recording."
        case "collectionGrew": return "Cider’s queue grew. Check Queue for the new tracks."
        case "addedNext": return "Added to Play Next"
        case "addedLast": return "Added to the end of the queue"
        case "expired": return "Library selection expired. Refresh the list and try again."
        case "checkQueue": return "Couldn’t verify the new position. Check Queue before adding again."
        case "observed": return "Order held for five seconds. Check Cider."
        case "stale": return "Playback changed. Check the latest state before trying again."
        default: return "Result uncertain. Check Cider before trying again."
        }
    }
}

// A full-width film above the deck on a phone, or full height beside it
// in landscape. The final portion dissolves into the artwork mesh.
struct CoverBounds {
    let width, height: CGFloat

    init(width w: CGFloat, height h: CGFloat, wide: Bool) {
        width = wide ? w * 0.65 : w
        height = wide ? h : min(h, max(w * 4 / 3, h * 0.70))
    }
}
