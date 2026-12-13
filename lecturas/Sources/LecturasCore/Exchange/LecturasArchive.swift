import Foundation
import CryptoKit
@_spi(Lecturas) import LibretaCore

/// `.lecturas` interchange (docs/SPEC.md «`.lecturas` interchange», D5): one book with its annotations and notes,
/// written deterministically and read with every rule of «Security».
public enum LecturasArchive {
    public static let mimetype = "application/vnd.lecturas+zip"
    public static let version = 1
    public static let maxAnnotations = 100_000
    public static let maxStrokes = 200_000
    public static let maxBookBytes: UInt64 = 2 << 30
    public static let maxManifestBytes = 64 << 20
    public static let fileExtension = "lecturas"

    // MARK: Export

    /// The manifest of a book (canonical JSON form of `lecturas.json`).
    public static func manifest(_ library: Library, bookId: String) throws -> JSONValue {
        let book = try library.requireBook(bookId)
        let coverURL = library.location.coverURL(bookId: bookId)
        var coverSha: JSONValue = .null
        if book.cover.source != nil, let data = try? Data(contentsOf: coverURL) { coverSha = .string(Hashing.sha256(data)) }
        let notes = try NotesHooks.exportNotebook(library, bookId: bookId)
        var b: [String: JSONValue] = [
            "id": .string(book.id), "sha256": .string(book.sha256), "format": .string(book.format.rawValue),
            "fileName": .string(book.fileName), "originalName": .string(book.originalName), "title": .string(book.title),
            "author": .string(book.author), "year": .optionalInt(book.year), "publisher": .string(book.publisher),
            "isbn": .string(book.isbn), "language": .string(book.language),
            "category": .object(["name": .string(book.category.name), "builtin": .optionalString(book.category.builtin)]),
            "tags": .array(book.tags.map(JSONValue.string)), "pageCount": .int(book.pageCount), "chapterCount": .optionalInt(book.chapterCount),
            "tocCount": .int(book.tocCount), "pageLabels": book.pageLabels ?? .null, "cover": book.cover.json,
            "coverColor": .string(book.coverColor), "addedAt": .int64(book.addedAt), "updatedAt": .int64(book.updatedAt),
            "openedAt": .optionalInt64(book.openedAt),
        ]
        if case .string = coverSha { b["coverSha256"] = coverSha }
        var progress: JSONValue = .null
        if let p = book.progress {
            progress = .object(["locator": p.locator.json, "fraction": .number(p.fraction), "page": .optionalInt(p.page),
                                "chapter": .optionalString(p.chapter), "updatedAt": .int64(p.updatedAt),
                                "finishedAt": .optionalInt64(p.finishedAt)])
        }
        let sheets = try library.sheets(bookId: bookId).map { s -> JSONValue in
            var o = s.json.objectValue ?? [:]
            o["calcoOffset"] = .array([.number(s.calcoDX), .number(s.calcoDY)])
            return .object(o)
        }
        return .object([
            "format": .string("lecturas"), "version": .int(version), "book": .object(b), "progress": progress,
            "bookmarks": .array(try library.bookmarks(bookId: bookId).map(\.json)),
            "highlights": .array(try library.highlights(bookId: bookId).map(\.json)),
            "markerStrokes": .array(try library.markerStrokes(bookId: bookId).map(\.json)),
            "stickyNotes": .array(try library.stickyNotes(bookId: bookId).map(\.json)),
            "sheets": .array(sheets),
            "notesSha256": notes.map { .string(Hashing.sha256($0)) } ?? .null,
        ])
    }

