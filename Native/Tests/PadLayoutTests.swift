import Foundation
import XCTest
@testable import CiderProtocol

final class PadLayoutTests: XCTestCase {
    func testLandscapeReferenceProportionsAndPanelStyle() {
        let size = CGSize(width: 1920, height: 1080)
        let sides: [PadStyle: CGFloat] = [
            .solarium: 1, .sonoma: 1, .spectrum: 0.24,
            .minimal: 0.55, .one: 0.55, .classic: 0.60
        ]
        for style in PadStyle.allCases {
            let layout = PadLayout(size: size, style: style, panel: .lyrics)
            XCTAssertEqual(layout.side / size.height, sides[style]!, accuracy: 0.001)
            XCTAssertEqual(layout.stage.midX, size.width / 4)
            if style.glassPanel {
                XCTAssertEqual(layout.details.midY / size.height, 0.47, accuracy: 0.001)
                XCTAssertEqual(layout.details.width, layout.details.height)
                XCTAssertEqual(layout.details.height / size.height, 0.8, accuracy: 0.001)
            }
        }
    }

    func testPlayerRecentresWhenClosingEitherPanel() {
        for style in PadStyle.allCases {
            for panel in [PlayerPanel.queue, .lyrics] {
                let layout = PadLayout(size: CGSize(width: 1376, height: 980),
                                       style: style, panel: panel.toggling(panel))
                XCTAssertEqual(layout.stage, layout.canvas)
                XCTAssertFalse(layout.split)
                XCTAssertFalse(layout.stacked)
            }
            XCTAssertEqual(style.initialPanel(hasLyrics: false), .artwork)
        }
    }

    func testResizableWindowsAndPortraitHaveRoomForBothStages() {
        let sizes = [CGSize(width: 740, height: 560), CGSize(width: 740, height: 740),
                     CGSize(width: 1024, height: 768), CGSize(width: 1376, height: 984),
                     CGSize(width: 1032, height: 1330), CGSize(width: 820, height: 1100)]
        for size in sizes {
            for style in PadStyle.allCases {
                for panel in [PlayerPanel.queue, .lyrics] {
                    let layout = PadLayout(size: size, style: style, panel: panel)
                    XCTAssertTrue(layout.canvas.contains(layout.details))
                    XCTAssertFalse(layout.stage.intersects(layout.details))
                    XCTAssertGreaterThan(layout.details.height, 230)
                    XCTAssertGreaterThan(layout.details.width, 300)
                    XCTAssertLessThanOrEqual(layout.railWidth, size.width)
                    if style == .one {
                        XCTAssertLessThan(layout.side + layout.controlsHeight, layout.stage.height)
                    }
                }
            }
        }
    }
}
