package dev.lecturas.core

import dev.lecturas.core.generated.EPUBAllowlistData
import dev.libreta.core.JsonValue
import java.io.File

// EPUB/EPUBPackage.swift, Reader/EPUBSanitizer.swift and Reader/EPUBBook.swift of LecturasCore: the package (container,
// OPF, manifest, spine, metadata, cover, nav/NCX), the D25 allowlist sanitizer with its text map (D26), and the reader's
// EPUB book. Same rules and outputs as Swift (conformance/reader/epub.json, sanitize.json).

/** Path helpers with Foundation's semantics. */
internal object Paths {
    /** `NSString.deletingLastPathComponent`: "a/b.xhtml" → "a", "b.xhtml" → "", "/a" → "/". */
    fun deletingLastPathComponent(p: String): String {
        var s = p
        while (s.length > 1 && s.endsWith("/")) s = s.dropLast(1)
        val slash = s.lastIndexOf('/')
        if (slash < 0) return ""
        if (slash == 0) return "/"
        return s.substring(0, slash)
    }

    /** `NSString.pathExtension`. */
    fun pathExtension(p: String): String {
        val name = p.substringAfterLast('/')
        val dot = name.lastIndexOf('.')
        return if (dot <= 0) "" else name.substring(dot + 1)
    }

    /** `String.removingPercentEncoding`: null when a `%` is not followed by two hex digits or the bytes are not UTF-8. */
    fun removingPercentEncoding(s: String): String? {
        if (!s.contains('%')) return s
        val raw = s.toByteArray(Charsets.UTF_8)
        val out = java.io.ByteArrayOutputStream(raw.size)
        var i = 0
        while (i < raw.size) {
            val b = raw[i].toInt() and 0xFF
            if (b == '%'.code) {
                if (i + 2 >= raw.size) return null
                val h = Character.digit(raw[i + 1].toInt(), 16)
                val l = Character.digit(raw[i + 2].toInt(), 16)
                if (h < 0 || l < 0) return null
                out.write(h * 16 + l)
                i += 3
                continue
            }
            out.write(b)
            i++
        }
        val bytes = out.toByteArray()
        val decoder = Charsets.UTF_8.newDecoder()
            .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
            .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
        return try { decoder.decode(java.nio.ByteBuffer.wrap(bytes)).toString() } catch (e: java.nio.charset.CharacterCodingException) { null }
    }

    /** `trimmingCharacters(in: .whitespaces)`: tab and Unicode space separators. */
    fun trimWhitespaces(s: String): String {
        fun ws(c: Char) = c == '\t' || Character.getType(c) == Character.SPACE_SEPARATOR.toInt()
        var a = 0
        var b = s.length
        while (a < b && ws(s[a])) a++
        while (b > a && ws(s[b - 1])) b--
        return s.substring(a, b)
    }
}

/** An EPUB opened through the bounded zip reader (Swift `EPUBPackage`). Close it when done. */
class EpubPackage(file: File) : AutoCloseable {
    data class Item(val id: String, val path: String, val mediaType: String, val properties: Set<String>)
    data class SpineItem(val idref: String, val path: String, val linear: Boolean)
    data class Metadata(
        val title: String = "",
        val authors: List<String> = emptyList(),
        val year: Int? = null,
        val publisher: String = "",
        val language: String = "",
        val isbn: String = "",
    )

    val zip: ZipReader = ZipReader(file, ZipLimits.EPUB, "El EPUB")
    val opfPath: String
    val version: String
    val metadata: Metadata
    val manifest: List<Item>
    val spine: List<SpineItem>
    val coverPath: String?
    val navPath: String?
    val ncxPath: String?
    val fixedLayout: Boolean
    private val guideCoverPath: String?

    init {
        try {
            val containerData = zip.read("META-INF/container.xml", 1 shl 20) ?: throw notEpub()
            val container = XmlReader.parse(containerData, "container.xml")
            val rootfile = container.descendants().firstOrNull {
                it.localName == "rootfile" && (it.attribute("media-type") ?: "application/oebps-package+xml") == "application/oebps-package+xml"
            }
            val fullPath = rootfile?.attribute("full-path")?.takeIf { it.isNotEmpty() } ?: throw notEpub()
            checkDRM(zip)
            opfPath = decode(fullPath)
            val opfData = zip.entryCaseInsensitive(opfPath)?.let { zip.read(it, MAX_DOCUMENT_BYTES) }
                ?: throw Errors.invalid("El EPUB no tiene su documento de paquete ($opfPath)")
            val opf = XmlReader.parse(opfData, "El paquete del EPUB")
            if (opf.localName != "package") throw Errors.invalid("El paquete del EPUB no es válido")
            version = opf.attribute("version") ?: "2.0"
            val base = Paths.deletingLastPathComponent(opfPath)
            val items = ArrayList<Item>()
            val byId = HashMap<String, Item>()
            for (el in opf.first("manifest")?.elements("item") ?: emptyList()) {
                val id = el.attribute("id") ?: continue
                val href = el.attribute("href") ?: continue
                val item = Item(
                    id, resolve(href, base), (el.attribute("media-type") ?: "").lowercase(java.util.Locale.ROOT),
                    (el.attribute("properties") ?: "").split(' ').filter { it.isNotEmpty() }.toSet(),
                )
                if (!byId.containsKey(id)) { byId[id] = item; items.add(item) }
            }
            manifest = items
            val spineEl = opf.first("spine")
            spine = (spineEl?.elements("itemref") ?: emptyList()).mapNotNull { ref ->
                val idref = ref.attribute("idref") ?: return@mapNotNull null
                val item = byId[idref] ?: return@mapNotNull null
                SpineItem(idref, item.path, (ref.attribute("linear") ?: "yes") != "no")
            }
            navPath = items.firstOrNull { "nav" in it.properties }?.path
            ncxPath = spineEl?.attribute("toc")?.let { byId[it]?.path } ?: items.firstOrNull { it.mediaType == "application/x-dtbncx+xml" }?.path
            val meta = opf.first("metadata")
            metadata = readMetadata(meta)
            fixedLayout = meta?.elements?.any {
                it.localName == "meta" && it.attribute("property") == "rendition:layout" && TextKey.collapse(it.textContent) == "pre-paginated"
            } ?: false
            val guideRef = opf.first("guide")?.elements("reference")?.firstOrNull { (it.attribute("type") ?: "").lowercase(java.util.Locale.ROOT) == "cover" }
            guideCoverPath = guideRef?.attribute("href")?.let { resolve(stripFragment(it), base) }
            var cover = items.firstOrNull { "cover-image" in it.properties && isImage(it.mediaType) }?.path
            if (cover == null) {
                val id = meta?.elements?.firstOrNull { it.localName == "meta" && it.attribute("name") == "cover" }?.attribute("content")
                val item = id?.let { byId[it] }
                if (item != null && (isImage(item.mediaType) || looksLikeImagePath(item.path))) cover = item.path
            }
            coverPath = cover
        } catch (e: Throwable) {
            zip.close()
            throw e
        }
    }

    override fun close() = zip.close()

    fun item(path: String): Item? = manifest.firstOrNull { it.path == path }

    /** Bytes of a manifest document (≤ 16 MiB). */
    fun data(path: String, maxBytes: Int = MAX_DOCUMENT_BYTES): ByteArray? {
        val e = zip.entry(path) ?: zip.entryCaseInsensitive(path) ?: return null
        return zip.read(e, maxBytes)
    }

