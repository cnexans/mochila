package dev.lienzo.core

import java.io.BufferedInputStream
import java.io.InputStream
import java.io.InputStreamReader
import java.io.Reader
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction

/**
 * A dynamically typed JSON value (change snapshots, plans, archives), mirroring LienzoCore's `JSONValue`.
 *
 * Objects keep insertion order in memory; encoding always sorts keys (like `LienzoJSON.encoder`), so the
 * text written by Kotlin and Swift for the same value is stable and both decode each other's output.
 */
sealed class JsonValue {
    object Null : JsonValue()
    data class Bool(val value: Boolean) : JsonValue()
    data class Number(val value: Double) : JsonValue() {
        /**
         * For an integer literal (no fraction or exponent): whether it fits a signed 64-bit integer, which is what
         * Swift's `Int` decoding checks (`9223372036854775807` decodes, `9223372036854775808` does not, although
         * both are the same `Double`). Null for other numbers. Not part of equality.
         */
        var fitsInt64: Boolean? = null
            internal set
    }
    data class Str(val value: String) : JsonValue()
    data class Arr(val items: List<JsonValue>) : JsonValue()
    data class Obj(val fields: Map<String, JsonValue>) : JsonValue()

    operator fun get(key: String): JsonValue? = (this as? Obj)?.fields?.get(key)

    /** Strings as-is; numbers and bools stringified (integral numbers without fraction). */
    val stringValue: String?
        get() = when (this) {
            is Str -> value
            is Number -> if (value == Math.rint(value) && !value.isInfinite()) value.toLong().toString() else swiftDouble(value)
            is Bool -> if (value) "true" else "false"
            else -> null
        }

    val doubleValue: Double?
        get() = when (this) {
            is Number -> value
            is Str -> swiftParseDouble(value)
            else -> null
        }

    val boolValue: Boolean?
        get() = when (this) {
            is Bool -> value
            is Number -> value != 0.0
            is Str -> when (value.lowercase()) {
                "true", "1", "yes" -> true
                "false", "0", "no" -> false
                else -> null
            }
            else -> null
        }

    val arrayValue: List<JsonValue>? get() = (this as? Arr)?.items
    val objectValue: Map<String, JsonValue>? get() = (this as? Obj)?.fields
    val isNull: Boolean get() = this is Null

    /** Compact JSON with sorted keys. */
    override fun toString(): String = Json.encode(this)

    companion object {
        fun of(v: String?): JsonValue = if (v == null) Null else Str(v)
        fun of(v: Double?): JsonValue = if (v == null) Null else Number(v)
        fun of(v: Int?): JsonValue = if (v == null) Null else Number(v.toDouble())
        fun of(v: Boolean?): JsonValue = if (v == null) Null else Bool(v)
    }
}

/** Builds a JSON object, dropping null values (like Swift `Codable` omitting nil optionals). */
fun jsonObject(vararg pairs: Pair<String, Any?>): JsonValue.Obj {
    val m = LinkedHashMap<String, JsonValue>()
    for ((k, v) in pairs) {
        val j = toJsonValue(v) ?: continue
        m[k] = j
    }
    return JsonValue.Obj(m)
}

/** Converts Kotlin values (and [JsonEncodable]s) to JSON; null stays null. */
fun toJsonValue(v: Any?): JsonValue? = when (v) {
    null -> null
    is JsonValue -> v
    is JsonEncodable -> v.toJson()
    is String -> JsonValue.Str(v)
    is Boolean -> JsonValue.Bool(v)
    is Int -> JsonValue.Number(v.toDouble())
    is Long -> JsonValue.Number(v.toDouble())
    is Double -> JsonValue.Number(v)
    is Float -> JsonValue.Number(v.toDouble())
    is RawEnum -> JsonValue.Str(v.raw)
    is Map<*, *> -> JsonValue.Obj(LinkedHashMap<String, JsonValue>().also { m ->
        for ((k, value) in v) m[k.toString()] = toJsonValue(value) ?: JsonValue.Null
    })
    is Iterable<*> -> JsonValue.Arr(v.map { toJsonValue(it) ?: JsonValue.Null })
    else -> throw IllegalArgumentException("not JSON encodable: ${v::class}")
}

