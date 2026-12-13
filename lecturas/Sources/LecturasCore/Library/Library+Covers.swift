import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// Cover overrides (docs/SPEC.md «Generated covers» Overrides; `lecturas cover`).
public struct CoverChange: Hashable, Sendable {
    /// true → «Generada», false → «Del libro» (needs a cover image).
    public var generated: Bool?
    /// Palette id; «auto» or «» → automatic from the title.
    public var color: String?
    public var showAuthor: Bool?

    public init(generated: Bool? = nil, color: String? = nil, showAuthor: Bool? = nil) {
        self.generated = generated; self.color = color; self.showAuthor = showAuthor
    }
}

extension Library {
    /// The generated cover layout of a book (its current title, author, color and «Mostrar autor»).
    public func coverLayout(_ bookId: String, variant: CoverLayout.Variant = .full) throws -> CoverLayout {
        let b = try requireBook(bookId)
        return CoverLayout.make(title: b.title, author: b.author, showAuthor: b.cover.showAuthor, colorId: b.cover.color, variant: variant)
    }

    /// Mode, color and «Mostrar autor». «Del libro» without a cover image: `invalid` «El PDF no trae portada» /
    /// «El EPUB no trae portada».
    @discardableResult
    public func setCover(_ bookId: String, _ change: CoverChange, decoder: ImageDecoder = CGImageDecoder()) throws -> Book {
        let book = try requireBook(bookId)
        var cover = book.cover
        if let c = change.color {
            let id = c.lowercased()
            if id.isEmpty || id == "auto" { cover.color = nil } else {
                guard CoverPalette.entry(id: id) != nil else {
                    throw LibretaError(.invalid, "«\(c)» no es un color de la paleta",
                                       hint: "Colores: " + CoverPalette.entries.map(\.id).joined(separator: ", ") + ", auto")
                }
                cover.color = id
            }
        }
        if let s = change.showAuthor { cover.showAuthor = s }
        if let g = change.generated {
            if g { cover.mode = .generated } else {
                guard cover.source != nil else {
                    throw LibretaError(.invalid, book.format == .pdf ? "El PDF no trae portada" : "El EPUB no trae portada")
                }
                cover.mode = .book
            }
        }
        var color = CoverPalette.color(title: book.title, colorId: cover.color).background
        if cover.mode == .book {
            if book.cover.mode == .book { color = book.coverColor } else if
                let data = try? Data(contentsOf: location.coverURL(bookId: bookId)), let img = try? decoder.decode(data, maxPixels: 64) {
                color = CoverImages.meanColor(img)
            }
        }
        try write {
            try db.run("UPDATE books SET cover_json = ?, cover_color = ?, updated_at = ? WHERE id = ?",
                       [CanonicalJSON.string(cover.json), color, now(), bookId])
        }
        return try requireBook(bookId)
    }

    /// «Usar la página…»: page `page` (1-based) of a PDF book becomes its cover.
    @discardableResult
    public func setCover(_ bookId: String, fromPage page: Int, rasterizer: PageRasterizer = CGPageRasterizer()) throws -> Book {
        let book = try requireBook(bookId)
        guard book.format == .pdf else { throw LibretaError(.invalid, "Solo los PDF pueden usar una página como portada") }
        guard (1...book.pageCount).contains(page) else { throw LibretaError(.invalid, "La página tiene que estar entre 1 y \(book.pageCount)") }
        let doc = try PDFImporter.open(url: location.bookURL(fileName: book.fileName), limits: Importer.pdfLimits)
        guard let image = rasterizer.render(document: doc, pageIndex: page - 1, height: CoverRules.maxPixels) else {
            throw LibretaError(.invalid, "No se puede dibujar la página \(page)")
        }
        return try storeCover(book, image: image, source: .pdfPage, page: page)
    }

