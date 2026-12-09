package dev.lienzo.core

import java.net.URLDecoder
import java.util.regex.Pattern

/**
 * Lenient RFC 3986 split of a URL string, following what Foundation's `URL(string:)`/`URLComponents`
 * accept: a scheme is optional, an authority follows "//", the port must be numeric.
 */
internal class ParsedUrl private constructor(
    val scheme: String?,
    val host: String?,
    val port: String?,
    val path: String,
    val query: String?,
    val fragment: String?,
) {
    /** Query items, percent-decoded (`+` is kept, as `URLComponents.queryItems` does). */
    val queryItems: List<Pair<String, String?>>?
        get() {
            val q = query ?: return null
            if (q.isEmpty()) return emptyList()
            return q.split('&').map { part ->
                val eq = part.indexOf('=')
                if (eq < 0) percentDecode(part) to null else percentDecode(part.substring(0, eq)) to percentDecode(part.substring(eq + 1))
            }
        }

    val lastPathComponent: String get() = path.trimEnd('/').substringAfterLast('/')

    companion object {
        private val schemeRe = Pattern.compile("^([A-Za-z][A-Za-z0-9+.\\-]*):")

        fun parse(s: String): ParsedUrl? {
            if (s.isEmpty() || s.any { it == ' ' || it == '\n' || it == '\t' || it == '\r' }) return null
            var rest = s
            var scheme: String? = null
            val m = schemeRe.matcher(s)
            if (m.find()) {
                scheme = m.group(1)
                rest = s.substring(m.end())
            }
            var fragment: String? = null
            rest.indexOf('#').takeIf { it >= 0 }?.let { fragment = rest.substring(it + 1); rest = rest.substring(0, it) }
            var query: String? = null
            rest.indexOf('?').takeIf { it >= 0 }?.let { query = rest.substring(it + 1); rest = rest.substring(0, it) }
            var host: String? = null
            var port: String? = null
            var path = rest
            if (rest.startsWith("//")) {
                val afterSlashes = rest.substring(2)
                val slash = afterSlashes.indexOf('/')
                val authority = if (slash >= 0) afterSlashes.substring(0, slash) else afterSlashes
                path = if (slash >= 0) afterSlashes.substring(slash) else ""
                val hostPort = authority.substringAfterLast('@')
                if (hostPort.startsWith("[")) {
                    val close = hostPort.indexOf(']')
                    if (close < 0) return null
                    host = hostPort.substring(1, close)
                    val after = hostPort.substring(close + 1)
                    if (after.isNotEmpty()) {
                        if (!after.startsWith(":")) return null
                        port = after.substring(1)
                    }
                } else {
                    val colon = hostPort.lastIndexOf(':')
                    if (colon >= 0) {
                        host = hostPort.substring(0, colon)
                        port = hostPort.substring(colon + 1)
                    } else host = hostPort
                }
                if (port != null && port!!.any { !it.isDigit() }) return null
                host = percentDecode(host!!)
            }
            return ParsedUrl(scheme, host, port, path, query, fragment)
        }

        fun percentDecode(s: String): String {
            if (!s.contains('%')) return s
            return try {
                URLDecoder.decode(s.replace("+", "%2B"), "UTF-8")
            } catch (_: IllegalArgumentException) {
                s
            }
        }
    }
}

/**
 * Foundation's `URL(string:)` and `URL(string:relativeTo:).absoluteURL` (macOS 14+), as LienzoCore uses them for
 * link-preview images (`LinkMetadata.parse`):
 * - `URL(string:)` splits the string into components and percent-encodes (UTF-8, uppercase hex) every component
 *   that is not valid as written, `%` included (`"a b%41"` -> `"a%20b%2541"`); valid components stay as they are.
 *   The host goes through IDNA (`ñ.com` -> `xn--ida.com`); a host with other invalid characters, a non-numeric port
 *   or a schemeless string whose first path segment holds `:` is rejected (null).
 * - resolution follows RFC 3986 §5.2: a query-only reference keeps the base path, dot segments are removed from
 *   merged and absolute paths. Like Foundation, a network-path reference (`//host/a/../b`) keeps its path as is.
 */
internal object FoundationURL {
    class Parts(
        val scheme: String?,
        val authority: String?,
        val path: String,
        val query: String?,
        val fragment: String?,
    ) {
        override fun toString() = buildString {
            scheme?.let { append(it).append(':') }
            authority?.let { append("//").append(it) }
            append(path)
            query?.let { append('?').append(it) }
            fragment?.let { append('#').append(it) }
        }
    }

    private val schemeRe = Pattern.compile("^([A-Za-z][A-Za-z0-9+.\\-]*):")
    private const val UNRESERVED = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    private const val SUB_DELIMS = "!$&'()*+,;="
    private const val PATH_CHARS = UNRESERVED + SUB_DELIMS + ":@/"
    private const val QUERY_CHARS = "$PATH_CHARS?"
    private const val USER_CHARS = "$UNRESERVED$SUB_DELIMS:"
    private const val HOST_CHARS = UNRESERVED + SUB_DELIMS
    private const val HEX = "0123456789ABCDEFabcdef"

