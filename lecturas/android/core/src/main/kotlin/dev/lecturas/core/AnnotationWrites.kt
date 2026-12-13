@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.CanonicalJson
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.Eraser
import dev.libreta.core.EraserMode
import dev.libreta.core.IdGenerator
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.Limits
import dev.libreta.core.Point
import dev.libreta.core.RGBAColor
import dev.libreta.core.SqlValue
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle

// Notes/AnnotationWrites.swift and Notes/AnnotationLog.swift of LecturasCore: the write side of the book's
// annotations (docs/SPEC.md «Tools», «Data model», D31, D32) and the reader session's undo / redo.

/** Swatch / highlight color (docs/SPEC.md «Tools»). */
val AnnotationColor.highlightHex: String
    get() = when (this) {
        AnnotationColor.YELLOW -> "#F5D547"
        AnnotationColor.GREEN -> "#8BD17C"
        AnnotationColor.BLUE -> "#8DB8F2"
        AnnotationColor.PINK -> "#F29BC1"
    }

/** Sticky-note card color. */
val AnnotationColor.stickyNoteHex: String
    get() = when (this) {
        AnnotationColor.YELLOW -> "#FCE38A"
        AnnotationColor.BLUE -> "#CFE0FA"
        AnnotationColor.GREEN -> "#D4EDC9"
        AnnotationColor.PINK -> "#F9D3E3"
    }

/** Sticky-note icon color. */
val AnnotationColor.stickyIconHex: String
    get() = when (this) {
        AnnotationColor.YELLOW -> "#F5C451"
        AnnotationColor.BLUE -> "#8DB8F2"
        AnnotationColor.GREEN -> "#8BD17C"
        AnnotationColor.PINK -> "#F29BC1"
    }

/** Spanish name (accessibility: colors are never the only cue). */
val AnnotationColor.displayName: String
    get() = when (this) {
        AnnotationColor.YELLOW -> "Amarillo"
        AnnotationColor.GREEN -> "Verde"
        AnnotationColor.BLUE -> "Azul"
        AnnotationColor.PINK -> "Rosa"
    }

/**
 * Writes of the book's annotations. Every call is one transaction: validation like stored rows, `position` from the
 * locator / anchor, `notes_fts` upkeep (highlight notes, sticky text) and `books.updated_at`. Inside
 * [AnnotationSession.perform] the calls of one gesture are one undo step. Nothing is ever written into the PDF or EPUB.
 */
object Annotations {
    const val MAX_STICKY_TEXT_BYTES = 64 * 1024
    const val MAX_NOTE = 4000
    const val MAX_BOOKMARK_NAME = 200
    val markerWidths = listOf(12.0, 18.0, 24.0)
    const val MARKER_ERASER_RADIUS = 8.0
    const val STICKY_CANVAS_WIDTH = 226.0
    const val STICKY_CANVAS_MAX_HEIGHT = 1010.0
    const val STICKY_INK_COLOR = "#1C1C1EFF"
    const val STICKY_INK_WIDTH = 1.6

    // MARK: Shared

    internal fun checkPage(book: Book, page: Int) {
        if (book.format != BookFormat.PDF) throw Errors.invalid("«${book.title}» no es un PDF")
        if (page !in 1..maxOf(1, book.pageCount)) throw Errors.invalid("La página $page no existe (el libro tiene ${book.pageCount})")
    }

    internal fun checkLocator(book: Book, locator: Locator) {
        when (locator) {
            is Locator.Pdf -> checkPage(book, locator.page)
            is Locator.Epub -> if (book.format != BookFormat.EPUB) throw Errors.invalid("«${book.title}» no es un EPUB")
        }
    }

    internal fun bump(library: Library, bookId: String) {
        library.db.run("UPDATE books SET updated_at = max(updated_at, ?) WHERE id = ?", library.now(), bookId)
    }

