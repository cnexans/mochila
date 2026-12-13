package dev.libreta.core

// A4, A5 and A6 of «Core additions for Lecturas» (docs/SPEC.md): the outline, the links of a page and the page labels
// of a PDF, read from the document's own dictionaries (not PdfRenderer), so every platform gets the same entries. Same
// rules as Swift's PDFNavigation.swift. Bounded and never throwing: what cannot be read is left out.

/**
 * A destination inside the document: a page (0-based) and, when the destination says it, the point to show at the
 * top-left (displayed page space: points, origin top-left, y down, `/Rotate` applied; rounded to 0.01).
 */
data class PdfDestination(val pageIndex: Int, val point: List<Double>?)

/** One outline entry (A4). */
data class PdfOutlineEntry(
    val title: String,
    /** Null when the entry has no destination that resolves to a page of this document. */
    val pageIndex: Int?,
    val point: List<Double>?,
    /** 1 = top level. */
    val level: Int,
    val children: List<PdfOutlineEntry>,
) {
    /** `{"title", "page": index|null, "point": [x,y]|null, "level", "children": […]}` (conformance form). */
    val json: JsonValue
        get() = jsonObj(
            "title" to title.json, "page" to (pageIndex?.json ?: JsonValue.Null),
            "point" to (point?.let { p -> JsonValue.Arr(p.map { it.json }) } ?: JsonValue.Null), "level" to level.json,
            "children" to JsonValue.Arr(children.map { it.json }),
        )
}

/**
 * Resolves destinations: explicit arrays, named destinations (`/Names /Dests` name tree, catalog `/Dests`), `/D` of GoTo
 * actions. Bounded: name trees ≤ 16 levels and 100 000 names, a chain of names stops after 4 hops.
 */
internal class PdfDestinationResolver(private val file: PdfFile) {
    private val doc = file.doc

    /** Page dictionary → 0-based index. */
    private val pageIndexes: java.util.IdentityHashMap<PdfObj.Dict, Int> by lazy {
        val d = java.util.IdentityHashMap<PdfObj.Dict, Int>()
        for ((i, p) in file.pages.withIndex()) if (i < file.pageCount && !d.containsKey(p)) d[p] = i
        d
    }

