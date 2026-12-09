package dev.libreta.core

import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicLong

/** Random ids: 16 characters of `abcdefghijkmnpqrstuvwxyz23456789` (no `l o 0 1`). Assets use their sha256. */
object IdGenerator {
    const val ALPHABET = "abcdefghijkmnpqrstuvwxyz23456789"
    const val LENGTH = 16
    private val random = SecureRandom()

    fun make(): String = make(random)

    fun make(rng: java.util.Random): String {
        val sb = StringBuilder(LENGTH)
        repeat(LENGTH) { sb.append(ALPHABET[rng.nextInt(ALPHABET.length)]) }
        return sb.toString()
    }

    /** True when `s` is a well-formed id. */
    fun isId(s: String): Boolean = s.length == LENGTH && s.all { ALPHABET.indexOf(it) >= 0 }

    /** True when `s` is a sha256 asset id (64 lowercase hex characters). */
    fun isAssetId(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }
}

/** Clock used by the store: milliseconds since the Unix epoch (UTC). */
fun interface LibretaClock {
    fun now(): Long

    companion object {
        val system = LibretaClock { System.currentTimeMillis() }

        /** Starts at `start` and advances `step` ms per reading. */
        fun stepping(start: Long, step: Long = 1): LibretaClock {
            val v = AtomicLong(start)
            return LibretaClock { v.getAndAdd(step) }
        }
    }
}

const val MILLISECONDS_PER_DAY: Long = 86_400_000

/** Versions reported by the core (LibretaCore `LibretaVersion`). */
object LibretaVersion {
    const val CURRENT = "0.1.0"
    val schema: Int get() = Schema.migrations.size
    const val EXCHANGE = 1
}

/**
 * Fractional indexing sort keys (base 62, `0-9A-Za-z`), the CC0 `fractional-indexing` algorithm (LibretaCore
 * `SortKey`). Keys compare as bytes. Pinned by `conformance/pure/sort_keys.json`.
 */
object SortKey {
    const val DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    private const val ZERO = '0'
    private val SMALLEST_INTEGER = "A" + "0".repeat(26)

    fun between(a: String?, b: String?): String {
        if (a != null) validate(a)
        if (b != null) validate(b)
        if (a != null && b != null && a >= b) invalid("Claves de orden no ordenadas: $a >= $b")
        if (a == null) {
            if (b == null) return "a0"
            val ib = integerPart(b)
            val fb = b.substring(ib.length)
            if (ib == SMALLEST_INTEGER) return ib + midpoint("", fb)
            if (ib < b) return ib
            return decrementInteger(ib) ?: invalid("No hay clave de orden menor que $b")
        }
        if (b == null) {
            val ia = integerPart(a)
            val fa = a.substring(ia.length)
            incrementInteger(ia)?.let { return it }
            return ia + midpoint(fa, null)
        }
        val ia = integerPart(a)
        val fa = a.substring(ia.length)
        val ib = integerPart(b)
        val fb = b.substring(ib.length)
        if (ia == ib) return ia + midpoint(fa, fb)
        val i = incrementInteger(ia) ?: invalid("No hay clave de orden mayor que $a")
        if (i < b) return i
        return ia + midpoint(fa, null)
    }

    /** `n` keys strictly between `a` and `b`, ascending. */
    fun between(a: String?, b: String?, count: Int): List<String> {
        val n = count
        if (n <= 0) return emptyList()
        if (n == 1) return listOf(between(a, b))
        if (b == null) {
            var c = between(a, b)
            val result = mutableListOf(c)
            repeat(n - 1) {
                c = between(c, b)
                result.add(c)
            }
            return result
        }
        if (a == null) {
            var c = between(a, b)
            val result = mutableListOf(c)
            repeat(n - 1) {
                c = between(a, c)
                result.add(c)
            }
            return result.reversed()
        }
        val mid = n / 2
        val c = between(a, b)
        return between(a, c, mid) + listOf(c) + between(c, b, n - mid - 1)
    }

    fun isValid(key: String): Boolean = try {
        validate(key); true
    } catch (e: LibretaException) {
        false
    }

    fun validate(key: String) {
        if (key.isEmpty() || !key.all { DIGITS.indexOf(it) >= 0 }) invalid("Clave de orden no válida: $key")
        if (key == SMALLEST_INTEGER) invalid("Clave de orden no válida: $key")
        val i = integerPart(key)
        val f = key.substring(i.length)
        if (f.lastOrNull() == ZERO) invalid("Clave de orden no válida: $key")
    }

    private fun integerLength(head: Char): Int = when (head) {
        in 'a'..'z' -> head - 'a' + 2
        in 'A'..'Z' -> 'Z' - head + 2
        else -> invalid("Clave de orden no válida: cabecera $head")
    }

    private fun integerPart(key: String): String {
        val len = integerLength(key[0])
        if (len > key.length) invalid("Clave de orden no válida: $key")
        return key.substring(0, len)
    }

    private fun midpoint(a: String, b: String?): String {
        if (b != null && a >= b) invalid("Claves de orden no ordenadas")
        if (a.lastOrNull() == ZERO || b?.lastOrNull() == ZERO) invalid("Clave de orden con cero final")
        if (b != null) {
            var n = 0
            while (n < b.length && (if (n < a.length) a[n] else ZERO) == b[n]) n++
            if (n > 0) return b.substring(0, n) + midpoint(a.substring(minOf(n, a.length)), b.substring(n))
        }
        val digitA = if (a.isEmpty()) 0 else DIGITS.indexOf(a[0])
        val digitB = if (b == null) DIGITS.length else if (b.isEmpty()) -1 else DIGITS.indexOf(b[0])
        if (digitB - digitA > 1) return DIGITS[(digitA + digitB + 1) / 2].toString()
        if (b != null && b.length > 1) return b.substring(0, 1)
        return DIGITS[digitA].toString() + midpoint(if (a.isEmpty()) "" else a.substring(1), null)
    }

    private fun incrementInteger(x: String): String? {
        val head = x[0]
        val digs = x.substring(1).toCharArray().toMutableList()
        var carry = true
        var i = digs.size - 1
        while (carry && i >= 0) {
            val d = DIGITS.indexOf(digs[i]) + 1
            if (d == DIGITS.length) digs[i] = ZERO else { digs[i] = DIGITS[d]; carry = false }
            i--
        }
        if (carry) {
            if (head == 'Z') return "a$ZERO"
            if (head == 'z') return null
            val h = head + 1
            if (h > 'a') digs.add(ZERO) else digs.removeAt(digs.size - 1)
            return h.toString() + digs.joinToString("")
        }
        return head.toString() + digs.joinToString("")
    }

    private fun decrementInteger(x: String): String? {
        val head = x[0]
        val digs = x.substring(1).toCharArray().toMutableList()
        var borrow = true
        var i = digs.size - 1
        while (borrow && i >= 0) {
            val d = DIGITS.indexOf(digs[i]) - 1
            if (d == -1) digs[i] = DIGITS.last() else { digs[i] = DIGITS[d]; borrow = false }
            i--
        }
        if (borrow) {
            if (head == 'a') return "Z" + DIGITS.last()
            if (head == 'A') return null
            val h = head - 1
            if (h < 'Z') digs.add(DIGITS.last()) else digs.removeAt(digs.size - 1)
            return h.toString() + digs.joinToString("")
        }
        return head.toString() + digs.joinToString("")
    }
}
