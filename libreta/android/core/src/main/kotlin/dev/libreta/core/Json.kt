package dev.libreta.core

import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * A dynamically typed JSON value (LibretaCore `JSONValue`). Every JSON the core stores (`*_json` columns, the
 * operation log) or exchanges (`.libreta`, conformance) goes through this type, [JsonParser] and [CanonicalJson], so
 * both cores produce the same bytes.
 */
sealed class JsonValue {
    object Null : JsonValue() {
        override fun toString() = "null"
    }

    data class Bool(val value: Boolean) : JsonValue() {
        override fun toString() = CanonicalJson.string(this)
    }

    /** Numbers compare like Swift's `Double ==` (`-0 == 0`). */
    class Num(val value: Double) : JsonValue() {
        override fun equals(other: Any?): Boolean = other is Num && other.value == value
        override fun hashCode(): Int = if (value == 0.0) 0 else value.hashCode()
        override fun toString() = CanonicalJson.string(this)
    }

    data class Str(val value: String) : JsonValue() {
        override fun toString() = CanonicalJson.string(this)
    }

    data class Arr(val items: List<JsonValue>) : JsonValue() {
        override fun toString() = CanonicalJson.string(this)
    }

    data class Obj(val fields: Map<String, JsonValue>) : JsonValue() {
        override fun toString() = CanonicalJson.string(this)
    }

    operator fun get(key: String): JsonValue? = (this as? Obj)?.fields?.get(key)

    val stringValue: String? get() = (this as? Str)?.value
    val doubleValue: Double? get() = (this as? Num)?.value

    /** The number as a Long when it is integral and within ±2^53 (Swift `intValue`). */
    val longValue: Long?
        get() {
            val n = (this as? Num)?.value ?: return null
            if (Math.rint(n) != n || Math.abs(n) > 9_007_199_254_740_992.0) return null
            return n.toLong()
        }

    /** [longValue] when it fits an Int. */
    val intValue: Int? get() = longValue?.takeIf { it in Int.MIN_VALUE..Int.MAX_VALUE }?.toInt()

    val boolValue: Boolean? get() = (this as? Bool)?.value
    val arrayValue: List<JsonValue>? get() = (this as? Arr)?.items
    val objectValue: Map<String, JsonValue>? get() = (this as? Obj)?.fields
    val isNull: Boolean get() = this === Null

    companion object {
        fun parse(bytes: ByteArray): JsonValue = JsonParser.parse(bytes)
        fun parse(text: String): JsonValue = JsonParser.parse(text.toByteArray(Charsets.UTF_8))
        fun int(i: Int): JsonValue = Num(i.toDouble())
        fun long(i: Long): JsonValue = Num(i.toDouble())
        fun str(s: String?): JsonValue = if (s == null) Null else Str(s)
        fun num(d: Double?): JsonValue = if (d == null) Null else Num(d)
        fun long(i: Long?): JsonValue = if (i == null) Null else Num(i.toDouble())
        fun int(i: Int?): JsonValue = if (i == null) Null else Num(i.toDouble())
    }
}

/** `{…}` from pairs (insertion order kept in memory; canonical output sorts keys). */
fun jsonObj(vararg pairs: Pair<String, JsonValue>): JsonValue.Obj = JsonValue.Obj(linkedMapOf(*pairs))

fun jsonArr(items: List<JsonValue>): JsonValue.Arr = JsonValue.Arr(items)

val String.json: JsonValue get() = JsonValue.Str(this)
val Double.json: JsonValue get() = JsonValue.Num(this)
val Int.json: JsonValue get() = JsonValue.Num(this.toDouble())
val Long.json: JsonValue get() = JsonValue.Num(this.toDouble())
val Boolean.json: JsonValue get() = JsonValue.Bool(this)

/**
 * Strict RFC 8259 parser (LibretaCore `JSONParser`): UTF-8, no BOM, depth ≤ 512, no duplicate keys, no lone
 * surrogates, finite numbers, no trailing content. Errors: `JSON no válido: <qué> (byte N)`.
 */
object JsonParser {
    const val MAX_DEPTH = 512

    fun parse(bytes: ByteArray): JsonValue {
        val p = Parser(bytes)
        p.skipWhitespace()
        val v = p.value(0)
        p.skipWhitespace()
        if (p.pos != bytes.size) throw p.fail("contenido sobrante")
        return v
    }

    private class Parser(val bytes: ByteArray) {
        var pos = 0

        fun fail(what: String) = LibretaException(LibretaErrorCode.INVALID, "JSON no válido: $what (byte $pos)")