    /** The name tree `/Names /Dests`: key bytes (as Latin-1) → value object. */
    private val nameTree: Map<String, PdfObj> by lazy {
        val out = HashMap<String, PdfObj>()
        val dests = doc.catalog()?.let { doc.resolve(it["Names"]) as? PdfObj.Dict }?.let { doc.resolve(it["Dests"]) as? PdfObj.Dict }
            ?: return@lazy out
        val visited = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Dict, Boolean>())
        fun walk(node: PdfObj.Dict, depth: Int) {
            if (depth > MAX_TREE_DEPTH || out.size >= MAX_NAMES || !visited.add(node)) return
            (doc.resolve(node["Names"]) as? PdfObj.Arr)?.items?.let { pairs ->
                var i = 0
                while (i + 1 < pairs.size && out.size < MAX_NAMES) {
                    val key = doc.resolve(pairs[i]) as? PdfObj.Str
                    val value = doc.resolve(pairs[i + 1])
                    if (key != null && value != null) out.putIfAbsent(latin1(key.bytes), value)
                    i += 2
                }
            }
            (doc.resolve(node["Kids"]) as? PdfObj.Arr)?.items?.forEach { k -> (doc.resolve(k) as? PdfObj.Dict)?.let { walk(it, depth + 1) } }
        }
        walk(dests, 1)
        out
    }

    /** The catalog's `/Dests` dictionary (PDF 1.1 named destinations). */
    private val destsDictionary: PdfObj.Dict? by lazy { doc.catalog()?.let { doc.resolve(it["Dests"]) as? PdfObj.Dict } }

    private fun latin1(b: ByteArray) = String(b, Charsets.ISO_8859_1)

    private fun named(key: String): PdfObj? = destsDictionary?.let { doc.resolve(it[key]) }

    /** Resolves a destination object (array, dictionary with `/D`, name or string). */
    fun resolve(obj: PdfObj?, hops: Int = 0): PdfDestination? {
        if (hops > 4) return null
        return when (val o = doc.resolve(obj)) {
            is PdfObj.Arr -> explicit(o)
            is PdfObj.Dict -> o["D"]?.let { resolve(it, hops + 1) }
            is PdfObj.Name -> (named(o.name) ?: nameTree[o.name])?.let { resolve(it, hops + 1) }
            is PdfObj.Str -> {
                val key = latin1(o.bytes)
                val utf8Key = latin1(String(o.bytes, Charsets.UTF_8).toByteArray(Charsets.UTF_8))
                (nameTree[key] ?: named(utf8Key))?.let { resolve(it, hops + 1) }
            }
            else -> null
        }
    }

    /**
     * `[page /XYZ left top zoom]`, `/FitH top`, `/FitBH top`, `/FitR left bottom right top`, `/FitV left`, `/FitBV left`,
     * `/Fit`, `/FitB`. The page is a page dictionary or an integer taken as a 0-based index. The point is
     * `(left ?? crop-box left, top ?? crop-box top)` in displayed page space, present when left or top is given.
     */
    private fun explicit(array: PdfObj.Arr): PdfDestination? {
        val items = array.items
        if (items.isEmpty()) return null
        val first = doc.resolve(items[0])
        val index: Int = when {
            first is PdfObj.Dict -> pageIndexes[first]
            first is PdfObj.Num && !first.real && first.value >= 0 && first.value < file.pageCount -> first.value.toInt()
            else -> null
        } ?: return null
        if (index >= file.pages.size) return null
        val page = file.pages[index]
        val type = (items.getOrNull(1)?.let { doc.resolve(it) } as? PdfObj.Name)?.name ?: ""
        fun num(i: Int): Double? = (items.getOrNull(i)?.let { doc.resolve(it) } as? PdfObj.Num)?.value?.takeIf { it.isFinite() }
        var left: Double? = null
        var top: Double? = null
        when (type) {
            "XYZ" -> { left = num(2); top = num(3) }
            "FitH", "FitBH" -> top = num(2)
            "FitV", "FitBV" -> left = num(2)
            "FitR" -> { left = num(2); top = num(5) }
        }
        var point: List<Double>? = null
        if (left != null || top != null) {
            val box = PdfImporter.cropBox(doc, page)
            val p = PdfTextExtractor.displayTransform(doc, page).apply(Point(left ?: box[0], top ?: box[3]))
            val x = PdfTextExtractor.quadNumber(p.x)
            val y = PdfTextExtractor.quadNumber(p.y)
            if (x != null && y != null) point = listOf(x, y)
        }
        return PdfDestination(index, point)
    }

    /** The destination of an outline item or a link: `/Dest`, else `/A` with `/S /GoTo` and its `/D`. */
    fun destination(dict: PdfObj.Dict): PdfDestination? {
        dict["Dest"]?.let { d -> if (doc.resolve(d) != null) return resolve(d) }
        val action = doc.resolve(dict["A"]) as? PdfObj.Dict ?: return null
        if ((doc.resolve(action["S"]) as? PdfObj.Name)?.name == "GoTo") action["D"]?.let { return resolve(it) }
        return null
    }

    companion object {
        const val MAX_NAMES = 100_000
        const val MAX_TREE_DEPTH = 16
    }
}

/** A text string cleaned like page text and cut to `max` Unicode scalars (Swift `PDFNavigationUtil.text`). */
internal fun pdfNavigationText(doc: PdfDocument, dict: PdfObj.Dict, key: String, max: Int): String? {
    val s = doc.resolve(dict[key]) as? PdfObj.Str ?: return null
    val cleaned = PdfTextExtractor.clean(PdfText.textString(s.bytes))
    if (cleaned.codePointCount(0, cleaned.length) <= max) return cleaned
    return cleaned.substring(0, cleaned.offsetByCodePoints(0, max))
}

