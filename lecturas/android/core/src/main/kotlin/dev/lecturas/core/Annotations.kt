@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.Limits
import dev.libreta.core.SqlRow
import java.util.Base64

// Notes/Annotations.swift (the model and its read side) and the JSON part of Reader/HighlightAnchor.swift.

/** The four highlight / sticky colors (docs/SPEC.md «Tools»). */
enum class AnnotationColor(val raw: String) {
    YELLOW("yellow"), GREEN("green"), BLUE("blue"), PINK("pink");

    companion object {
        fun of(raw: String): AnnotationColor? = entries.firstOrNull { it.raw == raw }
    }
}

private fun b64(d: ByteArray): String = Base64.getEncoder().encodeToString(d)

/** `bookmarks` row. */
data class Bookmark(
    val id: String, val bookId: String, val locator: Locator, val position: Double, val name: String,
    val createdAt: Long, val updatedAt: Long,
) {
    /** `.lecturas` / CLI form. */
    val json: JsonValue
        get() = obj(
            "id" to JsonValue.Str(id), "locator" to locator.json, "position" to JsonValue.Num(position), "name" to JsonValue.Str(name),
            "createdAt" to num(createdAt), "updatedAt" to num(updatedAt),
        )
}

/** `highlights` row. */
data class Highlight(
    val id: String, val bookId: String, val anchor: HighlightAnchor, val position: Double, val color: AnnotationColor,
    val text: String, val note: String, val createdAt: Long, val updatedAt: Long,
) {
    val json: JsonValue
        get() = obj(
            "id" to JsonValue.Str(id), "anchor" to anchor.json, "position" to JsonValue.Num(position),
            "color" to JsonValue.Str(color.raw), "text" to JsonValue.Str(text), "note" to JsonValue.Str(note),
            "createdAt" to num(createdAt), "updatedAt" to num(updatedAt),
        )
}

/** `marker_strokes` row: `anchor` and `style` as stored JSON, `stroke` the LibretaCore LBS1 blob. */
class MarkerStroke(
    val id: String, val bookId: String, val anchor: JsonValue, val position: Double, val style: JsonValue, val stroke: ByteArray,
    val createdAt: Long, val updatedAt: Long,
) {
    val json: JsonValue
        get() = obj(
            "id" to JsonValue.Str(id), "anchor" to anchor, "position" to JsonValue.Num(position), "style" to style,
            "stroke" to JsonValue.Str(b64(stroke)), "createdAt" to num(createdAt), "updatedAt" to num(updatedAt),
        )

    override fun equals(other: Any?) = other is MarkerStroke && other.json == json
    override fun hashCode() = json.hashCode()
}

/** `sticky_notes` row with its ink (`sticky_strokes`). */
class StickyNote(
    val id: String, val bookId: String, val anchor: JsonValue, val position: Double, val color: AnnotationColor, val text: String,
    val strokes: List<Stroke>, val createdAt: Long, val updatedAt: Long,
) {
    class Stroke(val id: String, val z: Int, val style: JsonValue, val stroke: ByteArray)

    val json: JsonValue
        get() = obj(
            "id" to JsonValue.Str(id), "anchor" to anchor, "position" to JsonValue.Num(position), "color" to JsonValue.Str(color.raw),
            "text" to JsonValue.Str(text),
            "strokes" to arr(strokes.map { obj("z" to num(it.z), "style" to it.style, "stroke" to JsonValue.Str(b64(it.stroke))) }),
            "createdAt" to num(createdAt), "updatedAt" to num(updatedAt),
        )

    override fun equals(other: Any?) = other is StickyNote && other.json == json
    override fun hashCode() = json.hashCode()
}

/** Send state of a sheet (docs/SPEC.md «Notes» All notes). */
enum class SheetSendState(val raw: String) { NEVER("never"), SENT("sent"), CHANGED("changed") }

