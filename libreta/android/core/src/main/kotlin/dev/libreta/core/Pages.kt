package dev.libreta.core

import dev.libreta.core.LibretaStore.Companion.ELEMENT_COLUMNS
import dev.libreta.core.LibretaStore.Companion.NOTEBOOK_COLUMNS
import dev.libreta.core.LibretaStore.Companion.PAGE_COLUMNS

/** Where pages go in a notebook. */
sealed class PagePosition {
    object Start : PagePosition()
    object End : PagePosition()
    data class After(val pageId: String) : PagePosition()
    data class Before(val pageId: String) : PagePosition()
}

/** A paper change for some or all pages: null fields are kept. Content never moves. */
data class PaperChange(
    val template: PaperTemplate? = null,
    val color: PaperColor? = null,
    val size: PaperSize? = null,
    val orientation: PaperOrientation? = null,
    val margin: Boolean? = null,
) {
    constructor(paper: PaperSpec) : this(paper.template, paper.color, paper.size, paper.orientation, paper.margin)

    /** Pages with a PDF/image background keep their size and orientation. */
    fun appliedTo(page: Page): PaperSpec {
        if (page.background != PageBackground.None) return page.paper.with(template = template, color = color, margin = margin)
        if (size == PaperSize.CUSTOM) return page.paper.with(template = template, color = color, orientation = orientation, margin = margin)
        return page.paper.with(template = template, color = color, size = size, orientation = orientation, margin = margin)
    }
}

// MARK: - Pages: reading

fun LibretaStore.page(id: String): Page? = db.queryOne("SELECT $PAGE_COLUMNS FROM pages WHERE id = ?", id)?.let(::pageOf)

fun LibretaStore.requirePage(id: String): Page = page(id) ?: throw LibretaException.notFound("la página", id)

fun LibretaStore.pages(notebookId: String, includeDeleted: Boolean = false): List<Page> = db.query(
    "SELECT $PAGE_COLUMNS FROM pages WHERE notebook_id = ? ${if (includeDeleted) "" else "AND deleted_at IS NULL"}\nORDER BY sort_key, id",
    notebookId,
).map(::pageOf)

fun LibretaStore.pageCount(notebookId: String): Int =
    db.scalarInt("SELECT COUNT(*) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", notebookId)

/** 1-based position among the live pages; null when trashed. */
fun LibretaStore.pageNumber(pageId: String): Int? {
    val p = requirePage(pageId)
    if (p.deletedAt != null) return null
    return db.scalarInt(
        "SELECT COUNT(*) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL AND (sort_key < ? OR (sort_key = ? AND id <= ?))",
        p.notebookId, p.sortKey, p.sortKey, p.id,
    )
}

fun LibretaStore.page(notebookId: String, number: Int): Page? {
    if (number < 1) return null
    return db.queryOne(
        "SELECT $PAGE_COLUMNS FROM pages WHERE notebook_id = ? AND deleted_at IS NULL ORDER BY sort_key, id LIMIT 1 OFFSET ?",
        notebookId, number - 1,
    )?.let(::pageOf)
}

internal fun LibretaStore.pageKeys(notebookId: String, position: PagePosition, count: Int, excluding: Set<String> = emptySet()): List<String> {
    val all = db.query("SELECT id, sort_key FROM pages WHERE notebook_id = ? ORDER BY sort_key, id", notebookId).mapNotNull { r ->
        val id = r.string("id") ?: return@mapNotNull null
        val k = r.string("sort_key") ?: return@mapNotNull null
        if (excluding.contains(id)) null else id to k
    }
    fun keyIndex(id: String): Int {
        val i = all.indexOfFirst { it.first == id }
        if (i < 0) throw LibretaException.notFound("la página de referencia", id)
        val p = requirePage(id)
        if (p.notebookId != notebookId) invalid("La página de referencia es de otra libreta")
        return i
    }
    val lower: String?
    val upper: String?
    when (position) {
        PagePosition.Start -> { lower = null; upper = all.firstOrNull()?.second }
        PagePosition.End -> { lower = all.lastOrNull()?.second; upper = null }
        is PagePosition.After -> {
            val i = keyIndex(position.pageId)
            lower = all[i].second; upper = if (i + 1 < all.size) all[i + 1].second else null
        }
        is PagePosition.Before -> {
            val i = keyIndex(position.pageId)
            lower = if (i > 0) all[i - 1].second else null; upper = all[i].second
        }
    }
    if (lower != null && upper != null && lower == upper) {
        val after = all.firstOrNull { it.second > lower }?.second
        return SortKey.between(lower, after, count)
    }
    return SortKey.between(lower, upper, count)
}

