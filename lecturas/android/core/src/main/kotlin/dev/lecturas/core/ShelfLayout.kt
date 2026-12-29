package dev.lecturas.core

import dev.libreta.core.JsonValue

/**
 * The «Estante» view (docs/SPEC.md «Library UI» Estante): generated spines and the arrangement of a shelf section in
 * rows. A port of Sources/LecturasCore/Covers/ShelfLayout.swift with the same numbers (whole dp), pinned by
 * `conformance/pure/shelf.json`.
 */
object ShelfLayout {
    /** What the layout needs to know about a book. */
    data class Book(val id: String, val title: String, val pageCount: Int, val coverColor: String)

    enum class Placement(val raw: String) {
        /** Upright, spine out. */
        STANDING("standing"),

        /** The last upright book of a row, drawn rotated [LEAN_DEGREES] clockwise around its bottom-left corner. */
        LEANING("leaning"),

        /** Lying flat in a pile, spine out (its title reads horizontally). */
        STACKED("stacked"),

        /** Cover out, at the right end of the row. */
        FACE_OUT("faceOut"),
    }

    /** Sizes of a shelf: regular (tablets, wide windows) or compact (phones and narrow windows). */
    data class Metrics(val scale: Double, val faceWidth: Double) {
        /** Space between the row's edges and its first and last book. */
        val padding: Double get() = whole(16 * scale)

        /** Height of a cover shown face out. */
        val faceHeight: Double get() = whole(faceWidth * 1.5)

        /** Height of the tallest thing a row holds (a face-out cover or the tallest spine). */
        val rowHeight: Double get() = maxOf(faceHeight, whole(184 * scale))

        companion object {
            val REGULAR = Metrics(1.0, 122.0)
            val COMPACT = Metrics(0.86, 104.0)

            /** The metrics for a shelf `width` dp wide: compact below 600. */
            fun forWidth(width: Double): Metrics = if (width >= 600) REGULAR else COMPACT
        }
    }

    /** A generated spine. `band`: 0 none, 1 a light band at both ends, 2 a dark band at the top. */
    data class Spine(
        val thickness: Double, val height: Double, val band: Int, val background: String, val ink: String, val showsAuthor: Boolean,
    ) {
        val json: JsonValue
            get() = obj(
                "thickness" to JsonValue.Num(thickness), "height" to JsonValue.Num(height), "band" to JsonValue.Num(band.toDouble()),
                "background" to JsonValue.Str(background), "ink" to JsonValue.Str(ink), "author" to JsonValue.Bool(showsAuthor),
            )
    }

    /**
     * One book placed on a row: `x` from the row's left edge, `y` from the board up to the item's bottom edge (0 except
     * in a pile), `width` × `height` the box as drawn.
     */
    data class Item(
        val bookId: String, val placement: Placement, val x: Double, val y: Double, val width: Double, val height: Double,
        val band: Int, val background: String, val ink: String, val showsAuthor: Boolean,
    ) {
        val json: JsonValue
            get() = obj(
                "book" to JsonValue.Str(bookId), "placement" to JsonValue.Str(placement.raw), "x" to JsonValue.Num(x),
                "y" to JsonValue.Num(y), "width" to JsonValue.Num(width), "height" to JsonValue.Num(height),
                "band" to JsonValue.Num(band.toDouble()), "background" to JsonValue.Str(background), "ink" to JsonValue.Str(ink),
                "author" to JsonValue.Bool(showsAuthor),
            )
    }

    /** Left to right: the upright books, then the pile (bottom to top), then the face-out covers. */
    data class Row(val items: List<Item>) {
        val json: JsonValue get() = JsonValue.Arr(items.map { it.json })
    }

    const val LEAN_DEGREES = 7.0
    private const val GAP = 2.0
    private const val FACE_GAP = 12.0
    private const val PILE_SIZE = 3
    private const val FALLBACK_COLOR = "#7A6C5D"
    private const val DARK_INK = "#2A2418"
    private const val LIGHT_INK = "#FFFFFF"

    /** Rounds half up (the values here are never negative), as the Swift core does. */
    internal fun whole(v: Double): Double = Math.floor(v + 0.5)

    private fun hash(title: String): Long = CoverPalette.fnv1a(TextKey.coverTitleKey(title))

