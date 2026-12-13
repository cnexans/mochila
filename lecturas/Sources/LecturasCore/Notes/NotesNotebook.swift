import Foundation
import CryptoKit
@_spi(Lecturas) import LibretaCore

/// The reference shown on a sheet and stored in `sheets.ref_json` / `ref_label` (docs/SPEC.md «Data model» Notes
/// sheets, «Notes» Reference, D20).
public struct SheetReference: Hashable, Sendable {
    public var json: JSONValue
    /// «p. 47» / «p. xii» (PDF, the page label) or «Cap. 7 · La peste del insomnio» (EPUB, `Format.chapterLabel`).
    public var label: String
    /// `sheets.position`: the page (PDF) or progression × 1e6 (EPUB).
    public var position: Double

    /// A PDF page (1-based): label through the book's page labels (D20).
    public static func pdf(page: Int, pageLabels: JSONValue?) -> SheetReference {
        SheetReference(json: .object(["kind": .string("pdf"), "page": .int(page)]), label: Format.pageLabel(page, ranges: pageLabels),
                       position: Double(page))
    }

    /// An EPUB chapter (the title of the TOC entry containing the reading position). The label is the chapter label's
    /// full form (≤ 80 scalars); `progression` (0…1) orders the sheet.
    public static func epub(spine: Int, chapter: String, progression: Double = 0) -> SheetReference {
        let label = Format.chapterLabel(chapter).full
        return SheetReference(json: .object(["kind": .string("epub"), "spine": .int(spine), "chapter": .string(label)]), label: label,
                              position: progression.clamped(0, 1) * 1_000_000)
    }

    /// The reference of an EPUB position: its TOC chapter, nil (no reference: the sheet has no chip) when the
    /// position is in no TOC entry.
    public static func epub(_ library: Library, bookId: String, locator: Locator) throws -> SheetReference? {
        guard case .epub(let spine, _, _, let progression) = locator else { return nil }
        let entries = try BookOutline.read(library: library, bookId: bookId)
        guard let chapter = BookOutline.chapter(entries, at: locator), !chapter.title.isEmpty else { return nil }
        return .epub(spine: spine, chapter: chapter.title, progression: progression)
    }

    /// The PDF page of a reference, nil otherwise.
    public var pdfPage: Int? { json["kind"]?.stringValue == "pdf" ? json["page"]?.intValue : nil }
}

/// The book's notes notebook on LibretaCore pages (docs/SPEC.md «Data model» Notes sheets, «Notes», D34–D39, D47).
///
/// Two stores, one protocol (D38): the Libreta page (and the notebook, for the first sheet) is written first, then the
/// `sheets` / `book_notebooks` rows; deletion is a soft `deleted_at` (undo banner) then a purge (row first, then
/// `purgePages` / `purgeNotebook`); `reconcile` repairs whatever a crash between the two writes left.
public enum NotesNotebook {
    /// The notebook id of a book: the first 10 bytes of sha256("lecturas-notebook:" + book sha256) as 80 bits, most
    /// significant first, 5 bits per character into LibretaCore's 32-letter alphabet (D47).
    public static func notebookId(bookSHA256: String) -> String {
        let digest = Array(SHA256.hash(data: Data("lecturas-notebook:\(bookSHA256)".utf8)))
        let alphabet = IDGenerator.alphabet
        var bits = 0, value = 0, out = ""
        for byte in digest {
            value = (value << 8) | Int(byte); bits += 8
            while bits >= 5 && out.count < 16 { out.append(alphabet[(value >> (bits - 5)) & 31]); bits -= 5 }
            if out.count == 16 { break }
        }
        return out
    }

    /// «Notas — <Título>» (Libreta's title rules: whitespace collapsed, ≤ 200 scalars).
    public static func title(_ book: Book) -> String { title(bookTitle: book.title) }

    public static func title(bookTitle: String) -> String {
        Titles.sanitize("Notas — \(bookTitle)") ?? "Notas"
    }

    /// The classic cover for the book's palette color (docs/SPEC.md «Libreta integration» Package).
    public static func cover(_ book: Book) -> CoverSpec { cover(bookTitle: book.title, colorId: book.cover.color) }