// MARK: - Pages: writing

fun LibretaStore.addPage(notebookId: String, position: PagePosition = PagePosition.End, paper: PaperSpec? = null): Page = write {
    val n = requireNotebook(notebookId)
    insertPages(notebookId, position, listOf((paper ?: n.defaultPaper) to PageBackground.None)).first()
}

fun LibretaStore.insertPages(notebookId: String, position: PagePosition, specs: List<Pair<PaperSpec, PageBackground>>): List<Page> = write {
    requireNotebook(notebookId)
    if (specs.isEmpty()) return@write emptyList()
    val keys = pageKeys(notebookId, position, specs.size)
    val t = now()
    specs.mapIndexed { i, spec ->
        val paper = PaperSpec.fromJson(spec.first.json)
        validateBackground(spec.second)
        val p = Page(IdGenerator.make(), notebookId, keys[i], paper, spec.second, createdAt = t, updatedAt = t)
        insertPageRow(p)
        p
    }
}

fun LibretaStore.duplicatePage(id: String): Page = write {
    val p = requirePage(id)
    val key = pageKeys(p.notebookId, PagePosition.After(id), 1)[0]
    copyPage(p, p.notebookId, key, now())
}

fun LibretaStore.deletePages(ids: List<String>) {
    write {
        val t = now()
        val byNotebook = LinkedHashMap<String, MutableSet<String>>()
        for (id in ids) {
            val p = requirePage(id)
            if (p.deletedAt != null) continue
            byNotebook.getOrPut(p.notebookId) { LinkedHashSet() }.add(id)
        }
        for ((nb, set) in byNotebook) {
            if (pageCount(nb) <= set.size) invalid("Una libreta necesita al menos una página")
        }
        for (id in ids) {
            val before = requirePage(id)
            if (before.deletedAt != null) continue
            updatePageRow(before.copy(deletedAt = t, updatedAt = t), before)
        }
    }
}

fun LibretaStore.restorePages(ids: List<String>) {
    write {
        val t = now()
        for (id in ids) {
            val before = requirePage(id)
            if (before.deletedAt == null) continue
            updatePageRow(before.copy(deletedAt = null, updatedAt = t, sortKey = restoredKey(before)), before)
        }
    }
}

/**
 * The key a restored page keeps, unless a live page of its notebook holds the same key now (a sync peer purged this
 * page and reused its key at the end): then a key right after that run, so order never becomes ambiguous.
 */
private fun LibretaStore.restoredKey(p: Page): String {
    db.queryOne(
        "SELECT 1 AS x FROM pages WHERE notebook_id = ? AND sort_key = ? AND id <> ? AND deleted_at IS NULL",
        p.notebookId, p.sortKey, p.id,
    ) ?: return p.sortKey
    val next = db.queryOne("SELECT MIN(sort_key) AS k FROM pages WHERE notebook_id = ? AND sort_key > ?", p.notebookId, p.sortKey)?.string("k")
    return SortKey.between(p.sortKey, next)
}

