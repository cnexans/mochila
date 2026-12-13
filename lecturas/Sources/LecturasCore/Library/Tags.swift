import Foundation
@_spi(Lecturas) import LibretaCore

/// Tag rules (docs/SPEC.md «Data model» Tags; pinned by `pure/tags.json`): a tag is stored as typed and compared by
/// its key.
public enum TagRules {
    public static let maxLength = 64

    /// NFC, runs of whitespace and control characters → one space, trimmed, leading `#` removed (and the spaces
    /// after them): «  #Juegos   de rol » → «Juegos de rol». May be empty.
    public static func clean(_ raw: String) -> String {
        var s = TextKey.collapse(raw)
        while s.unicodeScalars.first == "#" { s = TextKey.collapse(String(s.unicodeScalars.dropFirst())) }
        return s
    }

    /// `clean`, then 1–64 scalars or `invalid`.
    public static func sanitize(_ raw: String) throws -> String {
        let s = clean(raw)
        guard !s.isEmpty else { throw LibretaError(.invalid, "La etiqueta no puede estar vacía") }
        guard s.unicodeScalars.count <= maxLength else {
            throw LibretaError(.invalid, "La etiqueta no puede tener más de \(maxLength) caracteres")
        }
        return s
    }

    /// The comparison key (`TextKey.key`): «Juegos de Rol», «juegos de rol» and «Juegos de rol» are one tag;
    /// «Año» and «Ano» are two.
    public static func key(_ name: String) -> String { TextKey.key(name) }
}

public struct Tag: Hashable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Int64
    public var updatedAt: Int64

    init(row: SQLRow) {
        id = row.string("id") ?? ""
        name = row.string("name") ?? ""
        createdAt = row.int64("created_at") ?? 0
        updatedAt = row.int64("updated_at") ?? 0
    }
}

/// A tag with its number of live books.
public struct TagCount: Hashable, Sendable {
    public var tag: Tag
    public var books: Int

    public init(tag: Tag, books: Int) { self.tag = tag; self.books = books }

    public var json: JSONValue { .object(["id": .string(tag.id), "name": .string(tag.name), "books": .int(books)]) }
}

extension Library {
    /// Every tag with its count of live books, by name key (ties by id).
    public func tags() throws -> [TagCount] {
        try db.query("""
            SELECT t.*, (SELECT count(*) FROM book_tags bt JOIN books b ON b.id = bt.book_id
                         WHERE bt.tag_id = t.id AND b.deleted_at IS NULL) AS n
            FROM tags t ORDER BY t.name_key, t.id
            """).map { TagCount(tag: Tag(row: $0), books: $0.int("n") ?? 0) }
    }

    /// Tags whose key starts with `prefix`'s key (autocomplete), most used first, then by key.
    public func tagSuggestions(prefix: String, limit: Int = 20) throws -> [TagCount] {
        let key = TagRules.key(TagRules.clean(prefix))
        return try tags().filter { $0.tag.name.isEmpty == false && TagRules.key($0.tag.name).hasPrefix(key) }
            .sorted { $0.books != $1.books ? $0.books > $1.books : TextKey.precedes(TagRules.key($0.tag.name), TagRules.key($1.tag.name)) }
            .prefix(limit).map { $0 }
    }

    public func findTag(_ ref: String) throws -> Tag? {
        if let t = try db.queryOne("SELECT * FROM tags WHERE id = ?", [ref]) { return Tag(row: t) }
        return try db.queryOne("SELECT * FROM tags WHERE name_key = ?", [TagRules.key(TagRules.clean(ref))]).map(Tag.init(row:))
    }

    public func requireTag(_ ref: String) throws -> Tag {
        guard let t = try findTag(ref) else { throw LibretaError(.notFound, "No existe la etiqueta «\(ref)»") }
        return t
    }

    /// The tag with `name`'s key, created when missing (its display name is the first spelling). Call inside a write.
    func ensureTag(_ rawName: String) throws -> Tag {
        let name = try TagRules.sanitize(rawName)
        let key = TagRules.key(name)
        if let t = try db.queryOne("SELECT * FROM tags WHERE name_key = ?", [key]) { return Tag(row: t) }
        let now = now()
        let id = IDGenerator.make()
        try db.run("INSERT INTO tags (id, name, name_key, created_at, updated_at) VALUES (?, ?, ?, ?, ?)", [id, name, key, now, now])
        return try db.queryOne("SELECT * FROM tags WHERE id = ?", [id]).map(Tag.init(row:))!
    }

    /// Creates a tag without books; an existing key returns the existing tag.
    @discardableResult
    public func createTag(_ rawName: String) throws -> Tag {
        try write { try ensureTag(rawName) }
    }

