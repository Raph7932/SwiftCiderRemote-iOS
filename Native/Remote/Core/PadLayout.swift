import Foundation
import CoreGraphics

enum PadStyle: String, CaseIterable, Hashable {
    case solarium = "Solarium", sonoma = "Sonoma", spectrum = "Spectrum Deck"
    case minimal = "Minimal", one = "One", classic = "One Classic"

    var glassPanel: Bool { self == .solarium || self == .minimal || self == .spectrum }
    var edgeArtwork: Bool { self == .solarium || self == .sonoma }
    var floatingControls: Bool { self == .sonoma || self == .one }

    func initialPanel(hasLyrics: Bool) -> PlayerPanel {
        hasLyrics && self != .solarium && self != .minimal ? .lyrics : .artwork
    }
}

// Canvas coordinates include the system insets. Only the art and background
// can extend underneath system UI. All controls use a separate inset rectangle.
struct PadLayout {
    let style: PadStyle
    let canvas, stage, details: CGRect
    let side: CGFloat
    let stacked, split: Bool
    let controlsHeight, railWidth, lyricSize: CGFloat
    let headerTop, bottomGap, leadingGap, trailingGap: CGFloat
    let songFrame, controlsFrame: CGRect

    init(size: CGSize, style: PadStyle, panel: PlayerPanel,
         top: CGFloat = 0, bottom: CGFloat = 0, leading: CGFloat = 0, trailing: CGFloat = 0) {
        self.style = style
        let w = size.width, h = size.height
        canvas = CGRect(origin: .zero, size: size)
        let open = panel != .artwork
        stacked = open && w <= h
        split = open && !stacked
        headerTop = max(24, top + 12)
        bottomGap = max(22, bottom + 10)
        leadingGap = max(22, leading + 14)
        trailingGap = max(22, trailing + 14)
        let safeWidth = w - leadingGap - trailingGap
        railWidth = style == .classic ? safeWidth : min(safeWidth, max(790, safeWidth * 0.86))
        let footer = bottomGap + (style == .classic ? 122 : (style.floatingControls ? 56 : 70))
        let margin = min(24, w * 0.017)

        if stacked {
            let cut = h * (style == .one ? 0.54 : 0.45)
            stage = CGRect(x: 0, y: 0, width: w, height: cut)
            details = CGRect(x: leadingGap + margin, y: cut + 8, width: safeWidth - 2 * margin,
                             height: h - cut - footer - 8)
        } else {
            stage = CGRect(x: 0, y: 0, width: split ? w * 0.5 : w, height: h)
            if style.glassPanel {
                let available = w * 0.465 - trailingGap
                let height = min(h * 0.80, h - footer - headerTop, available * 1.45)
                let width = min(available, height)
                details = CGRect(x: min(w * 0.765 - width / 2, w - trailingGap - width),
                                 y: max(headerTop, min(h * 0.47 - height / 2, h - footer - height)),
                                 width: width, height: height)
            } else {
                let inset: CGFloat = style == .one ? 0.015 : 0.043
                let start = headerTop + (style.floatingControls ? 56 : 0)
                let x = w * (0.5 + inset)
                details = CGRect(x: x, y: start, width: w - x - trailingGap,
                                 height: h - start - footer)
            }
        }

        let sw = stage.width, sh = stage.height
        let deck = max(158, min(238, sh * 0.25))
        controlsHeight = deck
        // Leave the lower right cluster clear, even in a narrow floating window.
        let songWidth = min(max(490, sw * 0.54), sw - 2 * max(leadingGap, trailingGap))
        let lift = !stacked && !split && (w - songWidth) / 2 < trailingGap + 156
        let gap = stacked ? 10 : bottomGap + (lift ? 58 : 0)
        songFrame = CGRect(x: stage.midX - songWidth / 2, y: sh - gap - 60, width: songWidth, height: 60)

        let start = headerTop + 54
        let end = sh - (stacked ? 8 : bottomGap)
        let available = end - start
        switch style {
        case .solarium, .sonoma:
            side = min(sh, sw)
        case .spectrum:
            side = min(sh * 0.24, sw * 0.38)
        case .minimal, .classic:
            side = min(sw * 0.86, sh * (style == .minimal ? 0.55 : 0.60))
        case .one:
            side = min(sw * 0.86, sh * 0.55, max(80, available - deck))
        }
        let width = max(278, side)
        let y = start + (available - deck + side) / 2
        controlsFrame = CGRect(x: stage.midX - width / 2, y: y, width: width, height: deck)
        lyricSize = min(56, max(24, min(details.width * 0.069, details.height * 0.074)))
    }

    // Use the complete frame of a 1:1 or 3:4 film. The colour field fills the
    // surplus space, so a split never cuts off lettering or faces on the cover.
    func artwork(aspect: CGFloat) -> CGRect {
        let ratio: CGFloat = aspect == 0.75 ? 0.75 : 1
        let limit = style.edgeArtwork ? stage.size : CGSize(width: side, height: side)
        let height = min(limit.height, limit.width / ratio)
        let width = height * ratio
        let y = style == .one ? controlsFrame.minY - (side + height) / 2 : stage.midY - height / 2
        return CGRect(x: stage.midX - width / 2, y: y, width: width, height: height)
    }

    // Stretch only the blurred layer. Keep its centre aligned with the
    // artwork when the stage moves beside lyrics or above the queue.
    func washFrame(behind art: CGRect) -> CGRect {
        let halfWidth = max(art.midX, canvas.maxX - art.midX)
        let halfHeight = max(art.midY, canvas.maxY - art.midY)
        return CGRect(x: art.midX - halfWidth, y: art.midY - halfHeight,
                      width: 2 * halfWidth, height: 2 * halfHeight)
    }
}