    /** `URL(string:)`: the parsed, percent-encoded components, or null when Foundation rejects the string. */
    fun parse(s: String): Parts? {
        if (s.isEmpty()) return null
        var rest = s
        var fragment: String? = null
        rest.indexOf('#').takeIf { it >= 0 }?.let { fragment = rest.substring(it + 1); rest = rest.substring(0, it) }
        var query: String? = null
        rest.indexOf('?').takeIf { it >= 0 }?.let { query = rest.substring(it + 1); rest = rest.substring(0, it) }
        var scheme: String? = null
        val m = schemeRe.matcher(rest)
        if (m.find()) { scheme = m.group(1); rest = rest.substring(m.end()) }
        var authority: String? = null
        var path = rest
        if (rest.startsWith("//")) {
            val a = rest.substring(2)
            val slash = a.indexOf('/')
            authority = encodeAuthority(if (slash >= 0) a.substring(0, slash) else a) ?: return null
            path = if (slash >= 0) a.substring(slash) else ""
        } else if (scheme == null && path.substringBefore('/').contains(':')) {
            return null
        }
        return Parts(scheme, authority, encoded(path, PATH_CHARS), query?.let { encoded(it, QUERY_CHARS) },
            fragment?.let { encoded(it, QUERY_CHARS) })
    }

    /** `URL(string: ref, relativeTo: URL(string: base)).absoluteURL.absoluteString` (null when either is rejected). */
    fun resolve(ref: String, base: String): String? {
        val r = parse(ref) ?: return null
        val b = parse(base) ?: return null
        if (r.scheme != null) return r.toString()
        val resolved = when {
            r.authority != null -> Parts(b.scheme, r.authority, r.path, r.query, r.fragment)
            r.path.isEmpty() -> Parts(b.scheme, b.authority, b.path, r.query ?: b.query, r.fragment)
            r.path.startsWith("/") -> Parts(b.scheme, b.authority, removeDotSegments(r.path), r.query, r.fragment)
            else -> {
                val merged = if (b.authority != null && b.path.isEmpty()) "/" + r.path
                else b.path.substring(0, b.path.lastIndexOf('/') + 1) + r.path
                Parts(b.scheme, b.authority, removeDotSegments(merged), r.query, r.fragment)
            }
        }
        return resolved.toString()
    }

    /** RFC 3986 §5.2.4. */
    fun removeDotSegments(path: String): String {
        var input = path
        val out = StringBuilder()
        while (input.isNotEmpty()) {
            when {
                input.startsWith("../") -> input = input.substring(3)
                input.startsWith("./") -> input = input.substring(2)
                input.startsWith("/./") -> input = input.substring(2)
                input == "/." -> input = "/"
                input.startsWith("/../") || input == "/.." -> {
                    input = "/" + input.substring(if (input == "/..") 3 else 4)
                    val cut = out.lastIndexOf("/")
                    out.setLength(if (cut >= 0) cut else 0)
                }
                input == "." || input == ".." -> input = ""
                else -> {
                    val next = input.indexOf('/', if (input.startsWith("/")) 1 else 0)
                    val segment = if (next >= 0) input.substring(0, next) else input
                    out.append(segment)
                    input = input.substring(segment.length)
                }
            }
        }
        return out.toString()
    }

    private fun encodeAuthority(authority: String): String? {
        val at = authority.lastIndexOf('@')
        val user = if (at >= 0) encoded(authority.substring(0, at), USER_CHARS) + "@" else ""
        val hostPort = authority.substring(at + 1)
        var host: String
        var port: String? = null
        if (hostPort.startsWith("[")) {
            val close = hostPort.indexOf(']')
            if (close < 0) return null
            host = hostPort.substring(0, close + 1)
            val after = hostPort.substring(close + 1)
            if (after.isNotEmpty()) {
                if (!after.startsWith(":")) return null
                port = after.substring(1)
            }
        } else {
            val colon = hostPort.lastIndexOf(':')
            host = if (colon >= 0) hostPort.substring(0, colon) else hostPort
            if (colon >= 0) port = hostPort.substring(colon + 1)
            if (host.any { it.code > 0x7F }) {
                host = runCatching { java.net.IDN.toASCII(host) }.getOrNull() ?: return null
            }
            if (!isValid(host, HOST_CHARS)) return null
        }
        if (port != null && port.any { it !in '0'..'9' }) return null
        return user + host + (port?.let { ":$it" } ?: "")
    }

    /** The component as written when it is valid, else every character outside `allowed` percent-encoded. */
    private fun encoded(component: String, allowed: String): String {
        if (isValid(component, allowed)) return component
        val sb = StringBuilder()
        for (b in component.toByteArray(Charsets.UTF_8)) {
            val c = (b.toInt() and 0xFF)
            if (c < 0x80 && c.toChar() in allowed) sb.append(c.toChar())
            else sb.append('%').append(HEX[c shr 4]).append(HEX[c and 0xF])
        }
        return sb.toString()
    }

    private fun isValid(component: String, allowed: String): Boolean {
        var i = 0
        while (i < component.length) {
            val c = component[i]
            if (c == '%') {
                if (i + 2 >= component.length) return false
                if (component[i + 1] !in HEX || component[i + 2] !in HEX) return false
                i += 3
                continue
            }
            if (c.code > 0x7F || c !in allowed) return false
            i++
        }
        return true
    }
}