/** The document outline (A4). */
object PdfOutline {
    const val MAX_ENTRIES = 10_000
    const val MAX_DEPTH = 16
    const val MAX_TITLE_SCALARS = 500

    /**
     * The outline from the catalog's `/Outlines` (`/First`, `/Next`, `/Title`, `/Dest` or a GoTo `/A`): at most 10 000
     * entries in document order, 16 levels (deeper items dropped), a node seen before ends its chain. Titles cleaned like
     * page text, ≤ 500 scalars.
     */
    fun read(file: PdfFile): List<PdfOutlineEntry> = runCatching { readUnchecked(file) }.getOrDefault(emptyList())

    private fun readUnchecked(file: PdfFile): List<PdfOutlineEntry> {
        val doc = file.doc
        val root = doc.catalog()?.let { doc.resolve(it["Outlines"]) as? PdfObj.Dict } ?: return emptyList()
        val resolver = PdfDestinationResolver(file)
        val visited = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Dict, Boolean>())
        visited.add(root)
        var count = 0
        fun children(parent: PdfObj.Dict, level: Int): List<PdfOutlineEntry> {
            if (level > MAX_DEPTH) return emptyList()
            val out = ArrayList<PdfOutlineEntry>()
            var item = doc.resolve(parent["First"]) as? PdfObj.Dict
            while (item != null && count < MAX_ENTRIES && visited.add(item)) {
                val node: PdfObj.Dict = item
                count++
                val dest = resolver.destination(node)
                val title = pdfNavigationText(doc, node, "Title", MAX_TITLE_SCALARS) ?: ""
                val kids = children(node, level + 1)
                out.add(PdfOutlineEntry(title, dest?.pageIndex, dest?.point, level, kids))
                item = doc.resolve(node["Next"]) as? PdfObj.Dict
            }
            return out
        }
        return children(root, 1)
    }

    /** Top-level entries (Lecturas' `books.toc_count`). */
    fun topLevelCount(file: PdfFile): Int = read(file).size
}

/** A link annotation of a page (A5). */
data class PdfLink(
    /** `[x, y, w, h]` in displayed page space (the bounding box of `/Rect`'s corners), rounded to 0.01. */
    val rect: List<Double>,
    val target: Target,
) {
    sealed class Target {
        data class Page(val destination: PdfDestination) : Target()
        data class Uri(val uri: String) : Target()
        object Unsupported : Target()
    }

    /** `{"rect", "target": {"page", "point"} | {"uri"} | {"unsupported": true}}`. */
    val json: JsonValue
        get() {
            val t = when (target) {
                is Target.Page -> jsonObj(
                    "page" to target.destination.pageIndex.json,
                    "point" to (target.destination.point?.let { p -> JsonValue.Arr(p.map { it.json }) } ?: JsonValue.Null),
                )
                is Target.Uri -> jsonObj("uri" to target.uri.json)
                Target.Unsupported -> jsonObj("unsupported" to true.json)
            }
            return jsonObj("rect" to JsonValue.Arr(rect.map { it.json }), "target" to t)
        }
}

object PdfLinks {
    const val MAX_LINKS_PER_PAGE = 1_000
    const val MAX_URI_LENGTH = 2_048

    /**
     * The `/Link` annotations of page `pageIndex` (0-based) in `/Annots` order (at most 1 000): `/Dest` or `/A` GoTo →
     * page; `/A` URI → uri (≤ 2 048 characters, else unsupported); `/A` Named NextPage, PrevPage, FirstPage, LastPage →
     * page (inside the document); anything else, or a destination that does not resolve → unsupported. Annotations
     * without a usable `/Rect` are skipped.
     */
    fun read(file: PdfFile, pageIndex: Int): List<PdfLink> =
        runCatching { readUnchecked(file, pageIndex, PdfDestinationResolver(file)) }.getOrDefault(emptyList())

