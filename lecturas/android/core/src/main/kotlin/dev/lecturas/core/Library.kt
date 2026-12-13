@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.CanonicalJson
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaClock
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.LibretaStore
import dev.libreta.core.SchemaMigrator
import dev.libreta.core.SortKey
import dev.libreta.core.SqlRow
import dev.libreta.core.SqliteDatabase
import java.io.File

// Storage/Library.swift, Library/Book.swift, Library/Categories.swift and Library/Tags.swift of LecturasCore.

/**
 * One Lecturas library (`LECTURAS_HOME`): the database, the stored books, covers and the notes store.
 *
 * Thread-safe: the connection is serialized by LibretaCore's wrapper; writes are `BEGIN IMMEDIATE` transactions, so
 * the app and the CLI can write the same library (WAL, busy timeout). Open one `Library` per process and share it.
 */
class Library(
    val location: LecturasLocation,
    val clock: LibretaClock = LibretaClock.system,
    maintenance: Boolean = true,
) : AutoCloseable {
    val db: SqliteDatabase
    private val notesLock = Any()
    private var notes: LibretaStore? = null

    init {
        location.ensureExists()
        db = SqliteDatabase(location.databaseFile.path)
        SchemaMigrator.migrate(db, LecturasSchema.migrations) { v ->
            Errors.invalid("La biblioteca es de una versión más nueva de Lecturas (esquema $v)", hint = "Actualizá Lecturas")
        }
        if (maintenance) cleanTemporaryFiles()
    }

    constructor(home: File, clock: LibretaClock = LibretaClock.system, maintenance: Boolean = true) :
        this(LecturasLocation(home), clock, maintenance)

    fun now(): Long = clock.now()

    /** Schema version of the open database. */
    val schemaVersion: Int get() = db.userVersion

    /** Runs `body` in one write transaction (`BEGIN IMMEDIATE`; nested calls are savepoints). */
    fun <T> write(body: () -> T): T = db.writeTransaction(body)

    /** Runs `body` in one read transaction (a consistent snapshot). */
    fun <T> read(body: () -> T): T = db.readTransaction(body)

    /** `PRAGMA data_version`: changes when another process commits (apps poll it to reload). */
    fun dataVersion(): Int = db.dataVersion()

    fun integrityCheck(): String = db.integrityCheck()

    /** `PRAGMA foreign_key_check` rows as «table → parent». */
    fun foreignKeyCheck(): List<String> =
        db.query("PRAGMA foreign_key_check").map { "${it.string("table") ?: "?"} → ${it.string("parent") ?: "?"}" }

    /** The notes store (`notes/`, a LibretaCore library), opened on first use with the same clock. */
    fun notesStore(): LibretaStore = synchronized(notesLock) {
        notes ?: LibretaStore(location.notesDir, clock).also { notes = it }
    }

    /**
     * Removes entries of `tmp/` (except `tmp/outbox/` itself, whose files follow the same rule) last modified more
     * than a day ago. Never fails: leftovers stay for the next launch.
     */
    fun cleanTemporaryFiles(olderThanMs: Long = 86_400_000) {
        val limit = System.currentTimeMillis() - olderThanMs
        fun sweep(dir: File) {
            for (item in dir.listFiles() ?: return) {
                if (item.absoluteFile.normalize() == location.outboxDir.absoluteFile.normalize()) { sweep(item); continue }
                if (item.lastModified() < limit) runCatching { item.deleteRecursively() }
            }
        }
        sweep(location.tmpDir)
    }

    override fun close() {
        synchronized(notesLock) { runCatching { notes?.close() }; notes = null }
        db.close()
    }
}

enum class BookFormat(val raw: String) {
    PDF("pdf"), EPUB("epub");

    val fileExtension: String get() = raw

    companion object {
        fun of(raw: String): BookFormat? = entries.firstOrNull { it.raw == raw }
    }
}

/** Text indexing state of a book (docs/SPEC.md «Import pipeline» step 7). */
enum class TextState(val raw: String) {
    PENDING("pending"), INDEXING("indexing"), DONE("done"), NONE("none"), FAILED("failed");

