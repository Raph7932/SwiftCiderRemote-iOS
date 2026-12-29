import Foundation
import XCTest
@testable import CiderProtocol

final class TailscaleLaunchTests: XCTestCase {
    func testExplicitLaunchOptInAndReturnLoopGuard() {
        XCTAssertTrue(TailscaleLaunch.shouldConnectImmediately(enabled: true, fallbackOnly: false, secondsSinceRun: nil))
        XCTAssertTrue(TailscaleLaunch.shouldConnectImmediately(enabled: true, fallbackOnly: false, secondsSinceRun: 90))
        XCTAssertFalse(TailscaleLaunch.shouldConnectImmediately(enabled: false, fallbackOnly: false, secondsSinceRun: nil))
        XCTAssertFalse(TailscaleLaunch.shouldConnectImmediately(enabled: true, fallbackOnly: true, secondsSinceRun: nil))
        XCTAssertFalse(TailscaleLaunch.shouldConnectImmediately(enabled: true, fallbackOnly: false, secondsSinceRun: 3))
    }

    func testShortcutReceivesOnlyItsFixedName() {
        XCTAssertEqual(TailscaleLaunch.shortcut.absoluteString,
                       "shortcuts://run-shortcut?name=Swift%20Cider%20Connect")
    }

    func testOnDemandGetsTwoRetriesThenAtMostOneShortcut() {
        var launch = TailscaleLaunch()
        launch.begin(at: 5)
        for (i, action) in [TailscaleLaunch.Action.retrySoon, .retrySoon, .runShortcut, .normal].enumerated() {
            XCTAssertEqual(launch.failed(.cannotFindHost, now: 5 + Double(i), online: true,
                                         allowShortcut: true, secondsSinceRun: nil), action)
        }
    }

    func testNoAutomaticHandoffOnReturnOrWithoutOptIn() {
        for enabled in [false, true] {
            var launch = TailscaleLaunch()
            launch.begin(at: 5)
            for i in 0..<4 {
                XCTAssertNotEqual(launch.failed(.dnsLookupFailed, now: 5 + Double(i), online: true,
                                                allowShortcut: enabled, secondsSinceRun: enabled ? 3 : nil),
                                  .runShortcut)
            }
        }
    }

    func testOnlyLaunchDNSFailuresCanRunShortcut() {
        for code: URLError.Code? in [.cannotConnectToHost, .secureConnectionFailed, .timedOut, nil] {
            var launch = TailscaleLaunch()
            launch.begin(at: 5)
            XCTAssertEqual(launch.failed(code, now: 6, online: true, allowShortcut: true,
                                         secondsSinceRun: nil), .normal)
            XCTAssertEqual(launch.failed(.cannotFindHost, now: 7, online: true, allowShortcut: true,
                                         secondsSinceRun: nil), .normal)
        }
        var launch = TailscaleLaunch()
        launch.begin(at: 5)
        launch.finish()
        XCTAssertEqual(launch.failed(.cannotFindHost, now: 6, online: true, allowShortcut: true,
                                     secondsSinceRun: nil), .normal)
        launch.begin(at: 5)
        XCTAssertEqual(launch.failed(.cannotFindHost, now: 6, online: false, allowShortcut: true,
                                     secondsSinceRun: nil), .normal)
        launch.begin(at: 5)
        XCTAssertEqual(launch.failed(.cannotFindHost, now: 18, online: true, allowShortcut: true,
                                     secondsSinceRun: nil), .normal)
    }
}
