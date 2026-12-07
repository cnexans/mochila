package dev.lienzo.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Kotlin-only regressions of the stage 1 review (the shared behavior is pinned by the conformance corpus). */
class ReviewFixesTest {
    private fun invalid(body: () -> Unit): LienzoException {
        try {
            body()
        } catch (e: LienzoException) {
            assertEquals(LienzoErrorCode.INVALID, e.code)
            return e
        }
        fail("expected invalid")
        throw AssertionError()
    }

    @Test
    fun deeplyNestedJsonIsInvalidInsteadOfOverflowingTheStack() {
        val ok = "[".repeat(Json.maxDepth) + "]".repeat(Json.maxDepth)
        Json.parse(ok)
        val e = invalid { Json.parse("[".repeat(100_000) + "]".repeat(100_000)) }
        assertTrue(e.message, e.message.contains("too many nested"))
        invalid { Json.parse("{\"a\":".repeat(Json.maxDepth + 1) + "1" + "}".repeat(Json.maxDepth + 1)) }
    }

    @Test
    fun integerFieldsAreDecodedLikeSwiftInt() {
        fun field(json: String) = Json.parse("{\"n\": $json}").strictInt("n")
        assertEquals(3, field("3"))
        assertEquals(3, field("3.0"))
        assertEquals(300, field("3e2"))
        assertNull(field("null"))
        assertNull(Json.parse("{}").strictInt("n"))
        invalid { field("1.5") }
        invalid { field("\"3\"") }
        invalid { field("true") }
        invalid { field("1e19") }
        assertEquals(Int.MAX_VALUE, field("1e12"))
        invalid { Json.parse("{}").requireInt("version") }
    }

    @Test
    fun entitiesAreDecodedOnce() {
        assertEquals("'e' & 'f'", LinkMetadata.decodeEntities("&#39;e&#39; &amp; &apos;f&apos;"))
        assertEquals("&amp;", LinkMetadata.decodeEntities("&amp;amp;"))
        assertEquals("😀 – A", LinkMetadata.decodeEntities("&#x1F600; &#8211; &#X41;"))
    }

    @Test
    fun heicGridImageReportsThePrimaryItemSize() {
        val dir = System.getProperty("lienzo.conformance.dir") ?: error("lienzo.conformance.dir not set")
        val data = java.io.File(dir, "assets/grid.heic").readBytes()
        assertEquals("image/heic", AssetInspector.mimeType(data))
        assertEquals(1300 to 900, AssetInspector.imageSize(data))
    }
}
