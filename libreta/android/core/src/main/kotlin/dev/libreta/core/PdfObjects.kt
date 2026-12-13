package dev.libreta.core

import java.io.ByteArrayOutputStream
import java.util.zip.DataFormatException
import java.util.zip.Inflater
import kotlin.math.abs
import kotlin.math.floor

// PDF objects as read from a file's bytes and written back, the object index of a file and the shared serializer
// (docs/SPEC.md «Core additions for Lecturas», A10): the Kotlin side of LibretaCore's `PDFObjects.swift` and
// `PDFObjectIndex.swift`, ported step for step so both cores give the same index, the same problems and the same
// bytes (pinned by conformance/pdf/objindex.json). It reads through a [PdfSource] (A9), so a file larger than the heap
// is indexed without being loaded; it never decodes content streams.

/**
 * A PDF object. Reals keep their source text so a re-written dictionary keeps every number exactly; names are stored
 * decoded (`#xx` resolved), one char per byte (ISO-8859-1), without the slash. Integers, object numbers and
 * generations are `Long` (Swift `Int` on 64-bit platforms).
 */
sealed class PdfObject {
    object Null : PdfObject() {
        override fun toString() = "null"
    }

    data class Bool(val value: Boolean) : PdfObject()

    data class Integer(val value: Long) : PdfObject()

    /** A real number: its source token (`595.276`, `.5`, `-0.0`). */
    data class Real(val text: String) : PdfObject()

    /** A string's bytes; `hex` when it was written `<…>` (kept when serializing). */
    class Str(val bytes: ByteArray, val hex: Boolean = false) : PdfObject() {
        override fun equals(other: Any?): Boolean = other is Str && other.hex == hex && other.bytes.contentEquals(bytes)
        override fun hashCode(): Int = bytes.contentHashCode() * 31 + hex.hashCode()
        override fun toString(): String = "Str(${bytes.toString(Charsets.ISO_8859_1)}, hex=$hex)"
    }

    data class Name(val name: String) : PdfObject()

    data class Arr(val items: List<PdfObject>) : PdfObject()

    data class Dict(val dict: PdfDictionary) : PdfObject()

    /** An indirect reference `n g R`. */
    data class Ref(val number: Long, val generation: Long) : PdfObject()

    val intValue: Long? get() = (this as? Integer)?.value

    val doubleValue: Double?
        get() = when (this) {
            is Integer -> value.toDouble()
            is Real -> text.toDoubleOrNull()
            else -> null
        }

    val nameValue: String? get() = (this as? Name)?.name
    val arrayValue: List<PdfObject>? get() = (this as? Arr)?.items
    val dictValue: PdfDictionary? get() = (this as? Dict)?.dict
    val refValue: Pair<Long, Long>? get() = (this as? Ref)?.let { it.number to it.generation }
    val stringBytes: ByteArray? get() = (this as? Str)?.bytes

    companion object {
        /** A real written with LibretaCore's 0.01 formatter ([PdfObjectWriter.number]). */
        fun number(v: Double): PdfObject {
            val r = DisplayListJson.round2(v)
            if (r == floor(r) && abs(r) < PdfObjectWriter.MAX_MAGNITUDE) return Integer(r.toLong())
            return Real(PdfObjectWriter.number(r))
        }
    }
}

/** A dictionary with its keys in source order (re-written in that order). */
class PdfDictionary(entries: List<Entry> = emptyList()) {
    data class Entry(val key: String, val value: PdfObject)

    val entries: MutableList<Entry> = entries.toMutableList()

    constructor(vararg pairs: Pair<String, PdfObject>) : this(pairs.map { Entry(it.first, it.second) })

    /** The first entry with `key` (a later duplicate is ignored when reading). */
    operator fun get(key: String): PdfObject? = entries.firstOrNull { it.key == key }?.value

    /** Replaces the first entry with `key` and drops its duplicates; appends when absent; null removes them all. */
    operator fun set(key: String, value: PdfObject?) {
        if (value == null) {
            entries.removeAll { it.key == key }
            return
        }
        val i = entries.indexOfFirst { it.key == key }
        if (i < 0) {
            entries.add(Entry(key, value))
            return
        }
        entries[i] = Entry(key, value)
        var j = entries.size - 1
        while (j > i) {
            if (entries[j].key == key) entries.removeAt(j)
            j -= 1
        }
    }

    val keys: List<String> get() = entries.map { it.key }

    override fun equals(other: Any?): Boolean = other is PdfDictionary && other.entries == entries
    override fun hashCode(): Int = entries.hashCode()
    override fun toString(): String = PdfObjectWriter.string(PdfObject.Dict(this))
}

/**
 * Serializer shared by both cores (A10): the same object gives the same bytes everywhere (LibretaCore
 * `PDFObjectWriter`).
 *
 * - `null`, `true`, `false`; integers in decimal; reals as their stored text.
 * - Names: `/` + bytes, those outside `!`…`~` and the delimiters `( ) < > [ ] { } / % #` written `#XX` (uppercase).
 * - Strings: hex strings `<…>` (uppercase digits) when read as hex or holding a byte outside 0x20…0x7E; otherwise
 *   literal `(…)` with `\`, `(` and `)` escaped.
 * - Arrays `[a b c]`, dictionaries `<</K v /K2 v2>>` (one space between tokens, none inside the brackets), keys in
 *   stored order; references `n g R`.
 */
