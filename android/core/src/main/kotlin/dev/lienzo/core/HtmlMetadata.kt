package dev.lienzo.core

import java.nio.ByteBuffer
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction

// Link previews read a few things out of HTML pages: meta tags, the title, the first <h1>, <link> icons, a meta
// refresh and the first large image of the article. Port of LienzoCore's HTMLMetadata.swift: the scanner is small
// and fully specified (docs/CORE_API.md § 15) so both platforms give identical results; it is not an HTML parser.

/**
 * Swift's `split(separator:maxSplits:omittingEmptySubsequences: true)`: empty pieces are dropped and do not count
 * towards [maxSplits]; the rest of the string after the last split is one piece.
 */
internal fun swiftSplit(s: String, maxSplits: Int = Int.MAX_VALUE, isSeparator: (Char) -> Boolean): List<String> {
    val result = ArrayList<String>()
    var start = 0
    var i = 0
    while (i < s.length) {
        if (isSeparator(s[i])) {
            val appended = if (start == i) false else { result.add(s.substring(start, i)); true }
            i++
            start = i
            if (appended && result.size == maxSplits) break
            continue
        }
        i++
    }
    if (start != s.length) result.add(s.substring(start))
    return result
}

/** Whitespace and entity rules shared by every text value a link preview stores (port of `HTMLText`). */
object HtmlText {
    /**
     * Whitespace for collapsing: ASCII whitespace (space, \t, \n, \v, \f, \r), U+0085, U+00A0, U+1680,
     * U+2000…U+200A, U+2028, U+2029, U+202F, U+205F, U+3000.
     */
    fun isSpace(cp: Int): Boolean = when (cp) {
        in 0x09..0x0D, 0x20, 0x85, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 -> true
        else -> false
    }

