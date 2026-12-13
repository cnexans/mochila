@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaInternalApi

// Search/Search.swift of LecturasCore.

/** Query terms and FTS5 query text (docs/SPEC.md «Library UI» Search, D15; pinned by `pure/search.json`). */
object SearchQueryBuilder {
    /** True for Swift's `isAlphabetic || numericType != nil || generalCategory.isMark`. */
    internal fun isTermScalar(cp: Int): Boolean {
        if (Character.isAlphabetic(cp)) return true
        if (Character.getNumericValue(cp) != -1) return true
        return when (Character.getType(cp)) {
            Character.NON_SPACING_MARK.toInt(), Character.COMBINING_SPACING_MARK.toInt(), Character.ENCLOSING_MARK.toInt() -> true
            else -> false
        }
    }

    /** Terms as the `unicode61` tokenizer sees them: maximal runs of letters, digits and marks, NFC. At most 16. */
    fun terms(text: String): List<String> = words(text).take(16)

    /** Every word of a text as [terms] splits it, uncapped (Swift `words`): a stored field's words when naming the matched fields. */
    fun words(text: String): List<String> {
        val out = ArrayList<String>()
        val cur = StringBuilder()
        TextKey.nfc(text).codePoints().forEach { cp ->
            if (isTermScalar(cp)) cur.appendCodePoint(cp)
            else if (cur.isNotEmpty()) { out.add(cur.toString()); cur.setLength(0) }
        }
        if (cur.isNotEmpty()) out.add(cur.toString())
        return out
    }

    /** A query split by the user's quotes (Swift `Parsed`, «Quoted phrases»). */
    data class Parsed(val terms: List<String>, val phrases: List<List<String>>, val loose: List<String>)

    private val quoteMarks = setOf(0x22, 0x201C, 0x201D, 0xAB, 0xBB, 0x201E)

    fun parse(text: String): Parsed {
        val cps = TextKey.nfc(text).codePoints().toArray()
        val marks = cps.indices.filter { cps[it] in quoteMarks }
        val pairs = marks.size / 2
        fun chunk(from: Int, to: Int) = String(cps, from, to - from)
        val loose = ArrayList<String>()
        var phrases = ArrayList<List<String>>()
        var cursor = 0
        for (k in 0 until pairs) {
            val open = marks[2 * k]
            val close = marks[2 * k + 1]
            loose += terms(chunk(cursor, open))
            val p = terms(chunk(open + 1, close))
            if (p.isNotEmpty()) phrases.add(p)
            cursor = close + 1
        }
        loose += terms(chunk(cursor, cps.size))
        var budget = 16
        val kept = ArrayList<List<String>>()
        for (p in phrases) {
            val t = p.take(budget)
            budget -= t.size
            if (t.isNotEmpty()) kept.add(t)
        }
        phrases = kept
        val all = terms(text).take(16)
        return if (phrases.isEmpty()) Parsed(all, phrases, all) else Parsed(all, phrases, loose.take(budget))
    }

    /** With quotes: every quoted phrase exactly AND every loose term (`token`); null without quotes. */
    fun quoted(q: Parsed): String? {
        if (q.phrases.isEmpty()) return null
        return (q.phrases.map { "\"" + it.joinToString(" ") + "\"" } + q.loose.map(::token)).joinToString(" AND ")
    }

    /** Text search runs when a term has ≥ 3 scalars or a quoted phrase has two or more terms. */
    fun searchesText(q: Parsed): Boolean = searchesText(q.terms) || q.phrases.any { it.size >= 2 }

    /** Terms of ≥ 3 scalars are prefixes (`"term"*`), shorter ones exact tokens (D15). */
    internal fun token(t: String): String = if (TextKey.scalarCount(t) >= 3) "\"$t\"*" else "\"$t\""

    /** The all-terms query: every term, AND. */
    fun allTerms(terms: List<String>): String? = if (terms.isEmpty()) null else terms.joinToString(" AND ") { token(it) }

    /** The phrase query (terms in order, the last one a prefix when ≥ 3 scalars); null for fewer than two terms. */
    fun phrase(terms: List<String>): String? {
        if (terms.size < 2) return null
        val body = terms.joinToString(" ")
        return if (TextKey.scalarCount(terms.last()) >= 3) "\"$body\"*" else "\"$body\""
    }