object PdfObjectWriter {
    /** Magnitudes from here on are clamped to ±(10^15 − 1). */
    const val MAX_MAGNITUDE = 1e15

    private val HEX = "0123456789ABCDEF".toByteArray(Charsets.US_ASCII)
    private const val DELIMITERS = "()<>[]{}/%#"

    /**
     * A number rounded to 0.01 (half away from zero), as the shortest decimal without exponent: `12`, `-3.5`, `0.01`
     * (`-0` → `0`; non-finite → `0`; magnitudes of 10^15 and more are clamped to ±999999999999999).
     */
    fun number(v: Double): String {
        var r = DisplayListJson.round2(v)
        if (abs(r) >= MAX_MAGNITUDE) r = if (r < 0) -(MAX_MAGNITUDE - 1) else MAX_MAGNITUDE - 1
        if (r == 0.0) return "0"
        if (r == floor(r) && abs(r) < MAX_MAGNITUDE) return r.toLong().toString()
        val negative = r < 0
        val cents = DisplayListJson.roundHalfAway(abs(r) * 100).toLong()
        var s = (cents / 100).toString() + "." + (cents % 100).toString().padStart(2, '0')
        while (s.endsWith("0")) s = s.dropLast(1)
        if (s.endsWith(".")) s = s.dropLast(1)
        return if (negative) "-$s" else s
    }

    fun serialize(o: PdfObject): ByteArray {
        val out = ByteArrayOutputStream()
        write(o, out)
        return out.toByteArray()
    }

    fun string(o: PdfObject): String = String(serialize(o), Charsets.UTF_8)

    private fun ByteArrayOutputStream.text(s: String) = write(s.toByteArray(Charsets.UTF_8))

    fun write(o: PdfObject, out: ByteArrayOutputStream) {
        when (o) {
            PdfObject.Null -> out.text("null")
            is PdfObject.Bool -> out.text(if (o.value) "true" else "false")
            is PdfObject.Integer -> out.text(o.value.toString())
            is PdfObject.Real -> out.text(o.text)
            is PdfObject.Name -> writeName(o.name, out)
            is PdfObject.Str -> {
                val bytes = o.bytes
                if (o.hex || bytes.any { (it.toInt() and 0xFF) < 0x20 || (it.toInt() and 0xFF) > 0x7E }) {
                    out.write('<'.code)
                    for (b in bytes) {
                        val v = b.toInt() and 0xFF
                        out.write(HEX[v shr 4].toInt())
                        out.write(HEX[v and 15].toInt())
                    }
                    out.write('>'.code)
                } else {
                    out.write('('.code)
                    for (b in bytes) {
                        val v = b.toInt() and 0xFF
                        if (v == '\\'.code || v == '('.code || v == ')'.code) out.write('\\'.code)
                        out.write(v)
                    }
                    out.write(')'.code)
                }
            }
            is PdfObject.Arr -> {
                out.write('['.code)
                o.items.forEachIndexed { i, v ->
                    if (i > 0) out.write(0x20)
                    write(v, out)
                }
                out.write(']'.code)
            }
            is PdfObject.Dict -> {
                out.text("<<")
                o.dict.entries.forEachIndexed { i, e ->
                    if (i > 0) out.write(0x20)
                    writeName(e.key, out)
                    out.write(0x20)
                    write(e.value, out)
                }
                out.text(">>")
            }
            is PdfObject.Ref -> out.text("${o.number} ${o.generation} R")
        }
    }

    private fun writeName(n: String, out: ByteArrayOutputStream) {
        out.write('/'.code)
        var i = 0
        while (i < n.length) {
            val cp = n.codePointAt(i)
            i += Character.charCount(cp)
            val b = cp and 0xFF
            if (b < 0x21 || b > 0x7E || DELIMITERS.indexOf(b.toChar()) >= 0) {
                out.write('#'.code)
                out.write(HEX[b shr 4].toInt())
                out.write(HEX[b and 15].toInt())
            } else {
                out.write(b)
            }
        }
    }

    /**
     * `n g obj\n<object>\nendobj\n`, or with a stream (and a dictionary): the dictionary (its `/Length` set to the
     * data's size), `\nstream\n`, the bytes, `\nendstream\nendobj\n`.
     */
    fun indirectObject(number: Long, generation: Long, obj: PdfObject, stream: ByteArray? = null): ByteArray {
        val out = ByteArrayOutputStream()
        out.text("$number $generation obj\n")
        if (stream != null && obj is PdfObject.Dict) {
            val d = PdfDictionary(obj.dict.entries)
            d["Length"] = PdfObject.Integer(stream.size.toLong())
            write(PdfObject.Dict(d), out)
            out.text("\nstream\n")
            out.write(stream)
            out.text("\nendstream")
        } else {
            write(obj, out)
        }
        out.text("\nendobj\n")
        return out.toByteArray()
    }
}