fun LibretaStore.movePages(ids: List<String>, position: PagePosition) {
    write {
        if (ids.isEmpty()) return@write
        val pages = ids.map { requirePage(it) }
        val nb = pages[0].notebookId
        if (!pages.all { it.notebookId == nb }) invalid("Las páginas son de libretas distintas")
        val r = when (position) {
            is PagePosition.After -> position.pageId
            is PagePosition.Before -> position.pageId
            else -> null
        }
        if (r != null && ids.contains(r)) invalid("No se puede mover una página junto a sí misma")
        val ordered = pages.sortedWith(compareBy<Page> { it.sortKey }.thenBy { it.id })
        val keys = pageKeys(nb, position, ordered.size, ids.toSet())
        val t = now()
        ordered.forEachIndexed { i, before -> updatePageRow(before.copy(sortKey = keys[i], updatedAt = t), before) }
    }
}

fun LibretaStore.setBookmarked(pageId: String, bookmarked: Boolean) {
    write {
        val before = requirePage(pageId)
        if (before.bookmarked == bookmarked) return@write
        updatePageRow(before.copy(bookmarked = bookmarked, updatedAt = now()), before)
    }
}

fun LibretaStore.setPaper(change: PaperChange, pageIds: List<String>) {
    write {
        val t = now()
        for (id in pageIds) {
            val before = requirePage(id)
            val paper = change.appliedTo(before)
            if (paper == before.paper) continue
            updatePageRow(before.copy(paper = paper, updatedAt = t), before)
        }
    }
}

fun LibretaStore.setPaperForAllPages(change: PaperChange, notebookId: String) {
    write {
        requireNotebook(notebookId)
        setPaper(change, pages(notebookId).map { it.id })
    }
}

fun LibretaStore.setBackground(background: PageBackground, pageId: String) {
    write {
        validateBackground(background)
        val before = requirePage(pageId)
        updatePageRow(before.copy(background = background, updatedAt = now()), before)
    }
}

internal fun LibretaStore.validateBackground(background: PageBackground) {
    when (background) {
        PageBackground.None -> return
        is PageBackground.Pdf -> {
            val a = asset(background.assetId) ?: invalid("El fondo de la página no está en la biblioteca")
            if (a.mime != "application/pdf") invalid("El fondo de la página no es un PDF")
            if (background.pageIndex >= (a.pageCount ?: 0)) invalid("El PDF no tiene la página ${background.pageIndex + 1}")
        }
        is PageBackground.Image -> {
            val a = asset(background.assetId) ?: invalid("El fondo de la página no está en la biblioteca")
            if (!a.mime.startsWith("image/")) invalid("El fondo de la página no es una imagen")
        }
    }
}

// MARK: - Elements

fun LibretaStore.element(id: String): Element? =
    db.queryOne("SELECT $ELEMENT_COLUMNS FROM elements WHERE id = ?", id)?.let(::elementOf)

fun LibretaStore.requireElement(id: String): Element = element(id) ?: throw LibretaException.notFound("el elemento", id)

/** Elements of a page bottom to top. */
fun LibretaStore.elements(pageId: String): List<Element> =
    db.query("SELECT $ELEMENT_COLUMNS FROM elements WHERE page_id = ? ORDER BY z_key, id", pageId).map(::elementOf)

/** Elements whose stored bounds intersect `rect`, bottom to top. */
fun LibretaStore.elements(pageId: String, intersecting: Rect): List<Element> = db.query(
    "SELECT $ELEMENT_COLUMNS FROM elements\nWHERE page_id = ? AND max_x >= ? AND min_x <= ? AND max_y >= ? AND min_y <= ?\nORDER BY z_key, id",
    pageId, intersecting.minX, intersecting.maxX, intersecting.minY, intersecting.maxY,
).map(::elementOf)

fun LibretaStore.elementCount(pageId: String): Int = db.scalarInt("SELECT COUNT(*) FROM elements WHERE page_id = ?", pageId)

internal fun LibretaStore.validated(content: ElementContent): Pair<ElementContent, Rect> {
    val checked = ElementContent.of(content.kind, content.dataJson, content.strokeBlob).droppingOverBudgetMath()
    checked.assetId?.let { a ->
        val found = asset(a) ?: invalid("La imagen no está en la biblioteca (${a.take(12)})")
        if (!found.mime.startsWith("image/")) invalid("El recurso ${a.take(12)} no es una imagen")
    }
    val b = checked.bounds()
    val lim = Limits.MAX_COORDINATE
    if (!listOf(b.minX, b.minY, b.maxX, b.maxY).all { it.isFinite() && Math.abs(it) <= lim * 2 }) invalid("Elemento fuera de la página")
    return checked to b
}

