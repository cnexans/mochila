import Foundation
@_spi(Lecturas) import LibretaCore

/// Filters of the library (docs/SPEC.md «Library UI» chips; pinned by `scenarios/filters.json`): categories OR,
/// lengths OR, tags AND (a book must carry every selected tag, compared by key), groups combined with AND.
public struct BookFilter: Hashable, Sendable {
    public var excludedIds: Set<String> = []
    public var categoryIds: Set<String>
    public var lengths: Set<LengthBucket>
    /// Tag names or keys; a book must carry all of them.
    public var tags: [String]

    public init(categoryIds: Set<String> = [], lengths: Set<LengthBucket> = [], tags: [String] = []) {
        self.categoryIds = categoryIds; self.lengths = lengths; self.tags = tags
    }

    public static let none = BookFilter()

    public var isEmpty: Bool { excludedIds.isEmpty && categoryIds.isEmpty && lengths.isEmpty && tags.isEmpty }

    public func matches(_ book: Book) -> Bool {
        if excludedIds.contains(book.id) { return false }
        if !categoryIds.isEmpty && !categoryIds.contains(book.category.id) { return false }
        if !lengths.isEmpty && !lengths.contains(book.length) { return false }
        if !tags.isEmpty {
            let keys = Set(book.tags.map(TagRules.key))
            for t in tags where !keys.contains(TagRules.key(TagRules.clean(t))) { return false }
        }
        return true
    }
}

/// Sort orders (docs/SPEC.md «Library UI» Sort). Ties by `title_key`, then id (UTF-16 order), the same in both cores.
public enum BookSort: String, Hashable, Sendable, CaseIterable {
    /// «Título»: title key ascending.
    case titulo
    /// «Autor»: author key ascending; books without author after.
    case autor
    /// «Año»: newest first; books without year after.
    case anio
    /// «Recién agregados»: `added_at` descending.
    case agregado
    /// «Recién leídos» (default): `opened_at` descending; never-opened books after, by `added_at` descending.
    case leido
    /// «Páginas»: fewest first.
    case paginas

    public static let `default` = BookSort.leido

    public var label: String {
        switch self {
        case .titulo: return "Título"
        case .autor: return "Autor"
        case .anio: return "Año"
        case .agregado: return "Recién agregados"
        case .leido: return "Recién leídos"
        case .paginas: return "Páginas"
        }
    }

    /// True when `a` goes before `b`.
    public func precedes(_ a: Book, _ b: Book) -> Bool {
        func tie() -> Bool {
            if a.titleKey != b.titleKey { return TextKey.precedes(a.titleKey, b.titleKey) }
            return TextKey.precedes(a.id, b.id)
        }
        switch self {
        case .titulo:
            return tie()
        case .autor:
            let ea = a.authorKey.isEmpty, eb = b.authorKey.isEmpty
            if ea != eb { return eb }
            if a.authorKey != b.authorKey { return TextKey.precedes(a.authorKey, b.authorKey) }
            return tie()
        case .anio:
            switch (a.year, b.year) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return tie()
            }
        case .agregado:
            return a.addedAt != b.addedAt ? a.addedAt > b.addedAt : tie()
        case .leido:
            switch (a.openedAt, b.openedAt) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.addedAt != b.addedAt ? a.addedAt > b.addedAt : tie()
            }
        case .paginas:
            return a.pageCount != b.pageCount ? a.pageCount < b.pageCount : tie()
        }
    }

    /// `books` in this order; `reverse` reverses the whole list.
    public func sorted(_ books: [Book], reverse: Bool = false) -> [Book] {
        let s = books.sorted(by: precedes)
        return reverse ? s.reversed() : s
    }
}

/// Changes of `Library.edit` (nil = unchanged).
public struct BookEdit: Hashable, Sendable {
    public var title: String?
    public var author: String?
    /// `.some(nil)` clears the year.
    public var year: Int??
    public var publisher: String?
    public var isbn: String?
    public var language: String?
    /// Category id, built-in slug or name.
    public var category: String?
    public var addTags: [String]
    public var removeTags: [String]

