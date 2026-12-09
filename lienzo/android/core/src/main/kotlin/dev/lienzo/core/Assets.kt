package dev.lienzo.core

import java.security.MessageDigest

/** Content sniffing for imported files (port of `AssetInspector`; image sizes parsed from headers). */
object AssetInspector {
    fun mimeType(data: ByteArray, fileName: String? = null): String {
        val b = data.copyOf(minOf(16, data.size))
        fun starts(sig: IntArray, offset: Int = 0): Boolean =
            b.size >= offset + sig.size && sig.indices.all { (b[offset + it].toInt() and 0xFF) == sig[it] }
        if (starts(intArrayOf(0x89, 0x50, 0x4E, 0x47))) return "image/png"
        if (starts(intArrayOf(0xFF, 0xD8, 0xFF))) return "image/jpeg"
        if (starts(intArrayOf(0x47, 0x49, 0x46, 0x38))) return "image/gif"
        if (starts(intArrayOf(0x52, 0x49, 0x46, 0x46)) && starts(intArrayOf(0x57, 0x45, 0x42, 0x50), 8)) return "image/webp"
        if (starts(intArrayOf(0x66, 0x74, 0x79, 0x70), 4)) {
            val brand = if (b.size >= 12) String(b, 8, 4, Charsets.US_ASCII) else ""
            if (brand in setOf("heic", "heix", "hevc", "heim", "heis", "mif1", "msf1")) return "image/heic"
            if (brand == "avif") return "image/avif"
        }
        if (starts(intArrayOf(0x49, 0x49, 0x2A, 0x00)) || starts(intArrayOf(0x4D, 0x4D, 0x00, 0x2A))) return "image/tiff"
        if (starts(intArrayOf(0x42, 0x4D))) return "image/bmp"
        if (starts(intArrayOf(0x25, 0x50, 0x44, 0x46))) return "application/pdf"
        if (isICO(data)) return "image/x-icon"
        val head = data.copyOf(minOf(512, data.size))
        val decoder = Charsets.UTF_8.newDecoder()
        val text = runCatching { decoder.decode(java.nio.ByteBuffer.wrap(head)).toString() }.getOrNull()
        if (text != null && text.contains("<svg")) return "image/svg+xml"
        val ext = fileName?.substringAfterLast('/')?.let { n -> n.lastIndexOf('.').let { if (it > 0) n.substring(it + 1) else "" } }?.lowercase() ?: ""
        val byExt = mapOf(
            "png" to "image/png", "jpg" to "image/jpeg", "jpeg" to "image/jpeg", "gif" to "image/gif", "webp" to "image/webp",
            "heic" to "image/heic", "heif" to "image/heif", "tif" to "image/tiff", "tiff" to "image/tiff", "bmp" to "image/bmp",
            "svg" to "image/svg+xml", "pdf" to "application/pdf", "txt" to "text/plain", "md" to "text/markdown",
            "ico" to "image/x-icon",
        )
        return byExt[ext] ?: "application/octet-stream"
    }

    /** Windows icon (`.ico`): reserved 0, type 1, 1…255 images, and the directory fits in the data. */
    internal fun isICO(data: ByteArray): Boolean {
        if (data.size < 6) return false
        fun u(i: Int) = data[i].toInt() and 0xFF
        if (u(0) != 0 || u(1) != 0 || u(2) != 1 || u(3) != 0) return false
        val count = u(4) or (u(5) shl 8)
        return count > 0 && data.size >= 6 + 16 * count
    }

    /** Largest entry of an icon directory (width/height byte 0 means 256). */
    internal fun icoSize(data: ByteArray): Pair<Int, Int>? {
        if (!isICO(data)) return null
        fun u(i: Int) = data[i].toInt() and 0xFF
        val count = u(4) or (u(5) shl 8)
        var best: Pair<Int, Int>? = null
        for (i in 0 until count) {
            val o = 6 + 16 * i
            val w = if (u(o) == 0) 256 else u(o)
            val h = if (u(o + 1) == 0) 256 else u(o + 1)
            if (best == null || w * h > best.first * best.second) best = Pair(w, h)
        }
        return best
    }

