import Foundation
@_spi(Lecturas) import LibretaCore

extension AnnotationColor {
    /// Swatch / highlight color (docs/SPEC.md «Tools»): amarillo, verde, azul, rosa.
    public var highlightHex: String {
        switch self {
        case .yellow: return "#F5D547"
        case .green: return "#8BD17C"
        case .blue: return "#8DB8F2"
        case .pink: return "#F29BC1"
        }
    }

    /// Sticky-note card and icon colors (docs/SPEC.md «Data model» Sticky notes).
    public var stickyNoteHex: String {
        switch self {
        case .yellow: return "#FCE38A"
        case .blue: return "#CFE0FA"
        case .green: return "#D4EDC9"
        case .pink: return "#F9D3E3"
        }
    }

    public var stickyIconHex: String {
        switch self {
        case .yellow: return "#F5C451"
        case .blue: return "#8DB8F2"
        case .green: return "#8BD17C"
        case .pink: return "#F29BC1"
        }
    }

    /// Spanish name (accessibility: colors are never the only cue).
    public var displayName: String {
        switch self {
        case .yellow: return "Amarillo"
        case .green: return "Verde"
        case .blue: return "Azul"
        case .pink: return "Rosa"
        }
    }
}

/// Writes of the book's annotations (docs/SPEC.md «Tools», «Data model», D31, D32). Every call is one transaction:
/// validation like stored rows, `position` from the locator / anchor, `notes_fts` upkeep (highlight notes, sticky
/// text) and `books.updated_at`. Inside `AnnotationSession.perform` the calls of one gesture are one undo step.
/// Nothing is ever written into the PDF or the EPUB.
public enum Annotations {
    /// Longest sticky-note text (UTF-8 bytes).
    public static let maxStickyTextBytes = 64 * 1024
    /// Longest highlight note / bookmark name, in Unicode scalars.
    public static let maxNote = 4000
    public static let maxBookmarkName = 200
    /// Free highlighter widths (pt).
    public static let markerWidths: [Double] = [12, 18, 24]
    /// The marker eraser's radius (pt).
    public static let markerEraserRadius = 8.0
    /// The sticky ink canvas (D31): 226 pt wide, 170…1010 pt tall.
    public static let stickyCanvasWidth = 226.0
    public static let stickyCanvasMaxHeight = 1010.0
    /// Sticky ink: ballpoint `#1C1C1EFF`, 1.6 pt.
    public static let stickyInkColor = "#1C1C1EFF"
    public static let stickyInkWidth = 1.6

    // MARK: Shared

    static func book(_ library: Library, _ bookId: String) throws -> Book { try library.requireBook(bookId) }

    static func checkPage(_ book: Book, _ page: Int) throws {
        guard book.format == .pdf else { throw LibretaError(.invalid, "«\(book.title)» no es un PDF") }
        guard (1...max(1, book.pageCount)).contains(page) else {
            throw LibretaError(.invalid, "La página \(page) no existe (el libro tiene \(book.pageCount))")
        }
    }

    static func checkLocator(_ book: Book, _ locator: Locator) throws {
        switch locator {
        case .pdf(let page, _): try checkPage(book, page)
        case .epub:
            guard book.format == .epub else { throw LibretaError(.invalid, "«\(book.title)» no es un EPUB") }
        }
    }

    static func bump(_ library: Library, _ bookId: String) throws {
        try library.db.run("UPDATE books SET updated_at = max(updated_at, ?) WHERE id = ?", [library.now(), bookId])
    }

