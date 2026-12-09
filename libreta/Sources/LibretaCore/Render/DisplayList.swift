import Foundation

// Owned by the Render part of the core (docs/SPEC.md "Rendering"; docs/CORE_API.md "Render").
// The display list is what every platform draws (CoreGraphics on Apple, Android Canvas): the core decides geometry,
// colors and order; platforms only rasterize. The Render owner may extend these types (keep them platform-neutral).

/// Text box to lay out and draw on the platform (Markdown rendering is platform-side; math comes pre-typeset as SVG
/// in `data.math`, drawn with `MathSVG.items`).
public struct TextBoxItem: Hashable, Sendable {
    public var elementId: String
    public var data: TextData

    public init(elementId: String, data: TextData) { self.elementId = elementId; self.data = data }
}

/// One drawing instruction, in page coordinates (points, origin top-left, y down).
public enum DisplayItem: Hashable, Sendable {
    /// A filled path (ink outlines, paper dots, cover shapes, math glyphs).
    case fill(VectorPath, Paint)
    /// A stroked path (paper rules and grids, cover details).
    case stroke(VectorPath, LineStyle)
    /// Page `pageIndex` of a PDF asset drawn into `rect` (vector on Apple, rasterized on Android).
    case pdfPage(assetId: String, pageIndex: Int, rect: Rect)
    /// An image asset drawn into `frame` rotated by `rotation` degrees about its center, showing `crop` (image px)
    /// or the whole image.
    case image(assetId: String, frame: Rect, rotation: Double, crop: Rect?)
    /// A text box (platform layout).
    case text(TextBoxItem)
    /// Cover / label text drawn with the system font (covers' title label).
    case label(text: String, frame: Rect, size: Double, color: RGBAColor, weight: Int)
    /// Items clipped to a path.
    case clipped(VectorPath, [DisplayItem])
}

/// Drawing layers of a page, in order.
public enum DisplayLayer: String, CaseIterable, Sendable {
    /// Paper color and template lines.
    case paper
    /// PDF page / image background.
    case background
    /// Highlighter strokes (multiply, below all ink).
    case highlighter
    /// Strokes, text boxes and images in z order.
    case content
}

/// A page (or cover) to draw.
public struct DisplayList: Hashable, Sendable {
    public var size: Size
    /// Paper fill.
    public var background: RGBAColor
    public var layers: [DisplayLayer: [DisplayItem]]

    public init(size: Size, background: RGBAColor, layers: [DisplayLayer: [DisplayItem]] = [:]) {
        self.size = size; self.background = background; self.layers = layers
    }

    /// All items in drawing order.
    public var items: [DisplayItem] { DisplayLayer.allCases.flatMap { layers[$0] ?? [] } }
}