    /** Collapses runs of whitespace to one space and trims both ends. */
    fun collapse(s: String): String {
        val out = StringBuilder(s.length)
        var pendingSpace = false
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            if (isSpace(cp)) {
                pendingSpace = out.isNotEmpty()
            } else {
                if (pendingSpace) { out.append(' '); pendingSpace = false }
                out.appendCodePoint(cp)
            }
            i += Character.charCount(cp)
        }
        return out.toString()
    }

    /** Collapsed text cut to [max] Unicode scalars (the last one replaced by `…` when cut); null when empty. */
    fun clean(s: String?, max: Int): String? {
        if (s == null) return null
        val c = collapse(s)
        if (c.isEmpty()) return null
        val count = c.codePointCount(0, c.length)
        if (count <= max) return c
        var end = c.offsetByCodePoints(0, max - 1)
        while (end > 0) {
            val last = c.codePointBefore(end)
            if (!isSpace(last)) break
            end -= Character.charCount(last)
        }
        return c.substring(0, end) + "…"
    }

    /** Named entities decoded by [decodeEntities] (case-sensitive; a `;` is required). */
    val namedEntities: Map<String, String> = mapOf(
        "amp" to "&", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'", "nbsp" to " ", "ensp" to " ",
        "emsp" to " ", "thinsp" to " ", "zwnj" to "‌", "zwj" to "‍", "shy" to "­",
        "ndash" to "–", "mdash" to "—", "hellip" to "…", "laquo" to "«", "raquo" to "»", "lsaquo" to "‹", "rsaquo" to "›",
        "lsquo" to "‘", "rsquo" to "’", "sbquo" to "‚", "ldquo" to "“", "rdquo" to "”", "bdquo" to "„", "bull" to "•",
        "middot" to "·", "copy" to "©", "reg" to "®", "trade" to "™", "deg" to "°", "plusmn" to "±", "times" to "×",
        "divide" to "÷", "euro" to "€", "pound" to "£", "yen" to "¥", "cent" to "¢", "sect" to "§", "para" to "¶",
        "iexcl" to "¡", "iquest" to "¿", "ordf" to "ª", "ordm" to "º", "sup1" to "¹", "sup2" to "²", "sup3" to "³",
        "frac12" to "½", "frac14" to "¼", "frac34" to "¾", "micro" to "µ", "dagger" to "†", "Dagger" to "‡", "permil" to "‰",
        "prime" to "′", "Prime" to "″",
        "Agrave" to "À", "Aacute" to "Á", "Acirc" to "Â", "Atilde" to "Ã", "Auml" to "Ä", "Aring" to "Å", "AElig" to "Æ",
        "Ccedil" to "Ç", "Egrave" to "È", "Eacute" to "É", "Ecirc" to "Ê", "Euml" to "Ë", "Igrave" to "Ì", "Iacute" to "Í",
        "Icirc" to "Î", "Iuml" to "Ï", "ETH" to "Ð", "Ntilde" to "Ñ", "Ograve" to "Ò", "Oacute" to "Ó", "Ocirc" to "Ô",
        "Otilde" to "Õ", "Ouml" to "Ö", "Oslash" to "Ø", "Ugrave" to "Ù", "Uacute" to "Ú", "Ucirc" to "Û", "Uuml" to "Ü",
        "Yacute" to "Ý", "THORN" to "Þ", "szlig" to "ß", "agrave" to "à", "aacute" to "á", "acirc" to "â", "atilde" to "ã",
        "auml" to "ä", "aring" to "å", "aelig" to "æ", "ccedil" to "ç", "egrave" to "è", "eacute" to "é", "ecirc" to "ê",
        "euml" to "ë", "igrave" to "ì", "iacute" to "í", "icirc" to "î", "iuml" to "ï", "eth" to "ð", "ntilde" to "ñ",
        "ograve" to "ò", "oacute" to "ó", "ocirc" to "ô", "otilde" to "õ", "ouml" to "ö", "oslash" to "ø", "ugrave" to "ù",
        "uacute" to "ú", "ucirc" to "û", "uuml" to "ü", "yacute" to "ý", "thorn" to "þ", "yuml" to "ÿ", "OElig" to "Œ",
        "oelig" to "œ", "Scaron" to "Š", "scaron" to "š", "Yuml" to "Ÿ",
    )

    /** Numeric references 128…159 mean their windows-1252 character (as in browsers). */
    private val c1Remap: Map<Long, Long> = mapOf(
        0x80L to 0x20AC, 0x82L to 0x201A, 0x83L to 0x0192, 0x84L to 0x201E, 0x85L to 0x2026, 0x86L to 0x2020, 0x87L to 0x2021,
        0x88L to 0x02C6, 0x89L to 0x2030, 0x8AL to 0x0160, 0x8BL to 0x2039, 0x8CL to 0x0152, 0x8EL to 0x017D, 0x91L to 0x2018,
        0x92L to 0x2019, 0x93L to 0x201C, 0x94L to 0x201D, 0x95L to 0x2022, 0x96L to 0x2013, 0x97L to 0x2014, 0x98L to 0x02DC,
        0x99L to 0x2122, 0x9AL to 0x0161, 0x9BL to 0x203A, 0x9CL to 0x0153, 0x9EL to 0x017E, 0x9FL to 0x0178,
    )

    /**
     * Decodes `&name;` (see [namedEntities]), `&#ddd;` and `&#xhh;`. The `;` must be within the first 12 characters
     * starting at `&`. Unknown names, code points 0, above U+10FFFF or surrogates stay literal.
     */
    fun decodeEntities(s: String): String {
        if (!s.contains('&')) return s
        val out = StringBuilder(s.length)
        var i = 0
        while (i < s.length) {
            if (s[i] == '&') {
                val window = minOf(s.length, i + 12)
                val semi = s.indexOf(';', i).takeIf { it in i until window }
                if (semi != null) {
                    val name = s.substring(i + 1, semi)
                    val named = namedEntities[name]
                    if (named != null) {
                        out.append(named); i = semi + 1; continue
                    }
                    if (name.startsWith("#")) {
                        val num = name.substring(1)
                        val isHex = num.startsWith("x") || num.startsWith("X")
                        val digits = if (isHex) num.substring(1) else num
                        if (digits.isNotEmpty() && digits.all { if (isHex) it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' else it in '0'..'9' }) {
                            // UInt32: values past 2^32 - 1 do not parse.
                            var code = digits.toLongOrNull(if (isHex) 16 else 10)?.takeIf { it <= 0xFFFF_FFFFL }
                            if (code != null) {
                                code = c1Remap[code] ?: code
                                if (code != 0L && code <= 0x10FFFF && code !in 0xD800L..0xDFFFL) {
                                    out.appendCodePoint(code.toInt()); i = semi + 1; continue
                                }
                            }
                        }
                    }
                }
            }
            out.append(s[i])
            i++
        }
        return out.toString()
    }
}

/** Minimal HTML tokenizer over the UTF-8 bytes of a decoded page (see [HtmlMetadata.parse]). */
internal object HtmlScanner {
    sealed class Token {
        /** Start or end tag; attribute names lowercased, values entity-decoded, first occurrence wins. */
        class Tag(val name: String, val attrs: Map<String, String>, val isEnd: Boolean) : Token()
        /** Text between tags (entity-decoded), and the whole content of `<title>` / `<textarea>`. */
        class Text(val text: String) : Token()
    }