    public static func cover(bookTitle: String, colorId: String?) -> CoverSpec {
        let id = CoverPalette.color(title: bookTitle, colorId: colorId).id
        let design: CoverDesign
        switch id {
        case "verde", "oliva": design = .classicGreen
        case "azul", "marino": design = .classicBlue
        case "terracota", "granate": design = .classicRed
        case "ocre": design = .classicMustard
        case "ciruela": design = .classicPink
        default: design = .classicGray
        }
        return CoverSpec(design: design)
    }

    public enum Paper: String, Hashable, Sendable, CaseIterable {
        case rayado, cuadriculado, liso

        public var template: PaperTemplate {
            switch self {
            case .rayado: return .ruledMedium
            case .cuadriculado: return .grid5
            case .liso: return .blank
            }
        }

        /// «Rayado» / «Cuadriculado» / «Liso».
        public var displayName: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

        public init?(template: PaperTemplate) {
            guard let p = Paper.allCases.first(where: { $0.template == template }) else { return nil }
            self = p
        }
    }

    /// Sheet sides are clamped to Libreta's custom paper range.
    public static let minSide = 200.0
    public static let maxSide = 2000.0
    /// EPUB sheets: A5 portrait.
    public static let epubSize = Size(width: 419.53, height: 595.28)
    /// Calco offsets snap to 0 within this distance (D36).
    public static let calcoSnap = 8.0

    /// A PDF page size made a sheet size (D35): scaled uniformly so both sides fit 200…2000 pt when possible (then each
    /// side clamped), rounded to 0.01. Returns the size and the scale factor (1 when unchanged).
    public static func sheetSize(pageWidth w: Double, pageHeight h: Double) -> (size: Size, scale: Double) {
        guard w > 0, h > 0, w.isFinite, h.isFinite else { return (epubSize, 1) }
        var f = 1.0
        if max(w, h) > maxSide { f = maxSide / max(w, h) } else if min(w, h) < minSide { f = min(minSide / min(w, h), maxSide / max(w, h)) }
        func side(_ v: Double) -> Double { (min(max(v * f, minSide), maxSide) * 100).rounded() / 100 }
        return (Size(width: side(w), height: side(h)), f)
    }

    /// The paper of a new sheet: template, white, and the referenced PDF page's size (another PDF reference: page 1;
    /// EPUB: A5).
    public static func paperSpec(_ library: Library, book: Book, reference: SheetReference?, paper: Paper, letter: Bool = false) throws -> PaperSpec {
        if letter { return PaperSpec(template: paper.template, color: .white, width: 612, height: 792) }
        if book.format == .pdf {
            let page = reference?.pdfPage ?? 1
            let s = try PDFPageGeometry.size(library, book: book, page: page)
            let size = sheetSize(pageWidth: s.width, pageHeight: s.height).size
            return PaperSpec(template: paper.template, color: .white, width: size.width, height: size.height)
        }
        return PaperSpec(template: paper.template, color: .white, width: epubSize.width, height: epubSize.height)
    }

    /// The book's notebook id when it has one (`book_notebooks`).
    public static func storedNotebookId(_ library: Library, bookId: String) throws -> String? {
        try library.db.queryOne("SELECT notebook_id FROM book_notebooks WHERE book_id = ?", [bookId])?.string("notebook_id")
    }

    // MARK: Create