    /** The cover image path following every rule of step 5 (Swift `resolvedCoverPath`). */
    fun resolvedCoverPath(): String? {
        coverPath?.let { return it }
        fun firstImage(docPath: String, requireCoverLike: Boolean): String? {
            val data = runCatching { data(docPath) }.getOrNull() ?: return null
            val doc = runCatching { XmlReader.parse(data, "XHTML") }.getOrNull() ?: return null
            val images = doc.descendants().filter { it.localName == "img" || it.localName == "image" }
            if (requireCoverLike) {
                if (images.size != 1) return null
                if (EpubText.letters(doc.textContent) >= 100) return null
            }
            val img = images.firstOrNull() ?: return null
            val src = img.attribute("src") ?: img.attribute("href", "http://www.w3.org/1999/xlink") ?: img.attribute("href") ?: return null
            val p = resolve(src, Paths.deletingLastPathComponent(docPath))
            return if (zip.entry(p) != null) p else null
        }
        guideCoverPath?.let { g ->
            val item = item(g)
            if (item != null && isImage(item.mediaType)) return g
            firstImage(g, false)?.let { return it }
        }
        return spine.firstOrNull()?.let { firstImage(it.path, true) }
    }

    /** Top-level entries of the nav's `toc` (EPUB 3) or the NCX `navMap` (EPUB 2); null when neither parses. */
    fun tocTopLevelCount(): Int? {
        navPath?.let { nav ->
            val doc = runCatching { data(nav)?.let { XmlReader.parse(it, "nav") } }.getOrNull()
            if (doc != null) {
                val navs = doc.descendants().filter { it.localName == "nav" }
                val toc = navs.firstOrNull { n -> n.attributes.any { it.localName == "type" && it.value.split(' ').contains("toc") } } ?: navs.firstOrNull()
                toc?.first("ol")?.let { return it.elements("li").size }
            }
        }
        ncxPath?.let { ncx ->
            val doc = runCatching { data(ncx)?.let { XmlReader.parse(it, "NCX") } }.getOrNull()
            doc?.first("navMap")?.let { return it.elements("navPoint").size }
        }
        return null
    }

    val linearSpine: List<SpineItem>
        get() {
            val l = spine.filter { it.linear }
            return l.ifEmpty { spine }
        }

    companion object {
        const val OPF_NS = "http://www.idpf.org/2007/opf"
        const val DC_NS = "http://purl.org/dc/elements/1.1/"
        const val MAX_DOCUMENT_BYTES = 16 shl 20
        const val NOT_EPUB = "No es PDF ni EPUB"
        const val DRM = "EPUB protegido (DRM)"

        fun notEpub() = Errors.invalid(NOT_EPUB)
        fun drmError() = Errors.invalid(DRM)

        internal fun checkDRM(zip: ZipReader) {
            if (zip.entryCaseInsensitive("META-INF/rights.xml") != null) throw drmError()
            val enc = zip.entryCaseInsensitive("META-INF/encryption.xml")?.let { zip.read(it, 4 shl 20) } ?: return
            val doc = runCatching { XmlReader.parse(enc, "encryption.xml") }.getOrNull()
            // Font obfuscation (IDPF / Adobe) is not DRM; any other encrypted data is.
            val methods = doc?.descendants()?.filter { it.localName == "EncryptionMethod" }?.mapNotNull { it.attribute("Algorithm") } ?: listOf("?")
            val obfuscation = setOf("http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC")
            if (methods.any { it !in obfuscation }) throw drmError()
        }

        fun isImage(type: String) = type in setOf("image/jpeg", "image/jpg", "image/png", "image/gif", "image/webp")

        fun looksLikeImagePath(p: String) = Paths.pathExtension(p).lowercase(java.util.Locale.ROOT) in setOf("jpg", "jpeg", "png", "gif", "webp")

        fun stripFragment(href: String): String = href.substringBefore('#')

        fun decode(s: String): String = Paths.removingPercentEncoding(s) ?: s

        /** `href` resolved against `base` (a directory inside the zip), `.`/`..` collapsed, percent-decoded. */
        fun resolve(href: String, base: String): String {
            val h = decode(stripFragment(href))
            val parts = ArrayList<String>()
            if (!h.startsWith("/")) parts.addAll(base.split('/').filter { it.isNotEmpty() })
            for (seg in h.split('/')) {
                if (seg == "." || seg.isEmpty()) continue
                if (seg == "..") { if (parts.isNotEmpty()) parts.removeAt(parts.size - 1); continue }
                parts.add(seg)
            }
            return parts.joinToString("/")
        }

        internal fun readMetadata(meta: XmlElement?): Metadata {
            if (meta == null) return Metadata()
            val els = meta.elements
            fun text(e: XmlElement) = TextKey.collapse(e.textContent)
            val refines = HashMap<String, HashMap<String, String>>()
            for (e in els) {
                if (e.localName != "meta") continue
                val r = e.attribute("refines") ?: continue
                val p = e.attribute("property") ?: continue
                refines.getOrPut(r.trimStart('#')) { HashMap() }[p] = text(e)
            }
            val titles = els.filter { it.localName == "title" && it.namespace == DC_NS }
            val main = titles.firstOrNull { t -> t.attribute("id")?.let { refines[it]?.get("title-type") } == "main" } ?: titles.firstOrNull()
            val creators = ArrayList<String>()
            for (c in els) {
                if (c.localName != "creator" || c.namespace != DC_NS) continue
                val role = c.attribute("role", OPF_NS) ?: c.attribute("id")?.let { refines[it]?.get("role") }
                if (role == null || role == "aut") {
                    val name = text(c)
                    if (name.isNotEmpty()) creators.add(name)
                }
            }
            // An unrefined `<meta property="dcterms:creator">` (the display form) wins over dc:creator (Swift).
            val display = els.filter { it.localName == "meta" && it.attribute("refines") == null && it.attribute("property") == "dcterms:creator" }
                .map(::text).filter { it.isNotEmpty() }
            val authors = (if (display.isEmpty()) creators else display).flatMap { EpubAuthors.names(it) }
            val year = els.firstOrNull { it.localName == "date" && it.namespace == DC_NS }?.let { MetadataRules.yearIn(text(it)) }
            val publisher = els.firstOrNull { it.localName == "publisher" && it.namespace == DC_NS }?.let(::text) ?: ""
            val language = els.firstOrNull { it.localName == "language" && it.namespace == DC_NS }?.let(::text) ?: ""
            var isbn = ""
            for (idEl in els) {
                if (idEl.localName != "identifier" || idEl.namespace != DC_NS) continue
                val value = text(idEl)
                val lower = value.lowercase(java.util.Locale.ROOT)
                val candidate = when {
                    lower.startsWith("urn:isbn:") -> value.drop(9)
                    lower.startsWith("isbn:") -> value.drop(5)
                    else -> value
                }
                val n = ISBN.forImport(candidate)
                if (n.isNotEmpty()) { isbn = n; break }
            }
            return Metadata(main?.let(::text) ?: "", authors, year, publisher, language, isbn)
        }
    }
}

/** Text of EPUB documents for the search index and the length estimate (Swift `EPUBText`). */
object EpubText {
    const val LETTERS_PER_PAGE = 1800

    /** The document's body text blocks (the sanitized tree's, D25). */
    fun blocks(data: ByteArray): List<String> = runCatching { EpubSanitizer.sanitize(data, "", null as Set<String>?).blocks }.getOrDefault(emptyList())