    static func setFTS(_ library: Library, bookId: String, kind: String, refId: String, text: String) throws {
        try library.db.run("DELETE FROM notes_fts WHERE kind = ? AND ref_id = ?", [kind, refId])
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try library.db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, ?, ?, ?)", [bookId, kind, refId, text])
        }
    }

    static func cleanNote(_ s: String) throws -> String {
        let t = s.precomposedStringWithCanonicalMapping
        guard t.unicodeScalars.count <= maxNote else { throw LibretaError(.invalid, "La nota es demasiado larga (máximo \(maxNote) caracteres)") }
        return t
    }

    // MARK: Bookmarks

    /// Adds a bookmark at `locator` (name «» = the page / chapter label is shown).
    @discardableResult
    public static func addBookmark(_ library: Library, bookId: String, locator: Locator, name: String = "") throws -> Bookmark {
        let id = IDGenerator.make()
        try library.write {
            let b = try book(library, bookId)
            try checkLocator(b, locator)
            try library.touchAnnotation(.bookmarks, id)
            let t = library.now()
            try library.db.run("""
                INSERT INTO bookmarks (id, book_id, locator_json, position, name, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, locator.jsonText, locator.position, MetadataRules.clean(name, max: maxBookmarkName), t, t])
            try bump(library, bookId)
        }
        return try requireBookmark(library, id)
    }

    public static func renameBookmark(_ library: Library, id: String, name: String) throws -> Bookmark {
        try library.write {
            let m = try requireBookmark(library, id)
            try library.touchAnnotation(.bookmarks, id)
            try library.db.run("UPDATE bookmarks SET name = ?, updated_at = ? WHERE id = ?",
                               [MetadataRules.clean(name, max: maxBookmarkName), library.now(), id])
            try bump(library, m.bookId)
        }
        return try requireBookmark(library, id)
    }

    public static func deleteBookmark(_ library: Library, id: String) throws {
        try library.write {
            let m = try requireBookmark(library, id)
            try library.touchAnnotation(.bookmarks, id)
            try library.db.run("DELETE FROM bookmarks WHERE id = ?", [id])
            try bump(library, m.bookId)
        }
    }

    /// The ribbon / «Marcar página» (⌘D) on a PDF page: removes the page's bookmarks when it has any (returns nil),
    /// else adds one (returns it).
    @discardableResult
    public static func toggleBookmark(_ library: Library, bookId: String, page: Int) throws -> Bookmark? {
        try library.write {
            let existing = try library.bookmarks(bookId: bookId).filter { $0.locator.page == page }
            if existing.isEmpty { return try addBookmark(library, bookId: bookId, locator: .pdf(page: page, y: nil)) }
            for m in existing { try deleteBookmark(library, id: m.id) }
            return nil
        }
    }

    public static func requireBookmark(_ library: Library, _ id: String) throws -> Bookmark {
        guard let r = try library.db.queryOne("SELECT book_id FROM bookmarks WHERE id = ?", [id]), let bookId = r.string("book_id"),
              let m = try library.bookmarks(bookId: bookId).first(where: { $0.id == id }) else {
            throw LibretaError(.notFound, "No hay ningún marcador con id \(id)")
        }
        return m
    }

    // MARK: Highlights

    /// A text highlight on a PDF page from a phrase: its first occurrence in the page's positioned text (exact match,
    /// UTF-16) is highlighted (D32 rules apply).
    @discardableResult
    public static func addHighlight(_ library: Library, bookId: String, page: Int, text: String,
                                    color: AnnotationColor = .yellow, note: String = "") throws -> Highlight {
        let b = try book(library, bookId)
        try checkPage(b, page)
        let positioned = try TextSelection.positionedText(library: library, bookId: bookId, page: page)
        guard let r = wholeWordRange(of: text, in: positioned.text) else {
            throw LibretaError(.notFound, "«\(text)» no está en la página \(page)")
        }
        return try addHighlight(library, bookId: bookId, page: page, range: r, color: color, note: note, positioned: positioned)
    }

    /// The first occurrence (UTF-16) of `needle` in `text` that starts and ends on word boundaries — a selection the
    /// reader could make (R3 extends selections to whole words): no word character (`TextSelection.isWord`) right
    /// before a needle that starts with one, nor right after a needle that ends with one.
    public static func wholeWordRange(of needle: String, in text: String) -> Range<Int>? {
        let n = Array(needle.utf16), h = Array(text.utf16)
        guard !n.isEmpty, n.count <= h.count else { return nil }
        func scalarBefore(_ i: Int) -> Unicode.Scalar? { i > 0 ? TextSelection.scalar(at: i - 1, in: h) : nil }
        func scalarAt(_ i: Int) -> Unicode.Scalar? { i < h.count ? TextSelection.scalar(at: i, in: h) : nil }
        let startsWord = TextSelection.scalar(at: 0, in: n).map(TextSelection.isWord) ?? false
        let endsWord = TextSelection.scalar(at: n.count - 1, in: n).map(TextSelection.isWord) ?? false
        var i = 0
        while i + n.count <= h.count {
            if h[i] == n[0], Array(h[i..<(i + n.count)]) == n {
                let okStart = !startsWord || !(scalarBefore(i).map(TextSelection.isWord) ?? false)
                let okEnd = !endsWord || !(scalarAt(i + n.count).map(TextSelection.isWord) ?? false)
                if okStart && okEnd { return i..<(i + n.count) }
            }
            i += 1
        }
        return nil
    }

    /// A text highlight on a PDF page from a UTF-16 range of its positioned text (the reader's selection,
    /// `TextSelection.range`), clamped to 4 000 characters. D32: over highlights of the same color it merges with
    /// them into one row (union range; notes joined with a line break, oldest first); over highlights of another
    /// color it takes over the overlapped text (inside: removed; partly overlapped: trimmed; split in the middle: the
    /// row keeps the left part and its note, a new row gets the right part). Returns the resulting highlight.
    @discardableResult
    public static func addHighlight(_ library: Library, bookId: String, page: Int, range: Range<Int>, color: AnnotationColor = .yellow,
                                    note: String = "", positioned: PositionedText? = nil) throws -> Highlight {
        let b = try book(library, bookId)
        try checkPage(b, page)
        let pt = try positioned ?? TextSelection.positionedText(library: library, bookId: bookId, page: page)
        let span = HighlightSpan.Source.pdf(page: page, text: pt)
        let clamped = span.clamp(range)
        guard !clamped.isEmpty else { throw LibretaError(.invalid, "No hay texto para resaltar") }
        return try applyTextHighlight(library, bookId: bookId, source: span, range: clamped, color: color, note: try cleanNote(note))
    }

    /// A highlight from a complete anchor: a `pdf-rect` (pages without text, the CLI's `--rect`), or an EPUB range from
    /// the paginator. EPUB highlights follow the D32 rules when the spine item's `textMap` is given (the core needs it
    /// to compare ranges); `progression` (0…1) orders them (`position` = progression × 1e6).
    @discardableResult
    public static func addHighlight(_ library: Library, bookId: String, anchor: HighlightAnchor, text: String,
                                    color: AnnotationColor = .yellow, note: String = "", progression: Double? = nil,
                                    textMap: EPUBTextMap? = nil) throws -> Highlight {
        let b = try book(library, bookId)
        let note = try cleanNote(note)
        switch anchor {
        case .pdfRect(let page, _):
            try checkPage(b, page)
            return try insertHighlight(library, bookId: bookId, anchor: anchor, position: Double(page), color: color, text: "", note: note)
        case .pdfText(let page, let start, let end, _, _, _, _):
            return try addHighlight(library, bookId: bookId, page: page, range: start..<end, color: color, note: note)
        case .epub(let spine, let start, let end, let exact, _, _):
            guard b.format == .epub else { throw LibretaError(.invalid, "«\(b.title)» no es un EPUB") }
            let position = (progression ?? 0).clamped(0, 1) * 1_000_000
            if let textMap, let s = HighlightSpan.offset(textMap, start), let e = HighlightSpan.offset(textMap, end), e > s {
                let source = HighlightSpan.Source.epub(spine: spine, map: textMap, position: position)
                return try applyTextHighlight(library, bookId: bookId, source: source, range: source.clamp(s..<e), color: color, note: note)
            }
            let shown = text.isEmpty ? exact : text
            guard shown.unicodeScalars.count <= HighlightAnchor.maxText else {
                throw LibretaError(.invalid, "Máximo \(HighlightAnchor.maxText) caracteres por resaltado")
            }
            return try insertHighlight(library, bookId: bookId, anchor: anchor, position: position, color: color, text: shown, note: note)
        }
    }

    /// Recolor and/or change the note of a highlight.
    @discardableResult
    public static func updateHighlight(_ library: Library, id: String, color: AnnotationColor?, note: String?) throws -> Highlight {
        try library.write {
            let h = try requireHighlight(library, id)
            try library.touchAnnotation(.highlights, id)
            let newNote = try note.map(cleanNote) ?? h.note
            try library.db.run("UPDATE highlights SET color = ?, note = ?, updated_at = ? WHERE id = ?",
                               [(color ?? h.color).rawValue, newNote, library.now(), id])
            try setFTS(library, bookId: h.bookId, kind: "highlight", refId: id, text: newNote)
            try bump(library, h.bookId)
        }
        return try requireHighlight(library, id)
    }

    public static func deleteHighlight(_ library: Library, id: String) throws {
        try library.write {
            let h = try requireHighlight(library, id)
            try library.touchAnnotation(.highlights, id)
            try library.db.run("DELETE FROM highlights WHERE id = ?", [id])
            try library.db.run("DELETE FROM notes_fts WHERE kind = 'highlight' AND ref_id = ?", [id])
            try bump(library, h.bookId)
        }
    }

    public static func requireHighlight(_ library: Library, _ id: String) throws -> Highlight {
        guard let r = try library.db.queryOne("SELECT book_id FROM highlights WHERE id = ?", [id]), let bookId = r.string("book_id"),
              let h = try library.highlights(bookId: bookId).first(where: { $0.id == id }) else {
            throw LibretaError(.notFound, "No hay ningún resaltado con id \(id)")
        }
        return h
    }

    static func insertHighlight(_ library: Library, bookId: String, anchor: HighlightAnchor, position: Double, color: AnnotationColor,
                                text: String, note: String, id: String = IDGenerator.make()) throws -> Highlight {
        try library.write {
            try library.touchAnnotation(.highlights, id)
            let t = library.now()
            try library.db.run("""
                INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, CanonicalJSON.string(anchor.json), position, color.rawValue, text, note, t, t])
            try setFTS(library, bookId: bookId, kind: "highlight", refId: id, text: note)
            try bump(library, bookId)
        }
        return try requireHighlight(library, id)
    }

    /// D32 for text ranges of one unit (PDF page or EPUB spine item).
    static func applyTextHighlight(_ library: Library, bookId: String, source: HighlightSpan.Source, range: Range<Int>,
                                   color: AnnotationColor, note: String) throws -> Highlight {
        try library.write {
            let existing = try library.highlights(bookId: bookId).compactMap { h -> (Highlight, Range<Int>)? in
                guard let r = source.range(of: h.anchor) else { return nil }
                return (h, r)
            }
            // Union with every same-color highlight it overlaps (repeated: the union may reach more of them).
            var union = range
            var merged: [Highlight] = []
            var changed = true
            while changed {
                changed = false
                for (h, r) in existing where h.color == color && !merged.contains(where: { $0.id == h.id }) && r.overlaps(union) {
                    union = min(union.lowerBound, r.lowerBound)..<max(union.upperBound, r.upperBound)
                    merged.append(h)
                    changed = true
                }
            }
            union = source.clamp(union)
            // Other colors give way.
            for (h, r) in existing where h.color != color && r.overlaps(union) {
                if r.lowerBound >= union.lowerBound && r.upperBound <= union.upperBound {
                    try deleteHighlight(library, id: h.id)
                } else if r.lowerBound < union.lowerBound && r.upperBound > union.upperBound {
                    try rewrite(library, h, source: source, range: r.lowerBound..<union.lowerBound)
                    _ = try insertHighlight(library, bookId: bookId, anchor: source.anchor(union.upperBound..<r.upperBound),
                                            position: source.position(union.upperBound), color: h.color,
                                            text: source.text(union.upperBound..<r.upperBound), note: "")
                } else if r.lowerBound < union.lowerBound {
                    try rewrite(library, h, source: source, range: r.lowerBound..<union.lowerBound)
                } else {
                    try rewrite(library, h, source: source, range: union.upperBound..<r.upperBound)
                }
            }
            guard let keep = merged.min(by: { ($0.createdAt, $0.id.utf16.lexicographicallyPrecedes($1.id.utf16) ? 0 : 1) <
                                               ($1.createdAt, $1.id.utf16.lexicographicallyPrecedes($0.id.utf16) ? 0 : 1) }) else {
                return try insertHighlight(library, bookId: bookId, anchor: source.anchor(union), position: source.position(union.lowerBound),
                                           color: color, text: source.text(union), note: note)
            }
            let ordered = merged.sorted { library.annotationPrecedes(($0.createdAt, $0.id), ($1.createdAt, $1.id)) }
            let notes = (ordered.map(\.note) + [note]).filter { !$0.isEmpty }
            for h in ordered where h.id != keep.id { try deleteHighlight(library, id: h.id) }
            try rewrite(library, keep, source: source, range: union, note: try cleanNote(notes.joined(separator: "\n")))
            return try requireHighlight(library, keep.id)
        }
    }

    static func rewrite(_ library: Library, _ h: Highlight, source: HighlightSpan.Source, range: Range<Int>, note: String? = nil) throws {
        try library.touchAnnotation(.highlights, h.id)
        let newNote = note ?? h.note
        try library.db.run("UPDATE highlights SET anchor_json = ?, position = ?, text = ?, note = ?, updated_at = ? WHERE id = ?",
                           [CanonicalJSON.string(source.anchor(range).json), source.position(range.lowerBound), source.text(range),
                            newNote, library.now(), h.id])
        try setFTS(library, bookId: h.bookId, kind: "highlight", refId: h.id, text: newNote)
        try bump(library, h.bookId)
    }

    // MARK: Free highlighter («Marcador libre»)

    /// The stored style of a marker stroke: LibretaCore's highlighter, color at alpha 0x59, width 12 / 18 / 24.
    public static func markerStyle(color: AnnotationColor, width: Double) throws -> StrokeStyle {
        guard markerWidths.contains(width) else { throw LibretaError(.invalid, "El ancho del marcador es 12, 18 o 24") }
        return StrokeStyle(tool: .highlighter, color: InkGeometry.storedColor(RGBAColor(hex: color.highlightHex)!, for: .highlighter), width: width)
    }

    /// One marker stroke on a PDF page (points in displayed page space).
    @discardableResult
    public static func addMarkerStroke(_ library: Library, bookId: String, page: Int, points: [StrokePoint],
                                       color: AnnotationColor = .yellow, width: Double = 18) throws -> MarkerStroke {
        let b = try book(library, bookId)
        try checkPage(b, page)
        return try insertMarker(library, bookId: bookId, anchor: .object(["kind": .string("pdf"), "page": .int(page)]),
                                position: Double(page), points: points, style: try markerStyle(color: color, width: width))
    }

    /// One marker stroke on an EPUB block: `block` = the path of the nearest block element, `blockWidth` its width in
    /// CSS px at drawing time; `points` relative to the block's top-left in CSS px × (1000 ÷ blockWidth).
    @discardableResult
    public static func addMarkerStroke(_ library: Library, bookId: String, spine: Int, block: [Int], blockWidth: Double, progression: Double,
                                       points: [StrokePoint], color: AnnotationColor = .yellow, width: Double = 18) throws -> MarkerStroke {
        let b = try book(library, bookId)
        guard b.format == .epub else { throw LibretaError(.invalid, "«\(b.title)» no es un EPUB") }
        guard spine >= 0, blockWidth > 0, blockWidth.isFinite, block.count <= Locator.maxPathDepth, block.allSatisfy({ $0 >= 0 }) else {
            throw LibretaError(.invalid, "Bloque del EPUB no válido")
        }
        let anchor: JSONValue = .object(["kind": .string("epub"), "spine": .int(spine), "block": .array(block.map(JSONValue.int)),
                                         "width": .number(round2(blockWidth))])
        return try insertMarker(library, bookId: bookId, anchor: anchor, position: progression.clamped(0, 1) * 1_000_000,
                                points: points, style: try markerStyle(color: color, width: width))
    }

    static func insertMarker(_ library: Library, bookId: String, anchor: JSONValue, position: Double, points: [StrokePoint],
                             style: StrokeStyle) throws -> MarkerStroke {
        guard !points.isEmpty else { throw LibretaError(.invalid, "El trazo no tiene puntos") }
        let content = try ElementContent.stroke(style, points: points)
        let bounds = try content.bounds()
        let id = IDGenerator.make()
        try library.write {
            try library.touchAnnotation(.markerStrokes, id)
            let t = library.now()
            try library.db.run("""
                INSERT INTO marker_strokes (id, book_id, anchor_json, position, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, CanonicalJSON.string(anchor), position, CanonicalJSON.string(style.json), content.strokeBlob ?? Data(),
                      bounds.minX, bounds.minY, bounds.maxX, bounds.maxY, t, t])
            try bump(library, bookId)
        }
        guard let m = try library.markerStrokes(bookId: bookId).first(where: { $0.id == id }) else {
            throw LibretaError(.database, "No se pudo leer el trazo guardado")
        }
        return m
    }

    /// `randomCount` seeded strokes on a page (tests, `lecturas annotate marker --random`): one transaction.
    public static func addMarkerStrokes(_ library: Library, bookId: String, page: Int, randomCount: Int, seed: UInt64) throws -> [MarkerStroke] {
        guard (1...10_000).contains(randomCount) else { throw LibretaError(.invalid, "--random entre 1 y 10000") }
        let b = try book(library, bookId)
        try checkPage(b, page)
        let size = try PDFPageGeometry.size(library, book: b, page: page)
        var rng = SeededRandom(seed: seed)
        let colors = AnnotationColor.allCases
        return try library.write {
            try (0..<randomCount).map { _ in
                let pts = rng.stroke(width: size.width, height: size.height)
                let color = colors[Int(rng.next() % UInt64(colors.count))]
                let width = markerWidths[Int(rng.next() % UInt64(markerWidths.count))]
                return try addMarkerStroke(library, bookId: bookId, page: page, points: pts, color: color, width: width)
            }
        }
    }

    public static func deleteMarkerStrokes(_ library: Library, ids: [String]) throws {
        try library.write {
            for id in ids {
                guard let r = try library.db.queryOne("SELECT book_id FROM marker_strokes WHERE id = ?", [id]), let bookId = r.string("book_id") else {
                    throw LibretaError(.notFound, "No hay ningún trazo con id \(id)")
                }
                try library.touchAnnotation(.markerStrokes, id)
                try library.db.run("DELETE FROM marker_strokes WHERE id = ?", [id])
                try bump(library, bookId)
            }
        }
    }

    /// «Borrador» of the free highlighter: removes the whole marker strokes of a PDF page the eraser path touches
    /// (LibretaCore's stroke eraser, radius 8 pt + the nib's reach). Returns the removed ids (one transaction).
    @discardableResult
    public static func eraseMarkerStrokes(_ library: Library, bookId: String, page: Int, path: [(x: Double, y: Double)],
                                          radius: Double = markerEraserRadius) throws -> [String] {
        let strokes = try markerStrokes(library, bookId: bookId, page: page)
        let elements = try strokes.map { m -> Element in
            let content = try ElementContent(kind: .stroke, data: m.style, strokeBlob: m.stroke)
            return Element(id: m.id, pageId: "marker", zKey: "a0", content: content, bounds: try content.bounds(), createdAt: 0, updatedAt: 0)
        }
        let result = try Eraser.erase(path: path.map { Point($0.x, $0.y) }, radius: radius, mode: .stroke, elements: elements)
        let ids = result.removedIds
        if !ids.isEmpty { try deleteMarkerStrokes(library, ids: ids) }
        return ids
    }

    /// The marker strokes of one PDF page.
    public static func markerStrokes(_ library: Library, bookId: String, page: Int) throws -> [MarkerStroke] {
        try library.markerStrokes(bookId: bookId).filter { $0.anchor["kind"]?.stringValue == "pdf" && $0.anchor["page"]?.intValue == page }
    }

    // MARK: Sticky notes

    /// A sticky note at a point of a PDF page (displayed page space, points).
    @discardableResult
    public static func addStickyNote(_ library: Library, bookId: String, page: Int, at point: (x: Double, y: Double),
                                     text: String = "", color: AnnotationColor = .yellow) throws -> StickyNote {
        let b = try book(library, bookId)
        try checkPage(b, page)
        guard point.x.isFinite, point.y.isFinite, abs(point.x) <= Limits.maxCoordinate, abs(point.y) <= Limits.maxCoordinate else {
            throw LibretaError(.invalid, "Punto fuera de la página")
        }
        let anchor: JSONValue = .object(["kind": .string("pdf"), "page": .int(page), "x": .number(round2(point.x)),
                                         "y": .number(round2(point.y)), "pinned": .bool(false)])
        return try insertSticky(library, bookId: bookId, anchor: anchor, position: Double(page), text: text, color: color)
    }

    /// A sticky note at an EPUB position (its icon sits in the right margin at that line).
    @discardableResult
    public static func addStickyNote(_ library: Library, bookId: String, at locator: Locator, text: String = "",
                                     color: AnnotationColor = .yellow) throws -> StickyNote {
        let b = try book(library, bookId)
        guard case .epub(let spine, let path, let offset, _) = locator else {
            guard case .pdf(let page, _) = locator else { throw LibretaError(.invalid, "Posición no válida") }
            return try addStickyNote(library, bookId: bookId, page: page, at: (36, 36), text: text, color: color)
        }
        try checkLocator(b, locator)
        let anchor: JSONValue = .object(["kind": .string("epub"), "spine": .int(spine), "path": .array(path.map(JSONValue.int)),
                                         "offset": .int(offset)])
        return try insertSticky(library, bookId: bookId, anchor: anchor, position: locator.position, text: text, color: color)
    }

    static func checkStickyText(_ text: String) throws -> String {
        let t = text.precomposedStringWithCanonicalMapping
        guard t.utf8.count <= maxStickyTextBytes else { throw LibretaError(.invalid, "La nota es demasiado larga (máximo 64 KB)") }
        return t
    }

    static func insertSticky(_ library: Library, bookId: String, anchor: JSONValue, position: Double, text: String,
                             color: AnnotationColor) throws -> StickyNote {
        let text = try checkStickyText(text)
        let id = IDGenerator.make()
        try library.write {
            try library.touchAnnotation(.stickyNotes, id)
            let t = library.now()
            try library.db.run("""
                INSERT INTO sticky_notes (id, book_id, anchor_json, position, color, text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, CanonicalJSON.string(anchor), position, color.rawValue, text, t, t])
            try setFTS(library, bookId: bookId, kind: "sticky", refId: id, text: text)
            try bump(library, bookId)
        }
        return try requireStickyNote(library, id)
    }

    /// Text and/or color of a sticky note.
    @discardableResult
    public static func updateStickyNote(_ library: Library, id: String, text: String?, color: AnnotationColor?) throws -> StickyNote {
        try library.write {
            let n = try requireStickyNote(library, id)
            let newText = try text.map(checkStickyText) ?? n.text
            try library.touchAnnotation(.stickyNotes, id)
            try library.db.run("UPDATE sticky_notes SET text = ?, color = ?, updated_at = ? WHERE id = ?",
                               [newText, (color ?? n.color).rawValue, library.now(), id])
            try setFTS(library, bookId: n.bookId, kind: "sticky", refId: id, text: newText)
            try bump(library, n.bookId)
        }
        return try requireStickyNote(library, id)
    }

    /// Drags a PDF sticky note's icon to `point` (then `pinned`: its icon stays where it was put).
    @discardableResult
    public static func moveStickyNote(_ library: Library, id: String, to point: (x: Double, y: Double)) throws -> StickyNote {
        try library.write {
            let n = try requireStickyNote(library, id)
            guard n.anchor["kind"]?.stringValue == "pdf", let page = n.anchor["page"]?.intValue else {
                throw LibretaError(.invalid, "Las notas de un EPUB siguen a su línea")
            }
            guard point.x.isFinite, point.y.isFinite, abs(point.x) <= Limits.maxCoordinate, abs(point.y) <= Limits.maxCoordinate else {
                throw LibretaError(.invalid, "Punto fuera de la página")
            }
            let anchor: JSONValue = .object(["kind": .string("pdf"), "page": .int(page), "x": .number(round2(point.x)),
                                             "y": .number(round2(point.y)), "pinned": .bool(true)])
            try library.touchAnnotation(.stickyNotes, id)
            try library.db.run("UPDATE sticky_notes SET anchor_json = ?, updated_at = ? WHERE id = ?",
                               [CanonicalJSON.string(anchor), library.now(), id])
            try bump(library, n.bookId)
        }
        return try requireStickyNote(library, id)
    }

    /// The default sticky ink style: ballpoint `#1C1C1EFF` 1.6 pt (or the pencil at the same color and width).
    public static func stickyInkStyle(pencil: Bool = false) -> StrokeStyle {
        StrokeStyle(tool: pencil ? .pencil : .ballpoint, color: stickyInkColor, width: stickyInkWidth)
    }

    /// Adds ink strokes to a sticky note (points in the note's 226 pt wide canvas, y 0…1010).
    @discardableResult
    public static func addStickyInk(_ library: Library, id: String, strokes: [[StrokePoint]], style: StrokeStyle? = nil) throws -> StickyNote {
        let style = style ?? stickyInkStyle()
        guard style.tool == .ballpoint || style.tool == .pencil else { throw LibretaError(.invalid, "La nota se escribe con bolígrafo o lápiz") }
        try library.write {
            let n = try requireStickyNote(library, id)
            try library.touchAnnotation(.stickyNotes, id)
            var z = (n.strokes.map(\.z).max() ?? -1) + 1
            for pts in strokes {
                guard !pts.isEmpty, pts.allSatisfy({ $0.x >= -1 && $0.x <= stickyCanvasWidth + 1 && $0.y >= -1 && $0.y <= stickyCanvasMaxHeight + 1 }) else {
                    throw LibretaError(.invalid, "El trazo sale de la nota")
                }
                let blob = try StrokeBlob.encode(pts)
                try library.db.run("INSERT INTO sticky_strokes (id, note_id, z, data_json, stroke_blob) VALUES (?, ?, ?, ?, ?)",
                                   [IDGenerator.make(), id, z, CanonicalJSON.string(style.json), blob])
                z += 1
            }
            try library.db.run("UPDATE sticky_notes SET updated_at = ? WHERE id = ?", [library.now(), id])
            try bump(library, n.bookId)
        }
        return try requireStickyNote(library, id)
    }

    /// Stroke eraser in the sticky's original coordinate space.
    public static func eraseStickyInk(_ library: Library, id: String, path: [Point], radius: Double) throws {
        guard !path.isEmpty else { return }
        let elements = try requireStickyNote(library, id).strokes.map { stroke -> Element in
            let content = try ElementContent(kind: .stroke, data: stroke.style, strokeBlob: stroke.stroke)
            return Element(id: stroke.id, pageId: id, zKey: "a0", content: content,
                           bounds: try content.bounds(), createdAt: 0, updatedAt: 0)
        }
        let ids = try Eraser.erase(path: path, radius: radius, mode: .stroke, elements: elements).removedIds
        if !ids.isEmpty { try removeStickyInk(library, id: id, strokeIds: ids) }
    }

    /// Removes ink strokes of a sticky note (the note's eraser).
    @discardableResult
    public static func removeStickyInk(_ library: Library, id: String, strokeIds: [String]) throws -> StickyNote {
        try library.write {
            let n = try requireStickyNote(library, id)
            try library.touchAnnotation(.stickyNotes, id)
            for s in strokeIds { try library.db.run("DELETE FROM sticky_strokes WHERE id = ? AND note_id = ?", [s, id]) }
            try library.db.run("UPDATE sticky_notes SET updated_at = ? WHERE id = ?", [library.now(), id])
            try bump(library, n.bookId)
        }
        return try requireStickyNote(library, id)
    }

    public static func deleteStickyNote(_ library: Library, id: String) throws {
        try library.write {
            let n = try requireStickyNote(library, id)
            try library.touchAnnotation(.stickyNotes, id)
            try library.db.run("DELETE FROM sticky_strokes WHERE note_id = ?", [id])
            try library.db.run("DELETE FROM sticky_notes WHERE id = ?", [id])
            try library.db.run("DELETE FROM notes_fts WHERE kind = 'sticky' AND ref_id = ?", [id])
            try bump(library, n.bookId)
        }
    }

    /// Closing a note (docs/SPEC.md «Tools»: «An empty note closed without content is deleted»). True when deleted.
    @discardableResult
    public static func closeStickyNote(_ library: Library, id: String) throws -> Bool {
        let n = try requireStickyNote(library, id)
        guard n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, n.strokes.isEmpty else { return false }
        try deleteStickyNote(library, id: id)
        return true
    }

    public static func requireStickyNote(_ library: Library, _ id: String) throws -> StickyNote {
        guard let r = try library.db.queryOne("SELECT book_id FROM sticky_notes WHERE id = ?", [id]), let bookId = r.string("book_id"),
              let n = try library.stickyNotes(bookId: bookId).first(where: { $0.id == id }) else {
            throw LibretaError(.notFound, "No hay ninguna nota adhesiva con id \(id)")
        }
        return n
    }
}

extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(Swift.max(self, lo), hi) }
}

extension Library {
    /// (createdAt, id) order used for «oldest first».
    func annotationPrecedes(_ a: (Int64, String), _ b: (Int64, String)) -> Bool {
        if a.0 != b.0 { return a.0 < b.0 }
        return a.1.utf16.lexicographicallyPrecedes(b.1.utf16)
    }
}

/// Text ranges of highlights within one unit (PDF page / EPUB spine item), for the D32 rules.
enum HighlightSpan {
    enum Source {
        case pdf(page: Int, text: PositionedText)
        case epub(spine: Int, map: EPUBTextMap, position: Double)

        var units: [UInt16] {
            switch self {
            case .pdf(_, let t): return Array(t.text.utf16)
            case .epub(_, let m, _): return Array(m.text.utf16)
            }
        }

        /// The range inside the text, not splitting surrogate pairs, at most 4 000 scalars.
        func clamp(_ r: Range<Int>) -> Range<Int> {
            let u = units
            var lo = Swift.max(0, Swift.min(r.lowerBound, u.count)), hi = Swift.max(lo, Swift.min(r.upperBound, u.count))
            if lo > 0, lo < u.count, UTF16.isTrailSurrogate(u[lo]) { lo -= 1 }
            if hi > 0, hi < u.count, UTF16.isTrailSurrogate(u[hi]) { hi += 1 }
            var scalars = 0, i = lo
            while i < hi {
                scalars += 1
                if scalars > HighlightAnchor.maxText { hi = i; break }
                i += UTF16.isLeadSurrogate(u[i]) && i + 1 < hi ? 2 : 1
            }
            return lo..<hi
        }

