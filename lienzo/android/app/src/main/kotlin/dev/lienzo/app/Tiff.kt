package dev.lienzo.app

import java.nio.ByteBuffer
import java.util.zip.DataFormatException
import java.util.zip.Inflater

/** A TIFF that [Tiff] cannot read (damaged, or a variant it does not implement). */
class TiffFormatException(message: String) : Exception(message)

/**
 * Pixels of the first image of a TIFF: ARGB, not premultiplied, row-major, as stored (before [orientation]),
 * possibly subsampled ([sample]: every `sample`-th pixel of every `sample`-th row of the full image).
 */
class TiffRaster(val width: Int, val height: Int, val pixels: IntArray, val orientation: Int, val sample: Int)

/**
 * A TIFF reader for image cards. The Mac stores TIFF as it gets it (pasteboards from Preview, Keynote or Pages
 * carry only TIFF; `.tif` files are accepted), the cores accept it as an image, and Android cannot decode it: this
 * reads the first image (IFD0, the one whose size the cores record) so such cards show their picture.
 *
 * Supported: little and big endian; strips and tiles; chunky and planar layouts; no compression, LZW, Deflate
 * (8 and 32946) and PackBits; horizontal predictor; bilevel, grayscale (1, 2, 4, 8 and 16 bits; WhiteIsZero and
 * BlackIsZero), palette (1–8 bits), RGB and CMYK (8 and 16 bits), with associated or unassociated alpha.
 * Not supported (a [TiffFormatException]): BigTIFF, JPEG and CCITT compression, YCbCr and CIE Lab, floating-point
 * or signed samples. Pure Kotlin over a [ByteBuffer] (a memory-mapped file on the device), so it is unit-tested
 * on the JVM.
 */
object Tiff {
    /** "II*\0" or "MM\0*": a classic TIFF header. */
    fun isTiff(head: ByteArray): Boolean =
        head.size >= 4 && ((head[0] == 0x49.toByte() && head[1] == 0x49.toByte() && head[2] == 0x2A.toByte() && head[3] == 0.toByte()) ||
            (head[0] == 0x4D.toByte() && head[1] == 0x4D.toByte() && head[2] == 0.toByte() && head[3] == 0x2A.toByte()))

    /** Width and height of the first image, as stored (orientation not applied), and its orientation (1–8). */
    fun size(data: ByteBuffer): Triple<Int, Int, Int> {
        val ifd = Ifd.read(data)
        return Triple(ifd.width, ifd.height, ifd.orientation)
    }

    /**
     * The smallest power of two `s` (≥ 1) such that the image subsampled by `s` still covers `targetW × targetH`
     * (≤ 0 = no requirement), and its pixels fit [maxPixels].
     */
    fun sampleFor(width: Int, height: Int, targetW: Int, targetH: Int, maxPixels: Long = MAX_PIXELS): Int {
        var s = 1
        fun covers(n: Int) = (targetW <= 0 || width / n >= targetW) && (targetH <= 0 || height / n >= targetH)
        if (targetW > 0 || targetH > 0) while (s < 1 shl 14 && covers(s * 2)) s *= 2
        while (s < 1 shl 14 && ceilDiv(width, s).toLong() * ceilDiv(height, s) > maxPixels) s *= 2
        return s
    }

    /** Decodes the first image, keeping every `sample`-th pixel and row. */
    fun decode(data: ByteBuffer, sample: Int = 1): TiffRaster {
        require(sample >= 1)
        val ifd = Ifd.read(data)
        return Decoder(data, ifd, sample).run()
    }

    /** Pixel budget of one decoded image (64 MB of ARGB). */
    const val MAX_PIXELS = 16L * 1024 * 1024

    /** Largest width, height, tile width or tile length accepted. */
    private const val MAX_SIDE = 1L shl 18

    /** Largest decompressed strip or tile accepted (a damaged file must not exhaust the heap). */
    private const val MAX_SEGMENT_BYTES = 256L * 1024 * 1024

    private fun ceilDiv(a: Int, b: Int) = (a + b - 1) / b

