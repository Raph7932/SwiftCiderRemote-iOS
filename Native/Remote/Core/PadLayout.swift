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

// Normalised against the desktop stage, then constrained for iPad aspect ratios.
// Only the artwork may extend into the system insets. Portrait stacks the two
// stages so a long line still has room when a keyboard or sidebar is visible.
struct PadLayout {
    let style: PadStyle
    let canvas, stage, details: CGRect
    let side: CGFloat
    let stacked, split: Bool
    let controlsHeight: CGFloat
    let railWidth: CGFloat
    let lyricSize: CGFloat

    init(size: CGSize, style: PadStyle, panel: PlayerPanel) {
        self.style = style
        let w = size.width, h = size.height
        canvas = CGRect(origin: .zero, size: size)
        let open = panel != .artwork
        stacked = open && w <= h
        split = open && !stacked
        let rail: CGFloat = style == .classic ? 108 : 76
        let footer: CGFloat = style.floatingControls ? 58 : rail
        let margin = min(24, w * 0.017)
        railWidth = style == .classic ? w : min(w - 2 * margin, max(790, w * 0.60))

        if stacked {
            let cut = h * (style == .one ? 0.54 : 0.45)
            stage = CGRect(x: 0, y: 0, width: w, height: cut)
            details = CGRect(x: 2 * margin, y: cut + 8, width: w - 4 * margin,
                             height: h - cut - footer - 18)
        } else {
            stage = CGRect(x: 0, y: 0, width: split ? w * 0.5 : w, height: h)
            let available = w * 0.465 - margin
            if style.glassPanel {
                let height = min(h * 0.80, h - footer - 26, available * 1.45)
                let width = min(available, height)
                details = CGRect(x: w * 0.765 - width / 2,
                                 y: min(h * 0.47 - height / 2, h - footer - height - 10),
                                 width: width, height: height)
            } else {
                let inset: CGFloat = style == .one ? 0.015 : 0.043
                let top: CGFloat = panel == .queue ? (style == .classic ? 28 : 60) : 0
                details = CGRect(x: w * (0.5 + inset), y: top,
                                 width: w * (0.5 - inset) - margin,
                                 height: h - top - (panel == .queue ? footer + 10 : 0))
            }
        }

        let sw = stage.width, sh = stage.height
        let deck = max(154, min(238, sh * 0.25))
        controlsHeight = deck
        switch style {
        case .solarium, .sonoma:
            side = min(sh, sw * (split ? 1.55 : 1.0))
        case .spectrum:
            side = min(sh * 0.24, sw * 0.38)
        case .minimal, .classic:
            side = min(sw * 0.86, sh * (style == .minimal ? 0.55 : 0.60))
        case .one:
            side = min(sw * 0.86, sh * 0.55, sh - deck - (stacked ? 50 : 80))
        }
        lyricSize = min(56, max(24, min(details.width * 0.069, details.height * 0.074)))
    }
}