    /// «Elegir imagen…»: an image file (JPEG, PNG, GIF, WebP; ≤ 50 MB, ≤ 100 Mpx) becomes the cover.
    @discardableResult
    public func setCover(_ bookId: String, image url: URL, decoder: ImageDecoder = CGImageDecoder()) throws -> Book {
        let book = try requireBook(bookId)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= CoverRules.maxImageBytes else { throw LibretaError(.invalid, "La imagen supera 50 MB") }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw LibretaError(.io, "No se puede leer «\(url.lastPathComponent)»: \(SystemErrorText.spanish(error))")
        }
        let image = try decoder.decode(data, maxPixels: CoverRules.maxPixels)
        return try storeCover(book, image: image, source: .image, page: nil)
    }

    func storeCover(_ book: Book, image: CGImage, source: BookCover.Source, page: Int?) throws -> Book {
        let url = location.coverURL(bookId: book.id)
        let tmp = location.tmpURL.appendingPathComponent("\(book.id).cover.jpg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let color = try CoverImages.store(image, at: tmp)
        let cover = BookCover(mode: .book, source: source, page: page, color: book.cover.color, showAuthor: book.cover.showAuthor)
        try write {
            try db.run("UPDATE books SET cover_json = ?, cover_color = ?, updated_at = ? WHERE id = ?",
                       [CanonicalJSON.string(cover.json), color, now(), book.id])
            if rename(tmp.path, url.path) != 0 { throw LibretaError(.io, "No se puede guardar la portada") }
        }
        return try requireBook(book.id)
    }
}

/// `<libro>` resolution of the CLI (docs/SPEC.md «CLI»; pinned by `scenarios/cli_refs.json`).
public enum BookRef {
    public static func resolve(_ library: Library, _ ref: String) throws -> Book {
        let text = TextKey.collapse(ref)
        guard !text.isEmpty else { throw LibretaError(.invalid, "Falta el libro") }
        if let b = try library.book(id: text), b.deletedAt == nil { return b }
        let books = try library.books()
        if text.count >= 4, text.count < IDGenerator.length, text.allSatisfy({ IDGenerator.alphabet.contains($0) }) {
            let m = books.filter { $0.id.hasPrefix(text) }
            if m.count == 1 { return m[0] }
        }
        let key = TagRules.key(text)
        func pick(_ list: [Book]) throws -> Book? {
            if list.count == 1 { return list[0] }
            if list.count > 1 {
                let shown = list.prefix(5).map { "\($0.id) · \($0.title)" }.joined(separator: "\n")
                throw LibretaError(.invalid, "«\(text)» coincide con \(list.count) libros", hint: shown)
            }
            return nil
        }
        if let b = try pick(books.filter { TagRules.key($0.title) == key }) { return b }
        if let b = try pick(books.filter { TagRules.key($0.title).contains(key) }) { return b }
        if let b = try pick(books.filter { TagRules.key($0.title + " " + $0.author).contains(key) }) { return b }
        // Every word of the text, in any order, in «title + author» (Implementation decisions «CLI refs by words»).
        let words = key.split(separator: " ").map(String.init)
        if words.count > 1, let b = try pick(books.filter { b in
            let hay = TagRules.key(b.title + " " + b.author)
            return words.allSatisfy { hay.contains($0) }
        }) { return b }
        throw LibretaError(.notFound, "No hay ningún libro que coincida con «\(text)»")
    }
}

/// `lecturas check` (D52).
public struct CheckProblem: Hashable, Sendable {
    public var kind: String
    public var message: String
    public var bookId: String?

    public var json: JSONValue {
        var o: [String: JSONValue] = ["kind": .string(kind), "message": .string(message)]
        if let bookId { o["bookId"] = .string(bookId) }
        return .object(o)
    }

    /// The Spanish name of a kind, for human output (`lecturas check`, «Revisar biblioteca»); unknown kinds as they are.
    public static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "integrity": return "Base dañada"
        case "foreign-key": return "Referencia rota"
        case "missing-file": return "Falta el archivo"
        case "file-name-form": return "Nombre de archivo"
        case "changed-file": return "Archivo cambiado"
        case "orphan-row": return "Fila suelta"
        case "stray-file": return "Archivo de más"
        case "stray-cover": return "Portada de más"
        case "stale-claim": return "Indexado interrumpido"
        case "pending-deletion": return "Eliminación pendiente"
        case "sheet-deleted": return "Hoja borrada"
        case "orphan-notebook": return "Cuaderno suelto"
        case "sheet-missing-page": return "Hoja sin página"
        case "sheet-orphan-page": return "Página sin hoja"
        case "sheet-missing-notebook": return "Falta el cuaderno"
        case "sheet-order": return "Orden de las hojas"
        default: return kind
        }
    }
}

