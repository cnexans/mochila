package dev.lecturas.core

import java.io.File

/**
 * An open EPUB for reading (Swift `EPUBBook`, docs/SPEC.md «EPUB», D25–D27): the package, sanitized spine items
 * (cached), letter counts for progression, locators, the nav/NCX table of contents with resolved targets, links, and
 * the bytes the web view's private scheme serves. The caches and the zip are locked, so the reader's web view, search
 * and indexing can share one instance. Close it.
 */
class EpubBook(val pkg: EpubPackage) : AutoCloseable {
    /** The indexed spine (L1): the linear items, or every item when none is linear. */
    val spine: List<EpubPackage.SpineItem> = pkg.linearSpine

    /** Zip paths of fonts obfuscated per `META-INF/encryption.xml` (never served, D25). */
    val obfuscated: Set<String>

    /** Written under the instance lock (with `order`); read without it by [letterCounts]. */
    private val cache = java.util.concurrent.ConcurrentHashMap<Int, SanitizedDocument>()
    private val order = ArrayList<Int>()
    @Volatile private var lettersCache: List<Int>? = null
    @Volatile private var outlineCache: List<OutlineEntry>? = null
    private val manifestPaths: Set<String> = pkg.manifest.map { it.path }.toSet()

    init {
        val obf = HashSet<String>()
        val e = pkg.zip.entryCaseInsensitive("META-INF/encryption.xml")
        val data = e?.let { runCatching { pkg.zip.read(it, 4 shl 20) }.getOrNull() }
        val doc = data?.let { runCatching { XmlReader.parse(it, "encryption.xml") }.getOrNull() }
        if (doc != null) {
            for (d in doc.descendants()) {
                if (d.localName != "EncryptedData") continue
                val uri = d.descendants().firstOrNull { it.localName == "CipherReference" }?.attribute("URI") ?: continue
                obf.add(EpubPackage.resolve(uri, ""))
            }
        }
        obfuscated = obf
    }

    constructor(file: File) : this(EpubPackage(file))

    override fun close() = pkg.close()

    /** The sanitized spine item `index` (0-based in `spine`); the placeholder when it cannot be read. */
    @Synchronized
    fun document(index: Int): SanitizedDocument {
        cache[index]?.let { d ->
            order.remove(index); order.add(index)
            return d
        }
        val d = if (index >= 0 && index < spine.size) {
            runCatching { pkg.data(spine[index].path)?.let { EpubSanitizer.sanitize(it, spine[index].path, pkg) } }.getOrNull()
        } else {
            null
        } ?: EpubSanitizer.placeholder()
        cache[index] = d
        order.add(index)
        if (order.size > CACHE_SIZE) cache.remove(order.removeAt(0))
        return d
    }

    private val lettersLock = Any()

    /**
     * Letters of each spine item (progression denominators; sanitizes every item once). Computed under a lock of its
     * own, never the instance's: the reader's web view serves the item on screen through [serve] meanwhile (Android
     * review round 2: the first page of a 14 MB EPUB waited 6 s for the whole book's counts).
     */
    fun letterCounts(): List<Int> = synchronized(lettersLock) {
        lettersCache?.let { return it }
        val out = ArrayList<Int>()
        for (i in spine.indices) {
            val c = cache[i]
            if (c != null) { out.add(EpubText.letters(c.textMap.text)); continue }
            val d = runCatching { pkg.data(spine[i].path)?.let { EpubSanitizer.sanitize(it, spine[i].path, pkg) } }.getOrNull()
            out.add(d?.let { EpubText.letters(it.textMap.text) } ?: 0)
        }
        lettersCache = out
        out
    }

    /** The letter counts when already computed (never computes them). */
    val letterCountsIfReady: List<Int>? get() = lettersCache

    /** Locks: [outline] has its own (it resolves locators, which need the letter counts); [letterCounts] its own. */
    private val outlineLock = Any()

    /** The locator of a body offset of spine item `index` (D26). */
    fun locator(index: Int, bodyOffset: Int): Locator {
        val d = document(index)
        val p = d.textMap.point(bodyOffset)
        val prog = EpubText.progression(letterCounts(), index, d.letters(bodyOffset))
        return Locator.Epub(index, p.path, p.offset, roundHalfAway(prog * 1_000_000) / 1_000_000)
    }

