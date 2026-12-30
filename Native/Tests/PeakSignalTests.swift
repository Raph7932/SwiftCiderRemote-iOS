import XCTest
@testable import CiderProtocol

final class PeakSignalTests: XCTestCase {
    private func render(_ signal: inout PeakSignal, _ level: UInt8, _ sequence: UInt64,
                        frames: Int = 1600, rate: Double = 48_000) -> [Float] {
        var samples = [Float](repeating: .nan, count: frames)
        samples.withUnsafeMutableBufferPointer {
            signal.render(into: $0, sampleRate: rate, level: level, sequence: sequence)
        }
        XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) <= 0.20 })
        return samples
    }

    func testSilenceBeforeTheFirstPeakAndWhenStopped() {
        var signal = PeakSignal()
        XCTAssertTrue(render(&signal, 255, 0).allSatisfy { $0 == 0 })
        XCTAssertTrue(render(&signal, 0, 1).allSatisfy { $0 == 0 })
        let onset = render(&signal, 255, 2)
        XCTAssertTrue(onset.prefix(48).allSatisfy { abs($0) <= 0.041 })
        XCTAssertTrue(onset.suffix(480).contains { abs($0) > 0.19 })
        let release = render(&signal, 0, 3)
        XCTAssertTrue(release.prefix(48).contains { $0 != 0 })
        XCTAssertTrue(release.dropFirst(600).allSatisfy { $0 == 0 })
        XCTAssertTrue(render(&signal, 0, 4).allSatisfy { $0 == 0 })
    }

    func testRepeatedLevelStaysLiveButMissingUpdatesGoFlat() {
        for rate in [24_000, 44_100, 48_000] {
            var signal = PeakSignal()
            for tick in UInt64(1)...20 {
                let samples = render(&signal, 180, tick, frames: rate / 30, rate: Double(rate))
                XCTAssertTrue(samples.suffix(128).contains { abs($0) > 0.04 })
            }
            let gap = render(&signal, 180, 20, frames: rate / 2, rate: Double(rate))
            XCTAssertTrue(gap.prefix(128).contains { abs($0) > 0.04 })
            XCTAssertTrue(gap.suffix(rate / 5).allSatisfy { $0 == 0 })
            XCTAssertTrue(render(&signal, 180, 21, rate: Double(rate)).contains { $0 != 0 })
        }
    }

    func testSmallRiseAboveLoudBaselineStandsOut() {
        var signal = PeakSignal()
        for tick in UInt64(1)...10 { _ = render(&signal, 216, tick) }
        let baseline = render(&signal, 216, 11).map { abs($0) }.max() ?? 0
        let accent = render(&signal, 245, 12).map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(baseline, 0.05)
        XCTAssertGreaterThan(accent, 2 * baseline)
    }

    func testRenderIsIndependentOfBufferBoundaries() {
        var whole = PeakSignal()
        var split = PeakSignal()
        let expected = render(&whole, 235, 1, frames: 16_384)
        let actual = (0..<64).flatMap { _ in render(&split, 235, 1, frames: 256) }
        XCTAssertEqual(actual, expected)
        XCTAssertTrue(render(&split, 255, 2, rate: .nan).allSatisfy { $0 == 0 })
    }
}