    public init(title: String? = nil, author: String? = nil, year: Int?? = nil, publisher: String? = nil, isbn: String? = nil,
                language: String? = nil, category: String? = nil, addTags: [String] = [], removeTags: [String] = []) {
        self.title = title; self.author = author; self.year = year; self.publisher = publisher; self.isbn = isbn
        self.language = language; self.category = category; self.addTags = addTags; self.removeTags = removeTags
    }
}

public struct BookEditResult: Hashable, Sendable {
    public var book: Book
    /// The stored file's previous name when the edit renamed it.
    public var renamedFrom: String?
    /// Spanish warnings that did not stop the save («El ISBN no parece válido»).
    public var warnings: [String]
}

extension Library {
    // MARK: Reading

    /// Live books (not pending deletion) that match `filter`, in `sort` order, at most `limit`.
    public func books(filter: BookFilter = .none, sort: BookSort = .default, reverse: Bool = false, limit: Int? = nil) throws -> [Book] {
        var list = try loadBooks(where: "b.deleted_at IS NULL", []).filter(filter.matches)
        list = sort.sorted(list, reverse: reverse)
        if let limit, limit >= 0, list.count > limit { list = Array(list.prefix(limit)) }
        return list
    }

    /// Number of live books.
    public func bookCount() throws -> Int {
        try db.scalarInt("SELECT count(*) FROM books WHERE deleted_at IS NULL")
    }

    /// A book by id (also one pending deletion), nil when unknown.
    public func book(id: String) throws -> Book? {
        try loadBooks(where: "b.id = ?", [id]).first
    }

    /// `book(id:)` or `not_found`.
    public func requireBook(_ id: String) throws -> Book {
        guard let b = try book(id: id), b.deletedAt == nil else {
            throw LibretaError(.notFound, "No hay ningún libro con id \(id)")
        }
        return b
    }

    /// The live book whose file has `sha256`, if any.
    public func book(sha256: String) throws -> Book? {
        try loadBooks(where: "b.file_sha256 = ? AND b.deleted_at IS NULL", [sha256]).first
    }

    func loadBooks(where clause: String, _ args: [SQLBindable]) throws -> [Book] {
        try read {
            let rows = try db.query("\(Book.selectSQL) WHERE \(clause)", args)
            guard !rows.isEmpty else { return [] }
            var tagsByBook: [String: [String]] = [:]
            let tagSQL = "SELECT bt.book_id, t.name FROM book_tags bt JOIN tags t ON t.id = bt.tag_id"
            let tagRows = rows.count == 1
                ? try db.query("\(tagSQL) WHERE bt.book_id = ? ORDER BY bt.position, t.id", [rows[0].string("id") ?? ""])
                : try db.query("\(tagSQL) ORDER BY bt.book_id, bt.position, t.id")
            for r in tagRows { tagsByBook[r.string("book_id") ?? "", default: []].append(r.string("name") ?? "") }
            return rows.map { Book(row: $0, tags: tagsByBook[$0.string("id") ?? ""] ?? []) }
        }
    }

    /// Counts per category, length and tag of the live books that match `filter` with that group left out (what the
    /// chips show: «Libros 42»).
    public func facetCounts(filter: BookFilter = .none) throws -> (categories: [String: Int], lengths: [LengthBucket: Int], tags: [String: Int]) {
        let all = try loadBooks(where: "b.deleted_at IS NULL", [])
        var categories: [String: Int] = [:], lengths: [LengthBucket: Int] = [:], tags: [String: Int] = [:]
        var f = filter
        f.categoryIds = []
        for b in all where f.matches(b) { categories[b.category.id, default: 0] += 1 }
        f = filter
        f.lengths = []
        for b in all where f.matches(b) { lengths[b.length, default: 0] += 1 }
        for b in all where filter.matches(b) { for t in b.tags { tags[TagRules.key(t), default: 0] += 1 } }
        return (categories, lengths, tags)
    }

