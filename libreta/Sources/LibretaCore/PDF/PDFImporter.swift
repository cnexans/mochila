import Foundation
import CoreGraphics
import ImageIO

// PDF import (docs/SPEC.md "PDF"): new notebook from a PDF or pages inserted into a notebook; one page per PDF page
// with background `{pdf, assetId, pageIndex}`, size from the PDF; text extracted for search (PDFTextExtractor).

/// Limits of PDF import (docs/SPEC.md). The static constants are Libreta's own limits; an instance carries other
/// limits for `PDFImporter.open(_:limits:)` (A1 of «Core additions for Lecturas»: Lecturas opens books of up to 2 GiB
/// and 10 000 pages). Libreta's defaults and messages do not change.
public struct PDFLimits: Hashable, Sendable {
    public static let maxBytes = 500 * 1024 * 1024
    public static let maxPages = 2000

    /// Largest file accepted, in bytes.
    public var maxBytes: Int
    /// Most pages accepted by `inspect`; `open` checks that every page can be read only up to this count.
    public var maxPages: Int

    public init(maxBytes: Int, maxPages: Int) {
        self.maxBytes = maxBytes
        self.maxPages = maxPages
    }

    /// Libreta's limits (500 MB, 2000 pages).
    public static let libreta = PDFLimits(maxBytes: PDFLimits.maxBytes, maxPages: PDFLimits.maxPages)

    /// «El PDF supera el máximo de 500 MB» for Libreta's limits, else the same sentence with these limits.
    public var tooLargeMessage: String {
        self == .libreta ? PDFImporter.tooLarge : "El PDF supera el máximo de \(Self.describe(bytes: maxBytes))"
    }

    /// «El PDF tiene más de 2000 páginas» for Libreta's limits, else the same sentence with these limits.
    public var tooManyPagesMessage: String {
        self == .libreta ? PDFImporter.tooManyPages : "El PDF tiene más de \(maxPages) páginas"
    }

    /// «500 MB», «2 GB»: whole MB below 1 GiB (10^6 bytes, as Libreta's message), whole GB (2^30) from 1 GiB.
    static func describe(bytes: Int) -> String {
        if bytes >= 1 << 30, bytes % (1 << 30) == 0 { return "\(bytes >> 30) GB" }
        return "\(bytes / (1024 * 1024)) MB"
    }
}

/// What an import needs to know about a PDF.
public struct PDFInfo: Hashable, Sendable {
    public var pageCount: Int
    /// Document title from the Info dictionary when usable (`PDFImporter.usableTitle`).
    public var title: String?
    /// Page sizes in points: the crop box (the visible page, = the MediaBox when there is no CropBox) with the page
    /// rotation applied, rounded to 0.01 pt and clamped to 1…14 400 pt.
    public var pageSizes: [Size]
    public init(pageCount: Int, title: String?, pageSizes: [Size]) { self.pageCount = pageCount; self.title = title; self.pageSizes = pageSizes }

    public var json: JSONValue {
        .object(["pageCount": .int(pageCount), "title": title.map(JSONValue.string) ?? .null,
                 "pageSizes": .array(pageSizes.map { .array([.number($0.width), .number($0.height)]) })])
    }
}

/// Outcome of a PDF import.
public struct PDFImportResult: Hashable, Sendable {
    public var notebook: Notebook
    public var pages: [Page]
    public var asset: Asset
    public init(notebook: Notebook, pages: [Page], asset: Asset) { self.notebook = notebook; self.pages = pages; self.asset = asset }
}

public enum PDFImporter {
    public static let notAPDF = "El archivo no es un PDF que se pueda abrir"
    public static let encrypted = "El PDF está protegido con contraseña"
    public static let tooLarge = "El PDF supera el máximo de 500 MB"
    public static let tooManyPages = "El PDF tiene más de 2000 páginas"
    public static let noPages = "El PDF no tiene páginas"