    internal fun setFts(library: Library, bookId: String, kind: String, refId: String, text: String) {
        library.db.run("DELETE FROM notes_fts WHERE kind = ? AND ref_id = ?", kind, refId)
        if (text.isNotBlank()) {
            library.db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, ?, ?, ?)", bookId, kind, refId, text)
        }
    }

    internal fun cleanNote(s: String): String {
        val t = TextKey.nfc(s)
        if (TextKey.scalarCount(t) > MAX_NOTE) throw Errors.invalid("La nota es demasiado larga (máximo $MAX_NOTE caracteres)")
        return t
    }

    // MARK: Bookmarks

    fun addBookmark(library: Library, bookId: String, locator: Locator, name: String = ""): Bookmark {
        val id = IdGenerator.make()
        library.write {
            val b = library.requireBook(bookId)
            checkLocator(b, locator)
            library.touchAnnotation(AnnotationTable.BOOKMARKS, id)
            val t = library.now()
            library.db.run(
                "INSERT INTO bookmarks (id, book_id, locator_json, position, name, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                id, bookId, locator.jsonText, locator.position, MetadataRules.clean(name, MAX_BOOKMARK_NAME), t, t,
            )
            bump(library, bookId)
        }
        return requireBookmark(library, id)
    }

    fun renameBookmark(library: Library, id: String, name: String): Bookmark {
        library.write {
            val m = requireBookmark(library, id)
            library.touchAnnotation(AnnotationTable.BOOKMARKS, id)
            library.db.run("UPDATE bookmarks SET name = ?, updated_at = ? WHERE id = ?", MetadataRules.clean(name, MAX_BOOKMARK_NAME), library.now(), id)
            bump(library, m.bookId)
        }
        return requireBookmark(library, id)
    }

    fun deleteBookmark(library: Library, id: String) {
        library.write {
            val m = requireBookmark(library, id)
            library.touchAnnotation(AnnotationTable.BOOKMARKS, id)
            library.db.run("DELETE FROM bookmarks WHERE id = ?", id)
            bump(library, m.bookId)
        }
    }

    /** The ribbon / «Marcar página» on a PDF page: removes the page's bookmarks (returns null) or adds one. */
    fun toggleBookmark(library: Library, bookId: String, page: Int): Bookmark? = library.write {
        val existing = library.bookmarks(bookId).filter { it.locator.pdfPage == page }
        if (existing.isEmpty()) return@write addBookmark(library, bookId, Locator.Pdf(page, null))
        for (m in existing) deleteBookmark(library, m.id)
        null
    }

    fun requireBookmark(library: Library, id: String): Bookmark {
        val bookId = library.db.queryOne("SELECT book_id FROM bookmarks WHERE id = ?", id)?.string("book_id")
        return bookId?.let { b -> library.bookmarks(b).firstOrNull { it.id == id } }
            ?: throw Errors.notFound("No hay ningún marcador con id $id")
    }

    // MARK: Highlights

    /** A text highlight on a PDF page from a phrase: its first whole-word occurrence in the page's positioned text. */
    fun addHighlight(library: Library, bookId: String, page: Int, text: String, color: AnnotationColor = AnnotationColor.YELLOW, note: String = ""): Highlight {
        val b = library.requireBook(bookId)
        checkPage(b, page)
        val positioned = TextSelection.positionedText(library, bookId, page)
        val at = wholeWordIndex(text, positioned.text) ?: throw Errors.notFound("«$text» no está en la página $page")
        return addHighlight(library, bookId, page, at until at + text.length, color, note, positioned)
    }

    /** The first occurrence (UTF-16) of `needle` in `text` on word boundaries (Swift `wholeWordRange`); null when none. */
    fun wholeWordIndex(needle: String, text: String): Int? {
        if (needle.isEmpty() || needle.length > text.length) return null
        fun isWordAt(units: CharSequence, i: Int) = TextSelection.scalar(i, units)?.let { TextSelection.isWord(it) } ?: false
        val startsWord = isWordAt(needle, 0)
        val endsWord = isWordAt(needle, needle.length - 1)
        var from = 0
        while (true) {
            val i = text.indexOf(needle, from)
            if (i < 0) return null
            val okStart = !startsWord || i == 0 || !isWordAt(text, i - 1)
            val okEnd = !endsWord || i + needle.length >= text.length || !isWordAt(text, i + needle.length)
            if (okStart && okEnd) return i
            from = i + 1
        }
    }

    /**
     * A text highlight on a PDF page from a UTF-16 range (`until` form) of its positioned text, clamped to 4 000
     * characters, with the D32 merge / take-over rules. Returns the resulting highlight.
     */
    fun addHighlight(
        library: Library, bookId: String, page: Int, range: IntRange, color: AnnotationColor = AnnotationColor.YELLOW,
        note: String = "", positioned: PositionedText? = null,
    ): Highlight {
        val b = library.requireBook(bookId)
        checkPage(b, page)
        val pt = positioned ?: TextSelection.positionedText(library, bookId, page)
        val span = HighlightSpan.Pdf(page, pt)
        val clamped = span.clamp(range.first, range.last + 1)
        if (clamped.second <= clamped.first) throw Errors.invalid("No hay texto para resaltar")
        return applyTextHighlight(library, bookId, span, clamped.first, clamped.second, color, cleanNote(note))
    }

    /** A highlight from a complete anchor: a `pdf-rect`, a PDF text anchor, or an EPUB range (D32 with `textMap`). */
    fun addHighlight(
        library: Library, bookId: String, anchor: HighlightAnchor, text: String, color: AnnotationColor = AnnotationColor.YELLOW,
        note: String = "", progression: Double? = null, textMap: EpubTextMap? = null,
    ): Highlight {
        val b = library.requireBook(bookId)
        val n = cleanNote(note)
        return when (anchor) {
            is HighlightAnchor.PdfRect -> {
                checkPage(b, anchor.page)
                insertHighlight(library, bookId, anchor, anchor.page.toDouble(), color, "", n)
            }
            is HighlightAnchor.PdfText -> addHighlight(library, bookId, anchor.page, anchor.start until anchor.end, color, n)
            is HighlightAnchor.Epub -> {
                if (b.format != BookFormat.EPUB) throw Errors.invalid("«${b.title}» no es un EPUB")
                val position = (progression ?: 0.0).coerceIn(0.0, 1.0) * 1_000_000
                if (textMap != null) {
                    val s = HighlightSpan.offset(textMap, anchor.start)
                    val e = HighlightSpan.offset(textMap, anchor.end)
                    if (s != null && e != null && e > s) {
                        val source = HighlightSpan.Epub(anchor.spine, textMap, position)
                        val c = source.clamp(s, e)
                        return applyTextHighlight(library, bookId, source, c.first, c.second, color, n)
                    }
                }
                val shown = text.ifEmpty { anchor.exact }
                if (TextKey.scalarCount(shown) > HighlightAnchor.MAX_TEXT) throw Errors.invalid("Máximo ${HighlightAnchor.MAX_TEXT} caracteres por resaltado")
                insertHighlight(library, bookId, anchor, position, color, shown, n)
            }
        }
    }

    /** Recolor and/or change the note of a highlight. */
    fun updateHighlight(library: Library, id: String, color: AnnotationColor?, note: String?): Highlight {
        library.write {
            val h = requireHighlight(library, id)
            library.touchAnnotation(AnnotationTable.HIGHLIGHTS, id)
            val newNote = note?.let { cleanNote(it) } ?: h.note
            library.db.run("UPDATE highlights SET color = ?, note = ?, updated_at = ? WHERE id = ?", (color ?: h.color).raw, newNote, library.now(), id)
            setFts(library, h.bookId, "highlight", id, newNote)
            bump(library, h.bookId)
        }
        return requireHighlight(library, id)
    }

    fun deleteHighlight(library: Library, id: String) {
        library.write {
            val h = requireHighlight(library, id)
            library.touchAnnotation(AnnotationTable.HIGHLIGHTS, id)
            library.db.run("DELETE FROM highlights WHERE id = ?", id)
            library.db.run("DELETE FROM notes_fts WHERE kind = 'highlight' AND ref_id = ?", id)
            bump(library, h.bookId)
        }
    }

    fun requireHighlight(library: Library, id: String): Highlight {
        val bookId = library.db.queryOne("SELECT book_id FROM highlights WHERE id = ?", id)?.string("book_id")
        return bookId?.let { b -> library.highlights(b).firstOrNull { it.id == id } }
            ?: throw Errors.notFound("No hay ningún resaltado con id $id")
    }

    internal fun insertHighlight(
        library: Library, bookId: String, anchor: HighlightAnchor, position: Double, color: AnnotationColor, text: String, note: String,
        id: String = IdGenerator.make(),
    ): Highlight {
        library.write {
            library.touchAnnotation(AnnotationTable.HIGHLIGHTS, id)
            val t = library.now()
            library.db.run(
                "INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                id, bookId, CanonicalJson.string(anchor.json), position, color.raw, text, note, t, t,
            )
            setFts(library, bookId, "highlight", id, note)
            bump(library, bookId)
        }
        return requireHighlight(library, id)
    }

    private fun overlaps(a0: Int, a1: Int, b0: Int, b1: Int) = a0 < b1 && b0 < a1

    /** D32 for text ranges `[lo, hi)` of one unit (PDF page or EPUB spine item). */
    internal fun applyTextHighlight(
        library: Library, bookId: String, source: HighlightSpan, lo: Int, hi: Int, color: AnnotationColor, note: String,
    ): Highlight = library.write {
        val existing = library.highlights(bookId).mapNotNull { h -> source.range(h.anchor)?.let { Triple(h, it.first, it.second) } }
        var u0 = lo
        var u1 = hi
        val merged = ArrayList<Highlight>()
        var changed = true
        while (changed) {
            changed = false
            for ((h, r0, r1) in existing) {
                if (h.color == color && merged.none { it.id == h.id } && overlaps(r0, r1, u0, u1)) {
                    u0 = minOf(u0, r0); u1 = maxOf(u1, r1)
                    merged.add(h)
                    changed = true
                }
            }
        }
        source.clamp(u0, u1).let { u0 = it.first; u1 = it.second }
        for ((h, r0, r1) in existing) {
            if (h.color == color || !overlaps(r0, r1, u0, u1)) continue
            if (r0 >= u0 && r1 <= u1) {
                deleteHighlight(library, h.id)
            } else if (r0 < u0 && r1 > u1) {
                rewrite(library, h, source, r0, u0)
                insertHighlight(library, bookId, source.anchor(u1, r1), source.position(u1), h.color, source.text(u1, r1), "")
            } else if (r0 < u0) {
                rewrite(library, h, source, r0, u0)
            } else {
                rewrite(library, h, source, u1, r1)
            }
        }
        val ordered = merged.sortedWith { a, b -> if (a.createdAt != b.createdAt) a.createdAt.compareTo(b.createdAt) else a.id.compareTo(b.id) }
        val keep = ordered.firstOrNull()
            ?: return@write insertHighlight(library, bookId, source.anchor(u0, u1), source.position(u0), color, source.text(u0, u1), note)
        val notes = (ordered.map { it.note } + note).filter { it.isNotEmpty() }
        for (h in ordered) if (h.id != keep.id) deleteHighlight(library, h.id)
        rewrite(library, keep, source, u0, u1, cleanNote(notes.joinToString("\n")))
        requireHighlight(library, keep.id)
    }

    internal fun rewrite(library: Library, h: Highlight, source: HighlightSpan, lo: Int, hi: Int, note: String? = null) {
        library.touchAnnotation(AnnotationTable.HIGHLIGHTS, h.id)
        val newNote = note ?: h.note
        library.db.run(
            "UPDATE highlights SET anchor_json = ?, position = ?, text = ?, note = ?, updated_at = ? WHERE id = ?",
            CanonicalJson.string(source.anchor(lo, hi).json), source.position(lo), source.text(lo, hi), newNote, library.now(), h.id,
        )
        setFts(library, h.bookId, "highlight", h.id, newNote)
        bump(library, h.bookId)
    }

    // MARK: Free highlighter («Marcador libre»)

    /** The stored style of a marker stroke: LibretaCore's highlighter, color at alpha 0x59, width 12 / 18 / 24. */
    fun markerStyle(color: AnnotationColor, width: Double): StrokeStyle {
        if (width !in markerWidths) throw Errors.invalid("El ancho del marcador es 12, 18 o 24")
        val rgba = RGBAColor.parse(color.highlightHex) ?: RGBAColor.black
        return StrokeStyle(InkTool.HIGHLIGHTER, InkGeometry.storedColor(rgba, InkTool.HIGHLIGHTER), width)
    }

    /** One marker stroke on a PDF page (points in displayed page space). */
    fun addMarkerStroke(
        library: Library, bookId: String, page: Int, points: List<StrokePoint>, color: AnnotationColor = AnnotationColor.YELLOW, width: Double = 18.0,
    ): MarkerStroke {
        val b = library.requireBook(bookId)
        checkPage(b, page)
        return insertMarker(library, bookId, obj("kind" to JsonValue.Str("pdf"), "page" to num(page)), page.toDouble(), points, markerStyle(color, width))
    }

    /** One marker stroke on an EPUB block (points relative to the block, × 1000 ÷ blockWidth). */
    fun addMarkerStroke(
        library: Library, bookId: String, spine: Int, block: List<Int>, blockWidth: Double, progression: Double, points: List<StrokePoint>,
        color: AnnotationColor = AnnotationColor.YELLOW, width: Double = 18.0,
    ): MarkerStroke {
        val b = library.requireBook(bookId)
        if (b.format != BookFormat.EPUB) throw Errors.invalid("«${b.title}» no es un EPUB")
        if (spine < 0 || blockWidth <= 0 || !blockWidth.isFinite() || block.size > Locator.MAX_PATH_DEPTH || block.any { it < 0 }) {
            throw Errors.invalid("Bloque del EPUB no válido")
        }
        val anchor = obj(
            "kind" to JsonValue.Str("epub"), "spine" to num(spine), "block" to arr(block.map { num(it) }), "width" to JsonValue.Num(round2(blockWidth)),
        )
        return insertMarker(library, bookId, anchor, progression.coerceIn(0.0, 1.0) * 1_000_000, points, markerStyle(color, width))
    }

    internal fun insertMarker(library: Library, bookId: String, anchor: JsonValue, position: Double, points: List<StrokePoint>, style: StrokeStyle): MarkerStroke {
        if (points.isEmpty()) throw Errors.invalid("El trazo no tiene puntos")
        val content = ElementContent.stroke(style, points)
        val bounds = content.bounds()
        val id = IdGenerator.make()
        library.write {
            library.touchAnnotation(AnnotationTable.MARKER_STROKES, id)
            val t = library.now()
            library.db.run(
                "INSERT INTO marker_strokes (id, book_id, anchor_json, position, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at)\n" +
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                id, bookId, CanonicalJson.string(anchor), position, CanonicalJson.string(style.json), content.strokeBlob ?: ByteArray(0),
                bounds.minX, bounds.minY, bounds.maxX, bounds.maxY, t, t,
            )
            bump(library, bookId)
        }
        return library.markerStrokes(bookId).firstOrNull { it.id == id } ?: throw Errors.database("No se pudo leer el trazo guardado")
    }

    fun deleteMarkerStrokes(library: Library, ids: List<String>) {
        library.write {
            for (id in ids) {
                val bookId = library.db.queryOne("SELECT book_id FROM marker_strokes WHERE id = ?", id)?.string("book_id")
                    ?: throw Errors.notFound("No hay ningún trazo con id $id")
                library.touchAnnotation(AnnotationTable.MARKER_STROKES, id)
                library.db.run("DELETE FROM marker_strokes WHERE id = ?", id)
                bump(library, bookId)
            }
        }
    }

    /** «Borrador» of the free highlighter: removes whole marker strokes of a PDF page the eraser path touches. */
    fun eraseMarkerStrokes(library: Library, bookId: String, page: Int, path: List<Pair<Double, Double>>, radius: Double = MARKER_ERASER_RADIUS): List<String> {
        val strokes = markerStrokes(library, bookId, page)
        val elements = strokes.map { m ->
            val content = ElementContent.of(dev.libreta.core.ElementKind.STROKE, m.style, m.stroke)
            Element(m.id, "marker", "a0", content, content.bounds(), 0, 0)
        }
        val result = Eraser.erase(path.map { Point(it.first, it.second) }, radius, EraserMode.STROKE, elements)
        val ids = result.removedIds
        if (ids.isNotEmpty()) deleteMarkerStrokes(library, ids)
        return ids
    }

    /** The marker strokes of one PDF page. */
    fun markerStrokes(library: Library, bookId: String, page: Int): List<MarkerStroke> = library.markerStrokes(bookId).filter {
        val o = it.anchor.objectValue
        o?.get("kind")?.stringValue == "pdf" && o["page"]?.intValue == page
    }

    // MARK: Sticky notes

    /** A sticky note at a point of a PDF page (displayed page space, points). */
    fun addStickyNote(library: Library, bookId: String, page: Int, x: Double, y: Double, text: String = "", color: AnnotationColor = AnnotationColor.YELLOW): StickyNote {
        val b = library.requireBook(bookId)
        checkPage(b, page)
        if (!x.isFinite() || !y.isFinite() || Math.abs(x) > Limits.MAX_COORDINATE || Math.abs(y) > Limits.MAX_COORDINATE) {
            throw Errors.invalid("Punto fuera de la página")
        }
        val anchor = obj(
            "kind" to JsonValue.Str("pdf"), "page" to num(page), "x" to JsonValue.Num(round2(x)), "y" to JsonValue.Num(round2(y)),
            "pinned" to JsonValue.Bool(false),
        )
        return insertSticky(library, bookId, anchor, page.toDouble(), text, color)
    }

    /** A sticky note at an EPUB position (its icon sits in the right margin at that line). */
    fun addStickyNote(library: Library, bookId: String, locator: Locator, text: String = "", color: AnnotationColor = AnnotationColor.YELLOW): StickyNote {
        val b = library.requireBook(bookId)
        if (locator is Locator.Pdf) return addStickyNote(library, bookId, locator.page, 36.0, 36.0, text, color)
        val e = locator as Locator.Epub
        checkLocator(b, locator)
        val anchor = obj("kind" to JsonValue.Str("epub"), "spine" to num(e.spine), "path" to arr(e.path.map { num(it) }), "offset" to num(e.offset))
        return insertSticky(library, bookId, anchor, locator.position, text, color)
    }

    internal fun checkStickyText(text: String): String {
        val t = TextKey.nfc(text)
        if (t.toByteArray(Charsets.UTF_8).size > MAX_STICKY_TEXT_BYTES) throw Errors.invalid("La nota es demasiado larga (máximo 64 KB)")
        return t
    }

    internal fun insertSticky(library: Library, bookId: String, anchor: JsonValue, position: Double, text: String, color: AnnotationColor): StickyNote {
        val t0 = checkStickyText(text)
        val id = IdGenerator.make()
        library.write {
            library.touchAnnotation(AnnotationTable.STICKY_NOTES, id)
            val t = library.now()
            library.db.run(
                "INSERT INTO sticky_notes (id, book_id, anchor_json, position, color, text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                id, bookId, CanonicalJson.string(anchor), position, color.raw, t0, t, t,
            )
            setFts(library, bookId, "sticky", id, t0)
            bump(library, bookId)
        }
        return requireStickyNote(library, id)
    }

    /** Text and/or color of a sticky note. */
    fun updateStickyNote(library: Library, id: String, text: String?, color: AnnotationColor?): StickyNote {
        library.write {
            val n = requireStickyNote(library, id)
            val newText = text?.let { checkStickyText(it) } ?: n.text
            library.touchAnnotation(AnnotationTable.STICKY_NOTES, id)
            library.db.run("UPDATE sticky_notes SET text = ?, color = ?, updated_at = ? WHERE id = ?", newText, (color ?: n.color).raw, library.now(), id)
            setFts(library, n.bookId, "sticky", id, newText)
            bump(library, n.bookId)
        }
        return requireStickyNote(library, id)
    }

    /** Drags a PDF sticky note's icon to a point (then `pinned`). */
    fun moveStickyNote(library: Library, id: String, x: Double, y: Double): StickyNote {
        library.write {
            val n = requireStickyNote(library, id)
            val o = n.anchor.objectValue
            val page = o?.get("page")?.intValue
            if (o?.get("kind")?.stringValue != "pdf" || page == null) throw Errors.invalid("Las notas de un EPUB siguen a su línea")
            if (!x.isFinite() || !y.isFinite() || Math.abs(x) > Limits.MAX_COORDINATE || Math.abs(y) > Limits.MAX_COORDINATE) {
                throw Errors.invalid("Punto fuera de la página")
            }
            val anchor = obj(
                "kind" to JsonValue.Str("pdf"), "page" to num(page), "x" to JsonValue.Num(round2(x)), "y" to JsonValue.Num(round2(y)),
                "pinned" to JsonValue.Bool(true),
            )
            library.touchAnnotation(AnnotationTable.STICKY_NOTES, id)
            library.db.run("UPDATE sticky_notes SET anchor_json = ?, updated_at = ? WHERE id = ?", CanonicalJson.string(anchor), library.now(), id)
            bump(library, n.bookId)
        }
        return requireStickyNote(library, id)
    }

    /** The default sticky ink style: ballpoint `#1C1C1EFF` 1.6 pt (or the pencil). */
    fun stickyInkStyle(pencil: Boolean = false): StrokeStyle =
        StrokeStyle(if (pencil) InkTool.PENCIL else InkTool.BALLPOINT, STICKY_INK_COLOR, STICKY_INK_WIDTH)

    /** Adds ink strokes to a sticky note (points in the note's 226 pt wide canvas, y 0…1010). */
    fun addStickyInk(library: Library, id: String, strokes: List<List<StrokePoint>>, style: StrokeStyle? = null): StickyNote {
        val s = style ?: stickyInkStyle()
        if (s.tool != InkTool.BALLPOINT && s.tool != InkTool.PENCIL) throw Errors.invalid("La nota se escribe con bolígrafo o lápiz")
        library.write {
            val n = requireStickyNote(library, id)
            library.touchAnnotation(AnnotationTable.STICKY_NOTES, id)
            var z = (n.strokes.maxOfOrNull { it.z } ?: -1) + 1
            for (pts in strokes) {
                if (pts.isEmpty() || pts.any { it.x < -1 || it.x > STICKY_CANVAS_WIDTH + 1 || it.y < -1 || it.y > STICKY_CANVAS_MAX_HEIGHT + 1 }) {
                    throw Errors.invalid("El trazo sale de la nota")
                }
                library.db.run(
                    "INSERT INTO sticky_strokes (id, note_id, z, data_json, stroke_blob) VALUES (?, ?, ?, ?, ?)",
                    IdGenerator.make(), id, z, CanonicalJson.string(s.json), StrokeBlob.encode(pts),
                )
                z += 1
            }
            library.db.run("UPDATE sticky_notes SET updated_at = ? WHERE id = ?", library.now(), id)
            bump(library, n.bookId)
        }
        return requireStickyNote(library, id)
    }

    /** Removes ink strokes of a sticky note (the note's eraser). */
    fun removeStickyInk(library: Library, id: String, strokeIds: List<String>): StickyNote {
        library.write {
            val n = requireStickyNote(library, id)
            library.touchAnnotation(AnnotationTable.STICKY_NOTES, id)
            for (s in strokeIds) library.db.run("DELETE FROM sticky_strokes WHERE id = ? AND note_id = ?", s, id)
            library.db.run("UPDATE sticky_notes SET updated_at = ? WHERE id = ?", library.now(), id)
            bump(library, n.bookId)
        }
        return requireStickyNote(library, id)
    }

    fun deleteStickyNote(library: Library, id: String) {
        library.write {
            val n = requireStickyNote(library, id)
            library.touchAnnotation(AnnotationTable.STICKY_NOTES, id)
            library.db.run("DELETE FROM sticky_strokes WHERE note_id = ?", id)
            library.db.run("DELETE FROM sticky_notes WHERE id = ?", id)
            library.db.run("DELETE FROM notes_fts WHERE kind = 'sticky' AND ref_id = ?", id)
            bump(library, n.bookId)
        }
    }

    /** Closing a note: an empty note closed without content is deleted. True when deleted. */
    fun closeStickyNote(library: Library, id: String): Boolean {
        val n = requireStickyNote(library, id)
        if (n.text.isNotBlank() || n.strokes.isNotEmpty()) return false
        deleteStickyNote(library, id)
        return true
    }

    fun requireStickyNote(library: Library, id: String): StickyNote {
        val bookId = library.db.queryOne("SELECT book_id FROM sticky_notes WHERE id = ?", id)?.string("book_id")
        return bookId?.let { b -> library.stickyNotes(b).firstOrNull { it.id == id } }
            ?: throw Errors.notFound("No hay ninguna nota adhesiva con id $id")
    }

    private fun num(i: Int): JsonValue = JsonValue.Num(i.toDouble())
}