/** Types with a JSON form identical to the Swift `Codable` encoding of the same LienzoCore type. */
interface JsonEncodable {
    fun toJson(): JsonValue
}

/** Enums whose JSON form is a raw string. */
interface RawEnum {
    val raw: String
}

object Json {
    /** Parses JSON text; throws [LienzoException] (`invalid`) on malformed input. */
    fun parse(text: String): JsonValue = JsonParser(StringJsonSource(text)).parseDocument()

    /**
     * Parses a JSON document given as bytes, decoded like Foundation's `JSONDecoder` does ([JsonText]): UTF-8,
     * UTF-16 or UTF-32 detected from a byte order mark or the null bytes of the first characters, and invalid
     * byte sequences rejected (`invalid`) instead of being replaced by U+FFFD.
     */
    fun parse(bytes: ByteArray): JsonValue = JsonParser(StringJsonSource(JsonText.decode(bytes))).parseDocument(skipBom = false)

    /** Compact (pretty = false) or 2-space indented JSON, keys sorted, slashes not escaped. */
    fun encode(value: JsonValue, pretty: Boolean = false): String {
        val sb = StringBuilder()
        write(value, sb, pretty, 0)
        return sb.toString()
    }

    private fun write(v: JsonValue, sb: StringBuilder, pretty: Boolean, indent: Int) {
        when (v) {
            is JsonValue.Null -> sb.append("null")
            is JsonValue.Bool -> sb.append(if (v.value) "true" else "false")
            is JsonValue.Number -> sb.append(formatNumber(v.value))
            is JsonValue.Str -> writeString(v.value, sb)
            is JsonValue.Arr -> {
                if (v.items.isEmpty()) { sb.append("[]"); return }
                sb.append('[')
                v.items.forEachIndexed { i, item ->
                    if (i > 0) sb.append(',')
                    if (pretty) newline(sb, indent + 1)
                    write(item, sb, pretty, indent + 1)
                }
                if (pretty) newline(sb, indent)
                sb.append(']')
            }
            is JsonValue.Obj -> {
                if (v.fields.isEmpty()) { sb.append("{}"); return }
                sb.append('{')
                v.fields.keys.sorted().forEachIndexed { i, k ->
                    if (i > 0) sb.append(',')
                    if (pretty) newline(sb, indent + 1)
                    writeString(k, sb)
                    sb.append(if (pretty) " : " else ":")
                    write(v.fields.getValue(k), sb, pretty, indent + 1)
                }
                if (pretty) newline(sb, indent)
                sb.append('}')
            }
        }
    }

    private fun newline(sb: StringBuilder, indent: Int) {
        sb.append('\n')
        repeat(indent) { sb.append("  ") }
    }

    /** Integral values within ±9e15 are written without a fraction (as `JSONValue` does). */
    fun formatNumber(d: Double): String {
        require(!d.isNaN() && !d.isInfinite()) { "JSON cannot encode $d" }
        if (d == Math.rint(d) && Math.abs(d) < 9.0e15) return d.toLong().toString()
        return d.toString()
    }

    private fun writeString(s: String, sb: StringBuilder) {
        sb.append('"')
        for (c in s) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                else -> if (c < ' ') sb.append(String.format("\\u%04x", c.code)) else sb.append(c)
            }
        }
        sb.append('"')
    }

    /** Deepest nesting of arrays/objects accepted, as Foundation's JSON parser (deeper input is `invalid`). */
    const val maxDepth = 512
}

/**
 * Text encoding of JSON bytes, detected like Foundation's `JSONDecoder` (so a `.lienzo` saved by a Windows editor
 * as "Unicode" decodes on both platforms): a byte order mark selects UTF-8 (`EF BB BF`), UTF-32BE (`00 00 FE FF`),
 * UTF-16LE (`FF FE`, which also catches a UTF-32LE mark: its text then fails to parse, as on Swift) or UTF-16BE
 * (`FE FF`); without one, the null bytes of the first four bytes pick UTF-32BE (`00 00 00 x`), UTF-32LE
 * (`x 00 00 00`), UTF-16BE (`00 x 00 y`) or UTF-16LE (`x 00 y 00`); anything else is UTF-8. Decoding is strict
 * (malformed sequences and unpaired surrogates are `invalid`), except that an incomplete last UTF-16/32 code unit
 * is ignored, as Foundation does.
 */
