import Foundation
import XCTest
@testable import CiderProtocol

final class WaveformSignalTests: XCTestCase {
    func testPhaseBoundaries() {
        for start: TimeInterval in [10, 30, 50] {
            XCTAssertFalse(WaveformSignal.isPulsing(at: start - 0.001))
            XCTAssertTrue(WaveformSignal.isPulsing(at: start))
            XCTAssertTrue(WaveformSignal.isPulsing(at: start + 9.999))
            XCTAssertFalse(WaveformSignal.isPulsing(at: start + 10))
        }
        for time: TimeInterval in [-1, 0, 70, .nan, .infinity] {
            XCTAssertFalse(WaveformSignal.isPulsing(at: time))
        }
    }

    func testOneMinuteMonoPCM() {
        let wav = WaveformSignal.wav()
        let size = 60 * 24_000 * 2
        XCTAssertEqual(WaveformSignal.duration, 60)
        XCTAssertEqual(wav.count, 44 + size)
        XCTAssertEqual(wav.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(wav[8..<16], Data("WAVEfmt ".utf8))
        XCTAssertEqual(wav[36..<40], Data("data".utf8))
        func field(_ offset: Int) -> Int {
            wav[offset..<(offset + 4)].reversed().reduce(0) { $0 * 256 + Int($1) }
        }
        XCTAssertEqual(field(4), 36 + size)
        XCTAssertEqual(field(16), 16)
        XCTAssertEqual(Array(wav[20..<24]), [1, 0, 1, 0])
        XCTAssertEqual(field(24), 24_000)
        XCTAssertEqual(field(28), 48_000)
        XCTAssertEqual(Array(wav[32..<36]), [2, 0, 16, 0])
        XCTAssertEqual(field(40), size)
    }

    func testOnlyPulseBlocksContainTwoNoiseBurstsPerSecond() {
        let wav = WaveformSignal.wav()
        for second in 0..<60 {
            let start = 44 + second * 48_000
            let block = wav[start..<(start + 48_000)]
            if second % 20 < 10 {
                XCTAssertTrue(block.allSatisfy { $0 == 0 })
                continue
            }
            XCTAssertTrue(wav[(start + 9_600)..<(start + 16_800)].allSatisfy { $0 == 0 })
            XCTAssertTrue(block.suffix(21_600).allSatisfy { $0 == 0 })
            for offset in [start, start + 16_800] {
                let burst = wav[offset..<(offset + 9_600)]
                XCTAssertTrue(burst.prefix(2).allSatisfy { $0 == 0 })
                XCTAssertTrue(burst.suffix(2).allSatisfy { $0 == 0 })
                let peak = stride(from: offset, to: offset + 9_600, by: 2).reduce(0) { peak, i in
                    let sample = Int(Int8(bitPattern: wav[i + 1])) * 256 + Int(wav[i])
                    return max(peak, abs(sample))
                }
                XCTAssertGreaterThan(peak, 1_900)
                XCTAssertLessThanOrEqual(peak, 2_048)
            }
        }
    }
}
