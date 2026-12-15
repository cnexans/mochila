@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.Titles
import dev.libreta.core.collectGarbage
import dev.libreta.core.notebook

// Library/Library+Books.swift of LecturasCore: filters, sort orders, reading, editing, progress, deleting.

/**
 * Filters of the library (docs/SPEC.md «Library UI» chips): categories OR, lengths OR, tags AND (a book must carry
 * every selected tag, compared by key), groups combined with AND.
 */
data class BookFilter(
    val categoryIds: Set<String> = emptySet(),
    val lengths: Set<LengthBucket> = emptySet(),
    /** Tag names or keys; a book must carry all of them. */
    val tags: List<String> = emptyList(),
    val subjectHashes: Set<String>? = null,
) {
    val isEmpty: Boolean get() = categoryIds.isEmpty() && lengths.isEmpty() && tags.isEmpty() && subjectHashes == null

    fun matches(book: Book): Boolean {
        if (subjectHashes != null && book.sha256 !in subjectHashes) return false
        if (categoryIds.isNotEmpty() && book.category.id !in categoryIds) return false
        if (lengths.isNotEmpty() && book.length !in lengths) return false
        if (tags.isNotEmpty()) {
            val keys = book.tags.map(TagRules::key).toSet()
            for (t in tags) if (TagRules.key(TagRules.clean(t)) !in keys) return false
        }
        return true
    }

    companion object {
        val NONE = BookFilter()
    }
}

/** Sort orders (docs/SPEC.md «Library UI» Sort). Ties by `title_key`, then id (UTF-16 order), the same in both cores. */
enum class BookSort(val raw: String, val label: String) {
    TITULO("titulo", "Título"),
    AUTOR("autor", "Autor"),
    ANIO("anio", "Año"),
    AGREGADO("agregado", "Recién agregados"),
    LEIDO("leido", "Recién leídos"),
    PAGINAS("paginas", "Páginas");

    /** True when `a` goes before `b`. */
    fun precedes(a: Book, b: Book): Boolean {
        fun tie(): Boolean = if (a.titleKey != b.titleKey) TextKey.precedes(a.titleKey, b.titleKey) else TextKey.precedes(a.id, b.id)
        return when (this) {
            TITULO -> tie()
            AUTOR -> {
                val ea = a.authorKey.isEmpty()
                val eb = b.authorKey.isEmpty()
                if (ea != eb) eb else if (a.authorKey != b.authorKey) TextKey.precedes(a.authorKey, b.authorKey) else tie()
            }
            ANIO -> {
                val x = a.year
                val y = b.year
                when {
                    x != null && y != null && x != y -> x > y
                    x != null && y == null -> true
                    x == null && y != null -> false
                    else -> tie()
                }
            }
            AGREGADO -> if (a.addedAt != b.addedAt) a.addedAt > b.addedAt else tie()
            LEIDO -> {
                val x = a.openedAt
                val y = b.openedAt
                when {
                    x != null && y != null && x != y -> x > y
                    x != null && y == null -> true
                    x == null && y != null -> false
                    else -> if (a.addedAt != b.addedAt) a.addedAt > b.addedAt else tie()
                }
            }
            PAGINAS -> if (a.pageCount != b.pageCount) a.pageCount < b.pageCount else tie()
        }
    }

    /** `books` in this order; `reverse` reverses the whole list. */
    fun sorted(books: List<Book>, reverse: Boolean = false): List<Book> {
        val s = books.sortedWith { a, b -> if (precedes(a, b)) -1 else if (precedes(b, a)) 1 else 0 }
        return if (reverse) s.reversed() else s
    }

    companion object {
        val DEFAULT = LEIDO
        fun of(raw: String): BookSort? = entries.firstOrNull { it.raw == raw }
    }
}

/** A year change of `BookEdit`: `YearChange(null)` clears the year. */
data class YearChange(val year: Int?)

