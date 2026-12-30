import Foundation
import XCTest
@testable import CiderProtocol

final class BandSignalTests: XCTestCase {
    private let valid: UInt64 = 1 << 48

    private func render(_ signal: inout PeakSignal, _ bands: UInt64, _ tick: UInt64,
                        peak: UInt64 = 0, count: Int = 960) -> [Float] {
        var output = [Float](repeating: .nan, count: count)
        output.withUnsafeMutableBufferPointer {
            signal.render(into: $0, sampleRate: 24_000, level: 230, sequence: peak,
                          bands: bands, bandSequence: tick)
        }
        XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) <= 0.20 })
        return output
    }

    private func energy(_ samples: [Float], at hz: Double) -> Double {
        var real = 0.0, imaginary = 0.0
        let step = 2 * Double.pi * hz / 24_000
        for (i, sample) in samples.enumerated() {
            real += Double(sample) * cos(Double(i) * step)
            imaginary += Double(sample) * sin(Double(i) * step)
        }
        return real * real + imaginary * imaginary
    }

    func testIndependentBandsHaveComparablePowerAndCorrectFrequencyOrder() {
        let centers = [65.0, 180, 490, 1_260, 3_150, 7_400]
        for band in centers.indices {
            var signal = PeakSignal()
            let frame = valid | (UInt64(255) << (8 * band))
            _ = render(&signal, frame, 1, count: 480)
            var powers = Array(repeating: 0.0, count: 6)
            var total = 0.0
            for tick in UInt64(2)...13 {
                let samples = render(&signal, frame, tick)
                for i in centers.indices { powers[i] += energy(samples, at: centers[i]) }
                for sample in samples { total += Double(sample) * Double(sample) }
            }
            XCTAssertEqual(sqrt(total / (12 * 960)), 0.034, accuracy: 0.006)
            for i in centers.indices where i != band {
                XCTAssertGreaterThan(powers[band], powers[i] * 3)
            }
        }
    }

    func testSilentBandsOverridePeaksUntilBandsAreStale() {
        var signal = PeakSignal()
        _ = render(&signal, valid | 255, 1, peak: 1)
        for tick in UInt64(2)...10 {
            let silence = render(&signal, valid, tick, peak: tick)
            XCTAssertTrue(silence.suffix(480).allSatisfy { $0 == 0 })
        }
        // The last band update was 40 ms ago. Peak-only frames must not
        // override measured silence until the band stream goes stale.
        XCTAssertTrue(render(&signal, valid, 10, peak: 11).allSatisfy { $0 == 0 })
        let fallback = render(&signal, valid, 10, peak: 12, count: 3_600)
        XCTAssertTrue(fallback.suffix(480).contains { abs($0) > 0.01 })
        XCTAssertTrue(render(&signal, valid, 11, peak: 13).suffix(480).allSatisfy { $0 == 0 })
    }

    func testStaleMissingAndMalformedFramesGoSilent() {
        var signal = PeakSignal()
        XCTAssertTrue(render(&signal, 255, 1).allSatisfy { $0 == 0 })
        XCTAssertTrue(render(&signal, .max, 2).allSatisfy { $0 == 0 })
        let frame = valid | (valid - 1)
        XCTAssertTrue(render(&signal, frame, 0).allSatisfy { $0 == 0 })
        let stale = render(&signal, frame, 3, count: 12_000)
        XCTAssertTrue(stale.prefix(960).contains { abs($0) > 0.04 })
        XCTAssertTrue(stale.suffix(7_200).allSatisfy { $0 == 0 })
        XCTAssertTrue(render(&signal, frame, 4).contains { abs($0) > 0.04 })
    }

    func testCrossfadeDoesNotDependOnBufferBoundaries() {
        let frame = valid | 0x1357_9bdf_9abc
        var a = PeakSignal(), b = PeakSignal()
        let large = render(&a, frame, 1, peak: 1, count: 7_680)
        let small = (0..<16).flatMap { _ in render(&b, frame, 1, peak: 1, count: 480) }
        XCTAssertEqual(large, small)
    }
}