    private class Ifd(
        val little: Boolean,
        val width: Int,
        val height: Int,
        val bits: Int,
        val samples: Int,
        val compression: Int,
        val photometric: Int,
        val planar: Int,
        val predictor: Int,
        val orientation: Int,
        val extra: Int,
        val colorMap: IntArray?,
        val segW: Int,
        val segH: Int,
        val offsets: LongArray,
        val counts: LongArray,
    ) {
        companion object {
            fun read(d: ByteBuffer): Ifd {
                if (d.limit() < 8) throw TiffFormatException("too short")
                val little = when {
                    d.get(0) == 0x49.toByte() && d.get(1) == 0x49.toByte() -> true
                    d.get(0) == 0x4D.toByte() && d.get(1) == 0x4D.toByte() -> false
                    else -> throw TiffFormatException("not a TIFF")
                }
                fun u16(at: Long): Int {
                    if (at < 0 || at + 2 > d.limit()) throw TiffFormatException("offset $at out of range")
                    val a = d.get(at.toInt()).toInt() and 0xFF
                    val b = d.get(at.toInt() + 1).toInt() and 0xFF
                    return if (little) a or (b shl 8) else (a shl 8) or b
                }
                fun u32(at: Long): Long = if (little) u16(at).toLong() or (u16(at + 2).toLong() shl 16) else (u16(at).toLong() shl 16) or u16(at + 2).toLong()
                when (u16(2)) {
                    42 -> Unit
                    43 -> throw TiffFormatException("BigTIFF is not supported")
                    else -> throw TiffFormatException("not a TIFF")
                }
                val start = u32(4)
                val n = u16(start)
                val tags = HashMap<Int, LongArray>()
                for (k in 0 until n) {
                    val e = start + 2 + k * 12L
                    val tag = u16(e)
                    val type = u16(e + 2)
                    val count = u32(e + 4)
                    val size = when (type) {
                        1, 2, 6, 7 -> 1
                        3, 8 -> 2
                        4, 9, 11, 13 -> 4
                        5, 10, 12 -> 8
                        else -> continue
                    }
                    if (type !in setOf(1, 3, 4, 13)) continue // only unsigned integers are needed
                    if (count > 1L shl 24) throw TiffFormatException("tag $tag has $count values")
                    val at = if (count * size <= 4) e + 8 else u32(e + 8)
                    tags[tag] = LongArray(count.toInt()) { i ->
                        when (size) {
                            1 -> {
                                val p = at + i
                                if (p >= d.limit()) throw TiffFormatException("offset $p out of range")
                                (d.get(p.toInt()).toInt() and 0xFF).toLong()
                            }
                            2 -> u16(at + 2L * i).toLong()
                            else -> u32(at + 4L * i)
                        }
                    }
                }
                fun one(tag: Int, default: Long? = null): Long =
                    tags[tag]?.firstOrNull() ?: default ?: throw TiffFormatException("missing tag $tag")
                val width = one(256)
                val height = one(257)
                if (width !in 1..MAX_SIDE || height !in 1..MAX_SIDE) throw TiffFormatException("bad size ${width}x$height")
                val samples = one(277, 1).toInt()
                if (samples !in 1..8) throw TiffFormatException("$samples samples per pixel")
                val bitList = tags[258] ?: longArrayOf(1)
                val bits = bitList.first().toInt()
                if (bitList.any { it.toInt() != bits }) throw TiffFormatException("mixed bits per sample")
                if (bits !in setOf(1, 2, 4, 8, 16)) throw TiffFormatException("$bits bits per sample")
                tags[339]?.let { f -> if (f.any { it != 1L }) throw TiffFormatException("sample format ${f.first()}") }
                val tiled = 322 in tags
                val segW = if (tiled) one(322) else width
                val segH = if (tiled) one(323) else minOf(one(278, height), height)
                if (segW !in 1..MAX_SIDE || segH !in 1..MAX_SIDE) throw TiffFormatException("bad strip or tile size ${segW}x$segH")
                val offsets = (if (tiled) tags[324] else tags[273]) ?: throw TiffFormatException("no image data")
                val counts = (if (tiled) tags[325] else tags[279]) ?: throw TiffFormatException("no image data")
                return Ifd(
                    little = little, width = width.toInt(), height = height.toInt(), bits = bits, samples = samples,
                    compression = one(259, 1).toInt(), photometric = one(262, if (samples >= 3) 2 else 1).toInt(),
                    planar = one(284, 1).toInt(), predictor = one(317, 1).toInt(),
                    orientation = one(274, 1).toInt().takeIf { it in 1..8 } ?: 1,
                    extra = tags[338]?.firstOrNull()?.toInt() ?: -1,
                    colorMap = tags[320]?.let { m -> IntArray(m.size) { m[it].toInt() } },
                    segW = segW.toInt(), segH = segH.toInt(), offsets = offsets, counts = counts,
                )
            }
        }
    }

