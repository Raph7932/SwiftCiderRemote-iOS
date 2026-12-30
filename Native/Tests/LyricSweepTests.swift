import XCTest
@testable import CiderProtocol

final class LyricSweepTests: XCTestCase {
    func testPlaybackTimeControlsTheSweepAtAnyFrameRate() {
        for duration in [0.08, 0.32, 1.7, 4] {
            let frames = (0...100).map {
                LyricSweep(time: duration * Double($0) / 100, start: 0, end: duration, reduceMotion: false)
            }
            XCTAssertEqual(frames[0].progress, 0)
            XCTAssertEqual(frames[50].progress, 0.5, accuracy: 0.0001)
            XCTAssertEqual(frames[100].progress, 1, accuracy: 0.0001)
            for (a, b) in zip(frames, frames.dropFirst()) {
                XCTAssertLessThan(a.progress, b.progress)
            }
            for frame in [frames[0], frames[100]] {
                XCTAssertEqual(frame.lift, 0, accuracy: 0.0001)
                XCTAssertEqual(frame.glow, 0, accuracy: 0.0001)
                XCTAssertEqual(frame.scale, 1, accuracy: 0.0001)
            }
        }
    }

    func testHeldSyllablesAndMotionPreference() {
        let quick = LyricSweep(time: 0.05, start: 0, end: 0.1, reduceMotion: false)
        let held = LyricSweep(time: 1, start: 0, end: 2, reduceMotion: false)
        XCTAssertGreaterThan(held.glow, quick.glow)
        XCTAssertGreaterThan(held.lift, quick.lift)
        XCTAssertGreaterThan(held.scale, quick.scale)
        for time in [0.95, 1.0, 1.8, 4] {
            let reduced = LyricSweep(time: time, start: 1, end: 3, reduceMotion: true)
            XCTAssertEqual(reduced.progress, time < 1 ? 0 : 1)
            XCTAssertEqual(reduced.glow, 0)
            XCTAssertEqual(reduced.lift, 0)
            XCTAssertEqual(reduced.scale, 1)
        }
    }

    func testWrappedFragmentsShareOneSweepInEitherDirection() {
        let sweep = LyricSweep(time: 1, start: 0, end: 2, reduceMotion: false)
        let bounds = CGRect(x: 12, y: 8, width: 40, height: 32)
        for rtl in [false, true] {
            let first = sweep.mask(bounds: bounds, total: 80, offset: 0, rtl: rtl)
            let next = sweep.mask(bounds: bounds, total: 80, offset: 40, rtl: rtl)
            XCTAssertEqual((first.from.x + first.to.x) / 2, rtl ? bounds.minX : bounds.maxX, accuracy: 0.001)
            XCTAssertEqual((next.from.x + next.to.x) / 2, rtl ? bounds.maxX : bounds.minX, accuracy: 0.001)
            XCTAssertEqual(first.from.x > first.to.x, rtl)
        }
    }
}