/**
 * The cross-reference structure of a PDF file read from its bytes (docs/SPEC.md «Core additions for Lecturas», A10;
 * LibretaCore `PDFObjectIndex`): the newest trailer, the last `startxref`, the kind of the last cross-reference
 * section, and per page (document order) its object number, generation, decoded dictionary and existing `/Annots`.
 * Used by Lecturas' annotated-PDF writer, which appends an incremental update.
 *
 * Bounded: ≤ 64 cross-reference sections (`/Prev` cycles cut), ≤ 10 000 pages, page tree depth ≤ 64, object nesting
 * ≤ 64, object streams ≤ 16 MiB raw and decoded (Flate only, PNG predictors), ≤ 4 000 000 xref entries. `verified` is
 * false when any offset used does not point at `n g obj` with the expected numbers, a section is missing or broken,
 * or the page tree could not be walked completely: callers must then not write an incremental update.
 */
class PdfObjectIndex internal constructor(
    val trailer: PdfDictionary,
    /** Highest object number + 1 over every section (the trailer's `/Size`, or more when a section uses more). */
    val size: Long,
    val startxref: Long,
    val lastSection: SectionKind,
    val pages: List<PageEntry>,
    val verified: Boolean,
    /** Why `verified` is false (diagnostics, tests). */
    val problems: List<String>,
) {
    enum class SectionKind(val raw: String) {
        /** A classic `xref` table. */
        TABLE("table"),

        /** A cross-reference stream (`/Type /XRef`). */
        STREAM("stream"),

        /** A table whose trailer has `/XRefStm`. */
        HYBRID("hybrid"),
    }

    data class PageEntry(
        val number: Long,
        val generation: Long,
        /** The page dictionary as stored (keys in source order). */
        val dictionary: PdfDictionary,
        /** The existing annotations: the `/Annots` array (an indirect array is read and inlined). */
        val annots: List<PdfObject>,
        /** Effective (inherited) boxes, normalized `[x0 y0 x1 y1]`. */
        val mediaBox: List<Double>,
        val cropBox: List<Double>,
        /** 0, 90, 180 or 270. */
        val rotate: Int,
    )

    val hasEncryption: Boolean get() = trailer["Encrypt"] != null

    companion object {
        const val MAX_SECTIONS = 64
        const val MAX_PAGES = 10_000
        const val MAX_DEPTH = 64
        const val MAX_OBJECT_STREAM_BYTES = 16 shl 20
        const val MAX_XREF_ENTRIES = 4_000_000L

        /** Reads the index of `data`. Throws `invalid` only when the bytes are not a PDF at all. */
        fun read(data: ByteArray): PdfObjectIndex = read(PdfSource.bytes(data))

        /** Reads the index of `source` through its random access (a file is never loaded whole). */
        fun read(source: PdfSource): PdfObjectIndex {
            if (source.size > Int.MAX_VALUE) throw LibretaException.invalid("El PDF es demasiado grande")
            val bytes = PdfBytes.of(source)
            if (bytes.size < 8 || !hasHeader(bytes)) throw LibretaException.invalid("El archivo no es un PDF")
            return IndexReader(bytes).run()
        }

        /** One object parsed from `bytes` (tests, conformance); throws `invalid` on a syntax error. */
        @LibretaInternalApi
        fun parseObject(bytes: ByteArray): PdfObject =
            IndexLexer(PdfBytes(bytes)).tryObject() ?: throw LibretaException.invalid("Objeto PDF ilegible")

        private fun hasHeader(b: PdfBytes): Boolean {
            val needle = "%PDF-".toByteArray(Charsets.US_ASCII)
            val end = minOf(b.size - needle.size, 1024)
            var i = 0
            while (i <= end) {
                if (needle.indices.all { b.at(i + it) == needle[it].toInt() }) return true
                i += 1
            }
            return false
        }

        internal fun normalized(b: List<Double>): List<Double> =
            listOf(minOf(b[0], b[2]), minOf(b[1], b[3]), maxOf(b[0], b[2]), maxOf(b[1], b[3]))

        internal fun intersect(a: List<Double>, b: List<Double>): List<Double> {
            val x = normalized(a)
            val y = normalized(b)
            val r = listOf(maxOf(x[0], y[0]), maxOf(x[1], y[1]), minOf(x[2], y[2]), minOf(x[3], y[3]))
            return if (r[2] > r[0] && r[3] > r[1]) r else y
        }

        /** zlib inflate bounded to `limit` output bytes; null on any error or overflow (Swift `inflate`). */
        internal fun inflate(input: ByteArray, limit: Int): ByteArray? {
            val inflater = Inflater()
            try {
                inflater.setInput(input)
                val out = ByteArrayOutputStream()
                val chunk = ByteArray(64 * 1024)
                while (!inflater.finished()) {
                    val n = try {
                        inflater.inflate(chunk)
                    } catch (e: DataFormatException) {
                        return null
                    }
                    out.write(chunk, 0, n)
                    if (out.size() > limit) return null
                    if (n == 0) {
                        if (inflater.needsDictionary()) return null
                        if (inflater.needsInput()) break
                    }
                }
                return out.toByteArray()
            } finally {
                inflater.end()
            }
        }

        /** Undoes PNG predictors (one filter byte per row of `columns` bytes). */
        internal fun unpredictPng(data: ByteArray, columns: Int): ByteArray? {
            val rowLen = columns + 1
            if (data.size % rowLen != 0) return null
            val rows = data.size / rowLen
            val out = ByteArray(rows * columns)
            var prev = IntArray(columns)
            for (r in 0 until rows) {
                val filter = data[r * rowLen].toInt() and 0xFF
                val cur = IntArray(columns)
                for (c in 0 until columns) {
                    val x = data[r * rowLen + 1 + c].toInt() and 0xFF
                    val a = if (c > 0) cur[c - 1] else 0
                    val b = prev[c]
                    val cc = if (c > 0) prev[c - 1] else 0
                    cur[c] = when (filter) {
                        0 -> x
                        1 -> (x + a) and 0xFF
                        2 -> (x + b) and 0xFF
                        3 -> (x + (a + b) / 2) and 0xFF
                        4 -> {
                            val p = a + b - cc
                            val pa = abs(p - a)
                            val pb = abs(p - b)
                            val pc = abs(p - cc)
                            (x + (if (pa <= pb && pa <= pc) a else if (pb <= pc) b else cc)) and 0xFF
                        }
                        else -> return null
                    }
                }
                for (c in 0 until columns) out[r * columns + c] = cur[c].toByte()
                prev = cur
            }
            return out
        }
    }
}