/** URL normalization and recognition (port of `URLTools`). */
object URLTools {
    /** Adds `https://` to bare domains; returns null when the text is not a usable URL. */
    fun normalize(raw: String): String? {
        var s = raw.trimSwiftWhitespaceAndNewlines()
        if (s.isEmpty() || s.contains(' ')) return null
        if (s.startsWith("//")) s = "https:$s"
        if (!s.contains("://")) {
            val scheme = opaqueScheme(s)
            if (scheme != null) {
                // `mailto:a@b.c`, `tel:+34…`: keep URIs with an explicit scheme instead of prefixing https://.
                if (s.graphemeCount() <= scheme.length + 1 || ParsedUrl.parse(s) == null) return null
                return s
            }
        }
        if (!s.contains("://")) {
            if (!s.contains('.') || s.startsWith(".")) return null
            s = "https://$s"
        }
        val url = ParsedUrl.parse(s) ?: return null
        val scheme = url.scheme?.lowercase()
        if (scheme.isNullOrEmpty()) return null
        if (scheme == "http" || scheme == "https") {
            if (url.host.isNullOrEmpty()) return null
        }
        return s
    }

    internal fun opaqueScheme(s: String): String? {
        val colon = s.indexOf(':')
        if (colon < 0) return null
        val scheme = s.substring(0, colon)
        val first = scheme.firstOrNull() ?: return null
        if (!(first in 'a'..'z' || first in 'A'..'Z')) return null
        if (!scheme.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '+' || it == '-' || it == '.' }) return null
        val rest = s.substring(colon + 1)
        val port = rest.takeWhile { it in '0'..'9' }
        if (port.isNotEmpty() && (port.length == rest.length || rest[port.length] in "/?#")) return null
        return scheme.lowercase()
    }

    /**
     * True when the text looks like a web URL (paste detection). `http(s)://` URLs always do. Text without a scheme
     * needs a dotted host with a letter TLD (2+ letters) and more evidence, because file names (`README.md`,
     * `package.json`, `node.js`) have the same shape: a `www.` host, a common web TLD ([COMMON_TLDS]), or, for other
     * TLDs that are not file extensions ([FILE_EXTENSIONS]), a path or query (`example.museum/x`).
     */
    fun looksLikeURL(raw: String): Boolean {
        val s = raw.trimSwiftWhitespaceAndNewlines()
        if (s.lowercase().startsWith("http://") || s.lowercase().startsWith("https://")) return normalize(s) != null
        if (s.contains(' ')) return false
        val n = normalize(s) ?: return false
        val url = ParsedUrl.parse(n) ?: return false
        val host = url.host ?: return false
        val tld = (host.split('.').lastOrNull { it.isNotEmpty() } ?: "").lowercase()
        if (!(host.contains('.') && tld.graphemeCount() >= 2 && tld.all { it.isLetter() })) return false
        if (host.lowercase().startsWith("www.") || tld in COMMON_TLDS) return true
        if (tld in FILE_EXTENSIONS) return false
        return (url.path.isNotEmpty() && url.path != "/") || !url.query.isNullOrEmpty()
    }

    /** ASCII bytes kept as they are when a URL from a page is made requestable (RFC 3986 unreserved + reserved). */
    private val URL_SAFE: BooleanArray = BooleanArray(128).also { t ->
        for (c in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=") t[c.code] = true
    }
    private val SCHEME_ONLY = Regex("^[A-Za-z][A-Za-z0-9+.\\-]*$")
    private const val HEX_DIGITS = "0123456789ABCDEFabcdef"

    /**
     * Resolves a URL found in a page (`href`, `src`, `content`, `Location`, refresh target) against `base` (absolute;
     * null = `ref` must be absolute) and returns an absolute http(s) URL without fragment, or null.
     *
     * 1. Leading/trailing whitespace is trimmed; tabs, CR and LF inside are removed.
     * 2. Characters outside RFC 3986 unreserved + reserved are percent-encoded as UTF-8 (`%` not followed by two hex
     *    digits becomes `%25`), except non-ASCII characters of the authority, whose host goes through IDNA (punycode).
     * 3. RFC 3986 reference resolution (dot segments removed), as Foundation's `URL(string:relativeTo:)`.
     * 4. The scheme must be http/https and the host only `[A-Za-z0-9.-]` (or an IPv6 literal).
     * 5. Scheme and host are lowercased; an empty path becomes `/`.
     */
    fun resolve(ref: String, base: String?): String? {
        val raw = ref.trimSwiftWhitespaceAndNewlines().filter { it != '\t' && it != '\n' && it != '\r' }
        if (raw.isEmpty()) return null
        // Authority range (char offsets) when the reference has one.
        var authorityStart: Int? = null
        if (raw.startsWith("//")) {
            authorityStart = 2
        } else {
            val r = raw.indexOf("://")
            if (r >= 0 && SCHEME_ONLY.matches(raw.substring(0, r))) authorityStart = r + 3
        }
        var authorityEnd = raw.length
        authorityStart?.let { start ->
            val e = raw.indexOfAny(charArrayOf('/', '?', '#'), start)
            if (e >= 0) authorityEnd = e
        }
        val rawBytes = raw.toByteArray(Charsets.UTF_8)
        val encoded = StringBuilder()
        val hostText = StringBuilder()
        var offset = 0
        var byteOffset = 0
        var prefixCount = 0
        var authorityCount = 0
        for (ch in raw.graphemes()) {
            val inAuthority = authorityStart != null && offset >= authorityStart && offset < authorityEnd
            if (authorityStart != null) {
                if (offset < authorityStart) prefixCount++ else if (offset < authorityEnd) authorityCount++
            }
            val bytes = ch.toByteArray(Charsets.UTF_8)
            if (inAuthority && ch.any { it.code > 0x7F }) {
                hostText.append(ch)
                encoded.append(ch)
            } else {
                for ((k, x) in bytes.withIndex()) {
                    val b = x.toInt() and 0xFF
                    when {
                        b == '%'.code -> {
                            val at = byteOffset + k + 1
                            val isEscape = at + 1 < rawBytes.size &&
                                (rawBytes[at].toInt() and 0xFF).toChar() in HEX_DIGITS && (rawBytes[at + 1].toInt() and 0xFF).toChar() in HEX_DIGITS
                            encoded.append(if (isEscape) "%" else "%25")
                        }
                        b < 0x80 && URL_SAFE[b] -> encoded.append(b.toChar())
                        else -> encoded.append('%').append(HEX_DIGITS[b shr 4]).append(HEX_DIGITS[b and 0xF])
                    }
                }
            }
            offset += ch.length
            byteOffset += bytes.size
        }
        var text = encoded.toString()
        if (hostText.isNotEmpty()) {
            // IDNA: the authority's host to ASCII (`ñ.com` → `xn--ida.com`), as Foundation's `URL(string:)` does.
            val chars = text.graphemes()
            if (prefixCount + authorityCount > chars.size) return null
            val authority = chars.subList(prefixCount, prefixCount + authorityCount).joinToString("")
            val probe = FoundationURL.parse("https://$authority/")?.authority ?: return null
            val (host, port) = splitAuthority(probe) ?: return null
            if (host.isEmpty() || host.any { it.code > 0x7F }) return null
            val at = authority.lastIndexOf('@')
            val rebuilt = (if (at >= 0) authority.substring(0, at + 1) else "") + host + (port?.let { ":$it" } ?: "")
            text = chars.subList(0, prefixCount).joinToString("") + rebuilt + chars.subList(prefixCount + authorityCount, chars.size).joinToString("")
        }
        val resolved: String = if (base != null && FoundationURL.parse(base) != null) {
            FoundationURL.resolve(text, base)
        } else {
            FoundationURL.parse(text)?.toString()
        } ?: return null
        val parts = FoundationURL.parse(resolved) ?: return null
        val scheme = parts.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        val host = parts.authority?.let { splitAuthority(it) }?.first ?: return null
        if (host.isEmpty()) return null
        val hostOK = host.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '.' || it == '-' } ||
            (host.contains(':') && host.all { it in "0123456789abcdefABCDEF:." })
        if (!hostOK) return null
        var s = resolved
        s.indexOf('#').takeIf { it >= 0 }?.let { s = s.substring(0, it) }
        // Scheme and host in lowercase: `scheme://[userinfo@]host…`.
        val sep = s.indexOf("://").takeIf { it >= 0 } ?: return null
        val afterScheme = sep + 3
        val outEnd = s.indexOfAny(charArrayOf('/', '?'), afterScheme).takeIf { it >= 0 } ?: s.length
        val authority = s.substring(afterScheme, outEnd)
        val at = authority.lastIndexOf('@')
        val userinfo = if (at >= 0) authority.substring(0, at + 1) else ""
        val hostPort = if (at >= 0) authority.substring(at + 1) else authority
        // An empty path is "/" (what goes on the wire): `https://ex.com?q` → `https://ex.com/?q`.
        val rest = s.substring(outEnd)
        return scheme + "://" + userinfo + swiftLowercase(hostPort) + (if (rest.startsWith("/")) "" else "/") + rest
    }

    /**
     * Host (percent-decoded, IPv6 without brackets, as Foundation's `URL.host`) and port (as a number, so `080` is
     * `80`) of an authority; null when the port is not numeric.
     */
    private fun splitAuthority(authority: String): Pair<String, Long?>? {
        val hostPort = authority.substringAfterLast('@')
        val host: String
        var port: String? = null
        if (hostPort.startsWith("[")) {
            val close = hostPort.indexOf(']')
            if (close < 0) return null
            host = hostPort.substring(1, close)
            val after = hostPort.substring(close + 1)
            if (after.startsWith(":")) port = after.substring(1)
        } else {
            val colon = hostPort.lastIndexOf(':')
            host = if (colon >= 0) hostPort.substring(0, colon) else hostPort
            if (colon >= 0) port = hostPort.substring(colon + 1)
        }
        if (port != null && port.any { it !in '0'..'9' }) return null
        return Pair(percentDecodeOrNull(host) ?: host, port?.takeIf { it.isNotEmpty() }?.toLongOrNull())
    }

    /** `removingPercentEncoding`: null when an escape is malformed or the bytes are not UTF-8. */
    internal fun percentDecodeOrNull(s: String): String? {
        if (!s.contains('%')) return s
        val out = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '%') {
                val h = s.substring(i + 1, minOf(s.length, i + 3))
                if (h.length != 2 || !h.all { it in HEX_DIGITS }) return null
                out.write(h.toInt(16))
                i += 3
            } else {
                val cp = s.codePointAt(i)
                out.write(String(Character.toChars(cp)).toByteArray(Charsets.UTF_8))
                i += Character.charCount(cp)
            }
        }
        val bytes = out.toByteArray()
        return runCatching {
            Charsets.UTF_8.newDecoder().onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT).decode(java.nio.ByteBuffer.wrap(bytes)).toString()
        }.getOrNull()
    }

    /** `scheme://host[:port]` of an absolute URL (scheme and host lowercased). */
    fun origin(url: String): String? {
        val c = ParsedUrl.parse(url) ?: return null
        val scheme = c.scheme?.lowercase() ?: return null
        val host = c.host?.takeIf { it.isNotEmpty() } ?: return null
        val port = c.port?.takeIf { it.isNotEmpty() }?.toLongOrNull()
        return "$scheme://${swiftLowercase(host)}" + (port?.let { ":$it" } ?: "")
    }

    /** Lowercased host of a URL (null when it has none). */
    fun host(url: String): String? {
        val parts = FoundationURL.parse(url) ?: return null
        val h = parts.authority?.let { splitAuthority(it) }?.first ?: return null
        return if (h.isEmpty()) null else swiftLowercase(h)
    }

    /** Extensions dropped from a path segment before it is read as words: pages, images and documents. */
    val STRIPPED_EXTENSIONS: Set<String> = setOf(
        "html", "htm", "shtml", "xhtml", "php", "asp", "aspx", "jsp", "cgi", "pdf",
        "jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif", "svg", "bmp", "tif", "tiff", "ico",
        "doc", "docx", "odt", "rtf", "txt", "md", "xls", "xlsx", "ods", "csv", "ppt", "pptx", "odp", "key", "pages",
        "numbers", "epub",
    )
    /** Segments never used as a readable title (compared lowercased, after the extension is dropped). */
    val GENERIC_SEGMENTS: Set<String> = setOf("index", "default", "home", "main", "amp", "wp-content", "wp-includes", "wp-admin")
    /** Hosts whose first path segment is an account (`x.com/anthropicai/status/…` → `@anthropicai · x.com`). */
    val PROFILE_HOSTS: Set<String> = setOf("x.com", "twitter.com", "mobile.twitter.com", "instagram.com")
    /** First segments of [PROFILE_HOSTS] that are sections, not accounts. */
    val RESERVED_PROFILE_SEGMENTS: Set<String> = setOf(
        "i", "home", "search", "explore", "hashtag", "intent", "share", "settings", "messages", "notifications", "compose",
        "login", "signup", "about", "tos", "privacy", "p", "reel", "reels", "stories", "accounts", "direct", "tv",
    )
    private val WORD_SEPARATORS = setOf('-', '_', '+', '.', '~', ' ')

    /**
     * Title for a URL whose page could not be read: `"<words> · <host>"`, or `<host>` alone (port of Swift
     * `URLTools.readableTitle`; same rules, in order):
     * 0. on a [PROFILE_HOSTS] host, its first segment when it is an account name not in [RESERVED_PROFILE_SEGMENTS] → `@name`;
     * 1. the LAST path segment when it reads like words (extension of [STRIPPED_EXTENSIONS] dropped, split on `- _ + . ~`
     *    and spaces: ≥ 2 words with a letter, or one all-letter word of ≥ 4 letters; never [GENERIC_SEGMENTS]);
     * 2. the first `@name` segment;
     * 3. the nearest parent segment with ≥ 2 words (a slug), never a one-word folder;
     * 4. an Amazon product id → `Producto <ASIN>`.
     */
    fun readableTitle(url: String): String {
        val comps = ParsedUrl.parse(url) ?: return url
        val rawHost = comps.host?.takeIf { it.isNotEmpty() } ?: return url
        var host = swiftLowercase(rawHost)
        if (host.startsWith("www.") && host.graphemeCount() > 4) host = host.substring(4)
        val segments = swiftSplit(comps.path) { it == '/' }.map { percentDecodeOrNull(it) ?: it }
        fun titled(text0: String, capitalize: Boolean): String {
            var text = text0
            if (capitalize) {
                val first = text.graphemes().firstOrNull()
                if (first != null) text = first.uppercase() + text.substring(first.length)
            }
            val max = HtmlMetadata.MAX_TITLE - host.graphemeCount() - 3
            val cleaned = if (max >= 1) HtmlText.clean(text, max) else null
            return (cleaned ?: text) + " · " + host
        }
        val first = segments.firstOrNull()
        if (host in PROFILE_HOSTS && first != null && swiftLowercase(first) !in RESERVED_PROFILE_SEGMENTS && isHandle(first)) {
            return titled("@$first", false)
        }
        segments.lastOrNull()?.let { last -> slugWords(last, allowSingle = true)?.let { return titled(it, true) } }
        segments.firstOrNull { it.startsWith("@") && isHandle(it.substring(1)) }?.let { return titled(it, false) }
        for (segment in segments.dropLast(1).asReversed()) {
            slugWords(segment, allowSingle = false)?.let { return titled(it, true) }
        }
        // An id at the end (`/questions/11227809`): the word before it plus the id.
        val last = segments.lastOrNull()
        if (segments.size >= 2 && last != null && last.length in 1..12 && last.all { it in '0'..'9' }) {
            slugWords(segments[segments.size - 2], allowSingle = true)?.let { return titled("$it $last", true) }
        }
        amazonProductId(host, segments)?.let { return titled("Producto $it", false) }
        return host
    }

    /**
     * Title of a linked file from its name (last path segment, percent-decoded): with an extension in
     * [STRIPPED_EXTENSIONS] the name is read as words (`Fronalpstock_big.jpg` → `Fronalpstock big`); other names are
     * kept as they are. Null when the path has no segment.
     */
    fun fileTitle(url: String): String? {
        val path = ParsedUrl.parse(url)?.path ?: return null
        val raw = swiftSplit(path) { it == '/' }.lastOrNull() ?: return null
        val name = percentDecodeOrNull(raw) ?: raw
        val dot = name.lastIndexOf('.')
        if (dot < 0 || swiftLowercase(name.substring(dot + 1)) !in STRIPPED_EXTENSIONS) return name
        val words = swiftSplit(name.substring(0, dot)) { it in WORD_SEPARATORS }
        if (words.isEmpty()) return name
        var text = words.joinToString(" ")
        val firstChar = text.graphemes().firstOrNull()
        if (firstChar != null) text = firstChar.uppercase() + text.substring(firstChar.length)
        return text
    }

    private fun slugWords(segment0: String, allowSingle: Boolean): String? {
        var segment = segment0
        val dot = segment.lastIndexOf('.')
        if (dot >= 0 && swiftLowercase(segment.substring(dot + 1)) in STRIPPED_EXTENSIONS) segment = segment.substring(0, dot)
        if (swiftLowercase(segment) in GENERIC_SEGMENTS) return null
        val words = swiftSplit(segment) { it in WORD_SEPARATORS }
        if (words.size >= 2) return if (words.any { w -> w.graphemes().any(::isSwiftLetter) }) words.joinToString(" ") else null
        if (!allowSingle || words.isEmpty()) return null
        val w = words[0]
        val g = w.graphemes()
        return if (g.size >= 4 && g.all(::isSwiftLetter)) w else null
    }

    /** An account name: 1–64 characters of `[A-Za-z0-9._-]` with a letter or digit. */
    private fun isHandle(s: String): Boolean =
        s.isNotEmpty() && s.length <= 64 &&
            s.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '.' || it == '_' || it == '-' } &&
            s.any { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' }

    /** ASIN of an Amazon product URL (`/dp/<ASIN>`, `/gp/product/<ASIN>`, `/gp/aw/d/<ASIN>`; 10 of `[A-Z0-9]`). */
    private fun amazonProductId(host: String, segments: List<String>): String? {
        val labels = swiftSplit(host) { it == '.' }
        val i = labels.indexOf("amazon")
        if (i < 0 || i >= labels.size - 1) return null
        fun asin(k: Int): String? {
            val s = segments.getOrNull(k) ?: return null
            return if (s.length == 10 && s.all { it in 'A'..'Z' || it in '0'..'9' }) s else null
        }
        for ((k, s) in segments.withIndex()) {
            if (s == "dp") asin(k + 1)?.let { return it }
            if (s == "product" && k > 0 && segments[k - 1] == "gp") asin(k + 1)?.let { return it }
            if (s == "d" && k > 1 && segments[k - 1] == "aw" && segments[k - 2] == "gp") asin(k + 1)?.let { return it }
        }
        return null
    }

    /** TLDs that make a scheme-less `name.tld` a link on their own (same list as Swift `URLTools.commonTLDs`). */
    val COMMON_TLDS: Set<String> = setOf(
        "com", "net", "org", "edu", "gov", "mil", "int", "info", "biz", "io", "dev", "ai", "co", "me", "tv", "ly",
        "gg", "fm", "to", "xyz", "site", "online", "store", "shop", "tech", "blog", "page", "news", "cloud", "live",
        "studio", "design", "art", "wiki", "club", "top", "space", "website", "digital", "media", "network", "link",
        "email", "agency", "academy", "social", "group", "world", "today", "life", "pro", "cat", "eus", "gal",
        "es", "mx", "ar", "cl", "pe", "ve", "uy", "ec", "bo", "cr", "gt", "hn", "ni", "pa", "do", "cu", "sv", "br",
        "pt", "uk", "de", "fr", "it", "nl", "eu", "us", "ca", "au", "nz", "jp", "cn", "kr", "in", "ru", "ch", "se",
        "no", "dk", "fi", "be", "at", "ie", "cz", "gr", "tr", "il", "za", "sg", "hk", "tw", "vn", "th", "ph",
    )

    /** File extensions never treated as a TLD without `www.` (same list as Swift `URLTools.fileExtensions`). */
    val FILE_EXTENSIONS: Set<String> = setOf(
        "md", "markdown", "txt", "rtf", "json", "js", "mjs", "cjs", "ts", "tsx", "jsx", "html", "htm", "css", "scss",
        "less", "xml", "plist", "yaml", "yml", "toml", "ini", "cfg", "conf", "env", "py", "rb", "go", "rs", "swift",
        "kt", "kts", "java", "cc", "cpp", "hpp", "cs", "mm", "sh", "zsh", "bash", "fish", "pl", "pm", "php", "sql",
        "csv", "tsv", "log", "lock", "pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tif", "tiff", "bmp",
        "ico", "zip", "gz", "tar", "tgz", "rar", "dmg", "pkg", "app", "exe", "dll", "so", "dylib", "mov", "mp4",
        "mp3", "wav", "aac", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "lienzo",
        "gradle", "sum", "mod", "ipynb", "lua", "dart", "vue", "svelte", "xcodeproj", "pbxproj", "storyboard",
        "xib", "strings", "entitlements", "framework", "bundle", "sqlite", "db", "bak", "tmp", "old", "orig",
    )
}

