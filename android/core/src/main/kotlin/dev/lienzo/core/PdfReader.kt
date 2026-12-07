package dev.lienzo.core

import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.zip.Inflater
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

// A small, lenient PDF reader for link previews: what LienzoCore reads with CoreGraphics (CGPDFDocument) — the
// document information Title, the first page's crop box and rotation, and the first line of text of page 1 — read
// the same way on Android and the JVM, so titles and rendered page sizes agree across platforms. Rasterizing the page
// is left to the platform ([PreviewImagingBackend]). Not a general PDF library: no fonts, no graphics.

internal sealed class PdfObj {
    object Null : PdfObj()
    data class Bool(val value: Boolean) : PdfObj()
    data class Num(val value: Double) : PdfObj()
    class Str(val bytes: ByteArray) : PdfObj()
    data class Name(val name: String) : PdfObj()
    class Arr(val items: List<PdfObj>) : PdfObj()
    class Dict(val map: Map<String, PdfObj>) : PdfObj() {
        operator fun get(key: String): PdfObj? = map[key]
    }
    data class Ref(val num: Int, val gen: Int) : PdfObj()
    /** `raw` is the encoded stream data (filters not applied). */
    class Stream(val dict: Dict, val raw: ByteArray) : PdfObj()
    /** Content-stream operator or unknown keyword. */
    data class Op(val name: String) : PdfObj()
}

/**
 * An object nested deeper than [PdfLexer.MAX_DEPTH] levels: the indirect object holding it cannot be read (it resolves
 * to nothing), as with CoreGraphics.
 */
internal class PdfNestingException : IllegalStateException("PDF nesting too deep")

/**
 * Tokenizer / object parser over PDF bytes (file syntax and content streams).
 *
 * Arrays and dictionaries nest at most [MAX_DEPTH] levels, the limit of CoreGraphics (a dictionary holding 511 nested
 * arrays is read, one holding 512 is not). Past it, file syntax throws [PdfNestingException] (the object is unreadable);
 * a content stream (`contentStream = true`) skips the too-deep operand and keeps scanning, as `CGPDFScanner` does.
 * Recursion is bounded either way.
 */
internal class PdfLexer(
    val b: ByteArray,
    var pos: Int = 0,
    private val doc: PdfDocument? = null,
    private val contentStream: Boolean = false,
) {
    companion object {
        /** Levels of nested arrays / dictionaries an object may have (CoreGraphics reads 512, not 513). */
        const val MAX_DEPTH = 512

        fun isWhite(c: Int) = c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32
        fun isDelim(c: Int) = c == '('.code || c == ')'.code || c == '<'.code || c == '>'.code || c == '['.code ||
            c == ']'.code || c == '{'.code || c == '}'.code || c == '/'.code || c == '%'.code
        fun isRegular(c: Int) = !isWhite(c) && !isDelim(c)
    }

    private fun at(i: Int) = b[i].toInt() and 0xFF
    val atEnd: Boolean get() = pos >= b.size

    fun skipSpace() {
        while (pos < b.size) {
            val c = at(pos)
            if (isWhite(c)) pos++
            else if (c == '%'.code) { while (pos < b.size && at(pos) != 10 && at(pos) != 13) pos++ }
            else break
        }
    }

    /** Next regular token as text (no delimiters), without consuming it. */
    private fun peekWord(from: Int): Pair<String, Int>? {
        var i = from
        while (i < b.size && isWhite(at(i))) i++
        val start = i
        while (i < b.size && isRegular(at(i))) i++
        return if (i > start) Pair(String(b, start, i - start, Charsets.ISO_8859_1), i) else null
    }

    /**
     * Parses one object; `R` references are recognized when [refs] is true. Null at the end of the data. `depth` = number
     * of arrays / dictionaries around it.
     */
    fun next(refs: Boolean = true, depth: Int = 0): PdfObj? {
        skipSpace()
        if (pos >= b.size) return null
        val c = at(pos)
        val opensContainer = c == '['.code || (c == '<'.code && pos + 1 < b.size && at(pos + 1) == '<'.code)
        if (opensContainer && depth >= MAX_DEPTH) {
            if (!contentStream) throw PdfNestingException()
            skipContainer()
            return PdfObj.Null
        }
        when {
            c == '/'.code -> {
                pos++
                val out = ByteArrayOutputStream()
                while (pos < b.size && isRegular(at(pos))) {
                    val x = at(pos)
                    if (x == '#'.code && pos + 2 < b.size && hex(at(pos + 1)) >= 0 && hex(at(pos + 2)) >= 0) {
                        out.write(hex(at(pos + 1)) * 16 + hex(at(pos + 2))); pos += 3
                    } else { out.write(x); pos++ }
                }
                return PdfObj.Name(String(out.toByteArray(), Charsets.ISO_8859_1))
            }
            c == '('.code -> return PdfObj.Str(literalString())
            c == '<'.code && pos + 1 < b.size && at(pos + 1) == '<'.code -> {
                pos += 2
                val map = LinkedHashMap<String, PdfObj>()
                while (true) {
                    skipSpace()
                    if (pos >= b.size) break
                    if (at(pos) == '>'.code && pos + 1 < b.size && at(pos + 1) == '>'.code) { pos += 2; break }
                    val key = next(refs, depth + 1) ?: break
                    if (key !is PdfObj.Name) continue
                    val value = next(refs, depth + 1) ?: break
                    if (!map.containsKey(key.name)) map[key.name] = value
                }
                val dict = PdfObj.Dict(map)
                // `stream` keyword after the dictionary.
                val save = pos
                val word = peekWord(pos)
                if (word != null && word.first == "stream") {
                    pos = word.second
                    if (pos < b.size && at(pos) == 13) pos++
                    if (pos < b.size && at(pos) == 10) pos++
                    return PdfObj.Stream(dict, streamData(dict, pos))
                }
                pos = save
                return dict
            }
            c == '<'.code -> {
                pos++
                val out = ByteArrayOutputStream()
                var hi = -1
                while (pos < b.size && at(pos) != '>'.code) {
                    val h = hex(at(pos)); pos++
                    if (h < 0) continue
                    if (hi < 0) hi = h else { out.write(hi * 16 + h); hi = -1 }
                }
                if (hi >= 0) out.write(hi * 16)
                if (pos < b.size) pos++
                return PdfObj.Str(out.toByteArray())
            }
            c == '['.code -> {
                pos++
                val items = ArrayList<PdfObj>()
                while (true) {
                    skipSpace()
                    if (pos >= b.size) break
                    if (at(pos) == ']'.code) { pos++; break }
                    items.add(next(refs, depth + 1) ?: break)
                }
                return PdfObj.Arr(items)
            }
            c == ']'.code || c == '>'.code || c == ')'.code || c == '{'.code || c == '}'.code -> {
                pos++
                return PdfObj.Op(c.toChar().toString())
            }
            else -> {
                val start = pos
                while (pos < b.size && isRegular(at(pos))) pos++
                if (pos == start) { pos++; return PdfObj.Op(c.toChar().toString()) }
                val word = String(b, start, pos - start, Charsets.ISO_8859_1)
                val number = parseNumber(word)
                if (number != null) {
                    if (refs && word.all { it in '0'..'9' }) {
                        // `num gen R`
                        val second = peekWord(pos)
                        if (second != null && second.first.all { it in '0'..'9' }) {
                            val third = peekWord(second.second)
                            if (third != null && third.first == "R") {
                                pos = third.second
                                return PdfObj.Ref(word.toIntOrNull() ?: 0, second.first.toIntOrNull() ?: 0)
                            }
                        }
                    }
                    return PdfObj.Num(number)
                }
                return when (word) {
                    "true" -> PdfObj.Bool(true)
                    "false" -> PdfObj.Bool(false)
                    "null" -> PdfObj.Null
                    else -> PdfObj.Op(word)
                }
            }
        }
    }

    private fun parseNumber(w: String): Double? {
        if (w.isEmpty()) return null
        var i = 0
        if (w[0] == '+' || w[0] == '-') i++
        var digits = 0
        var dots = 0
        while (i < w.length) {
            when (w[i]) {
                in '0'..'9' -> digits++
                '.' -> dots++
                else -> return null
            }
            i++
        }
        if (digits == 0 || dots > 1) return null
        return w.toDoubleOrNull() ?: (if (w.endsWith(".")) w.dropLast(1).toDoubleOrNull() else null)
    }

    private fun literalString(): ByteArray {
        pos++ // (
        val out = ByteArrayOutputStream()
        var depth = 1
        while (pos < b.size) {
            val c = at(pos)
            when (c) {
                '\\'.code -> {
                    pos++
                    if (pos >= b.size) break
                    val e = at(pos)
                    when (e) {
                        'n'.code -> { out.write(10); pos++ }
                        'r'.code -> { out.write(13); pos++ }
                        't'.code -> { out.write(9); pos++ }
                        'b'.code -> { out.write(8); pos++ }
                        'f'.code -> { out.write(12); pos++ }
                        13 -> { pos++; if (pos < b.size && at(pos) == 10) pos++ }
                        10 -> pos++
                        in '0'.code..'7'.code -> {
                            var v = 0
                            var k = 0
                            while (k < 3 && pos < b.size && at(pos) in '0'.code..'7'.code) { v = v * 8 + (at(pos) - '0'.code); pos++; k++ }
                            out.write(v and 0xFF)
                        }
                        else -> { out.write(e); pos++ }
                    }
                }
                '('.code -> { depth++; out.write(c); pos++ }
                ')'.code -> {
                    depth--
                    pos++
                    if (depth == 0) return out.toByteArray()
                    out.write(c)
                }
                13 -> {
                    out.write(10); pos++
                    if (pos < b.size && at(pos) == 10) pos++
                }
                else -> { out.write(c); pos++ }
            }
        }
        return out.toByteArray()
    }

    /** Raw stream bytes starting at `start`: `/Length` when it ends at `endstream`, else up to `endstream`. */
    private fun streamData(dict: PdfObj.Dict, start: Int): ByteArray {
        val length = (doc?.resolve(dict["Length"]) as? PdfObj.Num)?.value?.toLong()
        if (length != null && length >= 0 && start + length <= b.size) {
            var e = (start + length).toInt()
            var k = e
            while (k < b.size && isWhite(at(k))) k++
            if (matches(k, "endstream")) {
                pos = k + 9
                return b.copyOfRange(start, e)
            }
        }
        val end = indexOf("endstream", start)
        if (end < 0) { pos = b.size; return b.copyOfRange(start, b.size) }
        var e = end
        if (e > start && at(e - 1) == 10) e--
        if (e > start && at(e - 1) == 13) e--
        pos = end + 9
        return b.copyOfRange(start, e)
    }

    fun matches(i: Int, word: String): Boolean {
        if (i < 0 || i + word.length > b.size) return false
        for (k in word.indices) if (at(i + k) != word[k].code) return false
        return true
    }

    fun indexOf(word: String, from: Int): Int {
        var i = from
        while (i + word.length <= b.size) {
            if (matches(i, word)) return i
            i++
        }
        return -1
    }

    private fun hex(c: Int): Int = when (c) {
        in '0'.code..'9'.code -> c - '0'.code
        in 'a'.code..'f'.code -> c - 'a'.code + 10
        in 'A'.code..'F'.code -> c - 'A'.code + 10
        else -> -1
    }

    /** Skips the binary data of an inline image (`BI … ID <data> EI`). Call right after `ID`. */
    /**
     * Skips the array or dictionary at [pos] with everything nested in it, without recursion (strings, hex strings and
     * comments may hold brackets). At the end of the data when it is never closed.
     */
    private fun skipContainer() {
        var level = 0
        while (true) {
            skipSpace()
            if (pos >= b.size) return
            val c = at(pos)
            when {
                c == '['.code -> { level++; pos++ }
                c == '<'.code && pos + 1 < b.size && at(pos + 1) == '<'.code -> { level++; pos += 2 }
                c == ']'.code -> { level--; pos++ }
                c == '>'.code && pos + 1 < b.size && at(pos + 1) == '>'.code -> { level--; pos += 2 }
                c == '('.code -> literalString()
                c == '<'.code -> { while (pos < b.size && at(pos) != '>'.code) pos++; if (pos < b.size) pos++ }
                isRegular(c) -> while (pos < b.size && isRegular(at(pos))) pos++
                else -> pos++
            }
            if (level <= 0) return
        }
    }

    fun skipInlineImage() {
        if (pos < b.size && isWhite(at(pos))) pos++
        while (pos + 2 <= b.size) {
            if (at(pos) == 'E'.code && pos + 1 < b.size && at(pos + 1) == 'I'.code &&
                (pos == 0 || isWhite(at(pos - 1))) && (pos + 2 >= b.size || isWhite(at(pos + 2)) || isDelim(at(pos + 2)))
            ) {
                pos += 2
                return
            }
            pos++
        }
        pos = b.size
    }
}