    companion object {
        fun of(raw: String): TextState? = entries.firstOrNull { it.raw == raw }
    }
}

/** Length buckets (docs/SPEC.md «Length»; pinned by `pure/length.json`): Corto < 100, Medio 100–300, Largo > 300. */
enum class LengthBucket(val raw: String, val label: String, val selectedLabel: String) {
    CORTO("corto", "Corto", "Corto · <100 p."),
    MEDIO("medio", "Medio", "Medio · 100–300 p."),
    LARGO("largo", "Largo", "Largo · 300+ p.");

    companion object {
        fun of(pages: Int): LengthBucket = if (pages < 100) CORTO else if (pages <= 300) MEDIO else LARGO
        fun of(raw: String): LengthBucket? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * `books.cover_json` (docs/SPEC.md «Data model»): what is shown (`mode`), where `covers/<id>.jpg` came from
 * (`source`, null when the book has no cover image, then `mode` is always generated), the PDF page for `pdf-page`, the
 * palette color (null = automatic, from the title) and whether the generated cover shows the author.
 */
class BookCover(mode: Mode, val source: Source?, page: Int? = null, val color: String? = null, val showAuthor: Boolean = true) {
    enum class Mode(val raw: String) { BOOK("book"), GENERATED("generated") }
    enum class Source(val raw: String) { EPUB("epub"), PDF_PAGE("pdf-page"), IMAGE("image") }

    val mode: Mode = if (source == null) Mode.GENERATED else mode
    val page: Int? = if (source == Source.PDF_PAGE) page else null

    fun copy(
        mode: Mode = this.mode, source: Source? = this.source, page: Int? = this.page, color: String? = this.color,
        showAuthor: Boolean = this.showAuthor,
    ) = BookCover(mode, source, page, color, showAuthor)

    val json: JsonValue
        get() = obj(
            "mode" to JsonValue.Str(mode.raw), "source" to jsonOptString(source?.raw), "page" to jsonOptInt(page),
            "color" to jsonOptString(color), "showAuthor" to JsonValue.Bool(showAuthor),
        )

    override fun equals(other: Any?) = other is BookCover && other.json == json
    override fun hashCode() = json.hashCode()

    companion object {
        /** A book without a cover image. */
        val generated = BookCover(Mode.GENERATED, null)

        fun fromJson(json: JsonValue?): BookCover {
            val f = JsonFields(json, "portada")
            val mode = Mode.entries.firstOrNull { it.raw == f.string("mode") } ?: throw f.fail("mode", "debe ser «book» o «generated»")
            val source = f.optionalString("source")?.let { s ->
                Source.entries.firstOrNull { it.raw == s } ?: throw f.fail("source", "debe ser «epub», «pdf-page» o «image»")
            }
            val color = f.optionalString("color")
            if (color != null && CoverPalette.entry(color) == null) throw f.fail("color", "no es un color de la paleta")
            return BookCover(mode, source, f.optionalInt("page", 1..10_000), color, f.bool("showAuthor", true))
        }
    }
}

/** Reading progress of a book (docs/SPEC.md «Reader» Progress, D21). */
data class BookProgress(
    val locator: Locator,
    /** 0…1. */
    val fraction: Double,
    /** PDF page (1-based), null for EPUB. */
    val page: Int?,
    /** EPUB chapter label, null for PDF. */
    val chapter: String?,
    val updatedAt: Long,
    /** Set when the book was finished (D21); null = not finished. */
    val finishedAt: Long?,
) {
    val finished: Boolean get() = finishedAt != null
}

/** One book of the library, as listings and the ficha show it. */
data class Book(
    val id: String,
    val sha256: String,
    val format: BookFormat,
    /** Name of the stored copy inside `books/`. */
    val fileName: String,
    /** File name it was loaded from (no directory). */
    val originalName: String,
    val byteSize: Long,
    val title: String,
    val author: String,
    val year: Int?,
    val publisher: String,
    val isbn: String,
    val language: String,
    val category: Category,
    /** Tag names in book order. */
    val tags: List<String>,
    /** PDF pages; EPUB: the estimate ⌈letters ÷ 1800⌉. */
    val pageCount: Int,
    /** EPUB chapters (top-level TOC entries, else linear spine items), null for PDF. */
    val chapterCount: Int?,
    val tocCount: Int,
    /** PDF page-label ranges (A6, D20) as stored, null when the book has none. */
    val pageLabels: JsonValue?,
    val cover: BookCover,
    /** `#RRGGBB` of the cover shown (the Focus tint derives from it). */
    val coverColor: String,
    val textState: TextState,
    val textUnitsDone: Int,
    val textError: String?,
    val titleKey: String,
    val authorKey: String,
    val addedAt: Long,
    val updatedAt: Long,
    val openedAt: Long?,
    /** Set while a deletion can still be undone (D16); listings never show such books. */
    val deletedAt: Long?,
    val progress: BookProgress?,
) {
    val length: LengthBucket get() = LengthBucket.of(pageCount)

    /** The CLI's `Book` object (docs/SPEC.md «CLI»): keys sorted, timestamps in ms. */
    val json: JsonValue
        get() {
            val p = progress
            val progressJson: JsonValue = if (p == null) JsonValue.Null else {
                val o = linkedMapOf(
                    "fraction" to JsonValue.Num(p.fraction), "page" to jsonOptInt(p.page),
                    "chapter" to jsonOptString(p.chapter), "finished" to JsonValue.Bool(p.finished),
                )
                if (p.page != null) o["pageLabel"] = JsonValue.Str(PageLabels.label(pageLabels, p.page))
                JsonValue.Obj(o)
            }
            return obj(
                "id" to JsonValue.Str(id), "title" to JsonValue.Str(title), "author" to JsonValue.Str(author),
                "year" to jsonOptInt(year), "publisher" to JsonValue.Str(publisher), "isbn" to JsonValue.Str(isbn),
                "language" to JsonValue.Str(language), "format" to JsonValue.Str(format.raw), "category" to category.refJson,
                "tags" to arr(tags.map { JsonValue.Str(it) }), "pages" to num(pageCount), "chapters" to jsonOptInt(chapterCount),
                "toc" to num(tocCount), "length" to JsonValue.Str(length.raw), "fileName" to JsonValue.Str(fileName),
                "originalName" to JsonValue.Str(originalName), "sha256" to JsonValue.Str(sha256), "bytes" to num(byteSize),
                "addedAt" to num(addedAt), "updatedAt" to num(updatedAt), "openedAt" to jsonOptLong(openedAt),
                "progress" to progressJson, "cover" to cover.json, "coverColor" to JsonValue.Str(coverColor),
                "text" to JsonValue.Str(textState.raw),
            )
        }

    companion object {
        /** SELECT list joining what a `Book` needs (categories `c`, files `f`, progress `p`). */
        const val SELECT_SQL = """SELECT b.*, f.format AS f_format, f.file_name AS f_file_name, f.byte_size AS f_byte_size,
       c.id AS c_id, c.name AS c_name, c.builtin AS c_builtin, c.sort_key AS c_sort_key,
       c.created_at AS c_created_at, c.updated_at AS c_updated_at,
       p.locator_json AS p_locator, p.fraction AS p_fraction, p.page AS p_page, p.chapter AS p_chapter,
       p.updated_at AS p_updated_at, p.finished_at AS p_finished_at
FROM books b
JOIN files f ON f.sha256 = b.file_sha256
JOIN categories c ON c.id = b.category_id
LEFT JOIN progress p ON p.book_id = b.id"""

        fun fromRow(r: SqlRow, tags: List<String>): Book {
            val category = Category(
                r.string("c_id") ?: "", r.string("c_name") ?: "", r.string("c_builtin"), r.string("c_sort_key") ?: "a0",
                r.long("c_created_at") ?: 0, r.long("c_updated_at") ?: 0,
            )
            val progress = r.string("p_locator")?.let { text ->
                runCatching { Locator.fromJsonText(text) }.getOrNull()?.let { loc ->
                    BookProgress(
                        loc, r.double("p_fraction") ?: 0.0, r.int("p_page"), r.string("p_chapter"), r.long("p_updated_at") ?: 0,
                        r.long("p_finished_at"),
                    )
                }
            }
            val cover = r.string("cover_json")?.let { t ->
                runCatching { BookCover.fromJson(JsonValue.parse(t)) }.getOrNull()
            } ?: BookCover.generated
            return Book(
                id = r.string("id") ?: "", sha256 = r.string("file_sha256") ?: "",
                format = BookFormat.of(r.string("f_format") ?: "pdf") ?: BookFormat.PDF,
                fileName = r.string("f_file_name") ?: "", originalName = r.string("original_name") ?: "",
                byteSize = r.long("f_byte_size") ?: 0, title = r.string("title") ?: "", author = r.string("author") ?: "",
                year = r.int("year"), publisher = r.string("publisher") ?: "", isbn = r.string("isbn") ?: "",
                language = r.string("language") ?: "", category = category, tags = tags, pageCount = r.int("page_count") ?: 0,
                chapterCount = r.int("chapter_count"), tocCount = r.int("toc_count") ?: 0,
                pageLabels = r.string("page_labels_json")?.let { runCatching { JsonValue.parse(it) }.getOrNull() },
                cover = cover, coverColor = r.string("cover_color") ?: "#3A3A3C",
                textState = TextState.of(r.string("text_state") ?: "pending") ?: TextState.PENDING,
                textUnitsDone = r.int("text_units_done") ?: 0, textError = r.string("text_error"),
                titleKey = r.string("title_key") ?: "", authorKey = r.string("author_key") ?: "",
                addedAt = r.long("added_at") ?: 0, updatedAt = r.long("updated_at") ?: 0, openedAt = r.long("opened_at"),
                deletedAt = r.long("deleted_at"), progress = progress,
            )
        }
    }
}

internal fun num(v: Int): JsonValue = JsonValue.Num(v.toDouble())
internal fun num(v: Long): JsonValue = JsonValue.Num(v.toDouble())

// MARK: Categories

/**
 * A book category (docs/SPEC.md «Data model» Categories). Eight built-ins (`builtin` = their slug) are created by the
 * first migration and cannot be renamed or deleted; the user's own come after them in creation order.
 */
data class Category(
    val id: String,
    val name: String,
    /** Slug of a built-in category, null for the user's own. */
    val builtin: String?,
    val sortKey: String,
    val createdAt: Long,
    val updatedAt: Long,
) {
    /** A built-in category's slug, plural name (chips, filters, pickers) and singular name (one book's category, D12). */
    data class Builtin(val id: String, val slug: String, val name: String, val singular: String)

    /** The singular form when built in (D12), else the name. */
    val singularName: String get() = Format.categorySingular(builtin, name)

    /** `{id, name, builtin}` (the shape inside `Book`). */
    val refJson: JsonValue
        get() = obj("id" to JsonValue.Str(id), "name" to JsonValue.Str(name), "builtin" to jsonOptString(builtin))

    companion object {
        /** The built-ins in their order (ids fixed by the migration). */
        val builtins = listOf(
            Builtin("ymnm4hazg94ya8st", "libros", "Libros", "Libro"),
            Builtin("92kzbsprpyf2shrf", "novelas", "Novelas", "Novela"),
            Builtin("sh7mfvmrrq7w49z2", "libros-de-texto", "Libros de texto", "Libro de texto"),
            Builtin("idzhrticszxyqqty", "papers", "Papers", "Paper"),
            Builtin("7ftauszjbnexnmca", "apuntes", "Apuntes", "Apunte"),
            Builtin("h7i6mjymath2vrz5", "ejercicios", "Ejercicios", "Ejercicio"),
            Builtin("hd3h5a9axyh8xxj5", "guias-teoricas", "Guías teóricas", "Guía teórica"),
            Builtin("pjtghjkiqrfhu2wf", "guias-practicas", "Guías prácticas", "Guía práctica"),
        )

        /** «Libros»: the default category of every new book. */
        val defaultId: String = builtins[0].id
        /** The two guide categories, shown as one chip «Guías» in the library's chip row. */
        val guideSlugs = setOf("guias-teoricas", "guias-practicas")
        /** Longest user category name, in Unicode scalars. */
        const val MAX_NAME_LENGTH = 40

        fun fromRow(row: SqlRow) = Category(
            row.string("id") ?: "", row.string("name") ?: "", row.string("builtin"), row.string("sort_key") ?: "a0",
            row.long("created_at") ?: 0, row.long("updated_at") ?: 0,
        )

        /** Sanitizes a category name like a tag (`TagRules.sanitize`), 1–40 scalars. */
        fun sanitize(raw: String): String {
            val name = TagRules.clean(raw)
            if (name.isEmpty()) throw Errors.invalid("El nombre de la categoría no puede estar vacío")
            if (TextKey.scalarCount(name) > MAX_NAME_LENGTH) {
                throw Errors.invalid("El nombre de la categoría no puede tener más de $MAX_NAME_LENGTH caracteres")
            }
            return name
        }
    }
}

/** A category with its number of (live) books. */
data class CategoryCount(val category: Category, val books: Int) {
    val json: JsonValue
        get() = obj(
            "id" to JsonValue.Str(category.id), "name" to JsonValue.Str(category.name),
            "builtin" to jsonOptString(category.builtin), "books" to num(books),
        )
}

/** Every category in order (built-ins first, then the user's in creation order) with its live book count. */
fun Library.categories(): List<CategoryCount> = db.query(
    """SELECT c.*, (SELECT count(*) FROM books b WHERE b.category_id = c.id AND b.deleted_at IS NULL) AS n
       FROM categories c ORDER BY c.sort_key, c.created_at, c.id""",
).map { CategoryCount(Category.fromRow(it), it.int("n") ?: 0) }

fun Library.category(id: String): Category? = db.queryOne("SELECT * FROM categories WHERE id = ?", id)?.let(Category::fromRow)

/** The category whose id, built-in slug or name key matches `ref`; null when none does. */
fun Library.findCategory(ref: String): Category? {
    category(ref)?.let { return it }
    db.queryOne("SELECT * FROM categories WHERE builtin = ?", ref)?.let { return Category.fromRow(it) }
    return db.queryOne("SELECT * FROM categories WHERE name_key = ?", TextKey.key(TagRules.clean(ref)))?.let(Category::fromRow)
}

/** `findCategory` or `not_found` «No existe la categoría «x»». */
fun Library.requireCategory(ref: String): Category =
    findCategory(ref) ?: throw Errors.notFound("No existe la categoría «$ref»", hint = "Mirá las categorías con «lecturas category list»")

/** Creates a user category after the existing ones. `conflict` when its key is taken by any category. */
fun Library.createCategory(rawName: String): Category {
    val name = Category.sanitize(rawName)
    val key = TextKey.key(name)
    return write {
        db.queryOne("SELECT name FROM categories WHERE name_key = ?", key)?.let {
            throw Errors.conflict("Ya existe la categoría «${it.string("name") ?: name}»")
        }
        val last = db.queryOne("SELECT max(sort_key) AS k FROM categories")?.string("k")
        val sortKey = SortKey.between(last, null)
        val now = now()
        val c = Category(IdGenerator.make(), name, null, sortKey, now, now)
        db.run(
            "INSERT INTO categories (id, name, name_key, builtin, sort_key, created_at, updated_at) VALUES (?, ?, ?, NULL, ?, ?, ?)",
            c.id, c.name, key, c.sortKey, now, now,
        )
        c
    }
}

/**
 * Renames a user category. Built-ins: `invalid` «Las categorías de fábrica no se cambian». Another category with the
 * new key: `conflict`. Renaming to its own key changes the display name.
 */
fun Library.renameCategory(ref: String, rawName: String): Category {
    val name = Category.sanitize(rawName)
    val key = TextKey.key(name)
    return write {
        val c = requireCategory(ref)
        if (c.builtin != null) throw Errors.invalid("Las categorías de fábrica no se cambian")
        db.queryOne("SELECT id, name FROM categories WHERE name_key = ? AND id <> ?", key, c.id)?.let {
            throw Errors.conflict("Ya existe la categoría «${it.string("name") ?: name}»")
        }
        val now = now()
        db.run("UPDATE categories SET name = ?, name_key = ?, updated_at = ? WHERE id = ?", name, key, now, c.id)
        db.run("UPDATE books SET updated_at = ? WHERE category_id = ?", now, c.id)
        c.copy(name = name, updatedAt = now)
    }
}

/** Deletes a user category; its books move to «Libros» (one transaction). Returns it and the number of books moved. */
fun Library.deleteCategory(ref: String): Pair<Category, Int> = write {
    val c = requireCategory(ref)
    if (c.builtin != null) throw Errors.invalid("Las categorías de fábrica no se cambian")
    val now = now()
    val moved = db.run("UPDATE books SET category_id = ?, updated_at = ? WHERE category_id = ?", Category.defaultId, now, c.id)
    db.run("DELETE FROM categories WHERE id = ?", c.id)
    c to moved
}

// MARK: Tags

/**
 * Tag rules (docs/SPEC.md «Data model» Tags; pinned by `pure/tags.json`): a tag is stored as typed and compared by its
 * key.
 */
object TagRules {
    const val MAX_LENGTH = 64

    /**
     * NFC, runs of whitespace and control characters → one space, trimmed, leading `#` removed (and the spaces after
     * them): «  #Juegos   de rol » → «Juegos de rol». May be empty.
     */
    fun clean(raw: String): String {
        var s = TextKey.collapse(raw)
        while (s.startsWith("#")) s = TextKey.collapse(s.substring(1))
        return s
    }

    /** `clean`, then 1–64 scalars or `invalid`. */
    fun sanitize(raw: String): String {
        val s = clean(raw)
        if (s.isEmpty()) throw Errors.invalid("La etiqueta no puede estar vacía")
        if (TextKey.scalarCount(s) > MAX_LENGTH) throw Errors.invalid("La etiqueta no puede tener más de $MAX_LENGTH caracteres")
        return s
    }

    /** The comparison key (`TextKey.key`): «Año» and «Ano» are two tags. */
    fun key(name: String): String = TextKey.key(name)
}

data class Tag(val id: String, val name: String, val createdAt: Long, val updatedAt: Long) {
    companion object {
        fun fromRow(row: SqlRow) = Tag(row.string("id") ?: "", row.string("name") ?: "", row.long("created_at") ?: 0, row.long("updated_at") ?: 0)
    }
}

/** A tag with its number of live books. */
data class TagCount(val tag: Tag, val books: Int) {
    val json: JsonValue get() = obj("id" to JsonValue.Str(tag.id), "name" to JsonValue.Str(tag.name), "books" to num(books))
}

/** Every tag with its count of live books, by name key (ties by id). */
fun Library.tags(): List<TagCount> = db.query(
    """SELECT t.*, (SELECT count(*) FROM book_tags bt JOIN books b ON b.id = bt.book_id
                    WHERE bt.tag_id = t.id AND b.deleted_at IS NULL) AS n
       FROM tags t ORDER BY t.name_key, t.id""",
).map { TagCount(Tag.fromRow(it), it.int("n") ?: 0) }

/** Tags whose key starts with `prefix`'s key (autocomplete), most used first, then by key. */
fun Library.tagSuggestions(prefix: String, limit: Int = 20): List<TagCount> {
    val key = TagRules.key(TagRules.clean(prefix))
    return tags().filter { it.tag.name.isNotEmpty() && TagRules.key(it.tag.name).startsWith(key) }
        .sortedWith { a, b ->
            if (a.books != b.books) b.books.compareTo(a.books) else TagRules.key(a.tag.name).compareTo(TagRules.key(b.tag.name))
        }
        .take(limit)
}

fun Library.findTag(ref: String): Tag? {
    db.queryOne("SELECT * FROM tags WHERE id = ?", ref)?.let { return Tag.fromRow(it) }
    return db.queryOne("SELECT * FROM tags WHERE name_key = ?", TagRules.key(TagRules.clean(ref)))?.let(Tag::fromRow)
}

fun Library.requireTag(ref: String): Tag = findTag(ref) ?: throw Errors.notFound("No existe la etiqueta «$ref»")

/** The tag with `name`'s key, created when missing (its display name is the first spelling). Call inside a write. */
internal fun Library.ensureTag(rawName: String): Tag {
    val name = TagRules.sanitize(rawName)
    val key = TagRules.key(name)
    db.queryOne("SELECT * FROM tags WHERE name_key = ?", key)?.let { return Tag.fromRow(it) }
    val now = now()
    val id = IdGenerator.make()
    db.run("INSERT INTO tags (id, name, name_key, created_at, updated_at) VALUES (?, ?, ?, ?, ?)", id, name, key, now, now)
    return Tag.fromRow(db.queryOne("SELECT * FROM tags WHERE id = ?", id)!!)
}

/** Creates a tag without books; an existing key returns the existing tag. */
fun Library.createTag(rawName: String): Tag = write { ensureTag(rawName) }

/**
 * Renames a tag. To its own key: changes the display name. To another tag's key: `conflict` «Ya existe «X».» unless
 * `merge`, which moves its books to the other tag (books keep one copy, at the earlier position) and deletes it.
 */
fun Library.renameTag(ref: String, rawName: String, merge: Boolean = false): Tag {
    val name = TagRules.sanitize(rawName)
    val key = TagRules.key(name)
    return write {
        val tag = requireTag(ref)
        val now = now()
        var affected = db.query("SELECT book_id FROM book_tags WHERE tag_id = ?", tag.id).mapNotNull { it.string("book_id") }
        val other = db.queryOne("SELECT * FROM tags WHERE name_key = ? AND id <> ?", key, tag.id)?.let(Tag::fromRow)
        if (other != null) {
            if (!merge) throw Errors.conflict("Ya existe «${other.name}».", hint = "Usá --merge para unir las dos etiquetas")
            for (bookId in affected) {
                val mine = db.queryOne("SELECT position FROM book_tags WHERE book_id = ? AND tag_id = ?", bookId, tag.id)?.int("position") ?: 0
                val theirs = db.queryOne("SELECT position FROM book_tags WHERE book_id = ? AND tag_id = ?", bookId, other.id)?.int("position")
                if (theirs != null) {
                    if (mine < theirs) db.run("UPDATE book_tags SET position = ? WHERE book_id = ? AND tag_id = ?", mine, bookId, other.id)
                } else {
                    db.run("INSERT INTO book_tags (book_id, tag_id, position) VALUES (?, ?, ?)", bookId, other.id, mine)
                }
            }
            db.run("DELETE FROM tags WHERE id = ?", tag.id)
            db.run("UPDATE tags SET updated_at = ? WHERE id = ?", now, other.id)
            for (bookId in affected) normalizeTagPositions(bookId)
            touchBooks(affected, now)
            return@write Tag.fromRow(db.queryOne("SELECT * FROM tags WHERE id = ?", other.id)!!)
        }
        db.run("UPDATE tags SET name = ?, name_key = ?, updated_at = ? WHERE id = ?", name, key, now, tag.id)
        affected = affected.toSet().sorted()
        touchBooks(affected, now)
        Tag.fromRow(db.queryOne("SELECT * FROM tags WHERE id = ?", tag.id)!!)
    }
}

/** Deletes a tag (removed from every book). Returns it with the number of books it was on. */
fun Library.deleteTag(ref: String): TagCount = write {
    val tag = requireTag(ref)
    val books = db.query("SELECT book_id FROM book_tags WHERE tag_id = ?", tag.id).mapNotNull { it.string("book_id") }
    db.run("DELETE FROM tags WHERE id = ?", tag.id)
    val now = now()
    for (b in books) normalizeTagPositions(b)
    touchBooks(books, now)
    TagCount(tag, books.size)
}

/** Deletes every tag without books. Returns how many. */
fun Library.deleteUnusedTags(): Int = write { db.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM book_tags)") }

/** Positions 0…n−1 in the current order. Call inside a write. */
internal fun Library.normalizeTagPositions(bookId: String) {
    val rows = db.query("SELECT tag_id FROM book_tags WHERE book_id = ? ORDER BY position, tag_id", bookId)
    rows.forEachIndexed { i, r ->
        db.run("UPDATE book_tags SET position = ? WHERE book_id = ? AND tag_id = ?", i, bookId, r.string("tag_id") ?: "")
    }
}

/** Adds tags (by key; existing ones on the book stay where they are) after the book's current tags. Call inside a write. */
internal fun Library.addTags(names: List<String>, bookId: String) {
    var next = (db.queryOne("SELECT max(position) AS p FROM book_tags WHERE book_id = ?", bookId)?.int("p") ?: -1) + 1
    for (name in names) {
        val tag = ensureTag(name)
        if (db.queryOne("SELECT 1 AS x FROM book_tags WHERE book_id = ? AND tag_id = ?", bookId, tag.id) != null) continue
        db.run("INSERT INTO book_tags (book_id, tag_id, position) VALUES (?, ?, ?)", bookId, tag.id, next)
        next += 1
    }
}

/** Removes tags (by key) from a book. Unknown tags are ignored. Call inside a write. */
internal fun Library.removeTags(names: List<String>, bookId: String) {
    for (name in names) {
        val key = TagRules.key(TagRules.clean(name))
        db.run("DELETE FROM book_tags WHERE book_id = ? AND tag_id IN (SELECT id FROM tags WHERE name_key = ?)", bookId, key)
    }
    normalizeTagPositions(bookId)
}

/** Names of a book's tags in book order. */
internal fun Library.tagNames(bookId: String): List<String> = db.query(
    "SELECT t.name FROM book_tags bt JOIN tags t ON t.id = bt.tag_id WHERE bt.book_id = ? ORDER BY bt.position, t.id", bookId,
).mapNotNull { it.string("name") }

/** Bumps `updated_at` and rewrites `meta_fts` of each book. Call inside a write. */
internal fun Library.touchBooks(ids: List<String>, now: Long) {
    for (id in LinkedHashSet(ids)) {
        db.run("UPDATE books SET updated_at = ? WHERE id = ?", now, id)
        rewriteMetaIndex(id)
    }
}

/** PDF page labels as Lecturas stores them (Reader/ReaderFormat.swift `PageLabels`, D20). */
object PageLabels {
    /** The document's `/PageLabels` ranges (A6) as stored JSON; null when none or every label equals its page number. */
    fun read(file: dev.libreta.core.PdfFile): JsonValue? {
        val ranges = dev.libreta.core.PdfPageLabels.read(file)
        if (ranges.isEmpty()) return null
        var trivial = true
        for (i in 0 until file.pageCount) {
            if (dev.libreta.core.PdfPageLabels.label(ranges, i) != (i + 1).toString()) { trivial = false; break }
        }
        return if (trivial) null else JsonValue.Arr(ranges.map { it.json })
    }

    /** The ranges of stored JSON (invalid entries skipped). */
    fun ranges(json: JsonValue?): List<dev.libreta.core.PdfPageLabelRange> =
        json?.arrayValue?.mapNotNull { dev.libreta.core.PdfPageLabelRange.fromJson(it) } ?: emptyList()

    /** The printed label of physical page `page` (1-based), or the number itself. */
    fun label(ranges: JsonValue?, page: Int): String {
        val r = ranges(ranges)
        if (r.isEmpty()) return page.toString()
        val l = dev.libreta.core.PdfPageLabels.label(r, page - 1)
        return if (l.isNullOrEmpty()) page.toString() else l
    }

    /**
     * The first physical page (1-based, ≤ `pageCount`) whose label is `label` (exactly, else ignoring case with
     * `TextKey.lower`); without labels, the number itself when it is a page. null when none.
     */
    fun page(label: String, ranges: JsonValue?, pageCount: Int): Int? {
        val wanted = label.trim(' ')
        if (wanted.isEmpty() || pageCount < 1) return null
        val r = ranges(ranges)
        if (r.isEmpty()) return wanted.toIntOrNull()?.takeIf { it in 1..pageCount }
        val labels = (1..pageCount).map { label(ranges, it) }
        labels.indexOf(wanted).takeIf { it >= 0 }?.let { return it + 1 }
        val key = TextKey.lower(wanted)
        labels.indexOfFirst { TextKey.lower(it) == key }.takeIf { it >= 0 }?.let { return it + 1 }
        return null
    }
}

internal fun canonicalText(v: JsonValue): String = CanonicalJson.string(v)
