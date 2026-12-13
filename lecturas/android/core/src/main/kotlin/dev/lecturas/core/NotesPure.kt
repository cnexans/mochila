package dev.lecturas.core

import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverSpec
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.Titles
import java.security.MessageDigest

// The arithmetic of the notes half (pinned by conformance/notes/pure.json): Notes/StickyLayout.swift, the pure parts of
// Notes/NotesNotebook.swift (SheetReference, notebook id, title, cover, sheet size), Notes/LibretaPackage.swift
// (reference text and corner) and Notes/AnnotatedPDF.swift (page space, PDF dates).

/** A point in displayed page space. */
data class PagePoint(val x: Double, val y: Double)

/** Placement of sticky-note icons and the ink canvas (docs/SPEC.md «Data model» Sticky notes, D31). */
object StickyLayout {
    const val ICON_SIZE = 22.0
    const val ICON_RADIUS = 4.0
    const val EDGE_ZONE = 40.0
    const val MARGIN_INSET = 16.0
    const val STACK_STEP = 26.0
    const val CANVAS_WIDTH = 226.0
    const val CANVAS_MIN_HEIGHT = 170.0
    const val CANVAS_GROWTH = 120.0
    const val CANVAS_GROW_MARGIN = 24.0
    const val CANVAS_MAX_HEIGHT = 1010.0

    private fun JsonValue.field(k: String) = objectValue?.get(k)

    /**
     * The centre of a PDF note's icon in displayed page space (null for non-PDF anchors): on the point when `pinned`
     * or within 40 pt of the left or right edge; otherwise at the same y with its outer edge 16 pt inside the nearest
     * side edge. Clamped so the icon stays on the page.
     */
    fun iconCenter(anchor: JsonValue, pageWidth: Double, pageHeight: Double): PagePoint? {
        if (anchor.field("kind")?.stringValue != "pdf") return null
        val x = anchor.field("x")?.doubleValue ?: return null
        val y = anchor.field("y")?.doubleValue ?: return null
        val w = pageWidth
        val pinned = anchor.field("pinned")?.boolValue ?: false
        var cx = x
        if (!pinned && x > EDGE_ZONE && x < w - EDGE_ZONE) {
            cx = if (x <= w / 2) MARGIN_INSET + ICON_SIZE / 2 else w - MARGIN_INSET - ICON_SIZE / 2
        }
        return PagePoint(clamp(cx, w), clamp(y, pageHeight))
    }

    internal fun marginSide(anchor: JsonValue, w: Double): Int? {
        val x = anchor.field("x")?.doubleValue ?: return null
        if (anchor.field("pinned")?.boolValue == true || x <= EDGE_ZONE || x >= w - EDGE_ZONE) return null
        return if (x <= w / 2) 0 else 1
    }

    internal fun clamp(v: Double, extent: Double): Double {
        val half = ICON_SIZE / 2
        if (extent <= ICON_SIZE) return extent / 2
        return round2(minOf(maxOf(v, half), extent - half))
    }

    /**
     * The icon centres of a page's notes (D31): margin icons on the same side are sorted by y (then created, then id)
     * and each placed at max(its y, previous y + 26), clamped to the page; pinned and edge icons are not moved.
     */
    fun iconCenters(notes: List<StickyNote>, pageWidth: Double, pageHeight: Double): Map<String, PagePoint> {
        val out = LinkedHashMap<String, PagePoint>()
        val sides = sortedMapOf<Int, MutableList<Pair<StickyNote, PagePoint>>>()
        for (n in notes) {
            val c = iconCenter(n.anchor, pageWidth, pageHeight) ?: continue
            val side = marginSide(n.anchor, pageWidth)
            if (side != null) sides.getOrPut(side) { ArrayList() }.add(n to c) else out[n.id] = c
        }
        for ((_, list) in sides) {
            val sorted = list.sortedWith { a, b ->
                when {
                    a.second.y != b.second.y -> a.second.y.compareTo(b.second.y)
                    a.first.createdAt != b.first.createdAt -> a.first.createdAt.compareTo(b.first.createdAt)
                    else -> a.first.id.compareTo(b.first.id)
                }
            }
            var previous: Double? = null
            for ((n, c) in sorted) {
                val y = clamp(previous?.let { maxOf(c.y, it + STACK_STEP) } ?: c.y, pageHeight)
                out[n.id] = PagePoint(c.x, y)
                previous = y
            }
        }
        return out
    }