    // MARK: Editing

    /// Applies an edit (docs/SPEC.md «Ficha» validation): title 1–300, author ≤ 300, publisher ≤ 200 scalars, year
    /// 1000–2999, language a BCP 47 code, ISBN per D8 (a bad checksum is a warning). When title, author or year
    /// change, the stored file is renamed by `FileNaming` (one transaction; renamed back if the commit fails).
    @discardableResult
    public func edit(_ bookId: String, _ change: BookEdit) throws -> BookEditResult {
        var warnings: [String] = []
        var renamedFrom: String?
        var renamed: (from: String, to: String)?
        do {
            try write {
                let book = try requireBook(bookId)
                var title = book.title, author = book.author, year = book.year
                var publisher = book.publisher, isbn = book.isbn, language = book.language
                if let t = change.title { title = try MetadataRules.editTitle(t) }
                if let a = change.author { author = try MetadataRules.editText(a, max: MetadataRules.maxAuthor, field: "El autor") }
                if let y = change.year { year = try MetadataRules.editYear(y) }
                if let p = change.publisher { publisher = try MetadataRules.editText(p, max: MetadataRules.maxPublisher, field: "La editorial") }
                if let i = change.isbn {
                    let r = try ISBN.forEdit(i)
                    isbn = r.isbn
                    if let w = r.warning { warnings.append(w) }
                }
                if let l = change.language { language = try MetadataRules.editLanguage(l) }
                var categoryId = book.category.id
                if let c = change.category { categoryId = try requireCategory(c).id }
                let now = now()
                try db.run("""
                    UPDATE books SET title = ?, author = ?, year = ?, publisher = ?, isbn = ?, language = ?, category_id = ?,
                                     title_key = ?, author_key = ?, updated_at = ? WHERE id = ?
                    """, [title, author, year, publisher, isbn, language, categoryId, Titles.collationKey(title),
                          Titles.collationKey(author), now, bookId])
                if !change.removeTags.isEmpty { try removeTags(change.removeTags, from: bookId) }
                if !change.addTags.isEmpty { try addTags(change.addTags, to: bookId) }
                if title != book.title || author != book.author || year != book.year {
                    let wanted = FileNaming.name(author: author, title: title, year: year, ext: book.format.fileExtension)
                    let name = try freeFileName(wanted, excluding: book.sha256)
                    if name != book.fileName {
                        let from = location.bookPath(fileName: book.fileName), to = location.bookPath(fileName: name)
                        try db.run("UPDATE files SET file_name = ?, name_key = ? WHERE sha256 = ?", [name, TextKey.fileNameKey(name), book.sha256])
                        try FileNaming.move(from, to)
                        renamed = (from, to)
                        renamedFrom = book.fileName
                    }
                }
                try rewriteMetaIndex(bookId)
            }
        } catch {
            if let renamed { try? FileNaming.move(renamed.to, renamed.from) }
            throw error
        }
        return BookEditResult(book: try requireBook(bookId), renamedFrom: renamedFrom, warnings: warnings)
    }

    /// One category and tags applied to many books (D18 `Library.apply`): the category set, tags added and removed,
    /// one transaction.
    @discardableResult
    public func apply(bookIds: [String], category: String? = nil, addTags: [String] = [], removeTags: [String] = []) throws -> [Book] {
        try write {
            let categoryId = try category.map { try requireCategory($0).id }
            let now = now()
            for id in bookIds {
                _ = try requireBook(id)
                if let categoryId { try db.run("UPDATE books SET category_id = ?, updated_at = ? WHERE id = ?", [categoryId, now, id]) }
                if !removeTags.isEmpty { try self.removeTags(removeTags, from: id) }
                if !addTags.isEmpty { try self.addTags(addTags, to: id) }
            }
            try touchBooks(bookIds, now: now)
        }
        return try bookIds.map { try requireBook($0) }
    }