private sealed class XRefEntry {
    object Free : XRefEntry()
    data class Offset(val offset: Long, val generation: Long) : XRefEntry()
    data class Compressed(val stream: Long, val index: Long) : XRefEntry()
}

private class ObjectStream(val first: Long, val offsets: Map<Long, Long>, val data: PdfBytes)

/** The reader of [PdfObjectIndex.read] (Swift `PDFObjectIndex.Reader`). */
private class IndexReader(private val bytes: PdfBytes) {
    private val xref = HashMap<Long, XRefEntry>()
    private val problems = ArrayList<String>()
    private val objectStreams = HashMap<Long, ObjectStream>()
    private val resolving = HashSet<Long>()

    private fun fail(s: String) {
        if (problems.size < 50) problems.add(s)
    }

    private class Section(val trailer: PdfDictionary, val kind: PdfObjectIndex.SectionKind)

    fun run(): PdfObjectIndex {
        var trailer = PdfDictionary()
        var kind = PdfObjectIndex.SectionKind.TABLE
        val start = findStartXRef()
        var size = 0L
        if (start != null) {
            var offset: Long? = start
            val seen = HashSet<Long>()
            var first = true
            while (offset != null) {
                val o: Long = offset
                if (!seen.add(o) || seen.size > PdfObjectIndex.MAX_SECTIONS) {
                    fail("cadena /Prev con ciclos o demasiado larga")
                    break
                }
                val section = readSection(o)
                if (section == null) {
                    fail("sección xref rota en $o")
                    break
                }
                if (first) {
                    trailer = section.trailer
                    kind = section.kind
                    first = false
                }
                size = maxOf(size, section.trailer["Size"]?.intValue ?: 0)
                offset = section.trailer["Prev"]?.intValue
            }
        } else {
            fail("falta startxref")
        }
        size = maxOf(size, (xref.keys.maxOrNull() ?: -1) + 1)
        var pages: List<PdfObjectIndex.PageEntry> = emptyList()
        if (problems.isEmpty()) pages = readPages(trailer["Root"])
        return PdfObjectIndex(
            trailer, size, start ?: 0, kind, pages, verified = problems.isEmpty() && pages.isNotEmpty(), problems = problems.toList(),
        )
    }

    private fun findStartXRef(): Long? {
        val needle = "startxref".toByteArray(Charsets.US_ASCII)
        var i = bytes.size - needle.size
        val stop = maxOf(0, bytes.size - 4096)
        while (i >= stop) {
            if (needle.indices.all { bytes.at(i + it) == needle[it].toInt() }) {
                val lx = IndexLexer(bytes, (i + needle.size).toLong())
                val v = lx.tryObject() as? PdfObject.Integer ?: return null
                return if (v.value >= 0 && v.value < bytes.size) v.value else null
            }
            i -= 1
        }
        return null
    }

    /** Reads one section at `offset`, merging its entries under the ones already known (newer sections first). */
    private fun readSection(offset: Long): Section? {
        val lx = IndexLexer(bytes, offset)
        lx.skipSpace()
        if (lx.matchKeyword("xref")) {
            // Classic table.
            val entries = HashMap<Long, XRefEntry>()
            while (true) {
                lx.skipSpace()
                if (lx.peekKeyword("trailer")) {
                    lx.matchKeyword("trailer")
                    break
                }
                val startNum = (lx.number() as? PdfObject.Integer)?.value ?: return null
                val count = (lx.number() as? PdfObject.Integer)?.value ?: return null
                if (startNum < 0 || count < 0 || count > PdfObjectIndex.MAX_XREF_ENTRIES || startNum > Int.MAX_VALUE - count) return null
                for (k in 0 until count) {
                    val off = (lx.number() as? PdfObject.Integer)?.value ?: return null
                    val gen = (lx.number() as? PdfObject.Integer)?.value ?: return null
                    lx.skipSpace()
                    if (lx.pos >= bytes.size) return null
                    val t = bytes.at(lx.pos)
                    lx.pos += 1
                    val num = startNum + k
                    when (t) {
                        'n'.code -> entries[num] = XRefEntry.Offset(off, gen)
                        'f'.code -> entries[num] = XRefEntry.Free
                        else -> return null
                    }
                }
                if (xref.size + entries.size > PdfObjectIndex.MAX_XREF_ENTRIES) return null
            }
            val trailer = lx.tryObject()?.dictValue ?: return null
            var kind = PdfObjectIndex.SectionKind.TABLE
            // Hybrid: the table's entries win, then the stream's (ISO 32000 7.5.8.4).
            for ((k, v) in entries) if (xref[k] == null) xref[k] = v
            trailer["XRefStm"]?.intValue?.let { stm ->
                kind = PdfObjectIndex.SectionKind.HYBRID
                if (readXRefStream(stm) == null) {
                    fail("/XRefStm roto")
                    return Section(trailer, kind)
                }
            }
            return Section(trailer, kind)
        }
        val d = readXRefStream(offset) ?: return null
        return Section(d, PdfObjectIndex.SectionKind.STREAM)
    }

