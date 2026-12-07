package dev.lienzo.core

import java.math.BigDecimal
import java.text.BreakIterator
import java.text.Normalizer
import java.util.Locale

// Text helpers reproducing the Swift/Foundation semantics LienzoCore relies on, so titles, snippets and
// messages are identical on both platforms:
// - Swift `String.count`/`prefix` count grapheme clusters (an emoji is one character);
// - `"\r\n"` is ONE Swift character, so LienzoCore normalizes line endings before splitting lines;
// - `CharacterSet.whitespaces` = Unicode Zs + tab + U+200B; `.whitespacesAndNewlines` adds U+000A–U+000D, U+0085, U+2028/2029;
// - `Double.description` ("20000000.0", "1e+20", "1e-05").

/** `CharacterSet.whitespaces`: Unicode Zs + tab + U+200B ZERO WIDTH SPACE (Foundation includes it). */
internal fun isSwiftWhitespace(c: Char): Boolean =
    c == '\t' || c == '\u200B' || Character.getType(c) == Character.SPACE_SEPARATOR.toInt()

internal fun isSwiftNewline(c: Char): Boolean = c in '\u000A'..'\u000D' || c == '\u0085' || c == ' ' || c == ' '

/** `trimmingCharacters(in: .whitespaces)` */
internal fun String.trimSwiftWhitespace(): String = trim { isSwiftWhitespace(it) }

/** `trimmingCharacters(in: .whitespacesAndNewlines)` */
internal fun String.trimSwiftWhitespaceAndNewlines(): String = trim { isSwiftWhitespace(it) || isSwiftNewline(it) }

/** Swift `Character.isWhitespace` (Unicode White_Space). */
internal fun isUnicodeWhitespace(c: Char): Boolean = c.isWhitespace() || c == '\u0085'

/** Number of grapheme clusters (Swift `String.count`). */
internal fun String.graphemeCount(): Int {
    if (all { it.code < 0x300 && it != '\r' }) return length
    return graphemeEnds(this, Int.MAX_VALUE).size
}

/** First `n` grapheme clusters (Swift `String.prefix(n)`). */
internal fun String.graphemePrefix(n: Int): String {
    if (n <= 0) return ""
    val ends = graphemeEnds(this, n)
    return if (ends.isEmpty()) "" else substring(0, ends.last())
}

/** The grapheme clusters of the string (Swift `Array(string)`). */
internal fun String.graphemes(): List<String> {
    if (all { it.code < 0x300 && it != '\r' && !it.isSurrogate() }) return map { it.toString() }
    var start = 0
    return graphemeEnds(this, Int.MAX_VALUE).map { end -> substring(start, end).also { start = end } }
}

/** Swift `Character.isLetter`: the first scalar is Alphabetic. */
internal fun isSwiftLetter(character: String): Boolean = character.isNotEmpty() && Character.isAlphabetic(character.codePointAt(0))

/**
 * End offsets of the first [limit] grapheme clusters of [s], as Swift (Unicode 15.1+) splits them. The JDK's
 * `BreakIterator` (and Android 14's ICU 72) implement Unicode 15.0 clusters, without rule GB9c, which keeps
 * Indic conjuncts together (क + ् + ष is ONE character in Swift): its boundaries are merged where GB9c applies.
 */
private fun graphemeEnds(s: String, limit: Int): List<Int> {
    val it = BreakIterator.getCharacterInstance()
    it.setText(s)
    val checkConjuncts = s.any { c -> c.code in 0x0900..0x0D7F }
    val ends = ArrayList<Int>()
    var next = it.next()
    while (next != BreakIterator.DONE) {
        if (checkConjuncts && next < s.length && joinsIndicConjunct(s, next)) {
            next = it.next()
            continue
        }
        ends.add(next)
        if (ends.size >= limit) break
        next = it.next()
    }
    return ends
}

/**
 * GB9c: `\p{InCB=Consonant} [\p{InCB=Extend}\p{InCB=Linker}]* \p{InCB=Linker} [\p{InCB=Extend}\p{InCB=Linker}]* ×
 * \p{InCB=Consonant}`: no break at [offset].
 */
