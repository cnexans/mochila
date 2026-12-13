package dev.lecturas.core

import java.io.File
import java.io.RandomAccessFile
import java.util.zip.CRC32
import java.util.zip.DataFormatException
import java.util.zip.Inflater

// Exchange/Zip.swift of LecturasCore: the deterministic zip writer of `.lecturas` and the bounded reader of EPUB and
// `.lecturas` (docs/SPEC.md «Security» Zip). Same bytes and the same rules as the Swift core.

/**
 * Writes a classic zip (no zip64) of **stored** entries, deterministically: DOS time 1980-01-01 00:00, no extra
 * fields, the UTF-8 name flag set, version 2.0, no data descriptors (sizes and CRC are patched into the local header
 * after the data is written). Total size ≤ 4 GiB − 1.
 */
class ZipWriter(val file: File) : AutoCloseable {
    private val out: RandomAccessFile = try {
        file.delete()
        RandomAccessFile(file, "rw")
    } catch (e: java.io.IOException) {
        throw Errors.ioError("No se puede escribir ${file.name}")
    }
    private val central = java.io.ByteArrayOutputStream()
    private var count = 0
    private var offset = 0L
    private var closed = false

    private fun write(d: ByteArray, off: Int = 0, len: Int = d.size) {
        try { out.write(d, off, len) } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede escribir ${file.name}: ${SystemErrorText.spanish(e)}")
        }
        offset += len
        if (offset > MAX_SIZE) throw Errors.invalid("El archivo supera 4 GiB, el máximo de un .lecturas")
    }

    private fun localHeader(name: ByteArray, crc: Long, size: Long): ByteArray {
        val h = Bytes()
        h.u32(0x0403_4B50).u16(20).u16(0x0800).u16(0).u16(DOS_TIME).u16(DOS_DATE).u32(crc).u32(size).u32(size)
        h.u16(name.size).u16(0).raw(name)
        return h.bytes()
    }

    private fun record(name: ByteArray, crc: Long, size: Long, headerOffset: Long) {
        val c = Bytes()
        c.u32(0x0201_4B50).u16(20).u16(20).u16(0x0800).u16(0).u16(DOS_TIME).u16(DOS_DATE).u32(crc).u32(size).u32(size)
        c.u16(name.size).u16(0).u16(0).u16(0).u16(0).u32(0).u32(headerOffset).raw(name)
        central.write(c.bytes())
        count += 1
    }

    fun add(name: String, data: ByteArray) {
        val n = name.toByteArray(Charsets.UTF_8)
        val start = offset
        val crc = CRC32().apply { update(data) }.value
        write(localHeader(n, crc, data.size.toLong()))
        write(data)
        record(n, crc, data.size.toLong(), start)
    }

    /** Adds a file's bytes, streamed in 1 MiB chunks (books up to 2 GiB). `isCancelled` is checked between chunks. */
    fun add(name: String, source: File, isCancelled: () -> Boolean = { false }) {
        val n = name.toByteArray(Charsets.UTF_8)
        val start = offset
        write(localHeader(n, 0, 0))
        val crc = CRC32()
        var size = 0L
        try {
            java.io.FileInputStream(source).use { input ->
                val buf = ByteArray(1 shl 20)
                while (true) {
                    if (isCancelled()) throw Errors.cancelled
                    val r = input.read(buf)
                    if (r <= 0) break
                    crc.update(buf, 0, r)
                    size += r
                    write(buf, 0, r)
                }
            }
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede leer ${source.name}: ${SystemErrorText.spanish(e)}")
        }
        if (size > MAX_SIZE) throw Errors.invalid("Entrada demasiado grande para un .lecturas")
        try {
            out.seek(start + 14)
            out.write(Bytes().u32(crc.value).u32(size).u32(size).bytes())
            out.seek(out.length())
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede escribir ${file.name}: ${SystemErrorText.spanish(e)}")
        }
        record(n, crc.value, size, start)
    }

    /** Writes the central directory and the end record, flushes and closes. */
    fun finish() {
        val cdOffset = offset
        val cd = central.toByteArray()
        write(cd)
        write(Bytes().u32(0x0605_4B50).u16(0).u16(0).u16(count).u16(count).u32(cd.size.toLong()).u32(cdOffset).u16(0).bytes())
        try {
            out.fd.sync()
            out.close()
            closed = true
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede escribir ${file.name}: ${SystemErrorText.spanish(e)}")
        }
    }

    override fun close() {
        if (!closed) runCatching { out.close() }
        closed = true
    }

    /** Little-endian byte builder. */
    private class Bytes {
        private val b = java.io.ByteArrayOutputStream()
        fun u16(v: Int) = apply { b.write(v and 0xFF); b.write((v shr 8) and 0xFF) }
        fun u32(v: Long) = apply { for (k in 0 until 4) b.write(((v shr (8 * k)) and 0xFF).toInt()) }
        fun u32(v: Int) = u32(v.toLong() and 0xFFFF_FFFFL)
        fun raw(d: ByteArray) = apply { b.write(d) }
        fun bytes(): ByteArray = b.toByteArray()
    }

    companion object {
        const val DOS_TIME = 0
        const val DOS_DATE = (0 shl 9) or (1 shl 5) or 1
        const val MAX_SIZE = 0xFFFF_FFFFL
    }
}