    private fun readUnchecked(file: PdfFile, pageIndex: Int, resolver: PdfDestinationResolver): List<PdfLink> {
        if (pageIndex < 0 || pageIndex >= file.pageCount || pageIndex >= file.pages.size) return emptyList()
        val doc = file.doc
        val page = file.pages[pageIndex]
        val annots = doc.resolve(page["Annots"]) as? PdfObj.Arr ?: return emptyList()
        val display = PdfTextExtractor.displayTransform(doc, page)
        val out = ArrayList<PdfLink>()
        for (item in annots.items) {
            if (out.size >= MAX_LINKS_PER_PAGE) break
            val a = doc.resolve(item) as? PdfObj.Dict ?: continue
            if ((doc.resolve(a["Subtype"]) as? PdfObj.Name)?.name != "Link") continue
            val r = doc.resolve(a["Rect"]) as? PdfObj.Arr ?: continue
            if (r.items.size != 4) continue
            val v = r.items.mapNotNull { (doc.resolve(it) as? PdfObj.Num)?.value?.takeIf { x -> x.isFinite() } }
            if (v.size != 4) continue
            val corners = listOf(Point(v[0], v[1]), Point(v[2], v[1]), Point(v[2], v[3]), Point(v[0], v[3])).map { display.apply(it) }
            val x0 = corners.minOf { it.x }
            val x1 = corners.maxOf { it.x }
            val y0 = corners.minOf { it.y }
            val y1 = corners.maxOf { it.y }
            val rx = PdfTextExtractor.quadNumber(x0) ?: continue
            val ry = PdfTextExtractor.quadNumber(y0) ?: continue
            val rw = PdfTextExtractor.quadNumber(x1 - x0) ?: continue
            val rh = PdfTextExtractor.quadNumber(y1 - y0) ?: continue
            out.add(PdfLink(listOf(rx, ry, rw, rh), target(doc, a, pageIndex, file.pageCount, resolver)))
        }
        return out
    }

    private fun target(doc: PdfDocument, a: PdfObj.Dict, pageIndex: Int, count: Int, resolver: PdfDestinationResolver): PdfLink.Target {
        val dest = a["Dest"]
        if (dest != null && doc.resolve(dest) != null) {
            return resolver.resolve(dest)?.let { PdfLink.Target.Page(it) } ?: PdfLink.Target.Unsupported
        }
        val action = doc.resolve(a["A"]) as? PdfObj.Dict ?: return PdfLink.Target.Unsupported
        return when ((doc.resolve(action["S"]) as? PdfObj.Name)?.name) {
            "GoTo" -> {
                val d = action["D"]?.takeIf { doc.resolve(it) != null } ?: return PdfLink.Target.Unsupported
                resolver.resolve(d)?.let { PdfLink.Target.Page(it) } ?: PdfLink.Target.Unsupported
            }
            "URI" -> {
                val s = doc.resolve(action["URI"]) as? PdfObj.Str ?: return PdfLink.Target.Unsupported
                val uri = String(s.bytes, Charsets.UTF_8)
                val tooLong = uri.length > MAX_URI_LENGTH && Unicode.graphemes(uri).size > MAX_URI_LENGTH
                if (uri.isEmpty() || tooLong) PdfLink.Target.Unsupported else PdfLink.Target.Uri(uri)
            }
            "Named" -> {
                val t = when ((doc.resolve(action["N"]) as? PdfObj.Name)?.name) {
                    "NextPage" -> pageIndex + 1
                    "PrevPage" -> pageIndex - 1
                    "FirstPage" -> 0
                    "LastPage" -> count - 1
                    else -> null
                }
                if (t == null || t < 0 || t >= count) PdfLink.Target.Unsupported else PdfLink.Target.Page(PdfDestination(t, null))
            }
            else -> PdfLink.Target.Unsupported
        }
    }
}