    fun isAsciiSpace(b: Int): Boolean = b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D
    private fun isAsciiLetter(b: Int): Boolean = b in 0x41..0x5A || b in 0x61..0x7A
    private fun lower(b: Int): Int = if (b in 0x41..0x5A) b + 32 else b

    /** Index of `needle` (ASCII, lowercase, matched case-insensitively) at or after `from`, or -1. */
    fun find(needle: ByteArray, b: ByteArray, from: Int): Int {
        if (needle.isEmpty() || b.size < needle.size) return -1
        var i = from
        val last = b.size - needle.size
        while (i <= last) {
            var k = 0
            while (k < needle.size && lower(b[i + k].toInt() and 0xFF) == needle[k].toInt()) k++
            if (k == needle.size) return i
            i++
        }
        return -1
    }

    /**
     * Calls `emit` for every token of `html`.
     * - `<!-- … -->` comments, `<!…>` and `<?…>` are skipped.
     * - `<` not followed by a letter (or `/` + letter) is text.
     * - Tag names: up to whitespace, `/` or `>`, lowercased. Attributes: name up to whitespace, `=`, `>` or `/`;
     *   value double- or single-quoted (to the matching quote) or unquoted (to whitespace or `>`).
     * - `<script>` and `<style>` content is skipped up to `</script` / `</style` (case-insensitive);
     *   `<title>` and `<textarea>` content is one text token up to its end tag.
     */
    fun scan(html: String, emit: (Token) -> Unit) {
        val b = html.toByteArray(Charsets.UTF_8)
        val n = b.size
        fun at(i: Int) = b[i].toInt() and 0xFF
        fun str(from: Int, to: Int) = String(b, from, to - from, Charsets.UTF_8)
        fun lowerStr(from: Int, to: Int): String {
            val c = ByteArray(to - from) { lower(at(from + it)).toByte() }
            return String(c, Charsets.UTF_8)
        }
        val lt = '<'.code
        var i = 0
        while (i < n) {
            if (at(i) != lt) {
                var j = i
                while (j < n && at(j) != lt) j++
                emit(Token.Text(HtmlText.decodeEntities(str(i, j))))
                i = j
                continue
            }
            if (i + 3 < n && at(i + 1) == '!'.code && at(i + 2) == '-'.code && at(i + 3) == '-'.code) {
                val end = find("-->".toByteArray(), b, i + 4)
                i = if (end >= 0) end + 3 else n
                continue
            }
            if (i + 1 < n && (at(i + 1) == '!'.code || at(i + 1) == '?'.code)) {
                var j = i + 2
                while (j < n && at(j) != '>'.code) j++
                i = minOf(n, j + 1)
                continue
            }
            var j = i + 1
            var isEnd = false
            if (j < n && at(j) == '/'.code) { isEnd = true; j++ }
            if (!(j < n && isAsciiLetter(at(j)))) {
                emit(Token.Text("<"))
                i++
                continue
            }
            val nameStart = j
            while (j < n && !isAsciiSpace(at(j)) && at(j) != '/'.code && at(j) != '>'.code) j++
            val name = lowerStr(nameStart, j)
            val attrs = LinkedHashMap<String, String>()
            while (j < n) {
                while (j < n && (isAsciiSpace(at(j)) || at(j) == '/'.code)) j++
                if (j >= n) break
                if (at(j) == '>'.code) { j++; break }
                val attrStart = j
                j++ // an attribute name has at least one character (even `=`)
                while (j < n && !isAsciiSpace(at(j)) && at(j) != '='.code && at(j) != '>'.code && at(j) != '/'.code) j++
                val attrName = lowerStr(attrStart, j)
                var k = j
                while (k < n && isAsciiSpace(at(k))) k++
                var value = ""
                if (k < n && at(k) == '='.code) {
                    k++
                    while (k < n && isAsciiSpace(at(k))) k++
                    if (k < n && (at(k) == '"'.code || at(k) == '\''.code)) {
                        val quote = at(k)
                        val vs = k + 1
                        var ve = vs
                        while (ve < n && at(ve) != quote) ve++
                        value = str(vs, ve)
                        k = minOf(n, ve + 1)
                    } else {
                        val vs = k
                        while (k < n && !isAsciiSpace(at(k)) && at(k) != '>'.code) k++
                        value = str(vs, k)
                    }
                    j = k
                }
                if (!isEnd && attrName !in attrs) attrs[attrName] = HtmlText.decodeEntities(value)
            }
            emit(Token.Tag(name, if (isEnd) emptyMap() else attrs, isEnd))
            i = j
            if (!isEnd && (name == "script" || name == "style" || name == "title" || name == "textarea")) {
                val found = find("</$name".toByteArray(Charsets.UTF_8), b, i)
                val close = if (found >= 0) found else n
                if (name == "title" || name == "textarea") emit(Token.Text(HtmlText.decodeEntities(str(i, close))))
                i = close
            }
        }
    }
}