/** Text ranges of highlights within one unit (PDF page / EPUB spine item), for the D32 rules. */
sealed class HighlightSpan {
    class Pdf(val page: Int, val positioned: PositionedText) : HighlightSpan()
    class Epub(val spine: Int, val map: EpubTextMap, val pos: Double) : HighlightSpan()

    val units: String get() = when (this) { is Pdf -> positioned.text; is Epub -> map.text }

    /** The range inside the text, not splitting surrogate pairs, at most 4 000 scalars. */
    fun clamp(from: Int, to: Int): Pair<Int, Int> {
        val u = units
        var lo = maxOf(0, minOf(from, u.length))
        var hi = maxOf(lo, minOf(to, u.length))
        if (lo > 0 && lo < u.length && Character.isLowSurrogate(u[lo])) lo -= 1
        if (hi > 0 && hi < u.length && Character.isLowSurrogate(u[hi])) hi += 1
        var scalars = 0
        var i = lo
        while (i < hi) {
            scalars += 1
            if (scalars > HighlightAnchor.MAX_TEXT) { hi = i; break }
            i += if (Character.isHighSurrogate(u[i]) && i + 1 < hi) 2 else 1
        }
        return lo to hi
    }

    fun text(from: Int, to: Int): String {
        val u = units
        val a = maxOf(0, from)
        val b = minOf(u.length, to)
        return if (b <= a) "" else u.substring(a, b)
    }