        fun at(i: Int): Int = bytes[i].toInt() and 0xFF

        fun skipWhitespace() {
            while (pos < bytes.size) {
                val b = at(pos)
                if (b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09) pos++ else break
            }
        }

        fun value(depth: Int): JsonValue {
            if (depth >= MAX_DEPTH) throw fail("anidamiento excesivo")
            if (pos >= bytes.size) throw fail("fin inesperado")
            return when (at(pos)) {
                '{'.code -> obj(depth)
                '['.code -> arr(depth)
                '"'.code -> JsonValue.Str(string())
                't'.code -> { literal("true"); JsonValue.Bool(true) }
                'f'.code -> { literal("false"); JsonValue.Bool(false) }
                'n'.code -> { literal("null"); JsonValue.Null }
                else -> JsonValue.Num(number())
            }
        }

        fun literal(word: String) {
            for (c in word) {
                if (pos >= bytes.size || at(pos) != c.code) throw fail("literal no válido")
                pos++
            }
        }

        fun obj(depth: Int): JsonValue {
            pos++
            val out = LinkedHashMap<String, JsonValue>()
            val keys = KeyIdentities()
            skipWhitespace()
            if (pos < bytes.size && at(pos) == '}'.code) { pos++; return JsonValue.Obj(out) }
            while (true) {
                skipWhitespace()
                if (pos >= bytes.size || at(pos) != '"'.code) throw fail("se esperaba una clave")
                val key = string()
                skipWhitespace()
                if (pos >= bytes.size || at(pos) != ':'.code) throw fail("se esperaba ':'")
                pos++
                skipWhitespace()
                val v = value(depth + 1)
                if (!keys.add(key)) throw fail("clave repetida \"$key\"")
                out[key] = v
                skipWhitespace()
                if (pos >= bytes.size) throw fail("fin inesperado")
                if (at(pos) == ','.code) { pos++; continue }
                if (at(pos) == '}'.code) { pos++; return JsonValue.Obj(out) }
                throw fail("se esperaba ',' o '}'")
            }
        }

        fun arr(depth: Int): JsonValue {
            pos++
            val out = ArrayList<JsonValue>()
            skipWhitespace()
            if (pos < bytes.size && at(pos) == ']'.code) { pos++; return JsonValue.Arr(out) }
            while (true) {
                skipWhitespace()
                out.add(value(depth + 1))
                skipWhitespace()
                if (pos >= bytes.size) throw fail("fin inesperado")
                if (at(pos) == ','.code) { pos++; continue }
                if (at(pos) == ']'.code) { pos++; return JsonValue.Arr(out) }
                throw fail("se esperaba ',' o ']'")
            }
        }

        fun hex4(): Int {
            if (pos + 4 > bytes.size) throw fail("escape \\u incompleto")
            var v = 0
            repeat(4) {
                val b = at(pos)
                val d = when (b) {
                    in 0x30..0x39 -> b - 0x30
                    in 0x41..0x46 -> b - 0x41 + 10
                    in 0x61..0x66 -> b - 0x61 + 10
                    else -> throw fail("escape \\u no válido")
                }
                v = v * 16 + d
                pos++
            }
            return v
        }

        fun string(): String {
            pos++
            val buf = java.io.ByteArrayOutputStream()
            var plainStart = pos
            while (true) {
                if (pos >= bytes.size) throw fail("texto sin cerrar")
                val b = at(pos)
                if (b == '"'.code) {
                    buf.write(bytes, plainStart, pos - plainStart)
                    pos++
                    break
                }
                if (b < 0x20) throw fail("carácter de control en un texto")
                if (b != '\\'.code) { pos++; continue }
                buf.write(bytes, plainStart, pos - plainStart)
                pos++
                if (pos >= bytes.size) throw fail("escape incompleto")
                val e = at(pos)
                pos++
                when (e) {
                    '"'.code -> buf.write(0x22)
                    '\\'.code -> buf.write(0x5C)
                    '/'.code -> buf.write(0x2F)
                    'b'.code -> buf.write(0x08)
                    'f'.code -> buf.write(0x0C)
                    'n'.code -> buf.write(0x0A)
                    'r'.code -> buf.write(0x0D)
                    't'.code -> buf.write(0x09)
                    'u'.code -> {
                        var scalar = hex4()
                        if (scalar in 0xD800..0xDBFF) {
                            if (!(pos + 2 <= bytes.size && at(pos) == '\\'.code && at(pos + 1) == 'u'.code)) {
                                throw fail("sustituto UTF-16 suelto")
                            }
                            pos += 2
                            val low = hex4()
                            if (low !in 0xDC00..0xDFFF) throw fail("sustituto UTF-16 suelto")
                            scalar = 0x10000 + ((scalar - 0xD800) shl 10) + (low - 0xDC00)
                        } else if (scalar in 0xDC00..0xDFFF) {
                            throw fail("sustituto UTF-16 suelto")
                        }
                        val s = String(Character.toChars(scalar))
                        buf.write(s.toByteArray(Charsets.UTF_8))
                    }
                    else -> throw fail("escape no válido")
                }
                plainStart = pos
            }
            return strictUtf8(buf.toByteArray()) ?: throw fail("UTF-8 no válido")
        }

