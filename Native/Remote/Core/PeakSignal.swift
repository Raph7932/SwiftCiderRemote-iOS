#if PRIVATE_PLAYER || SWIFT_PACKAGE
import Foundation

// Six constant-peak band-pass filters process one local noise source in
// parallel. The last two lanes stay zero. Normalising each filter by its
// noise bandwidth keeps equal input levels at equal power, including bass.
private struct BandNoise {
    private var seed: UInt32 = 42
    private var x1: Float = 0, x2: Float = 0
    private var y1 = SIMD8<Float>.zero, y2 = SIMD8<Float>.zero
    private var b = SIMD8<Float>.zero
    private var a1 = SIMD8<Float>.zero, a2 = SIMD8<Float>.zero
    private(set) var rate = 0.0

    mutating func configure(_ rate: Double) {
        self.rate = rate
        let centers = SIMD8<Double>(65, 180, 490, 1_260, 3_150, 7_400, 0, 0)
        for i in 0..<6 where centers[i] < rate / 2 {
            let w = 2 * Double.pi * centers[i] / rate
            let alpha = sin(w) / 5 // Q = 2.5
            // Unit-RMS output for uniform noise in [-1, 1].
            b[i] = Float(sqrt(3 * alpha / (1 + alpha)))
            a1[i] = Float(2 * cos(w) / (1 + alpha))
            a2[i] = Float((alpha - 1) / (1 + alpha))
        }
    }

    mutating func next() -> SIMD8<Float> {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let x = Float(Int(seed >> 16) - 32768) / 32768
        let output = a1 * y1 + a2 * y2 + b * (x - x2)
        x2 = x1
        x1 = x
        y2 = y1
        y1 = output
        return output
    }
}

// Owned by one render queue. Only magnitudes cross the network. Neither
// audio samples nor the pitch or phase of the original track are available.
struct PeakSignal {
    private var lastSequence: UInt64 = 0
    private var age = 1.0
    private var average: Float = 0
    private var target: Float = 0
    private var gain: Float = 0
    private var noise = BandNoise()
    private var lastBandSequence: UInt64 = 0
    private var bandAge = 1.0
    private var mix: Float = 0
    private var weights = SIMD8<Float>.zero
    private var destination = SIMD8<Float>.zero
    private var step = SIMD8<Float>.zero
    private var remaining = 0

    mutating func render(into samples: UnsafeMutableBufferPointer<Float>,
                         sampleRate: Double, level: UInt8, sequence: UInt64,
                         bands: UInt64 = 0, bandSequence: UInt64 = 0) {
        guard sampleRate.isFinite, (1...1_000_000).contains(sampleRate) else {
            self = PeakSignal()
            for i in samples.indices { samples[i] = 0 }
            return
        }
        if noise.rate != sampleRate {
            self = PeakSignal()
            noise.configure(sampleRate)
        }
        // Bit 48 distinguishes a measured silent frame from missing data.
        if bandSequence != 0, bandSequence != lastBandSequence, bands >> 48 == 1 {
            for i in 0..<6 {
                // The helper maps -60...0 dBFS to 0...255. A quadratic curve
                // retains quiet details without overemphasising the floor.
                let magnitude = Float((bands >> (8 * i)) & 255) / 255
                destination[i] = 0.034 * magnitude * magnitude
            }
            remaining = max(1, Int(sampleRate * 0.012))
            step = (destination - weights) / Float(remaining)
            lastBandSequence = bandSequence
            bandAge = 0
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
        let fadeIn = Float(dt / 0.012)
        for i in samples.indices {
            // Allow short gaps in delivery, then fade to exact zero even if
            // the app stops receiving callbacks in the background.
            let fade: Float = age <= 0.08 ? 1 : Float(max(0, (0.26 - age) / 0.18))
            let goal = target * fade
            gain = goal > gain ? min(goal, gain + attack) : max(goal, gain - release)
            average += (input - average) * follow
            age += dt
            if remaining > 0 {
                remaining -= 1
                weights = remaining == 0 ? destination : weights + step
            }
            // Tolerate two delayed frames, then crossfade back to the
            // independent peak feed. A new packet can reverse the fade.
            if bandAge <= 0.12 {
                mix = min(1, mix + fadeIn)
            } else if mix > 0 {
                mix = min(mix, Float(max(0, (0.18 - bandAge) / 0.06)))
                if mix == 0 { weights = .zero }
            }
            bandAge += dt
            if gain == 0 && mix == 0 {
                samples[i] = 0
            } else {
                let frame = noise.next()
                // The legacy feed uses all bands evenly instead of favouring
                // the wider high-frequency bands of unfiltered white noise.
                let fallback = gain * min(1, max(-1, frame.sum() * 0.21))
                let spectrum = (frame * weights).sum()
                let sample = fallback * (1 - mix) + spectrum * mix
                samples[i] = min(0.20, max(-0.20, sample))
            }
        }
    }
}
#endif