    /** Letters (Unicode alphabetic scalars) of a text. */
    fun letters(s: String): Int {
        var n = 0
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            if (Character.isAlphabetic(cp)) n++
            i += Character.charCount(cp)
        }
        return n
    }

    /** ⌈letters ÷ 1800⌉, at least 1. */
    fun estimatedPages(letters: Int): Int = maxOf(1, (letters + LETTERS_PER_PAGE - 1) / LETTERS_PER_PAGE)

    /** Progression (docs/SPEC.md «EPUB»): (letters before `spine` + letters before the position) ÷ total, 0…1. */
    fun progression(letterCounts: List<Int>, spine: Int, lettersBefore: Int): Double {
        val total = letterCounts.sum()
        if (total <= 0 || spine < 0 || spine >= letterCounts.size) return 0.0
        val before = letterCounts.subList(0, spine).sum()
        return minOf(1.0, (before + minOf(maxOf(0, lettersBefore), letterCounts[spine])).toDouble() / total)
    }
}

/** The element path → text offsets map of a sanitized document (D26; Swift `EPUBTextMap`). */
class EpubTextMap(val entries: List<Entry>, val text: String) {
    data class Entry(val path: List<Int>, val start: Int, val length: Int)

    /** Path → index into `entries` (first occurrence). */
    val index: Map<List<Int>, Int> = HashMap<List<Int>, Int>().also { d -> entries.forEachIndexed { i, e -> d.putIfAbsent(e.path, i) } }

    val length: Int get() = text.length

    /** The point of a body offset (D26): the deepest element containing it, and the offset inside it. */
    fun point(offset: Int, end: Boolean = false): EpubPoint {
        val g = maxOf(0, minOf(offset, length))
        var best: Entry? = null
        for (e in entries) {
            val inside = if (end) e.start < g && g <= e.start + e.length else e.start <= g && g < e.start + e.length
            if (inside) best = e
        }
        val b = best ?: return EpubPoint(emptyList(), g)
        return EpubPoint(b.path, g - b.start)
    }

    /** The body offset of a point; null when its path does not exist or the offset is past that element's text. */
    fun offset(p: EpubPoint): Int? {
        if (p.path.isEmpty()) return if (p.offset <= length) p.offset else null
        val i = index[p.path] ?: return null
        val e = entries[i]
        return if (p.offset <= e.length) e.start + p.offset else null
    }
}

/** A spine item after sanitizing (D25; Swift `SanitizedDocument`). */
class SanitizedDocument(
    val xhtml: ByteArray,
    val textMap: EpubTextMap,
    val blocks: List<String>,
    val placeholder: Boolean,
    val unitOffsets: List<Int>,
    val ids: Map<String, List<Int>>,
    val firstHeading: String,
) {
    val unitText: String get() = blocks.joinToString("\n")

    /** The body range of a range of `unitText` (UTF-16 offsets), as `start until end`. */
    fun bodyRange(from: Int, to: Int): IntRange? {
        if (from < 0 || to > unitOffsets.size || from >= to) return null
        val lastIsSeparator = unitText[to - 1] == '\n'
        val end = unitOffsets[to - 1] + (if (lastIsSeparator) 0 else 1)
        val start = unitOffsets[from]
        return start until maxOf(start, end)
    }

    /**
     * Letters of the body text before a body offset: letters of the code points that end at or before it (a split
     * surrogate pair counts nothing, as `substring` + [EpubText.letters] would). Read from a prefix table built once
     * per document: the outline resolves every TOC target through it, and counting from the start each time was
     * quadratic (round 4: 2.5 s for one search hit in a math EPUB with a long nav).
     */
    fun letters(before: Int): Int = letterPrefix[maxOf(0, minOf(before, textMap.text.length))]

    /** `letterPrefix[i]` = letters of the code points ending at or before UTF-16 offset `i`. */
    private val letterPrefix: IntArray by lazy {
        val s = textMap.text
        val out = IntArray(s.length + 1)
        var n = 0
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            val w = Character.charCount(cp)
            if (w == 2) out[i + 1] = n
            if (Character.isAlphabetic(cp)) n++
            i += w
            out[i] = n
        }
        out
    }
}

/** The allowlist (`shared/epub/allowlist.json`). */
internal class EpubAllowlist(
    val global: Set<String>,
    val globalPrefixes: List<String>,
    val html: Map<String, Set<String>>,
    val head: Map<String, Set<String>>,
    val svgElements: Set<String>,
    val svgAttributes: Set<String>,
    val mathElements: Set<String>,
    val mathAttributes: Set<String>,
    val dropWithContent: Set<String>,
    val urlAttributes: Set<String>,
    val blocks: Set<String>,
) {
    companion object {
        val shared: EpubAllowlist by lazy {
            val j = runCatching { JsonValue.parse(EPUBAllowlistData.JSON) }.getOrDefault(JsonValue.Obj(emptyMap()))
            fun strings(v: JsonValue?): List<String> = v?.arrayValue?.mapNotNull { it.stringValue } ?: emptyList()
            fun table(v: JsonValue?): Map<String, Set<String>> = (v?.objectValue ?: emptyMap()).mapValues { strings(it.value).toSet() }
            val o = j.objectValue ?: emptyMap()
            EpubAllowlist(
                strings(o["globalAttributes"]).toSet(), strings(o["globalAttributePrefixes"]), table(o["html"]), table(o["head"]),
                strings(o["svg"]?.get("elements")).toSet(), strings(o["svg"]?.get("attributes")).toSet(),
                strings(o["mathml"]?.get("elements")).toSet(), strings(o["mathml"]?.get("attributes")).toSet(),
                strings(o["dropWithContent"]).toSet(), strings(o["urlAttributes"]).toSet(), strings(o["blocks"]).toSet(),
            )
        }
    }
}

/** The allowlist sanitizer of D25 (Swift `EPUBSanitizer`). */
object EpubSanitizer {
    const val XHTML_NS = "http://www.w3.org/1999/xhtml"
    const val SVG_NS = "http://www.w3.org/2000/svg"
    const val MATH_NS = "http://www.w3.org/1998/Math/MathML"
    const val EPUB_NS = "http://www.idpf.org/2007/ops"
    const val XLINK_NS = "http://www.w3.org/1999/xlink"
    const val XML_NS = "http://www.w3.org/XML/1998/namespace"
    const val MAX_DATA_URL = 16 shl 20
    const val PLACEHOLDER_MESSAGE = "Este capítulo no se puede mostrar"

    internal enum class Kind { HTML, SVG, MATH }

    internal sealed class Node {
        class El(val e: Element) : Node()
        class Txt(val text: String) : Node()
    }

    internal class Element(val kind: Kind, val name: String, val attributes: MutableList<Pair<String, String>>, val children: List<Node>)

    internal class Context(val baseDir: String, val manifest: Set<String>?) {
        val movedStyles = ArrayList<Node>()
    }

    private fun lower(s: String) = s.lowercase(java.util.Locale.ROOT)

    fun sanitize(data: ByteArray, href: String, pkg: EpubPackage?): SanitizedDocument =
        sanitize(data, href, pkg?.manifest?.map { it.path }?.toSet())