internal object JsonText {
    class Encoding(val charset: Charset, val bomLength: Int, val unitSize: Int)

    private fun charset(name: String): Charset = Charset.forName(name)

    fun detect(b: ByteArray, count: Int = b.size): Encoding {
        fun at(i: Int) = b[i].toInt() and 0xFF
        if (count >= 3 && at(0) == 0xEF && at(1) == 0xBB && at(2) == 0xBF) return Encoding(Charsets.UTF_8, 3, 1)
        if (count >= 4 && at(0) == 0 && at(1) == 0 && at(2) == 0xFE && at(3) == 0xFF) return Encoding(charset("UTF-32BE"), 4, 4)
        if (count >= 2 && at(0) == 0xFF && at(1) == 0xFE) return Encoding(Charsets.UTF_16LE, 2, 2)
        if (count >= 2 && at(0) == 0xFE && at(1) == 0xFF) return Encoding(Charsets.UTF_16BE, 2, 2)
        if (count >= 4) {
            val z = BooleanArray(4) { at(it) == 0 }
            return when {
                z[0] && z[1] && z[2] -> Encoding(charset("UTF-32BE"), 0, 4)
                z[1] && z[2] && z[3] -> Encoding(charset("UTF-32LE"), 0, 4)
                z[0] && z[2] -> Encoding(Charsets.UTF_16BE, 0, 2)
                z[1] && z[3] -> Encoding(Charsets.UTF_16LE, 0, 2)
                else -> Encoding(Charsets.UTF_8, 0, 1)
            }
        }
        if (count >= 2 && at(0) == 0) return Encoding(Charsets.UTF_16BE, 0, 2)
        if (count >= 2 && at(1) == 0) return Encoding(Charsets.UTF_16LE, 0, 2)
        return Encoding(Charsets.UTF_8, 0, 1)
    }

    private fun strictDecoder(cs: Charset) =
        cs.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT)

    /** Decodes a whole document (`invalid` on malformed text). */
    fun decode(bytes: ByteArray): String {
        val e = detect(bytes)
        var end = bytes.size
        end -= (end - e.bomLength) % e.unitSize
        return try {
            strictDecoder(e.charset).decode(ByteBuffer.wrap(bytes, e.bomLength, end - e.bomLength)).toString()
        } catch (x: CharacterCodingException) {
            throw LienzoException(LienzoErrorCode.INVALID, "malformed JSON: the text is not valid ${e.charset.name()}")
        }
    }

    /** A strict [Reader] over a streamed document (the stream is not closed by detection). */
    fun reader(input: InputStream): Reader {
        val buffered = BufferedInputStream(input, 64 * 1024)
        buffered.mark(4)
        val head = ByteArray(4)
        var n = 0
        while (n < 4) {
            val r = buffered.read(head, n, 4 - n)
            if (r < 0) break
            n += r
        }
        buffered.reset()
        val e = detect(head, n)
        var skipped = 0L
        while (skipped < e.bomLength) {
            val k = buffered.skip(e.bomLength - skipped)
            if (k <= 0) break
            skipped += k
        }
        val body: InputStream = if (e.unitSize > 1) WholeUnitsInputStream(buffered, e.unitSize) else buffered
        return InputStreamReader(body, strictDecoder(e.charset))
    }

    /** Passes bytes through in whole code units, dropping an incomplete last one (Foundation ignores it). */
    private class WholeUnitsInputStream(private val src: InputStream, private val unit: Int) : InputStream() {
        private val buf = ByteArray(64 * 1024)
        private var start = 0
        private var end = 0
        /** Bytes of an unfinished code unit kept at `buf[end until end + tail]`. */
        private var tail = 0
        private var eof = false

        private fun fill(): Boolean {
            System.arraycopy(buf, end, buf, 0, tail)
            start = 0
            end = 0
            var have = tail
            while (true) {
                if (eof) { tail = 0; return false }
                val r = src.read(buf, have, buf.size - have)
                if (r < 0) { eof = true; continue }
                have += r
                val complete = have - have % unit
                if (complete > 0) {
                    end = complete
                    tail = have - complete
                    return true
                }
            }
        }

        override fun read(): Int {
            if (start == end && !fill()) return -1
            return buf[start++].toInt() and 0xFF
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (start == end && !fill()) return -1
            val n = minOf(len, end - start)
            System.arraycopy(buf, start, b, off, n)
            start += n
            return n
        }
    }
}

