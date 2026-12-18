package dev.mochila.sync

/**
 * Scalar rules shared by every sync message (RFC «Session protocol v1», WIRE.md). Checks run on the string's code
 * units, which for the accepted ASCII values equal the UTF-8 bytes. Must stay in step with WireValues.swift.
 */
object SyncWire {
    /** Counts are nonnegative integers up to 2^53−1, the largest integer every JSON implementation represents exactly. */
    const val MAX_COUNT = 9_007_199_254_740_991L
    const val MAX_TYPE_ID_LENGTH = 64
    const val MAX_APP_ID_LENGTH = 32
    const val MAX_FEATURE_LENGTH = 64
    const val MAX_MIME_LENGTH = 127

    fun isCount(value: Long) = value in 0..MAX_COUNT

    /** Lowercase hyphenated UUID text (8-4-4-4-12 hex digits). The version is not checked. */
    fun isUuid(s: String): Boolean {
        if (s.length != 36) return false
        for ((i, c) in s.withIndex()) {
            if (i == 8 || i == 13 || i == 18 || i == 23) {
                if (c != '-') return false
            } else if (!isLowerHex(c)) {
                return false
            }
        }
        return true
    }

    /** Lowercase hex SHA-256 digest (64 digits). */
    fun isSha256(s: String) = s.length == 64 && s.all(::isLowerHex)

    /** Versioned type ID `app.name.vN`: app `[a-z][a-z0-9]*`, name `[a-z][a-z0-9_]*`, N without leading zeros. */
    fun isTypeId(s: String): Boolean {
        if (s.isEmpty() || s.length > MAX_TYPE_ID_LENGTH) return false
        val parts = s.split('.')
        if (parts.size != 3) return false
        if (!isName(parts[0], allowUnderscore = false) || !isName(parts[1], allowUnderscore = true)) return false
        val version = parts[2]
        if (version.length < 2 || version[0] != 'v' || version[1] == '0') return false
        return version.drop(1).all(::isDigit)
    }

    /** HELLO `app`: `[a-z][a-z0-9]*`, at most 32 bytes. Whether it names this app is a negotiation question. */
    fun isAppId(s: String) = s.length <= MAX_APP_ID_LENGTH && isName(s, allowUnderscore = false)

    /** HELLO feature: `[a-z][a-z0-9._-]*`, at most 64 bytes. Unknown features are ignored, not rejected. */
    fun isFeature(s: String): Boolean {
        if (s.isEmpty() || s.length > MAX_FEATURE_LENGTH || !isLower(s[0])) return false
        return s.all { isLower(it) || isDigit(it) || it == '.' || it == '_' || it == '-' }
    }

    /**
     * Asset MIME type `type/subtype` without parameters, lowercase, at most 127 bytes. Each part starts with
     * `[a-z0-9]` and continues with `[a-z0-9!#$&^_.+-]` (RFC 6838 restricted names).
     */
    fun isMime(s: String): Boolean {
        if (s.length > MAX_MIME_LENGTH) return false
        val parts = s.split('/')
        return parts.size == 2 && parts.all { part ->
            part.isNotEmpty() && (isLower(part[0]) || isDigit(part[0])) &&
                part.all { isLower(it) || isDigit(it) || it in "!#$&^_.+-" }
        }
    }

    /** Wire ordering of strings: lexicographic by UTF-8 bytes. */
    fun precedes(a: String, b: String): Boolean {
        val x = a.toByteArray(Charsets.UTF_8)
        val y = b.toByteArray(Charsets.UTF_8)
        for (i in 0 until minOf(x.size, y.size)) {
            val d = (x[i].toInt() and 0xFF) - (y[i].toInt() and 0xFF)
            if (d != 0) return d < 0
        }
        return x.size < y.size
    }

    private fun isName(s: String, allowUnderscore: Boolean): Boolean {
        if (s.isEmpty() || !isLower(s[0])) return false
        return s.all { isLower(it) || isDigit(it) || (allowUnderscore && it == '_') }
    }

    private fun isLower(c: Char) = c in 'a'..'z'
    private fun isDigit(c: Char) = c in '0'..'9'
    private fun isLowerHex(c: Char) = isDigit(c) || c in 'a'..'f'
}

/** A validated wire UUID (lowercase text). */
@JvmInline
value class WireUuid(val value: String) : Comparable<WireUuid> {
    init {
        require(SyncWire.isUuid(value)) { "not a lowercase UUID" }
    }

    override fun compareTo(other: WireUuid) = value.compareTo(other.value)
    override fun toString() = value

    companion object {
        fun parse(s: String): WireUuid? = if (SyncWire.isUuid(s)) WireUuid(s) else null
        fun of(uuid: java.util.UUID) = WireUuid(uuid.toString().lowercase())
        fun random() = of(java.util.UUID.randomUUID())
    }
}

/** A validated lowercase hex SHA-256 digest. */
@JvmInline
value class Sha256Hex(val value: String) : Comparable<Sha256Hex> {
    init {
        require(SyncWire.isSha256(value)) { "not a lowercase SHA-256 digest" }
    }

    override fun compareTo(other: Sha256Hex) = value.compareTo(other.value)
    override fun toString() = value

    companion object {
        fun parse(s: String): Sha256Hex? = if (SyncWire.isSha256(s)) Sha256Hex(s) else null
    }
}