/** Changes of `Library.edit` (null = unchanged). */
data class BookEdit(
    val title: String? = null,
    val author: String? = null,
    val year: YearChange? = null,
    val publisher: String? = null,
    val isbn: String? = null,
    val language: String? = null,
    /** Category id, built-in slug or name. */
    val category: String? = null,
    val addTags: List<String> = emptyList(),
    val removeTags: List<String> = emptyList(),
)

data class BookEditResult(
    val book: Book,
    /** The stored file's previous name when the edit renamed it. */
    val renamedFrom: String?,
    /** Spanish warnings that did not stop the save («El ISBN no parece válido»). */
    val warnings: List<String>,
)

/** Facet counts of the chips (`Library.facetCounts`). */
data class FacetCounts(val categories: Map<String, Int>, val lengths: Map<LengthBucket, Int>, val tags: Map<String, Int>)

// MARK: Reading

/** Live books (not pending deletion) that match `filter`, in `sort` order, at most `limit`. */
fun Library.books(filter: BookFilter = BookFilter.NONE, sort: BookSort = BookSort.DEFAULT, reverse: Boolean = false, limit: Int? = null): List<Book> {
    var list = loadBooks("b.deleted_at IS NULL").filter(filter::matches)
    list = sort.sorted(list, reverse)
    if (limit != null && limit >= 0 && list.size > limit) list = list.take(limit)
    return list
}

/** Number of live books. */
fun Library.bookCount(): Int = db.scalarInt("SELECT count(*) FROM books WHERE deleted_at IS NULL")

/** A book by id (also one pending deletion), null when unknown. */
fun Library.book(id: String): Book? = loadBooks("b.id = ?", id).firstOrNull()

/** `book(id)` or `not_found`. */
fun Library.requireBook(id: String): Book {
    val b = book(id)
    if (b == null || b.deletedAt != null) throw Errors.notFound("No hay ningún libro con id $id")
    return b
}

/** The live book whose file has `sha256`, if any. */
fun Library.bookBySha256(sha256: String): Book? = loadBooks("b.file_sha256 = ? AND b.deleted_at IS NULL", sha256).firstOrNull()

internal fun Library.loadBooks(where: String, vararg args: Any?): List<Book> = read {
    val rows = db.queryList("${Book.SELECT_SQL} WHERE $where", args.toList())
    if (rows.isEmpty()) return@read emptyList()
    val tagsByBook = HashMap<String, MutableList<String>>()
    val tagSql = "SELECT bt.book_id, t.name FROM book_tags bt JOIN tags t ON t.id = bt.tag_id"
    val tagRows = if (rows.size == 1) {
        db.query("$tagSql WHERE bt.book_id = ? ORDER BY bt.position, t.id", rows[0].string("id") ?: "")
    } else {
        db.query("$tagSql ORDER BY bt.book_id, bt.position, t.id")
    }
    for (r in tagRows) tagsByBook.getOrPut(r.string("book_id") ?: "") { ArrayList() }.add(r.string("name") ?: "")
    rows.map { Book.fromRow(it, tagsByBook[it.string("id") ?: ""] ?: emptyList()) }
}

/**
 * Counts per category, length and tag of the live books that match `filter` with that group left out (what the chips
 * show: «Libros 42»).
 */
fun Library.facetCounts(filter: BookFilter = BookFilter.NONE): FacetCounts {
    val all = loadBooks("b.deleted_at IS NULL")
    val categories = LinkedHashMap<String, Int>()
    val lengths = LinkedHashMap<LengthBucket, Int>()
    val tags = LinkedHashMap<String, Int>()
    var f = filter.copy(categoryIds = emptySet())
    for (b in all) if (f.matches(b)) categories[b.category.id] = (categories[b.category.id] ?: 0) + 1
    f = filter.copy(lengths = emptySet())
    for (b in all) if (f.matches(b)) lengths[b.length] = (lengths[b.length] ?: 0) + 1
    for (b in all) if (filter.matches(b)) for (t in b.tags) { val k = TagRules.key(t); tags[k] = (tags[k] ?: 0) + 1 }
    return FacetCounts(categories, lengths, tags)
}

