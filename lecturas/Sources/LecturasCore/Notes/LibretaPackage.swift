import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// A written `.libreta` package or annotated PDF (docs/SPEC.md «Libreta integration», «Annotated PDF export»).
public struct ExportedPackage: Hashable, Sendable {
    /// One sheet carried by a package: what `recordSend` writes to `sheet_sends`.
    public struct SheetItem: Hashable, Sendable {
        public var sheetId: String
        public var contentHash: String
        public var key: String
    }

    public var url: URL
    public var bytes: Int64
    public var sha256: String
    /// Pages (packages) or annotations (annotated PDF) written.
    public var items: Int
    /// Packages: the send this package is (its id appears in `page:` and copy keys), `sheets` or `page`.
    public var sendId: String = ""
    public var kind: String = ""
    public var notebookKey: String = ""
    public var createdAt: Int64 = 0
    public var sheetItems: [SheetItem] = []
    /// Annotated PDF: true when written as an incremental update (byte-pinned path), false for the redraw fallback.
    public var incremental: Bool = false

    public var json: JSONValue {
        var o: [String: JSONValue] = ["path": .string(url.path), "bytes": .int64(bytes), "sha256": .string(sha256), "items": .int(items)]
        if !sendId.isEmpty {
            o["sendId"] = .string(sendId)
            o["kind"] = .string(kind)
            o["notebookKey"] = .string(notebookKey)
            o["keys"] = .array(sheetItems.map { .string($0.key) })
        }
        return .object(o)
    }
}

/// `.libreta` packages for Libreta and send tracking (docs/SPEC.md «Libreta integration», D40, D41).
public enum LibretaPackage {
    public enum Scope: Hashable, Sendable {
        /// «Enviar notas a Libreta»: every non-empty sheet with its stable key (D40: Libreta skips the keys it has).
        case changed
        /// Every non-empty sheet as a new copy (key + `:<send id>`; `--all`).
        case all
        /// Chosen sheets with their stable keys (D37, «Enviar a Libreta» of one sheet).
        case sheets([String])
        /// «Enviar otra copia» of chosen sheets (key + `:<send id>`).
        case copies([String])
        /// «Enviar página actual» of a PDF book (1-based page).
        case page(Int)
        /// «Enviar página actual» of an EPUB: the app's PNG of the screen page with its white 18 pt band on top already
        /// composed, `width` × `height` points (band included).
        case image(png: Data, width: Double, height: Double)
    }

    public enum Channel: String, Hashable, Sendable, CaseIterable {
        case openWith = "open-with", share, intent, file, cli
    }

    /// The reference element (D41): 300 × 16 pt, size 9, `#6B6863FF`.
    public static let referenceSize = Size(width: 300, height: 16)
    public static let referenceColor = "#6B6863FF"
    public static let referenceFontSize = 9.0
    /// The white band of page packages.
    public static let bandHeight = 18.0

    /// «lecturas-book:<book sha256>».
    public static func notebookKey(_ book: Book) -> String { "lecturas-book:\(book.sha256)" }

    /// «<Título> · p. 47», «<Título> · Cap. 7 · …», or the title alone.
    public static func referenceText(_ book: Book, label: String) -> String { referenceText(bookTitle: book.title, label: label) }

    /// Widest reference line (pt at size 9, measured with Inter Medium): 92 % of the 300 pt box, so the reference
    /// stays on one line inside the 18 pt band whatever font the receiver draws it with.
    public static let referenceMaxWidth = 276.0

    /// The reference on one line (Implementation decisions «References fit one line»): when it is wider than
    /// `referenceMaxWidth`, the title is cut at a cover cluster with «…» and the « · label» part is kept whole (the
    /// label alone is cut the same way when even «…» does not fit).
    public static func referenceText(bookTitle: String, label: String) -> String {
        let t = TextKey.collapse(bookTitle)
        let suffix = label.isEmpty ? "" : " · \(label)"
        func width(_ s: String) -> Double {
            CoverLayout.width(CoverClusters.split(s), CoverLayout.authorFont, size: referenceFontSize)
        }
        if width(t + suffix) <= referenceMaxWidth { return t + suffix }
        func cut(_ text: String, keeping tail: String) -> String? {
            var clusters = CoverClusters.split(text)
            while !clusters.isEmpty {
                clusters.removeLast()
                while clusters.last == " " { clusters.removeLast() }
                let candidate = clusters.joined() + "…" + tail
                if width(candidate) <= referenceMaxWidth { return candidate }
            }
            return nil
        }
        if let fitted = cut(t, keeping: suffix) { return fitted }
        return cut(t + suffix, keeping: "") ?? "…"
    }