    /**
     * Pixel size as displayed (EXIF orientations 5–8 swap width and height), or null when unknown. Icons (`.ico`)
     * report their largest entry.
     */
    /**
     * Declared pixels (width × height) an image card may have (128 Mi ≈ 134 megapixels). Decoding costs memory in
     * proportion to pixels, not bytes: `importAsset(…, requireImage = true)` refuses larger images. Port of Swift
     * `AssetInspector.maxImagePixels`.
     */
    const val MAX_IMAGE_PIXELS = 1L shl 27

    /** True when an image of `width` × `height` pixels is within [MAX_IMAGE_PIXELS] (false for a non-positive side). */
    fun fitsImageBudget(width: Int, height: Int): Boolean =
        width > 0 && height > 0 && width.toLong() * height.toLong() <= MAX_IMAGE_PIXELS

    fun imageSize(data: ByteArray): Pair<Int, Int>? = icoSize(data) ?: runCatching { ImageHeaders.size(data) }.getOrNull()

    /** EXIF orientation (1–8) of a JPEG or TIFF, 1 when absent. */
    fun exifOrientation(data: ByteArray): Int = runCatching { ImageHeaders.orientation(data) }.getOrNull() ?: 1

    fun sha256(data: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { String.format("%02x", it.toInt() and 0xFF) }
}

/** Minimal header parsers for PNG, JPEG (+EXIF orientation), GIF, WebP, BMP, TIFF and HEIF/AVIF. */
internal object ImageHeaders {
    private fun u8(d: ByteArray, i: Int) = d[i].toInt() and 0xFF
    private fun be16(d: ByteArray, i: Int) = (u8(d, i) shl 8) or u8(d, i + 1)
    private fun le16(d: ByteArray, i: Int) = u8(d, i) or (u8(d, i + 1) shl 8)
    private fun be32(d: ByteArray, i: Int) = (be16(d, i).toLong() shl 16) or be16(d, i + 2).toLong()
    private fun le32(d: ByteArray, i: Int) = le16(d, i).toLong() or (le16(d, i + 2).toLong() shl 16)
    private fun le24(d: ByteArray, i: Int) = u8(d, i) or (u8(d, i + 1) shl 8) or (u8(d, i + 2) shl 16)

    fun size(d: ByteArray): Pair<Int, Int>? {
        val mime = AssetInspector.mimeType(d)
        val r = when (mime) {
            "image/png" -> if (d.size >= 24) Pair(be32(d, 16).toInt(), be32(d, 20).toInt()) else null
            "image/gif" -> if (d.size >= 10) Pair(le16(d, 6), le16(d, 8)) else null
            "image/bmp" -> if (d.size >= 26) Pair(le32(d, 18).toInt(), Math.abs(le32(d, 22).toInt())) else null
            "image/webp" -> webp(d)
            "image/jpeg" -> jpeg(d)
            "image/tiff" -> tiff(d, 0, d.size)
            "image/heic", "image/avif" -> heif(d)
            else -> null
        } ?: return null
        return if (r.first > 0 && r.second > 0) r else null
    }

    fun orientation(d: ByteArray): Int? = when (AssetInspector.mimeType(d)) {
        "image/jpeg" -> {
            var i = 2
            var found: Int? = null
            while (i + 4 <= d.size) {
                if (u8(d, i) != 0xFF) break
                val marker = u8(d, i + 1)
                if (marker == 0xFF) { i++; continue }
                if (marker == 0xD8 || marker in 0xD0..0xD7 || marker == 0x01) { i += 2; continue }
                if (marker == 0xDA || marker in 0xC0..0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) break
                val len = be16(d, i + 2)
                if (marker == 0xE1 && i + 10 <= d.size && String(d, i + 4, 4, Charsets.US_ASCII) == "Exif") {
                    exifOrientation(d, i + 10, minOf(d.size, i + 2 + len))?.let { found = it }
                }
                i += 2 + len
            }
            found
        }
        "image/tiff" -> tiffTags(d, 0, d.size)?.third
        else -> null
    }