/** A parsed PDF file: cross-reference table, trailer, objects (lazily parsed), decryption with an empty password. */
internal class PdfDocument private constructor(val data: ByteArray) {
    private sealed class Entry {
        data class At(val offset: Int) : Entry()
        data class InStream(val stream: Int, val index: Int) : Entry()
    }

    private val xref = HashMap<Int, Entry>()
    var trailer: PdfObj.Dict = PdfObj.Dict(emptyMap())
        private set
    private val cache = HashMap<Int, PdfObj>()
    private val objectStreams = HashMap<Int, Map<Int, PdfObj>>()
    private val loading = HashSet<Int>()
    private var crypt: PdfDecryptor? = null
    private var encryptRef: Int? = null

    companion object {
        /** Opens a PDF (`%PDF-` within the first 1024 bytes); null when it cannot be read. */
        fun open(data: ByteArray): PdfDocument? = runCatching {
            val head = String(data, 0, minOf(1024, data.size), Charsets.ISO_8859_1)
            if (!head.contains("%PDF-")) return null
            val doc = PdfDocument(data)
            val readable = doc.readXref()
            if (!doc.setUpEncryption()) return null
            if (!readable || doc.catalog() == null) {
                doc.reconstruct()
                if (!doc.setUpEncryption()) return null
            }
            if (doc.catalog() == null) null else doc
        }.getOrNull()
    }

    // MARK: Cross-reference

    private fun readXref(): Boolean = runCatching {
        val lx = PdfLexer(data)
        val sx = lastIndexOf("startxref", data.size - 1)
        if (sx < 0) return false
        lx.pos = sx + 9
        var offset = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: return false
        val seen = HashSet<Int>()
        var first = true
        while (offset in 0 until data.size && seen.add(offset)) {
            val section = readSection(offset) ?: return false
            if (first) { trailer = section; first = false }
            (section["XRefStm"] as? PdfObj.Num)?.value?.toInt()?.let { if (seen.add(it)) readSection(it) }
            offset = (section["Prev"] as? PdfObj.Num)?.value?.toInt() ?: break
        }
        !first && trailer["Root"] != null
    }.getOrDefault(false)

    /** One xref section (table or stream) merged into [xref] without overriding newer entries; returns its trailer. */
    private fun readSection(offset: Int): PdfObj.Dict? {
        val lx = PdfLexer(data, offset, this)
        lx.skipSpace()
        if (lx.matches(lx.pos, "xref")) {
            lx.pos += 4
            while (true) {
                lx.skipSpace()
                if (lx.matches(lx.pos, "trailer")) { lx.pos += 7; break }
                val start = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: return null
                val count = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: return null
                for (k in 0 until count) {
                    val off = (lx.next(refs = false) as? PdfObj.Num)?.value?.toLong() ?: return null
                    lx.next(refs = false) // generation
                    val type = (lx.next(refs = false) as? PdfObj.Op)?.name ?: return null
                    val num = start + k
                    if (type == "n" && off > 0 && !xref.containsKey(num)) xref[num] = Entry.At(off.toInt())
                    if (type == "f" && !xref.containsKey(num)) xref[num] = Entry.At(-1)
                }
            }
            return lx.next() as? PdfObj.Dict
        }
        // Cross-reference stream: `n g obj << /Type /XRef … >> stream`.
        lx.next(refs = false); lx.next(refs = false)
        val kw = lx.next(refs = false)
        if (kw != PdfObj.Op("obj")) return null
        val stream = lx.next() as? PdfObj.Stream ?: return null
        val dict = stream.dict
        if ((dict["Type"] as? PdfObj.Name)?.name != "XRef") return null
        val w = (dict["W"] as? PdfObj.Arr)?.items?.map { ((it as? PdfObj.Num)?.value ?: 0.0).toInt() } ?: return null
        if (w.size < 3) return null
        val size = (dict["Size"] as? PdfObj.Num)?.value?.toInt() ?: 0
        val index = (dict["Index"] as? PdfObj.Arr)?.items?.map { ((it as? PdfObj.Num)?.value ?: 0.0).toInt() } ?: listOf(0, size)
        val bytes = PdfFilters.decode(stream.raw, dict, this) ?: return null
        var p = 0
        fun field(width: Int, default: Long): Long {
            if (width == 0) return default
            var v = 0L
            for (k in 0 until width) { v = (v shl 8) or (if (p < bytes.size) bytes[p].toLong() and 0xFF else 0L); p++ }
            return v
        }
        var i = 0
        while (i + 1 < index.size) {
            val start = index[i]
            val count = index[i + 1]
            for (k in 0 until count) {
                if (p >= bytes.size) break
                val type = field(w[0], 1)
                val f2 = field(w[1], 0)
                val f3 = field(w[2], 0)
                val num = start + k
                if (xref.containsKey(num)) continue
                when (type) {
                    1L -> xref[num] = Entry.At(f2.toInt())
                    2L -> xref[num] = Entry.InStream(f2.toInt(), f3.toInt())
                    else -> xref[num] = Entry.At(-1)
                }
            }
            i += 2
        }
        return dict
    }

    /** Damaged cross-reference: every `n g obj` in the file (the last one wins), and the last trailer / XRef / catalog. */
    private fun reconstruct() {
        xref.clear(); cache.clear(); objectStreams.clear()
        var i = 0
        val n = data.size
        var lastTrailer: PdfObj.Dict? = null
        while (i < n) {
            val c = data[i].toInt() and 0xFF
            if (c == 'o'.code && i + 3 <= n && data[i + 1] == 'b'.code.toByte() && data[i + 2] == 'j'.code.toByte() &&
                (i + 3 == n || !PdfLexer.isRegular(data[i + 3].toInt() and 0xFF))
            ) {
                // Walk back over `num gen `.
                var j = i - 1
                while (j >= 0 && PdfLexer.isWhite(data[j].toInt() and 0xFF)) j--
                val genEnd = j + 1
                while (j >= 0 && data[j] in '0'.code.toByte()..'9'.code.toByte()) j--
                val genStart = j + 1
                while (j >= 0 && PdfLexer.isWhite(data[j].toInt() and 0xFF)) j--
                val numEnd = j + 1
                while (j >= 0 && data[j] in '0'.code.toByte()..'9'.code.toByte()) j--
                val numStart = j + 1
                if (genEnd > genStart && numEnd > numStart && genStart > numEnd) {
                    val num = String(data, numStart, numEnd - numStart, Charsets.ISO_8859_1).toIntOrNull()
                    if (num != null) xref[num] = Entry.At(numStart)
                }
            }
            if (c == 't'.code && i + 7 <= n && String(data, i, 7, Charsets.ISO_8859_1) == "trailer") {
                runCatching { (PdfLexer(data, i + 7, this).next() as? PdfObj.Dict)?.let { lastTrailer = it } }
            }
            i++
        }
        // Objects stored in object streams have no `obj` keyword of their own.
        for (num in xref.keys.sorted()) {
            val s = runCatching { obj(num) }.getOrNull() as? PdfObj.Stream ?: continue
            if ((s.dict["Type"] as? PdfObj.Name)?.name != "ObjStm") continue
            val members = runCatching { objectStream(num) }.getOrNull() ?: continue
            for (member in members.keys) if (!xref.containsKey(member)) xref[member] = Entry.InStream(num, 0)
        }
        val t = lastTrailer
        if (t != null && t["Root"] != null) { trailer = t; return }
        // Trailer of a cross-reference stream, or any catalog.
        var catalog: Int? = null
        for (num in xref.keys.sorted()) {
            val o = runCatching { obj(num) }.getOrNull()
            val d = (o as? PdfObj.Stream)?.dict ?: o as? PdfObj.Dict ?: continue
            if ((d["Type"] as? PdfObj.Name)?.name == "XRef" && d["Root"] != null) { trailer = d; return }
            if ((d["Type"] as? PdfObj.Name)?.name == "Catalog") catalog = num
        }
        catalog?.let { trailer = PdfObj.Dict(mapOf("Root" to PdfObj.Ref(it, 0))) }
    }