    /// Where the apps write a package before handing it over: `tmp/outbox/«Notas — <Título>».libreta`.
    public static func outboxURL(_ library: Library, book: Book) throws -> URL {
        let dir = library.location.outboxURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(FileNaming.fit(FileNaming.sanitize(NotesNotebook.title(book)), ext: "libreta"))
    }

    /// The first corner (top-left, bottom-left, top-right, bottom-right) where the reference's rect meets no element's
    /// bounds; none free → top-left (D41).
    public static func referenceOrigin(pageWidth w: Double, pageHeight h: Double, elementBounds: [Rect]) -> (x: Double, y: Double) {
        let corners = [(12.0, 6.0), (12.0, h - 22), (w - 312, 6.0), (w - 312, h - 22)]
        for (x, y) in corners {
            let r = Rect(x: x, y: y, w: referenceSize.width, h: referenceSize.height)
            if !elementBounds.contains(where: { intersects($0, r) }) { return (x, y) }
        }
        return corners[0]
    }

    static func intersects(_ a: Rect, _ b: Rect) -> Bool {
        a.x <= b.x + b.w && b.x <= a.x + a.w && a.y <= b.y + b.h && b.y <= a.y + a.h
    }

    /// A deterministic Libreta id: the first 10 bytes of sha256(`seed`) in LibretaCore's alphabet (as D47).
    static func derivedId(_ seed: String) -> String { NotesNotebook.notebookId(bookSHA256: "derived:" + seed) }

    /// The id of the next send of a book: derived from the book, the clock and the number of earlier sends, so the
    /// same library state and clock give the same package bytes in both cores.
    static func nextSendId(_ library: Library, book: Book, at time: Int64) throws -> String {
        let n = try library.db.scalarInt("SELECT COUNT(*) FROM sends WHERE book_id = ?", [book.id])
        return derivedId("send:\(book.sha256):\(time):\(n)")
    }

    // MARK: Export