    /** The ink canvas height for strokes reaching `maxY`: max(170, 170 + 120 × ⌈(maxY + 24 − 170) ÷ 120⌉), at most 1010. */
    fun canvasHeight(maxY: Double?): Double {
        if (maxY == null || !maxY.isFinite()) return CANVAS_MIN_HEIGHT
        val steps = Math.ceil((maxY + CANVAS_GROW_MARGIN - CANVAS_MIN_HEIGHT) / CANVAS_GROWTH)
        return minOf(CANVAS_MAX_HEIGHT, maxOf(CANVAS_MIN_HEIGHT, CANVAS_MIN_HEIGHT + CANVAS_GROWTH * steps))
    }

    /** The accessibility label: «Nota adhesiva: <first words>» / «Nota adhesiva manuscrita». */
    fun accessibilityLabel(note: StickyNote): String {
        val t = TextKey.collapse(note.text)
        if (t.isEmpty()) return if (note.strokes.isEmpty()) "Nota adhesiva" else "Nota adhesiva manuscrita"
        return "Nota adhesiva: " + ReaderFormat.ellipsize(t, 40)
    }
}

/** The reference shown on a sheet and stored in `sheets.ref_json` / `ref_label` (D20). */
data class SheetReference(val json: JsonValue, val label: String, val position: Double) {
    /** The PDF page of a reference, null otherwise. */
    val pdfPage: Int? get() = if (json.objectValue?.get("kind")?.stringValue == "pdf") json.objectValue?.get("page")?.intValue else null

    companion object {
        /** A PDF page (1-based): label through the book's page labels (D20). */
        fun pdf(page: Int, pageLabels: JsonValue?) =
            SheetReference(obj("kind" to JsonValue.Str("pdf"), "page" to num(page)), ReaderFormat.pageLabel(page, pageLabels), page.toDouble())

        /** An EPUB chapter: the label is the chapter label's full form; `progression` (0…1) orders the sheet. */
        fun epub(spine: Int, chapter: String, progression: Double = 0.0): SheetReference {
            val label = ReaderFormat.chapterLabel(chapter).first
            return SheetReference(
                obj("kind" to JsonValue.Str("epub"), "spine" to num(spine), "chapter" to JsonValue.Str(label)), label,
                minOf(1.0, maxOf(0.0, progression)) * 1_000_000,
            )
        }
    }
}

/** The pure parts of the book's notes notebook (Notes/NotesNotebook.swift). */
object NotesNotebook {
    const val MIN_SIDE = 200.0
    const val MAX_SIDE = 2000.0
    /** EPUB sheets: A5 portrait. */
    val epubSize = SheetSize(419.53, 595.28)
    /** Calco offsets snap to 0 within this distance (D36). */
    const val CALCO_SNAP = 8.0

    data class SheetSize(val width: Double, val height: Double)

    /**
     * The notebook id of a book: the first 10 bytes of sha256("lecturas-notebook:" + book sha256) as 80 bits, most
     * significant first, 5 bits per character into LibretaCore's 32-letter alphabet (D47).
     */
    fun notebookId(bookSha256: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest("lecturas-notebook:$bookSha256".toByteArray(Charsets.UTF_8))
        val alphabet = IdGenerator.ALPHABET
        var bits = 0
        var value = 0L
        val out = StringBuilder()
        for (byte in digest) {
            value = ((value shl 8) or (byte.toLong() and 0xFF)) and 0xFFFF_FFFFL
            bits += 8
            while (bits >= 5 && out.length < 16) {
                out.append(alphabet[((value shr (bits - 5)) and 31).toInt()])
                bits -= 5
            }
            if (out.length == 16) break
        }
        return out.toString()
    }

    /** «Notas — <Título>» (Libreta's title rules: whitespace collapsed, ≤ 200 scalars). */
    fun title(bookTitle: String): String = Titles.sanitize("Notas — $bookTitle") ?: "Notas"

    /** The classic cover for the book's palette color (docs/SPEC.md «Libreta integration» Package). */
    fun cover(bookTitle: String, colorId: String?): CoverSpec {
        val design = when (CoverPalette.color(bookTitle, colorId).id) {
            "verde", "oliva" -> CoverDesign.CLASSIC_GREEN
            "azul", "marino" -> CoverDesign.CLASSIC_BLUE
            "terracota", "granate" -> CoverDesign.CLASSIC_RED
            "ocre" -> CoverDesign.CLASSIC_MUSTARD
            "ciruela" -> CoverDesign.CLASSIC_PINK
            else -> CoverDesign.CLASSIC_GRAY
        }
        return CoverSpec(design)
    }

