package dev.mochila.sync

/**
 * Session frames (RFC «Session protocol v1»): a four-byte unsigned big-endian length that counts the kind byte and
 * the body, the kind byte, then the body. Must stay in step with Frame.swift.
 */
enum class SyncFrameKind(val code: Int, val maxBody: Int) {
    /** UTF-8 JSON control message, 1–65536 bytes. */
    JSON(1, SyncFrameLimits.MAX_JSON_BODY),

    /** Raw bytes of the currently requested object, 1–262144 bytes. */
    BINARY(2, SyncFrameLimits.MAX_BINARY_BODY),
    ;

    companion object {
        fun fromCode(code: Int): SyncFrameKind? = entries.firstOrNull { it.code == code }
    }
}

object SyncFrameLimits {
    const val LENGTH_BYTES = 4
    const val MAX_JSON_BODY = 65_536
    const val MAX_BINARY_BODY = 262_144

    /** Largest value of the length field (the kind byte plus the largest body). */
    const val MAX_LENGTH = MAX_BINARY_BODY + 1
}

class SyncFrameException(val code: Code, detail: String = "") :
    Exception(if (detail.isEmpty()) code.id else "${code.id}: $detail") {
    enum class Code(val id: String) {
        ZERO_LENGTH("zero_length"),
        OVERSIZE("oversize"),
        UNKNOWN_KIND("unknown_kind"),
        EMPTY_BODY("empty_body"),
        TRUNCATED("truncated"),
    }
}

/** A frame. The constructor rejects bodies the receiver would reject: empty or above the kind's limit. */
class SyncFrame(val kind: SyncFrameKind, body: ByteArray) {
    private val bytes: ByteArray = body.copyOf()

    init {
        if (bytes.isEmpty()) throw SyncFrameException(SyncFrameException.Code.EMPTY_BODY)
        if (bytes.size > kind.maxBody) throw SyncFrameException(SyncFrameException.Code.OVERSIZE, "${bytes.size} body bytes")
    }

    val body: ByteArray get() = bytes.copyOf()
    val bodySize: Int get() = bytes.size

    fun encoded(): ByteArray {
        val length = bytes.size + 1
        val out = ByteArray(SyncFrameLimits.LENGTH_BYTES + length)
        out[0] = (length ushr 24).toByte()
        out[1] = (length ushr 16).toByte()
        out[2] = (length ushr 8).toByte()
        out[3] = length.toByte()
        out[4] = kind.code.toByte()
        bytes.copyInto(out, 5)
        return out
    }

    override fun equals(other: Any?) = other is SyncFrame && kind == other.kind && bytes.contentEquals(other.bytes)
    override fun hashCode() = 31 * kind.hashCode() + bytes.contentHashCode()
    override fun toString() = "SyncFrame($kind, ${bytes.size} bytes)"
}

/**
 * Incremental frame decoder. The header is validated as soon as it arrives, so a zero, oversize or unknown-kind length
 * is rejected before any body storage is allocated, and [needed] never exceeds the largest legal body. A failure is
 * final: later input keeps failing with the same error.
 */
class SyncFrameDecoder {
    private enum class State { LENGTH, KIND, BODY, FAILED }

    private var state = State.LENGTH
    private var header = 0
    private var headerCount = 0
    private var bodyLength = 0
    private var kind = SyncFrameKind.JSON
    private var body: ByteArray? = null
    private var bodyCount = 0
    private var failure: SyncFrameException? = null

    /** Bytes still required to complete the current field. A transport reads at most this many before feeding again. */
    val needed: Int
        get() = when (state) {
            State.LENGTH -> SyncFrameLimits.LENGTH_BYTES - headerCount
            State.KIND -> 1
            State.BODY -> bodyLength - bodyCount
            State.FAILED -> 0
        }

    /** True between frames, where the stream may end cleanly. */
    val isAtBoundary: Boolean get() = state == State.LENGTH && headerCount == 0