/** Characters read by [JsonParser]: a whole string, or a [Reader] streamed through a buffer. */
internal abstract class JsonSource {
    /** Offset (UTF-16 units) of the next character. */
    abstract val offset: Long

    /** The next character without consuming it, or -1 at the end. */
    abstract fun peek(): Int

    /** Consumes and returns the next character, or -1 at the end. */
    abstract fun next(): Int
}

internal class StringJsonSource(private val s: String) : JsonSource() {
    private var i = 0
    override val offset: Long get() = i.toLong()
    override fun peek(): Int = if (i < s.length) s[i].code else -1
    override fun next(): Int = if (i < s.length) s[i++].code else -1
}

/** Streams a [Reader] (only `bufferSize` characters in memory at a time). */
internal class ReaderJsonSource(private val reader: Reader, bufferSize: Int = 64 * 1024) : JsonSource() {
    private val buf = CharArray(bufferSize)
    private var len = 0
    private var pos = 0
    private var base = 0L
    override val offset: Long get() = base + pos

    private fun fill(): Boolean {
        base += len
        pos = 0
        len = 0
        while (true) {
            val n = try {
                reader.read(buf)
            } catch (e: CharacterCodingException) {
                // A strict decoder (JsonText.reader) found bytes that are not text of the detected encoding.
                throw LienzoException(LienzoErrorCode.INVALID, "malformed JSON: invalid text encoding at offset ${base + pos}")
            }
            if (n < 0) return false
            if (n > 0) { len = n; return true }
        }
    }

    override fun peek(): Int = if (pos < len || fill()) buf[pos].code else -1
    override fun next(): Int = if (pos < len || fill()) buf[pos++].code else -1
}

/**
 * Recursive-descent JSON parser (RFC 8259, nesting limited to [Json.maxDepth]) over a [JsonSource]. Besides
 * whole documents ([parseDocument]) it reads values piece by piece, so a large document (a `.lienzo` archive
 * with embedded images) can be processed without holding it in memory ([LienzoArchiveReader]).
 */
internal class JsonParser(private val src: JsonSource) {
    private var depth = 0

    private companion object {
        /** Groups: 1 = integer and fraction digits, 2 = fraction, 3 = exponent. */
        val numberGrammar = Regex("-?((?:0|[1-9][0-9]*)(\\.[0-9]+)?)([eE][+-]?[0-9]+)?")
    }

    fun fail(msg: String): Nothing =
        throw LienzoException(LienzoErrorCode.INVALID, "malformed JSON: $msg at offset ${src.offset}")

    /** `skipBom`: skip a leading U+FEFF (text input; byte input already dropped its mark in [JsonText]). */
    fun parseDocument(skipBom: Boolean = true): JsonValue {
        if (skipBom) skipByteOrderMark()
        skipWs()
        val v = parseValue()
        expectEnd()
        return v
    }

    /**
     * Skips a leading UTF-8 byte order mark (U+FEFF, written by Windows editors), which Foundation's
     * `JSONDecoder` accepts. Call it once, before the first token of a document.
     */
    fun skipByteOrderMark() {
        if (src.offset == 0L && src.peek() == 0xFEFF) src.next()
    }

    /** Only whitespace may follow. */
    fun expectEnd() {
        skipWs()
        if (src.peek() >= 0) fail("trailing characters")
    }