    /// Creates a sheet: a LibretaCore page of the book's notebook (created with the first sheet) inserted where its
    /// `position` puts it (after sheets of the same position), then its `sheets` row (D38). Optional plain `text` box
    /// and `randomStrokes` seeded ballpoint strokes (tests, `lecturas annotate sheet`).
    @discardableResult
    public static func createSheet(_ library: Library, bookId: String, reference: SheetReference?, paper: Paper = .rayado,
                                   text: String? = nil, randomStrokes: Int = 0, seed: UInt64 = 1, letter: Bool = false) throws -> Sheet {
        guard (0...10_000).contains(randomStrokes) else { throw LibretaError(.invalid, "--random entre 0 y 10000") }
        let book = try library.requireBook(bookId)
        if let page = reference?.pdfPage { try Annotations.checkPage(book, page) }
        let spec = try paperSpec(library, book: book, reference: reference, paper: paper, letter: letter)
        let position = reference?.position ?? 0
        let store = try library.notesStore()
        let nbId = notebookId(bookSHA256: book.sha256)
        // 1. The Libreta side.
        let page: Page
        if let nb = try store.notebook(nbId), nb.deletedAt == nil {
            let live = try library.db.query("SELECT page_id, position, created_at FROM sheets WHERE book_id = ? AND deleted_at IS NULL", [bookId])
            let existing = Set(try store.pages(notebookId: nbId).map(\.id))
            let next = live.filter { existing.contains($0.string("page_id") ?? "") && ($0.double("position") ?? 0) > position }
                .min { Library.annotationOrder(($0.double("position") ?? 0, $0.int64("created_at") ?? 0, $0.string("page_id") ?? ""),
                                               ($1.double("position") ?? 0, $1.int64("created_at") ?? 0, $1.string("page_id") ?? "")) }
            let at: PagePosition = next.flatMap { $0.string("page_id") }.map { .before($0) } ?? .end
            page = try store.insertPages(notebookId: nbId, at: at, specs: [(spec, .none)])[0]
        } else {
            if try store.notebook(nbId) != nil { try store.purgeNotebook(nbId) }
            page = try store.createNotebook(id: nbId, title: title(book), cover: cover(book), paper: spec).firstPage
        }
        var contents: [ElementContent] = []
        if let text, !text.isEmpty {
            let t = text.precomposedStringWithCanonicalMapping
            contents.append(.text(TextData(frame: Rect(x: 36, y: 36, w: max(40, spec.width - 72), h: 60), markdown: t, mode: .plain, size: 16)))
        }
        if randomStrokes > 0 {
            var rng = SeededRandom(seed: seed)
            for _ in 0..<randomStrokes {
                contents.append(try .stroke(StrokeStyle(tool: .ballpoint, color: Annotations.stickyInkColor, width: 2),
                                            points: rng.stroke(width: spec.width, height: spec.height)))
            }
        }
        if !contents.isEmpty { _ = try store.addElements(contents, pageId: page.id) }
        // 2. The Lecturas side.
        try library.write {
            try library.db.run("INSERT OR IGNORE INTO book_notebooks (book_id, notebook_id) VALUES (?, ?)", [bookId, nbId])
            try library.db.run("""
                INSERT INTO sheets (page_id, book_id, ref_json, ref_label, position, created_at) VALUES (?, ?, ?, ?, ?, ?)
                """, [page.id, bookId, reference.map { CanonicalJSON.string($0.json) }, reference?.label ?? "", position, library.now()])
            try mirrorText(library, store: store, pageId: page.id, bookId: bookId)
            try Annotations.bump(library, bookId)
        }
        return try requireSheet(library, page.id)
    }

    public static func requireSheet(_ library: Library, _ pageId: String, includeDeleted: Bool = false) throws -> Sheet {
        guard let r = try library.db.queryOne("SELECT book_id, deleted_at FROM sheets WHERE page_id = ?", [pageId]),
              let bookId = r.string("book_id"), includeDeleted || r.int64("deleted_at") == nil,
              let s = try library.db.query("SELECT * FROM sheets WHERE page_id = ?", [pageId]).first.map({ row in
                  Sheet(pageId: pageId, bookId: bookId, ref: row.string("ref_json").flatMap { try? JSONValue.parse($0) },
                        refLabel: row.string("ref_label") ?? "", position: row.double("position") ?? 0, createdAt: row.int64("created_at") ?? 0,
                        calcoDX: row.double("calco_dx") ?? 0, calcoDY: row.double("calco_dy") ?? 0)
              }) else {
            throw LibretaError(.notFound, "No hay ninguna hoja con id \(pageId)")
        }
        return s
    }

    // MARK: Delete (D38)

    /// Soft-deletes a sheet: hidden at once; `restoreSheet` (the banner's «Deshacer») brings it back; `purgeDeleted`
    /// removes it for good.
    public static func deleteSheet(_ library: Library, pageId: String) throws {
        try library.write {
            let s = try requireSheet(library, pageId)
            try library.db.run("UPDATE sheets SET deleted_at = ? WHERE page_id = ?", [library.now(), pageId])
            try library.db.run("DELETE FROM notes_fts WHERE kind = 'sheet' AND ref_id = ?", [pageId])
            try Annotations.bump(library, s.bookId)
        }
    }