    /** Consumes [bytes] (from [offset], [length] bytes) and returns every frame they complete, in order. */
    fun feed(bytes: ByteArray, offset: Int = 0, length: Int = bytes.size - offset): List<SyncFrame> {
        val frames = ArrayList<SyncFrame>()
        var i = offset
        val end = offset + length
        while (i < end) {
            if (state == State.BODY) {
                // Bulk-copy body bytes; the header was validated, so the buffer is within the kind's limit.
                val take = minOf(needed, end - i)
                bytes.copyInto(body!!, bodyCount, i, i + take)
                bodyCount += take
                i += take
                if (bodyCount == bodyLength) {
                    frames.add(SyncFrame(kind, body!!))
                    body = null
                    bodyCount = 0
                    state = State.LENGTH
                }
                continue
            }
            push(bytes[i].toInt() and 0xFF)
            i++
        }
        return frames
    }

    /** Reports a stream that ended inside a frame. */
    fun finish() {
        failure?.let { throw it }
        if (!isAtBoundary) throw fail(SyncFrameException(SyncFrameException.Code.TRUNCATED, "stream ended inside a frame"))
    }

    private fun fail(e: SyncFrameException): SyncFrameException {
        state = State.FAILED
        failure = e
        body = null
        return e
    }

    private fun push(b: Int) {
        when (state) {
            State.FAILED -> throw failure!!
            State.LENGTH -> {
                header = (header shl 8) or b
                headerCount++
                if (headerCount < SyncFrameLimits.LENGTH_BYTES) return
                val length = header.toLong() and 0xFFFFFFFFL
                header = 0
                headerCount = 0
                if (length == 0L) throw fail(SyncFrameException(SyncFrameException.Code.ZERO_LENGTH))
                if (length > SyncFrameLimits.MAX_LENGTH) {
                    throw fail(SyncFrameException(SyncFrameException.Code.OVERSIZE, "length $length"))
                }
                bodyLength = (length - 1).toInt()
                state = State.KIND
            }
            State.KIND -> {
                val k = SyncFrameKind.fromCode(b)
                    ?: throw fail(SyncFrameException(SyncFrameException.Code.UNKNOWN_KIND, "kind $b"))
                if (bodyLength > k.maxBody) {
                    throw fail(SyncFrameException(SyncFrameException.Code.OVERSIZE, "kind $b length $bodyLength"))
                }
                if (bodyLength == 0) throw fail(SyncFrameException(SyncFrameException.Code.EMPTY_BODY, "kind $b"))
                kind = k
                body = ByteArray(bodyLength)
                bodyCount = 0
                state = State.BODY
            }
            State.BODY -> error("body bytes are copied in feed")
        }
    }

    companion object {
        /** Decodes a complete byte string into frames; trailing partial input is `truncated`. */
        fun decodeAll(bytes: ByteArray): List<SyncFrame> {
            val decoder = SyncFrameDecoder()
            val frames = decoder.feed(bytes)
            decoder.finish()
            return frames
        }
    }
}

/** A blocking byte source for [SyncFrameReader]. [read] returns 1..max bytes, or an empty array at end of stream. */
fun interface SyncFrameByteSource {
    fun read(max: Int): ByteArray
}

/**
 * Pull-based reader that never asks its source for more than the decoder needs, so no request exceeds the frame
 * limits and no body is requested before its header is validated.
 */
class SyncFrameReader(private val source: SyncFrameByteSource) {
    private val decoder = SyncFrameDecoder()

    /** The next frame, or null when the stream ends cleanly between frames. */
    fun next(): SyncFrame? {
        while (true) {
            val want = decoder.needed
            val chunk = source.read(want)
            if (chunk.isEmpty()) {
                decoder.finish()
                return null
            }
            check(chunk.size <= want) { "SyncFrameByteSource returned more than requested" }
            decoder.feed(chunk).firstOrNull()?.let { return it }
        }
    }
}