/** What a link preview reads from an HTML page ([HtmlMetadata.parse]; port of `HTMLMetadata`). */
data class HtmlMetadata(
    /** `og:title` → `twitter:title` → `<title>` → first `<h1>` (collapsed, ≤ 300 scalars). */
    val title: String? = null,
    /** `og:description` → `description` → `twitter:description` (collapsed, ≤ 1000 scalars). */
    val summary: String? = null,
    /** `og:site_name` (collapsed); null when absent. */
    val siteName: String? = null,
    /** First of [imageURLs]. */
    val imageURL: String? = null,
    /**
     * Image candidates in the order they are tried, each resolved to an absolute http(s) URL (unresolvable ones dropped,
     * duplicates removed): `og:image`, `og:image:url`, `og:image:secure_url`, `twitter:image`, `twitter:image:src`,
     * `<link rel="image_src">`, first large `<img>` inside `<article>`/`<main>`.
     */
    val imageURLs: List<String> = listOfNotNull(imageURL),
    /**
     * Icon candidates in the order they are tried: `apple-touch-icon(-precomposed)` links (largest `sizes` first),
     * `icon` links that are not SVG (largest first), then `/favicon.ico` of the page's origin.
     */
    val iconURLs: List<String> = emptyList(),
    /** Target of `<meta http-equiv="refresh" content="N; url=…">` (absolute), if any. */
    val refreshURL: String? = null,
    /** Charset declared by `<meta charset>` / `<meta http-equiv="content-type">` (lowercased label). */
    val declaredCharset: String? = null,
    /** `citation_title` (scholarly pages, arXiv). */
    val citationTitle: String? = null,
    /** Every `citation_author` value, in order. */
    val citationAuthors: List<String> = emptyList(),
    /** True when the page has `og:title` or `og:image`. */
    val hasOpenGraph: Boolean = false,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "title" to title, "summary" to summary, "siteName" to siteName, "imageURL" to imageURL, "imageURLs" to imageURLs,
        "iconURLs" to iconURLs,
        "refreshURL" to refreshURL, "declaredCharset" to declaredCharset, "citationTitle" to citationTitle,
        "citationAuthors" to citationAuthors, "hasOpenGraph" to hasOpenGraph,
    )

    companion object {
        /** Maximum Unicode scalars of a title / summary. */
        const val MAX_TITLE = 300
        const val MAX_SUMMARY = 1000

        private class Icon(val href: String, val size: Long)

        /**
         * Parses `html`; relative URLs resolve against `baseURL` (the page's final URL).
         *
         * Meta tags anywhere in the document count: key = `property` → `name` → `itemprop` (lowercased, collapsed),
         * value = `content` (entity-decoded, collapsed; empty values ignored); the first value of a key wins
         * (`citation_author` collects all). An `<img>` qualifies for the article image when it is inside an open
         * `<article>` or `<main>`, its `src` (else `data-src`) is not a `data:` URL nor `.svg`, and its `width` /
         * `height` attributes, when they are plain integers, are ≥ 200 / ≥ 100. `<title>` inside `<svg>` is ignored,
         * and so is an `<h1>` inside `<noscript>` (the "JavaScript is disabled" notice of challenge pages).
         */
        fun parse(html: String, baseURL: String?): HtmlMetadata {
            val metas = HashMap<String, String>()
            val authors = ArrayList<String>()
            var titleTag: String? = null
            var h1: String? = null
            var h1Buffer: StringBuilder? = null
            var svgDepth = 0
            var noscriptDepth = 0
            var contentDepth = 0
            var articleImage: String? = null
            var imageSrc: String? = null
            val touchIcons = ArrayList<Icon>()
            val icons = ArrayList<Icon>()
            var refresh: String? = null
            var charset: String? = null
            var pendingTitle = false

            HtmlScanner.scan(html) { token ->
                when (token) {
                    is HtmlScanner.Token.Text -> {
                        if (pendingTitle) {
                            // The text right after a `<title>` tag is its whole content.
                            titleTag = HtmlText.clean(token.text, MAX_TITLE)
                            pendingTitle = false
                        } else {
                            h1Buffer?.append(token.text)
                        }
                    }
                    is HtmlScanner.Token.Tag -> {
                        val name = token.name
                        val attrs = token.attrs
                        val isEnd = token.isEnd
                        pendingTitle = name == "title" && !isEnd && svgDepth == 0 && titleTag == null
                        when {
                            name == "svg" -> svgDepth = maxOf(0, svgDepth + if (isEnd) -1 else 1)
                            name == "noscript" -> noscriptDepth = maxOf(0, noscriptDepth + if (isEnd) -1 else 1)
                            name == "article" || name == "main" -> contentDepth = maxOf(0, contentDepth + if (isEnd) -1 else 1)
                            name == "h1" -> {
                                if (isEnd) {
                                    val buf = h1Buffer
                                    if (buf != null && h1 == null) HtmlText.clean(buf.toString(), MAX_TITLE)?.let { h1 = it }
                                    h1Buffer = null
                                } else if (h1 == null && noscriptDepth == 0) {
                                    h1Buffer = StringBuilder()
                                }
                            }
                            name == "meta" && !isEnd -> run meta@{
                                val equiv = attrs["http-equiv"]?.let { swiftLowercase(it.trimSwiftWhitespace()) }
                                val equivContent = attrs["content"]
                                if (equiv != null && equivContent != null) {
                                    if (equiv == "refresh" && refresh == null) refresh = parseRefresh(equivContent)
                                    if (equiv == "content-type" && charset == null) charset = HtmlCharset.charsetParameter(equivContent)
                                }
                                if (charset == null) {
                                    attrs["charset"]?.let { c ->
                                        val label = HtmlCharset.cleanLabel(c)
                                        if (label.isNotEmpty()) charset = label
                                    }
                                }
                                val rawKey = attrs["property"] ?: attrs["name"] ?: attrs["itemprop"] ?: return@meta
                                val content = attrs["content"] ?: return@meta
                                val key = swiftLowercase(HtmlText.collapse(rawKey))
                                if (key.isEmpty()) return@meta
                                val value = HtmlText.clean(content, Int.MAX_VALUE) ?: return@meta
                                if (key == "citation_author") authors.add(value)
                                if (key !in metas) metas[key] = value
                            }
                            name == "link" && !isEnd -> run link@{
                                val href = attrs["href"]?.let { HtmlText.collapse(it) }
                                if (href.isNullOrEmpty()) return@link
                                val rels = swiftSplit(swiftLowercase(attrs["rel"] ?: "")) {
                                    it == ' ' || it == '\t' || it == '\n' || it == '\r' || it == '\u000C'
                                }
                                val size = largestSize(attrs["sizes"])
                                if ("image_src" in rels && imageSrc == null) imageSrc = href
                                if ("apple-touch-icon" in rels || "apple-touch-icon-precomposed" in rels) {
                                    touchIcons.add(Icon(href, size))
                                } else if ("icon" in rels) {
                                    val type = swiftLowercase(attrs["type"] ?: "")
                                    if (!type.contains("svg") && !isSvgPath(href)) icons.add(Icon(href, size))
                                }
                            }
                            name == "img" && !isEnd -> run img@{
                                if (contentDepth <= 0 || articleImage != null) return@img
                                var src = attrs["src"]?.let { HtmlText.collapse(it) } ?: ""
                                if (src.isEmpty() || swiftLowercase(src).startsWith("data:")) {
                                    src = attrs["data-src"]?.let { HtmlText.collapse(it) } ?: ""
                                }
                                if (src.isEmpty() || swiftLowercase(src).startsWith("data:") || isSvgPath(src)) return@img
                                val w = attrs["width"]?.let { swiftInt(it.trimSwiftWhitespace()) }
                                if (w != null && w < 200) return@img
                                val h = attrs["height"]?.let { swiftInt(it.trimSwiftWhitespace()) }
                                if (h != null && h < 100) return@img
                                articleImage = src
                            }
                        }
                    }
                }
            }
            fun resolve(raw: String?): String? = raw?.let { URLTools.resolve(it, baseURL) }
            val titleSource = listOf(metas["og:title"], metas["twitter:title"], titleTag, h1).firstOrNull { HtmlText.clean(it, MAX_TITLE) != null }
            val title = HtmlText.clean(titleSource, MAX_TITLE)
            val summary = listOf(metas["og:description"], metas["description"], metas["twitter:description"])
                .firstNotNullOfOrNull { HtmlText.clean(it, MAX_SUMMARY) }
                // A description that only repeats the title (Amazon: og:description = og:title) would show the text twice.
                ?.takeIf { it != HtmlText.clean(titleSource, MAX_SUMMARY) }
            val imageURLs = ArrayList<String>()
            for (candidate in listOf(
                metas["og:image"], metas["og:image:url"], metas["og:image:secure_url"], metas["twitter:image"],
                metas["twitter:image:src"], imageSrc, articleImage,
            )) {
                val u = resolve(candidate)
                if (u != null && u !in imageURLs) imageURLs.add(u)
            }
            val iconURLs = ArrayList<String>()
            fun addIcon(u: String?) { if (u != null && u !in iconURLs) iconURLs.add(u) }
            for (i in stableSortedBySize(touchIcons)) addIcon(resolve(i))
            for (i in stableSortedBySize(icons)) addIcon(resolve(i))
            baseURL?.let { URLTools.origin(it) }?.let { addIcon("$it/favicon.ico") }
            return HtmlMetadata(
                title = title,
                summary = summary,
                siteName = HtmlText.clean(metas["og:site_name"], MAX_TITLE),
                imageURL = imageURLs.firstOrNull(),
                imageURLs = imageURLs,
                iconURLs = iconURLs,
                refreshURL = resolve(refresh),
                declaredCharset = charset,
                citationTitle = HtmlText.clean(metas["citation_title"], MAX_TITLE),
                citationAuthors = authors,
                hasOpenGraph = metas["og:title"] != null || metas["og:image"] != null,
            )
        }

        /** Swift `Int(String)`: optional sign then ASCII digits only, 64-bit. */
        internal fun swiftInt(s: String): Long? {
            if (s.isEmpty()) return null
            val digits = if (s[0] == '+' || s[0] == '-') s.substring(1) else s
            if (digits.isEmpty() || !digits.all { it in '0'..'9' }) return null
            return s.removePrefix("+").toLongOrNull()
        }

        /** `sizes="32x32 16x16"` → 32 (largest width; `any` or garbage → 0). */
        internal fun largestSize(sizes: String?): Long {
            if (sizes == null) return 0
            var best = 0L
            for (token in swiftSplit(swiftLowercase(sizes)) { it == ' ' }) {
                val parts = swiftSplit(token) { it == 'x' }
                if (parts.size == 2) {
                    val w = swiftInt(parts[0])
                    if (w != null && swiftInt(parts[1]) != null) best = maxOf(best, w)
                }
            }
            return best
        }

        private fun stableSortedBySize(list: List<Icon>): List<String> =
            list.withIndex().sortedWith { a, b ->
                if (a.value.size != b.value.size) b.value.size.compareTo(a.value.size) else a.index.compareTo(b.index)
            }.map { it.value.href }

        internal fun isSvgPath(href: String): Boolean {
            val path = swiftSplit(href, maxSplits = 1) { it == '?' }.firstOrNull() ?: href
            return swiftLowercase(path).endsWith(".svg")
        }

        /** `"0; url=/x"`, `"0;URL='x'"`, `"5, url=x"` → `x`; no URL → null. */
        internal fun parseRefresh(content: String): String? {
            val sep = content.indexOfFirst { it == ';' || it == ',' }
            if (sep < 0) return null
            var rest = content.substring(sep + 1).trimSwiftWhitespaceAndNewlines()
            if (swiftLowercase(rest).startsWith("url")) {
                val afterURL = rest.drop(3).trimSwiftWhitespace()
                if (afterURL.startsWith("=")) rest = afterURL.drop(1).trimSwiftWhitespace()
            }
            val q = rest.firstOrNull()
            if (q == '\'' || q == '"') {
                rest = rest.drop(1)
                val end = rest.indexOf(q)
                if (end >= 0) rest = rest.substring(0, end)
            }
            val url = rest.trimSwiftWhitespaceAndNewlines()
            return url.ifEmpty { null }
        }
    }
}

