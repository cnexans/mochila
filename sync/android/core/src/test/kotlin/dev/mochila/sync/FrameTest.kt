package dev.mochila.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/**
 * Records every request so tests can assert that the reader never asks for more than the frame limits allow and
 * never asks for a body whose header was rejected.
 */
class RecordingSource(private val bytes: ByteArray, private val chunk: Int = Int.MAX_VALUE) : SyncFrameByteSource {
    var position = 0
    val requests = ArrayList<Int>()

    override fun read(max: Int): ByteArray {
        requests.add(max)
        val n = minOf(max, chunk, bytes.size - position)
        return bytes.copyOfRange(position, position + n).also { position += n }
    }
}

class FrameTest {
    private val corpus = Corpus.json("frames.json")

    private fun segments(value: SyncJson?): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        for (segment in value!!.items!!) {
            val hex = segment["hex"]?.str
            if (hex != null) {
                out.write(hexBytes(hex))
            } else {
                val b = hexBytes(segment["repeat"]!!.str!!)[0]
                out.write(ByteArray(segment["count"]!!.long!!.toInt()) { b })
            }
        }
        return out.toByteArray()
    }

    private fun readAll(source: RecordingSource): List<SyncFrame> {
        val reader = SyncFrameReader(source)
        val frames = ArrayList<SyncFrame>()
        while (true) frames.add(reader.next() ?: return frames)
    }

    /** Length of the longest prefix made of complete valid frames. */
    private fun completePrefix(bytes: ByteArray): Int {
        val decoder = SyncFrameDecoder()
        var end = 0
        for (i in bytes.indices) {
            val frames = runCatching { decoder.feed(bytes, i, 1) }.getOrNull() ?: break
            if (frames.isNotEmpty()) end = i + 1
        }
        return end
    }

    private fun code(block: () -> Unit): String? = try {
        block()
        null
    } catch (e: SyncFrameException) {
        e.code.id
    }

    @Test
    fun limitsMatchCorpus() {
        val limits = corpus["limits"]!!
        assertEquals(SyncFrameLimits.LENGTH_BYTES.toLong(), limits["lengthBytes"]!!.long)
        assertEquals(SyncFrameLimits.MAX_JSON_BODY.toLong(), limits["maxJsonBody"]!!.long)
        assertEquals(SyncFrameLimits.MAX_BINARY_BODY.toLong(), limits["maxBinaryBody"]!!.long)
        assertEquals(SyncFrameLimits.MAX_LENGTH.toLong(), limits["maxLength"]!!.long)
    }

    /** Every valid vector decodes (whole, byte by byte and through the reader) and re-encodes byte-identically. */
    @Test
    fun validVectors() {
        val vectors = corpus["valid"]!!.items!!
        assertTrue(vectors.size >= 8)
        for (vector in vectors) {
            val name = vector["name"]!!.str!!
            val bytes = segments(vector["bytes"])
            val expected = vector["frames"]!!.items!!.map {
                SyncFrame(SyncFrameKind.fromCode(it["kind"]!!.long!!.toInt())!!, segments(it["body"]))
            }
            val whole = SyncFrameDecoder.decodeAll(bytes)
            assertEquals(name, expected, whole)
            val reencoded = java.io.ByteArrayOutputStream().apply { whole.forEach { write(it.encoded()) } }.toByteArray()
            assertArrayEquals(name, bytes, reencoded)

            val decoder = SyncFrameDecoder()
            val oneByOne = ArrayList<SyncFrame>()
            for (i in bytes.indices) oneByOne += decoder.feed(bytes, i, 1)
            decoder.finish()
            assertEquals(name, expected, oneByOne)

            for (chunk in listOf(Int.MAX_VALUE, 1, 3, 4096)) {
                val source = RecordingSource(bytes, chunk)
                assertEquals(name, expected, readAll(source))
                assertTrue(name, (source.requests.maxOrNull() ?: 0) <= SyncFrameLimits.MAX_BINARY_BODY)
            }
        }
    }

    /** Each invalid vector fails with its code; header failures happen before any body is requested. */
    @Test
    fun invalidVectors() {
        val vectors = corpus["invalid"]!!.items!!
        assertTrue(vectors.size >= 10)
        val headerErrors = setOf("zero_length", "oversize", "unknown_kind", "empty_body")
        for (vector in vectors) {
            val name = vector["name"]!!.str!!
            val expected = vector["error"]!!.str!!
            val bytes = segments(vector["bytes"])
            assertEquals(name, expected, code { SyncFrameDecoder.decodeAll(bytes) })

            val source = RecordingSource(bytes)
            assertEquals(name, expected, code { readAll(source) })
            assertTrue(name, (source.requests.maxOrNull() ?: 0) <= SyncFrameLimits.MAX_BINARY_BODY)
            if (expected in headerErrors) {
                // The failing frame cost at most its length field and kind byte: no body was requested.
                assertTrue(name, source.requests.last() <= SyncFrameLimits.LENGTH_BYTES)
                val preceding = SyncFrameDecoder.decodeAll(bytes.copyOf(completePrefix(bytes)))
                val consumed = preceding.sumOf { it.encoded().size }
                assertTrue(name, source.position - consumed <= SyncFrameLimits.LENGTH_BYTES + 1)
                assertTrue(name, source.requests.drop(preceding.size * 3).all { it <= SyncFrameLimits.LENGTH_BYTES })
            }

            // The decoder stays failed.
            val decoder = SyncFrameDecoder()
            runCatching { decoder.feed(bytes) }
            if (expected != "truncated") {
                assertEquals(name, expected, code { decoder.feed(hexBytes("0000000402616263")) })
            }
        }
    }

    @Test
    fun minimalHelloVector() {
        val vector = corpus["valid"]!!.items!!.first { it["name"]!!.str == "minimal HELLO advertising only page support" }
        val frames = SyncFrameDecoder.decodeAll(segments(vector["bytes"]))
        assertEquals(1, frames.size)
        assertEquals(SyncFrameKind.JSON, frames[0].kind)
        assertEquals(111, frames[0].bodySize)
    }

    /** Vectors marked `wire` are verbatim copies of WIRE.md «Byte vectors». */
    @Test
    fun wireVectorsAreVerbatim() {
        val wire = File(Corpus.root, "../../docs/2026/12-15-sincronizacion-local/WIRE.md").readText()
        val marked = (corpus["valid"]!!.items!! + corpus["invalid"]!!.items!!).filter { it["wire"]?.bool == true }
        assertEquals(4, marked.size)
        for (vector in marked) {
            assertTrue(vector["name"]!!.str!!, wire.contains("`${hexString(segments(vector["bytes"]))}`"))
        }
    }

    @Test
    fun encoderRejectsBodiesTheDecoderWouldReject() {
        assertEquals("empty_body", code { SyncFrame(SyncFrameKind.JSON, ByteArray(0)) })
        assertEquals("oversize", code { SyncFrame(SyncFrameKind.JSON, ByteArray(SyncFrameLimits.MAX_JSON_BODY + 1)) })
        assertEquals("oversize", code { SyncFrame(SyncFrameKind.BINARY, ByteArray(SyncFrameLimits.MAX_BINARY_BODY + 1)) })
        try {
            SyncFrame(SyncFrameKind.BINARY, ByteArray(SyncFrameLimits.MAX_BINARY_BODY))
        } catch (e: SyncFrameException) {
            fail("largest binary body rejected: $e")
        }
    }
}
