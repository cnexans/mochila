import Foundation
@_spi(Lecturas) import LibretaCore

/// A book category (docs/SPEC.md «Data model» Categories). Eight built-ins (`builtin` = their slug) are created by the
/// first migration and cannot be renamed or deleted; the user's own come after them in creation order.
public struct Category: Hashable, Sendable {
    public var id: String
    public var name: String
    /// Slug of a built-in category, nil for the user's own.
    public var builtin: String?
    public var sortKey: String
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String, name: String, builtin: String?, sortKey: String, createdAt: Int64, updatedAt: Int64) {
        self.id = id; self.name = name; self.builtin = builtin; self.sortKey = sortKey
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    /// A built-in category's slug, plural name (chips, filters, pickers) and singular name (one book's category, D12).
    public struct Builtin: Hashable, Sendable {
        public let id: String
        public let slug: String
        public let name: String
        public let singular: String
    }

    /// The built-ins in their order (ids fixed by the migration).
    public static let builtins: [Builtin] = [
        Builtin(id: "ymnm4hazg94ya8st", slug: "libros", name: "Libros", singular: "Libro"),
        Builtin(id: "92kzbsprpyf2shrf", slug: "novelas", name: "Novelas", singular: "Novela"),
        Builtin(id: "sh7mfvmrrq7w49z2", slug: "libros-de-texto", name: "Libros de texto", singular: "Libro de texto"),
        Builtin(id: "idzhrticszxyqqty", slug: "papers", name: "Papers", singular: "Paper"),
        Builtin(id: "7ftauszjbnexnmca", slug: "apuntes", name: "Apuntes", singular: "Apunte"),
        Builtin(id: "h7i6mjymath2vrz5", slug: "ejercicios", name: "Ejercicios", singular: "Ejercicio"),
        Builtin(id: "hd3h5a9axyh8xxj5", slug: "guias-teoricas", name: "Guías teóricas", singular: "Guía teórica"),
        Builtin(id: "pjtghjkiqrfhu2wf", slug: "guias-practicas", name: "Guías prácticas", singular: "Guía práctica"),
    ]

    /// «Libros»: the default category of every new book.
    public static let defaultId = builtins[0].id
    /// The two guide categories, shown as one chip «Guías» in the library's chip row.
    public static let guideSlugs: Set<String> = ["guias-teoricas", "guias-practicas"]

    /// Longest user category name, in Unicode scalars.
    public static let maxNameLength = 40

    /// The singular form when built in (D12), else the name.
    public var singularName: String { Format.categorySingular(builtin: builtin, name: name) }

    /// `{id, name, builtin}` (the shape inside `Book`).
    public var refJSON: JSONValue {
        .object(["id": .string(id), "name": .string(name), "builtin": .optionalString(builtin)])
    }

    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", name: row.string("name") ?? "", builtin: row.string("builtin"),
                  sortKey: row.string("sort_key") ?? "a0", createdAt: row.int64("created_at") ?? 0,
                  updatedAt: row.int64("updated_at") ?? 0)
    }

    /// Sanitizes a category name like a tag (`TagRules.sanitize`), 1–40 scalars.
    public static func sanitize(_ raw: String) throws -> String {
        let name = TagRules.clean(raw)
        guard !name.isEmpty else { throw LibretaError(.invalid, "El nombre de la categoría no puede estar vacío") }
        guard name.unicodeScalars.count <= maxNameLength else {
            throw LibretaError(.invalid, "El nombre de la categoría no puede tener más de \(maxNameLength) caracteres")
        }
        return name
    }
}

/// A category with its number of (live) books.
public struct CategoryCount: Hashable, Sendable {
    public var category: Category
    public var books: Int

    public init(category: Category, books: Int) { self.category = category; self.books = books }

    public var json: JSONValue {
        .object(["id": .string(category.id), "name": .string(category.name), "builtin": .optionalString(category.builtin),
                 "books": .int(books)])
    }
}