/** YouTube URL recognition (port of `YouTube`). */
object YouTube {
    private val hosts = setOf("youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "gaming.youtube.com")

    /** Video id of watch/short/embed/live/youtu.be/attribution URLs, or null. */
    fun videoId(raw: String): String? {
        var s = raw.trimSwiftWhitespaceAndNewlines()
        if (!s.contains("://")) s = "https://$s"
        val comps = ParsedUrl.parse(s) ?: return null
        val host = comps.host?.lowercase() ?: return null
        val h = if (host.startsWith("www.")) host.substring(4) else host
        val path = comps.path.split('/').filter { it.isNotEmpty() }.map { ParsedUrl.percentDecode(it) }
        var candidate: String? = null
        if (h == "youtu.be") {
            candidate = path.firstOrNull()
        } else if (h in hosts) {
            if (path.firstOrNull() == "watch" || path.isEmpty()) {
                candidate = comps.queryItems?.firstOrNull { it.first == "v" }?.second
            } else if (path[0] in setOf("shorts", "embed", "live", "v", "e") && path.size >= 2) {
                candidate = path[1]
            } else if (path.firstOrNull() == "attribution_link") {
                val u = comps.queryItems?.firstOrNull { it.first == "u" }?.second
                if (u != null) return videoId("https://www.youtube.com$u")
            }
        }
        val id = candidate ?: return null
        return if (isValidId(id)) id else null
    }

    fun isValidId(id: String): Boolean =
        id.length == 11 && id.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_' }

    fun watchURL(id: String) = "https://www.youtube.com/watch?v=$id"
    /** Hosts whose page is a real watch page (a redirect elsewhere, e.g. `consent.youtube.com`, is not). */
    fun isWatchPageHost(host: String): Boolean = swiftLowercase(host) in setOf("youtube.com", "www.youtube.com", "m.youtube.com")
    fun embedURL(id: String) = "https://www.youtube-nocookie.com/embed/$id"
    /** `hqdefault.jpg` (480×360, always exists): the placeholder thumbnail and the preview fallback. */
    fun thumbnailURL(id: String) = "https://i.ytimg.com/vi/$id/hqdefault.jpg"
    /** Title of a video whose own title cannot be read (removed, private or invalid id): `Video de YouTube · <id>`. */
    fun derivedTitle(id: String) = "Video de YouTube · $id"
    /** `maxresdefault.jpg` (1280×720; missing for many videos, Shorts in particular). */
    fun maxResThumbnailURL(id: String) = "https://i.ytimg.com/vi/$id/maxresdefault.jpg"
    /** oEmbed endpoint for a video (title, `author_name` = channel). */
    fun oEmbedURL(id: String) = "https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D$id"
}

/** arXiv paper URLs (`/abs/<id>`, `/pdf/<id>[.pdf]`) on arxiv.org, www.arxiv.org and export.arxiv.org. */
object ArXiv {
    private val NEW_STYLE = Regex("^[0-9]{4}\\.[0-9]{4,5}(v[0-9]+)?$")
    private val OLD_STYLE = Regex("^[a-z-]+(\\.[A-Z]{2})?/[0-9]{7}(v[0-9]+)?$")