        func text(_ r: Range<Int>) -> String {
            let u = units
            return String(decoding: u[Swift.max(0, r.lowerBound)..<Swift.min(u.count, r.upperBound)], as: UTF16.self)
        }

        /// Up to 32 scalars before / after.
        func context(_ r: Range<Int>) -> (prefix: String, suffix: String) {
            let before = text(0..<r.lowerBound).unicodeScalars.suffix(HighlightAnchor.maxContext)
            let after = text(r.upperBound..<units.count).unicodeScalars.prefix(HighlightAnchor.maxContext)
            var p = String.UnicodeScalarView(); p.append(contentsOf: before)
            var s = String.UnicodeScalarView(); s.append(contentsOf: after)
            return (String(p), String(s))
        }

        func anchor(_ r: Range<Int>) -> HighlightAnchor {
            let (prefix, suffix) = context(r)
            switch self {
            case .pdf(let page, let t):
                return .pdfText(page: page, start: r.lowerBound, end: r.upperBound, exact: text(r), prefix: prefix, suffix: suffix,
                                quads: TextSelection.lineQuads(in: t, range: r))
            case .epub(let spine, let map, _):
                return .epub(spine: spine, start: HighlightSpan.point(map, r.lowerBound), end: HighlightSpan.point(map, r.upperBound),
                             exact: text(r), prefix: prefix, suffix: suffix)
            }
        }