    fun skipWs() {
        while (true) {
            val c = src.peek()
            if (c == ' '.code || c == '\n'.code || c == '\r'.code || c == '\t'.code) src.next() else return
        }
    }

    /** The next non-whitespace character (not consumed), or -1 at the end. */
    fun peekToken(): Int {
        skipWs()
        return src.peek()
    }

    /** Enters an array/object: a recursive-descent parser must not overflow the stack on crafted input. */
    private fun enter() {
        if (++depth > Json.maxDepth) fail("too many nested arrays or dictionaries (more than ${Json.maxDepth})")
    }

    fun parseValue(): JsonValue {
        val c = src.peek()
        if (c < 0) fail("unexpected end")
        return when (c.toChar()) {
            '{' -> parseObject()
            '[' -> parseArray()
            '"' -> JsonValue.Str(parseString())
            't' -> literal("true", JsonValue.Bool(true))
            'f' -> literal("false", JsonValue.Bool(false))
            'n' -> literal("null", JsonValue.Null)
            else -> if (c == '-'.code || c in '0'.code..'9'.code) parseNumber() else fail("unexpected '${c.toChar()}'")
        }
    }

    private fun literal(word: String, v: JsonValue): JsonValue {
        for (ch in word) {
            if (src.peek() != ch.code) fail("expected $word")
            src.next()
        }
        return v
    }

    // Containers, streamed: `beginObject`, then `nextKey` until null (each key followed by one value),
    // or `beginArray`, then `hasNextElement` before each element.

    private var first = BooleanArray(16)

    private fun pushFirst() {
        if (depth >= first.size) first = first.copyOf(first.size * 2)
        first[depth] = true
    }

    /** Consumes `{` (the next token must be one). */
    fun beginObject() {
        if (peekToken() != '{'.code) fail("expected '{'")
        enter()
        src.next()
        pushFirst()
    }

    /** The next key of the current object (consuming the `:` after it), or null after its closing `}`. */
    fun nextKey(): String? {
        skipWs()
        if (first[depth]) {
            first[depth] = false
            if (src.peek() == '}'.code) { src.next(); depth--; return null }
        } else {
            when (src.peek()) {
                ','.code -> { src.next(); skipWs() }
                '}'.code -> { src.next(); depth--; return null }
                -1 -> fail("unterminated object")
                else -> fail("expected ',' or '}'")
            }
        }
        if (src.peek() != '"'.code) fail("expected key")
        val k = parseString()
        skipWs()
        if (src.peek() != ':'.code) fail("expected ':'")
        src.next()
        skipWs()
        return k
    }

    /** Consumes `[` (the next token must be one). */
    fun beginArray() {
        if (peekToken() != '['.code) fail("expected '['")
        enter()
        src.next()
        pushFirst()
    }

    /** True when another element follows in the current array (positioned at it); false after its closing `]`. */
    fun hasNextElement(): Boolean {
        skipWs()
        if (first[depth]) {
            first[depth] = false
            if (src.peek() == ']'.code) { src.next(); depth--; return false }
        } else {
            when (src.peek()) {
                ','.code -> { src.next(); skipWs() }
                ']'.code -> { src.next(); depth--; return false }
                -1 -> fail("unterminated array")
                else -> fail("expected ',' or ']'")
            }
        }
        return true
    }

    private fun parseObject(): JsonValue {
        val m = LinkedHashMap<String, JsonValue>()
        beginObject()
        while (true) {
            val k = nextKey() ?: return JsonValue.Obj(m)
            // A repeated key keeps its first value, as Foundation's JSONDecoder does.
            val v = parseValue()
            if (k !in m) m[k] = v
        }
    }

    private fun parseArray(): JsonValue {
        val a = ArrayList<JsonValue>()
        beginArray()
        while (hasNextElement()) a.add(parseValue())
        return JsonValue.Arr(a)
    }