fun LibretaStore.addElements(contents: List<ElementContent>, pageId: String): List<Element> = write {
    val page = requirePage(pageId)
    if (page.deletedAt != null) invalid("La página está en la Papelera")
    if (contents.isEmpty()) return@write emptyList()
    val top = db.queryOne("SELECT MAX(z_key) AS k FROM elements WHERE page_id = ?", pageId)?.string("k")
    val keys = SortKey.between(top, null, contents.size)
    val t = now()
    contents.mapIndexed { i, c ->
        val (content, bounds) = validated(c)
        val e = Element(IdGenerator.make(), pageId, keys[i], content, bounds, t, t)
        insertElementRow(e)
        e
    }
}

fun LibretaStore.addElement(content: ElementContent, pageId: String): Element = addElements(listOf(content), pageId)[0]

fun LibretaStore.updateElements(updated: List<Element>): List<Element> = write {
    val t = now()
    updated.map { u ->
        val before = requireElement(u.id)
        if (!SortKey.isValid(u.zKey)) invalid("Clave de orden no válida: ${u.zKey}")
        if (u.pageId != before.pageId) {
            val target = requirePage(u.pageId)
            if (target.deletedAt != null) invalid("La página está en la Papelera")
        }
        val (content, bounds) = validated(u.content)
        val e = u.copy(content = content, bounds = bounds, createdAt = before.createdAt, updatedAt = t)
        if (e.content == before.content && e.pageId == before.pageId && e.zKey == before.zKey) {
            before
        } else {
            updateElementRow(e, before)
            e
        }
    }
}

fun LibretaStore.removeElements(ids: List<String>) {
    write {
        for (id in ids) {
            val e = element(id) ?: continue
            deleteElementRow(e)
        }
    }
}

/** Precise eraser: removes `ids` and adds `contents` right above the highest removed one. */
fun LibretaStore.replaceElements(ids: List<String>, contents: List<ElementContent>, pageId: String): List<Element> = write {
    val removed = ids.mapNotNull { element(it) }
    val anchor = removed.filter { it.pageId == pageId }.map { it.zKey }.maxWithOrNull { a, b -> utf8Compare(a, b) }
    for (e in removed) deleteElementRow(e)
    if (contents.isEmpty()) return@write emptyList()
    if (anchor == null) return@write addElements(contents, pageId)
    val next = db.queryOne("SELECT MIN(z_key) AS k FROM elements WHERE page_id = ? AND z_key > ?", pageId, anchor)?.string("k")
    val keys = SortKey.between(anchor, next, contents.size)
    val t = now()
    contents.mapIndexed { i, c ->
        val (content, bounds) = validated(c)
        val e = Element(IdGenerator.make(), pageId, keys[i], content, bounds, t, t)
        insertElementRow(e)
        e
    }
}

fun LibretaStore.bringToFront(ids: List<String>) {
    write {
        val els = ids.map { requireElement(it) }.sortedWith(compareBy<Element> { it.zKey }.thenBy { it.id })
        for (pageId in els.map { it.pageId }.toSortedSet()) {
            val group = els.filter { it.pageId == pageId }
            val top = db.queryOne("SELECT MAX(z_key) AS k FROM elements WHERE page_id = ?", pageId)?.string("k")
            val keys = SortKey.between(top, null, group.size)
            updateElements(group.mapIndexed { i, e -> e.copy(zKey = keys[i]) })
        }
    }
}

// MARK: - Search

/**
 * One search result (LibretaCore `SearchHit`). `text` is the snippet as shown, without markers (the user's own
 * guillemets are just text); `matches` are the matched terms in it as UTF-16 ranges [from, to).
 */
