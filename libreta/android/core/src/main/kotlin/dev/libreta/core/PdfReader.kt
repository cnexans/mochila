package dev.libreta.core

import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.zip.Inflater
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

// A small, lenient PDF reader (adapted from Lienzo's PdfReader, same author, MIT): what LibretaCore reads with
// CoreGraphics (CGPDFDocument) — page tree, boxes, rotation, document title, page text — read the same way on Android
// and the JVM, so imports agree across platforms (conformance/pdf/). Rasterizing pages is left to the platform
// (android.graphics.pdf.PdfRenderer in the app). Not a general PDF library: no fonts, no graphics.

internal sealed class PdfObj {
    object Null : PdfObj()
    data class Bool(val value: Boolean) : PdfObj()
    /** A number; `real` when written with a decimal point (CoreGraphics does not read a real as an integer). */
    data class Num(val value: Double, val real: Boolean = false) : PdfObj()
    class Str(val bytes: ByteArray) : PdfObj()
    data class Name(val name: String) : PdfObj()
    class Arr(val items: List<PdfObj>) : PdfObj()
    class Dict(val map: Map<String, PdfObj>) : PdfObj() {
        operator fun get(key: String): PdfObj? = map[key]
    }
    data class Ref(val num: Int, val gen: Int) : PdfObj()
    /** `raw` is the encoded stream data (filters not applied). */
    /**
     * A stream: its dictionary and raw (still encoded) bytes. A stream of a file source (A9) reads its bytes from the
     * file each time [raw] is asked for, so parsed objects never hold stream data.
     */
    class Stream(val dict: Dict, private val load: () -> ByteArray) : PdfObj() {
        constructor(dict: Dict, raw: ByteArray) : this(dict, { raw })

        val raw: ByteArray get() = load()
    }
    /** Content-stream operator or unknown keyword. */
    data class Op(val name: String) : PdfObj()
}

/**
 * An object nested deeper than [PdfLexer.MAX_DEPTH] levels: the indirect object holding it cannot be read (it resolves
 * to nothing), as with CoreGraphics.
 */
internal open class PdfNestingException(message: String = "PDF nesting too deep") : IllegalStateException(message)

/**
 * A word that is not a number, `true`, `false`, `null` or a reference inside an array or dictionary of file syntax (an
 * exponent such as `1e5`, a stray keyword): CoreGraphics cannot read the indirect object holding it, and neither do we.
 */
internal class PdfSyntaxException : PdfNestingException("PDF syntax error")

/**
 * Tokenizer / object parser over PDF bytes (file syntax and content streams).
 *
 * Arrays and dictionaries nest at most [MAX_DEPTH] levels, the limit of CoreGraphics (a dictionary holding 511 nested
 * arrays is read, one holding 512 is not). Past it, file syntax throws [PdfNestingException] (the object is unreadable);
 * a content stream (`contentStream = true`) skips the too-deep operand and keeps scanning, as `CGPDFScanner` does.
 * Recursion is bounded either way.
 */