/**
 * Character set detection and decoding of HTML bodies (port of `HTMLCharset`).
 *
 * Order: byte order mark → `charset` of the Content-Type header → `<meta charset>` / `<meta http-equiv=
 * "content-type">` in the first 4096 bytes → UTF-8 when the bytes are valid UTF-8 (an incomplete sequence at the very
 * end, from a cut body, is allowed) → windows-1252. Labels map to the canonical names of [canonical]; unknown labels
 * are ignored.
 */
object HtmlCharset {
    /** Canonical charset name for a label, or null when unsupported. */
    fun canonical(label: String): String? = when (cleanLabel(label)) {
        "utf-8", "utf8", "unicode-1-1-utf-8" -> "utf-8"
        "utf-16", "utf-16le" -> "utf-16le"
        "utf-16be" -> "utf-16be"
        "windows-1252", "cp1252", "x-cp1252", "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "l1", "us-ascii", "ascii" -> "windows-1252"
        "iso-8859-15", "iso8859-15", "iso_8859-15", "latin-9", "l9" -> "iso-8859-15"
        "iso-8859-2", "iso8859-2", "latin2", "l2" -> "iso-8859-2"
        "windows-1250", "cp1250" -> "windows-1250"
        "windows-1251", "cp1251" -> "windows-1251"
        "koi8-r", "koi8r" -> "koi8-r"
        "shift_jis", "shift-jis", "sjis", "x-sjis", "ms932", "windows-31j", "ms_kanji", "csshiftjis" -> "shift_jis"
        "euc-jp" -> "euc-jp"
        "iso-2022-jp" -> "iso-2022-jp"
        "gb18030", "gbk", "gb2312", "x-gbk", "cp936" -> "gb18030"
        "big5", "big5-hkscs", "x-x-big5" -> "big5"
        "euc-kr", "ks_c_5601-1987", "windows-949" -> "euc-kr"
        else -> null
    }