    private fun lastIndexOf(word: String, from: Int): Int {
        var i = minOf(from, data.size - word.length)
        while (i >= 0) {
            var k = 0
            while (k < word.length && data[i + k].toInt() == word[k].code) k++
            if (k == word.length) return i
            i--
        }
        return -1
    }

    // MARK: Objects

    fun obj(num: Int): PdfObj? {
        cache[num]?.let { return it }
        if (!loading.add(num)) return null
        try {
            val parsed = when (val e = xref[num]) {
                is Entry.At -> if (e.offset < 0) null else parseAt(e.offset, num)
                is Entry.InStream -> objectStream(e.stream)?.get(num)
                null -> null
            } ?: return null
            cache[num] = parsed
            return parsed
        } finally {
            loading.remove(num)
        }
    }

    private fun parseAt(offset: Int, num: Int): PdfObj? {
        val lx = PdfLexer(data, offset, this)
        val n = lx.next(refs = false) as? PdfObj.Num ?: return null
        val gen = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: return null
        if (lx.next(refs = false) != PdfObj.Op("obj")) return null
        if (n.value.toInt() != num) return null
        val o = try {
            lx.next()
        } catch (e: PdfNestingException) {
            null // nested too deep: unreadable, like an object CoreGraphics cannot parse
        } ?: return null
        return decrypt(o, num, gen)
    }

    private fun objectStream(num: Int): Map<Int, PdfObj>? {
        objectStreams[num]?.let { return it }
        val s = obj(num) as? PdfObj.Stream ?: return null
        val bytes = streamBytes(s) ?: return null
        val count = (s.dict["N"] as? PdfObj.Num)?.value?.toInt() ?: return null
        val first = (s.dict["First"] as? PdfObj.Num)?.value?.toInt() ?: return null
        val lx = PdfLexer(bytes, 0, this)
        val pairs = ArrayList<Pair<Int, Int>>()
        for (k in 0 until count) {
            val on = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: break
            val off = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: break
            pairs.add(on to off)
        }
        val out = HashMap<Int, PdfObj>()
        for ((on, off) in pairs) {
            if (first + off !in bytes.indices) continue
            lx.pos = first + off
            runCatching { lx.next() }.getOrNull()?.let { out[on] = it } // objects inside an object stream are not encrypted again
        }
        objectStreams[num] = out
        return out
    }

    fun resolve(o: PdfObj?, depth: Int = 0): PdfObj? {
        var cur = o
        var d = depth
        while (cur is PdfObj.Ref && d < 32) { cur = obj(cur.num); d++ }
        return if (cur is PdfObj.Ref) null else cur
    }

    fun dict(o: PdfObj?): PdfObj.Dict? = when (val r = resolve(o)) {
        is PdfObj.Dict -> r
        is PdfObj.Stream -> r.dict
        else -> null
    }

    /**
     * Decoded bytes of a stream (filters applied; null for unsupported filters). Every filter stops at `limit` bytes:
     * past it the stream is unreadable (null), unless `keep` is given, in which case the last filter's output is cut at
     * `keep` bytes instead (a prefix is enough: content streams, CMaps).
     */
    fun streamBytes(s: PdfObj.Stream, limit: Int = PdfFilters.MAX_DECODED, keep: Int? = null): ByteArray? =
        PdfFilters.decode(s.raw, s.dict, this, limit, keep)

    fun catalog(): PdfObj.Dict? = runCatching { dict(trailer["Root"]) }.getOrNull()

    // MARK: Encryption

    /** False when the document is encrypted with a password other than the empty one (or an unknown handler). */
    private fun setUpEncryption(): Boolean {
        crypt = null
        val enc = trailer["Encrypt"] ?: return true
        encryptRef = (enc as? PdfObj.Ref)?.num
        val dict = dict(enc) ?: return false
        val id = ((trailer["ID"] as? PdfObj.Arr)?.items?.firstOrNull() as? PdfObj.Str)?.bytes ?: ByteArray(0)
        crypt = PdfDecryptor.create(dict, id) ?: return false
        // Objects read before the key was known were cached undecrypted.
        cache.keys.retainAll { it == encryptRef }
        objectStreams.clear()
        return true
    }

    private fun decrypt(o: PdfObj, num: Int, gen: Int): PdfObj {
        val c = crypt ?: return o
        if (num == encryptRef) return o
        return c.decryptObject(o, num, gen)
    }

    // MARK: Pages

    /** Page 1 of the page tree (depth-first in `Kids` order). */
    fun firstPage(): PdfObj.Dict? {
        val root = dict(catalog()?.get("Pages")) ?: return null
        val seen = HashSet<PdfObj.Dict>()
        fun walk(node: PdfObj.Dict, depth: Int): PdfObj.Dict? {
            if (depth > 64 || !seen.add(node)) return null
            val type = (node["Type"] as? PdfObj.Name)?.name
            val kids = resolve(node["Kids"]) as? PdfObj.Arr
            if (type == "Page" || (kids == null && type != "Pages")) return node
            for (k in kids?.items ?: emptyList()) {
                val child = dict(k) ?: continue
                walk(child, depth + 1)?.let { return it }
            }
            return null
        }
        return walk(root, 0)
    }

    /** An attribute of a page, inherited from its `Parent` chain. */
    fun inherited(page: PdfObj.Dict, key: String): PdfObj? {
        var node: PdfObj.Dict? = page
        var depth = 0
        while (node != null && depth < 64) {
            resolve(node[key])?.let { return it }
            node = dict(node["Parent"])
            depth++
        }
        return null
    }
}

/**
 * Stream filters needed to read structure and content: Flate (with predictors), LZW, ASCIIHex, ASCII85, RunLength. Every
 * filter is bounded (a decompression bomb costs at most `limit` bytes): past `limit` the stream is unreadable (null), or,
 * with `keep`, the last filter's output is cut at `keep` bytes.
 */
internal object PdfFilters {
    /** Default bound of one filter's output: 32 MiB (structure streams of a PDF that is at most 20 MB). */
    const val MAX_DECODED = 32 shl 20

    /** Output of one bounded filter: its bytes (at most the bound) and whether more would have followed. */
    private class Out(bound: Int) {
        val bound = bound
        val buf = ByteArrayOutputStream()
        var over = false
        /** Appends what fits; false once the bound is reached. */
        fun write(b: ByteArray, off: Int, len: Int): Boolean {
            val room = bound - buf.size()
            if (len > room) { buf.write(b, off, maxOf(0, room)); over = true; return false }
            buf.write(b, off, len)
            return true
        }
        fun write(b: Int): Boolean {
            if (buf.size() >= bound) { over = true; return false }
            buf.write(b)
            return true
        }
        fun write(b: ByteArray): Boolean = write(b, 0, b.size)
    }

    fun decode(raw: ByteArray, dict: PdfObj.Dict, doc: PdfDocument?, limit: Int = MAX_DECODED, keep: Int? = null): ByteArray? {
        val filterObj = doc?.resolve(dict["Filter"]) ?: dict["Filter"]
        val filters = when (filterObj) {
            is PdfObj.Name -> listOf(filterObj.name)
            is PdfObj.Arr -> filterObj.items.mapNotNull { (doc?.resolve(it) ?: it) as? PdfObj.Name }.map { it.name }
            else -> emptyList()
        }
        val parmsObj = doc?.resolve(dict["DecodeParms"]) ?: dict["DecodeParms"]
        val parms = filters.indices.map { i ->
            when (parmsObj) {
                is PdfObj.Dict -> if (i == 0) parmsObj else null
                is PdfObj.Arr -> parmsObj.items.getOrNull(i)?.let { (doc?.resolve(it) ?: it) as? PdfObj.Dict }
                else -> null
            }
        }
        var data = raw
        for ((i, f) in filters.withIndex()) {
            val last = i == filters.size - 1
            val bound = if (last && keep != null) minOf(keep, limit) else limit
            val out = Out(bound)
            val produced = when (f) {
                "FlateDecode", "Fl" -> { inflate(data, out); predict(out.buf.toByteArray(), parms[i], bound) ?: return null }
                "LZWDecode", "LZW" -> {
                    lzw(data, ((parms[i]?.get("EarlyChange") as? PdfObj.Num)?.value ?: 1.0).toInt(), out)
                    predict(out.buf.toByteArray(), parms[i], bound) ?: return null
                }
                "ASCIIHexDecode", "AHx" -> { asciiHex(data, out); out.buf.toByteArray() }
                "ASCII85Decode", "A85" -> { ascii85(data, out); out.buf.toByteArray() }
                "RunLengthDecode", "RL" -> { runLength(data, out); out.buf.toByteArray() }
                "Crypt" -> { out.write(data); out.buf.toByteArray() }
                else -> return null
            }
            if (out.over && !(last && keep != null)) return null
            data = produced
        }
        if (filters.isEmpty() && keep != null && data.size > keep) return data.copyOf(keep)
        return data
    }