/** Limits of the bounded zip reader (docs/SPEC.md «Security» Zip). */
data class ZipLimits(
    val maxEntries: Int = 10_000,
    val maxCentralDirectory: Int = 16 shl 20,
    /** Uncompressed bytes of one entry (`read`). */
    val maxEntryBytes: Int = 256 shl 20,
    val maxTotalBytes: Long = 2L shl 30,
    /** Inflated ÷ compressed bytes per entry, counted while inflating (outputs below `ratioFloor` bytes are free). */
    val maxRatio: Int = 100,
    val ratioFloor: Int = 1 shl 20,
    val maxArchiveBytes: Long = 0xFFFF_FFFFL,
) {
    companion object {
        val EPUB = ZipLimits(maxArchiveBytes = 1L shl 30)
        val LECTURAS = ZipLimits()
    }
}

/** One entry of the central directory. */
data class ZipEntry(
    val name: String,
    val method: Int,
    val crc: Long,
    val compressedSize: Long,
    val size: Long,
    val headerOffset: Long,
    /** Index in the central directory (the archive's order). */
    val index: Int,
)

/**
 * A bounded reader of classic zip archives (EPUB, `.lecturas`): ≤ 10 000 entries, central directory ≤ 16 MiB, entry ≤
 * 256 MiB, total ≤ 2 GiB, deflate ratio ≤ 100:1 counted while inflating, only stored and deflate, no encryption, no
 * multi-disk, no zip64, no duplicate names (NFC, case-insensitive), CRC-32 checked, names UTF-8 without NUL, absolute
 * paths, drive letters, `\` or `..` segments, ≤ 1024 bytes. Names are never used as file system paths.
 */
class ZipReader(val file: File, val limits: ZipLimits = ZipLimits(), what: String = "El archivo") : AutoCloseable {
    val entries: List<ZipEntry>
    private val handle: RandomAccessFile
    private val fileSize: Long
    private val byName = HashMap<String, Int>()