/** `sheets` row: a page of the book's notes notebook (LibretaCore page id) with its reference. */
data class Sheet(
    val pageId: String,
    val bookId: String,
    /** `{"kind":"pdf","page"}` / `{"kind":"epub","spine","chapter"}` or null. */
    val ref: JsonValue?,
    val refLabel: String,
    val position: Double,
    val createdAt: Long,
    val calcoDX: Double,
    val calcoDY: Double,
) {
    val json: JsonValue
        get() = obj(
            "pageId" to JsonValue.Str(pageId), "ref" to (ref ?: JsonValue.Null), "refLabel" to JsonValue.Str(refLabel),
            "position" to JsonValue.Num(position), "createdAt" to num(createdAt),
        )
}

/** An EPUB text position: element path from `<body>` and UTF-16 offset into its `textContent` (D26). */
data class EpubPoint(val path: List<Int>, val offset: Int) {
    val json: JsonValue get() = obj("path" to arr(path.map { num(it) }), "offset" to num(offset))

    companion object {
        fun fromJson(json: JsonValue?, context: String): EpubPoint {
            val f = JsonFields(json, context)
            return EpubPoint(f.intArray("path", 0..1_000_000, Locator.MAX_PATH_DEPTH), f.int("offset", 0..Int.MAX_VALUE))
        }
    }
}

/** `highlights.anchor_json` (docs/SPEC.md «Data model» Text highlights): offsets + quote + geometry. */
sealed class HighlightAnchor {
    /** `{"kind":"pdf","page","start","end","exact","prefix","suffix","quads":[[8 numbers]…]}`. */
    data class PdfText(
        val page: Int, val start: Int, val end: Int, val exact: String, val prefix: String, val suffix: String,
        val quads: List<List<Double>>,
    ) : HighlightAnchor()

    /** `{"kind":"pdf-rect","page","rect":[x,y,w,h]}` (pages without text). */
    data class PdfRect(val page: Int, val rect: List<Double>) : HighlightAnchor()

    /** `{"kind":"epub","spine","start":{path,offset},"end":{…},"exact","prefix","suffix"}`. */
    data class Epub(
        val spine: Int, val start: EpubPoint, val end: EpubPoint, val exact: String, val prefix: String, val suffix: String,
    ) : HighlightAnchor()

    val json: JsonValue
        get() = when (this) {
            is PdfText -> obj(
                "kind" to JsonValue.Str("pdf"), "page" to num(page), "start" to num(start), "end" to num(end),
                "exact" to JsonValue.Str(exact), "prefix" to JsonValue.Str(prefix), "suffix" to JsonValue.Str(suffix),
                "quads" to arr(quads.map { q -> arr(q.map { JsonValue.Num(round2(it)) }) }),
            )
            is PdfRect -> obj("kind" to JsonValue.Str("pdf-rect"), "page" to num(page), "rect" to arr(rect.map { JsonValue.Num(round2(it)) }))
            is Epub -> obj(
                "kind" to JsonValue.Str("epub"), "spine" to num(spine), "start" to start.json, "end" to end.json,
                "exact" to JsonValue.Str(exact), "prefix" to JsonValue.Str(prefix), "suffix" to JsonValue.Str(suffix),
            )
        }

    /** PDF page (1-based), null for EPUB. */
    val pdfPage: Int?
        get() = when (this) {
            is PdfText -> page
            is PdfRect -> page
            is Epub -> null
        }

    /**
     * Re-anchoring on load against the page's current text: offsets whose text equals `exact` win (unchanged); else
     * the unique best occurrence of `exact` by prefix / suffix agreement (`changed`); else the stored anchor as is.
     * Quads are kept. Rectangles and EPUB anchors are returned as they are.
     */
    fun reanchored(pageText: String): Pair<HighlightAnchor, Boolean> {
        if (this !is PdfText) return this to false
        val r = relocate(pageText, start, end, exact, prefix, suffix) ?: return this to false
        return copy(start = r.first, end = r.last + 1) to true
    }