    private class Decoder(private val data: ByteBuffer, private val ifd: Ifd, private val sample: Int) {
        private val colorChannels = when (ifd.photometric) {
            0, 1, 3 -> 1
            2 -> 3
            5 -> 4
            else -> throw TiffFormatException("photometric interpretation ${ifd.photometric}")
        }
        private val alphaIndex: Int
        private val premultiplied: Boolean

        init {
            if (ifd.samples < colorChannels) throw TiffFormatException("${ifd.samples} samples for photometric ${ifd.photometric}")
            if (ifd.compression !in setOf(1, 5, 8, 32946, 32773)) throw TiffFormatException("compression ${ifd.compression}")
            if (ifd.predictor !in setOf(1, 2)) throw TiffFormatException("predictor ${ifd.predictor}")
            if (ifd.planar !in setOf(1, 2)) throw TiffFormatException("planar configuration ${ifd.planar}")
            if (ifd.bits < 8 && (colorChannels != 1 || ifd.samples != 1)) throw TiffFormatException("${ifd.bits}-bit color")
            if (ifd.photometric == 3) {
                if (ifd.bits > 8) throw TiffFormatException("${ifd.bits}-bit palette")
                val map = ifd.colorMap ?: throw TiffFormatException("palette without a color map")
                if (map.size < 3 * (1 shl ifd.bits)) throw TiffFormatException("short color map")
            }
            val hasAlpha = ifd.samples > colorChannels && ifd.extra in setOf(1, 2)
            alphaIndex = if (hasAlpha) colorChannels else -1
            premultiplied = hasAlpha && ifd.extra == 1
        }

        private val planes = if (ifd.planar == 2) ifd.samples else 1
        /** Samples interleaved in one segment row. */
        private val rowSamples = if (ifd.planar == 2) 1 else ifd.samples
        private val across = ceilDiv(ifd.width, ifd.segW)
        private val down = ceilDiv(ifd.height, ifd.segH)
        private val rowBytes = (ifd.segW.toLong() * rowSamples * ifd.bits + 7) / 8

        private val outW = ceilDiv(ifd.width, sample)
        private val outH = ceilDiv(ifd.height, sample)
        private val pixels = if (outW.toLong() * outH > MAX_PIXELS) throw TiffFormatException("${outW}x$outH is too large (subsample it)") else IntArray(outW * outH)

        fun run(): TiffRaster {
            val segments = across.toLong() * down * planes
            if (ifd.offsets.size < segments || ifd.counts.size < segments) throw TiffFormatException("missing strips or tiles")
            val perPlane = across * down
            if (rowBytes * ifd.segH > MAX_SEGMENT_BYTES) throw TiffFormatException("strip or tile too large")
            for (sy in 0 until down) {
                val y0 = sy * ifd.segH
                val rows = minOf(ifd.segH, ifd.height - y0)
                // Skip segments without a kept row (subsampling).
                if ((y0 until y0 + rows).none { it % sample == 0 }) continue
                for (sx in 0 until across) {
                    val index = sy * across + sx
                    val segments = Array(planes) { p -> segment(p * perPlane + index) }
                    blit(segments, sx * ifd.segW, y0, rows)
                }
            }
            return TiffRaster(outW, outH, pixels, ifd.orientation, sample)
        }

        /** Decompressed bytes of one strip or tile (with the predictor undone). */
        private fun segment(i: Int): ByteBuffer {
            val offset = ifd.offsets[i]
            val count = ifd.counts[i]
            val limit = data.limit().toLong()
            if (offset < 0 || offset > limit) throw TiffFormatException("strip or tile outside the file")
            // Some writers record a byte count that runs past the end of the file: read what is there.
            val available = minOf(count, limit - offset).toInt()
            val raw = data.duplicate().apply { limit(offset.toInt() + available); position(offset.toInt()) }.slice()
            val expected = (rowBytes * ifd.segH).toInt()
            val out: ByteBuffer = when (ifd.compression) {
                1 -> if (ifd.predictor == 2) ByteBuffer.wrap(ByteArray(expected).also { raw.duplicate().get(it, 0, minOf(expected, available)) }) else raw
                5 -> ByteBuffer.wrap(lzw(raw, expected))
                8, 32946 -> ByteBuffer.wrap(inflate(raw, expected))
                32773 -> ByteBuffer.wrap(packBits(raw, expected))
                else -> throw TiffFormatException("compression ${ifd.compression}")
            }
            if (ifd.predictor == 2) unpredict(out.array())
            return out
        }