        fun number(): Double {
            val start = pos
            if (pos < bytes.size && at(pos) == '-'.code) pos++
            if (pos >= bytes.size) throw fail("número no válido")
            if (at(pos) == '0'.code) {
                pos++
            } else if (at(pos) in 0x31..0x39) {
                while (pos < bytes.size && at(pos) in 0x30..0x39) pos++
            } else {
                throw fail("valor no válido")
            }
            if (pos < bytes.size && at(pos) == '.'.code) {
                pos++
                val digits = pos
                while (pos < bytes.size && at(pos) in 0x30..0x39) pos++
                if (pos <= digits) throw fail("número no válido")
            }
            if (pos < bytes.size && (at(pos) == 'e'.code || at(pos) == 'E'.code)) {
                pos++
                if (pos < bytes.size && (at(pos) == '+'.code || at(pos) == '-'.code)) pos++
                val digits = pos
                while (pos < bytes.size && at(pos) in 0x30..0x39) pos++
                if (pos <= digits) throw fail("número no válido")
            }
            val text = String(bytes, start, pos - start, Charsets.US_ASCII)
            val d = text.toDouble()
            if (!d.isFinite()) throw fail("número fuera de rango")
            return if (d == 0.0) 0.0 else d
        }
    }

    /**
     * Duplicate-key detection (LibretaCore `JSONParser`): keys that are canonically equivalent (equal after NFC, such
     * as «é» precomposed and «e» + U+0301, or U+212A KELVIN SIGN and «K») are the same key, as in Swift, whose
     * dictionaries cannot hold both.
     */
    internal class KeyIdentities {
        private val seen = HashSet<String>()

        /** False when an equivalent key was already added. */
        fun add(key: String): Boolean {
            val ascii = key.all { it.code < 0x80 }
            return seen.add(if (ascii) key else java.text.Normalizer.normalize(key, java.text.Normalizer.Form.NFC))
        }
    }

    /** Strict UTF-8 decoding that keeps every scalar, a leading U+FEFF included (null on malformed input). */
    fun strictUtf8(b: ByteArray): String? = try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(b)).toString()
    } catch (e: CharacterCodingException) {
        null
    }
}

/**
 * Canonical JSON writer (LibretaCore `CanonicalJSON`): compact; keys sorted by UTF-16 code units; strings escape only
 * `"`, `\` and U+0000–U+001F (`\b \f \n \r \t`, others `\u00xx`); numbers: `-0` → `0`, integral |v| < 1e21 as
 * integers, otherwise the shortest round-tripping digits laid out like ECMAScript `Number.prototype.toString`.
 */
object CanonicalJson {
    fun bytes(value: JsonValue): ByteArray = string(value).toByteArray(Charsets.UTF_8)

    fun string(value: JsonValue): String {
        val sb = StringBuilder(256)
        write(value, sb)
        return sb.toString()
    }

    private fun write(value: JsonValue, sb: StringBuilder) {
        when (value) {
            JsonValue.Null -> sb.append("null")
            is JsonValue.Bool -> sb.append(if (value.value) "true" else "false")
            is JsonValue.Num -> sb.append(number(value.value))
            is JsonValue.Str -> writeString(value.value, sb)
            is JsonValue.Arr -> {
                sb.append('[')
                value.items.forEachIndexed { i, v ->
                    if (i > 0) sb.append(',')
                    write(v, sb)
                }
                sb.append(']')
            }
            is JsonValue.Obj -> {
                sb.append('{')
                sortedKeys(value.fields).forEachIndexed { i, k ->
                    if (i > 0) sb.append(',')
                    writeString(k, sb)
                    sb.append(':')
                    write(value.fields.getValue(k), sb)
                }
                sb.append('}')
            }
        }
    }

