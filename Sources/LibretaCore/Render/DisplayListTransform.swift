import Foundation

/// Display items moved / scaled (thumbnails, a page drawn as a cover). Paths are transformed exactly; rectangles
/// (PDF pages, images, text frames, labels) map to the bounding box of their transformed corners, so only
/// translations and scales keep them exact. Widths and font sizes scale by `AffineTransform.scaleFactor`.
public enum DisplayListTransform {
    public static func apply(_ t: AffineTransform, to item: DisplayItem) -> DisplayItem {
        let s = t.scaleFactor
        switch item {
        case .fill(let p, let paint):
            return .fill(path(p, t), paint)
        case .stroke(let p, let style):
            var st = style
            st.width *= s
            st.dash = st.dash.map { $0 * s }
            return .stroke(path(p, t), st)
        case .pdfPage(let assetId, let index, let r):
            return .pdfPage(assetId: assetId, pageIndex: index, rect: rect(r, t))
        case .image(let assetId, let frame, let rotation, let crop):
            return .image(assetId: assetId, frame: rect(frame, t), rotation: rotation, crop: crop)
        case .text(let item):
            var d = item.data
            d.frame = rect(d.frame, t)
            d.size *= s
            d.math = d.math.compactMap { MathSVG.rescaled($0, fontSize: d.size) }
            return .text(TextBoxItem(elementId: item.elementId, data: d))
        case .label(let text, let frame, let size, let color, let weight):
            return .label(text: text, frame: rect(frame, t), size: size * s, color: color, weight: weight)
        case .clipped(let p, let items):
            return .clipped(path(p, t), items.map { apply(t, to: $0) })
        }
    }

    public static func apply(_ t: AffineTransform, to list: DisplayList, size: Size) -> DisplayList {
        var out = DisplayList(size: size, background: list.background)
        for (layer, items) in list.layers { out.layers[layer] = items.map { apply(t, to: $0) } }
        return out
    }

    static func path(_ p: VectorPath, _ t: AffineTransform) -> VectorPath { MathSVG.transformed(p, t) }

    static func rect(_ r: Rect, _ t: AffineTransform) -> Rect {
        Rect.bounding([t.apply(Point(r.minX, r.minY)), t.apply(Point(r.maxX, r.minY)), t.apply(Point(r.maxX, r.maxY)),
                       t.apply(Point(r.minX, r.maxY))])!
    }
}
