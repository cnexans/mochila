package dev.libreta.app

import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.BufferedInputStream
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.nio.file.Files

/** Review round 2: documents are imported as streams or temporary files, never read whole into memory by the app. */
class DocumentsTest {
    @Test
    fun pdfIsToldByContent() {
        assertTrue(Documents.isPdf("%PDF-1.7\n%âãÏÓ".toByteArray(Charsets.ISO_8859_1)))
        // Junk before the header (as some generators write) is still a PDF, within the first KiB.
        assertTrue(Documents.isPdf(ByteArray(300) { ' '.code.toByte() } + "%PDF-1.4".toByteArray()))
        assertFalse(Documents.isPdf("{\"assets\":[],\"format\":\"libreta\"".toByteArray()))
        assertFalse(Documents.isPdf(ByteArray(0)))
    }

    @Test
    fun peekRewindsTheStream() {
        val data = ByteArray(5000) { (it % 251).toByte() }
        val input = BufferedInputStream(ByteArrayInputStream(data), 64)
        val head = Documents.peek(input)
        assertEquals(Documents.HEAD_BYTES, head.size)
        assertArrayEquals(data.copyOf(Documents.HEAD_BYTES), head)
        assertArrayEquals("the whole stream is still there", data, input.readBytes())
        // Shorter than a KiB: what there is.
        assertEquals(3, Documents.peek(BufferedInputStream(ByteArrayInputStream(byteArrayOf(1, 2, 3)))).size)
    }

    /** A stream of `size` bytes that never exists in memory (counts what was read). */
    private class Endless(private val size: Long) : InputStream() {
        var read = 0L
        override fun read(): Int = if (read >= size) -1 else { read++; 7 }
        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (read >= size) return -1
            val n = minOf(len.toLong(), size - read).toInt()
            java.util.Arrays.fill(b, off, off + n, 7)
            read += n
            return n
        }
    }

    @Test
    fun copyStreamsToAFileAndEnforcesTheLimit() {
        val dir = Files.createTempDirectory("documents").toFile()
        try {
            val ok = File(dir, "a.pdf")
            // 48 MiB through a 64 KiB buffer: the copy never holds the document.
            Documents.copy(Endless(48L shl 20), ok, 100L shl 20, "demasiado grande")
            assertEquals(48L shl 20, ok.length())

            val big = File(dir, "b.pdf")
            val source = Endless(10L shl 20)
            try {
                Documents.copy(source, big, 1L shl 20, "El PDF supera el máximo")
                fail("over the limit")
            } catch (e: LibretaException) {
                assertEquals(LibretaErrorCode.INVALID, e.code)
                assertEquals("El PDF supera el máximo", e.message)
            }
            assertFalse("nothing is left behind", big.exists())
            assertTrue("stops reading soon after the limit", source.read < (2L shl 20))
        } finally {
            dir.deleteRecursively()
        }
    }
}