    /** Reads a cross-reference stream object at `offset` (entries merged under the known ones); its dictionary. */
    private fun readXRefStream(offset: Long): PdfDictionary? {
        val lx = IndexLexer(bytes, offset)
        lx.objectHeader() ?: return null
        val (dict, raw) = lx.streamObject(PdfObjectIndex.MAX_OBJECT_STREAM_BYTES) { null } ?: return null
        if (dict["Type"]?.nameValue != "XRef") return null
        val data = decode(raw, dict, PdfObjectIndex.MAX_OBJECT_STREAM_BYTES) ?: return null
        val w = dict["W"]?.arrayValue?.mapNotNull { it.intValue } ?: return null
        if (w.size != 3 || !w.all { it in 0..8 }) return null
        val widths = w.map { it.toInt() }
        val rowSize = widths.sum()
        if (rowSize <= 0) return null
        val sizeValue = dict["Size"]?.intValue ?: 0
        val index = (dict["Index"]?.arrayValue?.mapNotNull { it.intValue } ?: listOf(0L, sizeValue)).toMutableList()
        if (index.size % 2 != 0) index.removeAt(index.size - 1)
        var row = 0L
        val entries = HashMap<Long, XRefEntry>()
        fun field(r: Long, f: Int): Long {
            var start = r * rowSize
            for (k in 0 until f) start += widths[k]
            if (widths[f] == 0) return if (f == 0) 1 else 0
            var v = 0L
            for (k in 0 until widths[f]) v = (v shl 8) or (data[(start + k).toInt()].toLong() and 0xFF)
            return v
        }
        var i = 0
        while (i + 1 < index.size) {
            val first = index[i]
            val count = index[i + 1]
            if (first < 0 || count < 0 || count > PdfObjectIndex.MAX_XREF_ENTRIES || first > Int.MAX_VALUE - count) return null
            for (k in 0 until count) {
                if ((row + 1) * rowSize > data.size) return null
                val t = field(row, 0)
                val a = field(row, 1)
                val b = field(row, 2)
                when (t) {
                    0L -> entries[first + k] = XRefEntry.Free
                    1L -> entries[first + k] = XRefEntry.Offset(a, b)
                    2L -> entries[first + k] = XRefEntry.Compressed(a, b)
                }
                row += 1
            }
            i += 2
        }
        if (xref.size + entries.size > PdfObjectIndex.MAX_XREF_ENTRIES) return null
        for ((k, v) in entries) if (xref[k] == null) xref[k] = v
        return dict
    }

    /** Flate (zlib) with optional PNG predictors; other filters are refused. */
    private fun decode(raw: ByteArray, dict: PdfDictionary, limit: Int): ByteArray? {
        val f = dict["Filter"]
        val filters: List<String> = when {
            f?.nameValue != null -> listOf(f.nameValue!!)
            f?.arrayValue != null -> f.arrayValue!!.mapNotNull { it.nameValue }
            else -> emptyList()
        }
        if (filters.size > 1) return null
        var out = raw
        if (filters.firstOrNull() == "FlateDecode") {
            out = PdfObjectIndex.inflate(raw, limit) ?: return null
        } else if (filters.isNotEmpty()) {
            return null
        }
        var parms = dict["DecodeParms"]
        parms?.arrayValue?.let { parms = it.firstOrNull() }
        val p = parms?.dictValue
        val predictor = p?.get("Predictor")?.intValue
        if (p != null && predictor != null && predictor >= 10) {
            val columns = p["Columns"]?.intValue ?: 1
            if (columns <= 0 || columns > (1 shl 16)) return null
            return PdfObjectIndex.unpredictPng(out, columns.toInt())
        }
        return out
    }

    // Objects

    /** The object `number` (generation from the xref); problems are recorded when its offset is wrong. */
    fun resolve(number: Long, depth: Int = 0): PdfObject? {
        if (depth >= PdfObjectIndex.MAX_DEPTH || number in resolving) {
            fail("referencias circulares")
            return null
        }
        resolving.add(number)
        try {
            return when (val e = xref[number]) {
                is XRefEntry.Offset -> {
                    val lx = IndexLexer(bytes, e.offset)
                    val h = lx.objectHeader()
                    if (h == null || h.first != number || h.second != e.generation) {
                        fail("el objeto $number no está donde dice la tabla")
                        return null
                    }
                    lx.tryObject() ?: run {
                        fail("objeto $number ilegible")
                        null
                    }
                }
                is XRefEntry.Compressed -> {
                    val os = objectStream(e.stream) ?: run {
                        fail("flujo de objetos ${e.stream} ilegible")
                        return null
                    }
                    val rel = os.offsets[number] ?: run {
                        fail("objeto $number falta en su flujo")
                        return null
                    }
                    IndexLexer(os.data, IndexLexer.sum(os.first, rel)).tryObject() ?: run {
                        fail("objeto $number ilegible")
                        null
                    }
                }
                else -> null
            }
        } finally {
            resolving.remove(number)
        }
    }