    /** The full-text part runs only when a term has ≥ 3 scalars. */
    fun searchesText(terms: List<String>): Boolean = terms.any { TextKey.scalarCount(it) >= 3 }

    /** Fold used by the ñ post-filter: the tag-key rule (keeps ñ, drops other diacritics, lowercases). */
    internal fun fold(s: String): String = TagRules.key(s)

    internal fun hasEnye(t: String): Boolean = t.contains("ñ") || t.contains("Ñ")
}

/** A metadata hit: the book and the fields that matched («title», «author», «tags», «publisher», «isbn»). */
data class MetadataHit(val book: Book, val fields: List<String>) {
    val json: JsonValue get() = obj("book" to book.json, "fields" to arr(fields.map { JsonValue.Str(it) }))
}

private fun matchesJson(m: List<List<Int>>): JsonValue = arr(m.map { r -> arr(r.map { num(it) }) })

/**
 * A full-text hit: a page (PDF, 1-based) or spine item (EPUB, 0-based) with a snippet and the match ranges in it
 * (UTF-16 offsets into `text`).
 */
data class TextHit(
    val bookId: String,
    val title: String,
    val unit: Int,
    val page: Int?,
    val pageLabel: String?,
    val chapter: String?,
    val text: String,
    val matches: List<List<Int>>,
) {
    val json: JsonValue
        get() {
            val o = linkedMapOf(
                "bookId" to JsonValue.Str(bookId), "title" to JsonValue.Str(title), "unit" to num(unit),
                "text" to JsonValue.Str(text), "matches" to matchesJson(matches),
            )
            page?.let { o["page"] = num(it) }
            pageLabel?.let { o["pageLabel"] = JsonValue.Str(it) }
            chapter?.let { o["chapter"] = JsonValue.Str(it) }
            return JsonValue.Obj(o)
        }
}

/** A hit in the user's notes (`notes_fts`). */
data class NoteHit(val bookId: String, val kind: String, val refId: String, val text: String, val matches: List<List<Int>>) {
    val json: JsonValue
        get() = obj(
            "bookId" to JsonValue.Str(bookId), "kind" to JsonValue.Str(kind), "refId" to JsonValue.Str(refId),
            "text" to JsonValue.Str(text), "matches" to matchesJson(matches),
        )
}

data class SearchResults(
    val metadata: MutableList<MetadataHit> = ArrayList(),
    val text: MutableList<TextHit> = ArrayList(),
    /** Matching pages, capped at `Search.COUNT_CAP` (`textCapped` true above it). */
    var textPages: Int = 0,
    var textBooks: Int = 0,
    var textCapped: Boolean = false,
    /** The query had no term of ≥ 3 letters: only metadata was searched. */
    var shortQuery: Boolean = false,
    val notes: MutableList<NoteHit> = ArrayList(),
) {
    /** «Escribí al menos 3 letras para buscar dentro de los libros» / «12 páginas en 3 libros» / «más de 1 000 páginas…». */
    val textHeader: String
        get() {
            if (shortQuery) return "Escribí al menos 3 letras para buscar dentro de los libros"
            val pages = if (textCapped) "más de ${Format.number(Search.COUNT_CAP)} páginas"
            else "${Format.number(textPages)} ${if (textPages == 1) "página" else "páginas"}"
            return "$pages en ${Format.number(textBooks)} ${if (textBooks == 1) "libro" else "libros"}"
        }

    val json: JsonValue
        get() = obj(
            "metadata" to arr(metadata.map { it.json }), "text" to arr(text.map { it.json }), "textPages" to num(textPages),
            "textBooks" to num(textBooks), "textCapped" to JsonValue.Bool(textCapped), "shortQuery" to JsonValue.Bool(shortQuery),
            "notes" to arr(notes.map { it.json }),
        )
}

/** The chapter of EPUB text hits (Swift `ChapterLookup`): each book's outline read once per search. */
internal class ChapterLookup(private val library: Library) {
    private val outlines = HashMap<String, List<OutlineEntry>>()