    private fun webp(d: ByteArray): Pair<Int, Int>? {
        if (d.size < 30) return null
        return when (String(d, 12, 4, Charsets.US_ASCII)) {
            "VP8 " -> Pair(le16(d, 26) and 0x3FFF, le16(d, 28) and 0x3FFF)
            "VP8L" -> {
                val bits = le32(d, 21)
                Pair(((bits and 0x3FFF) + 1).toInt(), (((bits shr 14) and 0x3FFF) + 1).toInt())
            }
            "VP8X" -> Pair(le24(d, 24) + 1, le24(d, 27) + 1)
            else -> null
        }
    }

    private fun jpeg(d: ByteArray): Pair<Int, Int>? {
        var i = 2
        var orientation = 1
        while (i + 4 <= d.size) {
            if (u8(d, i) != 0xFF) return null
            val marker = u8(d, i + 1)
            if (marker == 0xFF) { i++; continue }
            if (marker == 0xD8 || marker in 0xD0..0xD7 || marker == 0x01) { i += 2; continue }
            val len = be16(d, i + 2)
            if (marker == 0xE1 && i + 10 <= d.size && String(d, i + 4, 4, Charsets.US_ASCII) == "Exif") {
                exifOrientation(d, i + 10, minOf(d.size, i + 2 + len))?.let { orientation = it }
            }
            if (marker in 0xC0..0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
                if (i + 9 > d.size) return null
                val h = be16(d, i + 5)
                val w = be16(d, i + 7)
                return if (orientation in 5..8) Pair(h, w) else Pair(w, h)
            }
            i += 2 + len
        }
        return null
    }

    /** Reads IFD0 of a TIFF structure at `start`; returns (width, height, orientation). */
    private fun tiffTags(d: ByteArray, start: Int, end: Int): Triple<Int?, Int?, Int?>? {
        if (start + 8 > end) return null
        val little = u8(d, start) == 0x49
        fun r16(o: Int) = if (little) le16(d, start + o) else be16(d, start + o)
        fun r32(o: Int) = if (little) le32(d, start + o) else be32(d, start + o)
        val ifd = r32(4).toInt()
        if (ifd < 0 || start + ifd + 2 > end) return null
        val n = r16(ifd)
        var w: Int? = null
        var h: Int? = null
        var o: Int? = null
        for (k in 0 until n) {
            val e = ifd + 2 + k * 12
            if (start + e + 12 > end) break
            val tag = r16(e)
            val type = r16(e + 2)
            val value = if (type == 3) r16(e + 8) else r32(e + 8).toInt()
            when (tag) {
                0x0100 -> w = value
                0x0101 -> h = value
                0x0112 -> o = value
            }
        }
        return Triple(w, h, o)
    }

    private fun exifOrientation(d: ByteArray, start: Int, end: Int): Int? = tiffTags(d, start, end)?.third

    private fun tiff(d: ByteArray, start: Int, end: Int): Pair<Int, Int>? {
        val (w, h, o) = tiffTags(d, start, end) ?: return null
        if (w == null || h == null) return null
        return if (o in 5..8) Pair(h, w) else Pair(w, h)
    }