// MARK: Editing

/**
 * Applies an edit (docs/SPEC.md «Ficha» validation): title 1–300, author ≤ 300, publisher ≤ 200 scalars, year
 * 1000–2999, language a BCP 47 code, ISBN per D8 (a bad checksum is a warning). When title, author or year change,
 * the stored file is renamed by `FileNaming` (one transaction; renamed back if the commit fails).
 */
fun Library.edit(bookId: String, change: BookEdit): BookEditResult {
    val warnings = ArrayList<String>()
    var renamedFrom: String? = null
    var renamed: Pair<java.io.File, java.io.File>? = null
    try {
        write {
            val book = requireBook(bookId)
            var title = book.title
            var author = book.author
            var year = book.year
            var publisher = book.publisher
            var isbn = book.isbn
            var language = book.language
            change.title?.let { title = MetadataRules.editTitle(it) }
            change.author?.let { author = MetadataRules.editText(it, MetadataRules.MAX_AUTHOR, "El autor") }
            change.year?.let { year = MetadataRules.editYear(it.year) }
            change.publisher?.let { publisher = MetadataRules.editText(it, MetadataRules.MAX_PUBLISHER, "La editorial") }
            change.isbn?.let {
                val r = ISBN.forEdit(it)
                isbn = r.isbn
                r.warning?.let(warnings::add)
            }
            change.language?.let { language = MetadataRules.editLanguage(it) }
            var categoryId = book.category.id
            change.category?.let { categoryId = requireCategory(it).id }
            val now = now()
            db.run(
                """UPDATE books SET title = ?, author = ?, year = ?, publisher = ?, isbn = ?, language = ?, category_id = ?,
                                    title_key = ?, author_key = ?, updated_at = ? WHERE id = ?""",
                title, author, year, publisher, isbn, language, categoryId, Titles.collationKey(title),
                Titles.collationKey(author), now, bookId,
            )
            if (change.removeTags.isNotEmpty()) removeTags(change.removeTags, bookId)
            if (change.addTags.isNotEmpty()) addTags(change.addTags, bookId)
            if (title != book.title || author != book.author || year != book.year) {
                val wanted = FileNaming.name(author, title, year, book.format.fileExtension)
                val name = freeFileName(wanted, book.sha256)
                if (name != book.fileName) {
                    val from = location.bookFile(book.fileName)
                    val to = location.bookFile(name)
                    db.run("UPDATE files SET file_name = ?, name_key = ? WHERE sha256 = ?", name, TextKey.fileNameKey(name), book.sha256)
                    FileNaming.move(from, to)
                    renamed = from to to
                    renamedFrom = book.fileName
                }
            }
            rewriteMetaIndex(bookId)
        }
    } catch (e: Throwable) {
        renamed?.let { (from, to) -> runCatching { FileNaming.move(to, from) } }
        throw e
    }
    return BookEditResult(requireBook(bookId), renamedFrom, warnings)
}

/** One category and tags applied to many books (D18): the category set, tags added and removed, one transaction. */
fun Library.apply(bookIds: List<String>, category: String? = null, addTags: List<String> = emptyList(), removeTags: List<String> = emptyList()): List<Book> {
    write {
        val categoryId = category?.let { requireCategory(it).id }
        val now = now()
        for (id in bookIds) {
            requireBook(id)
            if (categoryId != null) db.run("UPDATE books SET category_id = ?, updated_at = ? WHERE id = ?", categoryId, now, id)
            if (removeTags.isNotEmpty()) removeTags(removeTags, id)
            if (addTags.isNotEmpty()) addTags(addTags, id)
        }
        touchBooks(bookIds, now)
    }
    return bookIds.map { requireBook(it) }
}

/**
 * A name for `wanted` not taken by another file (case- and normalization-insensitive, `files.name_key`): «… (1).pdf»,
 * «… (2).pdf» before the extension. The book whose file has `excluding` keeps its own name.
 */
