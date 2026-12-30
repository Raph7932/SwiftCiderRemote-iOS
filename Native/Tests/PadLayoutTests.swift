import Foundation
import XCTest
@testable import CiderProtocol

final class PadLayoutTests: XCTestCase {
    func testLandscapeReferenceProportionsAndPanelStyle() {
        let size = CGSize(width: 1920, height: 1080)
        let sides: [PadStyle: CGFloat] = [
            .solarium: 960, .sonoma: 960, .spectrum: size.height * 0.24,
            .minimal: size.height * 0.55, .one: size.height * 0.55, .classic: size.height * 0.60
        ]
        for style in PadStyle.allCases {
            let layout = PadLayout(size: size, style: style, panel: .lyrics)
            XCTAssertEqual(layout.side, sides[style]!, accuracy: 0.001)
            XCTAssertEqual(layout.stage.midX, size.width / 4)
            if style.glassPanel {
                XCTAssertEqual(layout.details.midY / size.height, 0.47, accuracy: 0.001)
                XCTAssertEqual(layout.details.width, layout.details.height)
                XCTAssertEqual(layout.details.height / size.height, 0.8, accuracy: 0.001)
            }
        }
    }

    private let windows: [(size: CGSize, top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat)] = [
        (CGSize(width: 1376, height: 1032), 24, 20, 0, 0),
        (CGSize(width: 1032, height: 1376), 24, 20, 0, 0),
        (CGSize(width: 740, height: 560), 24, 20, 0, 0),
        (CGSize(width: 740, height: 740), 24, 20, 0, 0),
        (CGSize(width: 900, height: 850), 32, 20, 12, 24),
        (CGSize(width: 820, height: 940), 32, 20, 24, 12)
    ]

    func testEdgeArtworkKeepsWholeSquareAndPortraitFrames() {
        let aspects: [CGFloat] = [0.75, 1]
        for window in windows {
            for style in PadStyle.allCases where style.edgeArtwork {
                for panel in [PlayerPanel.artwork, .lyrics, .queue] {
                    let layout = PadLayout(size: window.size, style: style, panel: panel,
                                           top: window.top, bottom: window.bottom,
                                           leading: window.leading, trailing: window.trailing)
                    for aspect in aspects {
                        let rect = layout.artwork(aspect: aspect)
                        let context = "\(window.size) \(style) \(panel) \(aspect)"
                        XCTAssertGreaterThan(rect.height, 0, context)
                        XCTAssertEqual(rect.width, rect.height * aspect, accuracy: 0.001, context)
                        XCTAssertEqual(rect.midX, layout.stage.midX, accuracy: 0.001, context)
                        XCTAssertEqual(rect.midY, layout.stage.midY, accuracy: 0.001, context)
                        XCTAssertTrue(layout.stage.insetBy(dx: -0.001, dy: -0.001).contains(rect), context)
                        if aspect == 1 {
                            XCTAssertEqual(rect.width, layout.side, accuracy: 0.001, context)
                        }
                    }
                }
            }
        }
    }

    func testWashExtendsPastEachExposedEdgeWithoutMovingTheFocus() {
        for window in windows {
            for style in PadStyle.allCases {
                for panel in [PlayerPanel.artwork, .lyrics, .queue] {
                    let layout = PadLayout(size: window.size, style: style, panel: panel)
                    for aspect: CGFloat in [0.75, 1] {
                        let art = layout.artwork(aspect: aspect)
                        let wash = layout.washFrame(behind: art)
                        XCTAssertTrue(wash.insetBy(dx: -0.001, dy: -0.001).contains(layout.canvas))
                        XCTAssertEqual(wash.midX, art.midX, accuracy: 0.001)
                        XCTAssertEqual(wash.midY, art.midY, accuracy: 0.001)
                        XCTAssertLessThanOrEqual(wash.width, window.size.width * 2)
                        XCTAssertLessThanOrEqual(wash.height, window.size.height * 2)
                    }
                }
            }
        }
    }

    func testWideControlsUseAvailableSpaceAndClearThePanelButtons() {
        let large = CGSize(width: 1376, height: 1032)
        let rail = PadLayout(size: large, style: .solarium, panel: .artwork)
        XCTAssertGreaterThan(rail.railWidth, large.width * 0.8)
        let floating = PadLayout(size: large, style: .sonoma, panel: .artwork)
        XCTAssertGreaterThan(floating.songFrame.width, large.width * 0.5)
        for window in windows {
            let layout = PadLayout(size: window.size, style: .sonoma, panel: .artwork,
                                   top: window.top, bottom: window.bottom,
                                   leading: window.leading, trailing: window.trailing)
            let buttons = CGRect(x: window.size.width - layout.trailingGap - 140,
                                 y: window.size.height - layout.bottomGap - 44,
                                 width: 140, height: 44)
            XCTAssertFalse(layout.songFrame.intersects(buttons))
        }
    }

    func testControlsAndPanelsRespectWindowInsets() {
        for window in windows {
            let safe = CGRect(x: window.leading, y: window.top,
                              width: window.size.width - window.leading - window.trailing,
                              height: window.size.height - window.top - window.bottom)
                .insetBy(dx: -0.001, dy: -0.001)
            for style in PadStyle.allCases {
                for panel in [PlayerPanel.artwork, .lyrics, .queue] {
                    let layout = PadLayout(size: window.size, style: style, panel: panel,
                                           top: window.top, bottom: window.bottom,
                                           leading: window.leading, trailing: window.trailing)
                    let context = "\(window.size) \(style) \(panel)"
                    XCTAssertGreaterThanOrEqual(layout.headerTop, window.top, context)
                    XCTAssertGreaterThanOrEqual(layout.bottomGap, window.bottom, context)
                    XCTAssertGreaterThanOrEqual(layout.leadingGap, window.leading, context)
                    XCTAssertGreaterThanOrEqual(layout.trailingGap, window.trailing, context)
                    XCTAssertLessThanOrEqual(layout.railWidth, safe.width, context)
                    if panel != .artwork {
                        XCTAssertTrue(safe.contains(layout.details), context)
                        XCTAssertFalse(layout.stage.intersects(layout.details), context)
                    }
                    if style == .sonoma || style == .one {
                        let controls = style == .sonoma ? layout.songFrame : layout.controlsFrame
                        XCTAssertFalse(controls.isEmpty, context)
                        XCTAssertTrue(safe.contains(controls), context)
                        XCTAssertTrue(layout.stage.contains(controls), context)
                    }
                    if style == .one {
                        let art = layout.artwork(aspect: 1)
                        XCTAssertGreaterThanOrEqual(art.minY, layout.headerTop + 44, context)
                        XCTAssertLessThanOrEqual(art.maxY, layout.controlsFrame.minY + 0.001, context)
                    }
                }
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