    /** Sanitizes a spine document (see the Swift doc): strict parse, else recovery, else the placeholder. */
    fun sanitize(data: ByteArray, href: String, manifest: Set<String>?): SanitizedDocument {
        val ctx = Context(Paths.deletingLastPathComponent(href), manifest)
        val root = runCatching { XmlReader.parse(data, "XHTML") }.getOrNull()
            ?: (if (data.size <= XmlReader.MAX_BYTES) runCatching { XmlReader.parse(recover(data), "XHTML") }.getOrNull() else null)
            ?: return placeholder()
        val isHTML = lower(root.localName) == "html"
        val srcHead = if (isHTML) root.elements.firstOrNull { lower(it.localName) == "head" } else null
        val srcBody = if (isHTML) root.elements.firstOrNull { lower(it.localName) == "body" } else null
        val bodyChildren: List<XmlNode> = srcBody?.children ?: if (isHTML) {
            root.children.filter { it !is XmlNode.Element || lower(it.element.localName) != "head" }
        } else {
            listOf(XmlNode.Element(root))
        }
        val head = ArrayList<Node>()
        if (srcHead != null) head.addAll(sanitizeHead(srcHead.children, ctx))
        val body = sanitizeChildren(bodyChildren, ctx, inBody = true)
        head.addAll(ctx.movedStyles)
        val rootAttrs = ArrayList<Pair<String, String>>()
        for (a in root.attributes) {
            val n = attributeName(a, Kind.HTML)
            if (n != null && n in listOf("lang", "xml:lang", "dir")) rootAttrs.add(n to a.value)
        }
        val bodyAttrs = if (srcBody != null) sanitizeAttributes(srcBody, Kind.HTML, "body", ctx) else emptyList()
        return finish(head, body, rootAttrs, bodyAttrs, placeholder = false)
    }

    /** The placeholder page (D25): an empty body whose message is drawn by CSS, so it has no text. */
    fun placeholder(): SanitizedDocument {
        val style = Element(
            Kind.HTML, "style", ArrayList(),
            listOf(Node.Txt("body.lecturas-placeholder::before{content:\"$PLACEHOLDER_MESSAGE\";font-style:italic}")),
        )
        return finish(listOf(Node.El(style)), emptyList(), emptyList(), listOf("class" to "lecturas-placeholder"), placeholder = true)
    }

    private fun kind(e: XmlElement): Kind? = when (e.namespace) {
        null, XHTML_NS -> Kind.HTML
        SVG_NS -> Kind.SVG
        MATH_NS -> Kind.MATH
        else -> null
    }

    private fun sanitizeHead(nodes: List<XmlNode>, ctx: Context): List<Node> {
        val list = EpubAllowlist.shared
        val out = ArrayList<Node>()
        for (n in nodes) {
            val e = (n as? XmlNode.Element)?.element ?: continue
            if (kind(e) != Kind.HTML) continue
            val name = lower(e.localName)
            if (list.head[name] == null) continue
            when (name) {
                "title" -> out.add(Node.El(Element(Kind.HTML, "title", ArrayList(), listOf(Node.Txt(cleanText(e.textContent))))))
                "style" -> sanitizeStyle(e, ctx)?.let { out.add(Node.El(it)) }
                "link" -> sanitizeLink(e, ctx)?.let { out.add(Node.El(it)) }
                "meta" -> {
                    if (e.attribute("http-equiv") != null) continue
                    val attrs = sanitizeAttributes(e, Kind.HTML, "meta", ctx)
                    if (attrs.isNotEmpty()) out.add(Node.El(Element(Kind.HTML, "meta", attrs.toMutableList(), emptyList())))
                }
            }
        }
        return out
    }

    private fun sanitizeLink(e: XmlElement, ctx: Context): Element? {
        val rel = lower(e.attribute("rel") ?: "").split(' ').filter { it.isNotEmpty() }
        val href = e.attribute("href") ?: return null
        if ("stylesheet" !in rel || !isManifest(href, ctx)) return null
        return Element(Kind.HTML, "link", sanitizeAttributes(e, Kind.HTML, "link", ctx).toMutableList(), emptyList())
    }

    private fun sanitizeStyle(e: XmlElement, ctx: Context, k: Kind = Kind.HTML): Element? {
        val css = sanitizeCSS(e.textContent, ctx.baseDir, ctx.manifest, dropOnForeignImport = true) ?: return null
        val attrs = sanitizeAttributes(e, k, "style", ctx)
        return Element(k, "style", attrs.toMutableList(), listOf(Node.Txt(cleanText(css))))
    }

    internal fun sanitizeChildren(nodes: List<XmlNode>, ctx: Context, inBody: Boolean): List<Node> {
        val list = EpubAllowlist.shared
        val out = ArrayList<Node>()
        for (n in nodes) {
            when (n) {
                is XmlNode.Text -> {
                    val c = cleanText(n.text)
                    if (c.isNotEmpty()) out.add(Node.Txt(c))
                }
                is XmlNode.Element -> {
                    val e = n.element
                    if (e.namespace == EPUB_NS) {
                        if (e.localName == "switch") {
                            for (d in e.elements) if (d.namespace == EPUB_NS && d.localName == "default") out.addAll(sanitizeChildren(d.children, ctx, inBody))
                            continue
                        }
                        out.addAll(sanitizeChildren(e.children, ctx, inBody))
                        continue
                    }
                    val k = kind(e)
                    if (k == null) {
                        out.addAll(sanitizeChildren(e.children, ctx, inBody))
                        continue
                    }
                    val name = if (k == Kind.HTML) lower(e.localName) else e.localName
                    if (name in list.dropWithContent) continue
                    if (name == "style") {
                        if (inBody) {
                            sanitizeStyle(e, ctx)?.let { ctx.movedStyles.add(Node.El(it)) }
                        } else {
                            sanitizeStyle(e, ctx, k)?.let { out.add(Node.El(it)) }
                        }
                        continue
                    }
                    if (k == Kind.HTML && name == "link") {
                        sanitizeLink(e, ctx)?.let { ctx.movedStyles.add(Node.El(it)) }
                        continue
                    }
                    if (k == Kind.HTML && list.head[name] != null && list.html[name] == null) continue
                    val allowed = when (k) {
                        Kind.HTML -> list.html[name] != null
                        Kind.SVG -> name in list.svgElements
                        Kind.MATH -> name in list.mathElements
                    }
                    val children = sanitizeChildren(e.children, ctx, inBody)
                    if (!allowed) { out.addAll(children); continue }
                    val attrs = sanitizeAttributes(e, k, name, ctx)
                    out.add(Node.El(Element(k, name, attrs.toMutableList(), children)))
                }
            }
        }
        return out
    }

    private fun attributeName(a: XmlElement.Attribute, kind: Kind): String? = when (a.namespace) {
        null -> if (kind == Kind.HTML) lower(a.localName) else a.localName
        XML_NS -> "xml:" + a.localName
        EPUB_NS -> "epub:" + a.localName
        XLINK_NS -> "xlink:" + a.localName
        else -> null
    }

    private fun sanitizeAttributes(e: XmlElement, kind: Kind, name: String, ctx: Context): List<Pair<String, String>> {
        val list = EpubAllowlist.shared
        val out = ArrayList<Pair<String, String>>()
        var original: String? = null
        var stated: String? = null
        val seen = HashSet<String>()
        for (a in e.attributes) {
            val n = attributeName(a, kind) ?: continue
            if (lower(n).startsWith("on") || !seen.add(n)) continue
            if (n == "data-lecturas-href") { stated = cleanText(a.value); continue }
            val specific = when (kind) {
                Kind.HTML -> (list.html[name] ?: list.head[name] ?: emptySet()).contains(n)
                Kind.SVG -> n in list.svgAttributes
                Kind.MATH -> n in list.mathAttributes
            }
            if (!(specific || n in list.global || list.globalPrefixes.any { n.startsWith(it) })) continue
            var value = cleanText(a.value)
            if (n == "style") {
                value = sanitizeCSS(value, ctx.baseDir, ctx.manifest, dropOnForeignImport = false) ?: ""
            } else if (n in list.urlAttributes) {
                val (v, orig) = if (n == "srcset") rewriteSrcset(value, ctx) else rewriteURL(value, ctx)
                value = v
                if (original == null) original = orig
            }
            out.add(n to value)
        }
        (original ?: stated)?.let { out.add("data-lecturas-href" to it) }
        return out
    }