    /**
     * Paper id with optional version: new style `2306.00001`, `2306.00001v2`, or old style `hep-th/9901001`,
     * `math.GT/0309136v1`. Null for other URLs.
     */
    fun paperId(url: String): String? {
        val c = ParsedUrl.parse(url) ?: return null
        val host = c.host?.let { swiftLowercase(it) } ?: return null
        if (host !in setOf("arxiv.org", "www.arxiv.org", "export.arxiv.org")) return null
        val parts = swiftSplit(ParsedUrl.percentDecode(c.path)) { it == '/' }
        if (parts.size < 2 || (parts[0] != "abs" && parts[0] != "pdf")) return null
        var id = parts.drop(1).joinToString("/")
        if (parts[0] == "pdf" && swiftLowercase(id).endsWith(".pdf")) id = id.dropLast(4)
        if (!NEW_STYLE.containsMatchIn(id) && !OLD_STYLE.containsMatchIn(id)) return null
        return id
    }

    /** True for `/pdf/` URLs. */
    fun isPDF(url: String): Boolean = ParsedUrl.parse(url)?.let { ParsedUrl.percentDecode(it.path).startsWith("/pdf/") } ?: false

    fun absURL(id: String) = "https://arxiv.org/abs/$id"
    fun pdfURL(id: String) = "https://arxiv.org/pdf/$id"