    fun title(book: Book, unit: Int): String? {
        val outline = outlines.getOrPut(book.id) {
            runCatching { EpubBook.open(library, book.id).use { it.itemOutline() } }.getOrDefault(emptyList())
        }
        return title(outline, unit)
    }

    companion object {
        /** Swift `ChapterLookup.title`: the first entry of the first two levels in spine item `unit`, else the chapter at its start. */
        fun title(outline: List<OutlineEntry>, unit: Int): String? {
            var first: OutlineEntry? = null
            fun walk(list: List<OutlineEntry>, level: Int) {
                if (level > 2 || first != null) return
                for (e in list) {
                    if (first != null) return
                    val t = e.target
                    if (t is OutlineTarget.Epub && (t.locator as? Locator.Epub)?.spine == unit) { first = e; return }
                    walk(e.children, level + 1)
                }
            }
            walk(outline, 1)
            return (first ?: BookOutline.chapter(outline, Locator.Epub(unit, emptyList(), 0, 0.0)))?.title
        }
    }
}

/** Library search mixing metadata and full-text hits (docs/SPEC.md «Library UI» Search, D15). */
object Search {
    const val COUNT_CAP = 1000
    const val RECENCY_THRESHOLD = 5000
    private const val SNIPPET_TOKENS = 16