    /** Lowercased, trimmed (whitespace, newlines and quotes). */
    internal fun cleanLabel(s: String): String =
        swiftLowercase(s.trim { isSwiftWhitespace(it) || isSwiftNewline(it) || it == '"' || it == '\'' })

    /** `charset` parameter of a Content-Type value. */
    fun charsetParameter(contentType: String): String? {
        for (part in swiftSplit(contentType) { it == ';' }.drop(1)) {
            val kv = swiftSplit(part, maxSplits = 1) { it == '=' }
            if (kv.size != 2 || swiftLowercase(kv[0].trimSwiftWhitespace()) != "charset") continue
            val v = cleanLabel(kv[1])
            return v.ifEmpty { null }
        }
        return null
    }

    /** Charset to decode `data` with (canonical name). */
    fun detect(data: ByteArray, headerCharset: String?): String {
        fun at(i: Int) = data[i].toInt() and 0xFF
        if (data.size >= 3 && at(0) == 0xEF && at(1) == 0xBB && at(2) == 0xBF) return "utf-8"
        if (data.size >= 2 && at(0) == 0xFF && at(1) == 0xFE) return "utf-16le"
        if (data.size >= 2 && at(0) == 0xFE && at(1) == 0xFF) return "utf-16be"
        headerCharset?.let { canonical(it) }?.let { return it }
        val head = String(data, 0, minOf(4096, data.size), Charsets.ISO_8859_1) // bytes as Latin-1
        val declared = HtmlMetadata.parse(head, null).declaredCharset
        var c = declared?.let { canonical(it) }
        if (c != null) {
            // A page cannot declare itself UTF-16 in ASCII markup: it is UTF-8 (WHATWG).
            if (c.startsWith("utf-16")) c = "utf-8"
            return c
        }
        return if (isUTF8(data)) "utf-8" else "windows-1252"
    }