    /// Writes the book's `.lecturas` to `url` (atomically: a temporary file renamed at the end). Returns the bytes'
    /// sha256 and size.
    @discardableResult
    public static func export(_ library: Library, bookId: String, to url: URL, isCancelled: () -> Bool = { false }) throws -> (sha256: String, bytes: Int64) {
        let book = try library.requireBook(bookId)
        let manifest = try manifest(library, bookId: bookId)
        let notes = try NotesHooks.exportNotebook(library, bookId: bookId)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(IDGenerator.make()).part")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let zip = try ZipWriter(url: tmp)
        try zip.add(name: "mimetype", data: Data(mimetype.utf8))
        try zip.add(name: "lecturas.json", data: CanonicalJSON.data(manifest))
        try zip.add(name: "book/\(book.fileName)", fileAt: library.location.bookURL(fileName: book.fileName), isCancelled: isCancelled)
        if book.cover.source != nil, let cover = try? Data(contentsOf: library.location.coverURL(bookId: bookId)) {
            try zip.add(name: "cover.jpg", data: cover)
        }
        if let notes { try zip.add(name: "notes.libreta", data: notes) }
        try zip.finish()
        let sha = try Hashing.sha256(fileAt: tmp)
        let bytes = Int64((try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        do {
            if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) }
            else { try FileManager.default.moveItem(at: tmp, to: url) }
        } catch { throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(SystemErrorText.spanish(error))") }
        return (sha, bytes)
    }

    // MARK: Import

    public enum Outcome: String, Hashable, Sendable { case imported, merged }

    /// A validated archive, ready to write.
    struct Validated {
        var manifest: JSONValue
        var book: [String: JSONValue]
        var sha256: String
        var format: BookFormat
        var bookTmp: URL
        var cover: Data?
        var notes: Data?
        var bookmarks: [Bookmark]
        var highlights: [Highlight]
        var markers: [MarkerStroke]
        var stickies: [StickyNote]
        var sheets: [Sheet]
        var progress: BookProgress?
    }

    /// Imports a `.lecturas`. A book with the same sha256: `conflict` «Ya está: <título>» unless `merge`, which adds
    /// the annotations and sheets whose ids the library does not have.
    public static func importArchive(_ library: Library, from url: URL, merge: Bool = false,
                                     isCancelled: () -> Bool = { false }) throws -> (outcome: Outcome, book: Book) {
        let v = try validate(library, url: url, isCancelled: isCancelled)
        defer { try? FileManager.default.removeItem(at: v.bookTmp) }
        if let existing = try library.book(sha256: v.sha256) {
            guard merge else {
                throw LibretaError(.conflict, "Ya está: \(existing.title)", hint: "Usá --merge para sumar sus anotaciones y notas")
            }
            try library.write {
                try insertAnnotations(library, bookId: existing.id, v, onlyNew: true)
            }
            if !v.sheets.isEmpty, let notes = v.notes {
                try NotesHooks.importNotebook(library, bookId: existing.id, data: notes, sheets: v.sheets, merge: true)
            }
            return (.merged, try library.requireBook(existing.id))
        }
        let b = v.book
        let loc = library.location
        var id = b["id"]?.stringValue ?? IDGenerator.make()
        if try library.book(id: id) != nil || !IDGenerator.isID(id) { id = IDGenerator.make() }
        let title = b["title"]?.stringValue ?? MetadataRules.untitled
        let author = b["author"]?.stringValue ?? ""
        let year = b["year"]?.intValue
        var placed: String?
        let coverURL = loc.coverURL(bookId: id)
        do {
            if let cover = v.cover { try cover.write(to: coverURL, options: .atomic) }
            try library.write {
                // Category: builtin slug, else name key (created when missing).
                let cat = b["category"]?.objectValue ?? [:]
                var categoryId = Category.defaultId
                if let slug = cat["builtin"]?.stringValue, let builtin = Category.builtins.first(where: { $0.slug == slug }) {
                    categoryId = builtin.id
                } else if let name = cat["name"]?.stringValue, let clean = try? Category.sanitize(name) {
                    categoryId = try library.findCategory(clean)?.id ?? library.createCategory(clean).id
                }
                let name = try library.freeFileName(FileNaming.name(author: author, title: title, year: year, ext: v.format.fileExtension), excluding: nil)
                let now = library.now()
                let size = Int64((try? v.bookTmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try library.db.run("INSERT INTO files (sha256, format, file_name, name_key, byte_size, added_at) VALUES (?, ?, ?, ?, ?, ?)",
                                   [v.sha256, v.format.rawValue, name, TextKey.fileNameKey(name), size, now])
                var cover = (b["cover"].flatMap { try? BookCover(json: $0) }) ?? .generated
                if v.cover == nil { cover = BookCover(mode: .generated, source: nil, color: cover.color, showAuthor: cover.showAuthor) }
                try library.db.run("""
                    INSERT INTO books (id, file_sha256, original_name, title, author, year, publisher, isbn, language, category_id,
                        page_count, chapter_count, toc_count, page_labels_json, cover_json, cover_color, text_state, title_key,
                        author_key, added_at, updated_at, opened_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?, ?)
                    """, [id, v.sha256, b["originalName"]?.stringValue ?? name, title, author, year, b["publisher"]?.stringValue ?? "",
                          b["isbn"]?.stringValue ?? "", b["language"]?.stringValue ?? "", categoryId, b["pageCount"]?.intValue ?? 1,
                          b["chapterCount"]?.intValue, b["tocCount"]?.intValue ?? 0,
                          b["pageLabels"].flatMap { $0.isNull ? nil : CanonicalJSON.string($0) },
                          CanonicalJSON.string(cover.json), b["coverColor"]?.stringValue ?? CoverPalette.color(title: title, colorId: nil).background,
                          Titles.collationKey(title), Titles.collationKey(author), b["addedAt"]?.int64Value ?? now,
                          b["updatedAt"]?.int64Value ?? now, b["openedAt"]?.int64Value])
                let tags = b["tags"]?.arrayValue?.compactMap(\.stringValue) ?? []
                if !tags.isEmpty { try library.addTags(tags, to: id) }
                try library.rewriteMetaIndex(id)
                if let p = v.progress {
                    try library.db.run("""
                        INSERT INTO progress (book_id, locator_json, fraction, page, chapter, updated_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, [id, p.locator.jsonText, p.fraction, p.page, p.chapter, p.updatedAt, p.finishedAt])
                }
                try insertAnnotations(library, bookId: id, v, onlyNew: false)
                let dest = loc.bookPath(fileName: name)
                if rename(v.bookTmp.path, dest) != 0 {
                    throw LibretaError(.io, "No se puede guardar «\(name)»: \(String(cString: strerror(errno)))")
                }
                placed = dest
                try Importer.fullSync(loc.booksURL)
            }
        } catch {
            if let placed { _ = rename(placed, v.bookTmp.path) }
            if v.cover != nil { try? FileManager.default.removeItem(at: coverURL) }
            throw error
        }
        if !v.sheets.isEmpty, let notes = v.notes {
            try NotesHooks.importNotebook(library, bookId: id, data: notes, sheets: v.sheets, merge: false)
        }
        return (.imported, try library.requireBook(id))
    }

    /// Inserts the validated annotations (ids kept; with `onlyNew`, rows whose id exists are skipped; without it, a
    /// taken id gets a new one). Call inside a write.
    static func insertAnnotations(_ library: Library, bookId: String, _ v: Validated, onlyNew: Bool) throws {
        let db = library.db
        func freeId(_ table: String, _ column: String, _ id: String) throws -> String? {
            let taken = try db.queryOne("SELECT 1 AS x FROM \(table) WHERE \(column) = ?", [id]) != nil
            if !taken { return id }
            return onlyNew ? nil : IDGenerator.make()
        }
        for b in v.bookmarks {
            guard let id = try freeId("bookmarks", "id", b.id) else { continue }
            try db.run("INSERT INTO bookmarks (id, book_id, locator_json, position, name, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [id, bookId, b.locator.jsonText, b.position, b.name, b.createdAt, b.updatedAt])
        }
        for h in v.highlights {
            guard let id = try freeId("highlights", "id", h.id) else { continue }
            try db.run("""
                INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, CanonicalJSON.string(h.anchor.json), h.position, h.color.rawValue, h.text, h.note, h.createdAt, h.updatedAt])
            if !h.note.isEmpty {
                try db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, 'highlight', ?, ?)", [bookId, id, h.note])
            }
        }
        for m in v.markers {
            guard let id = try freeId("marker_strokes", "id", m.id) else { continue }
            try db.run("""
                INSERT INTO marker_strokes (id, book_id, anchor_json, position, data_json, stroke_blob, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, CanonicalJSON.string(m.anchor), m.position, CanonicalJSON.string(m.style), m.stroke, m.createdAt, m.updatedAt])
        }
        for s in v.stickies {
            guard let id = try freeId("sticky_notes", "id", s.id) else { continue }
            try db.run("""
                INSERT INTO sticky_notes (id, book_id, anchor_json, position, color, text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, bookId, CanonicalJSON.string(s.anchor), s.position, s.color.rawValue, s.text, s.createdAt, s.updatedAt])
            for st in s.strokes {
                try db.run("INSERT INTO sticky_strokes (id, note_id, z, data_json, stroke_blob) VALUES (?, ?, ?, ?, ?)",
                           [IDGenerator.make(), id, st.z, CanonicalJSON.string(st.style), st.stroke])
            }
            if !s.text.isEmpty {
                try db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, 'sticky', ?, ?)", [bookId, id, s.text])
            }
        }
        if onlyNew { try db.run("UPDATE books SET updated_at = max(updated_at, ?) WHERE id = ?", [library.now(), bookId]) }
    }

    // MARK: Validation

    static func validate(_ library: Library, url: URL, isCancelled: () -> Bool) throws -> Validated {
        let what = "El archivo .lecturas"
        let zip = try ZipReader(url: url, limits: .lecturas, what: what)
        func bad(_ m: String) -> LibretaError { LibretaError(.invalid, "\(what) no es válido: \(m)") }
        guard let first = zip.entries.first, first.name == "mimetype",
              let mt = try? zip.read(first, maxBytes: 256), String(decoding: mt, as: UTF8.self) == mimetype else {
            throw bad("falta «mimetype» con «\(mimetype)»")
        }
        guard let manifestData = try zip.read("lecturas.json", maxBytes: maxManifestBytes) else { throw bad("falta lecturas.json") }
        let manifest = try JSONValue.parse(manifestData)
        let f = try JSONFields(manifest, "lecturas.json")
        guard try f.string("format") == "lecturas" else { throw bad("formato desconocido") }
        let version = try f.int("version", in: 1...Int.max)
        guard version <= Self.version else {
            throw LibretaError(.invalid, "El archivo es de una versión más nueva de Lecturas (\(version))", hint: "Actualizá Lecturas")
        }
        guard let book = f.value("book")?.objectValue else { throw bad("falta «book»") }
        let bf = try JSONFields(.object(book), "lecturas.json book")
        let sha = try bf.string("sha256")
        guard sha.count == 64, sha.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { throw bad("sha256 del libro no válido") }
        guard let format = BookFormat(rawValue: try bf.string("format")) else { throw bad("formato de libro desconocido") }
        _ = try bf.string("title")
        _ = try bf.int("pageCount", in: 1...10_000_000)
        if let c = bf.value("cover"), !c.isNull { _ = try BookCover(json: c) }
        // Book bytes.
        let bookEntries = zip.entries.filter { $0.name.hasPrefix("book/") }
        guard bookEntries.count == 1, let bookEntry = bookEntries.first, bookEntry.method == 0 else { throw bad("debe tener exactamente un libro guardado sin comprimir") }
        guard bookEntry.size <= maxBookBytes else { throw LibretaError(.invalid, "El libro supera 2 GB") }
        let tmp = library.location.tmpURL.appendingPathComponent("\(IDGenerator.make()).import")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        do {
            let out = try FileHandle(forWritingTo: tmp)
            defer { try? out.close() }
            var hasher = StreamingSHA256()
            try zip.stream(bookEntry, maxBytes: maxBookBytes, isCancelled: isCancelled) { chunk in
                hasher.update(chunk)
                try out.write(contentsOf: chunk)
            }
            guard hasher.hex() == sha else { throw bad("el libro no coincide con su sha256") }
            try out.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        do {
            var cover: Data?
            if let e = zip.entry("cover.jpg") {
                let c = try zip.read(e, maxBytes: CoverRules.maxImageBytes)
                if let want = try bf.optionalString("coverSha256"), Hashing.sha256(c) != want { throw bad("la portada no coincide con su sha256") }
                cover = c
            }
            var notes: Data?
            if let e = zip.entry("notes.libreta") {
                let n = try zip.read(e)
                guard let want = try f.optionalString("notesSha256"), Hashing.sha256(n) == want else { throw bad("las notas no coinciden con su sha256") }
                notes = n
            }
            // Annotations.
            var count = 0, strokes = 0
            func rows(_ key: String) throws -> [JSONValue] {
                guard f.has(key) else { return [] }
                let a = try f.array(key)
                count += a.count
                guard count <= maxAnnotations else { throw LibretaError(.invalid, "\(what) tiene más de \(maxAnnotations) anotaciones") }
                return a
            }
            func common(_ r: JSONFields) throws -> (String, Double, Int64, Int64) {
                let id = try r.string("id")
                guard IDGenerator.isID(id) else { throw r.fail("id", "no es un identificador válido") }
                return (id, try r.double("position", in: -1e12...1e12), try r.int64("createdAt"), try r.int64("updatedAt"))
            }
            func blob(_ r: JSONFields, _ key: String) throws -> Data {
                guard let d = Data(base64Encoded: try r.string(key)), !d.isEmpty, d.count <= 4 << 20 else { throw r.fail(key, "no es un trazo válido") }
                strokes += 1
                guard strokes <= maxStrokes else { throw LibretaError(.invalid, "\(what) tiene más de \(maxStrokes) trazos") }
                return d
            }
            let bookmarks = try rows("bookmarks").map { j -> Bookmark in
                let r = try JSONFields(j, "marcador")
                let (id, pos, c, u) = try common(r)
                return Bookmark(id: id, bookId: "", locator: try Locator(json: r.value("locator") ?? .null), position: pos,
                                name: MetadataRules.clean(try r.optionalString("name") ?? "", max: 200), createdAt: c, updatedAt: u)
            }
            let highlights = try rows("highlights").map { j -> Highlight in
                let r = try JSONFields(j, "resaltado")
                let (id, pos, c, u) = try common(r)
                guard let color = AnnotationColor(rawValue: try r.string("color")) else { throw r.fail("color", "no es un color válido") }
                // Validated like stored rows (AnnotationWrites): text ≤ 4 000 characters, note ≤ 4 000.
                let text = try r.string("text").precomposedStringWithCanonicalMapping
                guard text.unicodeScalars.count <= HighlightAnchor.maxText else { throw r.fail("text", "tiene más de \(HighlightAnchor.maxText) caracteres") }
                let rawNote = try r.optionalString("note") ?? ""
                let note: String
                do { note = try Annotations.cleanNote(rawNote) } catch { throw r.fail("note", "tiene más de \(Annotations.maxNote) caracteres") }
                return Highlight(id: id, bookId: "", anchor: try HighlightAnchor(json: r.value("anchor") ?? .null), position: pos, color: color,
                                 text: text, note: note, createdAt: c, updatedAt: u)
            }
            let markers = try rows("markerStrokes").map { j -> MarkerStroke in
                let r = try JSONFields(j, "trazo")
                let (id, pos, c, u) = try common(r)
                guard let anchor = r.value("anchor"), anchor.objectValue != nil, let style = r.value("style"), style.objectValue != nil else {
                    throw r.fail("anchor", "falta o no es un objeto")
                }
                return MarkerStroke(id: id, bookId: "", anchor: anchor, position: pos, style: style, stroke: try blob(r, "stroke"),
                                    createdAt: c, updatedAt: u)
            }
            let stickies = try rows("stickyNotes").map { j -> StickyNote in
                let r = try JSONFields(j, "nota adhesiva")
                let (id, pos, c, u) = try common(r)
                guard let color = AnnotationColor(rawValue: try r.string("color")) else { throw r.fail("color", "no es un color válido") }
                guard let anchor = r.value("anchor"), anchor.objectValue != nil else { throw r.fail("anchor", "falta o no es un objeto") }
                let st = try (r.has("strokes") ? r.array("strokes") : []).map { s -> StickyNote.Stroke in
                    let sf = try JSONFields(s, "trazo de nota")
                    guard let style = sf.value("style"), style.objectValue != nil else { throw sf.fail("style", "falta") }
                    return StickyNote.Stroke(id: "", z: try sf.int("z", in: 0...1_000_000), style: style, stroke: try blob(sf, "stroke"))
                }
                let rawText = try r.optionalString("text") ?? ""
                let text: String
                do { text = try Annotations.checkStickyText(rawText) } catch { throw r.fail("text", "supera 64 KB") }
                return StickyNote(id: id, bookId: "", anchor: anchor, position: pos, color: color, text: text,
                                  strokes: st, createdAt: c, updatedAt: u)
            }
            let sheets = try rows("sheets").map { j -> Sheet in
                let r = try JSONFields(j, "hoja")
                let pageId = try r.string("pageId")
                guard IDGenerator.isID(pageId) else { throw r.fail("pageId", "no es un identificador válido") }
                var dx = 0.0, dy = 0.0
                if let off = r.value("calcoOffset")?.arrayValue, off.count == 2 { dx = off[0].doubleValue ?? 0; dy = off[1].doubleValue ?? 0 }
                return Sheet(pageId: pageId, bookId: "", ref: r.value("ref").flatMap { $0.isNull ? nil : $0 }, refLabel: try r.optionalString("refLabel") ?? "",
                             position: try r.double("position", in: -1e12...1e12), createdAt: try r.int64("createdAt"), calcoDX: dx, calcoDY: dy)
            }
            if !sheets.isEmpty && notes == nil { throw bad("tiene hojas pero falta notes.libreta") }
            var progress: BookProgress?
            if let p = f.value("progress"), !p.isNull {
                let pf = try JSONFields(p, "progreso")
                progress = BookProgress(locator: try Locator(json: pf.value("locator") ?? .null), fraction: try pf.double("fraction", in: 0...1),
                                        page: try pf.optionalInt("page", in: 1...10_000), chapter: try pf.optionalString("chapter"),
                                        updatedAt: try pf.int64("updatedAt"), finishedAt: try pf.optionalInt64("finishedAt"))
            }
            return Validated(manifest: manifest, book: book, sha256: sha, format: format, bookTmp: tmp, cover: cover, notes: notes,
                             bookmarks: bookmarks, highlights: highlights, markers: markers, stickies: stickies, sheets: sheets, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}

/// Incremental SHA-256 (CryptoKit).
struct StreamingSHA256 {
    var hasher = SHA256()
    mutating func update(_ d: Data) { hasher.update(data: d) }
    func hex() -> String { Hashing.hex(hasher.finalize()) }
}
