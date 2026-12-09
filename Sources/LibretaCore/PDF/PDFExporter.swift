import Foundation
import CoreGraphics

// Export (docs/SPEC.md "PDF · Export"): PDF of a page / range / whole notebook with vector strokes, selectable text
// (through the text drawer) and vector math; PDF backgrounds embedded as vectors (CGPDFPage). PNG/JPEG of a page.

public enum PageImageFormat: String, CaseIterable, Sendable { case png, jpeg }

public enum PDFExporter {
    /// PDF bytes of the live pages of a notebook (`pageIds` nil = all, else those pages in notebook order; ids of
    /// other notebooks or trashed pages are `not_found`). Each PDF page has the page's size; text boxes and cover
    /// labels go through `textDrawer` (selectable text; left out when nil).
    public static func export(store: LibretaStore, notebookId: String, pageIds: [String]? = nil,
                              textDrawer: TextBoxDrawing? = TextBoxDrawers.standard) throws -> Data {
        let notebook = try store.requireNotebook(notebookId)
        var pages = try store.pages(notebookId: notebookId)
        if let ids = pageIds {
            let live = Set(pages.map(\.id))
            for id in ids where !live.contains(id) { throw LibretaError.notFound("la página", id) }
            let wanted = Set(ids)
            pages = pages.filter { wanted.contains($0.id) }
        }
        guard !pages.isEmpty else { throw LibretaError(.invalid, "No hay páginas para exportar") }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData) else { throw LibretaError(.io, "No se puede crear el PDF") }
        let info: [CFString: Any] = [kCGPDFContextCreator: "Libreta \(LibretaVersion.current)", kCGPDFContextTitle: notebook.title]
        var first = CGRect(x: 0, y: 0, width: pages[0].paper.width, height: pages[0].paper.height)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &first, info as CFDictionary) else {
            throw LibretaError(.io, "No se puede crear el PDF")
        }
        let assets = StoreDisplayListAssets(store: store)
        let renderer = CGDisplayListRenderer(assets: assets, textDrawer: textDrawer)
        renderer.grainResolution = 4
        for page in pages {
            let list = try PageRenderer.displayList(store: store, pageId: page.id)
            var box = CGRect(x: 0, y: 0, width: list.size.width, height: list.size.height)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: box.height)
            ctx.scaleBy(x: 1, y: -1)
            autoreleasepool { renderer.draw(Self.renderable(list, assets: assets), in: ctx) }
            ctx.restoreGState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return out as Data
    }

    /// The list without PDF backgrounds that do not fit `PDFBudget.canRender` (a hostile page is left blank rather
    /// than hanging the export).
    static func renderable(_ list: DisplayList, assets: StoreDisplayListAssets) -> DisplayList {
        guard let bg = list.layers[.background], !bg.isEmpty else { return list }
        var out = list
        out.layers[.background] = bg.filter { item in
            guard case .pdfPage(let assetId, let index, _) = item else { return true }
            return assets.renderablePDFPage(assetId: assetId, index: index) != nil
        }
        return out
    }
}

extension StoreDisplayListAssets {
    /// `pdfPage` when it fits `PDFBudget.canRender`, else nil.
    func renderablePDFPage(assetId: String, index: Int) -> CGPDFPage? {
        guard let page = pdfPage(assetId: assetId, index: index) else { return nil }
        return PDFBudget.canRender(page) ? page : nil
    }
}

public enum PageImageExporter {
    /// Largest bitmap exported (pixels): bigger requests are scaled down to fit.
    public static let maxPixels = 64_000_000

    /// A page rasterized at `scale` × (1 px per point) as PNG or JPEG (0.9). The scale is reduced when the bitmap
    /// would exceed `maxPixels`.
    public static func export(store: LibretaStore, pageId: String, format: PageImageFormat = .png, scale: Double = 2,
                              textDrawer: TextBoxDrawing? = TextBoxDrawers.standard) throws -> Data {
        let list = try PageRenderer.displayList(store: store, pageId: pageId)
        let assets = StoreDisplayListAssets(store: store)
        guard let image = render(PDFExporter.renderable(list, assets: assets), assets: assets, scale: scale,
                                 opaque: format == .jpeg, textDrawer: textDrawer),
              let data = ImageEncoding.encode(image, format: format, quality: 0.9) else {
            throw LibretaError(.io, "No se puede generar la imagen de la página")
        }
        return data
    }

    /// Rasterizes a display list (page or cover) at `scale` px per point. `opaque` drops the alpha channel (JPEG).
    public static func render(_ list: DisplayList, assets: DisplayListAssets?, scale requested: Double, opaque: Bool = false,
                              textDrawer: TextBoxDrawing? = TextBoxDrawers.standard) -> CGImage? {
        guard list.size.width > 0, list.size.height > 0, requested.isFinite, requested > 0 else { return nil }
        var scale = requested
        let px = list.size.width * list.size.height * scale * scale
        if px > Double(maxPixels) { scale *= (Double(maxPixels) / px).squareRoot() }
        let w = max(1, Int((list.size.width * scale).rounded())), h = max(1, Int((list.size.height * scale).rounded()))
        let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGDisplayListRenderer.sRGB, bitmapInfo: info) else { return nil }
        if opaque {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(w) / list.size.width, y: -CGFloat(h) / list.size.height)
        let renderer = CGDisplayListRenderer(assets: assets, textDrawer: textDrawer)
        renderer.grainResolution = scale
        renderer.draw(list, in: ctx)
        return ctx.makeImage()
    }

    /// PNG or JPEG (`quality`) bytes of an image.
    public static func encode(_ image: CGImage, format: PageImageFormat, quality: Double = 0.9) -> Data? {
        ImageEncoding.encode(image, format: format, quality: quality)
    }
}