internal class PdfLexer(
    val b: PdfBytes,
    var pos: Int = 0,
    private val doc: PdfDocument? = null,
    private val contentStream: Boolean = false,
) {
    constructor(bytes: ByteArray, pos: Int = 0, doc: PdfDocument? = null, contentStream: Boolean = false) :
        this(PdfBytes(bytes), pos, doc, contentStream)

    companion object {
        /** Levels of nested arrays / dictionaries an object may have (CoreGraphics reads 512, not 513). */
        const val MAX_DEPTH = 512

        fun isWhite(c: Int) = c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32
        fun isDelim(c: Int) = c == '('.code || c == ')'.code || c == '<'.code || c == '>'.code || c == '['.code ||
            c == ']'.code || c == '{'.code || c == '}'.code || c == '/'.code || c == '%'.code
        fun isRegular(c: Int) = !isWhite(c) && !isDelim(c)
    }

    private fun at(i: Int) = b.at(i)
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
        return if (i > start) Pair(b.latin1(start, i - start), i) else null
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
                    // Cut off by the end of the file: unreadable for CoreGraphics (m045, a trailer cut inside its /ID).
                    if (pos >= b.size) { if (!contentStream) throw PdfSyntaxException() else break }
                    if (at(pos) == '>'.code && pos + 1 < b.size && at(pos + 1) == '>'.code) { pos += 2; break }
                    val key = next(refs, depth + 1) ?: if (!contentStream) throw PdfSyntaxException() else break
                    // A key that is not a name: CoreGraphics cannot read the object (probed 2026-12-10, m255/m452).
                    if (key !is PdfObj.Name) { if (!contentStream) throw PdfSyntaxException() else continue }
                    val value = next(refs, depth + 1) ?: if (!contentStream) throw PdfSyntaxException() else break
                    map[key.name] = value // a repeated key: the last one counts, as CoreGraphics (m004)
                }
                val dict = PdfObj.Dict(map)
                // `stream` keyword after the dictionary.
                val save = pos
                val word = peekWord(pos)
                // In a content stream `stream` is just an unknown operator (a stream whose `endstream` is missing runs
                // into the next object's: its text is read, as CoreGraphics does).
                if (word != null && word.first == "stream" && !contentStream) {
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
                    if (h < 0) {
                        // Only hex digits and white space: anything else (or no `>`) makes the object unreadable for
                        // CoreGraphics (m417, m234); in a content stream the string ends there and reading goes on
                        // from that character.
                        if (!isWhite(at(pos - 1))) {
                            if (!contentStream) throw PdfSyntaxException()
                            pos--
                            if (hi >= 0) out.write(hi * 16)
                            return PdfObj.Str(out.toByteArray())
                        }
                        continue
                    }
                    if (hi < 0) hi = h else { out.write(hi * 16 + h); hi = -1 }
                }
                if (pos >= b.size && !contentStream) throw PdfSyntaxException()
                if (hi >= 0) out.write(hi * 16)
                if (pos < b.size) pos++
                return PdfObj.Str(out.toByteArray())
            }
            c == '['.code -> {
                pos++
                val items = ArrayList<PdfObj>()
                while (true) {
                    skipSpace()
                    if (pos >= b.size) { if (!contentStream) throw PdfSyntaxException() else break }
                    if (at(pos) == ']'.code) { pos++; break }
                    val item = next(refs, depth + 1) ?: break
                    // In a content stream an operator (or stray delimiter) inside an array drops the array: tokens are
                    // skipped, without nesting, up to the next `]`, after which reading goes on; with no `]` the rest
                    // of the content is lost (CoreGraphics, probed 2026-12-10: pdf/mutants.json).
                    if (contentStream && item is PdfObj.Op) return if (skipToArrayEnd()) PdfObj.Op("") else null
                    items.add(item)
                }
                return PdfObj.Arr(items)
            }
            c == ']'.code || c == '>'.code || c == ')'.code || c == '{'.code || c == '}'.code -> {
                // A stray delimiter or a PostScript brace inside an object's array or dictionary: unreadable for
                // CoreGraphics (m409; a `)` as a dictionary value).
                if (depth > 0 && !contentStream) throw PdfSyntaxException()
                pos++
                return PdfObj.Op(c.toChar().toString())
            }
            else -> {
                val start = pos
                while (pos < b.size && isRegular(at(pos))) pos++
                if (pos == start) { pos++; return PdfObj.Op(c.toChar().toString()) }
                val word = b.latin1(start, pos - start)
                val number = parseNumber(word)
                if (number != null) {
                    if (refs && word.all { it in '0'..'9' }) {
                        // `num gen R`
                        val second = peekWord(pos)
                        // The generation may carry a sign (`8 -0 R`, `8 +0 R`): CoreGraphics resolves those.
                        val gen = second?.first?.removePrefix("-")?.removePrefix("+")
                        if (second != null && !gen.isNullOrEmpty() && gen.all { it in '0'..'9' } &&
                            (second.first.length - gen.length) <= 1
                        ) {
                            val third = peekWord(second.second)
                            if (third != null && third.first == "R") {
                                pos = third.second
                                return PdfObj.Ref(word.toIntOrNull() ?: 0, gen.toIntOrNull() ?: 0)
                            }
                        }
                    }
                    return PdfObj.Num(number, real = word.contains('.'))
                }
                return when (word) {
                    "true" -> PdfObj.Bool(true)
                    "false" -> PdfObj.Bool(false)
                    "null" -> PdfObj.Null
                    else -> if (depth > 0 && !contentStream) throw PdfSyntaxException() else PdfObj.Op(word)
                }
            }
        }
    }

    /** Skips raw tokens (strings read as strings; `[`, `<<`, `>>` not nested) through the next `]`; false at the end. */
    private fun skipToArrayEnd(): Boolean {
        while (true) {
            skipSpace()
            if (pos >= b.size) return false
            val c = at(pos)
            when {
                c == ']'.code -> { pos++; return true }
                c == '('.code -> literalString()
                c == '<'.code && pos + 1 < b.size && at(pos + 1) == '<'.code -> pos += 2
                c == '>'.code && pos + 1 < b.size && at(pos + 1) == '>'.code -> pos += 2
                c == '<'.code -> next(refs = false, depth = 1)
                isDelim(c) -> pos++
                else -> while (pos < b.size && isRegular(at(pos))) pos++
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

    /**
     * Raw stream bytes starting at `start`: `/Length` when it ends at `endstream`, else up to `endstream`. Copied from
     * an array, read on demand from a file source (A9).
     */
    private fun streamData(dict: PdfObj.Dict, start: Int): () -> ByteArray {
        val length = (doc?.resolve(dict["Length"]) as? PdfObj.Num)?.value?.toLong()
        if (length != null && length >= 0 && start + length <= b.size) {
            val e = (start + length).toInt()
            var k = e
            while (k < b.size && isWhite(at(k))) k++
            if (matches(k, "endstream")) {
                pos = k + 9
                return b.streamLoader(start, e)
            }
        }
        val end = indexOf("endstream", start)
        if (end < 0) { pos = b.size; return b.streamLoader(start, b.size) }
        var e = end
        if (e > start && at(e - 1) == 10) e--
        if (e > start && at(e - 1) == 13) e--
        pos = end + 9
        return b.streamLoader(start, e)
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
internal class PdfDocument private constructor(val data: PdfBytes) {
    private sealed class Entry {
        /** `gen`: the entry's generation (a reference must name it, as CoreGraphics checks; 0 in object streams). */
        data class At(val offset: Int, val gen: Int = 0) : Entry()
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
        fun open(data: ByteArray): PdfDocument? = (openChecked(data) as? Opened.Ok)?.doc

        fun openChecked(data: ByteArray): Opened = openChecked(PdfSource.bytes(data))

        /** Outcome of [openChecked]. */
        sealed class Opened {
            class Ok(val doc: PdfDocument) : Opened()
            /** Encrypted with a user password (or an unknown security handler). */
            object Locked : Opened()
            object Unreadable : Opened()
        }

        /**
         * Opens a PDF, telling a password-protected one apart from one that cannot be read. As CoreGraphics: the
         * cross-reference `startxref` leads to is trusted (a readable table whose offsets are wrong leaves the file
         * unreadable); only when there is none is it rebuilt from the `obj` keywords, and then the file needs a
         * `trailer` (or cross-reference stream) naming the catalog.
         */
        fun openChecked(source: PdfSource): Opened = runCatching {
            // Positions are `Int`s: a source over 2 GiB − 1 bytes is past every limit anyway.
            if (source.size > Int.MAX_VALUE) return Opened.Unreadable
            val head = String(source.read(0, 1024), Charsets.ISO_8859_1)
            if (!head.contains("%PDF-")) return Opened.Unreadable
            val doc = PdfDocument(PdfBytes.of(source))
            val readable = doc.readXref()
            // CoreGraphics refuses a cross-reference whose trailer has no integer `/Size` (a rebuilt one needs none).
            if (readable && (doc.trailer["Size"] as? PdfObj.Num)?.real != false) return Opened.Unreadable
            if (!doc.setUpEncryption()) return Opened.Locked
            if (!readable) {
                doc.reconstruct()
                if (!doc.setUpEncryption()) return Opened.Locked
            }
            if (doc.catalog() == null) Opened.Unreadable else Opened.Ok(doc)
        }.getOrDefault(Opened.Unreadable)
    }

    // MARK: Cross-reference

    private fun readXref(): Boolean = runCatching {
        val lx = PdfLexer(data.view())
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
        val lx = PdfLexer(data.view(), offset, this)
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
                    val gen = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt()?.takeIf { it in 0..65535 } ?: return null
                    // An entry that is not `offset gen n|f` (generation 0…65535) makes the table unreadable (rebuilt),
                    // as CoreGraphics (probed 2026-12-10, m057/m471).
                    val type = (lx.next(refs = false) as? PdfObj.Op)?.name?.takeIf { it == "n" || it == "f" } ?: return null
                    val num = start + k
                    if (type == "n" && off > 0 && !xref.containsKey(num)) xref[num] = Entry.At(off.toInt(), gen)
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
                    1L -> xref[num] = Entry.At(f2.toInt(), f3.toInt())
                    2L -> xref[num] = Entry.InStream(f2.toInt(), f3.toInt())
                    else -> xref[num] = Entry.At(-1)
                }
            }
            i += 2
        }
        return dict
    }

    /** Damaged cross-reference: every `n g obj` in the file (the last one wins), and the last trailer / XRef stream. */
    private fun reconstruct() {
        xref.clear(); cache.clear(); objectStreams.clear()
        var i = 0
        val n = data.size
        var lastTrailer: PdfObj.Dict? = null
        while (i < n) {
            val c = data.at(i)
            if (c == 'o'.code && i + 3 <= n && data.at(i + 1) == 'b'.code && data.at(i + 2) == 'j'.code &&
                (i + 3 == n || !PdfLexer.isRegular(data.at(i + 3)))
            ) {
                // Walk back over `num gen `.
                var j = i - 1
                while (j >= 0 && PdfLexer.isWhite(data.at(j))) j--
                val genEnd = j + 1
                while (j >= 0 && data.at(j) in '0'.code..'9'.code) j--
                val genStart = j + 1
                while (j >= 0 && PdfLexer.isWhite(data.at(j))) j--
                val numEnd = j + 1
                while (j >= 0 && data.at(j) in '0'.code..'9'.code) j--
                val numStart = j + 1
                // `n g obj` stands on its own: `/Coun2 0 obj` is not an object (CoreGraphics, m364).
                val bounded = numStart == 0 || !PdfLexer.isRegular(data.at(numStart - 1))
                if (bounded && genEnd > genStart && numEnd > numStart && genStart > numEnd) {
                    val num = data.latin1(numStart, numEnd - numStart).toIntOrNull()
                    val gen = data.latin1(genStart, genEnd - genStart).toIntOrNull() ?: 0
                    if (num != null) xref[num] = Entry.At(numStart, gen)
                }
            }
            if (c == 't'.code && i + 7 <= n && data.latin1(i, 7) == "trailer") {
                runCatching { (PdfLexer(data.view(), i + 7, this).next() as? PdfObj.Dict)?.let { lastTrailer = it } }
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
        // Trailer of a cross-reference stream. A file with neither has no catalog (CoreGraphics does not hunt for one).
        for (num in xref.keys.sorted()) {
            val s = runCatching { obj(num) }.getOrNull() as? PdfObj.Stream ?: continue
            if ((s.dict["Type"] as? PdfObj.Name)?.name == "XRef" && s.dict["Root"] != null) { trailer = s.dict; return }
        }
    }

    private fun lastIndexOf(word: String, from: Int): Int {
        var i = minOf(from, data.size - word.length)
        while (i >= 0) {
            var k = 0
            while (k < word.length && data.at(i + k) == word[k].code) k++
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
        val lx = PdfLexer(data.view(), offset, this)
        val n = lx.next(refs = false) as? PdfObj.Num ?: return null
        val gen = (lx.next(refs = false) as? PdfObj.Num)?.value?.toInt() ?: return null
        if (lx.next(refs = false) != PdfObj.Op("obj")) return null
        // The number in the `n g obj` header is not checked against the entry (CoreGraphics reads it, m245).
        if (n.real) return null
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

    /**
     * The object a reference leads to. As CoreGraphics (probed 2026-12-10, conformance malformed-gen-*): an object not
     * read yet is found only when the reference names the generation of its cross-reference entry (`5 1 R` to an entry
     * `… 00000 n` resolves to nothing); one already read is found by its number alone (a page's `/Parent 2 1 R` still
     * leads to the page-tree node it was reached from). The generation in the object's own `n g obj` header is not
     * looked at.
     */
    fun resolve(o: PdfObj?, depth: Int = 0): PdfObj? {
        var cur = o
        var d = depth
        while (cur is PdfObj.Ref && d < 32) {
            if (!cache.containsKey(cur.num)) {
                val entryGen = when (val e = xref[cur.num]) {
                    is Entry.At -> e.gen
                    is Entry.InStream -> 0
                    null -> return null
                }
                if (entryGen != cur.gen) return null
            }
            cur = obj(cur.num)
            d++
        }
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
        // CoreGraphics ignores an /Encrypt that is not a well-formed standard security handler (review round 3).
        val dict = dict(enc) ?: return true
        if (!PdfDecryptor.wellFormed(dict)) return true
        encryptRef = (enc as? PdfObj.Ref)?.num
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

    /**
     * The page tree's root `/Count`: CoreGraphics' page count. Null when it is not an integer of at least 1 or exceeds
     * the number of objects, as CoreGraphics refuses those. CoreGraphics' number of objects is the larger of the
     * trailer's `/Size` − 1 and the highest object number of the cross-reference, free entries included (probed
     * 2026-12-09: conformance/pdf/files/malformed-dupleaf-*.pdf, where one leaf is repeated up to `/Count`).
     */
    fun pageCount(): Int? {
        val n = resolve(dict(catalog()?.get("Pages"))?.get("Count")) as? PdfObj.Num ?: return null
        if (n.real || !n.value.isFinite() || n.value < 1) return null
        val size = (resolve(trailer["Size"]) as? PdfObj.Num)?.takeIf { !it.real && it.value.isFinite() }?.value ?: 0.0
        val objects = maxOf(size - 1, (xref.keys.maxOrNull() ?: 0).toDouble())
        if (n.value > objects) return null
        return n.value.toInt()
    }

    /** What a dictionary of the page tree is to CoreGraphics. */
    private enum class TreeKind { PAGE, NODE, INVALID }

    /**
     * CoreGraphics' reading of a page-tree dictionary (probed 2026-12-09, conformance malformed-leaf-*): `/Type /Pages`
     * is a node when its `Kids` is an array; `/Type /Page` is a page when its `/Parent` is a dictionary (its `Kids`, if
     * any, are ignored); any other dictionary (no `/Type`, `/Font`, `/XObject`…) is a node when it has a `Kids` array,
     * else a page when its `/Parent` is a dictionary. Everything else cannot be a page.
     */
    private fun treeKind(node: PdfObj.Dict): TreeKind {
        val type = (resolve(node["Type"]) as? PdfObj.Name)?.name
        val kids = resolve(node["Kids"]) is PdfObj.Arr
        val parent = (resolve(node["Parent"]) as? PdfObj.Dict) != null
        return when {
            type == "Pages" -> if (kids) TreeKind.NODE else TreeKind.INVALID
            type == "Page" -> if (parent) TreeKind.PAGE else TreeKind.INVALID
            kids -> TreeKind.NODE
            parent -> TreeKind.PAGE
            else -> TreeKind.INVALID
        }
    }

    /**
     * The first `count` leaves of the page tree, depth-first in `Kids` order (pages as [treeKind] reads them; the
     * same leaf may appear twice). Null, as CoreGraphics cannot give one of
     * those pages, when a kid before them is not a dictionary, is not a page or a node, is one of its own ancestors,
     * is nested deeper than 64 levels, or the tree has fewer leaves (or needs more than 100 000 visits to find them).
     */
    fun pages(count: Int): List<PdfObj.Dict>? {
        val root = dict(catalog()?.get("Pages")) ?: return null
        val out = ArrayList<PdfObj.Dict>()
        val path = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Dict, Boolean>())
        var visits = 0
        fun walk(node: PdfObj.Dict, depth: Int): Boolean {
            if (++visits > 100_000 || depth > 64 || !path.add(node)) return false
            try {
                when (treeKind(node)) {
                    TreeKind.PAGE -> { out.add(node); return true }
                    TreeKind.INVALID -> return false
                    TreeKind.NODE -> {}
                }
                val kids = resolve(node["Kids"]) as PdfObj.Arr
                for (k in kids.items) {
                    if (out.size >= count) return true
                    val child = dict(k) ?: return false
                    if (!walk(child, depth + 1)) return false
                }
                return true
            } finally {
                path.remove(node)
            }
        }
        if (!walk(root, 0) && out.size < count) return null
        return if (out.size >= count) out.subList(0, count).toList() else null
    }

    /** Leaves of the page tree as far as they can be read (at most `limit`): bad kids are skipped. */
    fun readablePages(limit: Int): List<PdfObj.Dict> {
        val root = dict(catalog()?.get("Pages")) ?: return emptyList()
        val out = ArrayList<PdfObj.Dict>()
        val seen = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Dict, Boolean>())
        fun walk(node: PdfObj.Dict, depth: Int) {
            if (out.size >= limit || depth > 64 || !seen.add(node)) return
            when (treeKind(node)) {
                TreeKind.PAGE -> { out.add(node); return }
                TreeKind.INVALID -> return
                TreeKind.NODE -> {}
            }
            val kids = resolve(node["Kids"]) as? PdfObj.Arr
            for (k in kids?.items ?: emptyList()) {
                if (out.size >= limit) return
                val child = dict(k) ?: continue
                walk(child, depth + 1)
            }
        }
        walk(root, 0)
        return out
    }

    /** Page 1 of the page tree (depth-first in `Kids` order). */
    fun firstPage(): PdfObj.Dict? {
        val root = dict(catalog()?.get("Pages")) ?: return null
        val seen = HashSet<PdfObj.Dict>()
        fun walk(node: PdfObj.Dict, depth: Int): PdfObj.Dict? {
            if (depth > 64 || !seen.add(node)) return null
            when (treeKind(node)) {
                TreeKind.PAGE -> return node
                TreeKind.INVALID -> return null
                TreeKind.NODE -> {}
            }
            val kids = resolve(node["Kids"]) as? PdfObj.Arr
            for (k in kids?.items ?: emptyList()) {
                val child = dict(k) ?: continue
                walk(child, depth + 1)?.let { return it }
            }
            return null
        }
        return walk(root, 0)
    }

    /** An attribute of a page, inherited from its `Parent` chain. */
    fun inherited(page: PdfObj.Dict, key: String, accept: (PdfObj) -> Boolean = { true }): PdfObj? {
        var node: PdfObj.Dict? = page
        var depth = 0
        while (node != null && depth < 64) {
            resolve(node[key])?.let { if (accept(it)) return it }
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
        for (nowrap in listOf(false, true)) {
            when (inflateOnce(data, out, nowrap, 65_536)) {
                true -> return
                // Damaged: the bytes inflated in the failing call are lost with a large window, so inflate again
                // byte by byte and keep everything inflated before the error, as CoreGraphics does (review round 3).
                null -> { inflateOnce(data, out, nowrap, 1); if (out.buf.size() > 0) return }
                false -> {}
            }
        }
    }

    /** True: done (or over the limit); false: nothing inflated; null: damaged (out holds what came before the error). */
    private fun inflateOnce(data: ByteArray, out: Out, nowrap: Boolean, window: Int): Boolean? {
        out.buf.reset()
        out.over = false
        val buf = ByteArray(window)
        val inf = Inflater(nowrap)
        try {
            inf.setInput(data)
            while (!inf.finished()) {
                val n = inf.inflate(buf)
                if (n == 0) {
                    if (inf.needsInput() || inf.needsDictionary()) break
                }
                if (!out.write(buf, 0, n)) return true
            }
            return if (out.buf.size() > 0 || inf.finished()) true else false
        } catch (_: Exception) {
            return null
        } finally {
            inf.end()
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
 * Decoding budget of the PDF code: port of LibretaCore's `PDFBudget` (same constants, same rules). Streams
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

    /**
     * Worst-case decoded size of a page's content streams when its text may be read (`pageFits(…).first`), else null
     * (Swift `PDFBudget.textContentBytes`): the text extractor reads Form XObjects within what is left.
     */
    internal fun textContentBytes(doc: PdfDocument, page: PdfObj.Dict): Long? {
        val walk = ResourceWalk(doc)
        walk.contents(page)
        return if (walk.ok && walk.content <= MAX_CONTENT_BYTES) walk.content else null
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

        /**
         * What CoreGraphics takes for an encrypted file (probed 2026-12-09, conformance malformed-encrypt-*): `/Filter
         * /Standard`, integer `/V` 1, 2, 4 or 5, `/R` 2…6 and `/P`, string `/O` and `/U` of 32 bytes (48 from R 5), and
         * from R 5 a `/UE`. Anything else is read as an unencrypted file.
         */
        fun wellFormed(enc: PdfObj.Dict): Boolean {
            fun int(key: String): Int? = (enc[key] as? PdfObj.Num)?.takeIf { !it.real && it.value.isFinite() }?.value?.toInt()
            if ((enc["Filter"] as? PdfObj.Name)?.name != "Standard") return false
            val v = int("V") ?: return false
            val r = int("R") ?: return false
            if (v !in setOf(1, 2, 4, 5) || r !in 2..6 || int("P") == null) return false
            val size = if (r >= 5) 48 else 32
            val o = (enc["O"] as? PdfObj.Str)?.bytes ?: return false
            val u = (enc["U"] as? PdfObj.Str)?.bytes ?: return false
            if (o.size != size || u.size != size) return false
            return r < 5 || enc["UE"] is PdfObj.Str
        }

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
                PdfObj.Stream(dict) { decryptBytes(o.raw, num, gen, streamMethod) }
            }
        }
        else -> o
    }
}