/** One range of `/PageLabels` (A6). */
data class PdfPageLabelRange(
    /** First page (0-based) of the range. */
    val startIndex: Int,
    val style: Style,
    val prefix: String,
    /** The number of the range's first page (`/St`, ≥ 1). */
    val first: Int,
) {
    /** Decimal, upper / lower roman, upper / lower letters, prefix only. */
    enum class Style(val raw: String) {
        DECIMAL("D"), UPPER_ROMAN("R"), LOWER_ROMAN("r"), UPPER_LETTERS("A"), LOWER_LETTERS("a"), NONE("none");

        companion object {
            fun of(raw: String): Style? = entries.firstOrNull { it.raw == raw }
        }
    }

    /** `{"startIndex", "style", "prefix", "first"}` (Lecturas stores an array of these, canonical). */
    val json: JsonValue
        get() = JsonValue.Obj(
            linkedMapOf(
                "startIndex" to JsonValue.Num(startIndex.toDouble()), "style" to JsonValue.Str(style.raw),
                "prefix" to JsonValue.Str(prefix), "first" to JsonValue.Num(first.toDouble()),
            ),
        )

    companion object {
        /** The range of its JSON form; null when a field is missing or out of range. */
        fun fromJson(json: JsonValue): PdfPageLabelRange? {
            val o = json.objectValue ?: return null
            val s = o["startIndex"]?.intValue?.takeIf { it >= 0 } ?: return null
            val style = o["style"]?.stringValue?.let { Style.of(it) } ?: return null
            val f = o["first"]?.intValue?.takeIf { it >= 1 } ?: return null
            return PdfPageLabelRange(s, style, o["prefix"]?.stringValue ?: "", f)
        }
    }
}

object PdfPageLabels {
    const val MAX_RANGES = 10_000
    const val MAX_DEPTH = 16
    const val MAX_PREFIX_SCALARS = 32
    /** Largest `/St` read (larger values are taken as 1). */
    const val MAX_START = 1_000_000

    /**
     * The ranges of a PDF's `/PageLabels` (the bytes are opened like an import; empty when they do not open or have
     * none). See [read].
     */
    fun read(pdf: ByteArray): List<PdfPageLabelRange> = PdfDocument.open(pdf)?.let { read(it) } ?: emptyList()

    /** The ranges of an open document (see [read]). */
    fun read(file: PdfFile): List<PdfPageLabelRange> = runCatching { read(file.doc) }.getOrDefault(emptyList())

