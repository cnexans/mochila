package dev.lienzo.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** "Guardar en Lienzo": what Chrome, YouTube and other apps share becomes the right card. */
class SharePayloadTest {
    @Test
    fun chromeSharesUrlAndPageTitle() {
        val p = SharePayload.from("https://example.com/articulo?x=1", "Un artículo", emptyList(), "text/plain")
        assertEquals(SharePayload.Link("https://example.com/articulo?x=1", "Un artículo", null), p)
    }

    @Test
    fun youTubeAppSharesShortUrlWithQuotedSubject() {
        val p = SharePayload.from("https://youtu.be/dQw4w9WgXcQ?si=abc", "Watch \"Never Gonna Give You Up\" on YouTube", emptyList(), "text/plain")
        p as SharePayload.Video
        assertEquals("dQw4w9WgXcQ", p.videoId)
        assertEquals("Never Gonna Give You Up", p.title)
        assertNull(p.note)
    }

    @Test
    fun youTubeWatchUrlInsideText() {
        val p = SharePayload.from("Mira esto: https://www.youtube.com/watch?v=dQw4w9WgXcQ.", null, emptyList(), "text/plain")
        p as SharePayload.Video
        assertEquals("dQw4w9WgXcQ", p.videoId)
        assertEquals("Mira esto", p.title)
    }

    @Test
    fun textWithoutUrlIsANote() {
        assertEquals(SharePayload.Text("Comprar pan"), SharePayload.from("Comprar pan", null, emptyList(), "text/plain"))
        assertEquals(SharePayload.Text("Asunto\n\nCuerpo"), SharePayload.from("Cuerpo", "Asunto", emptyList(), "text/plain"))
    }

    @Test
    fun linkWithLongTextKeepsTheTextAsANote() {
        val p = SharePayload.from("Lee esto\nes importante\nhttps://example.com/a", null, emptyList(), "text/plain")
        p as SharePayload.Link
        assertEquals("https://example.com/a", p.url)
        assertNull(p.title)
        assertEquals("Lee esto\nes importante", p.note)
    }

    @Test
    fun imagesWinOverText() {
        val p = SharePayload.from("pie de foto", null, listOf("content://x/1", "content://x/2"), "image/jpeg")
        assertEquals(SharePayload.Images(listOf("content://x/1", "content://x/2"), "pie de foto"), p)
    }

    @Test
    fun nothingToSave() {
        assertNull(SharePayload.from(null, null, emptyList(), "text/plain"))
        assertNull(SharePayload.from("   ", null, emptyList(), "text/plain"))
    }

    @Test
    fun firstUrlTrimsTrailingPunctuationButKeepsBalancedParentheses() {
        assertEquals("https://a.com/x", SharePayload.firstUrl("ver https://a.com/x)."))
        assertEquals("https://en.wikipedia.org/wiki/Lienzo_(arte)", SharePayload.firstUrl("(https://en.wikipedia.org/wiki/Lienzo_(arte))"))
        assertTrue(SharePayload.firstUrl("sin enlaces") == null)
    }
}