    // MARK: URLs and CSS

    private val imageData = listOf("data:image/png", "data:image/jpeg", "data:image/gif", "data:image/webp")

    private fun isManifest(url: String, ctx: Context): Boolean {
        val manifest = ctx.manifest ?: return false
        val t = Paths.trimWhitespaces(url)
        if (t.isEmpty() || t.startsWith("#") || t.startsWith("//") || scheme(t) != null) return false
        return EpubPackage.resolve(t, ctx.baseDir) in manifest
    }

    /** The URL scheme (lowercased) when the string starts with one. */
    fun scheme(s: String): String? {
        val out = StringBuilder()
        var i = 0
        var k = 0
        while (k < s.length) {
            val c = s.codePointAt(k)
            k += Character.charCount(c)
            if (c == ':'.code) return if (i > 0) lower(out.toString()) else null
            val ascii = c < 128
            val ok = ascii && (Character.isAlphabetic(c) || (i > 0 && (c in '0'.code..'9'.code || c == '+'.code || c == '-'.code || c == '.'.code)))
            if (!ok) return null
            out.appendCodePoint(c)
            i++
        }
        return null
    }

    private fun rewriteURL(value: String, ctx: Context): Pair<String, String?> {
        val t = Paths.trimWhitespaces(value)
        if (t.isEmpty() || t.startsWith("#") || lower(t) == "about:blank") return value to null
        val s = scheme(t)
        if (s != null) {
            if (s == "data" && imageData.any { lower(t).startsWith(it) } && t.length <= MAX_DATA_URL) return t to null
            return "about:blank" to value
        }
        if (t.startsWith("//")) return "about:blank" to value
        return if (isManifest(t, ctx)) t to null else "about:blank" to value
    }

    private fun rewriteSrcset(value: String, ctx: Context): Pair<String, String?> {
        val out = ArrayList<String>()
        var original: String? = null
        val s = value.codePoints().toArray()
        var i = 0
        fun ws(c: Int) = c == ' '.code || c == '\t'.code || c == '\n'.code || c == '\r'.code || c == 0x0C
        while (i < s.size) {
            while (i < s.size && (ws(s[i]) || s[i] == ','.code)) i++
            if (i >= s.size) break
            val url = StringBuilder()
            while (i < s.size && !ws(s[i])) { url.appendCodePoint(s[i]); i++ }
            var u = url.toString()
            var ended = false
            while (u.endsWith(",")) { u = u.dropLast(1); ended = true }
            val desc = StringBuilder()
            if (!ended) while (i < s.size && s[i] != ','.code) { desc.appendCodePoint(s[i]); i++ }
            val (nu, orig) = rewriteURL(u, ctx)
            if (original == null) original = orig
            val d = Paths.trimWhitespaces(desc.toString())
            out.add(if (d.isEmpty()) nu else "$nu $d")
        }
        return out.joinToString(", ") to original?.let { value }
    }

    /** CSS with every `url(…)` and `@import` rewritten (Swift `sanitizeCSS`). */
    fun sanitizeCSS(css: String, baseDir: String, manifest: Set<String>?, dropOnForeignImport: Boolean): String? {
        val ctx = Context(baseDir, manifest)
        val s = decodeLetterEscapes(css.codePoints().toArray())
        val out = StringBuilder(css.length)
        var i = 0
        fun starts(word: String, at: Int): Boolean {
            val w = word.codePoints().toArray()
            if (at + w.size > s.size) return false
            for (j in w.indices) {
                if (lower(String(Character.toChars(s[at + j]))) != lower(String(Character.toChars(w[j])))) return false
            }
            return true
        }
        fun readString(start: Int): Int {
            var k = start
            val q = s[k]
            k++
            while (k < s.size && s[k] != q) {
                if (s[k] == '\\'.code && k + 1 < s.size) { k += 2; continue }
                if (s[k] == '\n'.code) break
                k++
            }
            if (k < s.size && s[k] == q) k++
            return k
        }
        fun target(raw: String): Pair<String, Boolean> {
            val (v, orig) = rewriteURL(raw, ctx)
            return v to (orig == null)
        }
        fun quoted(v: String) = "\"" + v.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
        fun appendRange(a: Int, b: Int) { for (k in a until b) out.appendCodePoint(s[k]) }
        while (i < s.size) {
            val c = s[i]
            if (c == '/'.code && i + 1 < s.size && s[i + 1] == '*'.code) {
                var k = i + 2
                while (k + 1 < s.size && !(s[k] == '*'.code && s[k + 1] == '/'.code)) k++
                k = minOf(s.size, k + 2)
                appendRange(i, k); i = k
                continue
            }
            if (c == '"'.code || c == '\''.code) {
                val k = readString(i)
                appendRange(i, k); i = k
                continue
            }
            if (c == '@'.code && starts("@import", i)) {
                var k = i + 7
                while (k < s.size && (s[k] == ' '.code || s[k] == '\t'.code || s[k] == '\n'.code)) k++
                var raw: String? = null
                if (k < s.size && (s[k] == '"'.code || s[k] == '\''.code)) {
                    val start = k
                    k = readString(k)
                    raw = readStringValue(s, start)
                } else if (starts("url(", k)) {
                    k += 4
                    val r = readURLArgument(s, k)
                    raw = r.first; k = r.second
                }
                if (raw != null) {
                    val (v, ok) = target(raw)
                    if (!ok && dropOnForeignImport) return null
                    out.append("@import url(${quoted(v)})")
                    i = k
                    continue
                }
            }
            if (starts("url(", i) && (i == 0 || !isIdent(s[i - 1]))) {
                val r = readURLArgument(s, i + 4)
                val (v, _) = target(r.first)
                out.append("url(${quoted(v)})")
                i = r.second
                continue
            }
            if (starts("-webkit-image-set(", i) && (i == 0 || !isIdent(s[i - 1]))) {
                out.append("none-set("); i += 18
                continue
            }
            if (starts("image-set(", i) && (i == 0 || !isIdent(s[i - 1]))) {
                out.append("none-set("); i += 10
                continue
            }
            out.appendCodePoint(c)
            i++
        }
        return out.toString()
    }

    /** The value Swift's `readString` returns: from the quote to the matching quote, escapes kept, stops at a newline. */
    private fun readStringValue(s: IntArray, start: Int): String {
        var k = start
        val q = s[k]
        k++
        val v = StringBuilder()
        while (k < s.size && s[k] != q) {
            if (s[k] == '\\'.code && k + 1 < s.size) { v.appendCodePoint(s[k]); v.appendCodePoint(s[k + 1]); k += 2; continue }
            if (s[k] == '\n'.code) break
            v.appendCodePoint(s[k]); k++
        }
        return v.toString()
    }

