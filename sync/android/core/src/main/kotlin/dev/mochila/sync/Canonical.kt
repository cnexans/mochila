package dev.mochila.sync

import java.io.ByteArrayOutputStream
import java.nio.charset.CharacterCodingException
import java.security.MessageDigest

/** Why a value has no canonical encoding. [path] names keys and indexes only, never values. */
class CanonicalJsonException(val code: Code, val path: String) : Exception("${code.id} at $path") {
    enum class Code(val id: String) {
        /** Two members of one object have identical keys. */
        DUPLICATE_KEY("duplicate_key"),

        /** A string holds a lone UTF-16 surrogate, which has no UTF-8 form. Swift strings cannot. */
        UNPAIRED_SURROGATE("unpaired_surrogate"),
    }
}

/**
 * Canonical JSON (WIRE.md «Canonical JSON»): object members sorted by the UTF-8 bytes of their keys, no whitespace,
 * integers only, the minimal escapes of [SyncJsonWriter], non-ASCII as raw UTF-8 and no Unicode normalization. Two
 * implementations that agree on the value produce the same bytes, so a digest of those bytes identifies the value.
 * Must stay in step with Canonical.swift.
 */
object CanonicalJson {
    fun encode(value: SyncJson): ByteArray {
        val out = ByteArrayOutputStream()
        write(value, "$", out)
        return out.toByteArray()
    }

    /** Strictly parses [bytes] and returns their canonical encoding. Throws [StrictJsonException] for invalid JSON. */
    fun canonicalize(bytes: ByteArray): ByteArray = encode(StrictJson.parse(bytes))

    /** True when [bytes] are valid JSON written exactly in canonical form. */
    fun isCanonical(bytes: ByteArray): Boolean {
        val canonical = try {
            canonicalize(bytes)
        } catch (_: StrictJsonException) {
            return false
        }
        return canonical.contentEquals(bytes)
    }

    private fun write(value: SyncJson, path: String, out: ByteArrayOutputStream) {
        when (value) {
            SyncJson.Null, is SyncJson.Bool, is SyncJson.Integer, is SyncJson.Str -> guarded(path) {
                SyncJsonWriter.write(value, out)
            }
            is SyncJson.Arr -> {
                out.write('['.code)
                value.items.forEachIndexed { k, item ->
                    if (k > 0) out.write(','.code)
                    write(item, "$path[$k]", out)
                }
                out.write(']'.code)
            }
            is SyncJson.Obj -> {
                // Sort by key bytes: UTF-16 order differs from UTF-8 order above U+D7FF.
                val keyed = value.members.map { utf8(it.first, path) to it }.sortedWith { a, b -> compareBytes(a.first, b.first) }
                out.write('{'.code)
                keyed.forEachIndexed { k, (key, member) ->
                    if (k > 0) {
                        if (keyed[k - 1].first.contentEquals(key)) {
                            throw CanonicalJsonException(CanonicalJsonException.Code.DUPLICATE_KEY, "$path[$k]")
                        }
                        out.write(','.code)
                    }
                    SyncJsonWriter.writeString(member.first, out)
                    out.write(':'.code)
                    write(member.second, "$path[$k]", out)
                }
                out.write('}'.code)
            }
        }
    }

    private fun utf8(s: String, path: String): ByteArray = guarded(path) {
        Charsets.UTF_8.newEncoder().encode(java.nio.CharBuffer.wrap(s)).let { b -> ByteArray(b.remaining()).also { b.get(it) } }
    }

    private inline fun <T> guarded(path: String, block: () -> T): T = try {
        block()
    } catch (_: CharacterCodingException) {
        throw CanonicalJsonException(CanonicalJsonException.Code.UNPAIRED_SURROGATE, path)
    }

    private fun compareBytes(x: ByteArray, y: ByteArray): Int {
        for (i in 0 until minOf(x.size, y.size)) {
            val d = (x[i].toInt() and 0xFF) - (y[i].toInt() and 0xFF)
            if (d != 0) return d
        }
        return x.size - y.size
    }
}

/** SHA-256 of exactly these bytes (WIRE.md: a digest covers the exact bytes, before any decoding). */
fun Sha256Hex.Companion.digest(bytes: ByteArray): Sha256Hex =
    Sha256Hex(MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 0xFF) })