    private fun inflate(data: ByteArray, out: Out) {
        val buf = ByteArray(65_536)
        for (nowrap in listOf(false, true)) {
            out.buf.reset()
            out.over = false
            val inf = Inflater(nowrap)
            try {
                inf.setInput(data)
                while (!inf.finished()) {
                    val n = inf.inflate(buf)
                    if (n == 0) {
                        if (inf.needsInput() || inf.needsDictionary()) break
                    }
                    if (!out.write(buf, 0, n)) return
                }
                if (out.buf.size() > 0 || inf.finished()) return
            } catch (_: Exception) {
                // A damaged stream keeps what was inflated before the error.
                if (out.buf.size() > 0) return
            } finally {
                inf.end()
            }
        }
    }

    /**
     * PNG / TIFF predictors. Null when the parameters describe rows longer than `bound` (or overflow): such a stream is
     * not readable.
     */
    private fun predict(data: ByteArray, parms: PdfObj.Dict?, bound: Int): ByteArray? {
        val predictor = ((parms?.get("Predictor") as? PdfObj.Num)?.value ?: 1.0).toInt()
        if (predictor < 2) return data
        fun param(key: String, default: Double): Long =
            ((parms?.get(key) as? PdfObj.Num)?.value ?: default).coerceIn(1.0, 1e9).toLong()
        val colors = param("Colors", 1.0)
        val bpc = param("BitsPerComponent", 8.0)
        val columns = param("Columns", 1.0)
        // Each factor is at most 1e9, so colors × bpc fits a Long; the row is checked against the bound before the
        // multiplication by columns can overflow.
        val pixelBits = colors * bpc
        if (pixelBits > bound.toLong() * 8 / columns) return null
        val rowBits = pixelBits * columns
        val bpp = maxOf(1, ((colors * bpc + 7) / 8).toInt())
        val rowLen = ((rowBits + 7) / 8).toInt()
        if (predictor == 2) {
            if (bpc != 8L) return data
            val out = data.copyOf()
            var r = 0
            while (r < out.size) {
                for (i in bpp until minOf(rowLen, out.size - r)) out[r + i] = (out[r + i] + out[r + i - bpp]).toByte()
                r += rowLen
            }
            return out
        }
        // PNG predictors: each row starts with its filter type.
        val out = ByteArrayOutputStream()
        var prev = ByteArray(rowLen)
        var p = 0
        while (p < data.size) {
            val type = data[p].toInt() and 0xFF
            p++
            val row = ByteArray(rowLen)
            val n = minOf(rowLen, data.size - p)
            System.arraycopy(data, p, row, 0, n)
            p += rowLen
            for (i in 0 until rowLen) {
                val a = if (i >= bpp) row[i - bpp].toInt() and 0xFF else 0
                val bb = prev[i].toInt() and 0xFF
                val c = if (i >= bpp) prev[i - bpp].toInt() and 0xFF else 0
                val x = row[i].toInt() and 0xFF
                row[i] = when (type) {
                    1 -> x + a
                    2 -> x + bb
                    3 -> x + (a + bb) / 2
                    4 -> {
                        val pp = a + bb - c
                        val pa = Math.abs(pp - a)
                        val pb = Math.abs(pp - bb)
                        val pc = Math.abs(pp - c)
                        x + if (pa <= pb && pa <= pc) a else if (pb <= pc) bb else c
                    }
                    else -> x
                }.toByte()
            }
            out.write(row, 0, n)
            prev = row
        }
        return out.toByteArray()
    }

    private fun lzw(data: ByteArray, early: Int, out: Out) {
        val table = ArrayList<ByteArray>()
        fun reset() { table.clear(); for (i in 0 until 256) table.add(byteArrayOf(i.toByte())); table.add(ByteArray(0)); table.add(ByteArray(0)) }
        reset()
        var codeLen = 9
        var bitBuf = 0L
        var bits = 0
        var prev: ByteArray? = null
        var i = 0
        while (true) {
            while (bits < codeLen && i < data.size) { bitBuf = (bitBuf shl 8) or (data[i].toLong() and 0xFF); bits += 8; i++ }
            if (bits < codeLen) break
            val code = ((bitBuf shr (bits - codeLen)) and ((1L shl codeLen) - 1)).toInt()
            bits -= codeLen
            if (code == 256) { reset(); codeLen = 9; prev = null; continue }
            if (code == 257) break
            val entry = when {
                code < table.size -> table[code]
                prev != null -> prev + prev[0]
                else -> break
            }
            if (!out.write(entry)) break
            if (prev != null) table.add(prev + entry[0])
            prev = entry
            val next = table.size + early
            codeLen = when {
                next >= 2048 -> 12
                next >= 1024 -> 11
                next >= 512 -> 10
                else -> 9
            }
            if (table.size >= 4096) { /* wait for a clear code */ }
        }
    }

    private fun asciiHex(data: ByteArray, out: Out) {
        var hi = -1
        for (x in data) {
            val c = x.toInt() and 0xFF
            if (c == '>'.code) break
            val h = Character.digit(c, 16)
            if (h < 0) continue
            if (hi < 0) hi = h else { if (!out.write(hi * 16 + h)) return; hi = -1 }
        }
        if (hi >= 0) out.write(hi * 16)
    }

    private fun ascii85(data: ByteArray, out: Out) {
        val group = IntArray(5)
        var n = 0
        var i = 0
        if (data.size >= 2 && data[0] == '<'.code.toByte() && data[1] == '~'.code.toByte()) i = 2
        while (i < data.size) {
            val c = data[i].toInt() and 0xFF
            i++
            if (c == '~'.code) break
            if (PdfLexer.isWhite(c)) continue
            if (c == 'z'.code && n == 0) { repeat(4) { out.write(0) }; if (out.over) return; continue }
            if (c < '!'.code || c > 'u'.code) continue
            group[n++] = c - '!'.code
            if (n == 5) {
                var v = 0L
                for (k in 0 until 5) v = v * 85 + group[k]
                for (k in 3 downTo 0) out.write(((v shr (8 * k)) and 0xFF).toInt())
                if (out.over) return
                n = 0
            }
        }
        if (n > 1) {
            for (k in n until 5) group[k] = 84
            var v = 0L
            for (k in 0 until 5) v = v * 85 + group[k]
            for (k in 3 downTo 4 - (n - 1)) out.write(((v shr (8 * k)) and 0xFF).toInt())
        }
    }

    private fun runLength(data: ByteArray, out: Out) {
        var i = 0
        while (i < data.size) {
            val len = data[i].toInt() and 0xFF
            i++
            when {
                len == 128 -> break
                len < 128 -> { val n = minOf(len + 1, data.size - i); if (!out.write(data, i, n)) return; i += n }
                else -> {
                    if (i < data.size) repeat(257 - len) { out.write(data[i].toInt()) }
                    if (out.over) return
                    i++
                }
            }
        }
    }
}

/**
 * Decoding budget of a PDF read for a preview: port of LienzoCore's `PDFBudget` (same constants, same rules). Streams
 * are judged by their worst case, the declared `/Length` times the largest expansion of each filter, because
 * CoreGraphics decodes whole streams; this reader also bounds every filter ([PdfFilters]).
 *
 * - A font's `ToUnicode` CMap is used only when its worst case is ≤ [MAX_TO_UNICODE_BYTES]; its first
 *   [MAX_CMAP_TEXT_BYTES] are parsed; past [MAX_CMAP_TOTAL_BYTES] of CMap text per document, later fonts read as if they
 *   had no `ToUnicode`.
 * - A CMap creates at most [MAX_CMAP_ENTRIES] entries, a document [MAX_CMAP_TOTAL_ENTRIES].
 * - Page 1's first line is read only when its content streams' worst case is ≤ [MAX_CONTENT_BYTES] (and from at most
 *   the first [MAX_CONTENT_TEXT_BYTES] of decoded content); it is rendered only when everything drawing it decodes fits
 *   ([ResourceWalk]) and it draws at most [MAX_RENDER_OPERATORS] operators.
 */
object PdfBudget {
    const val MAX_TO_UNICODE_BYTES = 32 shl 20
    const val MAX_CMAP_TEXT_BYTES = 2 shl 20
    const val MAX_CMAP_TOTAL_BYTES = 8 shl 20
    const val MAX_CONTENT_BYTES = 256 shl 20
    const val MAX_FONT_BYTES = 512 shl 20
    const val MAX_IMAGE_PIXELS = 64 shl 20
    const val MAX_RESOURCE_DEPTH = 8
    const val MAX_RESOURCE_VISITS = 4096
    /** Decoded content read for the first text line (CoreGraphics reads all of it). */
    const val MAX_CONTENT_TEXT_BYTES = 16 shl 20
    /** Code → text entries one `ToUnicode` CMap may create (parsing stops at the first entry past it, and page 1 is then not rendered). */
    const val MAX_CMAP_ENTRIES = 65_536
    /** CMap entries created per document; past them later fonts read as if they had no `ToUnicode`. */
    const val MAX_CMAP_TOTAL_ENTRIES = 262_144
    /**
     * Operators of [RENDER_OPERATORS] page 1 may draw to be rendered, a Form XObject's counted each time it is drawn. This
     * reader counts them in the first [MAX_CONTENT_TEXT_BYTES] of decoded content within its token limit: a page whose
     * content goes past either is not rendered (CoreGraphics counts all of it: the known difference).
     */
    const val MAX_RENDER_OPERATORS = 50_000
    /** Operators counted against [MAX_RENDER_OPERATORS]: path construction, painting, clipping, text showing, `sh`, `Do`. */
    val RENDER_OPERATORS: Set<String> = setOf(
        "m", "l", "c", "v", "y", "h", "re", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n", "W", "W*", "Tj", "TJ", "'", "\"",
        "sh", "Do",
    )