    /// Writes the package to `url` (canonical; sheet packages byte-identical across cores for the same state and
    /// clock) and, with `record`, records the send with `channel` at once (the CLI; apps call `recordSend` after the
    /// hand-off). `invalid` «No hay hojas con contenido para enviar» when the scope selects no non-empty sheet.
    @discardableResult
    public static func export(_ library: Library, bookId: String, scope: Scope, to url: URL, record: Bool,
                              channel: Channel) throws -> ExportedPackage {
        let book = try library.requireBook(bookId)
        let time = library.now()
        let sendId = try nextSendId(library, book: book, at: time)
        let data: Data
        var pkg = ExportedPackage(url: url, bytes: 0, sha256: "", items: 0, sendId: sendId, notebookKey: notebookKey(book), createdAt: time)
        switch scope {
        case .page(let page):
            try Annotations.checkPage(book, page)
            let pdf = try composePagePDF(library, book: book, page: page)
            data = pagePackage(book: book, sendId: sendId, time: time, asset: pdf, mime: "application/pdf", pageIndex: 0,
                               size: Size(width: pdf.size.width, height: pdf.size.height), label: Format.pageLabel(page, ranges: book.pageLabels))
            pkg.kind = "page"; pkg.items = 1
        case .image(let png, let width, let height):
            guard png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw LibretaError(.invalid, "La imagen de la página no es PNG") }
            guard width >= NotesNotebook.minSide / 4, height > bandHeight, width <= NotesNotebook.maxSide, height <= NotesNotebook.maxSide else {
                throw LibretaError(.invalid, "Tamaño de página no válido")
            }
            data = pagePackage(book: book, sendId: sendId, time: time, asset: (png, Size(width: width, height: height)), mime: "image/png",
                               pageIndex: nil, size: Size(width: width, height: height), label: "")
            pkg.kind = "page"; pkg.items = 1
        default:
            let r = try sheetPackage(library, book: book, scope: scope, sendId: sendId, time: time)
            data = r.data
            pkg.kind = "sheets"; pkg.items = r.items.count; pkg.sheetItems = r.items
        }
        try writeAtomically(data, to: url)
        pkg.bytes = Int64(data.count)
        pkg.sha256 = Hashing.sha256(data)
        if record { try recordSend(library, bookId: bookId, package: pkg, scope: scope, channel: channel) }
        return pkg
    }

    /// Records a send after a successful hand-off (`sends`, and `sheet_sends` for sheet items whose sheet still
    /// exists). Recording the same package twice is a no-op.
    public static func recordSend(_ library: Library, bookId: String, package: ExportedPackage, scope: Scope, channel: Channel) throws {
        guard !package.sendId.isEmpty, ["sheets", "page", "book"].contains(package.kind) else {
            throw LibretaError(.invalid, "No es un paquete para Libreta")
        }
        try library.write {
            _ = try library.requireBook(bookId)
            guard try library.db.queryOne("SELECT 1 AS x FROM sends WHERE id = ?", [package.sendId]) == nil else { return }
            try library.db.run("""
                INSERT INTO sends (id, book_id, kind, channel, notebook_key, package_sha256, item_count, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, [package.sendId, bookId, package.kind, channel.rawValue, package.notebookKey, package.sha256, package.items, package.createdAt])
            for item in package.sheetItems {
                try library.db.run("""
                    INSERT OR IGNORE INTO sheet_sends (sheet_id, send_id, content_hash, item_key)
                    SELECT page_id, ?, ?, ? FROM sheets WHERE page_id = ?
                    """, [package.sendId, item.contentHash, item.key, item.sheetId])
            }
        }
    }

    /// The book's sends, newest first.
    public static func sends(_ library: Library, bookId: String) throws -> [JSONValue] {
        try library.db.query("SELECT * FROM sends WHERE book_id = ? ORDER BY created_at DESC, id DESC", [bookId]).map { r in
            .object(["id": .string(r.string("id") ?? ""), "kind": .string(r.string("kind") ?? ""), "channel": .string(r.string("channel") ?? ""),
                     "notebookKey": .string(r.string("notebook_key") ?? ""), "sha256": r.string("package_sha256").map(JSONValue.string) ?? .null,
                     "items": .int(r.int("item_count") ?? 0), "createdAt": .int64(r.int64("created_at") ?? 0)])
        }
    }

    // MARK: Sheet packages

    static func sheetPackage(_ library: Library, book: Book, scope: Scope, sendId: String,
                             time: Int64) throws -> (data: Data, items: [ExportedPackage.SheetItem]) {
        let all = try library.sheets(bookId: book.id)
        let chosen: [Sheet]
        var copy = false
        switch scope {
        case .changed: chosen = all
        case .all: chosen = all; copy = true
        case .sheets(let ids), .copies(let ids):
            for id in ids where !all.contains(where: { $0.pageId == id }) { throw LibretaError(.notFound, "No hay ninguna hoja con id \(id)") }
            chosen = all.filter { ids.contains($0.pageId) }
            if case .copies = scope { copy = true }
        default: chosen = []
        }
        guard let nbId = try NotesNotebook.storedNotebookId(library, bookId: book.id) else {
            throw LibretaError(.invalid, "No hay hojas con contenido para enviar")
        }
        let store = try library.notesStore()
        var items: [ExportedPackage.SheetItem] = []
        var pages: [(Sheet, Page, [Element])] = []
        for s in chosen {
            guard let page = try store.page(s.pageId), page.deletedAt == nil else { continue }
            let els = try store.elements(pageId: s.pageId)
            guard !els.isEmpty else { continue }
            let hash = NotesNotebook.contentHash(paper: page.paper, background: page.background, elements: els)
            var key = "sheet:\(s.pageId):\(hash.prefix(16))"
            if copy { key += ":\(sendId)" }
            items.append(.init(sheetId: s.pageId, contentHash: hash, key: key))
            pages.append((s, page, els))
        }
        guard !items.isEmpty else { throw LibretaError(.invalid, "No hay hojas con contenido para enviar") }
        let append = ArchiveAppend(notebookKey: notebookKey(book), title: NotesNotebook.title(book), source: "Lecturas",
                                   items: items.map { .init(pageId: $0.sheetId, key: $0.key) })
        var json = try JSONValue.parse(try store.exportPages(notebookId: nbId, pageIds: pages.map(\.1.id), append: append))
        // Notebook: deterministic id, title, cover, the first page's paper.
        let nb = (json["notebook"] ?? .object([:])).setting("id", .string(NotesNotebook.notebookId(bookSHA256: book.sha256)))
            .setting("title", .string(NotesNotebook.title(book))).setting("cover", NotesNotebook.cover(book).json)
            .setting("defaultPaper", pages[0].1.paper.json)
        json = json.setting("notebook", nb)
        // A reference text element on top of each page.
        var elements = json["elements"]?.arrayValue ?? []
        for (sheet, page, els) in pages {
            let origin = referenceOrigin(pageWidth: page.paper.width, pageHeight: page.paper.height, elementBounds: els.map(\.bounds))
            let topZ = els.map(\.zKey).max()
            elements.append(referenceElement(id: derivedId("ref:\(page.id):\(sendId)"), pageId: page.id, zKey: try SortKey.between(topZ, nil),
                                             origin: origin, text: referenceText(book, label: sheet.refLabel), time: time))
        }
        json = json.setting("elements", .array(elements))
        return (CanonicalJSON.data(json), items)
    }

    static func referenceElement(id: String, pageId: String, zKey: String, origin: (x: Double, y: Double), text: String, time: Int64) -> JSONValue {
        let data = TextData(frame: Rect(x: origin.x, y: origin.y, w: referenceSize.width, h: referenceSize.height), markdown: text,
                            mode: .plain, font: .system, size: referenceFontSize, color: referenceColor)
        return .object(["id": .string(id), "pageId": .string(pageId), "kind": .string("text"), "zKey": .string(zKey), "data": data.json,
                        "createdAt": .int64(time), "updatedAt": .int64(time)])
    }

    // MARK: Page packages

    /// A one-page package: a white page `size` with the asset as its background and the reference at (12, 4).
    static func pagePackage(book: Book, sendId: String, time: Int64, asset: (data: Data, size: Size), mime: String, pageIndex: Int?,
                            size: Size, label: String) -> Data {
        let assetId = Hashing.sha256(asset.data)
        let pageId = derivedId("page:\(sendId)")
        let paper = PaperSpec(template: .blank, color: .white, width: round2(size.width), height: round2(size.height))
        let background: PageBackground = pageIndex.map { .pdf(assetId: assetId, pageIndex: $0) } ?? .image(assetId: assetId)
        let page: JSONValue = .object(["id": .string(pageId), "sortKey": .string("a0"), "paper": paper.json, "background": background.json,
                                       "bookmarked": .bool(false), "createdAt": .int64(time), "updatedAt": .int64(time)])
        let reference = referenceElement(id: derivedId("ref:\(pageId):\(sendId)"), pageId: pageId, zKey: "a0", origin: (12, 4),
                                         text: referenceText(book, label: label), time: time)
        let append = ArchiveAppend(notebookKey: notebookKey(book), title: NotesNotebook.title(book), source: "Lecturas",
                                   items: [.init(pageId: pageId, key: "page:\(sendId)")])
        let json: JSONValue = .object([
            "format": .string("libreta"), "version": .int(1), "append": append.json,
            "assets": .array([.object(["id": .string(assetId), "mime": .string(mime), "data": .string(asset.data.base64EncodedString())])]),
            "notebook": .object(["id": .string(NotesNotebook.notebookId(bookSHA256: book.sha256)), "title": .string(NotesNotebook.title(book)),
                                 "cover": NotesNotebook.cover(book).json, "defaultPaper": paper.json,
                                 "createdAt": .int64(time), "updatedAt": .int64(time)]),
            "pages": .array([page]), "elements": .array([reference]),
        ])
        return CanonicalJSON.data(json)
    }

    /// The current PDF page as a one-page vector PDF 18 pt taller than the page (white band on top, page untouched
    /// below), drawn by CoreGraphics. Sizes over Libreta's 2000 pt are scaled down uniformly.
    static func composePagePDF(_ library: Library, book: Book, page: Int) throws -> (data: Data, size: Size) {
        let pdf = try PDFBook(library: library, bookId: book.id)
        guard let p = pdf.document.page(at: page) else { throw LibretaError(.invalid, "La página \(page) no se puede leer") }
        let s = pdf.pageSize(page: page)
        let fitted = NotesNotebook.sheetSize(pageWidth: s.width, pageHeight: s.height + bandHeight)
        let w = fitted.size.width, h = fitted.size.height
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: w, height: h)
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextCreator: "Lecturas"] as CFDictionary) else {
            throw LibretaError(.io, "No se pudo crear el PDF de la página")
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(box)
        let pageRect = CGRect(x: 0, y: 0, width: w, height: h - bandHeight * fitted.scale)
        ctx.saveGState()
        ctx.clip(to: pageRect)
        ctx.concatenate(p.getDrawingTransform(.cropBox, rect: pageRect, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(p)
        ctx.restoreGState()
        ctx.endPDFPage()
        ctx.closePDF()
        return (out as Data, Size(width: w, height: h))
    }

    static func writeAtomically(_ data: Data, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
    }
}
