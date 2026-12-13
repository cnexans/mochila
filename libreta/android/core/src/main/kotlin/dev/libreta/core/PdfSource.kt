package dev.libreta.core

import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel

/**
 * The bytes of a PDF (A9 of «Core additions for Lecturas»): an array in memory, or a file read at random through a
 * `FileChannel` with a bounded cache ([CHUNKS] chunks of [CHUNK_BYTES]), so a book larger than the heap is parsed, its
 * text extracted and its pages composed without ever being loaded whole. The parser ([PdfLexer], [PdfDocument]) and
 * the text extractor run on it; streams are read from it when they are decoded.
 *
 * A file source opens its channel on first use and again after [close], so a [PdfFile] stays usable after its
 * descriptor was released. Reads are synchronized: one source may serve several readers.
 */
abstract class PdfSource internal constructor() : Closeable {
    /** Number of bytes. */
    abstract val size: Long

    /** Bytes `offset ..< offset + length` (clamped to the end of the source). */
    abstract fun read(offset: Long, length: Int): ByteArray

    /** The whole array for an in-memory source, else null (callers then read ranges). */
    internal open val array: ByteArray? get() = null

    /** Chunk `index` of a file source (the cache's unit); never called on an in-memory source. */
    internal open fun chunk(index: Int): ByteArray = throw UnsupportedOperationException()

    override fun close() {}

    companion object {
        /** Bytes per cached chunk of a file source. */
        const val CHUNK_BYTES = 256 * 1024

        /** Chunks a file source keeps (4 MiB). */
        const val CHUNKS = 16

        /** An in-memory source over `array` (not copied). */
        fun bytes(array: ByteArray): PdfSource = ArraySource(array)

        /**
         * A random-access source over the file at `path` (nothing is read until it is used). Throws `io` when the file
         * cannot be opened.
         */
        fun file(path: File): PdfSource = FileSource(path)
    }
}

private class ArraySource(private val data: ByteArray) : PdfSource() {
    override val size: Long get() = data.size.toLong()
    override val array: ByteArray get() = data

    override fun read(offset: Long, length: Int): ByteArray {
        if (offset < 0 || offset >= data.size || length <= 0) return ByteArray(0)
        val end = minOf(data.size.toLong(), offset + length).toInt()
        return data.copyOfRange(offset.toInt(), end)
    }
}

private class FileSource(private val path: File) : PdfSource() {
    private var channel: FileChannel? = null
    private var file: RandomAccessFile? = null
    override val size: Long = path.length()

    /** Most recently used last. */
    private val cache = object : LinkedHashMap<Int, ByteArray>(CHUNKS + 1, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Int, ByteArray>?): Boolean = size > CHUNKS
    }

    private fun open(): FileChannel {
        channel?.let { if (it.isOpen) return it }
        try {
            val f = RandomAccessFile(path, "r")
            file = f
            return f.channel.also { channel = it }
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${path.name}: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    private fun fill(offset: Long, into: ByteArray) {
        val ch = open()
        val buf = ByteBuffer.wrap(into)
        var at = offset
        try {
            while (buf.hasRemaining()) {
                val n = ch.read(buf, at)
                if (n < 0) break
                at += n
            }
        } catch (e: IOException) {
            throw LibretaException(LibretaErrorCode.IO, "No se puede leer ${path.name}: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    @Synchronized
    override fun chunk(index: Int): ByteArray {
        cache[index]?.let { return it }
        val start = index.toLong() * CHUNK_BYTES
        val n = minOf(CHUNK_BYTES.toLong(), size - start).toInt().coerceAtLeast(0)
        val out = ByteArray(n)
        fill(start, out)
        cache[index] = out
        return out
    }

    @Synchronized
    override fun read(offset: Long, length: Int): ByteArray {
        if (offset < 0 || offset >= size || length <= 0) return ByteArray(0)
        val n = minOf(size - offset, length.toLong()).toInt()
        val out = ByteArray(n)
        fill(offset, out)
        return out
    }

    @Synchronized
    override fun close() {
        runCatching { file?.close() }
        file = null
        channel = null
        cache.clear()
    }
}

/**
 * The parser's view of a [PdfSource]: byte access by `Int` position (sources of at most [Int.MAX_VALUE] bytes), with
 * the array itself for an in-memory source and one current chunk for a file source. Not thread-safe: every lexer gets
 * its own view ([view]); they share the source's cache.
 */
internal class PdfBytes private constructor(val source: PdfSource, private val whole: ByteArray?) {
    val size: Int = source.size.toInt()
    private var chunk: ByteArray = whole ?: EMPTY
    private var chunkStart = 0
    private var chunkEnd = whole?.size ?: 0

    constructor(array: ByteArray) : this(PdfSource.bytes(array), array)

    /** A fresh view of the same source (shares the array of an in-memory one). */
    fun view(): PdfBytes = if (whole != null) this else PdfBytes(source, null)

    /** Byte at `i` as 0…255; `i` must be in `0 until size`. */
    fun at(i: Int): Int {
        if (i >= chunkStart && i < chunkEnd) return chunk[i - chunkStart].toInt() and 0xFF
        return load(i)
    }

    private fun load(i: Int): Int {
        if (i < 0 || i >= size) throw IndexOutOfBoundsException("$i")
        val index = i / PdfSource.CHUNK_BYTES
        chunk = source.chunk(index)
        chunkStart = index * PdfSource.CHUNK_BYTES
        chunkEnd = chunkStart + chunk.size
        return chunk[i - chunkStart].toInt() and 0xFF
    }

    /** Bytes `from ..< to` as a new array. */
    fun copyRange(from: Int, to: Int): ByteArray {
        whole?.let { return it.copyOfRange(from, to) }
        if (to <= from) return ByteArray(0)
        if (from >= chunkStart && to <= chunkEnd) return chunk.copyOfRange(from - chunkStart, to - chunkStart)
        return source.read(from.toLong(), to - from)
    }

    /** Bytes `from ..< from + length` as ISO-8859-1 text. */
    fun latin1(from: Int, length: Int): String {
        whole?.let { return String(it, from, length, Charsets.ISO_8859_1) }
        return String(copyRange(from, from + length), Charsets.ISO_8859_1)
    }

    /**
     * Raw bytes of a stream at `from ..< to`: copied now from an array, read when used from a file (so a document
     * holds no stream data it has not decoded).
     */
    fun streamLoader(from: Int, to: Int): () -> ByteArray {
        if (whole != null) {
            val bytes = whole.copyOfRange(from, to)
            return { bytes }
        }
        val src = source
        return { src.read(from.toLong(), to - from) }
    }

    companion object {
        private val EMPTY = ByteArray(0)

        /** A view of `source` (its array when it is in memory). */
        fun of(source: PdfSource): PdfBytes = PdfBytes(source, source.array)
    }
}