    fun parseString(): String {
        if (src.peek() != '"'.code) fail("expected string")
        src.next()
        val sb = StringBuilder()
        while (true) {
            val c = src.next()
            when {
                c < 0 -> fail("unterminated string")
                c == '"'.code -> return sb.toString()
                c == '\\'.code -> escape { sb.append(it) }
                c < ' '.code -> fail("control character in string")
                else -> sb.append(c.toChar())
            }
        }
    }

    /**
     * Reads a string (the next token must be its opening quote) without building it: the unescaped characters
     * are handed to `sink` in chunks of at most `chunk` characters (`sink(buffer, count)`; the buffer is reused).
     */
    fun streamString(chunk: Int = 64 * 1024, sink: (CharArray, Int) -> Unit) {
        if (peekToken() != '"'.code) fail("expected string")
        src.next()
        val buf = CharArray(chunk)
        var n = 0
        fun put(ch: Char) {
            buf[n++] = ch
            if (n == chunk) { sink(buf, n); n = 0 }
        }
        while (true) {
            val c = src.next()
            when {
                c < 0 -> fail("unterminated string")
                c == '"'.code -> break
                c == '\\'.code -> escape(::put)
                c < ' '.code -> fail("control character in string")
                else -> put(c.toChar())
            }
        }
        if (n > 0) sink(buf, n)
    }

    /**
     * Reads the escape after a backslash and hands its character(s) to `out`. A `\\uD800`–`\\uDBFF` escape must be
     * followed by a `\\uDC00`–`\\uDFFF` one (a surrogate pair); an unpaired surrogate is `invalid`, as on Swift.
     */
    private inline fun escape(out: (Char) -> Unit) {
        val e = src.next()
        if (e < 0) fail("bad escape")
        when (e.toChar()) {
            '"' -> out('"'); '\\' -> out('\\'); '/' -> out('/')
            'b' -> out('\b'); 'f' -> out('\u000C'); 'n' -> out('\n')
            'r' -> out('\r'); 't' -> out('\t')
            'u' -> {
                val code = hex4()
                when {
                    Character.isHighSurrogate(code) -> {
                        if (src.next() != '\\'.code || src.next() != 'u'.code) fail("unpaired surrogate escape")
                        val low = hex4()
                        if (!Character.isLowSurrogate(low)) fail("unpaired surrogate escape")
                        out(code)
                        out(low)
                    }
                    Character.isLowSurrogate(code) -> fail("unpaired surrogate escape")
                    else -> out(code)
                }
            }
            else -> fail("bad escape '\\${e.toChar()}'")
        }
    }

    private fun hex4(): Char {
        var code = 0
        for (k in 0 until 4) {
            val h = src.peek()
            val d = if (h < 0) -1 else Character.digit(h, 16)
            if (d < 0) fail("bad unicode escape")
            src.next()
            code = code * 16 + d
        }
        return code.toChar()
    }

    private fun parseNumber(): JsonValue {
        val sb = StringBuilder()
        if (src.peek() == '-'.code) sb.append(src.next().toChar())
        while (true) {
            val c = src.peek()
            if (c in '0'.code..'9'.code || c == '.'.code || c == 'e'.code || c == 'E'.code || c == '+'.code || c == '-'.code) {
                sb.append(src.next().toChar())
            } else break
        }
        val text = sb.toString()
        // RFC 8259 grammar, as strict as Foundation: no leading zeros (`01`), no bare `.` (`1.`, `.5`), digits
        // after `e`; a value that overflows (`1e400`) or underflows to zero (`1e-400`) is rejected too.
        val m = numberGrammar.matchEntire(text) ?: fail("bad number '$text'")
        val d = text.toDoubleOrNull() ?: fail("bad number '$text'")
        if (d.isInfinite()) fail("number out of range '$text'")
        if (d == 0.0 && m.groupValues[1].any { it in '1'..'9' }) fail("number out of range '$text'")
        return JsonValue.Number(d).also {
            if (m.groupValues[2].isEmpty() && m.groupValues[3].isEmpty()) it.fitsInt64 = text.toLongOrNull() != null
        }
    }
}

// MARK: - Typed accessors used when decoding models

