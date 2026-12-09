import CoreGraphics
import LibretaCore

/// How a page stands out from the canvas behind it (docs/mockups: a soft page shadow): a shadow plus a hairline
/// border. In dark mode, and on «Negra» paper, the shadow cannot be seen against the dark canvas, so the border
/// carries the edge.
enum PageEdge {
    struct Style: Equatable {
        var border: CGColor
        var shadowOpacity: Double
    }

    static func style(paper: PaperColor, darkAppearance: Bool) -> Style {
        if paper == .black {
            return Style(border: CGColor(gray: 1, alpha: darkAppearance ? 0.24 : 0.12), shadowOpacity: darkAppearance ? 0.5 : 0.22)
        }
        if darkAppearance {
            return Style(border: CGColor(gray: 1, alpha: 0.16), shadowOpacity: 0.5)
        }
        return Style(border: CGColor(gray: 0, alpha: 0.10), shadowOpacity: 0.16)
    }
}

/// The text box editor's look over the page: the paper's own color (mostly opaque, so the rendered box under it
/// does not show through), never a fixed white that hides light ink on «Negra» paper.
enum TextEditorChrome {
    static let backgroundOpacity = 0.9

    static func background(paper: PaperColor) -> CGColor {
        CGDisplayListRenderer.cgColor(PaperPalette.colors(for: paper).paper, alpha: backgroundOpacity)
    }

    /// The caret and border: the accent blue, lighter on dark paper.
    static func accent(paper: PaperColor) -> CGColor {
        paper == .black ? CGColor(srgbRed: 0.48, green: 0.66, blue: 1, alpha: 1)
            : CGColor(srgbRed: 0x2B / 255.0, green: 0x59 / 255.0, blue: 0xC3 / 255.0, alpha: 1)
    }
}
