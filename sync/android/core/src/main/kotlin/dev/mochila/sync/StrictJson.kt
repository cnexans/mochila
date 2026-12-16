package dev.mochila.sync

/**
 * A JSON value as the sync wire carries it. Numbers are integers only (WIRE.md «Session and grants»): a fraction, an
 * exponent, `-0` or a value outside Long is a syntax error. Object members keep their received order.
 */
sealed interface SyncJson {
    data object Null : SyncJson
    data class Bool(val value: Boolean) : SyncJson
    data class Integer(val value: Long) : SyncJson
    data class Str(val value: String) : SyncJson
    data class Arr(val items: List<SyncJson>) : SyncJson
    data class Obj(val members: List<Pair<String, SyncJson>>) : SyncJson
}

/** Why a JSON body was rejected. [code] is the stable identifier shared with the Swift twin and the corpus. */
class StrictJsonException(val code: Code, val offset: kotlin.Int) : Exception("${code.id} at byte $offset") {
    enum class Code(val id: String) {
        INVALID_UTF8("invalid_utf8"),
        INVALID_JSON("invalid_json"),
        DUPLICATE_KEY("duplicate_key"),
    }
}

/**
 * Strict RFC 8259 reader for sync control messages. The whole input must be well-formed UTF-8 (no overlong forms,
 * encoded surrogates or code points above U+10FFFF), keys are unique per object (compared by code points, after
 * unescaping), `\u` escapes must form valid surrogate pairs, nesting is bounded and nothing but whitespace may follow
 * the value. Must stay in step with StrictJSON.swift.
 */
object StrictJson {
    const val MAX_DEPTH = 32

    fun parse(bytes: ByteArray): SyncJson {
        firstInvalidUtf8(bytes)?.let { throw StrictJsonException(StrictJsonException.Code.INVALID_UTF8, it) }
        val parser = Parser(bytes)
        parser.skipWhitespace()
        val value = parser.value(0)
        parser.skipWhitespace()
        if (parser.index != bytes.size) throw parser.fail()
        return value
    }

    /** Offset of the first byte that does not start or continue a well-formed UTF-8 sequence, or null. */
    fun firstInvalidUtf8(bytes: ByteArray): kotlin.Int? {
        var i = 0
        val n = bytes.size
        while (i < n) {
            val b0 = bytes[i].toInt() and 0xFF
            if (b0 < 0x80) {
                i++
                continue
            }
            var low = 0x80
            var high = 0xBF
            val length = when (b0) {
                in 0xC2..0xDF -> 2
                0xE0 -> { low = 0xA0; 3 }
                in 0xE1..0xEC, in 0xEE..0xEF -> 3
                0xED -> { high = 0x9F; 3 }
                0xF0 -> { low = 0x90; 4 }
                in 0xF1..0xF3 -> 4
                0xF4 -> { high = 0x8F; 4 }
                else -> return i
            }
            if (i + length > n) return i
            val b1 = bytes[i + 1].toInt() and 0xFF
            if (b1 < low || b1 > high) return i
            for (k in 2 until length) {
                if ((bytes[i + k].toInt() and 0xC0) != 0x80) return i
            }
            i += length
        }
        return null
    }

    private class Parser(val bytes: ByteArray) {
        var index = 0

        fun fail(
            code: StrictJsonException.Code = StrictJsonException.Code.INVALID_JSON,
            at: kotlin.Int = index,
        ) = StrictJsonException(code, at)

        private fun at(i: kotlin.Int): kotlin.Int = bytes[i].toInt() and 0xFF

        fun skipWhitespace() {
            while (index < bytes.size) {
                when (at(index)) {
                    0x20, 0x09, 0x0A, 0x0D -> index++
                    else -> return
                }
            }
        }

        fun value(depth: kotlin.Int): SyncJson {
            if (depth >= MAX_DEPTH) throw fail()
            if (index >= bytes.size) throw fail()
            return when (at(index)) {
                '{'.code -> obj(depth)
                '['.code -> arr(depth)
                '"'.code -> SyncJson.Str(string().toUtf8String())
                't'.code -> { literal("true"); SyncJson.Bool(true) }
                'f'.code -> { literal("false"); SyncJson.Bool(false) }
                'n'.code -> { literal("null"); SyncJson.Null }
                '-'.code, in '0'.code..'9'.code -> SyncJson.Integer(integer())
                else -> throw fail()
            }
        }

        private fun literal(word: String) {
            for (c in word) {
                if (index >= bytes.size || at(index) != c.code) throw fail()
                index++
            }
        }

