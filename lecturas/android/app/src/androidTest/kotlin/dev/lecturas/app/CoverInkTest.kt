package dev.lecturas.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lecturas.core.CoverRules
import dev.libreta.core.JsonValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.math.abs

/**
 * conformance/pdf/facts.json on the device (review round 3): AndroidImages.inkCoverage (PdfRenderer) measures what
 * Swift's CoverRules.inkCoverage pinned, within 0.05 (two rasterizers never agree to the pixel), and the cover
 * decision made with it is the pinned one.
 */
@RunWith(AndroidJUnit4::class)
class CoverInkTest {
    @Test
    fun inkMatchesPinnedFacts() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val doc = JsonValue.parse(inst.context.assets.open("pdf/facts.json").use { it.readBytes() })
        val cases = doc.objectValue!!["groups"]!!.arrayValue!!.flatMap { it.objectValue!!["cases"]!!.arrayValue!! }
        assertEquals(6, cases.size)
        val dir = File(inst.targetContext.cacheDir, "facts").apply { mkdirs() }
        for (c in cases) {
            val name = c.objectValue!!["in"]!!.stringValue!!
            val out = c.objectValue!!["out"]!!.objectValue!!
            val file = File(dir, name)
            inst.context.assets.open("pdf/$name").use { i -> file.outputStream().use { i.copyTo(it) } }
            val ink = AndroidImages.inkCoverage(file, 0)
            assertNotNull(name, ink)
            val pinned = out["ink"]!!.doubleValue!!
            assertTrue("$name: ink $ink, Swift $pinned", abs(ink!! - pinned) <= 0.05)
            val letters = out["letters"]!!.intValue!!
            val coverage = out["coverage"]!!.doubleValue!!
            val needsInk = CoverRules.needsInk(letters, coverage)
            assertEquals(name, out["cover"]!!.boolValue, CoverRules.looksLikeCover(letters, coverage, if (needsInk) ink else 0.0))
        }
    }
}