extension Library {
    /// Integrity, foreign keys, files without rows, rows without files, covers without books, stale claims, pending
    /// deletions; `deep` re-hashes every book; `repair` fixes what maintenance can (stale claims → pending, stray files
    /// and covers removed, pending deletions purged).
    public func check(deep: Bool = false, repair: Bool = false) throws -> [CheckProblem] {
        var out: [CheckProblem] = []
        let integrity = try integrityCheck()
        if integrity != "ok" { out.append(CheckProblem(kind: "integrity", message: "La base de datos está dañada: \(integrity)")) }
        for fk in try foreignKeyCheck() { out.append(CheckProblem(kind: "foreign-key", message: "Referencia rota: \(fk)")) }
        let fm = FileManager.default
        let rows = try db.query("SELECT f.file_name, f.sha256, b.id FROM files f LEFT JOIN books b ON b.file_sha256 = f.sha256")
        var known = Set<String>()
        // Names as stored on disk, by key: a row's file must carry exactly its NFC bytes (Implementation decisions
        // «NFC file names»; APFS finds it either way, a byte-exact copy elsewhere would not).
        var onDisk: [String: [UInt8]] = [:]
        for raw in FileNaming.rawNames(inDirectory: location.booksURL.path) {
            onDisk[TextKey.fileNameKey(String(decoding: raw, as: UTF8.self))] = raw
        }
        for r in rows {
            let name = r.string("file_name") ?? ""
            known.insert(TextKey.fileNameKey(name))
            let url = location.bookURL(fileName: name)
            if !fm.fileExists(atPath: url.path) {
                out.append(CheckProblem(kind: "missing-file", message: "Falta el archivo «\(name)»", bookId: r.string("id")))
            } else {
                if let raw = onDisk[TextKey.fileNameKey(name)], raw != Array(name.precomposedStringWithCanonicalMapping.utf8) {
                    out.append(CheckProblem(kind: "file-name-form", message: "El nombre guardado de «\(name)» no es el de la base (NFC)",
                                            bookId: r.string("id")))
                    if repair {
                        try? FileNaming.move(location.booksURL.path + "/" + String(decoding: raw, as: UTF8.self),
                                             location.bookPath(fileName: name))
                    }
                }
                if deep, let sha = r.string("sha256"), (try? Hashing.sha256(fileAt: url)) != sha {
                    out.append(CheckProblem(kind: "changed-file", message: "El archivo «\(name)» cambió (sha256 distinto)", bookId: r.string("id")))
                }
            }
            if r.string("id") == nil { out.append(CheckProblem(kind: "orphan-row", message: "«\(name)» no pertenece a ningún libro")) }
        }
        for name in (try? fm.contentsOfDirectory(atPath: location.booksURL.path)) ?? [] where !name.hasPrefix(".") {
            if !known.contains(TextKey.fileNameKey(name)) {
                out.append(CheckProblem(kind: "stray-file", message: "«\(name)» está en books/ sin un libro"))
                if repair { try? fm.removeItem(at: location.bookURL(fileName: name)) }
            }
        }
        let ids = Set(try db.query("SELECT id FROM books").compactMap { $0.string("id") })
        for name in (try? fm.contentsOfDirectory(atPath: location.coversURL.path)) ?? [] where name.hasSuffix(".jpg") {
            if !ids.contains(String(name.dropLast(4))) {
                out.append(CheckProblem(kind: "stray-cover", message: "La portada «\(name)» no pertenece a ningún libro"))
                if repair { try? fm.removeItem(at: location.coversURL.appendingPathComponent(name)) }
            }
        }
        let stale = try db.query("SELECT id FROM books WHERE text_state = 'indexing' AND (text_heartbeat IS NULL OR text_heartbeat < ?)",
                                 [now() - Indexer.staleAfterMs])
        for r in stale { out.append(CheckProblem(kind: "stale-claim", message: "Indexado interrumpido", bookId: r.string("id"))) }
        if repair && !stale.isEmpty { try Indexer(library: self, owner: "check").releaseStaleClaims() }
        let pending = try pendingDeletions()
        for id in pending { out.append(CheckProblem(kind: "pending-deletion", message: "Eliminación sin confirmar", bookId: id)) }
        if repair && !pending.isEmpty { try purge(pending) }
        out += try NotesNotebook.reconcile(self, repair: repair)
        return out
    }
}