        private fun obj(depth: kotlin.Int): SyncJson {
            index++
            val members = ArrayList<Pair<String, SyncJson>>()
            val seen = HashSet<Utf8Key>()
            skipWhitespace()
            if (index < bytes.size && at(index) == '}'.code) {
                index++
                return SyncJson.Obj(members)
            }
            while (true) {
                skipWhitespace()
                if (index >= bytes.size || at(index) != '"'.code) throw fail()
                val keyOffset = index
                val key = string()
                if (!seen.add(Utf8Key(key))) throw fail(StrictJsonException.Code.DUPLICATE_KEY, keyOffset)
                skipWhitespace()
                if (index >= bytes.size || at(index) != ':'.code) throw fail()
                index++
                skipWhitespace()
                val v = value(depth + 1)
                members.add(key.toUtf8String() to v)
                skipWhitespace()
                if (index >= bytes.size) throw fail()
                when (at(index)) {
                    ','.code -> index++
                    '}'.code -> {
                        index++
                        return SyncJson.Obj(members)
                    }
                    else -> throw fail()
                }
            }
        }

        private fun arr(depth: kotlin.Int): SyncJson {
            index++
            val items = ArrayList<SyncJson>()
            skipWhitespace()
            if (index < bytes.size && at(index) == ']'.code) {
                index++
                return SyncJson.Arr(items)
            }
            while (true) {
                skipWhitespace()
                items.add(value(depth + 1))
                skipWhitespace()
                if (index >= bytes.size) throw fail()
                when (at(index)) {
                    ','.code -> index++
                    ']'.code -> {
                        index++
                        return SyncJson.Arr(items)
                    }
                    else -> throw fail()
                }
            }
        }

        private fun isDigit(b: kotlin.Int) = b in '0'.code..'9'.code

        /** Integer literal: `-?(0|[1-9][0-9]*)` within Long, not `-0`, not followed by a fraction or exponent. */
        private fun integer(): Long {
            val start = index
            var negative = false
            if (at(index) == '-'.code) {
                negative = true
                index++
            }
            if (index >= bytes.size || !isDigit(at(index))) throw fail()
            val firstDigit = index
            if (at(index) == '0'.code) {
                index++
            } else {
                while (index < bytes.size && isDigit(at(index))) index++
            }
            if (index < bytes.size) {
                val next = at(index)
                if (next == '.'.code || next == 'e'.code || next == 'E'.code || isDigit(next)) throw fail()
            }
            // Accumulate negatively so Long.MIN_VALUE is representable.
            var value = 0L
            for (k in firstDigit until index) {
                val digit = at(k) - '0'.code
                if (value < Long.MIN_VALUE / 10) throw fail(at = start)
                val m = value * 10
                if (m < Long.MIN_VALUE + digit) throw fail(at = start)
                value = m - digit
            }
            if (negative) {
                if (value == 0L) throw fail(at = start)
                return value
            }
            if (value == Long.MIN_VALUE) throw fail(at = start)
            return -value
        }

        /** Decoded UTF-8 bytes of the string starting at [index] (which points at the opening quote). */
        private fun string(): ByteArray {
            index++
            val out = java.io.ByteArrayOutputStream()
            while (true) {
                if (index >= bytes.size) throw fail()
                val b = at(index)
                when {
                    b == '"'.code -> {
                        index++
                        return out.toByteArray()
                    }
                    b == '\\'.code -> {
                        index++
                        if (index >= bytes.size) throw fail()
                        val e = at(index)
                        index++
                        when (e) {
                            '"'.code -> out.write(0x22)
                            '\\'.code -> out.write(0x5C)
                            '/'.code -> out.write(0x2F)
                            'b'.code -> out.write(0x08)
                            'f'.code -> out.write(0x0C)
                            'n'.code -> out.write(0x0A)
                            'r'.code -> out.write(0x0D)
                            't'.code -> out.write(0x09)
                            'u'.code -> {
                                val escapeStart = index - 2
                                var scalar = hex4()
                                if (scalar in 0xD800..0xDBFF) {
                                    if (index + 1 >= bytes.size || at(index) != '\\'.code || at(index + 1) != 'u'.code) {
                                        throw fail(at = escapeStart)
                                    }
                                    index += 2
                                    val low = hex4()
                                    if (low !in 0xDC00..0xDFFF) throw fail(at = escapeStart)
                                    scalar = 0x10000 + ((scalar - 0xD800) shl 10) + (low - 0xDC00)
                                } else if (scalar in 0xDC00..0xDFFF) {
                                    throw fail(at = escapeStart)
                                }
                                appendUtf8(scalar, out)
                            }
                            else -> throw fail(at = index - 1)
                        }
                    }
                    b < 0x20 -> throw fail()
                    else -> {
                        out.write(b)
                        index++
                    }
                }
            }
        }