        func position(_ start: Int) -> Double {
            switch self {
            case .pdf(let page, _): return Double(page) + Double(start) / 1_000_000
            case .epub(_, _, let position): return position
            }
        }

        /// The range of a stored highlight in this unit, nil for other units / kinds.
        func range(of anchor: HighlightAnchor) -> Range<Int>? {
            switch (self, anchor) {
            case let (.pdf(page, _), .pdfText(p, start, end, _, _, _, _)) where p == page && end > start:
                return start..<end
            case let (.epub(spine, map, _), .epub(s, start, end, _, _, _)) where s == spine:
                guard let a = HighlightSpan.offset(map, start), let b = HighlightSpan.offset(map, end), b > a else { return nil }
                return a..<b
            default:
                return nil
            }
        }
    }

    /// The spine-item offset of an EPUB point (its element's start + offset), nil when the path is unknown.
    static func offset(_ map: EPUBTextMap, _ p: EPUBPoint) -> Int? {
        guard let e = map.entries.first(where: { $0.path == p.path }), p.offset <= e.length else { return nil }
        return e.start + p.offset
    }

    /// The point of a spine-item offset: the deepest element containing it (the last such entry in document order).
    static func point(_ map: EPUBTextMap, _ offset: Int) -> EPUBPoint {
        guard let e = map.entries.last(where: { $0.start <= offset && offset <= $0.start + $0.length }) else {
            return EPUBPoint(path: [], offset: offset)
        }
        return EPUBPoint(path: e.path, offset: offset - e.start)
    }
}