    /**
     * CSS with every escape that stands for an ASCII letter (`\75 ` = `u`, `\l` = `l`) outside comments and strings
     * replaced by the letter (Swift `decodeLetterEscapes`), so escaped `url(`, `@import` and `image-set(` are seen.
     */
    fun decodeLetterEscapes(s: IntArray): IntArray {
        if (s.none { it == '\\'.code }) return s
        fun hexValue(c: Int): Int? = when (c) {
            in '0'.code..'9'.code -> c - '0'.code
            in 'a'.code..'f'.code -> c - 'a'.code + 10
            in 'A'.code..'F'.code -> c - 'A'.code + 10
            else -> null
        }
        fun isLetter(v: Long) = v in 0x41L..0x5AL || v in 0x61L..0x7AL
        val out = ArrayList<Int>(s.size)
        var i = 0
        while (i < s.size) {
            val c = s[i]
            if (c == '/'.code && i + 1 < s.size && s[i + 1] == '*'.code) {
                var k = i + 2
                while (k + 1 < s.size && !(s[k] == '*'.code && s[k + 1] == '/'.code)) k++
                k = minOf(s.size, k + 2)
                for (j in i until k) out.add(s[j])
                i = k
                continue
            }
            if (c == '"'.code || c == '\''.code) {
                var k = i + 1
                while (k < s.size && s[k] != c && s[k] != '\n'.code) k += if (s[k] == '\\'.code) 2 else 1
                k = minOf(s.size, k + 1)
                for (j in i until k) out.add(s[j])
                i = k
                continue
            }
            if (c == '\\'.code && i + 1 < s.size) {
                if (hexValue(s[i + 1]) != null) {
                    var k = i + 1
                    var v = 0L
                    while (k < s.size && k - i <= 6) { val h = hexValue(s[k]) ?: break; v = v * 16 + h; k++ }
                    if (isLetter(v)) {
                        if (k < s.size && (s[k] == ' '.code || s[k] == '\t'.code || s[k] == '\n'.code || s[k] == '\r'.code || s[k] == 0x0C)) k++
                        out.add(v.toInt())
                        i = k
                        continue
                    }
                } else if (isLetter(s[i + 1].toLong())) {
                    out.add(s[i + 1])
                    i += 2
                    continue
                }
                out.add(c)
                out.add(s[i + 1])
                i += 2
                continue
            }
            out.add(c)
            i++
        }
        return out.toIntArray()
    }

    private fun isIdent(c: Int) = Character.isAlphabetic(c) || c in '0'.code..'9'.code || c == '-'.code || c == '_'.code || c == '\\'.code

    /** The argument of `url(` (quoted or bare) up to its `)`; returns it and the index after the `)`. */
    private fun readURLArgument(s: IntArray, from: Int): Pair<String, Int> {
        var k = from
        while (k < s.size && (s[k] == ' '.code || s[k] == '\t'.code || s[k] == '\n'.code)) k++
        val v = StringBuilder()
        if (k < s.size && (s[k] == '"'.code || s[k] == '\''.code)) {
            val q = s[k]
            k++
            while (k < s.size && s[k] != q) {
                if (s[k] == '\\'.code && k + 1 < s.size) { v.appendCodePoint(s[k + 1]); k += 2; continue }
                v.appendCodePoint(s[k]); k++
            }
            if (k < s.size) k++
            while (k < s.size && s[k] != ')'.code) k++
        } else {
            while (k < s.size && s[k] != ')'.code) {
                if (s[k] == '\\'.code && k + 1 < s.size) { v.appendCodePoint(s[k + 1]); k += 2; continue }
                v.appendCodePoint(s[k]); k++
            }
        }
        if (k < s.size) k++
        return Paths.trimWhitespaces(v.toString()) to k
    }

    /** Characters XML 1.0 cannot hold (C0 controls but tab, LF, CR; U+FFFE, U+FFFF) removed. */
    fun cleanText(s: String): String {
        fun bad(c: Char) = (c.code < 0x20 && c != '\t' && c != '\n' && c != '\r') || c.code == 0xFFFE || c.code == 0xFFFF
        if (s.none(::bad)) return s
        val out = StringBuilder(s.length)
        for (c in s) if (!bad(c)) out.append(c)
        return out.toString()
    }

    // MARK: Output

    private val namespaces = mapOf(Kind.HTML to XHTML_NS, Kind.SVG to SVG_NS, Kind.MATH to MATH_NS)

