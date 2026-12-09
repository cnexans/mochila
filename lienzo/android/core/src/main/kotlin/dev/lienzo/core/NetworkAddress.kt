package dev.lienzo.core

/**
 * Private-network detection for link previews (the SSRF guard of [LinkPreviewer] and [OkHttpTransport]). Port
 * of Swift `NetworkAddress`; pinned by `conformance/pure/link_previews.json` (`url.isPrivateHost`).
 *
 * A link the user pastes may point anywhere, but what a page makes the previewer fetch (redirects, meta refresh,
 * og:image, icons) must not reach the user's own machine or LAN unless the user's URL itself is there.
 */
object NetworkAddress {
    /** Host names that never leave the local network (after lowercasing and dropping one trailing dot). */
    val PRIVATE_SUFFIXES = listOf(".localhost", ".local", ".internal", ".lan", ".home.arpa")

    /**
     * True when [raw] names the local machine or a private / link-local / reserved network: `localhost` and
     * [PRIVATE_SUFFIXES], a host without any dot, and IP literals in [isPrivate]. IPv4 literals are read like
     * `inet_aton` (`127.1`, `2130706433`, `0x7f.0.0.1`, `0177.0.0.1`); IPv6 literals may be bracketed and carry a zone.
     */
    fun isPrivateHost(raw: String): Boolean {
        var host = swiftLowercase(raw)
        if (host.startsWith("[") && host.endsWith("]") && host.length >= 2) host = host.substring(1, host.length - 1)
        val zone = host.indexOf('%')
        if (zone >= 0) host = host.substring(0, zone)
        if (host.endsWith(".")) host = host.dropLast(1)
        if (host.isEmpty()) return true
        parseIPv4(host)?.let { return isPrivate(it) }
        if (host.contains(':')) return parseIPv6(host)?.let { isPrivate(it) } ?: true
        if (host == "localhost" || PRIVATE_SUFFIXES.any { host.endsWith(it) }) return true
        return !host.contains('.')
    }

    /** Host of an absolute URL is private ([isPrivateHost]); false when the URL has no host. */
    fun isPrivateURL(url: String): Boolean {
        val host = ParsedUrl.parse(url)?.host?.takeIf { it.isNotEmpty() } ?: return false
        return isPrivateHost(URLTools.percentDecodeOrNull(host) ?: host)
    }

    /** Bytes of an IPv4 (4) or IPv6 (16) address are private (same ranges as Swift `NetworkAddress.isPrivate`). */
    fun isPrivate(address: ByteArray): Boolean {
        val b = IntArray(address.size) { address[it].toInt() and 0xFF }
        if (b.size == 4) {
            val a = b[0]
            val c = b[1]
            return a == 0 || a == 10 || a == 127 || (a == 100 && c in 64..127) || (a == 169 && c == 254) ||
                (a == 172 && c in 16..31) || (a == 192 && c == 168) || (a == 192 && c == 0 && b[2] == 0) ||
                (a == 198 && (c == 18 || c == 19)) || a >= 224
        }
        if (b.size != 16) return true
        if (b.all { it == 0 }) return true
        if (b[0] and 0xFE == 0xFC) return true
        if (b[0] == 0xFE && (b[1] and 0xC0 == 0x80 || b[1] and 0xC0 == 0xC0)) return true
        if (b[0] == 0xFF) return true
        val v4 = address.copyOfRange(12, 16)
        if ((0 until 10).all { b[it] == 0 } && ((b[10] == 0xFF && b[11] == 0xFF) || (b[10] == 0 && b[11] == 0))) return isPrivate(v4)
        if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && (4 until 12).all { b[it] == 0 }) return isPrivate(v4)
        return false
    }

    private fun isHexDigit(c: Char) = c in '0'..'9' || c in 'a'..'f' || c in 'A'..'F'

    /** `inet_aton` forms: 1–4 parts, each decimal, octal (leading `0`) or hex (`0x`); the last part fills the rest. */
    fun parseIPv4(s: String): ByteArray? {
        val parts = s.split('.')
        if (parts.size !in 1..4) return null
        val values = ArrayList<Long>()
        for (p in parts) {
            var digits = p
            var radix = 10
            if (digits.startsWith("0x") || digits.startsWith("0X")) {
                radix = 16; digits = digits.substring(2)
            } else if (digits.length > 1 && digits.startsWith("0")) {
                radix = 8; digits = digits.substring(1)
            }
            if (digits.isEmpty() || digits.length > 12 || !digits.all(::isHexDigit)) return null
            val v = digits.toLongOrNull(radix) ?: return null
            values.add(v)
        }
        if (values.dropLast(1).any { it > 255 }) return null
        val lastBytes = 4 - (values.size - 1)
        val last = values.last()
        if (last >= (1L shl (8 * lastBytes))) return null
        val out = ByteArray(4)
        var k = 0
        for (v in values.dropLast(1)) out[k++] = v.toByte()
        for (i in lastBytes - 1 downTo 0) out[k++] = ((last shr (8 * i)) and 0xFF).toByte()
        return out
    }

    /** An IPv6 literal (`::` compression, trailing dotted IPv4) as 16 bytes; null when malformed. */
    fun parseIPv6(s: String): ByteArray? {
        if (s.isEmpty() || !s.all { isHexDigit(it) || it == ':' || it == '.' }) return null
        val halves = s.split("::")
        if (halves.size > 2) return null
        fun groups(text: String): List<Int>? {
            if (text.isEmpty()) return emptyList()
            val out = ArrayList<Int>()
            val parts = text.split(':')
            for ((i, p) in parts.withIndex()) {
                if (p.contains('.')) {
                    if (i != parts.size - 1) return null
                    val octets = p.split('.')
                    if (octets.size != 4) return null
                    val bytes = octets.map { o ->
                        if (o.isEmpty() || o.length > 3 || !o.all { it in '0'..'9' }) return null
                        val v = o.toInt()
                        if (v > 255) return null
                        v
                    }
                    out.add((bytes[0] shl 8) or bytes[1])
                    out.add((bytes[2] shl 8) or bytes[3])
                } else {
                    if (p.isEmpty() || p.length > 4) return null
                    out.add(p.toIntOrNull(16) ?: return null)
                }
            }
            return out
        }
        val head = groups(halves[0]) ?: return null
        val all: List<Int> = if (halves.size == 2) {
            val tail = groups(halves[1]) ?: return null
            if (head.size + tail.size > 7) return null
            head + List(8 - head.size - tail.size) { 0 } + tail
        } else {
            if (head.size != 8) return null
            head
        }
        val out = ByteArray(16)
        for ((i, g) in all.withIndex()) {
            out[2 * i] = (g shr 8).toByte()
            out[2 * i + 1] = (g and 0xFF).toByte()
        }
        return out
    }
}