        /** Horizontal differencing (Predictor 2), per row, in place. */
        private fun unpredict(b: ByteArray) {
            val stride = rowSamples
            val rb = rowBytes.toInt()
            for (r in 0 until ifd.segH) {
                val start = r * rb
                if (start + rb > b.size) break
                when (ifd.bits) {
                    8 -> for (i in start + stride until start + rb) b[i] = (b[i] + b[i - stride]).toByte()
                    16 -> {
                        val n = rb / 2
                        for (k in stride until n) {
                            val at = start + 2 * k
                            val prev = start + 2 * (k - stride)
                            val v = (read16(b, at) + read16(b, prev)) and 0xFFFF
                            write16(b, at, v)
                        }
                    }
                    else -> throw TiffFormatException("predictor with ${ifd.bits}-bit samples")
                }
            }
        }

        private fun read16(b: ByteArray, at: Int): Int {
            val x = b[at].toInt() and 0xFF
            val y = b[at + 1].toInt() and 0xFF
            return if (ifd.little) x or (y shl 8) else (x shl 8) or y
        }

        private fun write16(b: ByteArray, at: Int, v: Int) {
            if (ifd.little) { b[at] = v.toByte(); b[at + 1] = (v shr 8).toByte() } else { b[at] = (v shr 8).toByte(); b[at + 1] = v.toByte() }
        }

        /** Sample `index` (in samples from the row start) of the row at byte `rowStart`, raw (not scaled). */
        private fun raw(seg: ByteBuffer, rowStart: Int, index: Int): Int {
            return when (ifd.bits) {
                8 -> at(seg, rowStart + index)
                16 -> {
                    val p = rowStart + 2 * index
                    val x = at(seg, p)
                    val y = at(seg, p + 1)
                    if (ifd.little) x or (y shl 8) else (x shl 8) or y
                }
                else -> {
                    val bit = index * ifd.bits
                    val byte = at(seg, rowStart + bit / 8)
                    (byte shr (8 - ifd.bits - bit % 8)) and ((1 shl ifd.bits) - 1)
                }
            }
        }

        /** Short strips (a truncated file) read as zeros rather than failing the whole image. */
        private fun at(seg: ByteBuffer, i: Int): Int = if (i < seg.limit()) seg.get(i).toInt() and 0xFF else 0

        /** Raw sample scaled to 0–255. */
        private fun scaled(v: Int): Int = when (ifd.bits) {
            8 -> v
            16 -> v ushr 8
            else -> v * 255 / ((1 shl ifd.bits) - 1)
        }

        private fun blit(segments: Array<ByteBuffer>, x0: Int, y0: Int, rows: Int) {
            val cols = minOf(ifd.segW, ifd.width - x0)
            val rb = rowBytes.toInt()
            val values = IntArray(ifd.samples)
            for (r in 0 until rows) {
                val y = y0 + r
                if (y % sample != 0) continue
                val out = (y / sample) * outW
                val rowStart = r * rb
                var c = (sample - x0 % sample) % sample
                while (c < cols) {
                    val x = x0 + c
                    for (s in 0 until ifd.samples) {
                        values[s] = if (planes == 1) raw(segments[0], rowStart, c * ifd.samples + s) else raw(segments[s], rowStart, c)
                    }
                    pixels[out + x / sample] = argb(values)
                    c += sample
                }
            }
        }

        private fun argb(v: IntArray): Int {
            var a = if (alphaIndex >= 0) scaled(v[alphaIndex]) else 255
            var r: Int
            var g: Int
            var b: Int
            when (ifd.photometric) {
                0 -> { r = 255 - scaled(v[0]); g = r; b = r }
                1 -> { r = scaled(v[0]); g = r; b = r }
                3 -> {
                    val map = ifd.colorMap!!
                    val n = 1 shl ifd.bits
                    val i = v[0]
                    r = map[i] ushr 8; g = map[n + i] ushr 8; b = map[2 * n + i] ushr 8
                }
                5 -> {
                    val k = scaled(v[3])
                    r = (255 - scaled(v[0])) * (255 - k) / 255
                    g = (255 - scaled(v[1])) * (255 - k) / 255
                    b = (255 - scaled(v[2])) * (255 - k) / 255
                }
                else -> { r = scaled(v[0]); g = scaled(v[1]); b = scaled(v[2]) }
            }
            if (premultiplied) {
                if (a == 0) { r = 0; g = 0; b = 0 } else if (a < 255) {
                    r = minOf(255, (r * 255 + a / 2) / a)
                    g = minOf(255, (g * 255 + a / 2) / a)
                    b = minOf(255, (b * 255 + a / 2) / a)
                }
            }
            a = a.coerceIn(0, 255)
            return (a shl 24) or (r shl 16) or (g shl 8) or b
        }
    }

