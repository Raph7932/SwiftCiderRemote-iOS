import Foundation

// Only transports that can be represented on the system player. Resolve the
// event against the displayed track, then use the new PC read's ticket.
enum SystemTransport: Sendable {
    case play, pause, toggle, next, previous, seek(Double), volume(Int)

    var isVolume: Bool {
        if case .volume = self { return true }
        return false
    }

    func command(shown: Snapshot, fresh: Snapshot) -> Command? {
        let action: String
        var value: Command.Value?
        switch self {
        case .play: action = "play"
        case .pause: action = "pause"
        case .toggle: action = shown.state == .playing ? "pause" : "play"
        case .next: action = "next"
        case .previous: action = "previous"
        case .volume(let percent):
            guard let target = VolumeSteps.target(from: fresh.volume, percent: percent) else { return nil }
            action = "volume"
            value = .number(target)
        case .seek(let seconds):
            guard let duration = fresh.duration, seconds.isFinite, seconds >= 0,
                  seconds < duration else { return nil }
            action = "seek"
            value = .seconds(seconds)
        }
        guard shown.state != .stopped, fresh.permits(action, from: shown),
              let ticket = fresh.tickets[action] else { return nil }
        return Command(action: action, ticket: ticket, value: value)
    }
}

#if PRIVATE_PLAYER || SWIFT_PACKAGE
enum PrivatePlayerAudio {
    // Two seconds of 16-bit mono PCM. This file is built in memory.
    static func silence() -> Data {
        let rate: UInt32 = 16000
        let size = rate * 2 * 2
        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        append(36 + size)
        wav.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(rate)
        append(rate * 2)
        append(UInt16(2))
        append(UInt16(16))
        wav.append(Data("data".utf8))
        append(size)
        wav.append(Data(repeating: 0, count: Int(size)))
        return wav
    }
}
#endif

#if PRIVATE_PLAYER || SWIFT_PACKAGE
enum LockScreenStartup {
    static let key = "automaticLockScreenControls"

    static func automatic(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    enum Decision { case wait, otherAudio, start }

    static func decide(automatic: Bool, foreground: Bool, paired: Bool, busy: Bool,
                       otherAudio: Bool, song: Snapshot?) -> Decision {
        guard automatic, foreground, paired, !busy, let song, song.context != nil,
              song.state != .stopped else { return .wait }
        return otherAudio ? .otherAudio : .start
    }
}
#endif