    /// Opens PDF bytes with CoreGraphics. A PDF that only has an owner password (no password needed to open it) is
    /// unlocked with the empty password. Throws `invalid`: over 500 MB, not a PDF (`%PDF-` within the first 1024
    /// bytes, CoreGraphics opens it, and, with at most 2000 pages, every page can be read: a page tree with a cycle,
    /// a bad kid or a `/Count` above its leaves is refused rather than imported with blank pages), protected by a
    /// password. The Android core follows the same rules (conformance/pdf `malformed-*`).
    static func open(_ data: Data) throws -> CGPDFDocument {
        try open(data, limits: .libreta)
    }

    /// `open(_:)` with other limits (A1): the size check uses `limits.maxBytes`, the every-page-readable check runs up
    /// to `limits.maxPages`. Messages: `PDFLimits.tooLargeMessage`.
    @_spi(Lecturas) public static func open(_ data: Data, limits: PDFLimits) throws -> CGPDFDocument {
        guard data.count <= limits.maxBytes else { throw LibretaError(.invalid, limits.tooLargeMessage) }
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
              let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider) else {
            throw LibretaError(.invalid, notAPDF)
        }
        if doc.isEncrypted && !doc.isUnlocked { _ = doc.unlockWithPassword("") }
        guard doc.isUnlocked else { throw LibretaError(.invalid, encrypted) }
        let count = doc.numberOfPages
        if count <= limits.maxPages, count > 0 {
            for i in 1...count where doc.page(at: i) == nil { throw LibretaError(.invalid, notAPDF) }
        }
        return doc
    }

    /// Opens a PDF file without reading it whole (A1): the bytes are memory-mapped, so books larger than memory open
    /// (CoreGraphics pages them in as it reads). The size is checked from the file system first. Same rules and
    /// messages as `open(_:limits:)`; a file that cannot be read throws `io`.
    @_spi(Lecturas) public static func open(url: URL, limits: PDFLimits) throws -> CGPDFDocument {
        let size: Int
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { throw LibretaError(.invalid, notAPDF) }
            size = values.fileSize ?? 0
        } catch let e as LibretaError {
            throw e
        } catch {
            throw LibretaError(.io, "No se puede leer \(url.lastPathComponent): \(error.localizedDescription)")
        }
        guard size <= limits.maxBytes else { throw LibretaError(.invalid, limits.tooLargeMessage) }
        let data: Data
        do { data = try Data(contentsOf: url, options: .alwaysMapped) } catch {
            throw LibretaError(.io, "No se puede leer \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return try open(data, limits: limits)
    }

    /// Inspects PDF bytes. Throws `invalid` with a Spanish message: not a PDF, encrypted ("El PDF está protegido
    /// con contraseña"), over 500 MB or 2000 pages, no pages.
    public static func inspect(_ data: Data) throws -> PDFInfo {
        let doc = try open(data)
        return try inspect(document: doc)
    }

    static func inspect(document doc: CGPDFDocument) throws -> PDFInfo {
        try inspect(document: doc, limits: .libreta)
    }

    /// `inspect` with other limits (A0/A1): page count, usable title and page sizes; more than `limits.maxPages`
    /// pages throws `limits.tooManyPagesMessage`.
    @_spi(Lecturas) public static func inspect(document doc: CGPDFDocument, limits: PDFLimits) throws -> PDFInfo {
        let count = doc.numberOfPages
        guard count > 0 else { throw LibretaError(.invalid, noPages) }
        guard count <= limits.maxPages else { throw LibretaError(.invalid, limits.tooManyPagesMessage) }
        var sizes: [Size] = []
        sizes.reserveCapacity(count)
        for i in 1...count {
            guard let page = doc.page(at: i) else { throw LibretaError(.invalid, notAPDF) }
            sizes.append(pageSize(page))
        }
        var title: String?
        if let info = doc.info {
            var str: CGPDFStringRef?
            if CGPDFDictionaryGetString(info, "Title", &str), let str, let text = CGPDFStringCopyTextString(str) {
                title = usableTitle(text as String)
            }
        }
        return PDFInfo(pageCount: count, title: title, pageSizes: sizes)
    }

    /// Crop box with rotation applied, rounded to 0.01 pt, clamped to 1…14 400.
    @_spi(Lecturas) public static func pageSize(_ page: CGPDFPage) -> Size {
        let box = page.getBoxRect(.cropBox)
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let sideways = rotation == 90 || rotation == 270
        let w = Double(sideways ? box.height : box.width), h = Double(sideways ? box.width : box.height)
        func clamp(_ v: Double) -> Double { v.isFinite ? min(14_400, max(1, DisplayListJSON.round2(v))) : 1 }
        return Size(width: clamp(w), height: clamp(h))
    }

    /// Document-info titles that are leftovers of the authoring tool (lowercased).
    public static let junkTitles: Set<String> = [
        "untitled", "untitled document", "sin título", "sin titulo", "document", "documento", "title", "título", "titulo",
        "presentation", "powerpoint presentation", "presentación de powerpoint", "slide 1", "diapositiva 1", "none", "null",
        "unknown", "no title", "anonymous", "(anonymous)", "default",
    ]
    /// Prefixes of tool-generated titles (lowercased): `Microsoft Word - informe.docx`.
    public static let junkTitlePrefixes = ["microsoft word - ", "microsoft powerpoint - ", "microsoft excel - ", "untitled-", "untitled_"]
    /// Extensions of authoring files: a title ending in one is a file name.
    public static let documentExtensions: Set<String> = [
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "tex", "dvi", "ps", "eps", "pdf", "qxd", "qxp", "qrk", "indd",
        "pmd", "p65", "ppt", "pptx", "key", "pages", "xls", "xlsx", "wpd", "md", "htm", "html", "fm", "cdr", "ai", "psd",
    ]

    /// The document-info `Title` sanitized (`Titles.sanitize`) when it is a real title (Lienzo's rules); nil for junk:
    /// no letter or digit, `junkTitles`, `junkTitlePrefixes`, a name ending in `.<documentExtensions>`, or a single
    /// word ending in `.<ext>` (2–5 ASCII letters or digits, at least one letter: `main.tex`).
    public static func usableTitle(_ raw: String?) -> String? {
        guard let raw, let title = Titles.sanitize(raw),
              title.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        let lower = title.lowercased()
        if junkTitles.contains(lower) || junkTitlePrefixes.contains(where: { lower.hasPrefix($0) }) { return nil }
        if let dot = lower.lastIndex(of: ".") {
            let ext = lower[lower.index(after: dot)...]
            if documentExtensions.contains(String(ext)) { return nil }
            if !lower.contains(" "), (2...5).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
               ext.contains(where: { $0.isLetter }) { return nil }
        }
        return title
    }

    /// Notebook title of an imported PDF: its usable title, else the file name without its extension, else
    /// «Sin título».
    public static func notebookTitle(info: PDFInfo, fileName: String) -> String {
        if let t = info.title { return t }
        var stem = Substring((fileName as NSString).lastPathComponent)
        if let dot = stem.lastIndex(of: "."), dot != stem.startIndex { stem = stem[..<dot] }
        return Titles.sanitize(String(stem)) ?? Titles.untitledNotebook
    }

    // MARK: Thumbnail

    /// Longest side (px) of the cover thumbnail of an imported PDF.
    public static let thumbnailMaxPixels = 800

    /// Page `index` rendered on white as JPEG (0.85), longest side `maxPixels`, crop box and rotation applied; nil
    /// when the page does not fit `PDFBudget.canRender` or cannot be drawn.
    public static func thumbnail(document doc: CGPDFDocument, pageIndex: Int = 0, maxPixels: Int = thumbnailMaxPixels) -> Data? {
        guard let page = doc.page(at: pageIndex + 1), PDFBudget.canRender(page) else { return nil }
        let size = pageSize(page)
        let scale = Double(maxPixels) / max(size.width, size.height)
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGDisplayListRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(w) / size.width, y: -CGFloat(h) / size.height)
        CGDisplayListRenderer.drawPDFPage(page, in: Rect(x: 0, y: 0, w: size.width, h: size.height), context: ctx)
        guard let image = ctx.makeImage() else { return nil }
        return ImageEncoding.encode(image, format: .jpeg, quality: 0.85)
    }
}