    public static func restoreSheet(_ library: Library, pageId: String) throws {
        let s = try requireSheet(library, pageId, includeDeleted: true)
        try library.write {
            try library.db.run("UPDATE sheets SET deleted_at = NULL WHERE page_id = ?", [pageId])
            try Annotations.bump(library, s.bookId)
        }
        try? mirrorText(library, store: library.notesStore(), pageId: pageId, bookId: s.bookId)
    }

    /// Purges the soft-deleted sheets (of one book, or all): for each, the `sheets` row first, then the page — or the
    /// whole notebook when it was the book's last sheet (and the `book_notebooks` row). Returns the purged page ids.
    @discardableResult
    public static func purgeDeleted(_ library: Library, bookId: String? = nil) throws -> [String] {
        let rows = try library.db.query("SELECT page_id, book_id FROM sheets WHERE deleted_at IS NOT NULL" + (bookId == nil ? "" : " AND book_id = ?"),
                                        bookId.map { [$0] } ?? [])
        var out: [String] = []
        let byBook = Dictionary(grouping: rows, by: { $0.string("book_id") ?? "" })
        let store = try library.notesStore()
        for (book, list) in byBook.sorted(by: { $0.key < $1.key }) {
            let ids = list.compactMap { $0.string("page_id") }.sorted()
            let nbId = try storedNotebookId(library, bookId: book)
            let remaining = try library.write { () -> Int in
                for id in ids { try library.db.run("DELETE FROM sheets WHERE page_id = ?", [id]) }
                let n = try library.db.scalarInt("SELECT COUNT(*) FROM sheets WHERE book_id = ?", [book])
                if n == 0 { try library.db.run("DELETE FROM book_notebooks WHERE book_id = ?", [book]) }
                return n
            }
            if let nbId, try store.notebook(nbId) != nil {
                if remaining == 0 {
                    try store.purgeNotebook(nbId)
                } else {
                    let present = Set(try store.pages(notebookId: nbId, includeDeleted: true).map(\.id))
                    let gone = ids.filter(present.contains)
                    if !gone.isEmpty { try store.purgePages(gone) }
                }
            }
            out += ids
        }
        return out
    }

    // MARK: Content

    /// The elements of a sheet (z order).
    public static func elements(_ library: Library, pageId: String) throws -> [Element] {
        try library.notesStore().elements(pageId: pageId)
    }

    /// Number of elements on a sheet (0 when it cannot be read).
    public static func elementCount(_ library: Library, pageId: String) -> Int {
        (try? elements(library, pageId: pageId).count) ?? 0
    }

    /// Lowercase sha256 of the canonical JSON `{paper, background, elements:[{kind, data, stroke?}]}` in z order (no
    /// ids, no timestamps).
    public static func contentHash(_ library: Library, pageId: String) throws -> String {
        let store = try library.notesStore()
        let page = try store.requirePage(pageId)
        let els = try store.elements(pageId: pageId)
        return contentHash(paper: page.paper, background: page.background, elements: els)
    }

    static func contentHash(paper: PaperSpec, background: PageBackground, elements: [Element]) -> String {
        let list: [JSONValue] = elements.map { e in
            var o: [String: JSONValue] = ["kind": .string(e.content.kind.rawValue), "data": e.content.dataJSON]
            if let blob = e.content.strokeBlob { o["stroke"] = .string(blob.base64EncodedString()) }
            return .object(o)
        }
        let json: JSONValue = .object(["paper": paper.json, "background": background.json, "elements": .array(list)])
        return Hashing.sha256(CanonicalJSON.data(json))
    }

    /// `never` (no `sheet_sends` row), `sent` (the latest send has the current content hash) or `changed`.
    public static func sendState(_ library: Library, pageId: String) -> SheetSendState {
        guard let last = try? library.db.queryOne("""
            SELECT ss.content_hash FROM sheet_sends ss JOIN sends s ON s.id = ss.send_id WHERE ss.sheet_id = ?
            ORDER BY s.created_at DESC, s.id DESC LIMIT 1
            """, [pageId])?.string("content_hash") else { return .never }
        return (try? contentHash(library, pageId: pageId)) == last ? .sent : .changed
    }

