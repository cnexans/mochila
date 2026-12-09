package dev.lienzo.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.random.Random

/**
 * TIFF image cards: the Mac stores pasted TIFF (Preview, Keynote, Pages) and `.tif` files as they are, and Android
 * cannot decode them, so the card showed "Imagen no disponible". Every sample of `resources/tiff`
 * (app/scripts/make-tiff-samples.py) must decode to the PNG next to it; unsupported or damaged files fail with
 * [TiffFormatException], never anything else.
 */
class TiffTest {
    private val dir = File(javaClass.classLoader!!.getResource("tiff/rgb-none.tiff")!!.toURI()).parentFile

    private fun bytes(name: String) = File(dir, name).readBytes()

    private fun samples() = dir.listFiles { f -> f.name.endsWith(".tiff") && !f.name.startsWith("unsupported") }!!.sortedBy { it.name }

    private fun channel(p: Int, shift: Int) = (p ushr shift) and 0xFF

    /**
     * Same pixels as the reference (`<name>.rgba`, raw RGBA of the 37×23 sample): alpha within 1, color within a
     * small tolerance, ignored where transparent.
     */
    private fun assertPixels(name: String, raster: TiffRaster, sample: Int = 1) {
        val rgba = bytes(name.removeSuffix(".tiff") + ".rgba")
        val w = 37
        val h = 23
        assertEquals(name, w * h * 4, rgba.size)
        assertEquals("$name width", (w + sample - 1) / sample, raster.width)
        assertEquals("$name height", (h + sample - 1) / sample, raster.height)
        for (y in 0 until raster.height) for (x in 0 until raster.width) {
            val i = ((y * sample) * w + x * sample) * 4
            fun c(k: Int) = rgba[i + k].toInt() and 0xFF
            val want = (c(3) shl 24) or (c(0) shl 16) or (c(1) shl 8) or c(2)
            val got = raster.pixels[y * raster.width + x]
            val a = channel(want, 24)
            assertTrue("$name ($x,$y) alpha ${channel(got, 24)} != $a", abs(channel(got, 24) - a) <= 1)
            if (a == 0) continue
            // Associated alpha loses precision where alpha is low (un-premultiplying multiplies the error by 255/a).
            val tolerance = maxOf(2, 255 / a + 1)
            for (shift in intArrayOf(16, 8, 0)) {
                val d = abs(channel(got, shift) - channel(want, shift))
                assertTrue("$name ($x,$y) channel $shift: ${Integer.toHexString(got)} != ${Integer.toHexString(want)}", d <= tolerance)
            }
        }
    }

    @Test
    fun everySampleDecodesToItsReference() {
        val names = samples().map { it.name }
        // The variants the Mac and common tools write are all there.
        for (expected in listOf("macos-nsimage.tiff", "macos-lzw.tiff", "macos-premultiplied.tiff", "rgb-lzw-predictor-tiled.tiff", "rgb-planar-packbits.tiff", "cmyk.tiff", "palette4.tiff", "gray16.tiff", "bilevel.tiff")) {
            assertTrue(expected, expected in names)
        }
        for (name in names) {
            val data = ByteBuffer.wrap(bytes(name))
            assertTrue(name, Tiff.isTiff(bytes(name).copyOf(4)))
            val (w, h, orientation) = Tiff.size(data)
            assertEquals(name, 37 to 23, w to h)
            assertEquals(name, 1, orientation)
            assertPixels(name, Tiff.decode(data))
        }
    }

    @Test
    fun theConformanceTiffDecodes() {
        // conformance/assets/small.tiff: big endian, uncompressed RGB with an ICC profile and an EXIF IFD.
        // Unit tests run in the module directory (android/app).
        val f = File("../../conformance/assets/small.tiff")
        val raster = Tiff.decode(ByteBuffer.wrap(f.readBytes()))
        assertEquals(50 to 30, raster.width to raster.height)
        // A solid rgb(200, 40, 40).
        assertEquals(setOf(0xFFC82828.toInt()), raster.pixels.toSet())
    }