    /** Largest output/input ratio of a filter; null for filters not known here. */
    fun expansion(filter: String): Long? = when (filter) {
        "FlateDecode", "Fl" -> 1032
        "LZWDecode", "LZW" -> 4096
        "RunLengthDecode", "RL" -> 64
        "ASCII85Decode", "A85" -> 4
        "ASCIIHexDecode", "AHx", "Crypt" -> 1
        else -> null
    }

    /** `length` × every filter's expansion (saturating at Long.MAX_VALUE); null without a length or with an unknown filter. */
    fun worstCase(length: Long?, filters: List<String>): Long? {
        if (length == null || length < 0) return null
        var size: Long = length
        for (f in filters) {
            val ratio = expansion(f) ?: return null
            size = if (size > Long.MAX_VALUE / ratio) Long.MAX_VALUE else size * ratio
        }
        return size
    }

    /** [worstCase] of a stream: `/Length` an integer, `/Filter` a name or an array of names (or absent / null). */
    internal fun worstCase(doc: PdfDocument, s: PdfObj.Stream): Long? {
        val n = (doc.resolve(s.dict["Length"]) as? PdfObj.Num)?.value ?: return null
        if (n < 0 || n != Math.floor(n) || n > 9.0e15) return null
        val filters = when (val f = doc.resolve(s.dict["Filter"])) {
            null, PdfObj.Null -> emptyList()
            is PdfObj.Name -> listOf(f.name)
            is PdfObj.Arr -> f.items.map { (doc.resolve(it) as? PdfObj.Name)?.name ?: return null }
            else -> return null
        }
        return worstCase(n.toLong(), filters)
    }

    /** Whether page 1 may be read for text and rendered (see the object documentation). */
    internal fun pageFits(doc: PdfDocument, page: PdfObj.Dict): Pair<Boolean, Boolean> {
        val walk = ResourceWalk(doc)
        walk.contents(page)
        if (!walk.ok || walk.content > MAX_CONTENT_BYTES) return Pair(false, false)
        doc.dict(doc.inherited(page, "Resources"))?.let { walk.resources(it, 0) }
        return Pair(true, walk.fits)
    }

    /** Port of `PDFBudget.ResourceWalk`: each stream counted once (by object identity). */
    internal class ResourceWalk(private val doc: PdfDocument) {
        var content = 0L
        var fonts = 0L
        var pixels = 0L
        var visits = 0
        var ok = true
        private val seen = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Stream, Boolean>())

        val fits: Boolean get() = ok && content <= MAX_CONTENT_BYTES && fonts <= MAX_FONT_BYTES && pixels <= MAX_IMAGE_PIXELS

        private fun add(a: Long, b: Long): Long = if (a > Long.MAX_VALUE - b) Long.MAX_VALUE else a + b

        private fun visit(): Boolean {
            visits++
            if (visits > MAX_RESOURCE_VISITS) ok = false
            return ok
        }

        private fun count(s: PdfObj.Stream, into: Int) {
            if (!seen.add(s)) return
            val w = worstCase(doc, s) ?: run { ok = false; return }
            when (into) {
                0 -> content = add(content, w)
                else -> fonts = add(fonts, w)
            }
        }

        fun contents(page: PdfObj.Dict) {
            when (val c = doc.resolve(page["Contents"])) {
                is PdfObj.Stream -> count(c, 0)
                is PdfObj.Arr -> for (item in c.items) (doc.resolve(item) as? PdfObj.Stream)?.let { count(it, 0) }
                else -> {}
            }
        }

        fun resources(r: PdfObj.Dict, depth: Int) {
            if (!ok) return
            if (depth > MAX_RESOURCE_DEPTH) { ok = false; return }
            (doc.resolve(r["Font"]) as? PdfObj.Dict)?.let { fontDict ->
                for (v in fontDict.map.values) {
                    if (!visit()) return
                    (doc.resolve(v) as? PdfObj.Dict)?.let { font(it, depth) }
                }
            }
            (doc.resolve(r["XObject"]) as? PdfObj.Dict)?.let { xobjects ->
                for (v in xobjects.map.values) {
                    if (!visit()) return
                    (doc.resolve(v) as? PdfObj.Stream)?.let { xobject(it, depth) }
                }
            }
            (doc.resolve(r["Pattern"]) as? PdfObj.Dict)?.let { patterns ->
                for (v in patterns.map.values) {
                    if (!visit()) return
                    (doc.resolve(v) as? PdfObj.Stream)?.let { form(it, depth) }
                }
            }
        }

        private fun form(x: PdfObj.Stream, depth: Int) {
            if (!seen.add(x)) return
            val w = worstCase(doc, x) ?: run { ok = false; return }
            content = add(content, w)
            (doc.resolve(x.dict["Resources"]) as? PdfObj.Dict)?.let { resources(it, depth + 1) }
        }

        private fun xobject(x: PdfObj.Stream, depth: Int) {
            when ((doc.resolve(x.dict["Subtype"]) as? PdfObj.Name)?.name) {
                "Form" -> form(x, depth)
                "Image" -> {
                    image(x)
                    (doc.resolve(x.dict["SMask"]) as? PdfObj.Stream)?.let { image(it) }
                }
            }
        }

        private fun image(x: PdfObj.Stream) {
            if (!seen.add(x)) return
            fun dim(key: String): Long? = (doc.resolve(x.dict[key]) as? PdfObj.Num)?.value
                ?.takeIf { it == Math.floor(it) && it > 0 && it < 9.0e15 }?.toLong()
            val w = dim("Width") ?: return
            val h = dim("Height") ?: return
            pixels = add(pixels, if (w > Long.MAX_VALUE / h) Long.MAX_VALUE else w * h)
        }

        private fun font(f: PdfObj.Dict, depth: Int) {
            for (key in listOf("ToUnicode", "Encoding")) {
                val s = doc.resolve(f[key]) as? PdfObj.Stream ?: continue
                val w = worstCase(doc, s)
                if (w == null || w > MAX_TO_UNICODE_BYTES) { ok = false; return }
                count(s, 1)
            }
            val descriptor = (doc.resolve(f["FontDescriptor"]) as? PdfObj.Dict)
                ?: (doc.resolve((doc.resolve(f["DescendantFonts"]) as? PdfObj.Arr)?.items?.firstOrNull()) as? PdfObj.Dict)
                    ?.let { doc.resolve(it["FontDescriptor"]) as? PdfObj.Dict }
            if (descriptor != null) {
                for (key in listOf("FontFile", "FontFile2", "FontFile3")) {
                    (doc.resolve(descriptor[key]) as? PdfObj.Stream)?.let { count(it, 1) }
                }
            }
            (doc.resolve(f["CharProcs"]) as? PdfObj.Dict)?.let { procs ->
                for (v in procs.map.values) {
                    if (!visit()) return
                    (doc.resolve(v) as? PdfObj.Stream)?.let { count(it, 0) }
                }
                (doc.resolve(f["Resources"]) as? PdfObj.Dict)?.let { resources(it, depth + 1) }
            }
        }
    }
}