    /// The «n nuevas desde el último envío» count: non-empty live sheets whose state is not `sent`.
    public static func unsentCount(_ library: Library, bookId: String) throws -> Int {
        try library.sheets(bookId: bookId).filter { elementCount(library, pageId: $0.pageId) > 0 && sendState(library, pageId: $0.pageId) != .sent }.count
    }

    /// The panel caption: «Van al cuaderno «Notas — X» en Libreta · n nuevas desde el último envío» / «… · Todo enviado».
    public static func sendCaption(_ library: Library, bookId: String) throws -> String {
        let book = try library.requireBook(bookId)
        let n = try unsentCount(library, bookId: bookId)
        let tail = n == 0 ? "Todo enviado" : (n == 1 ? "1 nueva desde el último envío" : "\(Format.number(n)) nuevas desde el último envío")
        return "Van al cuaderno «\(title(book))» en Libreta · \(tail)"
    }

    // MARK: Editing

    /// An operation log for editing the book's sheets (`scope: .elementsOnly`, D38: sheet add / delete / reorder are
    /// never undo steps). `sessionId`: `lecturas-mac`, `lecturas-ipad`, `lecturas-android` or `cli`.
    public static func operationLog(_ library: Library, bookId: String, sessionId: String) throws -> OperationLog {
        guard let nbId = try storedNotebookId(library, bookId: bookId) else {
            throw LibretaError(.notFound, "El libro todavía no tiene hojas de notas")
        }
        return try OperationLog(store: library.notesStore(), notebookId: nbId, sessionId: sessionId, scope: .elementsOnly)
    }

    /// After any change to a sheet's elements (the apps call it after each operation-log write): re-mirrors its text
    /// boxes into `notes_fts` (D39) and bumps the book.
    public static func sheetDidChange(_ library: Library, pageId: String) throws {
        let s = try requireSheet(library, pageId)
        try library.write {
            try mirrorText(library, store: library.notesStore(), pageId: pageId, bookId: s.bookId)
            try Annotations.bump(library, s.bookId)
        }
    }

    static func mirrorText(_ library: Library, store: LibretaStore, pageId: String, bookId: String) throws {
        let texts = try store.elements(pageId: pageId).compactMap { e -> String? in
            if case .text(let t) = e.content { return t.markdown }
            return nil
        }
        try Annotations.setFTS(library, bookId: bookId, kind: "sheet", refId: pageId, text: texts.joined(separator: "\n"))
    }

    /// Changes a sheet's paper template («⋯» menu; never moves content).
    public static func setPaper(_ library: Library, pageId: String, paper: Paper) throws {
        let s = try requireSheet(library, pageId)
        try library.notesStore().setPaper(PaperChange(template: paper.template), pageIds: [pageId])
        try library.write { try Annotations.bump(library, s.bookId) }
    }

    /// Stores the calco offset (page points), snapping each axis to 0 within 8 pt (D36). `(0, 0)` = «Alinear con la página».
    @discardableResult
    public static func setCalcoOffset(_ library: Library, pageId: String, dx: Double, dy: Double) throws -> Sheet {
        guard dx.isFinite, dy.isFinite, abs(dx) <= Limits.maxCoordinate, abs(dy) <= Limits.maxCoordinate else {
            throw LibretaError(.invalid, "Desplazamiento no válido")
        }
        func snap(_ v: Double) -> Double { abs(v) <= calcoSnap ? 0 : (v * 100).rounded() / 100 }
        try library.write {
            _ = try requireSheet(library, pageId)
            try library.db.run("UPDATE sheets SET calco_dx = ?, calco_dy = ? WHERE page_id = ?", [snap(dx), snap(dy), pageId])
        }
        return try requireSheet(library, pageId)
    }

    /// When a sheet is left (D34): a sheet without elements is discarded (soft delete + purge). True when discarded.
    @discardableResult
    public static func discardIfEmpty(_ library: Library, pageId: String) throws -> Bool {
        let s = try requireSheet(library, pageId)
        guard elementCount(library, pageId: pageId) == 0 else { return false }
        try deleteSheet(library, pageId: pageId)
        try purgeDeleted(library, bookId: s.bookId)
        return true
    }

