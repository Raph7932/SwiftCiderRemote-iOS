import Foundation

#if PRIVATE_PLAYER || SWIFT_PACKAGE
enum WaveformSignal {
    static let duration: TimeInterval = 60
    private static let rate = 24_000

    static func isPulsing(at seconds: TimeInterval) -> Bool {
        guard seconds >= 0, seconds < duration else { return false }
        return Int(seconds) / 10 % 2 == 1
    }

    // A continuous track keeps the player running across the silent intervals.
    static func wav() -> Data {
        let byteCount = UInt32(Int(duration) * rate * 2)
        var wav = Data("RIFF".utf8)
        wav.reserveCapacity(44 + Int(byteCount))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        append(36 + byteCount)
        wav.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        wav.append(Data("data".utf8))
        append(byteCount)

        let silence = Data(count: rate * 2)
        let pulses = doublePulse()
        for second in 0..<Int(duration) {
            wav.append(isPulsing(at: Double(second)) ? pulses : silence)
        }
        return wav
    }

    // Two 200 ms bursts of repeatable noise at 0 and 350 ms, with 5 ms ramps.
    private static func doublePulse() -> Data {
        var samples = [Int16](repeating: 0, count: rate)
        let length = rate / 5
        let ramp = rate / 200
        var seed: UInt32 = 42
        for offset in [0, rate * 350 / 1000] {
            for i in 0..<length {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Int(seed >> 20) - 2048
                let gain = min(i, length - 1 - i, ramp)
                samples[offset + i] = Int16(noise * gain / ramp).littleEndian
            }
        }
        return samples.withUnsafeBytes { Data($0) }
    }
}
#endif