    /// Renames a tag. To its own key: changes the display name. To another tag's key: `conflict` «Ya existe «X».»
    /// unless `merge`, which moves its books to the other tag (books keep one copy, at the earlier position) and
    /// deletes it. Returns the resulting tag.
    @discardableResult
    public func renameTag(_ ref: String, to rawName: String, merge: Bool = false) throws -> Tag {
        let name = try TagRules.sanitize(rawName)
        let key = TagRules.key(name)
        return try write {
            let tag = try requireTag(ref)
            let now = now()
            var affected = try db.query("SELECT book_id FROM book_tags WHERE tag_id = ?", [tag.id]).compactMap { $0.string("book_id") }
            if let other = try db.queryOne("SELECT * FROM tags WHERE name_key = ? AND id <> ?", [key, tag.id]).map(Tag.init(row:)) {
                guard merge else {
                    throw LibretaError(.conflict, "Ya existe «\(other.name)».", hint: "Usá --merge para unir las dos etiquetas")
                }
                for bookId in affected {
                    let mine = try db.queryOne("SELECT position FROM book_tags WHERE book_id = ? AND tag_id = ?", [bookId, tag.id])?.int("position") ?? 0
                    if let theirs = try db.queryOne("SELECT position FROM book_tags WHERE book_id = ? AND tag_id = ?", [bookId, other.id])?.int("position") {
                        if mine < theirs {
                            try db.run("UPDATE book_tags SET position = ? WHERE book_id = ? AND tag_id = ?", [mine, bookId, other.id])
                        }
                    } else {
                        try db.run("INSERT INTO book_tags (book_id, tag_id, position) VALUES (?, ?, ?)", [bookId, other.id, mine])
                    }
                }
                try db.run("DELETE FROM tags WHERE id = ?", [tag.id])
                try db.run("UPDATE tags SET updated_at = ? WHERE id = ?", [now, other.id])
                for bookId in affected { try normalizeTagPositions(bookId) }
                try touchBooks(affected, now: now)
                return try db.queryOne("SELECT * FROM tags WHERE id = ?", [other.id]).map(Tag.init(row:))!
            }
            try db.run("UPDATE tags SET name = ?, name_key = ?, updated_at = ? WHERE id = ?", [name, key, now, tag.id])
            affected = Array(Set(affected)).sorted()
            try touchBooks(affected, now: now)
            return try db.queryOne("SELECT * FROM tags WHERE id = ?", [tag.id]).map(Tag.init(row:))!
        }
    }

    /// Deletes a tag (removed from every book). Returns it with the number of books it was on.
    @discardableResult
    public func deleteTag(_ ref: String) throws -> TagCount {
        try write {
            let tag = try requireTag(ref)
            let books = try db.query("SELECT book_id FROM book_tags WHERE tag_id = ?", [tag.id]).compactMap { $0.string("book_id") }
            try db.run("DELETE FROM tags WHERE id = ?", [tag.id])
            let now = now()
            for b in books { try normalizeTagPositions(b) }
            try touchBooks(books, now: now)
            return TagCount(tag: tag, books: books.count)
        }
    }

    /// Deletes every tag without books («Borrar las etiquetas sin libros (n)»). Returns how many.
    @discardableResult
    public func deleteUnusedTags() throws -> Int {
        try write { try db.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM book_tags)") }
    }

    /// Positions 0…n−1 in the current order. Call inside a write.
    func normalizeTagPositions(_ bookId: String) throws {
        let rows = try db.query("SELECT tag_id FROM book_tags WHERE book_id = ? ORDER BY position, tag_id", [bookId])
        for (i, r) in rows.enumerated() {
            try db.run("UPDATE book_tags SET position = ? WHERE book_id = ? AND tag_id = ?", [i, bookId, r.string("tag_id") ?? ""])
        }
    }

    /// Adds tags (by key; existing ones on the book are kept where they are) after the book's current tags. Call
    /// inside a write; rewrites nothing else.
    func addTags(_ names: [String], to bookId: String) throws {
        var next = (try db.queryOne("SELECT max(position) AS p FROM book_tags WHERE book_id = ?", [bookId])?.int("p") ?? -1) + 1
        for name in names {
            let tag = try ensureTag(name)
            let exists = try db.queryOne("SELECT 1 AS x FROM book_tags WHERE book_id = ? AND tag_id = ?", [bookId, tag.id]) != nil
            if exists { continue }
            try db.run("INSERT INTO book_tags (book_id, tag_id, position) VALUES (?, ?, ?)", [bookId, tag.id, next])
            next += 1
        }
    }

    /// Removes tags (by key) from a book. Unknown tags are ignored. Call inside a write.
    func removeTags(_ names: [String], from bookId: String) throws {
        for name in names {
            let key = TagRules.key(TagRules.clean(name))
            try db.run("DELETE FROM book_tags WHERE book_id = ? AND tag_id IN (SELECT id FROM tags WHERE name_key = ?)", [bookId, key])
        }
        try normalizeTagPositions(bookId)
    }

    /// Names of a book's tags in book order.
    func tagNames(_ bookId: String) throws -> [String] {
        try db.query("SELECT t.name FROM book_tags bt JOIN tags t ON t.id = bt.tag_id WHERE bt.book_id = ? ORDER BY bt.position, t.id",
                     [bookId]).compactMap { $0.string("name") }
    }

    /// Bumps `updated_at` and rewrites `meta_fts` of each book. Call inside a write.
    func touchBooks(_ ids: [String], now: Int64) throws {
        for id in Set(ids) {
            try db.run("UPDATE books SET updated_at = ? WHERE id = ?", [now, id])
            try rewriteMetaIndex(id)
        }
    }
}