enum ImageEncoding {
    static func encode(_ image: CGImage, format: PageImageFormat, quality: Double = 0.9) -> Data? {
        let out = NSMutableData()
        let type = format == .jpeg ? "public.jpeg" : "public.png"
        guard let dest = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

extension LibretaStore {
    /// New notebook from a PDF: title = the PDF's usable title or `fileName` without extension; cover = `photo` of
    /// the first page's thumbnail (the default cover when the page cannot be rendered); one page per PDF page with
    /// background `{pdf, assetId, pageIndex}` and a blank white paper of the page's size (also the notebook's
    /// default paper); PDF text indexed for search. One transaction (all or nothing).
    public func importPDF(_ data: Data, fileName: String, folderId: String? = nil) throws -> PDFImportResult {
        let doc = try PDFImporter.open(data)
        let info = try PDFImporter.inspect(document: doc)
        let texts = PDFTextExtractor.pageTexts(document: doc)
        let thumbnail = PDFImporter.thumbnail(document: doc)
        return try write {
            let asset = try storeAsset(data: data, mime: "application/pdf", pageCount: info.pageCount)
            var cover = CoverSpec.default
            if let thumbnail, let image = try? importImage(data: thumbnail) {
                cover = CoverSpec(design: .photo, color: "#3A3A3C", showTitle: false, imageAssetId: image.id)
            }
            let first = PaperSpec(template: .blank, color: .white, width: info.pageSizes[0].width, height: info.pageSizes[0].height)
            let n = try createNotebook(title: PDFImporter.notebookTitle(info: info, fileName: fileName), folderId: folderId,
                                       cover: cover, paper: first)
            let firstPage = try pages(notebookId: n.id)[0]
            try setBackground(.pdf(assetId: asset.id, pageIndex: 0), pageId: firstPage.id)
            var pages = [try requirePage(firstPage.id)]
            if info.pageCount > 1 {
                let specs = (1..<info.pageCount).map { i in
                    (PaperSpec(template: .blank, color: .white, width: info.pageSizes[i].width, height: info.pageSizes[i].height),
                     PageBackground.pdf(assetId: asset.id, pageIndex: i))
                }
                pages += try insertPages(notebookId: n.id, at: .end, specs: specs)
            }
            for (i, p) in pages.enumerated() where i < texts.count && !texts[i].isEmpty {
                try setPageText(p.id, text: texts[i])
            }
            return PDFImportResult(notebook: try requireNotebook(n.id), pages: pages, asset: asset)
        }
    }

    /// Inserts the pages of a PDF into an existing notebook at `position` (after the current page / at the end), with
    /// their text indexed. Returns the new pages in order. (Wrap in `OperationLog.perform(.pageAdd)` to make it
    /// undoable.)
    @discardableResult
    public func insertPDFPages(_ data: Data, notebookId: String, at position: PagePosition) throws -> [Page] {
        let doc = try PDFImporter.open(data)
        let info = try PDFImporter.inspect(document: doc)
        let texts = PDFTextExtractor.pageTexts(document: doc)
        return try write {
            _ = try requireNotebook(notebookId)
            let asset = try storeAsset(data: data, mime: "application/pdf", pageCount: info.pageCount)
            let specs = (0..<info.pageCount).map { i in
                (PaperSpec(template: .blank, color: .white, width: info.pageSizes[i].width, height: info.pageSizes[i].height),
                 PageBackground.pdf(assetId: asset.id, pageIndex: i))
            }
            let pages = try insertPages(notebookId: notebookId, at: position, specs: specs)
            for (i, p) in pages.enumerated() where i < texts.count && !texts[i].isEmpty {
                try setPageText(p.id, text: texts[i])
            }
            return pages
        }
    }
}