    /**
     * The ranges of the catalog's `/PageLabels` number tree (`/Nums [index dict …]`, `/Kids`), sorted by start index (a
     * repeated start index keeps the first range read): at most 10 000 ranges, 16 levels, a node seen before is
     * skipped. `/S` D R r A a (anything else or absent: prefix only), `/P` cleaned like page text (≤ 32 scalars), `/St`
     * 1…1 000 000 (default 1). Empty when the document has none.
     */
    internal fun read(doc: PdfDocument): List<PdfPageLabelRange> {
        val catalog = doc.catalog() ?: return emptyList()
        val root = doc.resolve(catalog["PageLabels"]) as? PdfObj.Dict ?: return emptyList()
        val out = ArrayList<PdfPageLabelRange>()
        val seenStarts = HashSet<Int>()
        val visited = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Dict, Boolean>())
        fun integer(o: PdfObj?): Long? {
            val n = doc.resolve(o) as? PdfObj.Num ?: return null
            if (n.real || n.value != Math.floor(n.value) || !n.value.isFinite()) return null
            return n.value.toLong()
        }
        fun walk(node: PdfObj.Dict, depth: Int) {
            if (depth > MAX_DEPTH || out.size >= MAX_RANGES || !visited.add(node)) return
            (doc.resolve(node["Nums"]) as? PdfObj.Arr)?.items?.let { nums ->
                var i = 0
                while (i + 1 < nums.size && out.size < MAX_RANGES) {
                    val start = integer(nums[i])
                    val dict = doc.resolve(nums[i + 1]) as? PdfObj.Dict
                    if (start != null && start >= 0 && start <= Int.MAX_VALUE && dict != null && seenStarts.add(start.toInt())) {
                        val style = (doc.resolve(dict["S"]) as? PdfObj.Name)?.name?.let { PdfPageLabelRange.Style.of(it) }
                            ?.takeIf { it != PdfPageLabelRange.Style.NONE } ?: PdfPageLabelRange.Style.NONE
                        val st = integer(dict["St"])
                        val first = if (st != null && st >= 1 && st <= MAX_START) st.toInt() else 1
                        val prefix = (doc.resolve(dict["P"]) as? PdfObj.Str)?.let { text(it.bytes) } ?: ""
                        out.add(PdfPageLabelRange(start.toInt(), style, prefix, first))
                    }
                    i += 2
                }
            }
            (doc.resolve(node["Kids"]) as? PdfObj.Arr)?.items?.forEach { k ->
                (doc.resolve(k) as? PdfObj.Dict)?.let { walk(it, depth + 1) }
            }
        }
        walk(root, 1)
        return out.withIndex().sortedWith(compareBy({ it.value.startIndex }, { it.index })).map { it.value }
    }

    /** A text string cleaned like page text (`PdfTextExtractor.clean`) and cut to 32 Unicode scalars. */
    private fun text(bytes: ByteArray): String {
        val cleaned = PdfTextExtractor.clean(PdfText.textString(bytes))
        if (cleaned.codePointCount(0, cleaned.length) <= MAX_PREFIX_SCALARS) return cleaned
        return cleaned.substring(0, cleaned.offsetByCodePoints(0, MAX_PREFIX_SCALARS))
    }

    /**
     * The label of page `pageIndex` (0-based): the range with the largest start ≤ the index; number = first +
     * (index − start) in its style: decimal; roman up to 4 999 (beyond: decimal); letters A…Z, AA…ZZ, AAA… (the
     * letter repeated ⌈n ÷ 26⌉ times; beyond 32 repetitions: decimal); none: the prefix alone. null when no range
     * covers the page (or for a negative index).
     */
    fun label(ranges: List<PdfPageLabelRange>, pageIndex: Int): String? {
        if (pageIndex < 0) return null
        val r = ranges.lastOrNull { it.startIndex <= pageIndex } ?: return null
        val n = r.first + (pageIndex - r.startIndex)
        return when (r.style) {
            PdfPageLabelRange.Style.DECIMAL -> r.prefix + n.toString()
            PdfPageLabelRange.Style.UPPER_ROMAN -> r.prefix + roman(n)
            PdfPageLabelRange.Style.LOWER_ROMAN -> r.prefix + roman(n).lowercase(java.util.Locale.ROOT)
            PdfPageLabelRange.Style.UPPER_LETTERS -> r.prefix + letters(n)
            PdfPageLabelRange.Style.LOWER_LETTERS -> r.prefix + letters(n).lowercase(java.util.Locale.ROOT)
            PdfPageLabelRange.Style.NONE -> r.prefix
        }
    }

    private val romanTable = listOf(
        1000 to "M", 900 to "CM", 500 to "D", 400 to "CD", 100 to "C", 90 to "XC", 50 to "L", 40 to "XL",
        10 to "X", 9 to "IX", 5 to "V", 4 to "IV", 1 to "I",
    )

    fun roman(n: Int): String {
        if (n < 1 || n > 4_999) return n.toString()
        var v = n
        val out = StringBuilder()
        for ((value, s) in romanTable) while (v >= value) { out.append(s); v -= value }
        return out.toString()
    }

    fun letters(n: Int): String {
        if (n < 1) return n.toString()
        val times = (n - 1) / 26 + 1
        if (times > 32) return n.toString()
        return (65 + (n - 1) % 26).toChar().toString().repeat(times)
    }
}