    /// A name for `wanted` not taken by another file (case- and normalization-insensitive, `files.name_key`):
    /// «… (1).pdf», «… (2).pdf» before the extension. The book whose file has `excluding` keeps its own name.
    func freeFileName(_ wanted: String, excluding sha: String?) throws -> String {
        var n = 0
        while true {
            let candidate = n == 0 ? wanted : FileNaming.numbered(wanted, n)
            let key = TextKey.fileNameKey(candidate)
            let owner = try db.queryOne("SELECT sha256 FROM files WHERE name_key = ?", [key])?.string("sha256")
            if owner == nil || owner == sha {
                // A stray file in books/ (crash leftover) with that name is not overwritten.
                let stray = owner == nil && FileManager.default.fileExists(atPath: location.bookURL(fileName: candidate).path)
                if !stray { return candidate }
            }
            n += 1
            if n > 100_000 { throw LibretaError(.io, "No hay un nombre libre para «\(wanted)»") }
        }
    }

    // MARK: Search index of metadata

    /// Rewrites the book's `meta_fts` row (title, author, tag names, publisher, ISBN plus its ISBN-10/13 twin). Call
    /// inside a write whenever metadata, tags or a tag name change.
    func rewriteMetaIndex(_ bookId: String) throws {
        try db.run("DELETE FROM meta_fts WHERE book_id = ?", [bookId])
        guard let r = try db.queryOne("SELECT title, author, publisher, isbn FROM books WHERE id = ?", [bookId]) else { return }
        let tags = try tagNames(bookId).joined(separator: " · ")
        let isbn = r.string("isbn") ?? ""
        let isbnField = ([isbn] + ISBN.twins(isbn)).filter { !$0.isEmpty }.joined(separator: " ")
        try db.run("INSERT INTO meta_fts (book_id, title, author, tags, publisher, isbn) VALUES (?, ?, ?, ?, ?, ?)",
                   [bookId, r.string("title") ?? "", r.string("author") ?? "", tags, r.string("publisher") ?? "", isbnField])
    }

    // MARK: Progress

    /// Records the reading position (docs/SPEC.md «Reader» Progress): PDF fraction = page ÷ pages unless given;
    /// EPUB fraction = the locator's progression. `chapter` is the EPUB chapter label.
    @discardableResult
    public func setProgress(_ bookId: String, locator: Locator, fraction: Double? = nil, chapter: String? = nil) throws -> BookProgress {
        try write {
            let book = try requireBook(bookId)
            let now = now()
            var page: Int?
            var f: Double
            switch locator {
            case .pdf(let p, _):
                guard book.format == .pdf else { throw LibretaError(.invalid, "El libro es un EPUB: usá un localizador EPUB") }
                guard p <= book.pageCount else { throw LibretaError(.invalid, "El libro tiene \(book.pageCount) páginas") }
                page = p
                f = fraction ?? Double(p) / Double(max(1, book.pageCount))
            case .epub(_, _, _, let progression):
                guard book.format == .epub else { throw LibretaError(.invalid, "El libro es un PDF: usá --page") }
                f = fraction ?? progression
            }
            f = min(1, max(0, f))
            let finished = try db.queryOne("SELECT finished_at FROM progress WHERE book_id = ?", [bookId])?.int64("finished_at")
            try db.run("""
                INSERT INTO progress (book_id, locator_json, fraction, page, chapter, updated_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(book_id) DO UPDATE SET locator_json = excluded.locator_json, fraction = excluded.fraction,
                    page = excluded.page, chapter = excluded.chapter, updated_at = excluded.updated_at
                """, [bookId, locator.jsonText, f, page, chapter, now, finished])
            try db.run("UPDATE books SET updated_at = ? WHERE id = ?", [now, bookId])
            return BookProgress(locator: locator, fraction: f, page: page, chapter: chapter, updatedAt: now, finishedAt: finished)
        }
    }