    /// When a sheet was last edited: its page's or newest element's `updatedAt`.
    public static func lastEdited(_ library: Library, pageId: String) -> Int64 {
        guard let store = try? library.notesStore(), let page = try? store.page(pageId) else { return 0 }
        let els = (try? store.elements(pageId: pageId)) ?? []
        return max(page.updatedAt, els.map(\.updatedAt).max() ?? 0)
    }

    /// The sheet the panel shows when it opens (D34): the most recently edited live sheet whose reference is
    /// `reference` (same PDF page / EPUB chapter label), else the most recently edited sheet of the book; nil = a
    /// ghost at the current page. Ties: the later `createdAt`, then the larger id.
    public static func currentSheet(_ library: Library, bookId: String, reference: SheetReference?) throws -> Sheet? {
        let sheets = try library.sheets(bookId: bookId)
        func newest(_ list: [Sheet]) -> Sheet? {
            list.max { a, b in
                let (ea, eb) = (lastEdited(library, pageId: a.pageId), lastEdited(library, pageId: b.pageId))
                if ea != eb { return ea < eb }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.pageId.utf16.lexicographicallyPrecedes(b.pageId.utf16)
            }
        }
        if let reference, let hit = newest(sheets.filter { sameReference($0, reference) }) { return hit }
        return newest(sheets)
    }

    static func sameReference(_ s: Sheet, _ r: SheetReference) -> Bool {
        guard let ref = s.ref else { return false }
        if let p = r.pdfPage { return ref["kind"]?.stringValue == "pdf" && ref["page"]?.intValue == p }
        return ref["kind"]?.stringValue == "epub" && s.refLabel == r.label
    }

    /// Sheets whose reference is the PDF page `page`, most recently edited first (the calco's «Hoja 1 de 2 ‹ ›»).
    public static func sheets(_ library: Library, bookId: String, page: Int) throws -> [Sheet] {
        try library.sheets(bookId: bookId).filter { $0.ref?["kind"]?.stringValue == "pdf" && $0.ref?["page"]?.intValue == page }
            .sorted { lastEdited(library, pageId: $0.pageId) > lastEdited(library, pageId: $1.pageId) }
    }

    /// Whether the notebook's page order differs from the sheets' `position` order; with `repair`, re-aligns it.
    @discardableResult
    static func realignOrder(_ library: Library, store: LibretaStore, notebookId: String, bookId: String, repair: Bool) throws -> Bool {
        let pages = try store.pages(notebookId: notebookId).map(\.id)
        let present = Set(pages)
        let wanted = try library.sheets(bookId: bookId).map(\.pageId).filter(present.contains)
        let current = pages.filter(Set(wanted).contains)
        guard wanted != current else { return false }
        if repair {
            var previous: String?
            for id in wanted {
                try store.movePages([id], to: previous.map { .after($0) } ?? .start)
                previous = id
            }
        }
        return true
    }

    // MARK: Reconcile (D38.4)