    /**
     * `citation_author` values as a summary: `"Last, First"` becomes `"First Last"`; at most 5 names joined with
     * `", "`, then `" et al."` when there are more. Null for no authors.
     */
    fun authorsSummary(authors: List<String>): String? {
        val names = authors.mapNotNull { raw ->
            val a = HtmlText.collapse(raw)
            if (a.isEmpty()) return@mapNotNull null
            val parts = a.split(", ")
            if (parts.size == 2) "${parts[1]} ${parts[0]}" else a
        }
        if (names.isEmpty()) return null
        return names.take(5).joinToString(", ") + if (names.size > 5) " et al." else ""
    }
}

/**
 * Process-wide network switch: `LIENZO_NO_NETWORK=1` (or `true`) turns off every request the core makes (link
 * previews, image downloads), so tests and offline runs never reach the network. `LIENZO_HTTP_FIXTURES=<dir>` replaces
 * the network for link previews with recorded responses ([FixtureTransport]); it works even with
 * `LIENZO_NO_NETWORK=1`, since it never leaves the machine.
 */
object NetworkPolicy {
    /** False when `LIENZO_NO_NETWORK` is `1` / `true` (case-insensitive) in `environment`. */
    fun isEnabled(environment: Map<String, String>): Boolean {
        val value = (environment["LIENZO_NO_NETWORK"] ?: "").trimSwiftWhitespace().lowercase()
        return !(value == "1" || value == "true")
    }