internal fun Library.freeFileName(wanted: String, excluding: String?): String {
    var n = 0
    while (true) {
        val candidate = if (n == 0) wanted else FileNaming.numbered(wanted, n)
        val key = TextKey.fileNameKey(candidate)
        val owner = db.queryOne("SELECT sha256 FROM files WHERE name_key = ?", key)?.string("sha256")
        if (owner == null || owner == excluding) {
            // A stray file in books/ (crash leftover) with that name is not overwritten.
            val stray = owner == null && location.bookFile(candidate).exists()
            if (!stray) return candidate
        }
        n += 1
        if (n > 100_000) throw Errors.ioError("No hay un nombre libre para «$wanted»")
    }
}

// MARK: Search index of metadata

/**
 * Rewrites the book's `meta_fts` row (title, author, tag names, publisher, ISBN plus its ISBN-10/13 twin). Call inside
 * a write whenever metadata, tags or a tag name change.
 */
internal fun Library.rewriteMetaIndex(bookId: String) {
    db.run("DELETE FROM meta_fts WHERE book_id = ?", bookId)
    val r = db.queryOne("SELECT title, author, publisher, isbn FROM books WHERE id = ?", bookId) ?: return
    val tags = tagNames(bookId).joinToString(" · ")
    val isbn = r.string("isbn") ?: ""
    val isbnField = (listOf(isbn) + ISBN.twins(isbn)).filter { it.isNotEmpty() }.joinToString(" ")
    db.run(
        "INSERT INTO meta_fts (book_id, title, author, tags, publisher, isbn) VALUES (?, ?, ?, ?, ?, ?)",
        bookId, r.string("title") ?: "", r.string("author") ?: "", tags, r.string("publisher") ?: "", isbnField,
    )
}

// MARK: Progress

/**
 * Records the reading position (docs/SPEC.md «Reader» Progress): PDF fraction = page ÷ pages unless given; EPUB
 * fraction = the locator's progression. `chapter` is the EPUB chapter label.
 */
fun Library.setProgress(bookId: String, locator: Locator, fraction: Double? = null, chapter: String? = null): BookProgress = write {
    val book = requireBook(bookId)
    val now = now()
    var page: Int? = null
    var f: Double
    when (locator) {
        is Locator.Pdf -> {
            if (book.format != BookFormat.PDF) throw Errors.invalid("El libro es un EPUB: usá un localizador EPUB")
            if (locator.page > book.pageCount) throw Errors.invalid("El libro tiene ${book.pageCount} páginas")
            page = locator.page
            f = fraction ?: (locator.page.toDouble() / maxOf(1, book.pageCount).toDouble())
        }
        is Locator.Epub -> {
            if (book.format != BookFormat.EPUB) throw Errors.invalid("El libro es un PDF: usá --page")
            f = fraction ?: locator.progression
        }
    }
    f = minOf(1.0, maxOf(0.0, f))
    val finished = db.queryOne("SELECT finished_at FROM progress WHERE book_id = ?", bookId)?.long("finished_at")
    db.run(
        """INSERT INTO progress (book_id, locator_json, fraction, page, chapter, updated_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(book_id) DO UPDATE SET locator_json = excluded.locator_json, fraction = excluded.fraction,
               page = excluded.page, chapter = excluded.chapter, updated_at = excluded.updated_at""",
        bookId, locator.jsonText, f, page, chapter, now, finished,
    )
    db.run("UPDATE books SET updated_at = ? WHERE id = ?", now, bookId)
    BookProgress(locator, f, page, chapter, now, finished)
}

/**
 * Marks the book finished or not (D21 «Marcar como terminado»). Without progress yet, finishing stores the last page
 * (PDF) or progression 1 (EPUB) as the position.
 */
