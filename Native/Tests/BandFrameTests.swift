import XCTest
@testable import CiderProtocol

final class BandFrameTests: XCTestCase {
    func testBassFirstAndSeparateFromPeakOrPlaybackMessages() throws {
        let line = ": bands 1 2 3 4 5 255"
        let frame = try XCTUnwrap(BandFrame(line))
        XCTAssertEqual(frame.packed, 0x01_ff_05_04_03_02_01)
        XCTAssertEqual(frame.levels, [1, 2, 3, 4, 5, 255].map { Double($0) / 255 })
        XCTAssertNil(MusicEnvelope.parse(line))
        XCTAssertNil(EventHint.parse(line))
        XCTAssertNil(ClockPoint.parse(line))
        XCTAssertEqual(BandFrame(": bands 0 0 0 0 0 0")?.packed, UInt64(1) << 48)
        XCTAssertEqual(BandFrame(": bands 255 255 255 255 255 255")?.packed, (UInt64(1) << 49) - 1)
    }

    func testRejectsInvalidFrames() {
        for text in ["0 1 2 3 4", "0 1 2 3 4 5 6", "256 1 2 3 4 5", "0 +1 2 3 4 5",
                     "0 -1 2 3 4 5", "0 1 2 3 4 5.0", "0  1 2 3 4 5", "0 1 2 3 4 5 ",
                     "0000 1 2 3 4 5", "0 1 2 3 4 ５", "0 1 2 3 4 5\n"] {
            XCTAssertNil(BandFrame(": bands " + text), text)
        }
        XCTAssertNil(BandFrame(": level 0 1 2 3 4 5"))
        XCTAssertNil(BandFrame("data: 0 1 2 3 4 5"))
    }

    func testBandArrivalBeforePeakAndExpiry() throws {
        let meter = MusicEnvelope()
        let frame = try XCTUnwrap(BandFrame(": bands 255 0 0 0 0 0"))
        meter.acceptBands(frame, at: 5)
        meter.accept(128, at: 5.01)
        XCTAssertEqual(meter.waveform(at: 5.1), [1, 0, 0, 0, 0, 0])
        XCTAssertNil(meter.bands(at: 4.99))
        XCTAssertNil(meter.bands(at: 5.19))
        XCTAssertTrue(meter.fresh(at: 5.19))
        XCTAssertEqual(meter.waveform(at: 5.19).count, 7)
        meter.acceptBands(frame, at: 6)
        meter.reset()
        XCTAssertNil(meter.bands(at: 6.01))
        XCTAssertEqual(meter.waveform(at: 6.01).max(), 0)
    }
}
