import Foundation

// AVAudioSession reports output levels, not the source of a change.
// Never sync a baseline. Keep the newest level while a write is in flight.
struct VolumeSteps {
    enum Mode: String, CaseIterable { case off, test, match }
    struct Change: Equatable {
        let percent: Int
        let time: TimeInterval
    }
    enum Result: Equatable { case ignored, reset, up, down }

    private var last: Float
    private var readyAt: TimeInterval
    private var lastEvent: TimeInterval
    private(set) var pending: Change?

    init(level: Float, now: TimeInterval) {
        last = level
        readyAt = now + 0.8
        lastEvent = now
    }

    static func percent(_ value: Float) -> Int? {
        guard (0...1).contains(value) else { return nil }
        return Int((value * 100).rounded())
    }

    mutating func observe(old: Float, new: Float, at time: TimeInterval) -> Result {
        guard time >= lastEvent else { return .ignored }
        if new == last && Self.percent(new) != nil { return .ignored }
        lastEvent = time
        let baseline = last
        last = new
        guard Self.percent(old) != nil, let target = Self.percent(new) else {
            pending = nil
            readyAt = time + 0.8
            return .reset
        }
        guard time >= readyAt, old != new, new != baseline else { return .ignored }
        pending = Change(percent: target, time: time)
        return new > baseline ? .up : .down
    }

    mutating func take() -> Change? {
        defer { pending = nil }
        return pending
    }

    func current(_ change: Change, level: Float, now: TimeInterval) -> Bool {
        let age = now - change.time
        return age >= 0 && age < 1.2 && lastEvent == change.time &&
               Self.percent(level) == change.percent
    }

    static func target(from level: Double?, percent: Int) -> Int? {
        guard let level, (0...1).contains(level), (0...100).contains(percent),
              abs(level - Double(percent) / 100) > 0.00001 else { return nil }
        return percent
    }
}
