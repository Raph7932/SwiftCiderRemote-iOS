import Foundation
import CoreGraphics

struct MiniBarLayout {
    let compact: Bool
    var side: CGFloat { compact ? 32 : 40 }
    var corner: CGFloat { compact ? 8 : 7 }
    var leading: CGFloat { 12 }
    var trailing: CGFloat { compact ? 5 : 12 }
    var spacing: CGFloat { compact ? 2 : 8 }
}

enum PlayerPanel: Equatable {
    case artwork, lyrics, queue

    func toggling(_ target: Self) -> Self {
        self == target ? .artwork : target
    }
}

// Elapsed seconds, independent of the display refresh rate. The return
// crosses the resting position near 230 ms and peaks near 290 ms. Only
// translate the player, so the overshoot never compresses the glass bar.
enum PlayerLanding {
    static let duration: Double = 0.53

    static func position(from start: CGFloat, to rest: CGFloat, elapsed: Double) -> CGFloat {
        guard elapsed > 0 else { return start }
        guard elapsed < duration else { return rest }
        let phase = 10.5 * elapsed
        let remaining = exp(-14 * elapsed) * (cos(phase) + 11.6 / 10.5 * sin(phase))
        return rest + (start - rest) * CGFloat(remaining)
    }
}

// Keep a scrub relative to the point at which the finger went down.
// This avoids a volume jump when a thumb initially lands away from the fill.
struct PlayerScrub {
    let start: Double
    let upper: Double

    func value(translation: Double, width: Double) -> Double {
        guard width.isFinite, width > 0, translation.isFinite else { return start }
        return min(upper, max(0, start + translation / width * upper))
    }
}

// Coordinates inside the safe area. Keeping the same views in these slots
// lets a second tap reverse an in-flight change without replacing the cover,
// moving the scrubber under a finger, or resetting the transport.
struct PlayerLayout {
    let art, heading, deck, details: CGRect
    let wide, compact, volume: Bool

    init(size: CGSize, panel: PlayerPanel) {
        let w = size.width, h = size.height
        let open = panel != .artwork
        wide = w >= 560 && w > h
        if wide {
            // The right side is one stage. The panel replaces the transport,
            // leaving both the picture and the bottom row anchored.
            let column = min(510, w / 2 + 10)
            let x = w / 2 - 10
            let area = min(h, 552)
            let y = (h - area) / 2
            let textH: CGFloat = area < 350 ? 44 : 52
            let titleCentre = open ? y + max(48, area * 0.179) : min(y + area * 0.256, y + area * 0.907 + 22 - 194 - textH / 2 - 3)
            let footer = y + area * 0.907
            let end = min(h, footer + 22)
            let start = open ? end - 44 : min(end - 194, y + 0.373 * area)
            let side = min(h - 18, x - 24)
            compact = area < 340
            volume = !open
            art = CGRect(x: (x - 24 - side) / 2, y: (h - side) / 2, width: side, height: side)
            heading = CGRect(x: x, y: titleCentre - textH / 2, width: column, height: textH)
            deck = CGRect(x: x, y: start, width: column, height: end - start)
            let panelY = titleCentre + textH / 2 + 6
            details = CGRect(x: x, y: panelY, width: column, height: max(0, end - 48 - panelY))
        } else {
            let top: CGFloat = 22
            let column = min(530, w - 2 * min(32, w * 0.08))
            let left = (w - column) / 2
            let deckH = min(316, max(196, h * 0.358))
            let deckY = h - deckH
            compact = h < 640
            volume = true
            let textH: CGFloat = compact ? 46 : 54
            let titleY = deckY - textH - (compact ? 5 : 21)
            let side = min(column, max(44, titleY - top - (compact ? 13 : 30)))
            let thumb: CGFloat = compact ? 52 : 72
            let shift = open ? thumb + 13 : 0
            let edge = open ? thumb : side
            art = CGRect(x: open ? left : (w - side) / 2, y: open ? top : (titleY + top - side) / 2 + 5,
                         width: edge, height: edge)
            heading = CGRect(x: left + shift, y: open ? top + (thumb - textH) / 2 : titleY,
                             width: column - shift, height: textH)
            deck = CGRect(x: left, y: deckY, width: column, height: deckH)
            let start = top + thumb + 5
            details = CGRect(x: left, y: start, width: column, height: max(1, deckY - start - 6))
        }
    }

    // A landscape film can extend behind the safe area. Use a square
    // canvas for the square master, with room to feather both edges.
    func landscapeFilm(height: CGFloat, top: CGFloat, bottom: CGFloat, leading: CGFloat) -> CGRect {
        let fullHeight = height + top + bottom
        let side = min(fullHeight, heading.minX + leading)
        return CGRect(x: heading.minX - side, y: (fullHeight - side) / 2 - top, width: side, height: side)
    }
}
