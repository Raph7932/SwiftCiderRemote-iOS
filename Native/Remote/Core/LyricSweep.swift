import Foundation

// All timing is derived from the playback position. A seek, pause or change
// of speed never has to catch up with an independent animation clock.
struct LyricSweep {
    let progress: Double
    let lift: Double
    let scale: Double
    let glow: Double

    init(time: Double, start: Double, end: Double, reduceMotion: Bool) {
        let duration = end - start
        let t = duration > 0 ? min(1, max(0, (time - start) / duration)) : 0
        if reduceMotion {
            progress = time >= start ? 1 : 0
            lift = 0
            scale = 1
            glow = 0
            return
        }
        // Preserve the timing of rapid syllables. Let held vowels rise and
        // expand, with a slightly longer release than attack.
        progress = t * 0.8 + Self.smooth(t) * 0.2
        let held = Self.smooth((duration - 0.36) / 0.74)
        let accent = Self.smooth(duration / 0.28)
            * Self.smooth(t / 0.40) * Self.smooth((1 - t) / 0.55)
        lift = accent * (0.036 + 0.055 * held)
        scale = 1 + accent * (0.004 + 0.026 * held)
        glow = accent * (0.33 + 0.28 * held)
    }

    private static func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    // Wrapped portions share one highlight front. Measure in the reading
    // direction, then convert to the coordinate system of the current run.
    func mask(bounds: CGRect, total: CGFloat, offset: CGFloat, rtl: Bool) -> (from: CGPoint, to: CGPoint) {
        let half = min(bounds.height * 0.38, max(4, total * 0.24))
        let center = CGFloat(progress) * (total + 2 * half) - half - offset
        let origin = rtl ? bounds.maxX : bounds.minX
        let sign: CGFloat = rtl ? -1 : 1
        return (CGPoint(x: origin + sign * (center - half), y: bounds.midY),
                CGPoint(x: origin + sign * (center + half), y: bounds.midY))
    }
}
