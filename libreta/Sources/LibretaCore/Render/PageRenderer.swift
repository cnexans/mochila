import Foundation

// Display lists of pages (docs/SPEC.md "Rendering"): paper geometry (PaperGeometry), PDF/image background, strokes
// as filled outlines (InkGeometry), text boxes, images. Math is cached SVG inside the text boxes (`TextData.math`):
// text drawers place it with `MathSVG.items`.

/// What to include in a page's display list.
public struct RenderOptions: Hashable, Sendable {
    public var includePaper: Bool
    public var includeBackground: Bool
    /// Elements left out (the wet stroke being drawn, a text box being edited, a lasso selection being dragged).
    public var excludedElementIds: Set<String>
    /// Only elements whose bounds intersect this rect (tiles); nil = whole page.
    public var visibleRect: Rect?

    public init(includePaper: Bool = true, includeBackground: Bool = true, excludedElementIds: Set<String> = [],
                visibleRect: Rect? = nil) {
        self.includePaper = includePaper; self.includeBackground = includeBackground
        self.excludedElementIds = excludedElementIds; self.visibleRect = visibleRect
    }

    public static let `default` = RenderOptions()
}

public enum PageRenderer {
    /// Display list of `page` with `elements` (bottom to top, as `LibretaStore.elements(pageId:)` returns them):
    ///
    /// - `size` = the paper's page size, `background` = the paper color.
    /// - paper layer: `PaperGeometry.items(for:visibleRect:)` (when `includePaper`; only what touches `visibleRect`).
    /// - background layer: a PDF background as `pdfPage` covering the page, an image background as `image` stretched
    ///   to the page (when `includeBackground`).
    /// - highlighter layer: the outlines of highlighter strokes (`InkOutline.layer == .highlighter`), z order.
    /// - content layer, z order: other strokes (one `fill` per outline path with the outline's paint), images
    ///   (`image` with frame, rotation, crop), text boxes (`text`).
    ///
    /// Elements in `excludedElementIds`, or whose bounds miss `visibleRect`, are left out. A stroke whose blob cannot
    /// be decoded is left out (the rest of the page still draws).
    public static func displayList(page: Page, elements: [Element], options: RenderOptions = .default) throws -> DisplayList {
        displayList(page: page, elements: elements, options: options, outline: { try? InkGeometry.outline(of: $0) ?? nil })
    }

    /// `displayList` with the stroke outlines given by `outline` (conformance replaces them with markers: outlines
    /// are pinned by the Ink fixtures).
    static func displayList(page: Page, elements: [Element], options: RenderOptions, outline: (Element) -> InkOutline?) -> DisplayList {
        let colors = PaperPalette.colors(for: page.paper.color)
        let size = page.paper.pageSize
        var list = DisplayList(size: size, background: colors.paper)
        if options.includePaper { list.layers[.paper] = PaperGeometry.items(for: page.paper, visibleRect: options.visibleRect) }
        if options.includeBackground {
            let r = Rect(x: 0, y: 0, w: size.width, h: size.height)
            switch page.background {
            case .none: break
            case .pdf(let assetId, let index): list.layers[.background] = [.pdfPage(assetId: assetId, pageIndex: index, rect: r)]
            case .image(let assetId): list.layers[.background] = [.image(assetId: assetId, frame: r, rotation: 0, crop: nil)]
            }
        }
        var highlighter: [DisplayItem] = []
        var content: [DisplayItem] = []
        for e in elements {
            if options.excludedElementIds.contains(e.id) { continue }
            if let v = options.visibleRect, !e.bounds.intersects(v) { continue }
            let items = Self.items(for: e, outline: outline)
            if items.highlighter { highlighter += items.items } else { content += items.items }
        }
        if !highlighter.isEmpty { list.layers[.highlighter] = highlighter }
        if !content.isEmpty { list.layers[.content] = content }
        return list
    }

    /// Display items of one element (`highlighter`: they belong to the highlighter layer).
    public static func items(for element: Element) -> (items: [DisplayItem], highlighter: Bool) {
        items(for: element, outline: { try? InkGeometry.outline(of: $0) ?? nil })
    }

    static func items(for element: Element, outline: (Element) -> InkOutline?) -> (items: [DisplayItem], highlighter: Bool) {
        switch element.content {
        case .stroke:
            guard let outline = outline(element) else { return ([], false) }
            return (outline.paths.map { .fill($0, outline.paint) }, outline.layer == .highlighter)
        case .text(let t):
            return ([.text(TextBoxItem(elementId: element.id, data: t))], false)
        case .image(let img):
            return ([.image(assetId: img.assetId, frame: img.frame, rotation: img.rotation, crop: img.crop)], false)
        }
    }

    /// Display list of a stored page.
    public static func displayList(store: LibretaStore, pageId: String, options: RenderOptions = .default) throws -> DisplayList {
        let page = try store.requirePage(pageId)
        let elements: [Element]
        if let r = options.visibleRect {
            elements = try store.elements(pageId: pageId, intersecting: r)
        } else {
            elements = try store.elements(pageId: pageId)
        }
        return try displayList(page: page, elements: elements, options: options)
    }
}