    fun anchor(from: Int, to: Int): HighlightAnchor {
        val (prefix, suffix) = HighlightAnchor.context(units, from, to)
        return when (this) {
            is Pdf -> HighlightAnchor.PdfText(page, from, to, text(from, to), prefix, suffix, TextSelection.lineQuads(positioned, from, to))
            is Epub -> HighlightAnchor.Epub(spine, point(map, from), point(map, to), text(from, to), prefix, suffix)
        }
    }

    fun position(start: Int): Double = when (this) {
        is Pdf -> page.toDouble() + start.toDouble() / 1_000_000
        is Epub -> pos
    }

    /** The range of a stored highlight in this unit, null for other units / kinds. */
    fun range(anchor: HighlightAnchor): Pair<Int, Int>? = when {
        this is Pdf && anchor is HighlightAnchor.PdfText -> if (anchor.page == page && anchor.end > anchor.start) anchor.start to anchor.end else null
        this is Epub && anchor is HighlightAnchor.Epub && anchor.spine == spine -> {
            val a = offset(map, anchor.start)
            val b = offset(map, anchor.end)
            if (a != null && b != null && b > a) a to b else null
        }
        else -> null
    }

    companion object {
        /** The spine-item offset of an EPUB point (its element's start + offset), null when the path is unknown. */
        fun offset(map: EpubTextMap, p: EpubPoint): Int? {
            val e = map.entries.firstOrNull { it.path == p.path } ?: return null
            return if (p.offset <= e.length) e.start + p.offset else null
        }

        /** The point of a spine-item offset: the deepest element containing it (the last such entry). */
        fun point(map: EpubTextMap, offset: Int): EpubPoint {
            val e = map.entries.lastOrNull { it.start <= offset && offset <= it.start + it.length } ?: return EpubPoint(emptyList(), offset)
            return EpubPoint(e.path, offset - e.start)
        }
    }
}