data class SearchHit(
    val kind: Kind, val notebookId: String, val notebookTitle: String, val pageId: String?, val pageNumber: Int?,
    val elementId: String?, val text: String, val matches: List<IntRange>,
) {
    enum class Kind(override val raw: String) : RawEnum { NOTEBOOK("notebook"), TEXT("text"), PDF("pdf") }

    /**
     * Legacy form: `text` with the matches between [MARK_OPEN] and [MARK_CLOSE]. Ambiguous when the text has
     * guillemets of its own: draw `text` and `matches` instead.
     */
    val snippet: String
        get() {
            val out = StringBuilder()
            var cursor = 0
            for (m in matches) {
                val end = m.last + 1
                if (m.first < cursor || end > text.length) continue
                out.append(text, cursor, m.first).append(MARK_OPEN).append(text, m.first, end).append(MARK_CLOSE)
                cursor = end
            }
            return out.append(text, minOf(cursor, text.length), text.length).toString()
        }

    val json: JsonValue
        get() = jsonObj(
            "kind" to kind.raw.json, "notebookId" to notebookId.json, "notebookTitle" to notebookTitle.json,
            "pageId" to JsonValue.str(pageId), "pageNumber" to JsonValue.int(pageNumber),
            "elementId" to JsonValue.str(elementId), "text" to text.json,
            "matches" to JsonValue.Arr(matches.map { JsonValue.Arr(listOf(it.first.json, (it.last + 1).json)) }),
            "snippet" to snippet.json,
        )

    companion object {
        const val MARK_OPEN = "«"
        const val MARK_CLOSE = "»"

        /** Markers FTS5 puts around matches (control characters removed from every indexed text). */
        internal const val FTS_OPEN = '\u0001'
        internal const val FTS_CLOSE = '\u0002'

        /**
         * `text` and `matches` of an FTS5 snippet marked with [FTS_OPEN] / [FTS_CLOSE]. Line breaks (U+000A–U+000D,
         * U+0085, U+2028, U+2029) become one space per run, none after a space or at the start (review round 6, as
         * Swift): a snippet is one line of context.
         */
        internal fun parseFtsSnippet(raw: String): Pair<String, List<IntRange>> {
            val text = StringBuilder(raw.length)
            val matches = ArrayList<IntRange>()
            var open = -1
            for (c in raw) {
                when (c) {
                    FTS_OPEN -> open = text.length
                    FTS_CLOSE -> {
                        if (open >= 0 && text.length > open) matches.add(open until text.length)
                        open = -1
                    }
                    // A run of breaks (or a break after a space) is one space; none at the start.
                    '\n', '\u000B', '\u000C', '\r', '\u0085', '\u2028', '\u2029' -> if (text.isNotEmpty() && text.last() != ' ') text.append(' ')
                    else -> text.append(c)
                }
            }
            return text.toString() to matches
        }
    }
}

object SearchQuery {
    /** Every whitespace-separated term (quotes removed) as a quoted prefix query; null when nothing is left. */
    fun ftsQuery(input: String): String? {
        val terms = ArrayList<String>()
        val cur = StringBuilder()
        for (g in Unicode.graphemes(input)) {
            if (Unicode.isWhitespaceCluster(g)) {
                if (cur.isNotEmpty()) { terms.add(cur.toString()); cur.setLength(0) }
            } else {
                cur.append(g)
            }
        }
        if (cur.isNotEmpty()) terms.add(cur.toString())
        val cleaned = terms.map { it.replace("\"", "") }.filter { it.isNotEmpty() }
        if (cleaned.isEmpty()) return null
        return cleaned.joinToString(" ") { "\"$it\"*" }
    }
}