    /** TIFF LZW (MSB-first codes of 9–12 bits, early change). Stops at `expected` bytes or the end of the data. */
    internal fun lzw(src: ByteBuffer, expected: Int): ByteArray {
        val out = ByteArray(expected)
        if (src.limit() >= 2 && src.get(0) == 0.toByte() && (src.get(1).toInt() and 1) == 1) {
            throw TiffFormatException("old-style LZW is not supported")
        }
        val prefix = IntArray(4096)
        val suffix = ByteArray(4096)
        val first = ByteArray(4096)
        val length = IntArray(4096)
        for (i in 0 until 256) { suffix[i] = i.toByte(); first[i] = i.toByte(); length[i] = 1; prefix[i] = -1 }
        var next = 258
        var width = 9
        var old = -1
        var pos = 0
        var bitBuf = 0L
        var bitCount = 0
        var inPos = 0
        val inLen = src.limit()

        fun emit(code: Int) {
            val len = length[code]
            var c = code
            var p = pos + len - 1
            while (c >= 0) {
                if (p < expected) out[p] = suffix[c]
                p--
                c = prefix[c]
            }
            pos += len
        }

        while (pos < expected) {
            while (bitCount < width && inPos < inLen) {
                bitBuf = (bitBuf shl 8) or (src.get(inPos++).toLong() and 0xFF)
                bitCount += 8
            }
            if (bitCount < width) break
            val code = ((bitBuf shr (bitCount - width)) and ((1L shl width) - 1)).toInt()
            bitCount -= width
            if (code == 256) {
                next = 258; width = 9; old = -1
                continue
            }
            if (code == 257) break
            if (old == -1) {
                if (code > 255) throw TiffFormatException("bad LZW data")
                emit(code)
                old = code
                continue
            }
            val added: Int
            if (code < next) {
                emit(code)
                added = first[code].toInt()
            } else if (code == next) {
                added = first[old].toInt()
            } else {
                throw TiffFormatException("bad LZW code $code")
            }
            if (next < 4096) {
                prefix[next] = old
                suffix[next] = added.toByte()
                first[next] = first[old]
                length[next] = length[old] + 1
                if (code == next) emit(next)
                next++
                if (next >= (1 shl width) - 1 && width < 12) width++
            } else if (code == next) {
                throw TiffFormatException("bad LZW code $code")
            }
            old = code
        }
        return out
    }

    internal fun inflate(src: ByteBuffer, expected: Int): ByteArray {
        val out = ByteArray(expected)
        val input = ByteArray(src.limit()).also { src.duplicate().apply { position(0) }.get(it) }
        val inflater = Inflater()
        try {
            inflater.setInput(input)
            var n = 0
            while (n < expected && !inflater.finished()) {
                val k = inflater.inflate(out, n, expected - n)
                if (k == 0 && (inflater.needsInput() || inflater.needsDictionary())) break
                n += k
            }
        } catch (e: DataFormatException) {
            throw TiffFormatException("bad Deflate data")
        } finally {
            inflater.end()
        }
        return out
    }

    internal fun packBits(src: ByteBuffer, expected: Int): ByteArray {
        val out = ByteArray(expected)
        var i = 0
        var o = 0
        val n = src.limit()
        while (i < n && o < expected) {
            val h = src.get(i++).toInt()
            when {
                h >= 0 -> {
                    val count = minOf(h + 1, n - i, expected - o)
                    for (k in 0 until count) out[o + k] = src.get(i + k)
                    i += h + 1
                    o += count
                }
                h != -128 -> {
                    if (i >= n) break
                    val b = src.get(i++)
                    val count = minOf(1 - h, expected - o)
                    for (k in 0 until count) out[o + k] = b
                    o += count
                }
            }
        }
        return out
    }
}
