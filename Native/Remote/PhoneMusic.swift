import SwiftUI
import MediaPlayer
import MusicKit
import MachO

// Device observations stay local. Only an explicit transfer exports an ID and position.
@MainActor @Observable
final class PhoneMusic {
    enum Access {
        case ready, checking, allowed, denied, restricted, missingDescription
    }
    private(set) var access = Access.ready
    private(set) var title: String?
    private(set) var artist: String?
    private(set) var cover: CoverArt?
    private(set) var song: MusicObservation?
    private(set) var frozen: SongTransfer?
    private(set) var state = "Checking…"
    private(set) var shuffle = "—"
    private(set) var repeatMode = "—"
    private(set) var motion = "Checking…"
    private(set) var comparison: Comparison?
    private var lastKey: String?
    private var check = MusicObservation.ClockCheck()
    private var wantsComparison = false

    struct Comparison {
        let entry: String?
        let idStatus: String
        let position: Double?
    }

    // In a container Bundle.main may refer to the guest. Inspect the running
    // executable's app manifest as well, without retaining its path or identity.
    private static func declared() -> Bool {
        let key = "NSAppleMusicUsageDescription"
        func present(_ value: Any?) -> Bool {
            guard let text = value as? String else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard present(Bundle.main.object(forInfoDictionaryKey: key)),
              let path = _dyld_get_image_name(0) else { return false }
        let directory = URL(fileURLWithPath: String(cString: path)).deletingLastPathComponent()
        guard directory.pathExtension == "app",
              let bytes = try? Data(contentsOf: directory.appendingPathComponent("Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
        else { return false }
        return present(info[key])
    }

    static func watchLibrary(_ remote: Remote) async {
        // Never prompt on launch or send the phone's library to the helper.
        guard declared(), MPMediaLibrary.authorizationStatus() == .authorized else { return }
        let library = MPMediaLibrary.default()
        let changes = NotificationCenter.default.notifications(named: .MPMediaLibraryDidChange)
        library.beginGeneratingLibraryChangeNotifications()
        defer { library.endGeneratingLibraryChangeNotifications() }
        for await _ in changes {
            guard !Task.isCancelled else { return }
            remote.libraryChanged()
        }
    }

    static func authorizedSong() async -> String? {
        let local = PhoneMusic()
        await local.begin(prompt: false)
        guard local.access == .allowed, !Task.isCancelled else { return nil }
        local.sample()
        return local.transfer?.id
    }

    func begin(prompt: Bool = true) async {
        guard access != .checking else { return }
        guard Self.declared() else { access = .missingDescription; return }
        access = .checking
        var status = MPMediaLibrary.authorizationStatus()
        if prompt && status == .notDetermined { status = await MPMediaLibrary.requestAuthorization() }
        guard !Task.isCancelled else { access = .ready; return }
        apply(status)
    }

    private func apply(_ status: MPMediaLibraryAuthorizationStatus) {
        switch status {
        case .authorized: access = .allowed
        case .restricted: access = .restricted
        case .notDetermined: access = .ready
        default: access = .denied
        }
    }

    func clear() {
        title = nil
        artist = nil
        cover = nil
        song = nil
        frozen = nil
        comparison = nil
        state = "Checking…"
        shuffle = "—"
        repeatMode = "—"
        lastKey = nil
        check = .init()
        motion = "Checking…"
    }

    func compare() {
        wantsComparison = true
        sample()
    }

    func sample() {
        guard access == .allowed else { return }
        apply(MPMediaLibrary.authorizationStatus())
        guard access == .allowed else { clear(); return }

        let player = MPMusicPlayerController.systemMusicPlayer
        switch player.playbackState {
        case .playing: state = "Playing"
        case .paused: state = "Paused"
        case .stopped: state = "Stopped"
        case .interrupted: state = "Interrupted"
        case .seekingForward, .seekingBackward: state = "Seeking"
        @unknown default: state = "Unknown"
        }
        switch player.shuffleMode {
        case .off: shuffle = "Off"
        case .songs: shuffle = "Songs"
        case .albums: shuffle = "Albums"
        default: shuffle = "Unknown"
        }
        switch player.repeatMode {
        case .none: repeatMode = "Off"
        case .one: repeatMode = "One"
        case .all: repeatMode = "All"
        default: repeatMode = "Unknown"
        }

        let item = player.nowPlayingItem
        let reading = item.map {
            MusicObservation(storeID: $0.playbackStoreID, duration: $0.playbackDuration,
                             position: player.currentPlaybackTime, index: player.indexOfNowPlayingItem)
        }
        song = reading
        title = item?.title
        artist = item?.artist
        let key = item.map { "\($0.persistentID)|\($0.playbackStoreID)|\($0.title ?? "")|\($0.artist ?? "")" }
        if lastKey != key {
            cover = nil
            lastKey = key
        }
        if cover == nil, let art = item?.artwork?.image(at: CGSize(width: 256, height: 256)),
           let data = art.pngData() {
            cover = CoverArt.decode(data)
        }
        motion = check.read(key: key.map { $0 + state }, position: reading?.position,
                            now: ProcessInfo.processInfo.systemUptime)
        if wantsComparison { readMusicKit() }
    }

    var transfer: SongTransfer? {
        guard access == .allowed, state == "Paused" || state == "Playing", let song else { return nil }
        return SongTransfer(song)
    }

    // Called only after a user tap and a fresh PC check. Never send the
    // ticking estimate displayed before the pause or resume on a timeout.
    func freeze(_ expected: SongTransfer, row: Int?) async -> SongTransfer? {
        sample()
        guard !Task.isCancelled, UIApplication.shared.applicationState == .active, let first = song, transfer != nil,
              expected.matches(first, row: row) else { return nil }
        if state == "Playing" {
            MPMusicPlayerController.systemMusicPlayer.pause()
            for _ in 0..<15 {
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return nil }
                sample()
                guard let current = song, expected.matches(current, row: row) else { return nil }
                if state == "Paused" { break }
            }
        }
        guard state == "Paused", var previous = transfer else { return nil }
        // Apple Music may publish Paused before its final playback time.
        for _ in 0..<5 {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
            guard UIApplication.shared.applicationState == .active, !Task.isCancelled else { return nil }
            sample()
            guard state == "Paused", let latest = song, expected.matches(latest, row: row),
                  let point = transfer else { return nil }
            if point.settled(after: previous) {
                frozen = point
                return point
            }
            previous = point
        }
        return nil
    }

    private func readMusicKit() {
        guard MusicAuthorization.currentStatus == .authorized else {
            comparison = Comparison(entry: nil, idStatus: "Access unavailable", position: nil)
            return
        }
        let player = SystemMusicPlayer.shared
        let entry = player.queue.currentEntry
        var idStatus = "No song ID"
        var duration: Double?
        if case let .song(track)? = entry?.item {
            duration = track.duration
            let candidate = MusicObservation(storeID: track.id.rawValue, duration: nil, position: nil, index: nil)
            if let id = candidate.catalogue {
                if let current = song?.catalogue {
                    idStatus = current == id ? "Matches store ID" : "Different ID"
                } else { idStatus = "Numeric ID only" }
            } else { idStatus = "Non-catalogue ID" }
        }
        let time = MusicObservation(storeID: nil, duration: duration,
                                    position: entry == nil ? nil : player.playbackTime, index: nil)
        comparison = Comparison(entry: entry?.title, idStatus: idStatus, position: time.position)
    }
}

struct PhoneHandoffError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

extension PhoneMusic {
    struct Destination: Equatable {
        let key: String
        let row: Int?
        let playing: Bool
    }

    var destination: Destination? {
        guard access == .allowed, let lastKey, let song,
              state == "Paused" || state == "Playing" || state == "Stopped" else { return nil }
        return Destination(key: lastKey, row: song.row, playing: state == "Playing")
    }

    // The system Music queue is opaque. Never replace it, replay an insert,
    // or seek by title, position in the queue, or a library persistent ID.
    func receive(_ point: SongTransfer, from original: Destination, valid: () -> Bool) async throws {
        let player = MPMusicPlayerController.systemMusicPlayer
        let changed = PhoneHandoffError("Apple Music changed. Check both players before continuing.")
        let uncertain = PhoneHandoffError("Couldn’t confirm the inserted song. Check Apple Music’s Up Next before trying again.")
        let interrupted = PhoneHandoffError("Handoff interrupted. Check Apple Music and Cider before trying again.")
        func wait(_ ms: Int = 150) async throws {
            try await Task.sleep(for: .milliseconds(ms))
            guard valid() else { throw interrupted }
            sample()
            guard access == .allowed else { throw interrupted }
        }

        sample()
        guard valid(), destination == original else { throw changed }
        let stopped = Destination(key: original.key, row: original.row, playing: false)
        if original.playing {
            player.pause()
            for _ in 0..<12 {
                try await wait(100)
                if destination == stopped { break }
                guard destination == original else { throw changed }
            }
        }
        guard destination == stopped else { throw changed }

        if song?.catalogue != point.id {
            let descriptor = MPMusicPlayerStoreQueueDescriptor(storeIDs: [point.id])
            descriptor.startItemID = point.id
            descriptor.setStartTime(point.seconds, forItemWithStoreID: point.id)
            player.prepend(descriptor)
            // MediaPlayer offers no completion callback for Play Next. Allow
            // the store lookup to settle, then advance at most one item.
            try await wait(950)
            if song?.catalogue != point.id {
                guard destination == stopped else { throw uncertain }
                player.skipToNextItem()
            }
            for _ in 0..<50 {
                try await wait()
                if let song, point.canSeek(song) { break }
                if let song, song.catalogue != point.id, lastKey != original.key { throw uncertain }
            }
        }
        guard let target = song, point.canSeek(target), let key = lastKey,
              destination != nil else { throw uncertain }

        let positionError = PhoneHandoffError("Couldn’t confirm playback at \(clock(point.seconds)). Check the song and time in Apple Music.")
        let uptime = { ProcessInfo.processInfo.systemUptime }
        var started = uptime()
        if !point.playingNearTarget(target, elapsed: 0) { player.currentPlaybackTime = point.seconds }
        if state != "Playing" { player.play() }

        // Music sometimes resets a seek while buffering. Correct once after
        // playback starts, and require two matching readings on the same item.
        var corrected = false
        var first: Double?
        for _ in 0..<64 {
            try await wait()
            guard let song, lastKey == key, song.row == target.row,
                  point.canSeek(song) else { throw changed }
            let now = uptime()
            guard state == "Playing" else { first = nil; continue }
            if point.playingNearTarget(song, elapsed: now - started) {
                if let first, now - first >= 0.45 { return }
                if first == nil { first = now }
            } else {
                first = nil
                if !corrected, now - started > 0.6, song.position != nil {
                    player.currentPlaybackTime = point.seconds
                    corrected = true
                    started = now
                }
            }
        }
        throw positionError
    }
}