/** Standard security handler with the empty user password (RC4 40–128 bit, AESV2, AESV3), as CoreGraphics opens them. */
internal class PdfDecryptor private constructor(
    private val key: ByteArray,
    private val stringMethod: String,
    private val streamMethod: String,
    private val revision: Int,
) {
    companion object {
        private val PAD = intArrayOf(
            0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
            0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
        ).map { it.toByte() }.toByteArray()

        fun create(enc: PdfObj.Dict, id: ByteArray): PdfDecryptor? = runCatching {
            if ((enc["Filter"] as? PdfObj.Name)?.name != "Standard") return null
            val v = ((enc["V"] as? PdfObj.Num)?.value ?: 0.0).toInt()
            val r = ((enc["R"] as? PdfObj.Num)?.value ?: 2.0).toInt()
            val o = (enc["O"] as? PdfObj.Str)?.bytes ?: return null
            val u = (enc["U"] as? PdfObj.Str)?.bytes ?: return null
            val p = ((enc["P"] as? PdfObj.Num)?.value ?: 0.0).toLong().toInt()
            var lengthBits = ((enc["Length"] as? PdfObj.Num)?.value ?: 40.0).toInt()
            var stringMethod = "RC4"
            var streamMethod = "RC4"
            if (v >= 4) {
                val cf = enc["CF"] as? PdfObj.Dict
                fun method(name: String?): String {
                    if (name == null || name == "Identity") return "None"
                    val f = cf?.get(name) as? PdfObj.Dict ?: return "None"
                    return when ((f["CFM"] as? PdfObj.Name)?.name) {
                        "AESV2" -> "AESV2"
                        "AESV3" -> "AESV3"
                        "V2" -> "RC4"
                        else -> "None"
                    }
                }
                stringMethod = method((enc["StrF"] as? PdfObj.Name)?.name)
                streamMethod = method((enc["StmF"] as? PdfObj.Name)?.name)
                (cf?.map?.values?.firstOrNull() as? PdfObj.Dict)?.get("Length")?.let { (it as? PdfObj.Num)?.value?.toInt() }?.let {
                    lengthBits = if (it <= 32) it * 8 else it
                }
            }
            val key: ByteArray = if (r >= 5) {
                // AESV3: the file key is /UE decrypted with a key derived from the (empty) password and the U salts.
                val ue = (enc["UE"] as? PdfObj.Str)?.bytes ?: return null
                val keySalt = u.copyOfRange(40, 48)
                val intermediate = if (r >= 6) hash2B(ByteArray(0), keySalt, ByteArray(0)) else sha256(keySalt)
                val c = Cipher.getInstance("AES/CBC/NoPadding")
                c.init(Cipher.DECRYPT_MODE, SecretKeySpec(intermediate, "AES"), IvParameterSpec(ByteArray(16)))
                c.doFinal(ue.copyOf(32))
            } else {
                val n = if (r == 2) 5 else (lengthBits / 8).coerceIn(5, 16)
                val md = MessageDigest.getInstance("MD5")
                md.update(PAD)
                md.update(o.copyOf(32))
                md.update(byteArrayOf(p.toByte(), (p shr 8).toByte(), (p shr 16).toByte(), (p shr 24).toByte()))
                md.update(id)
                val meta = enc["EncryptMetadata"] as? PdfObj.Bool
                if (r >= 4 && meta?.value == false) md.update(byteArrayOf(-1, -1, -1, -1))
                var h = md.digest()
                if (r >= 3) repeat(50) { h = MessageDigest.getInstance("MD5").digest(h.copyOf(n)) }
                h.copyOf(n)
            }
            // The empty user password must open it (CoreGraphics unlocks with "" only).
            val ok = when {
                r >= 6 -> hash2B(ByteArray(0), u.copyOfRange(32, 40), ByteArray(0)).contentEquals(u.copyOf(32))
                r == 5 -> sha256(u.copyOfRange(32, 40)).contentEquals(u.copyOf(32))
                r == 2 -> rc4(key, PAD).contentEquals(u.copyOf(32))
                else -> {
                    val md = MessageDigest.getInstance("MD5")
                    md.update(PAD)
                    md.update(id)
                    var x = rc4(key, md.digest())
                    for (i in 1..19) x = rc4(ByteArray(key.size) { (key[it].toInt() xor i).toByte() }, x)
                    x.contentEquals(u.copyOf(16))
                }
            }
            if (!ok) return null
            PdfDecryptor(key, stringMethod, streamMethod, r)
        }.getOrNull()

        private fun sha256(vararg parts: ByteArray): ByteArray {
            val md = MessageDigest.getInstance("SHA-256")
            for (p in parts) md.update(p)
            return md.digest()
        }

        /** ISO 32000-2 algorithm 2.B (revision 6). */
        private fun hash2B(password: ByteArray, salt: ByteArray, udata: ByteArray): ByteArray {
            var k = sha256(password, salt, udata)
            var round = 0
            while (true) {
                val k1 = ByteArrayOutputStream()
                repeat(64) { k1.write(password); k1.write(k); k1.write(udata) }
                val c = Cipher.getInstance("AES/CBC/NoPadding")
                c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(k.copyOf(16), "AES"), IvParameterSpec(k.copyOfRange(16, 32)))
                val e = c.doFinal(k1.toByteArray())
                var mod = 0
                for (i in 0 until 16) mod += e[i].toInt() and 0xFF
                k = when (mod % 3) {
                    0 -> MessageDigest.getInstance("SHA-256").digest(e)
                    1 -> MessageDigest.getInstance("SHA-384").digest(e)
                    else -> MessageDigest.getInstance("SHA-512").digest(e)
                }
                round++
                if (round >= 64 && (e[e.size - 1].toInt() and 0xFF) <= round - 32) break
            }
            return k.copyOf(32)
        }

        private fun rc4(key: ByteArray, data: ByteArray): ByteArray {
            val s = IntArray(256) { it }
            var j = 0
            for (i in 0 until 256) {
                j = (j + s[i] + (key[i % key.size].toInt() and 0xFF)) and 0xFF
                val t = s[i]; s[i] = s[j]; s[j] = t
            }
            val out = ByteArray(data.size)
            var i = 0
            j = 0
            for (k in data.indices) {
                i = (i + 1) and 0xFF
                j = (j + s[i]) and 0xFF
                val t = s[i]; s[i] = s[j]; s[j] = t
                out[k] = (data[k].toInt() xor s[(s[i] + s[j]) and 0xFF]).toByte()
            }
            return out
        }
    }

    private fun objectKey(num: Int, gen: Int, aes: Boolean): ByteArray {
        if (revision >= 5) return key
        val md = MessageDigest.getInstance("MD5")
        md.update(key)
        md.update(byteArrayOf(num.toByte(), (num shr 8).toByte(), (num shr 16).toByte(), gen.toByte(), (gen shr 8).toByte()))
        if (aes) md.update(byteArrayOf(0x73, 0x41, 0x6C, 0x54))
        return md.digest().copyOf(minOf(key.size + 5, 16))
    }

    private fun decryptBytes(data: ByteArray, num: Int, gen: Int, method: String): ByteArray = runCatching {
        when (method) {
            "RC4" -> rc4(objectKey(num, gen, false), data)
            "AESV2", "AESV3" -> {
                if (data.size < 32 || data.size % 16 != 0) return data.copyOfRange(minOf(16, data.size), data.size)
                val c = Cipher.getInstance("AES/CBC/PKCS5Padding")
                c.init(Cipher.DECRYPT_MODE, SecretKeySpec(objectKey(num, gen, true), "AES"), IvParameterSpec(data.copyOf(16)))
                c.doFinal(data, 16, data.size - 16)
            }
            else -> data
        }
    }.getOrDefault(data)

    fun decryptObject(o: PdfObj, num: Int, gen: Int): PdfObj = when (o) {
        is PdfObj.Str -> PdfObj.Str(decryptBytes(o.bytes, num, gen, stringMethod))
        is PdfObj.Arr -> PdfObj.Arr(o.items.map { decryptObject(it, num, gen) })
        is PdfObj.Dict -> PdfObj.Dict(o.map.mapValues { (_, v) -> decryptObject(v, num, gen) })
        is PdfObj.Stream -> {
            val type = (o.dict["Type"] as? PdfObj.Name)?.name
            if (type == "XRef") o else {
                val dict = decryptObject(o.dict, num, gen) as PdfObj.Dict
                PdfObj.Stream(dict, decryptBytes(o.raw, num, gen, streamMethod))
            }
        }
        else -> o
    }
}

/** What a PDF contributes to a preview, read without rendering ([PdfInspector.read]). */
internal class PdfFacts(
    /** `Title` of the document information dictionary (collapsed; null when empty). */
    val title: String?,
    /** First line of text of page 1 with a letter or digit (collapsed, ≤ 300 scalars). */
    val firstLine: String?,
    /** Page 1 crop box (intersected with the media box), in points: x0, y0, x1, y1. */
    val cropBox: DoubleArray,
    /** Page rotation: 0, 90, 180 or 270. */
    val rotation: Int,
    /** False when drawing page 1 would decode more than [PdfBudget] allows: it is not rendered. */
    val renderable: Boolean = true,
)

internal object PdfInspector {
    /**
     * Facts of page 1; null when the PDF cannot be read (not a PDF, no readable first page). Never throws: a malformed
     * PDF must not fail the preview it is part of (let alone the other previews of a batch).
     */
    fun read(data: ByteArray): PdfFacts? = runCatching { readOrThrow(data) }.getOrNull()

    private fun readOrThrow(data: ByteArray): PdfFacts? {
        val doc = PdfDocument.open(data) ?: return null
        val page = doc.firstPage() ?: return null
        val title = runCatching {
            val info = doc.dict(doc.trailer["Info"])
            (doc.resolve(info?.get("Title")) as? PdfObj.Str)?.let { HtmlText.clean(textString(it.bytes), HtmlMetadata.MAX_TITLE) }
        }.getOrNull()
        fun rect(o: PdfObj?): DoubleArray? {
            val a = (o as? PdfObj.Arr)?.items?.map { (doc.resolve(it) as? PdfObj.Num)?.value } ?: return null
            if (a.size < 4 || a.any { it == null }) return null
            return doubleArrayOf(minOf(a[0]!!, a[2]!!), minOf(a[1]!!, a[3]!!), maxOf(a[0]!!, a[2]!!), maxOf(a[1]!!, a[3]!!))
        }
        val media = rect(doc.inherited(page, "MediaBox")) ?: doubleArrayOf(0.0, 0.0, 612.0, 792.0)
        var crop = rect(doc.inherited(page, "CropBox")) ?: media
        crop = doubleArrayOf(maxOf(crop[0], media[0]), maxOf(crop[1], media[1]), minOf(crop[2], media[2]), minOf(crop[3], media[3]))
        if (crop[2] <= crop[0] || crop[3] <= crop[1]) crop = media
        val rotate = ((doc.inherited(page, "Rotate") as? PdfObj.Num)?.value ?: 0.0).toInt()
        val rotation = ((rotate % 360) + 360) % 360
        val (text, render) = runCatching { PdfBudget.pageFits(doc, page) }.getOrDefault(Pair(false, false))
        var firstLine: String? = null
        var renderable = false
        if (text) {
            runCatching {
                val collector = PdfTextCollector(doc, page, countOperators = render)
                firstLine = collector.firstLine()
                renderable = render && collector.operators <= PdfBudget.MAX_RENDER_OPERATORS && !collector.cmapCut
            }
        }
        return PdfFacts(title, firstLine, crop, if (rotation % 90 == 0) rotation else 0, renderable)
    }