    /** Keys in UTF-16 code unit order (Kotlin's `String.compareTo`). */
    fun sortedKeys(o: Map<String, JsonValue>): List<String> = o.keys.sorted()

    private const val HEX = "0123456789abcdef"

    fun writeString(s: String, sb: StringBuilder) {
        sb.append('"')
        for (c in s) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (c.code < 0x20) {
                    sb.append("\\u00").append(HEX[c.code shr 4]).append(HEX[c.code and 0xF])
                } else {
                    sb.append(c)
                }
            }
        }
        sb.append('"')
    }

    /** Canonical text of a number. */
    fun number(value: Double): String {
        if (!value.isFinite()) return "0"
        if (value == 0.0) return "0"
        if (Math.rint(value) == value && Math.abs(value) < 1e21 && Math.abs(value) < 9.2e18) return value.toLong().toString()
        return laidOut(value)
    }

    /** The ECMAScript layout of `digits(|value|)`. */
    fun laidOut(value: Double): String {
        val negative = value < 0
        val (ds, n) = digits(Math.abs(value))
        val k = ds.length
        val s = when {
            k <= n && n <= 21 -> ds + "0".repeat(n - k)
            0 < n && n <= 21 -> ds.substring(0, n) + "." + ds.substring(n)
            -6 < n && n <= 0 -> "0." + "0".repeat(-n) + ds
            else -> {
                val e = n - 1
                val sign = if (e < 0) "-" else "+"
                if (k == 1) ds + "e" + sign + Math.abs(e) else ds.substring(0, 1) + "." + ds.substring(1) + "e" + sign + Math.abs(e)
            }
        }
        return if (negative) "-$s" else s
    }

    private val shortestToString: Boolean = run {
        // JDK 19+ prints the shortest round-tripping digits (closest on ties); older runtimes (and Android's) may not.
        val v = System.getProperty("java.specification.version")?.substringBefore('.')?.toIntOrNull() ?: 0
        v >= 19 && System.getProperty("java.vm.name")?.contains("Dalvik") != true
    }

    /**
     * Shortest digits (no trailing zeros) and ECMAScript exponent n of `v` > 0: v ≈ 0.d1d2… × 10^n. Among the
     * shortest round-tripping decimals the closest to `v` is taken (the even one on an exact tie).
     */
    fun digits(v: Double): Pair<String, Int> {
        require(v > 0 && v.isFinite())
        if (shortestToString) {
            // JDK prints at least two digits: when one digit would do (5e-324 → "4.9E-324"), search below.
            val d = parseDigits(v.toString())
            if (d.first.length != 2) return d
        }
        val exact = BigDecimal(v)
        var best: BigDecimal? = null
        for (p in 1..17) {
            val mc = MathContext(p, RoundingMode.FLOOR)
            val lo = exact.round(mc)
            val hi = exact.round(MathContext(p, RoundingMode.CEILING))
            val loOk = lo.toDouble() == v
            val hiOk = hi.toDouble() == v
            if (!loOk && !hiOk) continue
            best = when {
                loOk && hiOk -> {
                    val dl = exact.subtract(lo).abs()
                    val dh = hi.subtract(exact).abs()
                    val c = dl.compareTo(dh)
                    if (c < 0) lo else if (c > 0) hi else exact.round(MathContext(p, RoundingMode.HALF_EVEN))
                }
                loOk -> lo
                else -> hi
            }
            break
        }
        val b = (best ?: exact.round(MathContext(17, RoundingMode.HALF_EVEN))).stripTrailingZeros()
        val unscaled = b.unscaledValue().toString()
        // b = unscaled × 10^-scale = 0.unscaled × 10^(len - scale)
        return unscaled to (unscaled.length - b.scale())
    }

    /** Digits of a JVM `Double.toString` text ("595.28", "1.0E-7", "1.2345E20"). */
    private fun parseDigits(text: String): Pair<String, Int> {
        val e = text.indexOfFirst { it == 'E' || it == 'e' }
        val mantissa = if (e >= 0) text.substring(0, e) else text
        val exp = if (e >= 0) text.substring(e + 1).toInt() else 0
        val sb = StringBuilder()
        var point = -1
        for (c in mantissa) if (c == '.') point = sb.length else sb.append(c)
        var n = (if (point >= 0) point else sb.length) + exp
        var start = 0
        while (sb.length - start > 1 && sb[start] == '0') { start++; n-- }
        var end = sb.length
        while (end - start > 1 && sb[end - 1] == '0') end--
        return sb.substring(start, end) to n
    }
}