    /// Marks the book finished or not (D21 «Marcar como terminado»). Without progress yet, finishing stores the last
    /// page (PDF) or progression 1 (EPUB) as the position.
    public func setFinished(_ bookId: String, _ finished: Bool) throws {
        try write {
            let book = try requireBook(bookId)
            let now = now()
            if book.progress == nil {
                guard finished else { return }
                let loc: Locator = book.format == .pdf ? .pdf(page: max(1, book.pageCount), y: nil)
                    : .epub(spine: 0, path: [], offset: 0, progression: 1)
                _ = try setProgress(bookId, locator: loc, fraction: 1)
            }
            try db.run("UPDATE progress SET finished_at = ? WHERE book_id = ?", [finished ? now : nil, bookId])
            try db.run("UPDATE books SET updated_at = ? WHERE id = ?", [now, bookId])
        }
    }

    /// Sets `opened_at` (the reader opened the book).
    public func markOpened(_ bookId: String) throws {
        try write {
            _ = try requireBook(bookId)
            let now = now()
            try db.run("UPDATE books SET opened_at = ?, updated_at = ? WHERE id = ?", [now, now, bookId])
        }
    }

    /// «Seguir leyendo»: books opened in the last 60 days and not finished, newest `opened_at` first (D21).
    public func continueReading(now: Int64? = nil, limit: Int = 12) throws -> [Book] {
        let t = now ?? self.now()
        let since = t - 60 * 86_400_000
        return Array(try books(sort: .leido).filter { b in
            guard let o = b.openedAt, o >= since else { return false }
            return b.progress?.finished != true
        }.prefix(limit))
    }

    // MARK: Deleting (D16)

    /// Hides books at once («Eliminar»; the banner can undo it with `restore`). `purgeDeleted` removes them for good.
    public func markDeleted(_ ids: [String]) throws {
        try write {
            let now = now()
            for id in ids {
                _ = try requireBook(id)
                try db.run("UPDATE books SET deleted_at = ?, updated_at = ? WHERE id = ?", [now, now, id])
            }
        }
    }

    /// Undoes `markDeleted` («Deshacer»).
    public func restore(_ ids: [String]) throws {
        try write {
            let now = now()
            for id in ids { try db.run("UPDATE books SET deleted_at = NULL, updated_at = ? WHERE id = ?", [now, id]) }
        }
    }

    /// Ids of books pending deletion.
    public func pendingDeletions() throws -> [String] {
        try db.query("SELECT id FROM books WHERE deleted_at IS NOT NULL ORDER BY deleted_at, id").compactMap { $0.string("id") }
    }

    /// Removes books for good: rows (annotations, sheets rows, text by cascade; `meta_fts`, `notes_fts`), the
    /// stored file, the cover and the book's notes notebook. The rows go first, then the files; a crash in between
    /// leaves files that maintenance and reconciliation remove.
    public func purge(_ ids: [String]) throws {
        for id in ids {
            guard let book = try book(id: id) else { continue }
            var notebookId: String?
            try write {
                notebookId = try db.queryOne("SELECT notebook_id FROM book_notebooks WHERE book_id = ?", [id])?.string("notebook_id")
                try db.run("DELETE FROM meta_fts WHERE book_id = ?", [id])
                try db.run("DELETE FROM notes_fts WHERE book_id = ?", [id])
                try db.run("DELETE FROM books WHERE id = ?", [id])
                try db.run("DELETE FROM files WHERE sha256 = ? AND sha256 NOT IN (SELECT file_sha256 FROM books)", [book.sha256])
            }
            try? FileManager.default.removeItem(at: location.bookURL(fileName: book.fileName))
            try? FileManager.default.removeItem(at: location.coverURL(bookId: id))
            if let notebookId { try? NotesHooks.purgeNotebook(self, notebookId: notebookId) }
        }
    }

    /// Purges every book pending deletion (when the banner closes, when the app goes to the background, at launch).
    public func purgeDeleted() throws { try purge(try pendingDeletions()) }

    /// Deletes a book for good at once (CLI `remove`).
    public func remove(_ id: String) throws -> Book {
        let book = try requireBook(id)
        try purge([id])
        return book
    }
}