    /** `#RRGGBB` in upper case, or the fallback (Topo) when `hex` is not a color. */
    fun background(hex: String): String {
        val s = hex.removePrefix("#")
        if (s.length != 6 || !s.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return FALLBACK_COLOR
        return "#" + s.uppercase()
    }

    /** The text color over `background`: dark on light colors (integer luma ≥ 150 of 255), else white. */
    fun ink(background: String): String {
        val v = background.removePrefix("#").toLongOrNull(16) ?: 0L
        val luma = (299 * ((v shr 16) and 0xFF) + 587 * ((v shr 8) and 0xFF) + 114 * (v and 0xFF)) / 1000
        return if (luma >= 150) DARK_INK else LIGHT_INK
    }

    /** The spine of a book: thickness by page count, height and band from the hash of the title. */
    fun spine(title: String, pageCount: Int, coverColor: String, scale: Double = 1.0): Spine {
        val h = hash(title)
        val thickness = whole(minOf(60.0, maxOf(22.0, 16 + 0.045 * maxOf(0, pageCount).toDouble())) * scale)
        val bg = background(coverColor)
        return Spine(
            thickness, whole((160 + 12 * ((h shr 8) % 3).toDouble()) * scale), ((h shr 12) % 3).toInt(), bg, ink(bg),
            thickness >= whole(30 * scale),
        )
    }

    internal fun facesPerRow(inner: Double, metrics: Metrics, featured: Boolean): Int {
        val base = if (inner >= 900) 3 else if (inner >= 520) 2 else if (inner >= 300) 1 else 0
        if (!featured) return base
        val more = (base + 1) * metrics.faceWidth + base * FACE_GAP
        return if (more <= inner * 0.66) base + 1 else base
    }

    /**
     * Arranges `books` (in the order the library sorted them) in rows `width` dp wide: face-out covers first, a pile of
     * three on wide rows with nine or more books left when the hash of the next title is even, then the upright spines
     * that fit; the last upright book leans when the row has four or more. Every book is placed exactly once.
     */
    fun rows(books: List<Book>, width: Double, metrics: Metrics, featured: Boolean = false): List<Row> {
        val s = metrics.scale
        val pad = metrics.padding
        val inner = maxOf(width - 2 * pad, 0.0)
        val perRow = facesPerRow(inner, metrics, featured)
        val faceHeight = metrics.faceHeight
        val pileWidth = whole(176 * s)
        val leanReserve = whole(26 * s)
        val rows = ArrayList<Row>()
        var next = 0
        while (next < books.size) {
            val faces = books.subList(next, minOf(books.size, next + perRow))
            next += faces.size
            var pile: List<Book> = emptyList()
            if (inner >= 700 && books.size - next >= PILE_SIZE + 6 && hash(books[next].title) % 2 == 0L) {
                pile = books.subList(next, next + PILE_SIZE)
                next += PILE_SIZE
            }
            val facesWidth = if (faces.isEmpty()) 0.0 else faces.size * metrics.faceWidth + (faces.size - 1) * FACE_GAP
            var budget = inner - leanReserve
            if (faces.isNotEmpty()) budget -= facesWidth + 18
            if (pile.isNotEmpty()) budget -= pileWidth + 6 + 16

            val items = ArrayList<Item>()
            var x = pad
            var used = 0.0
            var standing = 0
            while (next < books.size) {
                val b = books[next]
                val sp = spine(b.title, b.pageCount, b.coverColor, s)
                val need = sp.thickness + if (standing > 0) GAP else 0.0
                // A row always holds at least one book, however narrow.
                val forced = standing == 0 && faces.isEmpty() && pile.isEmpty()
                if (used + need > budget && !forced) break
                if (standing > 0) x += GAP
                items += Item(b.id, Placement.STANDING, x, 0.0, sp.thickness, sp.height, sp.band, sp.background, sp.ink, sp.showsAuthor)
                x += sp.thickness
                used += need
                standing += 1
                next += 1
            }
            if (standing >= 4) {
                items[items.size - 1] = items.last().copy(placement = Placement.LEANING)
                x += leanReserve
            }
            if (pile.isNotEmpty()) {
                val left = x + if (standing > 0) 16 else 0
                var y = 0.0
                pile.forEachIndexed { j, b ->
                    val sp = spine(b.title, b.pageCount, b.coverColor, s)
                    val h = whole(minOf(34.0, maxOf(22.0, 14 + 0.022 * maxOf(0, b.pageCount).toDouble())) * s)
                    items += Item(
                        b.id, Placement.STACKED, left + 6 * (j % 2), y, whole((176 - 14 * j.toDouble()) * s), h, sp.band,
                        sp.background, sp.ink, false,
                    )
                    y += h
                }
            }
            var fx = pad + inner - facesWidth
            for (b in faces) {
                val bg = background(b.coverColor)
                items += Item(b.id, Placement.FACE_OUT, fx, 0.0, metrics.faceWidth, faceHeight, 0, bg, ink(bg), true)
                fx += metrics.faceWidth + FACE_GAP
            }
            rows += Row(items)
        }
        return rows
    }
}
