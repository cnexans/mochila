package dev.lienzo.app

import dev.lienzo.core.ItemKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** "Pegar" follows the Mac/iPad rules (`InsertPayload.classify`): pasted text never loses a line. */
class PasteContentTest {
    @Test
    fun textWithAUrlInsideIsOneNoteWithAllOfIt() {
        val notes = "Notas de la reunión\n- revisar https://ejemplo.com/doc\n- llamar a Ana"
        assertEquals(listOf(PasteEntry.Note(notes)), PasteContent.classify(notes))
        val sentence = "Leer esto: https://ejemplo.com/a antes del viernes"
        assertEquals(listOf(PasteEntry.Note(sentence)), PasteContent.classify(sentence))
    }

    @Test
    fun oneCardPerLineWhenEveryLineIsALink() {
        val pasted = PasteContent.classify("https://ejemplo.com/a\nhttps://ejemplo.com/b\n  https://ejemplo.com/c  ")
        assertEquals(listOf("a", "b", "c").map { PasteEntry.Link("https://ejemplo.com/$it") }, pasted)
    }

    @Test
    fun crlfBlankLinesAndBareDomains() {
        val pasted = PasteContent.classify("\r\nejemplo.com/a\r\n\r\nhttps://youtu.be/dQw4w9WgXcQ\r\n")
        assertEquals(listOf(PasteEntry.Link("https://ejemplo.com/a"), PasteEntry.Link("https://youtu.be/dQw4w9WgXcQ")), pasted)
        assertEquals(listOf(ItemKind.LINK, ItemKind.VIDEO), pasted.map { it.kind })
        assertEquals(listOf(PasteEntry.Note("Hola\nmundo")), PasteContent.classify("Hola\r\nmundo\r\n"))
    }

    @Test
    fun deepLinksBecomeReferences() {
        assertEquals(
            listOf(PasteEntry.Ref("b1", "i1"), PasteEntry.Ref("b2", null), PasteEntry.Link("https://ejemplo.com/x")),
            PasteContent.classify("lienzo://b/b1#i1\nlienzo://b/b2\nhttps://ejemplo.com/x"),
        )
        // A deep link inside prose is text.
        assertEquals(listOf(PasteEntry.Note("ver lienzo://b/b1")), PasteContent.classify("ver lienzo://b/b1"))
    }

    @Test
    fun aSingleWordOrBlankText() {
        assertEquals(listOf(PasteEntry.Note("hola")), PasteContent.classify("hola"))
        assertTrue(PasteContent.classify(" \n\t ").isEmpty())
    }

    @Test
    fun clipboardImagesUnlessThereIsRealText() {
        assertEquals(ClipboardContent.Images(listOf("content://x/1")), PasteContent.fromClipboard(listOf(""), listOf("content://x/1")))
        assertEquals(ClipboardContent.Text("pie"), PasteContent.fromClipboard(listOf("pie"), listOf("content://x/1")))
        assertEquals(ClipboardContent.Text("uno\ndos"), PasteContent.fromClipboard(listOf("uno", " ", "dos"), emptyList()))
        assertNull(PasteContent.fromClipboard(listOf("", "  "), emptyList()))
    }

    @Test
    fun batchIntents() {
        assertEquals("pegar 2 enlaces", PasteContent.intent(listOf(PasteEntry.Link("https://a.com"), PasteEntry.Link("https://b.com"))))
        assertEquals("pegar 2 referencias", PasteContent.intent(listOf(PasteEntry.Ref("a", null), PasteEntry.Ref("b", null))))
        assertEquals("pegar 2 tarjetas", PasteContent.intent(listOf(PasteEntry.Link("https://a.com"), PasteEntry.Ref("b", null))))
    }
}