    private val pdfDocHigh = intArrayOf(
        0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044, 0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D, 0x2018,
        0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x0141, 0x0152, 0x0160, 0x0178, 0x017D, 0x0131, 0x0142, 0x0153, 0x0161, 0x017E, 0xFFFD,
        0x20AC,
    )
    private val pdfDocLow = intArrayOf(0x02D8, 0x02C7, 0x02C6, 0x02D9, 0x02DD, 0x02DB, 0x02DA, 0x02DC)

    /** A PDF text string: UTF-16BE with a byte order mark, UTF-8 with one, else PDFDocEncoding. */
    fun textString(b: ByteArray): String {
        if (b.size >= 2 && (b[0].toInt() and 0xFF) == 0xFE && (b[1].toInt() and 0xFF) == 0xFF) {
            return utf16(b.copyOfRange(2, b.size))
        }
        if (b.size >= 3 && (b[0].toInt() and 0xFF) == 0xEF && (b[1].toInt() and 0xFF) == 0xBB && (b[2].toInt() and 0xFF) == 0xBF) {
            return HtmlCharset.decodeUTF8Lossy(b.copyOfRange(3, b.size))
        }
        val sb = StringBuilder(b.size)
        for (x in b) {
            val c = x.toInt() and 0xFF
            sb.append(
                when (c) {
                    in 0x18..0x1F -> pdfDocLow[c - 0x18].toChar()
                    in 0x80..0xA0 -> pdfDocHigh[c - 0x80].toChar()
                    0xAD -> '�'
                    else -> c.toChar()
                },
            )
        }
        return sb.toString()
    }

    /** UTF-16BE units (an odd trailing byte dropped); lone surrogates become U+FFFD. */
    fun utf16(b: ByteArray): String {
        val units = CharArray(b.size / 2) { (((b[2 * it].toInt() and 0xFF) shl 8) or (b[2 * it + 1].toInt() and 0xFF)).toChar() }
        val sb = StringBuilder(units.size)
        var i = 0
        while (i < units.size) {
            val c = units[i]
            if (Character.isHighSurrogate(c) && i + 1 < units.size && Character.isLowSurrogate(units[i + 1])) {
                sb.append(c).append(units[i + 1]); i += 2; continue
            }
            sb.append(if (Character.isSurrogate(c)) '�' else c)
            i++
        }
        return sb.toString()
    }
}

/**
 * Collects the text of a PDF page line by line, as LienzoCore's `PDFTextCollector` does with `CGPDFScanner`:
 * text-showing operators `Tj`, `TJ`, `'`, `"`; a new line on `T*`, `'`, `"`, `Td`/`TD` with a vertical move and `Tm`
 * with another baseline. Strings are decoded with the font's `ToUnicode` CMap when it has one; simple fonts without
 * it as windows-1252; composite fonts without it are skipped. Fonts come from the page's own `/Resources` (not
 * inherited ones), as CoreGraphics' page dictionary gives them.
 */