    companion object {
        /** Longest highlighted text (D32). */
        const val MAX_TEXT = 4000
        /** Longest prefix / suffix kept. */
        const val MAX_CONTEXT = 32

        fun fromJson(json: JsonValue?): HighlightAnchor {
            val f = JsonFields(json, "resaltado")
            fun quote(k: String, max: Int): String {
                val s = f.string(k)
                if (TextKey.scalarCount(s) > max) throw f.fail(k, "es demasiado largo")
                return s
            }
            fun coordinate(v: JsonValue, k: String): Double {
                val d = v.doubleValue
                if (d == null || !d.isFinite() || Math.abs(d) > Limits.MAX_COORDINATE) throw f.fail(k, "fuera de rango")
                return d
            }
            return when (f.string("kind")) {
                "pdf" -> {
                    val start = f.int("start", 0..Int.MAX_VALUE)
                    val end = f.int("end", 0..Int.MAX_VALUE)
                    if (end <= start) throw f.fail("end", "debe ser mayor que start")
                    val quads = f.array("quads").map { q ->
                        val a = q.arrayValue
                        if (a == null || a.size != 8) throw f.fail("quads", "debe tener 8 números por cuadrilátero")
                        a.map { coordinate(it, "quads") }
                    }
                    if (quads.size > 1000) throw f.fail("quads", "tiene demasiados cuadriláteros")
                    PdfText(
                        f.int("page", 1..10_000), start, end, quote("exact", MAX_TEXT), quote("prefix", MAX_CONTEXT),
                        quote("suffix", MAX_CONTEXT), quads,
                    )
                }
                "pdf-rect" -> {
                    val r = f.array("rect").map { coordinate(it, "rect") }
                    if (r.size != 4 || r[2] <= 0 || r[3] <= 0) throw f.fail("rect", "debe ser [x, y, ancho, alto]")
                    PdfRect(f.int("page", 1..10_000), r)
                }
                "epub" -> {
                    val start = EpubPoint.fromJson(f.value("start"), "resaltado.start")
                    val end = EpubPoint.fromJson(f.value("end"), "resaltado.end")
                    Epub(f.int("spine", 0..100_000), start, end, quote("exact", MAX_TEXT), quote("prefix", MAX_CONTEXT), quote("suffix", MAX_CONTEXT))
                }
                else -> throw f.fail("kind", "debe ser «pdf», «pdf-rect» o «epub»")
            }
        }

        /** The new range of a quote, or null when the stored offsets still hold or no unique best occurrence exists. */
        fun relocate(text: String, start: Int, end: Int, exact: String, prefix: String, suffix: String): IntRange? {
            val units = text
            val ex = exact
            if (ex.isEmpty()) return null
            if (start >= 0 && end <= units.length && start < end && units.substring(start, end) == ex) return null
            var best = -1
            val bestAt = ArrayList<Int>()
            var k = 0
            while (k + ex.length <= units.length) {
                if (units.regionMatches(k, ex, 0, ex.length)) {
                    var a = 0
                    while (a < prefix.length && a < k && units[k - 1 - a] == prefix[prefix.length - 1 - a]) a += 1
                    var b = 0
                    val after = k + ex.length
                    while (b < suffix.length && after + b < units.length && units[after + b] == suffix[b]) b += 1
                    val score = a + b
                    if (score > best) { best = score; bestAt.clear(); bestAt.add(k) } else if (score == best) bestAt.add(k)
                }
                k += 1
            }
            if (bestAt.size != 1) return null
            return bestAt[0] until bestAt[0] + ex.length
        }

        /** Up to `MAX_CONTEXT` scalars before / after a UTF-16 range. */
        fun context(text: String, from: Int, to: Int): Pair<String, String> {
            val before = text.substring(0, maxOf(0, minOf(from, text.length)))
            val after = text.substring(minOf(text.length, to))
            val b = TextKey.scalars(before)
            val a = TextKey.scalars(after)
            return TextKey.fromScalars(b, maxOf(0, b.size - MAX_CONTEXT), b.size) to TextKey.fromScalars(a, 0, minOf(a.size, MAX_CONTEXT))
        }
    }
}

// MARK: Read side

private fun position(r: SqlRow): Double = r.double("position") ?: 0.0

/** Sort used everywhere annotations are listed and exported: (position, createdAt, id). */
internal fun <T> annotationOrder(key: (T) -> Triple<Double, Long, String>): Comparator<T> = Comparator { x, y ->
    val a = key(x)
    val b = key(y)
    when {
        a.first != b.first -> a.first.compareTo(b.first)
        a.second != b.second -> a.second.compareTo(b.second)
        else -> a.third.compareTo(b.third)
    }
}