// MARK: Undo / redo (Notes/AnnotationLog.swift)

/** What one undo step of the reader did (the «Deshacer …» name, Spanish). */
enum class AnnotationOperation(val raw: String, val displayName: String) {
    HIGHLIGHT("highlight", "resaltar"), HIGHLIGHT_COLOR("highlight.color", "cambiar color"),
    HIGHLIGHT_NOTE("highlight.note", "nota del resaltado"), HIGHLIGHT_DELETE("highlight.delete", "borrar resaltado"),
    MARKER("marker", "marcador libre"), MARKER_ERASE("marker.erase", "borrar trazos"),
    STICKY("sticky", "nota adhesiva"), STICKY_TEXT("sticky.text", "texto de la nota"), STICKY_INK("sticky.ink", "escritura de la nota"),
    STICKY_MOVE("sticky.move", "mover nota"), STICKY_COLOR("sticky.color", "cambiar color"), STICKY_DELETE("sticky.delete", "borrar nota"),
    BOOKMARK("bookmark", "marcar página"), BOOKMARK_RENAME("bookmark.rename", "nombre del marcador"),
    BOOKMARK_DELETE("bookmark.delete", "borrar marcador"), OTHER("other", "cambio"),
}

/** The annotation tables an undo step can touch (`sticky_notes` rows carry their `sticky_strokes`). */
enum class AnnotationTable(val raw: String, val ftsKind: String?, val ftsColumn: String?) {
    BOOKMARKS("bookmarks", null, null), HIGHLIGHTS("highlights", "highlight", "note"),
    MARKER_STROKES("marker_strokes", null, null), STICKY_NOTES("sticky_notes", "sticky", "text"),
}