internal class PdfTextCollector(private val doc: PdfDocument, page: PdfObj.Dict, private val countOperators: Boolean = false) {
    private val lines = ArrayList<String>()
    private var current = StringBuilder()
    private var decoder: FontDecoder? = null
    private val decoders = HashMap<String, FontDecoder>()
    private var lastMatrixY: Double? = null
    private val fonts: PdfObj.Dict? = doc.dict(doc.dict(page["Resources"])?.get("Font"))
    private val contents: ByteArray
    /** CMap bytes parsed so far ([PdfBudget.MAX_CMAP_TOTAL_BYTES]). */
    private val cmapBytes = intArrayOf(0)
    /** CMap entries created so far ([PdfBudget.MAX_CMAP_TOTAL_ENTRIES]). */
    private val cmapEntries = intArrayOf(0)
    /** True when the content was cut at [PdfBudget.MAX_CONTENT_TEXT_BYTES]: its operators cannot all be counted. */
    private var contentCut = false
    /** XObjects of the page's (inherited) resources, for `Do`. */
    private val xobjects: PdfObj.Dict? = doc.dict(doc.dict(doc.inherited(page, "Resources"))?.get("XObject"))
    /** Form XObject costs (each form's own count, once) and the forms being counted. */
    private val formCosts = java.util.IdentityHashMap<PdfObj.Stream, Long>()
    private val activeForms = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Stream, Boolean>())
    /**
     * [PdfBudget.RENDER_OPERATORS] drawing page 1 takes (Form XObjects counted each time they are drawn), saturating;
     * past [PdfBudget.MAX_RENDER_OPERATORS] when it could not be counted to the end. 0 unless `countOperators`.
     */
    var operators = 0L
        private set
    /** A CMap read for the text stopped at [PdfBudget.MAX_CMAP_ENTRIES]: a hostile one, which some renderers expand whole. */
    var cmapCut = false
        private set

    init {
        // At most the first MAX_CONTENT_TEXT_BYTES of decoded content are read.
        val out = ByteArrayOutputStream()
        fun take(s: PdfObj.Stream, separator: Boolean) {
            val room = PdfBudget.MAX_CONTENT_TEXT_BYTES - out.size()
            if (room <= 0) return
            if (room <= 0) { contentCut = true; return }
            val bytes = doc.streamBytes(s, PdfBudget.MAX_CONTENT_TEXT_BYTES, room) ?: return
            out.write(bytes)
            if (out.size() >= PdfBudget.MAX_CONTENT_TEXT_BYTES) contentCut = true
            if (separator && out.size() < PdfBudget.MAX_CONTENT_TEXT_BYTES) out.write(10)
        }
        when (val c = doc.resolve(page["Contents"])) {
            is PdfObj.Stream -> take(c, false)
            is PdfObj.Arr -> for (item in c.items) (doc.resolve(item) as? PdfObj.Stream)?.let { take(it, true) }
            else -> {}
        }
        contents = out.toByteArray()
    }

    private val done: Boolean get() = lines.isNotEmpty()

    private companion object {
        /** Tokens read at most from one content stream (operands and operators). */
        const val MAX_STEPS = 2_000_000
    }

    private val over: Long get() = PdfBudget.MAX_RENDER_OPERATORS + 1L

    private fun add(a: Long, b: Long): Long = if (a > Long.MAX_VALUE - b) Long.MAX_VALUE else a + b

    /**
     * First text line of the page; with `countOperators`, also counts [operators]. The scan stops once nothing can change
     * its result: the first line is known and the count is not wanted or already past the budget.
     */
    fun firstLine(): String? {
        val lx = PdfLexer(contents, contentStream = true)
        val operands = ArrayList<PdfObj>()
        var steps = 0
        if (countOperators && contentCut) operators = over
        while (!lx.atEnd && steps < MAX_STEPS) {
            steps++
            val o = lx.next(refs = false) ?: break
            if (o !is PdfObj.Op) { operands.add(o); continue }
            if (countOperators && operators <= PdfBudget.MAX_RENDER_OPERATORS && o.name in PdfBudget.RENDER_OPERATORS) {
                operators = add(operators, 1)
                if (o.name == "Do") (operands.lastOrNull() as? PdfObj.Name)?.let { operators = add(operators, formCost(xobjects, it.name, 1)) }
            }
            when (o.name) {
                "Tf" -> if (!done) {
                    if (operands.lastOrNull() is PdfObj.Num) operands.removeAt(operands.size - 1)
                    (operands.lastOrNull() as? PdfObj.Name)?.let { setFont(it.name) }
                }
                "Tj" -> show(operands)
                "'", "\"" -> { newline(); show(operands) }
                "TJ" -> if (!done) {
                    (operands.lastOrNull() as? PdfObj.Arr)?.let { array ->
                        for (item in array.items) {
                            when (item) {
                                is PdfObj.Str -> current.append(decode(item.bytes))
                                is PdfObj.Num -> if (item.value < -200) current.append(' ')
                                else -> {}
                            }
                        }
                    }
                }
                "Td", "TD" -> (operands.lastOrNull() as? PdfObj.Num)?.let { if (Math.abs(it.value) > 0.01) newline() }
                "T*" -> newline()
                "Tm" -> (operands.lastOrNull() as? PdfObj.Num)?.let { f ->
                    lastMatrixY?.let { if (Math.abs(it - f.value) > 0.01) newline() }
                    lastMatrixY = f.value
                }
                "ID" -> lx.skipInlineImage()
            }
            operands.clear()
            if (done && (!countOperators || operators > PdfBudget.MAX_RENDER_OPERATORS)) break
        }
        // Content left unread (token limit) cannot be counted.
        if (countOperators && !lx.atEnd && operators <= PdfBudget.MAX_RENDER_OPERATORS) operators = over
        newline()
        return lines.firstOrNull()
    }

    /**
     * Operators drawing the XObject `name` of `xobjects` takes besides its `Do`: a Form XObject's own operators and the
     * forms it draws (each form's count kept once); images and unknown names 0. A form nested deeper than
     * [PdfBudget.MAX_RESOURCE_DEPTH], drawing itself, undecodable, or whose content is not read to the end counts as past
     * the budget. Port of Swift `PDFOperatorCount.formCost`.
     */
    private fun formCost(xobjects: PdfObj.Dict?, name: String, depth: Int): Long {
        val x = doc.resolve(xobjects?.get(name)) as? PdfObj.Stream ?: return 0
        if ((doc.resolve(x.dict["Subtype"]) as? PdfObj.Name)?.name != "Form") return 0
        formCosts[x]?.let { return it }
        if (depth > PdfBudget.MAX_RESOURCE_DEPTH || x in activeForms) return over
        activeForms.add(x)
        try {
            val bytes = doc.streamBytes(x, PdfBudget.MAX_CONTENT_TEXT_BYTES) ?: return over.also { formCosts[x] = it }
            // A form without resources of its own uses its parent's.
            val inner = doc.dict(doc.dict(x.dict["Resources"])?.get("XObject")) ?: xobjects
            val lx = PdfLexer(bytes, contentStream = true)
            var last: PdfObj? = null
            var total = 0L
            var steps = 0
            while (!lx.atEnd && steps < MAX_STEPS && total <= PdfBudget.MAX_RENDER_OPERATORS) {
                steps++
                val o = lx.next(refs = false) ?: break
                if (o !is PdfObj.Op) { last = o; continue }
                if (o.name in PdfBudget.RENDER_OPERATORS) {
                    total = add(total, 1)
                    if (o.name == "Do") (last as? PdfObj.Name)?.let { total = add(total, formCost(inner, it.name, depth + 1)) }
                } else if (o.name == "ID") {
                    lx.skipInlineImage()
                }
                last = null
            }
            if (!lx.atEnd && total <= PdfBudget.MAX_RENDER_OPERATORS) total = over
            val cost = minOf(total, over)
            formCosts[x] = cost
            return cost
        } finally {
            activeForms.remove(x)
        }
    }

    private fun newline() {
        val text = current.toString()
        current = StringBuilder()
        if (done) return
        var hasAlnum = false
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            if (isFoundationAlphanumeric(cp)) { hasAlnum = true; break }
            i += Character.charCount(cp)
        }
        if (!hasAlnum) return
        HtmlText.clean(text, HtmlMetadata.MAX_TITLE)?.let { lines.add(it) }
    }

    private fun show(operands: List<PdfObj>) {
        if (done) return
        val s = operands.lastOrNull() as? PdfObj.Str ?: return
        current.append(decode(s.bytes))
    }

    private fun setFont(name: String) {
        decoders[name]?.let { decoder = it; return }
        val font = doc.dict(fonts?.get(name))
        if (fonts == null || font == null) { decoder = null; return }
        val d = FontDecoder.forFont(doc, font, cmapBytes, cmapEntries)
        if (d.cut) cmapCut = true
        decoders[name] = d
        decoder = d
    }

    private fun decode(bytes: ByteArray): String = (decoder ?: FontDecoder.SIMPLE).decode(bytes)

    /** Maps the codes of one font to text. */
    class FontDecoder private constructor() {
        private val map = HashMap<Long, String>()
        private var codeBytes = 1
        /** No ToUnicode on a composite font: its codes are glyph ids. */
        private var undecodable = false
        private var hasMap = false
        /** The last `parseCMap` stopped at its entry budget. */
        var cut = false
            private set

        companion object {
            val SIMPLE = FontDecoder()

            /** `cmapBytes[0]` / `cmapEntries[0]`: CMap bytes parsed and entries created so far in the document (updated). */
            fun forFont(doc: PdfDocument, font: PdfObj.Dict, cmapBytes: IntArray = intArrayOf(0), cmapEntries: IntArray = intArrayOf(0)): FontDecoder {
                val d = FontDecoder()
                val isComposite = (doc.resolve(font["Subtype"]) as? PdfObj.Name)?.name == "Type0"
                val toUnicode = (doc.resolve(font["ToUnicode"]) as? PdfObj.Stream)?.takeIf {
                    cmapBytes[0] < PdfBudget.MAX_CMAP_TOTAL_BYTES && cmapEntries[0] < PdfBudget.MAX_CMAP_TOTAL_ENTRIES &&
                        (PdfBudget.worstCase(doc, it) ?: Long.MAX_VALUE) <= PdfBudget.MAX_TO_UNICODE_BYTES
                }
                if (toUnicode != null) {
                    doc.streamBytes(toUnicode, PdfBudget.MAX_TO_UNICODE_BYTES, PdfBudget.MAX_CMAP_TEXT_BYTES)?.let {
                        cmapBytes[0] += it.size
                        val limit = minOf(PdfBudget.MAX_CMAP_ENTRIES, PdfBudget.MAX_CMAP_TOTAL_ENTRIES - cmapEntries[0])
                        cmapEntries[0] += d.parseCMap(HtmlCharset.decodeUTF8Lossy(it), isComposite, limit)
                    }
                } else if (isComposite) {
                    // No ToUnicode, or one past the budget (read as if it were absent).
                    d.undecodable = true
                }
                return d
            }
        }

        /**
         * Parses a `ToUnicode` CMap; returns the entries it created (at most `maxEntries`: parsing stops at the first entry
         * past it). Codes are 1 byte for a simple font whatever its `codespacerange` says (only a composite font's codes
         * have the width of the range); 2 bytes by default for a composite font.
         */
        private fun parseCMap(text: String, composite: Boolean, maxEntries: Int): Int {
            codeBytes = if (composite) 2 else 1
            hasMap = true
            var entries = 0
            cut = false
            /** Room for `n` more entries (false: stop parsing). */
            fun take(n: Long): Boolean {
                if (n > maxEntries - entries) { cut = true; return false }
                entries += n.toInt()
                return true
            }
            // Tokens: <hex>, [, ], and words.
            val tokens = ArrayList<String>()
            var i = 0
            val n = text.length
            while (i < n) {
                val ch = text[i]
                when {
                    ch == '<' -> {
                        val end = text.indexOf('>', i)
                        if (end < 0) { tokens.add(text.substring(i)); i = n } else { tokens.add(text.substring(i, end + 1)); i = end + 1 }
                    }
                    ch == '[' || ch == ']' -> { tokens.add(ch.toString()); i++ }
                    Character.isWhitespace(ch) || ch == '\u0085' || ch == ' ' || ch == ' ' || ch == ' ' -> i++
                    else -> {
                        var j = i
                        while (j < n && !(Character.isWhitespace(text[j]) || text[j] == '\u0085' || text[j] == ' ' || text[j] == ' ' ||
                                text[j] == ' ') && text[j] != '<' && text[j] != '[' && text[j] != ']'
                        ) j++
                        tokens.add(text.substring(i, j)); i = j
                    }
                }
            }
            fun hex(t: String): ByteArray? {
                if (!t.startsWith("<") || !t.endsWith(">") || t.length < 2) return null
                val digits = t.substring(1, t.length - 1).filter { !Character.isWhitespace(it) }
                if (digits.length % 2 != 0) return null
                val out = ByteArray(digits.length / 2)
                for (k in out.indices) {
                    val v = digits.substring(2 * k, 2 * k + 2)
                    if (!v.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return null
                    out[k] = v.toInt(16).toByte()
                }
                return out
            }
            fun code(b: ByteArray): Long = b.fold(0L) { acc, x -> ((acc shl 8) or (x.toLong() and 0xFF)) and 0xFFFF_FFFFL }
            fun utf16Units(b: ByteArray): CharArray = CharArray(if (b.size >= 2) b.size / 2 else 0) {
                (((b[2 * it].toInt() and 0xFF) shl 8) or (b[2 * it + 1].toInt() and 0xFF)).toChar()
            }
            fun unitsString(u: CharArray): String = PdfInspector.utf16(ByteArray(u.size * 2) { k ->
                val c = u[k / 2].code
                (if (k % 2 == 0) c shr 8 else c and 0xFF).toByte()
            })
            var k = 0
            var section = ""
            parsing@ while (k < tokens.size) {
                val t = tokens[k]
                when (t) {
                    "begincodespacerange", "beginbfchar", "beginbfrange" -> { section = t; k++; continue }
                    "endcodespacerange", "endbfchar", "endbfrange" -> { section = ""; k++; continue }
                }
                when (section) {
                    "begincodespacerange" -> {
                        if (composite) hex(t)?.takeIf { it.isNotEmpty() }?.let { codeBytes = it.size }
                        k += 2
                    }
                    "beginbfchar" -> {
                        if (k + 1 < tokens.size) {
                            val src = hex(tokens[k])
                            val dst = hex(tokens[k + 1])
                            if (src != null && dst != null) {
                                if (!take(1)) break@parsing
                                map[code(src)] = unitsString(utf16Units(dst))
                            }
                        }
                        k += 2
                    }
                    "beginbfrange" -> {
                        val lo = if (k + 2 < tokens.size) hex(tokens[k]) else null
                        val hi = if (k + 2 < tokens.size) hex(tokens[k + 1]) else null
                        if (lo == null || hi == null) { k++; continue }
                        val a = code(lo)
                        val b = code(hi)
                        if (tokens[k + 2] == "[") {
                            var m = k + 3
                            var c = a
                            var past = false
                            while (m < tokens.size && tokens[m] != "]") {
                                val dst = hex(tokens[m])
                                if (dst != null && c <= b && !past) {
                                    if (!take(1)) break@parsing
                                    map[c] = unitsString(utf16Units(dst))
                                }
                                // Codes are 32-bit at most: a range ending at <FFFFFFFF> stops there (no wrap to 0).
                                if (c == 0xFFFF_FFFFL) past = true else c++
                                m++
                            }
                            k = m + 1
                        } else {
                            val dst = hex(tokens[k + 2])
                            if (dst != null && b >= a && b - a < 65_536) {
                                val units = utf16Units(dst)
                                if (units.isNotEmpty()) {
                                    if (!take(b - a + 1)) break@parsing
                                    var c = a
                                    while (c <= b) {
                                        map[c] = unitsString(units)
                                        units[units.size - 1] = (units[units.size - 1].code + 1).toChar()
                                        c++
                                    }
                                }
                            }
                            k += 3
                        }
                    }
                    else -> k++
                }
            }
            return entries
        }

        fun decode(bytes: ByteArray): String {
            if (undecodable) return ""
            if (!hasMap) return HtmlCharset.decodeWindows1252(bytes)
            val sb = StringBuilder()
            var i = 0
            while (i + codeBytes <= bytes.size) {
                var c = 0L
                for (k in i until i + codeBytes) c = ((c shl 8) or (bytes[k].toLong() and 0xFF)) and 0xFFFF_FFFFL
                map[c]?.let { sb.append(it) }
                i += codeBytes
            }
            return sb.toString()
        }
    }
}