    /** [isEnabled] of this process. */
    val isEnabled: Boolean get() = isEnabled(System.getenv())

    /** Fixture directory from `LIENZO_HTTP_FIXTURES`, if set. */
    fun fixturesDirectory(environment: Map<String, String> = System.getenv()): java.io.File? =
        environment["LIENZO_HTTP_FIXTURES"]?.takeIf { it.isNotEmpty() }?.let { java.io.File(expandTilde(it)) }

    /** Recording directory from `LIENZO_HTTP_RECORD`, if set (manual fixture capture with live network). */
    fun recordDirectory(environment: Map<String, String> = System.getenv()): java.io.File? =
        environment["LIENZO_HTTP_RECORD"]?.takeIf { it.isNotEmpty() }?.let { java.io.File(expandTilde(it)) }

    private fun expandTilde(p: String) = if (p == "~" || p.startsWith("~/")) System.getProperty("user.home") + p.substring(1) else p
}

/** Metadata of a web page (the text part of a [LinkPreview]). */
data class LinkMetadata(
    var url: String,
    var title: String? = null,
    var summary: String? = null,
    var imageURL: String? = null,
    var siteName: String? = null,
    /** YouTube video id when the URL is a video. */
    var videoId: String? = null,
    /** YouTube channel (oEmbed `author_name`). */
    var channel: String? = null,
    /** Mime type of the page (`text/html`, `application/pdf`, …). */
    var contentType: String? = null,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "url" to url, "title" to title, "summary" to summary, "imageURL" to imageURL, "siteName" to siteName, "videoId" to videoId,
        "channel" to channel, "contentType" to contentType,
    )