    private fun objectStream(number: Long): ObjectStream? {
        objectStreams[number]?.let { return it }
        val e = xref[number] as? XRefEntry.Offset ?: return null
        val lx = IndexLexer(bytes, e.offset)
        val h = lx.objectHeader() ?: return null
        if (h.first != number || h.second != e.generation) return null
        // Swift resolves an indirect /Length on a copy of the reader: what that records survives only when the stream
        // is read, and what it caches never does.
        val problemsBefore = problems.size
        val cachedBefore = HashSet(objectStreams.keys)
        val stream = lx.streamObject(PdfObjectIndex.MAX_OBJECT_STREAM_BYTES) { n -> resolve(n)?.intValue }
        objectStreams.keys.retainAll(cachedBefore)
        fun refuse(): ObjectStream? {
            while (problems.size > problemsBefore) problems.removeAt(problems.size - 1)
            return null
        }
        val (dict, raw) = stream ?: return refuse()
        if (dict["Type"]?.nameValue != "ObjStm") return refuse()
        val n = dict["N"]?.intValue ?: return refuse()
        val first = dict["First"]?.intValue ?: return refuse()
        if (n < 0 || n > 1_000_000 || first < 0) return refuse()
        val data = decode(raw, dict, PdfObjectIndex.MAX_OBJECT_STREAM_BYTES) ?: return refuse()
        if (first > data.size) return refuse()
        val view = PdfBytes(data)
        val hx = IndexLexer(view)
        val offsets = HashMap<Long, Long>()
        for (k in 0 until n) {
            val num = (hx.number() as? PdfObject.Integer)?.value ?: return null
            val rel = (hx.number() as? PdfObject.Integer)?.value ?: return null
            offsets[num] = rel
        }
        val entry = ObjectStream(first, offsets, view)
        objectStreams[number] = entry
        return entry
    }

    private fun deref(o: PdfObject?): PdfObject? {
        if (o is PdfObject.Ref) return resolve(o.number, 1)
        return o
    }

    // Page tree

    private class Inherited(val mediaBox: List<Double>?, val cropBox: List<Double>?, val rotate: Long?)

    private fun readPages(root: PdfObject?): List<PdfObjectIndex.PageEntry> {
        val catalog = deref(root)?.dictValue
        val pagesRef = catalog?.get("Pages")
        if (catalog == null || pagesRef == null) {
            fail("sin /Root /Pages")
            return emptyList()
        }
        val out = ArrayList<PdfObjectIndex.PageEntry>()
        val visited = HashSet<Long>()
        fun boxes(d: PdfDictionary, key: String): List<Double>? {
            val a = deref(d[key])?.arrayValue ?: return null
            if (a.size != 4) return null
            val v = a.mapNotNull { deref(it)?.doubleValue }
            return if (v.size == 4) v else null
        }
        fun walk(ref: PdfObject, inherited: Inherited, depth: Int) {
            if (depth > PdfObjectIndex.MAX_DEPTH || out.size >= PdfObjectIndex.MAX_PAGES) {
                fail("árbol de páginas demasiado profundo")
                return
            }
            if (ref !is PdfObject.Ref) {
                fail("página sin referencia indirecta")
                return
            }
            if (!visited.add(ref.number)) {
                fail("árbol de páginas con ciclos")
                return
            }
            val d = resolve(ref.number)?.dictValue ?: run {
                fail("nodo ${ref.number} ilegible")
                return
            }
            val media = boxes(d, "MediaBox") ?: inherited.mediaBox
            val crop = boxes(d, "CropBox") ?: inherited.cropBox
            val rotate = deref(d["Rotate"])?.intValue ?: inherited.rotate
            val inh = Inherited(media, crop, rotate)
            val type = d["Type"]?.nameValue
            if (type == "Pages" || (type == null && d["Kids"] != null)) {
                val kids = deref(d["Kids"])?.arrayValue ?: run {
                    fail("/Kids ilegible")
                    return
                }
                for (k in kids) walk(k, inh, depth + 1)
                return
            }
            var annots: List<PdfObject> = emptyList()
            val a = d["Annots"]
            if (a != null) {
                if (a is PdfObject.Ref) {
                    annots = deref(a)?.arrayValue ?: run {
                        fail("/Annots ilegible")
                        return
                    }
                } else if (a is PdfObject.Arr) {
                    annots = a.items
                } else {
                    fail("/Annots no es un arreglo")
                    return
                }
            }
            val mediaBox = inh.mediaBox ?: listOf(0.0, 0.0, 612.0, 792.0)
            val cropBox = inh.cropBox?.let { PdfObjectIndex.intersect(it, mediaBox) } ?: mediaBox
            val rot = ((((inh.rotate ?: 0) % 360) + 360) % 360).toInt()
            out.add(
                PdfObjectIndex.PageEntry(
                    ref.number, ref.generation, d, annots, PdfObjectIndex.normalized(mediaBox), PdfObjectIndex.normalized(cropBox),
                    rot - rot % 90,
                ),
            )
        }
        walk(pagesRef, Inherited(null, null, null), 0)
        return out
    }
}