    /** True when `data` is valid UTF-8, allowing one incomplete sequence at the very end. */
    fun isUTF8(data: ByteArray): Boolean {
        val n = data.size
        fun b(i: Int) = data[i].toInt() and 0xFF
        var i = 0
        while (i < n) {
            val c = b(i)
            val len = when {
                c < 0x80 -> { i++; continue }
                c in 0xC2..0xDF -> 2
                c in 0xE0..0xEF -> 3
                c in 0xF0..0xF4 -> 4
                else -> return false
            }
            if (i + len > n) {
                // Cut in the middle of a character: fine if what is there is a valid prefix.
                for (k in 1 until n - i) if (b(i + k) and 0xC0 != 0x80) return false
                return true
            }
            for (k in 1 until len) if (b(i + k) and 0xC0 != 0x80) return false
            if (c == 0xE0 && b(i + 1) < 0xA0) return false
            if (c == 0xED && b(i + 1) > 0x9F) return false
            if (c == 0xF0 && b(i + 1) < 0x90) return false
            if (c == 0xF4 && b(i + 1) > 0x8F) return false
            i += len
        }
        return true
    }

    /**
     * Decodes `data` with a canonical charset (BOM dropped). Invalid sequences: UTF-8 is decoded lossily (one U+FFFD
     * per maximal invalid subpart, like Swift); other charsets fall back to windows-1252.
     */
    fun decode(data: ByteArray, charset: String): String {
        var bytes = data
        when (charset) {
            "utf-8" -> {
                if (bytes.size >= 3 && (bytes[0].toInt() and 0xFF) == 0xEF && (bytes[1].toInt() and 0xFF) == 0xBB &&
                    (bytes[2].toInt() and 0xFF) == 0xBF
                ) bytes = bytes.copyOfRange(3, bytes.size)
                return decodeUTF8Lossy(bytes)
            }
            "utf-16le", "utf-16be" -> {
                if (bytes.size >= 2) {
                    val a = bytes[0].toInt() and 0xFF
                    val b = bytes[1].toInt() and 0xFF
                    if ((a == 0xFF && b == 0xFE) || (a == 0xFE && b == 0xFF)) bytes = bytes.copyOfRange(2, bytes.size)
                }
                // Foundation ignores a trailing odd byte.
                if (bytes.size % 2 == 1) bytes = bytes.copyOf(bytes.size - 1)
            }
        }
        if (charset == "windows-1252") return decodeWindows1252(bytes)
        for (name in javaNames(charset)) {
            val cs = runCatching { Charset.forName(name) }.getOrNull() ?: continue
            val decoded = runCatching {
                cs.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes)).toString()
            }.getOrNull()
            if (decoded != null) return decoded
            break
        }
        return decodeWindows1252(bytes)
    }

    /** Java names of a canonical charset (first available wins; the Swift core uses the Apple/IANA equivalents). */
    private fun javaNames(canonical: String): List<String> = when (canonical) {
        "utf-16le" -> listOf("UTF-16LE")
        "utf-16be" -> listOf("UTF-16BE")
        "shift_jis" -> listOf("windows-31j", "Shift_JIS") // CP932, as Apple's DOS Japanese
        "gb18030" -> listOf("GB18030")
        "big5" -> listOf("Big5-HKSCS", "Big5")
        "euc-kr" -> listOf("x-windows-949", "EUC-KR") // CP949, as Apple's DOS Korean
        "iso-8859-15" -> listOf("ISO-8859-15")
        "iso-8859-2" -> listOf("ISO-8859-2")
        "windows-1250" -> listOf("windows-1250")
        "windows-1251" -> listOf("windows-1251")
        "koi8-r" -> listOf("KOI8-R")
        "euc-jp" -> listOf("EUC-JP")
        "iso-2022-jp" -> listOf("ISO-2022-JP")
        else -> emptyList()
    }

    private val cp1252High = intArrayOf(
        0x20AC, -1, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, -1, 0x017D, -1,
        -1, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, -1, 0x017E, 0x0178,
    )

    /**
     * windows-1252 as Foundation decodes it: bytes it leaves undefined (0x81, 0x8D, 0x8F, 0x90, 0x9D) make the whole
     * text fall back to ISO Latin-1.
     */
    fun decodeWindows1252(bytes: ByteArray): String {
        val undefined = bytes.any { (it.toInt() and 0xFF).let { b -> b in 0x80..0x9F && cp1252High[b - 0x80] < 0 } }
        val sb = StringBuilder(bytes.size)
        for (x in bytes) {
            val b = x.toInt() and 0xFF
            sb.append((if (!undefined && b in 0x80..0x9F) cp1252High[b - 0x80] else b).toChar())
        }
        return sb.toString()
    }

    /** UTF-8 with one U+FFFD per maximal invalid subpart (Swift's `String(decoding:as: UTF8.self)`). */
    fun decodeUTF8Lossy(bytes: ByteArray): String {
        val n = bytes.size
        fun b(i: Int) = bytes[i].toInt() and 0xFF
        val sb = StringBuilder(n)
        var i = 0
        while (i < n) {
            val c = b(i)
            if (c < 0x80) { sb.append(c.toChar()); i++; continue }
            val len: Int
            var lo = 0x80
            var hi = 0xBF
            when (c) {
                in 0xC2..0xDF -> len = 2
                0xE0 -> { len = 3; lo = 0xA0 }
                in 0xE1..0xEC, 0xEE, 0xEF -> len = 3
                0xED -> { len = 3; hi = 0x9F }
                0xF0 -> { len = 4; lo = 0x90 }
                in 0xF1..0xF3 -> len = 4
                0xF4 -> { len = 4; hi = 0x8F }
                else -> { sb.append('�'); i++; continue }
            }
            var cp = c and (0xFF shr (len + 1))
            var k = 1
            var ok = true
            while (k < len) {
                if (i + k >= n) { ok = false; break }
                val x = b(i + k)
                val min = if (k == 1) lo else 0x80
                val max = if (k == 1) hi else 0xBF
                if (x < min || x > max) { ok = false; break }
                cp = (cp shl 6) or (x and 0x3F)
                k++
            }
            if (ok) {
                sb.appendCodePoint(cp)
                i += len
            } else {
                sb.append('�')
                i += k
            }
        }
        return sb.toString()
    }
}