/** A full row image: its columns and, for sticky notes, its strokes (ordered by z, id). */
internal class AnnotationRowImage(val columns: Map<String, Any?>, val children: List<Map<String, Any?>>) {
    override fun equals(other: Any?): Boolean = other is AnnotationRowImage && same(columns, other.columns) &&
        children.size == other.children.size && children.indices.all { same(children[it], other.children[it]) }

    override fun hashCode(): Int = columns.keys.hashCode()

    companion object {
        fun same(a: Map<String, Any?>, b: Map<String, Any?>): Boolean = a.keys == b.keys && a.keys.all { k ->
            val x = a[k]
            val y = b[k]
            if (x is ByteArray && y is ByteArray) x.contentEquals(y) else x == y
        }
    }
}

internal data class AnnotationRowKey(val table: AnnotationTable, val id: String)

internal class AnnotationChange(val key: AnnotationRowKey, val before: AnnotationRowImage?, val after: AnnotationRowImage?)

/** Collects the row images of the rows a write touches (bound per thread for the duration of a session's perform). */
internal class AnnotationRecorder {
    val order = ArrayList<AnnotationRowKey>()
    val before = HashMap<AnnotationRowKey, AnnotationRowImage?>()

    companion object {
        val current = ThreadLocal<AnnotationRecorder?>()
    }
}