/** A small PDF tokenizer/parser over bytes (objects only; content streams are never parsed here; Swift `PDFLexer`). */
internal class IndexLexer(private val bytes: PdfBytes, offset: Long = 0) {
    private val size = bytes.size

    /** At `offset`, or at the end when `offset` is outside the bytes. */
    var pos: Int = if (offset in 0..size.toLong()) offset.toInt() else size

    private object ParseError : RuntimeException() {
        private fun readResolve(): Any = ParseError
        override fun fillInStackTrace(): Throwable = this
    }

    companion object {
        fun isSpace(b: Int) = b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32
        fun isDelimiter(b: Int) = b == '('.code || b == ')'.code || b == '<'.code || b == '>'.code || b == '['.code ||
            b == ']'.code || b == '{'.code || b == '}'.code || b == '/'.code || b == '%'.code

        /** `a + b`, or -1 (outside any bytes) when it overflows. */
        fun sum(a: Long, b: Long): Long = try {
            Math.addExact(a, b)
        } catch (e: ArithmeticException) {
            -1
        }

        fun hexDigit(b: Int): Int? = when (b) {
            in 48..57 -> b - 48
            in 65..70 -> b - 55
            in 97..102 -> b - 87
            else -> null
        }

        fun numberValue(tok: ByteArray): PdfObject? {
            if (tok.isEmpty() || tok.size > 40) return null
            var digits = 0
            var dots = 0
            for ((i, b) in tok.withIndex()) {
                val c = b.toInt() and 0xFF
                if (c in 48..57) digits += 1
                else if (c == '.'.code) dots += 1
                else if ((c == '-'.code || c == '+'.code) && i == 0) Unit
                else return null
            }
            if (digits == 0 || dots > 1) return null
            val s = String(tok, Charsets.ISO_8859_1)
            if (dots == 0) (if (s.startsWith("+")) s.substring(1) else s).toLongOrNull()?.let { return PdfObject.Integer(it) }
            return PdfObject.Real(s)
        }
    }

    fun skipSpace() {
        while (pos < size) {
            val b = bytes.at(pos)
            if (isSpace(b)) {
                pos += 1
                continue
            }
            if (b == '%'.code) {
                while (pos < size && bytes.at(pos) != 10 && bytes.at(pos) != 13) pos += 1
                continue
            }
            break
        }
    }

    fun peekKeyword(k: String): Boolean {
        if (pos + k.length > size) return false
        for (i in k.indices) if (bytes.at(pos + i) != k[i].code) return false
        val after = pos + k.length
        return after == size || isSpace(bytes.at(after)) || isDelimiter(bytes.at(after))
    }

    fun matchKeyword(k: String): Boolean {
        skipSpace()
        if (!peekKeyword(k)) return false
        pos += k.length
        return true
    }

    private fun regularToken(): ByteArray {
        val start = pos
        while (pos < size && !isSpace(bytes.at(pos)) && !isDelimiter(bytes.at(pos))) pos += 1
        return bytes.copyRange(start, pos)
    }

    /** A number token, or null (Swift throws; the position has moved past the token either way). */
    fun number(): PdfObject? {
        skipSpace()
        return numberValue(regularToken())
    }

    /** `n g obj` at the current position. */
    fun objectHeader(): Pair<Long, Long>? {
        skipSpace()
        val n = (number() as? PdfObject.Integer)?.value ?: return null
        val g = (number() as? PdfObject.Integer)?.value ?: return null
        if (!matchKeyword("obj")) return null
        if (n < 0 || g < 0 || n > Int.MAX_VALUE || g > 65_535) return null
        return n to g
    }

    /**
     * A stream object's dictionary and raw bytes (after `n g obj`). `/Length` may be indirect (`resolveLength`);
     * otherwise, or when it does not end at `endstream`, the bytes up to `endstream` are used. Streams whose raw bytes
     * exceed `maxRaw` are refused.
     */
    fun streamObject(maxRaw: Int, resolveLength: (Long) -> Long?): Pair<PdfDictionary, ByteArray>? {
        val d = tryObject()?.dictValue ?: return null
        skipSpace()
        if (!peekKeyword("stream")) return null
        pos += 6
        if (pos < size && bytes.at(pos) == 13) pos += 1
        if (pos < size && bytes.at(pos) == 10) pos += 1
        val start = pos
        val lengthObject = d["Length"]
        val length: Long? = lengthObject?.intValue ?: (lengthObject as? PdfObject.Ref)?.let { resolveLength(it.number) }
        if (length != null && length >= 0 && length <= size - start) {
            val lx = IndexLexer(bytes, start + length)
            if (lx.matchKeyword("endstream")) {
                if (length > maxRaw) return null
                return d to bytes.copyRange(start, start + length.toInt())
            }
        }
        val needle = "endstream"
        var end = -1
        var i = start
        while (i <= size - needle.length) {
            if (bytes.at(i) == 'e'.code && needle.indices.all { bytes.at(i + it) == needle[it].code }) {
                end = i
                break
            }
            i += 1
        }
        if (end < 0) return null
        var e = end
        if (e > start && bytes.at(e - 1) == 10) e -= 1
        if (e > start && bytes.at(e - 1) == 13) e -= 1
        if (e - start > maxRaw) return null
        return d to bytes.copyRange(start, e)
    }