    /// Repairs (with `repair`) or only reports what an interrupted two-store write left: `sheets` rows without a page
    /// (deleted), live pages without a row (adopted: no reference, after the last sheet), notebooks without a
    /// `book_notebooks` row (purged), soft-deleted rows (purged), notebook page order ≠ `position` order (re-aligned);
    /// text boxes re-mirrored into `notes_fts` (D39). Returns the findings (`lecturas check`).
    @discardableResult
    public static func reconcile(_ library: Library, repair: Bool = true) throws -> [CheckProblem] {
        let fm = FileManager.default
        let hasStore = fm.fileExists(atPath: library.location.notesURL.appendingPathComponent("libreta.sqlite").path)
        let hasRows = try library.db.scalarInt("SELECT (SELECT COUNT(*) FROM sheets) + (SELECT COUNT(*) FROM book_notebooks)") > 0
        guard hasStore || hasRows else { return [] }
        var out: [CheckProblem] = []
        let store = try library.notesStore()
        // Soft-deleted rows.
        let deleted = try library.db.query("SELECT page_id, book_id FROM sheets WHERE deleted_at IS NOT NULL")
        for r in deleted {
            out.append(CheckProblem(kind: "sheet-deleted", message: "Hoja borrada sin eliminar", bookId: r.string("book_id")))
        }
        if repair && !deleted.isEmpty { try purgeDeleted(library) }
        let links = try library.db.query("SELECT book_id, notebook_id FROM book_notebooks")
        let linkedNotebooks = Set(links.compactMap { $0.string("notebook_id") })
        // Notebooks without a row.
        for nb in try (store.notebooks(.all) + store.notebooks(.trash)).map(\.notebook) where !linkedNotebooks.contains(nb.id) {
            out.append(CheckProblem(kind: "orphan-notebook", message: "Cuaderno de notas «\(nb.title)» sin libro"))
            if repair { try store.purgeNotebook(nb.id) }
        }
        for link in links {
            guard let bookId = link.string("book_id"), let nbId = link.string("notebook_id") else { continue }
            let pages = (try? store.pages(notebookId: nbId)) ?? []
            let pageIds = Set(pages.map(\.id))
            let rows = try library.db.query("SELECT page_id, deleted_at FROM sheets WHERE book_id = ?", [bookId])
            let rowIds = Set(rows.filter { $0.int64("deleted_at") == nil }.compactMap { $0.string("page_id") })
            let anyRowIds = Set(rows.compactMap { $0.string("page_id") })
            // Rows without a page.
            for id in rowIds.subtracting(pageIds).sorted() {
                out.append(CheckProblem(kind: "sheet-missing-page", message: "Hoja \(id) sin página en el cuaderno", bookId: bookId))
                if repair { try library.write { try library.db.run("DELETE FROM sheets WHERE page_id = ?", [id])
                    try library.db.run("DELETE FROM notes_fts WHERE kind = 'sheet' AND ref_id = ?", [id]) } }
            }
            // Pages without a row (adopted).
            for p in pages where !anyRowIds.contains(p.id) {
                out.append(CheckProblem(kind: "sheet-orphan-page", message: "Página \(p.id) del cuaderno sin hoja", bookId: bookId))
                if repair {
                    try library.write {
                        let last = try library.db.queryOne("SELECT MAX(position) AS m FROM sheets WHERE book_id = ?", [bookId])?.double("m") ?? 0
                        try library.db.run("INSERT INTO sheets (page_id, book_id, ref_json, ref_label, position, created_at) VALUES (?, ?, NULL, '', ?, ?)",
                                           [p.id, bookId, last, library.now()])
                    }
                }
            }
            let rowCount = try library.db.scalarInt("SELECT COUNT(*) FROM sheets WHERE book_id = ?", [bookId])
            if pages.isEmpty || (repair && rowCount == 0) {
                if pages.isEmpty {
                    out.append(CheckProblem(kind: "sheet-missing-notebook", message: "El cuaderno de notas no está", bookId: bookId))
                }
                if repair {
                    try library.write {
                        try library.db.run("DELETE FROM sheets WHERE book_id = ?", [bookId])
                        try library.db.run("DELETE FROM book_notebooks WHERE book_id = ?", [bookId])
                    }
                    if try store.notebook(nbId) != nil { try store.purgeNotebook(nbId) }
                }
                continue
            }
            // Order.
            let wanted = try library.sheets(bookId: bookId).map(\.pageId).filter(pageIds.contains)
            if try realignOrder(library, store: store, notebookId: nbId, bookId: bookId, repair: repair) {
                out.append(CheckProblem(kind: "sheet-order", message: "El orden del cuaderno no sigue al libro", bookId: bookId))
            }
            if repair {
                try library.write {
                    for id in wanted { try mirrorText(library, store: store, pageId: id, bookId: bookId) }
                }
            }
        }
        return out
    }
}

/// Bridges the library half into the notes side.
public enum NotesHooks {
    /// Removes the book's notebook from the notes store when its book is purged (the rows go with the book).
    public static func purgeNotebook(_ library: Library, notebookId: String) throws {
        let store = try library.notesStore()
        if try store.notebook(notebookId) != nil { try store.purgeNotebook(notebookId) }
    }

    /// The book's notebook as `.libreta` bytes for `.lecturas` export (its live sheets' pages, `exportPages`
    /// without `append`), nil when the book has no sheets.
    public static func exportNotebook(_ library: Library, bookId: String) throws -> Data? {
        let sheets = try library.sheets(bookId: bookId)
        guard !sheets.isEmpty, let nbId = try NotesNotebook.storedNotebookId(library, bookId: bookId) else { return nil }
        let store = try library.notesStore()
        let present = Set(try store.pages(notebookId: nbId).map(\.id))
        let ids = sheets.map(\.pageId).filter(present.contains)
        guard !ids.isEmpty else { return nil }
        return try store.exportPages(notebookId: nbId, pageIds: ids)
    }

