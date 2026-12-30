#if PRIVATE_PLAYER || SWIFT_PACKAGE
// Owned by a single audio render thread. Only the scalar Cider peak and
// its delivery sequence cross into the renderer. The carrier is local noise.
struct PeakSignal {
    private var lastSequence: UInt64 = 0
    private var age = 1.0
    private var average: Float = 0
    private var target: Float = 0
    private var gain: Float = 0
    private var seed: UInt32 = 42

    mutating func render(into samples: UnsafeMutableBufferPointer<Float>,
                         sampleRate: Double, level: UInt8, sequence: UInt64) {
        guard sampleRate.isFinite, (1...1_000_000).contains(sampleRate) else {
            self = PeakSignal()
            for i in samples.indices { samples[i] = 0 }
            return
        }
        let input = sequence == 0 ? 0 : Float(level) / 255
        if sequence != lastSequence {
            // Emphasise rises above the recent level, even in loud mixes.
            let rise = max(0, input - average) / max(0.05, average * 0.25)
            target = input.squareRoot() * (0.065 + 0.135 * min(1, rise))
            if age >= 0.26 { average = input }
            lastSequence = sequence
            age = 0
        }
        if input == 0 { target = 0 }

        let dt = 1 / sampleRate
        let follow = Float(dt / (0.36 + dt))
        let attack = Float(0.20 * dt / 0.005)
        let release = Float(0.20 * dt / 0.012)
        for i in samples.indices {
            // Allow short gaps in delivery, then fade to exact zero even if
            // the app stops receiving callbacks in the background.
            let fade: Float = age <= 0.08 ? 1 : Float(max(0, (0.26 - age) / 0.18))
            let goal = target * fade
            gain = goal > gain ? min(goal, gain + attack) : max(goal, gain - release)
            average += (input - average) * follow
            age += dt
            if gain == 0 {
                samples[i] = 0
            } else {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Float(Int(seed >> 16) - 32768) / 32768
                samples[i] = gain * noise
            }
        }
    }
}
#endif
