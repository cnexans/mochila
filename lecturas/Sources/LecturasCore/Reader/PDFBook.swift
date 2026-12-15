import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// A link on a PDF page for the reader (LibretaCore A5): its rectangle in displayed page space and where it goes.
public struct ReaderLink: Hashable, Sendable {
    public enum Target: Hashable, Sendable {
        /// A page of the book (1-based) and the point to show, if the link says it.
        case page(Int, x: Double?, y: Double?)
        /// An external address: shown with «Copiar enlace», never opened (no network).
        case uri(String)
        case unsupported
    }

    /// `[x, y, w, h]`.
    public var rect: [Double]
    public var target: Target

    public var json: JSONValue {
        var o: [String: JSONValue] = ["rect": .array(rect.map(JSONValue.number))]
        switch target {
        case let .page(p, x, y):
            o["page"] = .int(p)
            o["point"] = x.map { x in .array([.number(x), .number(y ?? 0)]) } ?? .null
        case .uri(let u): o["uri"] = .string(u)
        case .unsupported: o["unsupported"] = .bool(true)
        }
        return .object(o)
    }
}

/// An open PDF book for the reader: one CoreGraphics document and one extraction session (Lecturas' limits, D2), so
/// positioned text, search geometry and the outline are read from the same parse. Positioned pages are cached (the
/// last `cacheSize`). Not thread-safe: use one per reader (or per queue).
public final class PDFBook {
    public let document: CGPDFDocument
    public let session: PDFExtractionSession
    public var pageCount: Int { document.numberOfPages }
    public static let cacheSize = 12

    private var cache: [Int: PositionedText] = [:]
    private var order: [Int] = []
    private var outlineCache: [OutlineEntry]?
    private var labelsCache: [PDFPageLabelRange]?

    public init(document: CGPDFDocument) {
        self.document = document
        session = PDFTextExtractor.session(document: document, limits: .lecturas)
    }

    /// Some incremental PDF updates leave a stale linearization dictionary pointing
    /// at the old end of the file. Ignore that optional hint only on a second parse.
    static func withoutStaleHint(_ data: Data) -> Data? {
        let head = data.prefix(1024)
        guard let header = head.range(of: Data("%PDF-".utf8)),
              let marker = head.range(of: Data("/Linearized".utf8)),
              marker.lowerBound > header.lowerBound,
              let end = head.range(of: Data("endobj".utf8)), marker.upperBound < end.lowerBound else { return nil }
        let dictionary = String(decoding: head[marker.upperBound..<end.lowerBound], as: UTF8.self)
        guard let size = dictionary.range(of: #"/L\s+\d+"#, options: .regularExpression),
              let bytes = Int(dictionary[size].dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)),
              bytes > 0, bytes < data.count else { return nil }
        var copy = data
        copy[marker.lowerBound + 1] = 88 // Same byte length: existing xref offsets remain valid.
        return copy
    }

    static func openStored(_ url: URL) throws -> CGPDFDocument {
        do { return try PDFImporter.open(url: url, limits: Importer.pdfLimits) }
        catch let error as LibretaError where error.message == PDFImporter.notAPDF {
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= Importer.pdfLimits.maxBytes else { throw error }
            let bytes = try Data(contentsOf: url, options: .alwaysMapped)
            if let repaired = withoutStaleHint(bytes),
               let pdf = try? PDFImporter.open(repaired, limits: Importer.pdfLimits) { return pdf }
            // A URL-backed provider may resolve page objects differently from mapped data.
            guard bytes.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
                  let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked,
                  (1...Importer.pdfLimits.maxPages).contains(pdf.numberOfPages),
                  (1...pdf.numberOfPages).allSatisfy({ pdf.page(at: $0) != nil }) else { throw error }
            return pdf
        }
    }

    /// Opens a PDF file with Lecturas' limits (2 GiB, 10 000 pages).
    public convenience init(url: URL) throws {
        self.init(document: try Self.openStored(url))
    }

    /// Opens a stored PDF book of a library (`not_found` for unknown ids, `invalid` for EPUBs).
    public convenience init(library: Library, bookId: String) throws {
        let book = try library.requireBook(bookId)
        guard book.format == .pdf else { throw LibretaError(.invalid, "«\(book.title)» no es un PDF") }
        try self.init(url: library.location.bookURL(fileName: book.fileName))
    }