/// Displayed sizes of a stored PDF book's pages (points, `/Rotate` applied).
enum PDFPageGeometry {
    static func size(_ library: Library, book: Book, page: Int) throws -> Size {
        let pdf = try PDFBook(library: library, bookId: book.id)
        let s = pdf.pageSize(page: page)
        guard s.width > 0, s.height > 0 else { throw LibretaError(.invalid, "La página \(page) no se puede leer") }
        return Size(width: s.width, height: s.height)
    }
}

/// SplitMix64: deterministic strokes for tests and `--random` (the same sequence in both cores for a seed).
struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }

    /// A wandering stroke of 20…59 points inside a `width` × `height` area (40 pt margins), 8 ms apart.
    mutating func stroke(width: Double, height: Double, step: Double = 2.5) -> [StrokePoint] {
        let count = 20 + Int(next() % 40)
        let m = Swift.min(40, Swift.min(width, height) / 4)
        var x = m + unit() * Swift.max(1, width - 2 * m), y = m + unit() * Swift.max(1, height - 2 * m)
        var angle = unit() * 2 * .pi
        var out: [StrokePoint] = []
        for i in 0..<count {
            angle += (unit() - 0.5) * 0.6
            x = Swift.min(Swift.max(x + cos(angle) * step, 0), width)
            y = Swift.min(Swift.max(y + sin(angle) * step, 0), height)
            out.append(StrokePoint(x: x, y: y, pressure: 0.3 + unit() * 0.6, tilt: unit() * 60, azimuth: unit() * 360, time: Double(i) * 8))
        }
        return out
    }
}