extension Library {
    /// Every category in order (built-ins first, then the user's in creation order) with its live book count.
    public func categories() throws -> [CategoryCount] {
        try db.query("""
            SELECT c.*, (SELECT count(*) FROM books b WHERE b.category_id = c.id AND b.deleted_at IS NULL) AS n
            FROM categories c ORDER BY c.sort_key, c.created_at, c.id
            """).map { CategoryCount(category: Category(row: $0), books: $0.int("n") ?? 0) }
    }

    public func category(id: String) throws -> Category? {
        try db.queryOne("SELECT * FROM categories WHERE id = ?", [id]).map(Category.init(row:))
    }

    /// The category whose id, built-in slug or name key matches `ref`; nil when none does.
    public func findCategory(_ ref: String) throws -> Category? {
        if let c = try category(id: ref) { return c }
        if let c = try db.queryOne("SELECT * FROM categories WHERE builtin = ?", [ref]) { return Category(row: c) }
        return try db.queryOne("SELECT * FROM categories WHERE name_key = ?", [TextKey.key(TagRules.clean(ref))])
            .map(Category.init(row:))
    }

    /// `findCategory` or `not_found` «No existe la categoría «x»».
    public func requireCategory(_ ref: String) throws -> Category {
        guard let c = try findCategory(ref) else {
            throw LibretaError(.notFound, "No existe la categoría «\(ref)»", hint: "Mirá las categorías con «lecturas category list»")
        }
        return c
    }

    /// Creates a user category after the existing ones. `conflict` when its key is taken by any category.
    @discardableResult
    public func createCategory(_ rawName: String) throws -> Category {
        let name = try Category.sanitize(rawName)
        let key = TextKey.key(name)
        return try write {
            if let existing = try db.queryOne("SELECT name FROM categories WHERE name_key = ?", [key]) {
                throw LibretaError(.conflict, "Ya existe la categoría «\(existing.string("name") ?? name)»")
            }
            let last = try db.queryOne("SELECT max(sort_key) AS k FROM categories")?.string("k")
            let sortKey = try SortKey.between(last, nil)
            let now = now()
            let c = Category(id: IDGenerator.make(), name: name, builtin: nil, sortKey: sortKey, createdAt: now, updatedAt: now)
            try db.run("INSERT INTO categories (id, name, name_key, builtin, sort_key, created_at, updated_at) VALUES (?, ?, ?, NULL, ?, ?, ?)",
                       [c.id, c.name, key, c.sortKey, now, now])
            return c
        }
    }

    /// Renames a user category. Built-ins: `invalid` «Las categorías de fábrica no se cambian». Another category with
    /// the new key: `conflict`. Renaming to its own key changes the display name.
    @discardableResult
    public func renameCategory(_ ref: String, to rawName: String) throws -> Category {
        let name = try Category.sanitize(rawName)
        let key = TextKey.key(name)
        return try write {
            var c = try requireCategory(ref)
            guard c.builtin == nil else { throw LibretaError(.invalid, "Las categorías de fábrica no se cambian") }
            if let other = try db.queryOne("SELECT id, name FROM categories WHERE name_key = ? AND id <> ?", [key, c.id]) {
                throw LibretaError(.conflict, "Ya existe la categoría «\(other.string("name") ?? name)»")
            }
            c.name = name
            c.updatedAt = now()
            try db.run("UPDATE categories SET name = ?, name_key = ?, updated_at = ? WHERE id = ?", [name, key, c.updatedAt, c.id])
            try db.run("UPDATE books SET updated_at = ? WHERE category_id = ?", [c.updatedAt, c.id])
            return c
        }
    }

    /// Deletes a user category; its books move to «Libros» (one transaction). Returns the number of books moved.
    @discardableResult
    public func deleteCategory(_ ref: String) throws -> (category: Category, moved: Int) {
        try write {
            let c = try requireCategory(ref)
            guard c.builtin == nil else { throw LibretaError(.invalid, "Las categorías de fábrica no se cambian") }
            let now = now()
            let moved = try db.run("UPDATE books SET category_id = ?, updated_at = ? WHERE category_id = ?", [Category.defaultId, now, c.id])
            try db.run("DELETE FROM categories WHERE id = ?", [c.id])
            return (c, moved)
        }
    }
}