internal fun JsonValue.str(key: String): String? = this[key]?.let { if (it.isNull) null else it.stringValue }
internal fun JsonValue.dbl(key: String): Double? = this[key]?.let { if (it.isNull) null else it.doubleValue }
internal fun JsonValue.int(key: String): Int? = dbl(key)?.let { clampToInt(it) }
internal fun JsonValue.bool(key: String): Boolean? = this[key]?.let { if (it.isNull) null else it.boolValue }

/**
 * A string field decoded like Swift's `Codable` (`JSONDecoder`) decodes model fields: absent or null → null; any
 * other JSON type (a number, a bool) is `invalid` instead of being converted. Used by the entity decoders
 * (archives and change snapshots), so a `.lienzo` file decodes the same on both platforms.
 */
internal fun JsonValue.typedStr(key: String): String? {
    val v = this[key] ?: return null
    if (v.isNull) return null
    return (v as? JsonValue.Str)?.value ?: throw LienzoException(LienzoErrorCode.INVALID, "\"$key\" must be a string")
}

/** A boolean field decoded like Swift's `Codable` (see [typedStr]): `0`/`"true"` are `invalid`. */
internal fun JsonValue.typedBool(key: String): Boolean? {
    val v = this[key] ?: return null
    if (v.isNull) return null
    return (v as? JsonValue.Bool)?.value ?: throw LienzoException(LienzoErrorCode.INVALID, "\"$key\" must be a boolean")
}

/** A number field decoded like Swift's `Codable` (see [typedStr]): strings such as `"auto"` are `invalid`. */
internal fun JsonValue.typedDbl(key: String): Double? {
    val v = this[key] ?: return null
    if (v.isNull) return null
    return (v as? JsonValue.Number)?.value ?: throw LienzoException(LienzoErrorCode.INVALID, "\"$key\" must be a number")
}

internal fun JsonValue.requireTypedStr(key: String): String =
    typedStr(key) ?: throw LienzoException(LienzoErrorCode.INVALID, "missing \"$key\"")

internal fun JsonValue.requireTypedDbl(key: String): Double =
    typedDbl(key) ?: throw LienzoException(LienzoErrorCode.INVALID, "missing number \"$key\"")

internal fun JsonValue.requireStr(key: String): String =
    str(key) ?: throw LienzoException(LienzoErrorCode.INVALID, "missing \"$key\"")

/**
 * An integer field decoded like Swift's `Int` (`Codable`): a JSON number without a fractional part (`3`, `3.0`,
 * `3e2`); strings, fractions (`1.5`) and values outside the 64-bit range are `invalid`. Clamped to `Int`.
 */
internal fun JsonValue.strictInt(key: String): Int? {
    val v = this[key] ?: return null
    if (v.isNull) return null
    val number = v as? JsonValue.Number
        ?: throw LienzoException(LienzoErrorCode.INVALID, "\"$key\" must be an integer")
    val n = number.value
    // An integer literal decodes when it fits 64 bits (its Double may round up to 2^63); other forms (`3.0`, `9.2e18`)
    // must be integral and below 2^63 in magnitude.
    when (number.fitsInt64) {
        true -> return clampToInt(n)
        false -> throw LienzoException(LienzoErrorCode.INVALID, "\"$key\" must be an integer (got ${swiftDouble(n)})")
        null -> {}
    }
    if (n.isNaN() || n.isInfinite() || n != Math.rint(n) || Math.abs(n) >= 9.223372036854775807E18) {
        throw LienzoException(LienzoErrorCode.INVALID, "\"$key\" must be an integer (got ${swiftDouble(n)})")
    }
    return clampToInt(n)
}

internal fun JsonValue.requireInt(key: String): Int =
    strictInt(key) ?: throw LienzoException(LienzoErrorCode.INVALID, "missing integer \"$key\"")

internal fun JsonValue.requireDbl(key: String): Double =
    dbl(key) ?: throw LienzoException(LienzoErrorCode.INVALID, "missing number \"$key\"")

internal fun JsonValue.requireBool(key: String): Boolean =
    (this[key] as? JsonValue.Bool)?.value ?: throw LienzoException(LienzoErrorCode.INVALID, "missing bool \"$key\"")