private fun sqlToAny(v: SqlValue): Any? = when (v) {
    is SqlValue.Null -> null
    is SqlValue.IntV -> v.v
    is SqlValue.DoubleV -> v.v
    is SqlValue.TextV -> v.v
    is SqlValue.BlobV -> v.v
}

/** Called by every annotation writer before it changes `table`/`id` (inside its write transaction). */
internal fun Library.touchAnnotation(table: AnnotationTable, id: String) {
    val rec = AnnotationRecorder.current.get() ?: return
    val key = AnnotationRowKey(table, id)
    if (rec.before.containsKey(key)) return
    rec.before[key] = annotationImage(table, id)
    rec.order.add(key)
}

internal fun Library.annotationImage(table: AnnotationTable, id: String): AnnotationRowImage? {
    val row = db.queryOne("SELECT * FROM ${table.raw} WHERE id = ?", id) ?: return null
    val cols = row.columns.mapValues { (_, i) -> sqlToAny(row.values[i]) }
    val children = if (table == AnnotationTable.STICKY_NOTES) {
        db.query("SELECT * FROM sticky_strokes WHERE note_id = ? ORDER BY z, id", id).map { s -> s.columns.mapValues { (_, i) -> sqlToAny(s.values[i]) } }
    } else emptyList()
    return AnnotationRowImage(cols, children)
}