private fun parseOrNull(s: String?): JsonValue? = s?.let { runCatching { JsonValue.parse(it) }.getOrNull() }

fun Library.bookmarks(bookId: String): List<Bookmark> =
    db.query("SELECT * FROM bookmarks WHERE book_id = ?", bookId).mapNotNull { r ->
        val loc = r.string("locator_json")?.let { runCatching { Locator.fromJsonText(it) }.getOrNull() } ?: return@mapNotNull null
        Bookmark(r.string("id") ?: "", bookId, loc, position(r), r.string("name") ?: "", r.long("created_at") ?: 0, r.long("updated_at") ?: 0)
    }.sortedWith(annotationOrder { Triple(it.position, it.createdAt, it.id) })

fun Library.highlights(bookId: String): List<Highlight> =
    db.query("SELECT * FROM highlights WHERE book_id = ?", bookId).mapNotNull { r ->
        val anchor = parseOrNull(r.string("anchor_json"))?.let { runCatching { HighlightAnchor.fromJson(it) }.getOrNull() } ?: return@mapNotNull null
        val color = AnnotationColor.of(r.string("color") ?: "") ?: return@mapNotNull null
        Highlight(
            r.string("id") ?: "", bookId, anchor, position(r), color, r.string("text") ?: "", r.string("note") ?: "",
            r.long("created_at") ?: 0, r.long("updated_at") ?: 0,
        )
    }.sortedWith(annotationOrder { Triple(it.position, it.createdAt, it.id) })

fun Library.markerStrokeCount(bookId: String): Int = db.scalarInt("SELECT COUNT(*) FROM marker_strokes WHERE book_id = ?", bookId)

fun Library.markerStrokes(bookId: String): List<MarkerStroke> =
    db.query("SELECT * FROM marker_strokes WHERE book_id = ?", bookId).mapNotNull { r ->
        val anchor = parseOrNull(r.string("anchor_json")) ?: return@mapNotNull null
        val style = parseOrNull(r.string("data_json")) ?: return@mapNotNull null
        MarkerStroke(
            r.string("id") ?: "", bookId, anchor, position(r), style, r.blob("stroke_blob") ?: ByteArray(0),
            r.long("created_at") ?: 0, r.long("updated_at") ?: 0,
        )
    }.sortedWith(annotationOrder { Triple(it.position, it.createdAt, it.id) })

fun Library.stickyNotes(bookId: String): List<StickyNote> =
    db.query("SELECT * FROM sticky_notes WHERE book_id = ?", bookId).mapNotNull { r ->
        val anchor = parseOrNull(r.string("anchor_json")) ?: return@mapNotNull null
        val color = AnnotationColor.of(r.string("color") ?: "") ?: return@mapNotNull null
        val id = r.string("id") ?: ""
        val strokes = db.query("SELECT * FROM sticky_strokes WHERE note_id = ? ORDER BY z, id", id).mapNotNull { s ->
            val style = parseOrNull(s.string("data_json")) ?: return@mapNotNull null
            StickyNote.Stroke(s.string("id") ?: "", s.int("z") ?: 0, style, s.blob("stroke_blob") ?: ByteArray(0))
        }
        StickyNote(
            id, bookId, anchor, position(r), color, r.string("text") ?: "", strokes, r.long("created_at") ?: 0,
            r.long("updated_at") ?: 0,
        )
    }.sortedWith(annotationOrder { Triple(it.position, it.createdAt, it.id) })

/** Live sheets (not deleted), in (position, createdAt, pageId) order. */
fun Library.sheets(bookId: String): List<Sheet> =
    db.query("SELECT * FROM sheets WHERE book_id = ? AND deleted_at IS NULL", bookId).map { r ->
        Sheet(
            r.string("page_id") ?: "", bookId, parseOrNull(r.string("ref_json")), r.string("ref_label") ?: "", position(r),
            r.long("created_at") ?: 0, r.double("calco_dx") ?: 0.0, r.double("calco_dy") ?: 0.0,
        )
    }.sortedWith(annotationOrder { Triple(it.position, it.createdAt, it.pageId) })