    init {
        handle = try { RandomAccessFile(file, "r") } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede leer ${file.name}: ${SystemErrorText.spanish(e)}")
        }
        try {
            fileSize = handle.length()
            fun bad(m: String) = Errors.invalid("$what no es un zip válido: $m")
            if (fileSize < 22) throw bad("demasiado corto")
            if (fileSize > limits.maxArchiveBytes) throw Errors.invalid("$what es demasiado grande")
            val tailLen = minOf(fileSize, 65_557L)
            val tail = read(fileSize - tailLen, tailLen.toInt())
            var eocd = -1
            var k = tail.size - 22
            while (k >= 0) {
                if (tail[k] == 0x50.toByte() && tail[k + 1] == 0x4B.toByte() && tail[k + 2] == 0x05.toByte() && tail[k + 3] == 0x06.toByte()) {
                    eocd = k; break
                }
                k -= 1
            }
            if (eocd < 0) throw bad("falta el directorio central")
            val e = eocd
            if (e >= 20 && u32(tail, e - 20) == 0x0706_4B50L) throw bad("zip64 no admitido")
            val disk = u16(tail, e + 4)
            val cdDisk = u16(tail, e + 6)
            val n = u16(tail, e + 10)
            val cdSize = u32(tail, e + 12)
            val cdOffset = u32(tail, e + 16)
            if (disk != 0 || cdDisk != 0 || u16(tail, e + 8) != n) throw bad("archivos en varios discos no admitidos")
            if (n == 0xFFFF || cdSize == 0xFFFF_FFFFL || cdOffset == 0xFFFF_FFFFL) throw bad("zip64 no admitido")
            if (n > limits.maxEntries) throw Errors.invalid("$what tiene más de ${limits.maxEntries} entradas")
            if (cdSize > limits.maxCentralDirectory) throw bad("directorio central demasiado grande")
            if (cdOffset + cdSize > fileSize) throw bad("directorio central fuera del archivo")
            val cd = read(cdOffset, cdSize.toInt())
            val list = ArrayList<ZipEntry>()
            val seen = HashSet<String>()
            var p = 0
            var total = 0L
            for (index in 0 until n) {
                if (p + 46 > cd.size || u32(cd, p) != 0x0201_4B50L) throw bad("entrada $index dañada")
                val flags = u16(cd, p + 8)
                val method = u16(cd, p + 10)
                val crc = u32(cd, p + 16)
                val csize = u32(cd, p + 20)
                val usize = u32(cd, p + 24)
                val nameLen = u16(cd, p + 28)
                val extraLen = u16(cd, p + 30)
                val commentLen = u16(cd, p + 32)
                val diskStart = u16(cd, p + 34)
                val off = u32(cd, p + 42)
                if (p + 46 + nameLen + extraLen + commentLen > cd.size) throw bad("entrada $index dañada")
                if (diskStart != 0) throw bad("archivos en varios discos no admitidos")
                if (flags and 0x0001 != 0 || flags and 0x0040 != 0) throw Errors.invalid("$what tiene entradas cifradas")
                if (method != 0 && method != 8) throw bad("método de compresión $method no admitido")
                if (csize == 0xFFFF_FFFFL || usize == 0xFFFF_FFFFL || off == 0xFFFF_FFFFL) throw bad("zip64 no admitido")
                if (nameLen > 1024) throw bad("nombre de entrada demasiado largo")
                val name = decodeUtf8(cd, p + 46, nameLen) ?: throw bad("nombre de entrada no es UTF-8")
                validateName(name, ::bad)
                val key = TextKey.lower(TextKey.nfc(name))
                if (!seen.add(key)) throw bad("nombre repetido «$name»")
                if (off >= fileSize) throw bad("entrada «$name» fuera del archivo")
                if (method == 0 && csize != usize) throw bad("entrada «$name» con tamaños distintos")
                total += usize
                if (total > limits.maxTotalBytes) throw Errors.invalid("$what descomprimido supera el máximo")
                list.add(ZipEntry(name, method, crc, csize, usize, off, index))
                p += 46 + nameLen + extraLen + commentLen
            }
            entries = list
            list.forEachIndexed { i, en -> byName[en.name] = i }
        } catch (t: Throwable) {
            runCatching { handle.close() }
            throw t
        }
    }

    override fun close() { runCatching { handle.close() } }

    fun entry(name: String): ZipEntry? = byName[name]?.let { entries[it] }

    /** Case-insensitive lookup (EPUB hrefs written with another case). */
    fun entryCaseInsensitive(name: String): ZipEntry? {
        entry(name)?.let { return it }
        val key = TextKey.lower(TextKey.nfc(name))
        return entries.firstOrNull { TextKey.lower(TextKey.nfc(it.name)) == key }
    }

    // The handle has one file position: every read (seek + read, or a whole entry stream) holds its lock, so the
    // reader's web view, search and indexing can share one open EPUB (Android F15: a concurrent read broke the cover).
    @Synchronized
    private fun read(at: Long, count: Int): ByteArray {
        try {
            handle.seek(at)
            val d = ByteArray(count)
            var got = 0
            while (got < count) {
                val r = handle.read(d, got, count - got)
                if (r <= 0) throw Errors.invalid("El zip está truncado")
                got += r
            }
            return d
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede leer el zip: ${SystemErrorText.spanish(e)}")
        }
    }

    /** Offset of the entry's data (after its local header). */
    private fun dataOffset(e: ZipEntry): Long {
        val h = read(e.headerOffset, 30)
        if (u32(h, 0) != 0x0403_4B50L) throw Errors.invalid("El zip tiene una entrada dañada («${e.name}»)")
        if (u16(h, 6) and 0x0001 != 0) throw Errors.invalid("El zip tiene entradas cifradas")
        val start = e.headerOffset + 30 + u16(h, 26) + u16(h, 28)
        if (start + e.compressedSize > fileSize) throw Errors.invalid("El zip está truncado («${e.name}»)")
        return start
    }

    /** The entry's bytes (≤ `maxBytes`, default `limits.maxEntryBytes`), inflated and CRC-checked. */
    fun read(e: ZipEntry, maxBytes: Int? = null): ByteArray {
        val cap = maxBytes ?: limits.maxEntryBytes
        if (e.size > cap) throw Errors.invalid("La entrada «${e.name}» es demasiado grande")
        val out = java.io.ByteArrayOutputStream(e.size.toInt())
        stream(e, cap.toLong()) { b, off, len -> out.write(b, off, len) }
        return out.toByteArray()
    }

    fun read(name: String, maxBytes: Int? = null): ByteArray? = entry(name)?.let { read(it, maxBytes) }

    /** Streams the entry's bytes to `sink` in chunks; enforces `maxBytes`, the ratio and the CRC. */
    @Synchronized
    fun stream(e: ZipEntry, maxBytes: Long, isCancelled: () -> Boolean = { false }, sink: (ByteArray, Int, Int) -> Unit) {
        val start = dataOffset(e)
        val crc = CRC32()
        var produced = 0L
        fun tooBig() = Errors.invalid("La entrada «${e.name}» es demasiado grande")
        try {
            handle.seek(start)
            if (e.method == 0) {
                var left = e.compressedSize
                val buf = ByteArray(1 shl 20)
                while (left > 0) {
                    if (isCancelled()) throw Errors.cancelled
                    val n = minOf(left, buf.size.toLong()).toInt()
                    var got = 0
                    while (got < n) {
                        val r = handle.read(buf, got, n - got)
                        if (r <= 0) throw Errors.invalid("El zip está truncado")
                        got += r
                    }
                    produced += n
                    if (produced > maxBytes) throw tooBig()
                    crc.update(buf, 0, n)
                    sink(buf, 0, n)
                    left -= n
                }
            } else {
                val ratioCap = maxOf(limits.ratioFloor.toLong(), e.compressedSize * limits.maxRatio)
                val inflater = Inflater(true)
                try {
                    var left = e.compressedSize
                    val input = ByteArray(1 shl 18)
                    val output = ByteArray(1 shl 18)
                    var fedAll = false
                    while (!inflater.finished()) {
                        if (isCancelled()) throw Errors.cancelled
                        if (inflater.needsInput()) {
                            if (left > 0) {
                                val n = minOf(left, input.size.toLong()).toInt()
                                var got = 0
                                while (got < n) {
                                    val r = handle.read(input, got, n - got)
                                    if (r <= 0) throw Errors.invalid("El zip está truncado")
                                    got += r
                                }
                                left -= n
                                inflater.setInput(input, 0, n)
                            } else if (!fedAll) {
                                // A raw deflate stream may need one dummy byte after its data (java.util.zip.Inflater).
                                fedAll = true
                                inflater.setInput(ByteArray(1), 0, 1)
                            } else {
                                throw Errors.invalid("La entrada «${e.name}» está truncada")
                            }
                        }
                        val n = try { inflater.inflate(output) } catch (x: DataFormatException) {
                            throw Errors.invalid("La entrada «${e.name}» está dañada")
                        }
                        if (n > 0) {
                            produced += n
                            if (produced > maxBytes || produced > e.size) throw tooBig()
                            if (produced > ratioCap) throw Errors.invalid("La entrada «${e.name}» se descomprime demasiado (posible bomba zip)")
                            crc.update(output, 0, n)
                            sink(output, 0, n)
                        } else if (inflater.needsDictionary()) {
                            throw Errors.invalid("La entrada «${e.name}» está dañada")
                        }
                    }
                } finally {
                    inflater.end()
                }
            }
        } catch (x: java.io.IOException) {
            throw Errors.ioError("No se puede leer el zip: ${x.message}")
        }
        if (produced != e.size) throw Errors.invalid("La entrada «${e.name}» no tiene el tamaño declarado")
        if (crc.value != e.crc) throw Errors.invalid("La entrada «${e.name}» está dañada (CRC)")
    }

    companion object {
        fun u16(d: ByteArray, i: Int): Int = (d[i].toInt() and 0xFF) or ((d[i + 1].toInt() and 0xFF) shl 8)
        fun u32(d: ByteArray, i: Int): Long =
            (d[i].toLong() and 0xFF) or ((d[i + 1].toLong() and 0xFF) shl 8) or ((d[i + 2].toLong() and 0xFF) shl 16) or
                ((d[i + 3].toLong() and 0xFF) shl 24)

        /** Strict UTF-8 (malformed bytes → null). */
        fun decodeUtf8(d: ByteArray, off: Int, len: Int): String? = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                .decode(java.nio.ByteBuffer.wrap(d, off, len)).toString()
        } catch (e: java.nio.charset.CharacterCodingException) {
            null
        }

        fun validateName(name: String, bad: (String) -> Throwable) {
            if (name.isEmpty() || name.contains('\u0000')) throw bad("nombre de entrada vacío o con NUL")
            if (name.startsWith("/") || name.contains("\\")) throw bad("ruta no permitida «$name»")
            val scalars = TextKey.scalars(name)
            if (scalars.size >= 2 && scalars[1] == ':'.code && Character.isAlphabetic(scalars[0])) throw bad("ruta no permitida «$name»")
            for (seg in name.split('/')) if (seg == "..") throw bad("ruta no permitida «$name»")
        }
    }
}