    /** [obj] at depth 0, or null on a syntax error (Swift `try? object(depth: 0)`). */
    fun tryObject(): PdfObject? = try {
        obj(0)
    } catch (e: ParseError) {
        null
    }

    fun obj(depth: Int): PdfObject {
        if (depth > PdfObjectIndex.MAX_DEPTH) throw ParseError
        skipSpace()
        if (pos >= size) throw ParseError
        when (bytes.at(pos)) {
            '/'.code -> {
                pos += 1
                val tok = regularToken()
                val name = StringBuilder()
                var i = 0
                while (i < tok.size) {
                    val c = tok[i].toInt() and 0xFF
                    val hi = if (c == '#'.code && i + 2 < tok.size) hexDigit(tok[i + 1].toInt() and 0xFF) else null
                    val lo = if (hi != null) hexDigit(tok[i + 2].toInt() and 0xFF) else null
                    if (hi != null && lo != null) {
                        name.append(((hi shl 4) or lo).toChar())
                        i += 3
                    } else {
                        name.append(c.toChar())
                        i += 1
                    }
                }
                return PdfObject.Name(name.toString())
            }
            '('.code -> return PdfObject.Str(literalString(), hex = false)
            '<'.code -> {
                if (pos + 1 < size && bytes.at(pos + 1) == '<'.code) {
                    pos += 2
                    val d = PdfDictionary()
                    val keys = HashSet<String>()
                    while (true) {
                        skipSpace()
                        if (pos >= size) throw ParseError
                        if (bytes.at(pos) == '>'.code) {
                            if (pos + 1 >= size || bytes.at(pos + 1) != '>'.code) throw ParseError
                            pos += 2
                            return PdfObject.Dict(d)
                        }
                        val key = (obj(depth + 1) as? PdfObject.Name)?.name ?: throw ParseError
                        val value = obj(depth + 1)
                        if (d.entries.size >= 100_000) throw ParseError
                        if (keys.add(key)) d.entries.add(PdfDictionary.Entry(key, value))
                    }
                }
                pos += 1
                val hex = ArrayList<Int>()
                while (pos < size && bytes.at(pos) != '>'.code) {
                    val c = bytes.at(pos)
                    pos += 1
                    if (isSpace(c)) continue
                    hex.add(hexDigit(c) ?: throw ParseError)
                }
                if (pos >= size) throw ParseError
                pos += 1
                if (hex.size % 2 == 1) hex.add(0)
                val out = ByteArray(hex.size / 2) { ((hex[2 * it] shl 4) or hex[2 * it + 1]).toByte() }
                return PdfObject.Str(out, hex = true)
            }
            '['.code -> {
                pos += 1
                val a = ArrayList<PdfObject>()
                while (true) {
                    skipSpace()
                    if (pos >= size) throw ParseError
                    if (bytes.at(pos) == ']'.code) {
                        pos += 1
                        return PdfObject.Arr(a)
                    }
                    if (a.size >= 1_000_000) throw ParseError
                    a.add(obj(depth + 1))
                }
            }
            else -> {
                val save = pos
                val tok = regularToken()
                if (tok.isEmpty()) throw ParseError
                when (String(tok, Charsets.ISO_8859_1)) {
                    "null" -> return PdfObject.Null
                    "true" -> return PdfObject.Bool(true)
                    "false" -> return PdfObject.Bool(false)
                }
                val n = numberValue(tok) ?: run {
                    pos = save
                    throw ParseError
                }
                // `n g R`?
                if (n is PdfObject.Integer && n.value >= 0) {
                    val mark = pos
                    skipSpace()
                    val gen = numberValue(regularToken())
                    if (gen is PdfObject.Integer && gen.value >= 0) {
                        skipSpace()
                        if (pos < size && bytes.at(pos) == 'R'.code &&
                            (pos + 1 == size || isSpace(bytes.at(pos + 1)) || isDelimiter(bytes.at(pos + 1)))
                        ) {
                            pos += 1
                            return PdfObject.Ref(n.value, gen.value)
                        }
                    }
                    pos = mark
                }
                return n
            }
        }
    }

    private fun literalString(): ByteArray {
        pos += 1
        val out = ByteArrayOutputStream()
        var depth = 1
        while (pos < size) {
            val c = bytes.at(pos)
            pos += 1
            when (c) {
                '\\'.code -> {
                    if (pos >= size) throw ParseError
                    val e = bytes.at(pos)
                    pos += 1
                    when (e) {
                        'n'.code -> out.write(10)
                        'r'.code -> out.write(13)
                        't'.code -> out.write(9)
                        'b'.code -> out.write(8)
                        'f'.code -> out.write(12)
                        13 -> if (pos < size && bytes.at(pos) == 10) pos += 1
                        10 -> Unit
                        in 48..55 -> {
                            var v = e - 48
                            repeat(2) {
                                if (pos < size && bytes.at(pos) in 48..55) {
                                    v = v * 8 + (bytes.at(pos) - 48)
                                    pos += 1
                                }
                            }
                            out.write(v and 0xFF)
                        }
                        else -> out.write(e)
                    }
                }
                '('.code -> {
                    depth += 1
                    out.write(c)
                }
                ')'.code -> {
                    depth -= 1
                    if (depth == 0) return out.toByteArray()
                    out.write(c)
                }
                else -> out.write(c)
            }
            if (out.size() > (64 shl 20)) throw ParseError
        }
        throw ParseError
    }
}