fun Library.setFinished(bookId: String, finished: Boolean) {
    write {
        val book = requireBook(bookId)
        val now = now()
        if (book.progress == null) {
            if (!finished) return@write
            val loc: Locator = if (book.format == BookFormat.PDF) Locator.Pdf(maxOf(1, book.pageCount), null)
            else Locator.Epub(0, emptyList(), 0, 1.0)
            setProgress(bookId, loc, 1.0)
        }
        db.run("UPDATE progress SET finished_at = ? WHERE book_id = ?", if (finished) now else null, bookId)
        db.run("UPDATE books SET updated_at = ? WHERE id = ?", now, bookId)
    }
}

/** Sets `opened_at` (the reader opened the book). */
fun Library.markOpened(bookId: String) {
    write {
        requireBook(bookId)
        val now = now()
        db.run("UPDATE books SET opened_at = ?, updated_at = ? WHERE id = ?", now, now, bookId)
    }
}

/** «Seguir leyendo»: books opened in the last 60 days and not finished, newest `opened_at` first (D21). */
fun Library.continueReading(now: Long? = null, limit: Int = 12): List<Book> {
    val t = now ?: now()
    val since = t - 60L * 86_400_000
    return books(sort = BookSort.LEIDO).filter { b ->
        val o = b.openedAt
        o != null && o >= since && b.progress?.finished != true
    }.take(limit)
}

// MARK: Deleting (D16)

/** Hides books at once («Eliminar»; the banner can undo it with `restore`). `purgeDeleted` removes them for good. */
fun Library.markDeleted(ids: List<String>) {
    write {
        val now = now()
        for (id in ids) {
            requireBook(id)
            db.run("UPDATE books SET deleted_at = ?, updated_at = ? WHERE id = ?", now, now, id)
        }
    }
}

/** Undoes `markDeleted` («Deshacer»). */
fun Library.restore(ids: List<String>) {
    write {
        val now = now()
        for (id in ids) db.run("UPDATE books SET deleted_at = NULL, updated_at = ? WHERE id = ?", now, id)
    }
}

/** Ids of books pending deletion. */
fun Library.pendingDeletions(): List<String> =
    db.query("SELECT id FROM books WHERE deleted_at IS NOT NULL ORDER BY deleted_at, id").mapNotNull { it.string("id") }

/**
 * Removes books for good: rows (annotations, sheets rows, text by cascade; `meta_fts`, `notes_fts`), the stored file,
 * the cover and the book's notes notebook. The rows go first, then the files.
 */
fun Library.purge(ids: List<String>) {
    for (id in ids) {
        val book = book(id) ?: continue
        var notebookId: String? = null
        write {
            notebookId = db.queryOne("SELECT notebook_id FROM book_notebooks WHERE book_id = ?", id)?.string("notebook_id")
            db.run("DELETE FROM meta_fts WHERE book_id = ?", id)
            db.run("DELETE FROM notes_fts WHERE book_id = ?", id)
            db.run("DELETE FROM books WHERE id = ?", id)
            db.run("DELETE FROM files WHERE sha256 = ? AND sha256 NOT IN (SELECT file_sha256 FROM books)", book.sha256)
        }
        runCatching { location.bookFile(book.fileName).delete() }
        runCatching { location.coverFile(id).delete() }
        notebookId?.let { nb -> runCatching { NotesHooks.purgeNotebook(this, nb) } }
    }
}

/** Purges every book pending deletion. */
fun Library.purgeDeleted() = purge(pendingDeletions())

/** Deletes a book for good at once (CLI `remove`). */
fun Library.remove(id: String): Book {
    val book = requireBook(id)
    purge(listOf(id))
    return book
}

/** Hooks of the notes store used by the library (Notes/NotesNotebook.swift `NotesHooks`). */
object NotesHooks {
    /**
     * Removes the book's notebook from the notes store when its book is purged (the rows go with the book): the
     * notebook row (pages and strokes by cascade), then unreferenced assets (LibretaCore `purgeNotebook`).
     */
    fun purgeNotebook(library: Library, notebookId: String) {
        val store = library.notesStore()
        if (store.notebook(notebookId) == null) return
        store.write { store.db.run("DELETE FROM notebooks WHERE id = ?", notebookId) }
        store.collectGarbage()
    }
}