    /// The positioned text of page `page` (1-based): the indexed page text with one quad per UTF-16 unit. Empty out of
    /// range.
    public func positionedText(page: Int) -> PositionedText {
        if let hit = cache[page] {
            order.removeAll { $0 == page }
            order.append(page)
            return hit
        }
        let p = session.positioned(page - 1)
        let t = PositionedText(text: p.text, quads: p.quads)
        cache[page] = t
        order.append(page)
        if order.count > Self.cacheSize { cache[order.removeFirst()] = nil }
        return t
    }

    /// The plain text of a page (the same string `positionedText` has, without geometry).
    public func text(page: Int) -> String {
        if let hit = cache[page] { return hit.text }
        return session.text(page - 1)
    }

    /// Page size in displayed space (points, `/Rotate` applied), as Libreta reports it.
    public func pageSize(page: Int) -> (width: Double, height: Double) {
        guard let p = document.page(at: page) else { return (0, 0) }
        let s = PDFImporter.pageSize(p)
        return (s.width, s.height)
    }

    /// The outline (A4) as `OutlineEntry`s with PDF targets (1-based pages).
    public func outline() -> [OutlineEntry] {
        if let outlineCache { return outlineCache }
        func map(_ e: PDFOutlineEntry) -> OutlineEntry {
            OutlineEntry(title: e.title,
                         target: e.pageIndex.map { .pdf(page: $0 + 1, x: e.point?[0], y: e.point?[1]) },
                         level: e.level, children: e.children.map(map))
        }
        let o = PDFOutline.read(document: document).map(map)
        outlineCache = o
        return o
    }

    /// The links of a page (A5).
    public func links(page: Int) -> [ReaderLink] {
        PDFLinks.read(document: document, pageIndex: page - 1).map { l in
            let t: ReaderLink.Target
            switch l.target {
            case .page(let d): t = .page(d.pageIndex + 1, x: d.point?[0], y: d.point?[1])
            case .uri(let u): t = .uri(u)
            case .unsupported: t = .unsupported
            }
            return ReaderLink(rect: l.rect, target: t)
        }
    }

    /// The page label ranges (A6), empty when the book has none.
    public func pageLabelRanges() -> [PDFPageLabelRange] {
        if let labelsCache { return labelsCache }
        let r = PDFPageLabels.read(document: document)
        labelsCache = r
        return r
    }

    /// Stops any extraction in progress (from any thread); later calls give empty text.
    public func cancel() { session.cancel() }
}

#if DEBUG
extension Library {
    /// Install a verified reserialization of a failed PDF without changing the book ID or losing its source.
    public func installRepairedPDF(_ book: Book, from staged: URL, expected: String) throws {
        let original = location.bookURL(fileName: book.fileName)
        guard book.format == .pdf, book.textState == .failed, book.sha256 != expected,
              try Hashing.sha256(fileAt: original) == book.sha256,
              try Hashing.sha256(fileAt: staged) == expected,
              try PDFImporter.open(url: staged, limits: Importer.pdfLimits).numberOfPages == book.pageCount
        else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        let backup = location.root.appendingPathComponent("Recovered/\(UUID())")
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        let name = "restored-\(book.id).pdf"
        let new = location.bookURL(fileName: name)
        try fm.copyItem(at: staged, to: new)
        do {
            let bytes = try new.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try write {
                guard try requireBook(book.id).sha256 == book.sha256 else { throw CocoaError(.fileWriteUnknown) }
                try db.run("INSERT INTO files (sha256, format, file_name, name_key, byte_size, added_at) VALUES (?, 'pdf', ?, ?, ?, ?)",
                           [expected, name, TextKey.fileNameKey(name), bytes, now()])
                try db.run("UPDATE books SET file_sha256 = ?, updated_at = ? WHERE id = ?", [expected, now(), book.id])
                try db.run("DELETE FROM files WHERE sha256 = ?", [book.sha256])
            }
        } catch {
            try? fm.removeItem(at: new)
            throw error
        }
        try fm.moveItem(at: original, to: backup.appendingPathComponent(book.fileName))
    }
}
#endif