    @Test
    fun subsamplingKeepsEveryNthPixel() {
        for (name in listOf("rgb-none.tiff", "rgb-lzw-predictor-tiled.tiff", "rgb-planar-packbits.tiff", "palette4.tiff", "bilevel.tiff")) {
            for (s in intArrayOf(2, 4)) {
                val raster = Tiff.decode(ByteBuffer.wrap(bytes(name)), s)
                assertEquals(s, raster.sample)
                assertPixels(name, raster, s)
            }
        }
    }

    @Test
    fun sampleSizeCoversTheTargetAndBoundsMemory() {
        assertEquals(1, Tiff.sampleFor(400, 300, 0, 0))
        assertEquals(1, Tiff.sampleFor(400, 300, 300, 200))
        assertEquals(2, Tiff.sampleFor(4000, 3000, 1080, 1080))
        assertEquals(4, Tiff.sampleFor(4000, 3000, 900, 0))
        assertEquals(1, Tiff.sampleFor(4000, 3000, 5000, 5000))
        // No target: only the pixel budget subsamples.
        assertEquals(2, Tiff.sampleFor(8000, 6000, 0, 0))
        assertTrue(8000L / Tiff.sampleFor(8000, 8000, 0, 0) * (8000 / Tiff.sampleFor(8000, 8000, 0, 0)) <= Tiff.MAX_PIXELS)
    }

    @Test
    fun unsupportedVariantsFailCleanly() {
        assertFailsCleanly { Tiff.decode(ByteBuffer.wrap(bytes("unsupported-jpeg.tiff"))) }
        assertFailsCleanly { Tiff.decode(ByteBuffer.wrap("not a tiff at all".toByteArray())) }
        assertFailsCleanly { Tiff.decode(ByteBuffer.wrap(byteArrayOf(0x49, 0x49, 0x2B, 0x00, 8, 0, 0, 0))) } // BigTIFF
        assertFalse(Tiff.isTiff("<svg".toByteArray()))
        assertFalse(Tiff.isTiff(byteArrayOf(0x49, 0x49)))
    }

    /** Truncated or corrupted files (a damaged download, a partial copy) never crash the decoder. */
    @Test
    fun damagedFilesNeverThrowAnythingElse() {
        val random = Random(16)
        for (file in samples()) {
            val good = file.readBytes()
            for (cut in listOf(8, 20, good.size / 3, good.size / 2, good.size - 1)) {
                decodesOrFailsCleanly(good.copyOf(cut))
            }
            repeat(40) {
                val bad = good.copyOf()
                repeat(1 + random.nextInt(6)) { bad[random.nextInt(bad.size)] = random.nextInt(256).toByte() }
                decodesOrFailsCleanly(bad)
            }
        }
    }

    /** SVG cards are recognized by content (asset files have no extension), as the cores do, a bit more leniently. */
    @Test
    fun svgIsRecognizedByContent() {
        assertTrue(ImageDecoders.isSvg("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 2 1\"/>".toByteArray()))
        assertTrue(ImageDecoders.isSvg("\uFEFF\n  <?xml version=\"1.0\"?>\n<!-- ${"x".repeat(900)} -->\n<svg/>".toByteArray()))
        assertFalse(ImageDecoders.isSvg("Notas sobre <svg> en la web".toByteArray()))
        assertFalse(ImageDecoders.isSvg(bytes("rgb-none.tiff")))
        assertFalse(ImageDecoders.isSvg(ByteArray(0)))
    }

    private fun decodesOrFailsCleanly(data: ByteArray) {
        try {
            val buffer = ByteBuffer.wrap(data)
            val (w, h, _) = Tiff.size(buffer)
            Tiff.decode(buffer, Tiff.sampleFor(w, h, 64, 64))
        } catch (_: TiffFormatException) {
        }
    }

    private fun assertFailsCleanly(block: () -> Unit) {
        try {
            block()
            fail("expected TiffFormatException")
        } catch (_: TiffFormatException) {
        }
    }
}