    /** The body offset of an EPUB locator, null when its path no longer resolves. */
    fun bodyOffset(locator: Locator): Int? {
        if (locator !is Locator.Epub || locator.spine < 0 || locator.spine >= spine.size) return null
        return document(locator.spine).textMap.offset(EpubPoint(locator.path, locator.offset))
    }

    fun spineIndex(path: String): Int? = spine.indexOfFirst { it.path == path }.takeIf { it >= 0 }

    /** Where a link goes (`href` as written in the item or nav/NCX document at `base`); null outside the spine. */
    fun resolve(href: String, base: String): Locator? {
        val (index, fragment) = target(href, base) ?: return null
        var g = 0
        if (fragment.isNotEmpty()) {
            val d = document(index)
            val p = d.ids[fragment]
            val i = p?.let { d.textMap.index[it] }
            if (i != null) g = d.textMap.entries[i].start
        }
        return locator(index, g)
    }

    /** The spine index and the (percent-decoded) fragment `href` points to; null when it is not a spine item. */
    internal fun target(href: String, base: String): Pair<Int, String>? {
        val t = Paths.trimWhitespaces(href)
        if (EpubSanitizer.scheme(t) != null || t.startsWith("//")) return null
        val hash = t.indexOf('#')
        val file = if (hash < 0) t else t.substring(0, hash)
        val path = if (file.isEmpty()) base else EpubPackage.resolve(file, Paths.deletingLastPathComponent(base))
        val fragment = if (hash < 0) "" else t.substring(hash + 1).let { Paths.removingPercentEncoding(it) ?: it }
        val index = spineIndex(path) ?: return null
        return index to fragment
    }

    // Table of contents

    /** The EPUB 3 nav or the NCX navMap, nested; bounded (10 000 entries, 16 levels). */
    fun outline(): List<OutlineEntry> = synchronized(outlineLock) { outlineUnlocked() }

    @Volatile private var itemOutlineCache: List<OutlineEntry>? = null

    /**
     * The same outline with each target only at the start of its spine item (`Locator.Epub(i, [], 0, 0.0)`), without
     * sanitizing any item: what a search hit needs to name its chapter (Swift `itemOutline`; [ChapterLookup]).
     */
    fun itemOutline(): List<OutlineEntry> = synchronized(outlineLock) {
        itemOutlineCache ?: readOutline(positions = false).also { itemOutlineCache = it }
    }

    private fun outlineUnlocked(): List<OutlineEntry> {
        outlineCache?.let { return it }
        val out = readOutline(positions = true)
        outlineCache = out
        return out
    }

    private fun outlineTarget(href: String, base: String, positions: Boolean): OutlineTarget? =
        if (positions) resolve(href, base)?.let { OutlineTarget.Epub(it) }
        else target(href, base)?.let { OutlineTarget.Epub(Locator.Epub(it.first, emptyList(), 0, 0.0)) }

    private fun readOutline(positions: Boolean): List<OutlineEntry> {
        var out: List<OutlineEntry> = emptyList()
        val count = intArrayOf(0)
        val nav = pkg.navPath
        val navDoc = nav?.let { parse(it) }
        if (nav != null && navDoc != null) {
            val navs = navDoc.descendants().filter { it.localName == "nav" }
            val toc = navs.firstOrNull { n -> n.attributes.any { it.localName == "type" && it.value.split(' ').filter { s -> s.isNotEmpty() }.contains("toc") } }
                ?: navs.firstOrNull()
            toc?.first("ol")?.let { out = navList(it, nav, 1, positions, count) }
        }
        if (out.isEmpty()) {
            val ncx = pkg.ncxPath
            val map = ncx?.let { parse(it) }?.first("navMap")
            if (ncx != null && map != null) out = ncxList(map, ncx, 1, positions, count)
        }
        return out
    }