private fun joinsIndicConjunct(s: String, offset: Int): Boolean {
    if (!isInCBConsonant(s.codePointAt(offset))) return false
    var i = offset
    var sawLinker = false
    while (i > 0) {
        val cp = s.codePointBefore(i)
        i -= Character.charCount(cp)
        when {
            isInCBLinker(cp) -> sawLinker = true
            isInCBExtend(cp) -> {}
            else -> return sawLinker && isInCBConsonant(cp)
        }
    }
    return false
}

/** `Indic_Conjunct_Break=Linker`: the viramas of Bengali, Devanagari, Gujarati, Malayalam, Oriya and Telugu. */
private fun isInCBLinker(cp: Int): Boolean =
    cp == 0x094D || cp == 0x09CD || cp == 0x0ACD || cp == 0x0B4D || cp == 0x0C4D || cp == 0x0D4D

/** `Indic_Conjunct_Break=Consonant` (DerivedCoreProperties.txt, Unicode 15.1). */
private fun isInCBConsonant(cp: Int): Boolean = when (cp) {
    in 0x0915..0x0939, in 0x0958..0x095F, in 0x0978..0x097F,
    in 0x0995..0x09A8, in 0x09AA..0x09B0, 0x09B2, in 0x09B6..0x09B9, in 0x09DC..0x09DD, 0x09DF, in 0x09F0..0x09F1,
    in 0x0A95..0x0AA8, in 0x0AAA..0x0AB0, in 0x0AB2..0x0AB3, in 0x0AB5..0x0AB9, 0x0AF9,
    in 0x0B15..0x0B28, in 0x0B2A..0x0B30, in 0x0B32..0x0B33, in 0x0B35..0x0B39, in 0x0B5C..0x0B5D, 0x0B5F, 0x0B71,
    in 0x0C15..0x0C28, in 0x0C2A..0x0C39, in 0x0C58..0x0C5A,
    in 0x0D15..0x0D3A -> true
    else -> false
}

/** `Indic_Conjunct_Break=Extend`: combining marks (nukta, signs) and ZWJ, other than the linkers. */
private fun isInCBExtend(cp: Int): Boolean {
    if (cp == 0x200D) return true
    if (isInCBLinker(cp)) return false
    val type = Character.getType(cp).toByte()
    return type == Character.NON_SPACING_MARK || type == Character.ENCLOSING_MARK
}

/**
 * [text] with Windows (`\r\n`) and old Mac (`\r`) line endings turned into `\n` (LienzoCore's
 * `MarkdownText.normalizeLineEndings`; every line-based helper normalizes first).
 */
internal fun normalizeLineEndings(text: String): String =
    if (text.indexOf('\r') < 0) text else text.replace("\r\n", "\n").replace('\r', '\n')

/** True when the text contains a line break (`\n` or `\r`): `MarkdownText.containsLineBreak`. */
internal fun containsLineBreak(text: CharSequence): Boolean = text.any { it == '\n' || it == '\r' }

/** `MarkdownText.lines`: the lines of the text after [normalizeLineEndings]. */
internal fun String.splitLines(omittingEmpty: Boolean): List<String> {
    val parts = normalizeLineEndings(this).split('\n')
    return if (omittingEmpty) parts.filter { it.isNotEmpty() } else parts
}

/**
 * Swift `String.lowercased()`: the full lowercase mapping of each code point on its own. Unlike Kotlin's
 * `lowercase()` there is no context: a final capital sigma becomes `σ`, never `ς`.
 */
internal fun swiftLowercase(s: String): String {
    if (s.all { it.code < 0x80 }) return s.lowercase(Locale.ROOT)
    val out = StringBuilder(s.length)
    var i = 0
    while (i < s.length) {
        val cp = s.codePointAt(i)
        val n = Character.charCount(cp)
        when {
            cp < 0x80 -> out.append(Character.toLowerCase(cp.toChar()))
            // Full mappings (İ → i̇) need the String API; a lone code point has no casing context.
            else -> out.append(s.substring(i, i + n).lowercase(Locale.ROOT))
        }
        i += n
    }
    return out.toString()
}

/**
 * Comparison key for titles: two strings have the same key when Swift's `a.lowercased() == b.lowercased()`
 * holds. Swift `==` compares strings by Unicode canonical equivalence (precomposed `ó` U+00F3 equals `o` +
 * U+0301), so the key is the canonical decomposition (NFD) of the Swift lowercase mapping.
 */
internal fun titleKey(s: String): String {
    val lower = swiftLowercase(s)
    if (lower.all { it.code < 0x80 }) return lower
    return Normalizer.normalize(lower, Normalizer.Form.NFD)
}