/** Sets a row to `image` (null deletes it), keeping `notes_fts` in step. Inside a write. */
internal fun Library.applyAnnotationImage(key: AnnotationRowKey, image: AnnotationRowImage?) {
    val table = key.table.raw
    if (key.table == AnnotationTable.STICKY_NOTES) db.run("DELETE FROM sticky_strokes WHERE note_id = ?", key.id)
    db.run("DELETE FROM $table WHERE id = ?", key.id)
    key.table.ftsKind?.let { db.run("DELETE FROM notes_fts WHERE kind = ? AND ref_id = ?", it, key.id) }
    if (image == null) return
    fun insert(t: String, cols: Map<String, Any?>) {
        val names = cols.keys.sorted()
        db.run("INSERT INTO $t (${names.joinToString(", ")}) VALUES (${names.joinToString(", ") { "?" }})", *names.map { cols[it] }.toTypedArray())
    }
    insert(table, image.columns)
    for (c in image.children) insert("sticky_strokes", c)
    val kind = key.table.ftsKind
    val col = key.table.ftsColumn
    val text = col?.let { image.columns[it] as? String }
    val book = image.columns["book_id"] as? String
    if (kind != null && !text.isNullOrEmpty() && book != null) {
        db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, ?, ?, ?)", book, kind, key.id, text)
    }
}

/**
 * Undo / redo of the reader's annotation actions of **this reader session** (D30, D32 «one gesture = one undo step»):
 * each [perform] is one transaction and one step holding the before/after images of every row it changed. An undo
 * applies the before images only when every row is still as the step left it; otherwise it throws `conflict` «Otro
 * cambio impide deshacer», the step leaves the stack and nothing changes. Not thread-safe: use it from one thread.
 */
class AnnotationSession(val library: Library, val bookId: String) {
    private class Step(val operation: AnnotationOperation, val changes: List<AnnotationChange>)

    private val undoStack = ArrayList<Step>()
    private val redoStack = ArrayList<Step>()

    init {
        library.requireBook(bookId)
    }

    val canUndo: Boolean get() = undoStack.isNotEmpty()
    val canRedo: Boolean get() = redoStack.isNotEmpty()
    val undoOperation: AnnotationOperation? get() = undoStack.lastOrNull()?.operation
    val redoOperation: AnnotationOperation? get() = redoStack.lastOrNull()?.operation

    /** Runs the `Annotations.*` calls of one gesture as one transaction and one undo step. */
    fun <T> perform(operation: AnnotationOperation, body: () -> T): T {
        val rec = AnnotationRecorder()
        return library.write {
            val saved = AnnotationRecorder.current.get()
            AnnotationRecorder.current.set(rec)
            val v = try { body() } finally { AnnotationRecorder.current.set(saved) }
            val changes = ArrayList<AnnotationChange>()
            for (key in rec.order) {
                val before = rec.before[key]
                val after = library.annotationImage(key.table, key.id)
                if (before == after) continue
                for (image in listOfNotNull(before, after)) {
                    if (image.columns["book_id"] != bookId) throw Errors.invalid("La operación cambia anotaciones de otro libro")
                }
                changes.add(AnnotationChange(key, before, after))
            }
            if (changes.isNotEmpty()) {
                undoStack.add(Step(operation, changes))
                redoStack.clear()
            }
            v
        }
    }

    /** Reverts the latest step; returns it. */
    fun undo(): AnnotationOperation {
        val step = undoStack.removeLastOrNull() ?: throw Errors.conflict("No hay nada que deshacer")
        try {
            apply(step, undoing = true)
        } catch (e: LibretaException) {
            if (e.message != UNDO_CONFLICT) undoStack.add(step)
            throw e
        } catch (t: Throwable) {
            undoStack.add(step)
            throw t
        }
        redoStack.add(step)
        return step.operation
    }

    /** Re-applies the latest undone step; returns it. */
    fun redo(): AnnotationOperation {
        val step = redoStack.removeLastOrNull() ?: throw Errors.conflict("No hay nada que rehacer")
        try {
            apply(step, undoing = false)
        } catch (e: LibretaException) {
            if (e.message != REDO_CONFLICT) redoStack.add(step)
            throw e
        } catch (t: Throwable) {
            redoStack.add(step)
            throw t
        }
        undoStack.add(step)
        return step.operation
    }

    private fun apply(step: Step, undoing: Boolean) {
        library.write {
            for (c in step.changes) {
                val expected = if (undoing) c.after else c.before
                if (library.annotationImage(c.key.table, c.key.id) != expected) {
                    throw LibretaException(LibretaErrorCode.CONFLICT, if (undoing) UNDO_CONFLICT else REDO_CONFLICT)
                }
            }
            val ordered = if (undoing) step.changes.reversed() else step.changes
            for (c in ordered) library.applyAnnotationImage(c.key, if (undoing) c.before else c.after)
            library.db.run("UPDATE books SET updated_at = max(updated_at, ?) WHERE id = ?", library.now(), bookId)
        }
    }

    companion object {
        const val UNDO_CONFLICT = "Otro cambio impide deshacer"
        const val REDO_CONFLICT = "Otro cambio impide rehacer"
    }
}