fun LibretaStore.search(query: String, limit: Int = 50): List<SearchHit> {
    val fts = SearchQuery.ftsQuery(query) ?: return emptyList()
    return read {
        val rows = db.query(
            """
            SELECT d.kind AS kind, d.notebook_id AS notebook_id, d.page_id AS page_id, d.element_id AS element_id,
                   n.title AS title, snippet(search_fts, 0, char(1), char(2), '…', 12) AS snip
            FROM search_fts JOIN search_docs d ON d.id = search_fts.rowid
            JOIN notebooks n ON n.id = d.notebook_id
            LEFT JOIN pages p ON p.id = d.page_id
            WHERE search_fts MATCH ? AND n.deleted_at IS NULL AND (d.page_id IS NULL OR p.deleted_at IS NULL)
            ORDER BY bm25(search_fts), d.id
            LIMIT ?
            """.trimIndent(),
            fts, maxOf(0, limit),
        )
        rows.map { r ->
            val pageId = r.string("page_id")
            val (text, matches) = SearchHit.parseFtsSnippet(r.string("snip") ?: "")
            SearchHit(
                rawEnum<SearchHit.Kind>(r.string("kind") ?: "") ?: SearchHit.Kind.TEXT, r.string("notebook_id") ?: "",
                r.string("title") ?: "", pageId, pageId?.let { pageNumber(it) }, r.string("element_id"), text, matches,
            )
        }
    }
}

/** Stores the extracted text of a page's PDF background (empty text removes it). */
fun LibretaStore.setPageText(pageId: String, text: String) {
    write {
        val nb = notebookIdOfPage(pageId) ?: throw LibretaException.notFound("la página", pageId)
        upsertDoc("pdf", nb, pageId, null, text)
    }
}

fun LibretaStore.pageText(pageId: String): String? =
    db.queryOne("SELECT body FROM search_docs WHERE kind = 'pdf' AND page_id = ?", pageId)?.string("body")

fun LibretaStore.rebuildSearchIndex() {
    write {
        db.run("DELETE FROM search_docs WHERE kind <> 'pdf'")
        db.run("INSERT INTO search_fts(search_fts) VALUES ('rebuild')")
        for (row in db.query("SELECT $NOTEBOOK_COLUMNS FROM notebooks")) reindex(notebookOf(row))
        for (row in db.query("SELECT $ELEMENT_COLUMNS FROM elements WHERE kind = 'text'")) reindex(elementOf(row))
    }
}

internal fun LibretaStore.reindex(n: Notebook) = upsertDoc("notebook", n.id, null, null, n.title)

internal fun LibretaStore.reindex(e: Element) {
    val t = (e.content as? ElementContent.Text)?.data ?: return
    val nb = notebookIdOfPage(e.pageId) ?: return
    db.run("DELETE FROM search_docs WHERE element_id = ? AND (page_id IS NOT ? OR notebook_id <> ?)", e.id, e.pageId, nb)
    upsertDoc("text", nb, e.pageId, e.id, t.searchText)
}

private fun LibretaStore.upsertDoc(kind: String, notebookId: String, pageId: String?, elementId: String?, body: String) {
    // U+0001 / U+0002 are the snippets' match markers: never part of indexed text.
    val unmarked = if (body.indexOf(SearchHit.FTS_OPEN) < 0 && body.indexOf(SearchHit.FTS_CLOSE) < 0) body
    else body.filter { it != SearchHit.FTS_OPEN && it != SearchHit.FTS_CLOSE }
    val trimmed = Unicode.trimSpacesAndNewlines(unmarked)
    val existing = db.queryOne(
        "SELECT id, body FROM search_docs WHERE kind = ? AND notebook_id = ? AND page_id IS ? AND element_id IS ?",
        kind, notebookId, pageId, elementId,
    )
    if (trimmed.isEmpty()) {
        existing?.long("id")?.let { db.run("DELETE FROM search_docs WHERE id = ?", it) }
        return
    }
    val id = existing?.long("id")
    if (existing != null && id != null) {
        if (existing.string("body") != trimmed) db.run("UPDATE search_docs SET body = ? WHERE id = ?", trimmed, id)
    } else {
        db.run(
            "INSERT INTO search_docs (kind, notebook_id, page_id, element_id, body) VALUES (?, ?, ?, ?, ?)",
            kind, notebookId, pageId, elementId, trimmed,
        )
    }
}