    /**
     * HEIF/AVIF: the size of the primary item (`pitm`), from the `ispe` property associated with it in
     * `ipma` (rotated by its `irot`: 90°/270° swap width and height), like ImageIO. Grid-coded images
     * (iPhone, macOS and Samsung "high efficiency" photos) list the tiles' `ispe` first, so the first
     * `ispe` box is not the image size. Files without `pitm`/`ipma` fall back to the first `ispe`.
     */
    private fun heif(d: ByteArray): Pair<Int, Int>? {
        class Prop(val type: String, val body: Int, val end: Int)
        val props = ArrayList<Prop>()
        var primary: Long? = null
        val associations = HashMap<Long, List<Int>>()

        fun parseIpma(body: Int, end: Int) {
            if (body + 8 > end) return
            val version = u8(d, body)
            val wideIndex = (u8(d, body + 3) and 1) == 1
            var i = body + 4
            val count = be32(d, i); i += 4
            var n = 0L
            while (n < count && i < end) {
                val itemId: Long
                if (version < 1) { if (i + 2 > end) return; itemId = be16(d, i).toLong(); i += 2 }
                else { if (i + 4 > end) return; itemId = be32(d, i); i += 4 }
                if (i + 1 > end) return
                val k = u8(d, i); i += 1
                val indices = ArrayList<Int>(k)
                for (j in 0 until k) {
                    if (wideIndex) { if (i + 2 > end) return; indices.add(be16(d, i) and 0x7FFF); i += 2 }
                    else { if (i + 1 > end) return; indices.add(u8(d, i) and 0x7F); i += 1 }
                }
                if (!associations.containsKey(itemId)) associations[itemId] = indices
                n++
            }
        }

        fun walk(start: Int, end: Int, depth: Int) {
            var i = start
            while (i + 8 <= end && depth < 8) {
                var len = be32(d, i)
                val type = String(d, i + 4, 4, Charsets.US_ASCII)
                var header = 8
                if (len == 1L && i + 16 <= end) {
                    len = (be32(d, i + 8) shl 32) or be32(d, i + 12); header = 16
                } else if (len == 0L) len = (end - i).toLong()
                if (len < header || i + len > end) return
                val boxEnd = (i + len).toInt()
                val body = i + header
                when (type) {
                    "meta" -> walk(body + 4, boxEnd, depth + 1)
                    "iprp" -> walk(body, boxEnd, depth + 1)
                    "ipco" -> {
                        // Children in order: `ipma` refers to them by 1-based index.
                        var j = body
                        while (j + 8 <= boxEnd) {
                            var plen = be32(d, j)
                            var pheader = 8
                            if (plen == 1L && j + 16 <= boxEnd) { plen = (be32(d, j + 8) shl 32) or be32(d, j + 12); pheader = 16 }
                            else if (plen == 0L) plen = (boxEnd - j).toLong()
                            if (plen < pheader || j + plen > boxEnd) break
                            props.add(Prop(String(d, j + 4, 4, Charsets.US_ASCII), j + pheader, (j + plen).toInt()))
                            j = (j + plen).toInt()
                        }
                    }
                    "ipma" -> parseIpma(body, boxEnd)
                    "pitm" -> if (body + 6 <= boxEnd) {
                        primary = if (u8(d, body) == 0) be16(d, body + 4).toLong()
                        else if (body + 8 <= boxEnd) be32(d, body + 4) else null
                    }
                }
                i = boxEnd
            }
        }
        walk(0, d.size, 0)

        fun ispe(p: Prop): Pair<Int, Int>? =
            if (p.body + 12 <= p.end) Pair(be32(d, p.body + 4).toInt(), be32(d, p.body + 8).toInt()) else null
        fun quarterTurn(p: Prop): Boolean = p.body < p.end && (u8(d, p.body) and 0x3) % 2 == 1

        val associated = primary?.let { associations[it] }?.mapNotNull { props.getOrNull(it - 1) }
        val size: Pair<Int, Int>
        val rotated: Boolean
        if (associated != null && associated.any { it.type == "ispe" }) {
            size = ispe(associated.first { it.type == "ispe" }) ?: return null
            rotated = associated.any { it.type == "irot" && quarterTurn(it) }
        } else {
            size = props.firstOrNull { it.type == "ispe" }?.let(::ispe) ?: return null
            rotated = props.any { it.type == "irot" && quarterTurn(it) }
        }
        return if (rotated) Pair(size.second, size.first) else size
    }
}
