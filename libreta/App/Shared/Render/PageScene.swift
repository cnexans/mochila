import CoreGraphics
import Foundation
import ImageIO
import LibretaCore

/// Display items of one element, computed once (stroke outlines are the expensive part) and reused while the element
/// does not change.
struct ElementItems: @unchecked Sendable {
    let element: Element
    let items: [DisplayItem]
    let highlighter: Bool
}

/// Cache of `ElementItems` by element id. Not thread-safe: each render queue owns one.
final class ElementItemsCache {
    private var entries: [String: ElementItems] = [:]

    func items(for element: Element) -> ElementItems {
        if let e = entries[element.id], e.element == element { return e }
        let (items, highlighter) = PageRenderer.items(for: element)
        let e = ElementItems(element: element, items: items, highlighter: highlighter)
        entries[element.id] = e
        return e
    }

    func forget(_ ids: some Sequence<String>) { for id in ids { entries[id] = nil } }
    func removeAll() { entries.removeAll() }
    var count: Int { entries.count }
}

/// What a page looks like: the core's display list (`PageRenderer` semantics) assembled from cached element items,
/// optionally culled to a rectangle and without some elements (the ones being edited, moved or erased).
enum PageScene {
    static func displayList(page: Page, elements: [Element], cache: ElementItemsCache, excluded: Set<String> = [],
                            visibleRect: Rect? = nil, includePaper: Bool = true) -> DisplayList {
        let colors = PaperPalette.colors(for: page.paper.color)
        let size = page.paper.pageSize
        var list = DisplayList(size: size, background: colors.paper)
        // A tile (`visibleRect`) only gets the rules and dots that reach it (the core's tile culling).
        if includePaper { list.layers[.paper] = PaperGeometry.items(for: page.paper, visibleRect: visibleRect) }
        let r = Rect(x: 0, y: 0, w: size.width, h: size.height)
        switch page.background {
        case .none: break
        case .pdf(let assetId, let index): list.layers[.background] = [.pdfPage(assetId: assetId, pageIndex: index, rect: r)]
        case .image(let assetId): list.layers[.background] = [.image(assetId: assetId, frame: r, rotation: 0, crop: nil)]
        }
        var highlighter: [DisplayItem] = []
        var content: [DisplayItem] = []
        for e in elements {
            if excluded.contains(e.id) { continue }
            if let v = visibleRect, !e.bounds.intersects(v) { continue }
            let items = cache.items(for: e)
            if items.highlighter { highlighter += items.items } else { content += items.items }
        }
        if !highlighter.isEmpty { list.layers[.highlighter] = highlighter }
        if !content.isEmpty { list.layers[.content] = content }
        return list
    }

    /// Only the given elements (selection previews, the pasteboard PNG): no paper, transparent background.
    static func elementsList(size: Size, elements: [Element], cache: ElementItemsCache) -> DisplayList {
        var list = DisplayList(size: size, background: .clear)
        var highlighter: [DisplayItem] = []
        var content: [DisplayItem] = []
        for e in elements {
            let items = cache.items(for: e)
            if items.highlighter { highlighter += items.items } else { content += items.items }
        }
        if !highlighter.isEmpty { list.layers[.highlighter] = highlighter }
        if !content.isEmpty { list.layers[.content] = content }
        return list
    }
}

/// Rasterizes display lists into bitmaps (sRGB, premultiplied, origin top-left in page points).
enum PageRasterizer {
    /// Largest bitmap the editor asks for, in pixels (larger requests are scaled down).
    static let maxPixels = 24_000_000.0

    /// Renders `rect` (page points; nil = the whole page) of `list` at `scale` pixels per point.
    static func render(_ list: DisplayList, rect: Rect? = nil, scale requested: Double, renderer: CGDisplayListRenderer,
                       opaque: Bool = true) -> CGImage? {
        let area = rect ?? Rect(x: 0, y: 0, w: list.size.width, h: list.size.height)
        guard area.w > 0, area.h > 0, requested > 0, requested.isFinite else { return nil }
        var scale = requested
        let pixels = area.w * area.h * scale * scale
        if pixels > maxPixels { scale *= (maxPixels / pixels).squareRoot() }
        let w = max(1, Int((area.w * scale).rounded(.up)))
        let h = max(1, Int((area.h * scale).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        // y-down page coordinates: flip, scale, then move the area's origin to (0, 0).
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        ctx.translateBy(x: -CGFloat(area.x), y: -CGFloat(area.y))
        ctx.clip(to: CGRect(x: area.x, y: area.y, width: area.w, height: area.h))
        renderer.grainResolution = scale
        if opaque, list.background.a > 0 {
            ctx.setFillColor(CGDisplayListRenderer.cgColor(list.background))
            ctx.fill(CGRect(x: area.x, y: area.y, width: area.w, height: area.h))
        }
        renderer.draw(list, in: ctx, fillBackground: false)
        return ctx.makeImage()
    }

    /// PNG bytes of an image.
    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