    private fun parse(path: String): XmlElement? {
        val data = runCatching { pkg.data(path) }.getOrNull() ?: return null
        runCatching { XmlReader.parse(data, "nav") }.getOrNull()?.let { return it }
        return runCatching { XmlReader.parse(EpubSanitizer.recover(data), "nav") }.getOrNull()
    }

    private fun title(s: String): String {
        val t = TextKey.collapse(s)
        return if (t.isEmpty()) "Sin título" else ReaderFormat.ellipsize(t, 500)
    }

    private fun navList(ol: XmlElement, base: String, level: Int, positions: Boolean, count: IntArray): List<OutlineEntry> {
        val out = ArrayList<OutlineEntry>()
        for (li in ol.elements) {
            if (li.localName != "li") continue
            if (count[0] >= MAX_ENTRIES) break
            count[0]++
            val label = li.elements.firstOrNull { it.localName == "a" || it.localName == "span" }
            val href = if (label?.localName == "a") label.attribute("href") else null
            val target = href?.let { outlineTarget(it, base, positions) }
            var children = emptyList<OutlineEntry>()
            if (level < MAX_DEPTH) li.elements.firstOrNull { it.localName == "ol" }?.let { children = navList(it, base, level + 1, positions, count) }
            out.add(OutlineEntry(title(label?.textContent ?: ""), target, level, children))
        }
        return out
    }

    private fun ncxList(parent: XmlElement, base: String, level: Int, positions: Boolean, count: IntArray): List<OutlineEntry> {
        val out = ArrayList<OutlineEntry>()
        for (p in parent.elements) {
            if (p.localName != "navPoint") continue
            if (count[0] >= MAX_ENTRIES) break
            count[0]++
            val label = p.first("navLabel")?.first("text")?.textContent ?: ""
            val src = p.first("content")?.attribute("src")
            val target = src?.let { outlineTarget(it, base, positions) }
            val children = if (level < MAX_DEPTH) ncxList(p, base, level + 1, positions, count) else emptyList()
            out.add(OutlineEntry(title(label), target, level, children))
        }
        return out
    }

    /** «Este libro no trae índice»: the spine items with their first heading (or «Sección n»). */
    fun spineSections(): List<OutlineEntry> = spine.indices.map { i ->
        val h = document(i).firstHeading
        OutlineEntry(if (h.isEmpty()) "Sección ${i + 1}" else ReaderFormat.ellipsize(h, 500), OutlineTarget.Epub(locator(i, 0)), 1)
    }

    /** Bytes and media type served for a zip path by the private scheme; null (an empty 404) when not served. */
    @Synchronized
    fun serve(path: String): Pair<ByteArray, String>? {
        if (path !in manifestPaths || path in obfuscated) return null
        val item = pkg.item(path) ?: return null
        val data = runCatching { pkg.data(path) }.getOrNull() ?: return null
        return when (item.mediaType) {
            "application/xhtml+xml", "text/html" -> {
                val i = spineIndex(path)
                if (i != null) return document(i).xhtml to "application/xhtml+xml"
                val d = runCatching { EpubSanitizer.sanitize(data, path, pkg) }.getOrNull() ?: EpubSanitizer.placeholder()
                d.xhtml to "application/xhtml+xml"
            }
            "text/css" -> {
                val css = EpubSanitizer.sanitizeCSS(Utf8.decode(data, 0, data.size), Paths.deletingLastPathComponent(path), manifestPaths, false) ?: ""
                css.toByteArray(Charsets.UTF_8) to "text/css"
            }
            "image/svg+xml" -> EpubSanitizer.sanitizeSVG(data, path, manifestPaths) to "image/svg+xml"
            else -> data to item.mediaType.ifEmpty { "application/octet-stream" }
        }
    }

    companion object {
        const val CACHE_SIZE = 8
        const val MAX_ENTRIES = 10_000
        const val MAX_DEPTH = 16

        /** A stored EPUB book of the library. */
        fun open(library: Library, bookId: String): EpubBook {
            val book = library.requireBook(bookId)
            if (book.format != BookFormat.EPUB) throw Errors.invalid("El libro no es un EPUB")
            return EpubBook(library.location.bookFile(book.fileName))
        }
    }
}