    /** Runs a search. `bookId` restricts it to one book; `filter` to the books it matches; `limit` caps the text hits. */
    fun run(library: Library, query: String, filter: BookFilter = BookFilter.NONE, bookId: String? = null, limit: Int = 200): SearchResults {
        val parsed = SearchQueryBuilder.parse(query)
        val terms = parsed.terms
        val quoted = SearchQueryBuilder.quoted(parsed)
        val out = SearchResults()
        if (terms.isEmpty()) { out.shortQuery = query.isNotEmpty(); return out }
        val enye = terms.filter(SearchQueryBuilder::hasEnye).map(SearchQueryBuilder::fold)
        val all = library.books(filter = filter)
        val byId = all.associateBy { it.id }
        var allowed: Set<String>? = if (filter.isEmpty) null else byId.keys
        if (bookId != null) allowed = (allowed ?: setOf(bookId)).intersect(setOf(bookId))
        val db = library.db
        return library.read {
            // Metadata.
            (quoted ?: SearchQueryBuilder.allTerms(terms))?.let { q ->
                val rows = db.query("SELECT book_id, title, author, tags, publisher, isbn FROM meta_fts WHERE meta_fts MATCH ? ORDER BY rank LIMIT 1000", q)
                for (r in rows) {
                    val id = r.string("book_id") ?: continue
                    val book = byId[id] ?: continue
                    if (allowed != null && id !in allowed!!) continue
                    val fields = ArrayList<String>()
                    for (f in listOf("title", "author", "tags", "publisher", "isbn")) {
                        val words = SearchQueryBuilder.words(r.string(f) ?: "").map(SearchQueryBuilder::fold)
                        val hit = terms.any { t ->
                            val ft = SearchQueryBuilder.fold(t)
                            words.any { if (TextKey.scalarCount(t) >= 3) it.startsWith(ft) else it == ft }
                        }
                        if (hit) fields.add(f)
                    }
                    if (enye.isNotEmpty()) {
                        val folded = SearchQueryBuilder.fold(
                            listOfNotNull(r.string("title"), r.string("author"), r.string("tags"), r.string("publisher")).joinToString(" "),
                        )
                        if (!enye.all { folded.contains(it) }) continue
                    }
                    out.metadata.add(MetadataHit(book, fields))
                }
            }
            if (!SearchQueryBuilder.searchesText(parsed)) { out.shortQuery = true; return@read out }
            // Full text: phrase pass, then all-terms pass.
            val seen = HashSet<String>()
            var pages = 0
            val books = HashSet<String>()
            var capped = false
            val restrict: String
            var restrictArgs: List<Any?> = emptyList()
            val allowedNow = allowed
            if (allowedNow != null) {
                restrict = " AND pt.book_id IN (${allowedNow.joinToString(",") { "?" }})"
                restrictArgs = allowedNow.sorted()
            } else restrict = ""
            // With the user's quotes only their phrases (and the other terms) count: one pass.
            val passes = if (quoted != null) listOf(quoted) else listOfNotNull(SearchQueryBuilder.phrase(terms), SearchQueryBuilder.allTerms(terms))
            val chapters = ChapterLookup(library)
            for (q in passes) {
                val from = """FROM text_fts JOIN page_text pt ON pt.rowid = text_fts.rowid JOIN books b ON b.id = pt.book_id
WHERE text_fts MATCH ? AND b.deleted_at IS NULL AND b.text_state <> 'none'$restrict"""
                val countRows = db.queryList("SELECT pt.book_id AS id, pt.unit AS unit $from LIMIT ${RECENCY_THRESHOLD + 1}", listOf(q) + restrictArgs)
                val recency = countRows.size > RECENCY_THRESHOLD
                for (r in countRows) {
                    val key = "${r.string("id") ?: ""}#${r.int("unit") ?: 0}"
                    if (key !in seen && pages < COUNT_CAP + 1) { pages += 1; books.add(r.string("id") ?: "") }
                    if (pages > COUNT_CAP) capped = true
                }
                if (out.text.size >= limit) {
                    for (r in countRows) seen.add("${r.string("id") ?: ""}#${r.int("unit") ?: 0}")
                    continue
                }
                val rows: List<Triple<String, Int, String>> = if (recency) {
                    recencyRows(library, q, all, allowed, limit + seen.size)
                } else {
                    db.queryList(
                        "SELECT pt.book_id AS id, pt.unit AS unit, snippet(text_fts, 0, char(1), char(2), '…', $SNIPPET_TOKENS) AS s $from\nORDER BY rank LIMIT ?",
                        listOf(q) + restrictArgs + listOf(limit + seen.size),
                    ).map { Triple(it.string("id") ?: "", it.int("unit") ?: 0, it.string("s") ?: "") }
                }
                for ((id, unit, snippet) in rows) {
                    if (!seen.add("$id#$unit")) continue
                    if (out.text.size >= limit) continue
                    val book = byId[id] ?: runCatching { library.book(id) }.getOrNull() ?: continue
                    var (text, matches) = parseSnippet(snippet)
                    if (enye.isNotEmpty()) {
                        matches = matches.filter { m ->
                            val piece = text.substring(m[0], minOf(text.length, m[1] + 8))
                            val f = SearchQueryBuilder.fold(piece)
                            enye.any { f.startsWith(it) }
                        }
                        if (matches.isEmpty()) continue
                    }
                    val isPdf = book.format == BookFormat.PDF
                    out.text.add(
                        TextHit(
                            id, book.title, unit, if (isPdf) unit else null,
                            if (isPdf) PageLabels.label(book.pageLabels, unit) else null, if (isPdf) null else chapters.title(book, unit), text, matches,
                        ),
                    )
                }
            }
            out.textPages = minOf(pages, COUNT_CAP)
            out.textCapped = capped
            out.textBooks = books.size
            // Notes.
            (quoted ?: SearchQueryBuilder.allTerms(terms))?.let { q ->
                val rows = db.query(
                    """SELECT book_id, kind, ref_id, snippet(notes_fts, 3, char(1), char(2), '…', $SNIPPET_TOKENS) AS s
FROM notes_fts WHERE notes_fts MATCH ? ORDER BY rank LIMIT 200""",
                    q,
                )
                for (r in rows) {
                    val id = r.string("book_id") ?: continue
                    if (byId[id] == null) continue
                    if (allowed != null && id !in allowed!!) continue
                    val (text, matches) = parseSnippet(r.string("s") ?: "")
                    out.notes.add(NoteHit(id, r.string("kind") ?: "", r.string("ref_id") ?: "", text, matches))
                }
            }
            out
        }
    }