    /// Imports `notes.libreta` of a `.lecturas` into the book's notebook and writes the `sheets` rows. Ids are kept
    /// when free (`keepWhenFree`); `merge` adds only the sheets whose page ids the library does not have. A sheet row
    /// follows its page's new id; pages without a row in `sheets` are adopted by reconciliation rules (no reference).
    public static func importNotebook(_ library: Library, bookId: String, data: Data, sheets: [Sheet], merge: Bool) throws {
        let book = try library.requireBook(bookId)
        let store = try library.notesStore()
        let nbId = NotesNotebook.notebookId(bookSHA256: book.sha256)
        var archive = try JSONValue.parse(data)
        guard var pages = archive["pages"]?.arrayValue, !pages.isEmpty else { return }
        if merge {
            let known = Set(try library.db.query("SELECT page_id FROM sheets").compactMap { $0.string("page_id") })
            pages = try pages.filter { p in
                guard let id = p["id"]?.stringValue else { return false }
                let exists = try store.page(id) != nil
                return !known.contains(id) && !exists
            }
            guard !pages.isEmpty else { return }
            let keep = Set(pages.compactMap { $0["id"]?.stringValue })
            archive = archive.setting("pages", .array(pages))
            archive = archive.setting("elements", .array((archive["elements"]?.arrayValue ?? []).filter { keep.contains($0["pageId"]?.stringValue ?? "") }))
        }
        let filtered = CanonicalJSON.data(archive)
        var map: [String: String]
        if let nb = try store.notebook(nbId), nb.deletedAt == nil {
            map = try store.appendPages(fromArchive: filtered, into: nbId, idPolicy: .keepWhenFree)
        } else {
            if try store.notebook(nbId) != nil { try store.purgeNotebook(nbId) }
            // Imported under the book's deterministic id: the archive's notebook id is replaced first.
            let renamed = archive.setting("notebook", (archive["notebook"] ?? .object([:])).setting("id", .string(nbId))
                .setting("title", .string(NotesNotebook.title(book))))
            let r = try store.importNotebook(CanonicalJSON.data(renamed), idPolicy: .keepWhenFree)
            map = r.idMap
            if r.notebook.id != nbId {
                // The deterministic id was taken by something else: keep the import, linked under its own id.
                try library.write { try library.db.run("INSERT OR REPLACE INTO book_notebooks (book_id, notebook_id) VALUES (?, ?)", [bookId, r.notebook.id]) }
            }
        }
        let bySheet = Dictionary(sheets.map { ($0.pageId, $0) }, uniquingKeysWith: { a, _ in a })
        try library.write {
            try library.db.run("INSERT OR IGNORE INTO book_notebooks (book_id, notebook_id) VALUES (?, ?)", [bookId, nbId])
            let last = try library.db.queryOne("SELECT MAX(position) AS m FROM sheets WHERE book_id = ?", [bookId])?.double("m") ?? 0
            for p in pages {
                guard let oldId = p["id"]?.stringValue, let newId = map[oldId] else { continue }
                let s = bySheet[oldId]
                try library.db.run("""
                    INSERT OR IGNORE INTO sheets (page_id, book_id, ref_json, ref_label, position, created_at, calco_dx, calco_dy)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, [newId, bookId, s?.ref.map { CanonicalJSON.string($0) }, s?.refLabel ?? "", s?.position ?? last,
                          s?.createdAt ?? library.now(), s?.calcoDX ?? 0, s?.calcoDY ?? 0])
                try NotesNotebook.mirrorText(library, store: store, pageId: newId, bookId: bookId)
            }
        }
        // Merged pages were appended at the end: re-align the order to `position`.
        if let linked = try NotesNotebook.storedNotebookId(library, bookId: bookId) {
            try NotesNotebook.realignOrder(library, store: store, notebookId: linked, bookId: bookId, repair: true)
        }
    }
}

extension JSONValue {
    /// A copy of an object with `key` set.
    func setting(_ key: String, _ value: JSONValue) -> JSONValue {
        var o = objectValue ?? [:]
        o[key] = value
        return .object(o)
    }
}