/** Swift `Double.description`. */
fun swiftDouble(d: Double): String {
    if (d.isNaN()) return "nan"
    if (d.isInfinite()) return if (d > 0) "inf" else "-inf"
    if (d == 0.0) return if (1.0 / d < 0) "-0.0" else "0.0"
    val sign = if (d < 0) "-" else ""
    // Shortest round-trip digits.
    val bd = BigDecimal(Math.abs(d).toString())
    var digits = bd.unscaledValue().toString()
    var pointPos = digits.length - bd.scale() // value = 0.<digits> * 10^pointPos
    val trimmed = digits.trimEnd('0')
    if (trimmed.isEmpty()) return "${sign}0.0"
    digits = trimmed
    val lead = digits.length - digits.trimStart('0').length
    digits = digits.trimStart('0')
    pointPos -= lead
    val exp10 = pointPos - 1
    if (exp10 < -4 || exp10 >= 16) {
        val mantissa = if (digits.length > 1) digits[0] + "." + digits.substring(1) else digits
        val e = Math.abs(exp10)
        val es = if (e < 10) "0$e" else e.toString()
        return "$sign${mantissa}e${if (exp10 < 0) "-" else "+"}$es"
    }
    return sign + when {
        pointPos <= 0 -> "0." + "0".repeat(-pointPos) + digits
        pointPos >= digits.length -> digits + "0".repeat(pointPos - digits.length) + ".0"
        else -> digits.substring(0, pointPos) + "." + digits.substring(pointPos)
    }
}

/** Swift `Double(String)`: decimal/hex floats, `inf`/`nan`; no surrounding whitespace allowed. */
internal fun swiftParseDouble(s: String): Double? {
    if (s.isEmpty() || s.first().isWhitespace() || s.last().isWhitespace()) return null
    when (s.lowercase()) {
        "inf", "+inf", "infinity", "+infinity" -> return Double.POSITIVE_INFINITY
        "-inf", "-infinity" -> return Double.NEGATIVE_INFINITY
        "nan", "+nan", "-nan" -> return Double.NaN
    }
    if (s.any { it.isLetter() && it != 'e' && it != 'E' }) return null
    return s.toDoubleOrNull()
}

/** `Int(clamping:)` for doubles as LienzoCore does it: NaN -> 0, out of range clamped. */
internal fun clampToInt(d: Double): Int = when {
    d.isNaN() -> 0
    d >= Int.MAX_VALUE.toDouble() -> Int.MAX_VALUE
    d <= Int.MIN_VALUE.toDouble() -> Int.MIN_VALUE
    else -> d.toInt()
}

/** Unicode alphanumerics as Foundation's `CharacterSet.alphanumerics` (L*, M*, N*). */
internal fun isFoundationAlphanumeric(cp: Int): Boolean = when (Character.getType(cp).toByte()) {
    Character.UPPERCASE_LETTER, Character.LOWERCASE_LETTER, Character.TITLECASE_LETTER, Character.MODIFIER_LETTER,
    Character.OTHER_LETTER, Character.NON_SPACING_MARK, Character.ENCLOSING_MARK, Character.COMBINING_SPACING_MARK,
    Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER -> true
    else -> false
}

/** Monotonic wall clock in unix seconds: strictly increasing within the process (1 µs steps on ties). */
object LienzoClock {
    private var last = 0.0

    @Synchronized
    fun now(): Double {
        val instant = java.time.Instant.now()
        var t = instant.epochSecond.toDouble() + instant.nano / 1e9
        if (t <= last) t = last + 1e-6
        last = t
        return t
    }
}

/**
 * Regex flags giving `\w`, `\s`, `\d` and `\b` the Unicode semantics of ICU (NSRegularExpression in the Swift
 * core): `UNICODE_CHARACTER_CLASS` on the JVM. Android's `java.util.regex` is ICU-based already; where it
 * rejects the flag this is 0. The on-device conformance run (:app ConformanceOnDeviceTest) checks both.
 */
internal val UNICODE_REGEX: Int = try {
    java.util.regex.Pattern.compile("\\w", java.util.regex.Pattern.UNICODE_CHARACTER_CLASS)
    java.util.regex.Pattern.UNICODE_CHARACTER_CLASS
} catch (e: IllegalArgumentException) {
    0
}