        private fun hex4(): kotlin.Int {
            if (index + 4 > bytes.size) throw fail()
            var v = 0
            repeat(4) {
                val c = at(index)
                val d = when (c) {
                    in '0'.code..'9'.code -> c - '0'.code
                    in 'a'.code..'f'.code -> c - 'a'.code + 10
                    in 'A'.code..'F'.code -> c - 'A'.code + 10
                    else -> throw fail()
                }
                v = (v shl 4) or d
                index++
            }
            return v
        }

        private fun appendUtf8(scalar: kotlin.Int, out: java.io.ByteArrayOutputStream) {
            when {
                scalar < 0x80 -> out.write(scalar)
                scalar < 0x800 -> {
                    out.write(0xC0 or (scalar shr 6))
                    out.write(0x80 or (scalar and 0x3F))
                }
                scalar < 0x10000 -> {
                    out.write(0xE0 or (scalar shr 12))
                    out.write(0x80 or ((scalar shr 6) and 0x3F))
                    out.write(0x80 or (scalar and 0x3F))
                }
                else -> {
                    out.write(0xF0 or (scalar shr 18))
                    out.write(0x80 or ((scalar shr 12) and 0x3F))
                    out.write(0x80 or ((scalar shr 6) and 0x3F))
                    out.write(0x80 or (scalar and 0x3F))
                }
            }
        }
    }

    /** Hashable wrapper so keys are compared byte-for-byte (code points), never by normalization. */
    private class Utf8Key(val bytes: ByteArray) {
        override fun equals(other: Any?) = other is Utf8Key && bytes.contentEquals(other.bytes)
        override fun hashCode() = bytes.contentHashCode()
    }

    private fun ByteArray.toUtf8String() = String(this, Charsets.UTF_8)
}

/**
 * Compact JSON writer: members in the given order, no whitespace, non-ASCII as raw UTF-8. Escapes only `"`, `\` and
 * C0 controls (`\b \f \n \r \t`, otherwise lowercase `\u00xx`). Must produce the same bytes as SyncJSONWriter (Swift).
 */
object SyncJsonWriter {
    private val HEX = "0123456789abcdef".toByteArray(Charsets.US_ASCII)

    fun encode(value: SyncJson): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        write(value, out)
        return out.toByteArray()
    }

    private fun ascii(s: String, out: java.io.ByteArrayOutputStream) = out.write(s.toByteArray(Charsets.US_ASCII))

    internal fun write(value: SyncJson, out: java.io.ByteArrayOutputStream) {
        when (value) {
            SyncJson.Null -> ascii("null", out)
            is SyncJson.Bool -> ascii(if (value.value) "true" else "false", out)
            is SyncJson.Integer -> ascii(value.value.toString(), out)
            is SyncJson.Str -> writeString(value.value, out)
            is SyncJson.Arr -> {
                out.write('['.code)
                value.items.forEachIndexed { k, item ->
                    if (k > 0) out.write(','.code)
                    write(item, out)
                }
                out.write(']'.code)
            }
            is SyncJson.Obj -> {
                out.write('{'.code)
                value.members.forEachIndexed { k, (key, v) ->
                    if (k > 0) out.write(','.code)
                    writeString(key, out)
                    out.write(':'.code)
                    write(v, out)
                }
                out.write('}'.code)
            }
        }
    }

    internal fun writeString(s: String, out: java.io.ByteArrayOutputStream) {
        val encoder = Charsets.UTF_8.newEncoder()
            .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
            .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
        // A lone UTF-16 surrogate cannot be written as UTF-8; refuse rather than substitute.
        val buffer = encoder.encode(java.nio.CharBuffer.wrap(s))
        val utf8 = ByteArray(buffer.remaining()).also { buffer.get(it) }
        out.write('"'.code)
        for (raw in utf8) {
            when (val b = raw.toInt() and 0xFF) {
                0x22 -> ascii("\\\"", out)
                0x5C -> ascii("\\\\", out)
                0x08 -> ascii("\\b", out)
                0x0C -> ascii("\\f", out)
                0x0A -> ascii("\\n", out)
                0x0D -> ascii("\\r", out)
                0x09 -> ascii("\\t", out)
                in 0x00 until 0x20 -> {
                    ascii("\\u00", out)
                    out.write(HEX[b shr 4].toInt())
                    out.write(HEX[b and 0x0F].toInt())
                }
                else -> out.write(b)
            }
        }
        out.write('"'.code)
    }
}