    private fun finish(
        head: List<Node>, body: List<Node>, rootAttrs: List<Pair<String, String>>, bodyAttrs: List<Pair<String, String>>, placeholder: Boolean,
    ): SanitizedDocument {
        val x = StringBuilder()
        x.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<html xmlns=\"$XHTML_NS\" xmlns:epub=\"$EPUB_NS\" xmlns:xlink=\"$XLINK_NS\"")
        for ((n, v) in rootAttrs) x.append(" $n=\"${escape(v, true)}\"")
        x.append("><head>")
        for (n in head) serialize(n, Kind.HTML, x)
        x.append("</head><body")
        for ((n, v) in bodyAttrs) x.append(" $n=\"${escape(v, true)}\"")
        x.append(">")
        for (n in body) serialize(n, Kind.HTML, x)
        x.append("</body></html>\n")
        val list = EpubAllowlist.shared
        val entries = ArrayList<EpubTextMap.Entry>()
        val text = StringBuilder()
        val ids = HashMap<String, List<Int>>()
        var heading: String? = null
        val blocks = ArrayList<String>()
        val offsets = ArrayList<Int>()
        val curUnits = StringBuilder()
        val curOffsets = ArrayList<Int>()
        fun flush() {
            val (b, o) = collapse(curUnits, curOffsets)
            curUnits.setLength(0); curOffsets.clear()
            if (b.isEmpty()) return
            if (blocks.isNotEmpty()) offsets.add(o[0])
            blocks.add(b)
            offsets.addAll(o)
        }
        fun walk(nodes: List<Node>, path: List<Int>) {
            var childIndex = 0
            for (n in nodes) {
                when (n) {
                    is Node.Txt -> for (u in n.text) { curUnits.append(u); curOffsets.add(text.length); text.append(u) }
                    is Node.El -> {
                        val e = n.e
                        val p = path + childIndex
                        childIndex++
                        val entryIndex = entries.size
                        entries.add(EpubTextMap.Entry(p, text.length, 0))
                        e.attributes.firstOrNull { it.first == "id" }?.second?.let { id -> ids.putIfAbsent(id, p) }
                        val block = e.kind == Kind.HTML && e.name in list.blocks
                        if (block) flush()
                        val before = text.length
                        walk(e.children, p)
                        if (block) flush()
                        entries[entryIndex] = entries[entryIndex].copy(length = text.length - before)
                        if (heading == null && e.kind == Kind.HTML && e.name in setOf("h1", "h2", "h3", "h4", "h5", "h6")) {
                            val h = TextKey.collapse(text.substring(before))
                            if (h.isNotEmpty()) heading = h
                        }
                    }
                }
            }
        }
        walk(body, emptyList())
        flush()
        return SanitizedDocument(
            x.toString().toByteArray(Charsets.UTF_8), EpubTextMap(entries, text.toString()), blocks, placeholder, offsets, ids, heading ?: "",
        )
    }

    /** Whitespace runs (`TextKey.isSpaceOrControl`) → one space, trimmed; every output unit maps to a source unit. */
    private fun collapse(units: CharSequence, offsets: List<Int>): Pair<String, List<Int>> {
        val out = StringBuilder()
        val map = ArrayList<Int>()
        var pending: Int? = null
        var i = 0
        while (i < units.length) {
            val u = units[i]
            val o = offsets[i]
            var n = 1
            val scalar: Int? = if (Character.isHighSurrogate(u) && i + 1 < units.length && Character.isLowSurrogate(units[i + 1])) {
                n = 2
                Character.toCodePoint(u, units[i + 1])
            } else if (Character.isSurrogate(u)) {
                null
            } else {
                u.code
            }
            if (scalar != null && TextKey.isSpaceOrControl(scalar)) {
                if (pending == null && out.isNotEmpty()) pending = o
                i += n
                continue
            }
            pending?.let { out.append(' '); map.add(it); pending = null }
            for (k in 0 until n) { out.append(units[i + k]); map.add(offsets[i + k]) }
            i += n
        }
        return out.toString() to map
    }

    private val voidHTML = setOf("br", "hr", "img", "col", "source", "track", "wbr", "link", "meta")

    private fun serialize(n: Node, parent: Kind, x: StringBuilder) {
        when (n) {
            is Node.Txt -> x.append(escape(n.text, false))
            is Node.El -> {
                val e = n.e
                x.append('<').append(e.name)
                if (e.kind != parent) x.append(" xmlns=\"${namespaces[e.kind]}\"")
                for ((k, v) in e.attributes) x.append(" $k=\"${escape(v, true)}\"")
                if (e.children.isEmpty()) { x.append("/>"); return }
                x.append('>')
                for (c in e.children) serialize(c, e.kind, x)
                x.append("</").append(e.name).append('>')
            }
        }
    }

    private fun escape(s: String, attribute: Boolean): String {
        val out = StringBuilder(s.length + 8)
        for (c in s) {
            when {
                c == '&' -> out.append("&amp;")
                c == '<' -> out.append("&lt;")
                c == '>' -> out.append("&gt;")
                c == '"' && attribute -> out.append("&quot;")
                c == '\t' && attribute -> out.append("&#9;")
                c == '\n' && attribute -> out.append("&#10;")
                c == '\r' -> out.append("&#13;")
                else -> out.append(c)
            }
        }
        return out.toString()
    }

    /** A standalone SVG manifest item sanitized (Swift `sanitizeSVG`); empty when it does not parse or is not SVG. */
    fun sanitizeSVG(data: ByteArray, href: String, manifest: Set<String>?): ByteArray {
        val root = runCatching { XmlReader.parse(data, "SVG") }.getOrNull()
            ?: runCatching { XmlReader.parse(recover(data), "SVG") }.getOrNull()
            ?: return ByteArray(0)
        if (root.namespace != SVG_NS || root.localName != "svg") return ByteArray(0)
        val ctx = Context(Paths.deletingLastPathComponent(href), manifest)
        val nodes = sanitizeChildren(listOf(XmlNode.Element(root)), ctx, inBody = false)
        val x = StringBuilder("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
        for (n in nodes) {
            val e = (n as? Node.El)?.e ?: continue
            e.attributes.add(0, "xmlns:xlink" to XLINK_NS)
            serialize(n, Kind.HTML, x)
        }
        return x.toString().toByteArray(Charsets.UTF_8)
    }

    // MARK: Recovery pass (D25)

    private val voidRecovery = setOf("area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr")
    private val rawText = setOf("script", "style")

    /** Rewrites malformed XHTML into well-formed XML (D25, identical in both cores; see the Swift doc). */
    fun recover(data: ByteArray): ByteArray {
        val b = if (data.size >= 3 && (data[0].toInt() and 0xFF) == 0xEF && (data[1].toInt() and 0xFF) == 0xBB && (data[2].toInt() and 0xFF) == 0xBF) {
            data.copyOfRange(3, data.size)
        } else {
            data
        }
        val out = java.io.ByteArrayOutputStream(b.size + 64)
        val stack = ArrayList<String>()
        // Open-element counts (exact and lowercased) make an end tag that matches nothing O(1) (Swift `recover`).
        val exactOpen = HashMap<String, Int>()
        val lowerOpen = HashMap<String, Int>()
        fun push(name: String) {
            stack.add(name)
            exactOpen[name] = (exactOpen[name] ?: 0) + 1
            lowerOpen[lower(name)] = (lowerOpen[lower(name)] ?: 0) + 1
        }
        fun pop(): String {
            val name = stack.removeAt(stack.size - 1)
            exactOpen[name] = (exactOpen[name] ?: 1) - 1
            lowerOpen[lower(name)] = (lowerOpen[lower(name)] ?: 1) - 1
            return name
        }
        var rootDone = false
        var i = 0
        val n = b.size
        fun u(k: Int) = b[k].toInt() and 0xFF
        fun utf8(s: String) = s.toByteArray(Charsets.UTF_8)
        fun starts(s: String, k: Int): Boolean {
            val w = utf8(s)
            if (k + w.size > n) return false
            for (j in w.indices) if (b[k + j] != w[j]) return false
            return true
        }
        fun startsCI(s: String, k: Int): Boolean {
            val w = utf8(s)
            if (k + w.size > n) return false
            for (j in w.indices) if (lowerASCII(u(k + j)) != (w[j].toInt() and 0xFF)) return false
            return true
        }
        fun find(s: String, from: Int): Int? {
            var j = from
            while (j < n) { if (starts(s, j)) return j; j++ }
            return null
        }
        fun indexOf(byte: Int, from: Int): Int? {
            for (j in from until n) if (u(j) == byte) return j
            return null
        }
        fun emit(s: String) { if (stack.isNotEmpty() || !rootDone) out.write(utf8(s)) }
        fun isNameStart(c: Int) = c in 0x41..0x5A || c in 0x61..0x7A || c == 0x5F || c == 0x3A || c >= 0x80
        fun isSpace(c: Int) = c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C
        fun isNameChar(c: Int) = isNameStart(c) || c in 0x30..0x39 || c == 0x2D || c == 0x2E
        fun tagNameEnd(k: Int): Int? {
            if (k >= n || !isNameStart(u(k))) return null
            var e = k
            while (e < n && isNameChar(u(e))) e++
            if (!(e == n || isSpace(u(e)) || u(e) == 0x3E || u(e) == 0x2F)) return null
            return e
        }
        var textStart = 0
        fun flushText(end: Int) {
            if (end > textStart && stack.isNotEmpty()) out.write(escapeText(b, textStart, end))
        }
        while (i < n) {
            if (u(i) != 0x3C) { i++; continue }
            flushText(i)
            if (starts("<!--", i)) {
                i = find("-->", i + 4)?.let { it + 3 } ?: n
            } else if (starts("<![CDATA[", i)) {
                val end = find("]]>", i + 9) ?: n
                if (stack.isNotEmpty()) { out.write(utf8("<![CDATA[")); out.write(b, i + 9, end - (i + 9)); out.write(utf8("]]>")) }
                i = minOf(n, end + 3)
            } else if (i + 1 < n && (u(i + 1) == 0x21 || u(i + 1) == 0x3F)) {
                i = indexOf(0x3E, i)?.let { it + 1 } ?: n
            } else if (i + 2 < n && u(i + 1) == 0x2F && isNameStart(u(i + 2))) {
                var k = i + 2
                val s = k
                while (k < n && isNameChar(u(k))) k++
                val name = Utf8.decode(b, s, k)
                i = indexOf(0x3E, k)?.let { it + 1 } ?: n
                val lname = lower(name)
                val m = when {
                    (exactOpen[name] ?: 0) > 0 -> stack.lastIndexOf(name).takeIf { it >= 0 }
                    (lowerOpen[lname] ?: 0) > 0 -> stack.indexOfLast { lower(it) == lname }.takeIf { it >= 0 }
                    else -> null
                }
                if (m != null) {
                    while (stack.size > m) out.write(utf8("</${pop()}>"))
                    if (stack.isEmpty()) rootDone = true
                }
            } else {
                val nameEnd = tagNameEnd(i + 1)
                if (nameEnd != null) {
                    var k: Int = nameEnd
                    val name = Utf8.decode(b, i + 1, k)
                    val attrs = ArrayList<Pair<String, String>>()
                    val attrNames = HashSet<String>()
                    var selfClosing = false
                    while (k < n) {
                        while (k < n && isSpace(u(k))) k++
                        if (k >= n) break
                        if (u(k) == 0x3E) { k++; break }
                        if (u(k) == 0x2F) {
                            if (k + 1 < n && u(k + 1) == 0x3E) { selfClosing = true; k += 2; break }
                            k++
                            continue
                        }
                        val a = k
                        while (k < n && !isSpace(u(k)) && u(k) != 0x3E && u(k) != 0x3D && !(u(k) == 0x2F && k + 1 < n && u(k + 1) == 0x3E)) k++
                        if (k == a) { k++; continue }
                        val an = Utf8.decode(b, a, k)
                        while (k < n && isSpace(u(k))) k++
                        var value = an
                        if (k < n && u(k) == 0x3D) {
                            k++
                            while (k < n && isSpace(u(k))) k++
                            if (k < n && (u(k) == 0x22 || u(k) == 0x27)) {
                                val q = u(k)
                                val v = k + 1
                                k = indexOf(q, v) ?: n
                                value = Utf8.decode(b, v, k)
                                if (k < n) k++
                            } else {
                                val v = k
                                while (k < n && !isSpace(u(k)) && u(k) != 0x3E) k++
                                value = Utf8.decode(b, v, k)
                            }
                        }
                        val anBytes = utf8(an)
                        val validName = isNameStart(if (anBytes.isEmpty()) 0 else anBytes[0].toInt() and 0xFF) &&
                            anBytes.all { isNameChar(it.toInt() and 0xFF) }
                        if (validName && attrNames.add(an)) {
                            // More attributes than the strict parser accepts: its parse of the output would fail anyway.
                            if (attrs.size >= XmlReader.MAX_ATTRIBUTES) return ByteArray(0)
                            attrs.add(an to value)
                        }
                    }
                    i = k
                    if (!rootDone) {
                        val tag = StringBuilder("<").append(name)
                        for ((an, v) in attrs) {
                            val vb = utf8(v)
                            tag.append(" $an=\"").append(Utf8.decode(escapeAttribute(vb), 0, escapeAttribute(vb).size)).append("\"")
                        }
                        val lowerName = lower(name)
                        if (selfClosing || lowerName in voidRecovery) {
                            if (stack.isNotEmpty()) emit("$tag/>")
                        } else if (lowerName in rawText) {
                            var end = i
                            while (end < n && !(u(end) == 0x3C && end + 1 < n && u(end + 1) == 0x2F && startsCI("</$lowerName", end))) end++
                            if (stack.isNotEmpty()) {
                                emit("$tag>")
                                out.write(escapeRaw(b, i, end))
                                emit("</$name>")
                            }
                            i = indexOf(0x3E, end)?.let { it + 1 } ?: n
                        } else {
                            // Deeper than the strict parser accepts: its parse of the output would fail anyway.
                            if (stack.size > XmlReader.MAX_DEPTH) return ByteArray(0)
                            emit("$tag>")
                            push(name)
                        }
                    }
                } else {
                    if (stack.isNotEmpty()) out.write(utf8("&lt;"))
                    i++
                }
            }
            textStart = i
        }
        flushText(n)
        while (stack.isNotEmpty()) out.write(utf8("</${stack.removeAt(stack.size - 1)}>"))
        return out.toByteArray()
    }

    private fun lowerASCII(c: Int) = if (c in 0x41..0x5A) c + 32 else c

    /** Text with references fixed (Swift `escapeText`). */
    private fun escapeText(b: ByteArray, from: Int, to: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream(to - from)
        fun w(s: String) = out.write(s.toByteArray(Charsets.UTF_8))
        var k = from
        while (k < to) {
            val c = b[k].toInt() and 0xFF
            if (c == 0x26) {
                var semi = -1
                for (j in k until minOf(to, k + 40)) if (b[j].toInt() == 0x3B) { semi = j; break }
                if (semi > k + 1) {
                    val ref = Utf8.decode(b, k + 1, semi)
                    if (ref.startsWith("#")) {
                        val hex = ref.startsWith("#x") || ref.startsWith("#X")
                        val v = XmlReader.parseUInt32(ref.substring(if (hex) 2 else 1), if (hex) 16 else 10)
                        if (v != null && (v == 0x9L || v == 0xAL || v == 0xDL || v in 0x20..0xD7FF || v in 0xE000..0xFFFD || v in 0x10000..0x10FFFF)) {
                            out.write(b, k, semi + 1 - k); k = semi + 1; continue
                        }
                    } else if (ref in setOf("amp", "lt", "gt", "quot", "apos")) {
                        out.write(b, k, semi + 1 - k); k = semi + 1; continue
                    } else {
                        val v = XmlReader.entities[ref]
                        if (v != null) {
                            var q = 0
                            while (q < v.length) {
                                val cp = v.codePointAt(q)
                                q += Character.charCount(cp)
                                when (cp) {
                                    '<'.code -> w("&lt;")
                                    '&'.code -> w("&amp;")
                                    else -> w(String(Character.toChars(cp)))
                                }
                            }
                            k = semi + 1
                            continue
                        }
                    }
                }
                w("&amp;")
            } else if (c == 0x3C) {
                w("&lt;")
            } else if (c == 0x3E) {
                w("&gt;")
            } else {
                out.write(c)
            }
            k++
        }
        return out.toByteArray()
    }

    private fun escapeAttribute(bytes: ByteArray): ByteArray {
        val t = escapeText(bytes, 0, bytes.size)
        val out = java.io.ByteArrayOutputStream(t.size)
        for (x in t) if (x.toInt() == 0x22) out.write("&quot;".toByteArray()) else out.write(x.toInt())
        return out.toByteArray()
    }

    private fun escapeRaw(b: ByteArray, from: Int, to: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream(to - from)
        for (k in from until to) {
            when (val c = b[k].toInt() and 0xFF) {
                0x26 -> out.write("&amp;".toByteArray())
                0x3C -> out.write("&lt;".toByteArray())
                0x3E -> out.write("&gt;".toByteArray())
                else -> out.write(c)
            }
        }
        return out.toByteArray()
    }
}

/** EPUB creator names (Swift `EPUBAuthors`; `epub.authorNames`). */
object EpubAuthors {
    private val suffixes = setOf("jr", "jr.", "sr", "sr.", "ii", "iii", "iv", "phd", "ph.d.", "md", "m.d.", "hijo")

    fun names(raw: String): List<String> =
        AuthorList.outside(TextKey.collapse(raw), ";").map { MetadataRules.cleanAuthor(it) }.filter { it.isNotEmpty() }.map(::displayForm)

    internal fun displayForm(name: String): String {
        val parts = name.split(",")
        if (parts.size != 2) return name
        val last = TextKey.collapse(parts[0])
        val first = TextKey.collapse(parts[1])
        val lw = AuthorList.words(last).size
        val fw = AuthorList.words(first).size
        if (lw < 1 || fw < 1 || lw > 3 || fw > 3 || !(lw == 1 || fw == 1) || TextKey.lower(first) in suffixes ||
            name.contains("(") || name.contains("[")) return name
        return "$first $last"
    }
}