    /**
     * The first `count` matching units in recency order with their snippets (Swift `recencyRows`): the matching
     * rowids read once, books walked by `opened_at` desc (never opened last), `added_at` desc, id, units ascending
     * through the `(book_id, unit)` index, snippets by rowid ranges.
     */
    internal fun recencyRows(library: Library, q: String, books: List<Book>, allowed: Set<String>?, count: Int): List<Triple<String, Int, String>> {
        if (count <= 0) return emptyList()
        val db = library.db
        val matched = HashSet<Long>()
        for (r in db.queryList("SELECT rowid AS r FROM text_fts WHERE text_fts MATCH ?", listOf(q))) r.long("r")?.let { matched.add(it) }
        // «Sin texto (escaneado)» books are found by their metadata only (CA21): their stray letters never hit.
        val ordered = books.filter { (allowed?.contains(it.id) ?: true) && it.textState != TextState.NONE }.sortedWith { a, b ->
            val ao = a.openedAt
            val bo = b.openedAt
            when {
                (ao == null) != (bo == null) -> if (ao != null) -1 else 1
                ao != null && bo != null && ao != bo -> if (ao > bo) -1 else 1
                a.addedAt != b.addedAt -> if (a.addedAt > b.addedAt) -1 else 1
                else -> a.id.compareTo(b.id)
            }
        }
        val picked = ArrayList<Triple<Long, String, Int>>()
        outer@ for (b in ordered) {
            for (r in db.queryList("SELECT rowid AS r, unit FROM page_text WHERE book_id = ? ORDER BY unit", listOf(b.id))) {
                val rid = r.long("r") ?: continue
                if (rid !in matched) continue
                picked.add(Triple(rid, b.id, r.int("unit") ?: 0))
                if (picked.size >= count) break@outer
            }
        }
        if (picked.isEmpty()) return emptyList()
        val wanted = picked.map { it.first }.toHashSet()
        val sortedIds = wanted.sorted()
        val snippets = HashMap<Long, String>()
        var runStart = 0
        for (k in sortedIds.indices) {
            if (k != sortedIds.size - 1 && sortedIds[k + 1] - sortedIds[k] <= 64) continue
            val rows = db.queryList(
                "SELECT rowid AS r, snippet(text_fts, 0, char(1), char(2), '…', $SNIPPET_TOKENS) AS s FROM text_fts WHERE text_fts MATCH ? AND rowid BETWEEN ? AND ?",
                listOf(q, sortedIds[runStart], sortedIds[k]),
            )
            for (r in rows) { val v = r.long("r") ?: continue; if (v in wanted) snippets[v] = r.string("s") ?: "" }
            runStart = k + 1
        }
        return picked.map { Triple(it.second, it.third, snippets[it.first] ?: "") }
    }

    /** Removes the \u0001/\u0002 markers, returning the text and the marked ranges (UTF-16 offsets, end exclusive). */
    fun parseSnippet(s: String): Pair<String, List<List<Int>>> {
        val text = StringBuilder()
        val ranges = ArrayList<List<Int>>()
        var start: Int? = null
        for (u in s) {
            if (u.code == 1) { start = text.length; continue }
            if (u.code == 2) {
                val st = start
                if (st != null && text.length > st) ranges.add(listOf(st, text.length))
                start = null
                continue
            }
            text.append(u)
        }
        return text.toString().replace("\n", " ") to ranges
    }
}

/**
 * The text rows shown before «Ver las n páginas restantes» (D15): at most `rows`, at most `perBook` per book, round
 * robin over the books in order of their best hit; `more[bookId]` = hits of that book not shown.
 */
object SearchPreview {
    fun rows(hits: List<TextHit>, rows: Int = 4, perBook: Int = 2): Pair<List<TextHit>, Map<String, Int>> {
        val order = ArrayList<String>()
        val byBook = LinkedHashMap<String, MutableList<TextHit>>()
        for (h in hits) {
            if (byBook[h.bookId] == null) order.add(h.bookId)
            byBook.getOrPut(h.bookId) { ArrayList() }.add(h)
        }
        val taken = HashMap<String, Int>()
        val out = ArrayList<TextHit>()
        var round = 0
        while (out.size < rows && round < perBook) {
            var any = false
            for (b in order) {
                if (out.size >= rows) break
                val list = byBook[b] ?: emptyList()
                if (round < list.size) { out.add(list[round]); taken[b] = (taken[b] ?: 0) + 1; any = true }
            }
            if (!any) break
            round += 1
        }
        val more = LinkedHashMap<String, Int>()
        for (b in order) {
            val n = (byBook[b]?.size ?: 0) - (taken[b] ?: 0)
            if (n > 0 && taken[b] != null) more[b] = n
        }
        val grouped = order.flatMap { b -> out.filter { it.bookId == b } }
        return grouped to more
    }
}