    companion object {
        /** Title, summary, image and site name of an HTML page ([HtmlMetadata.parse]; site name falls back to the host). */
        fun parse(html: String, baseURL: String?): LinkMetadata {
            val m = HtmlMetadata.parse(html, baseURL)
            return LinkMetadata(baseURL ?: "", m.title, m.summary, m.imageURL, m.siteName ?: baseURL?.let { ParsedUrl.parse(it)?.host })
        }

        /** Decodes HTML entities ([HtmlText.decodeEntities]). */
        fun decodeEntities(s: String): String = HtmlText.decodeEntities(s)
    }
}

/**
 * Former text-only fetcher, kept for callers that only want the text of a preview: [fetch] returns the metadata of a
 * fetched [LinkPreview] (null when disabled or when nothing could be read). New code uses [LinkPreviewer] and
 * [LienzoStore.fillLinkPreview], which also store the preview image and the site icon.
 */
class LinkMetadataFetcher(
    val timeoutMs: Int = 8000,
    isEnabled: Boolean? = null,
    val maxBytes: Int = 1_000_000,
) {
    val previewer = LinkPreviewer(timeout = timeoutMs / 1000.0, isEnabled = isEnabled, maxBytes = maxBytes)
    val isEnabled: Boolean get() = previewer.isEnabled

    suspend fun fetch(urlString: String): LinkMetadata? = previewer.fetch(urlString)

    data class OEmbed(val title: String?, val author: String?, val thumbnail: String?)

    companion object {
        val USER_AGENT: String get() = LinkPreviewer.USER_AGENT

        fun parseOEmbed(data: ByteArray): OEmbed? = LinkPreviewer.parseOEmbed(data)
    }
}