    /**
     * A PDF page size made a sheet size (D35): scaled uniformly so both sides fit 200…2000 pt when possible (then each
     * side clamped), rounded to 0.01. Returns the size and the scale factor (1 when unchanged).
     */
    fun sheetSize(pageWidth: Double, pageHeight: Double): Pair<SheetSize, Double> {
        val w = pageWidth
        val h = pageHeight
        if (!(w > 0 && h > 0 && w.isFinite() && h.isFinite())) return epubSize to 1.0
        var f = 1.0
        if (maxOf(w, h) > MAX_SIDE) f = MAX_SIDE / maxOf(w, h)
        else if (minOf(w, h) < MIN_SIDE) f = minOf(MIN_SIDE / minOf(w, h), MAX_SIDE / maxOf(w, h))
        fun side(v: Double) = roundHalfAway(minOf(maxOf(v * f, MIN_SIDE), MAX_SIDE) * 100) / 100
        return SheetSize(side(w), side(h)) to f
    }
}

/** The pure parts of `.libreta` packages (Notes/LibretaPackage.swift). */
object LibretaPackage {
    /** The reference element (D41): 300 × 16 pt, size 9, `#6B6863FF`. */
    const val REFERENCE_WIDTH = 300.0
    const val REFERENCE_HEIGHT = 16.0
    const val REFERENCE_COLOR = "#6B6863FF"
    const val REFERENCE_FONT_SIZE = 9.0
    const val BAND_HEIGHT = 18.0

    data class Rect(val x: Double, val y: Double, val w: Double, val h: Double)

    /** «<Título> · p. 47», «<Título> · Cap. 7 · …», or the title alone. */
    /** Widest reference line (pt at size 9, Inter Medium): 92 % of the 300 pt box (Swift `referenceMaxWidth`). */
    const val REFERENCE_MAX_WIDTH = 276.0

    /** The reference on one line: the title cut at a cover cluster with «…», « · label» kept whole (Swift `referenceText`). */
    fun referenceText(bookTitle: String, label: String): String {
        val t = TextKey.collapse(bookTitle)
        val suffix = if (label.isEmpty()) "" else " · $label"
        fun width(s: String) = CoverLayout.width(CoverClusters.split(s), CoverLayout.authorFont, REFERENCE_FONT_SIZE)
        if (width(t + suffix) <= REFERENCE_MAX_WIDTH) return t + suffix
        fun cut(text: String, tail: String): String? {
            val clusters = CoverClusters.split(text).toMutableList()
            while (clusters.isNotEmpty()) {
                clusters.removeAt(clusters.size - 1)
                while (clusters.lastOrNull() == " ") clusters.removeAt(clusters.size - 1)
                val candidate = clusters.joinToString("") + "…" + tail
                if (width(candidate) <= REFERENCE_MAX_WIDTH) return candidate
            }
            return null
        }
        return cut(t, suffix) ?: cut(t + suffix, "") ?: "…"
    }

    /** The first corner (top-left, bottom-left, top-right, bottom-right) free of elements; none free → top-left (D41). */
    fun referenceOrigin(pageWidth: Double, pageHeight: Double, elementBounds: List<Rect>): PagePoint {
        val corners = listOf(PagePoint(12.0, 6.0), PagePoint(12.0, pageHeight - 22), PagePoint(pageWidth - 312, 6.0), PagePoint(pageWidth - 312, pageHeight - 22))
        for (c in corners) {
            val r = Rect(c.x, c.y, REFERENCE_WIDTH, REFERENCE_HEIGHT)
            if (elementBounds.none { intersects(it, r) }) return c
        }
        return corners[0]
    }

    internal fun intersects(a: Rect, b: Rect): Boolean = a.x <= b.x + b.w && b.x <= a.x + a.w && a.y <= b.y + b.h && b.y <= a.y + a.h

    /** A deterministic Libreta id: the first 10 bytes of sha256(`seed`) in LibretaCore's alphabet (as D47). */
    internal fun derivedId(seed: String): String = NotesNotebook.notebookId("derived:$seed")
}
