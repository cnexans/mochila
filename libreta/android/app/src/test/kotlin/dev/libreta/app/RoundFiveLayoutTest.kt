package dev.libreta.app

import dev.libreta.core.DisplayItem
import dev.libreta.core.DisplayLayer
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.Page
import dev.libreta.core.PageRenderer
import dev.libreta.core.PaperSpec
import dev.libreta.core.RenderOptions
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Review round 5 (JVM): the page's shared ink (outlines reused between versions), the Papelera's wording and numbers. */
class RoundFiveLayoutTest {
    private val page = Page("p", "n", "a0", PaperSpec.default, createdAt = 0, updatedAt = 0)

    private fun stroke(k: Int, tool: InkTool = InkTool.BALLPOINT): Element {
        val pts = (0 until 12).map { i -> StrokePoint(40.0 + k % 40 * 12 + i * 2, 60.0 + k / 40 * 14 + (i % 3), 0.5, 0.0, 0.0, i * 8.0) }
        val content = ElementContent.stroke(StrokeStyle.of(tool, if (tool == InkTool.HIGHLIGHTER) "#F4C84259" else "#1C1C1EFF", 2.0), pts)
        return Element("e$k", "p", "a$k", content, content.bounds(), 0, 0)
    }

    /**
     * Finding «Writing a few strokes on a 2000-stroke page crashes the app»: a new version of the page outlines only its
     * new strokes (the rest are reused, as the same objects), its display list equals the core's, erased strokes are let
     * go, and a superseded build stops.
     */
    @Test
    fun pageInkOutlinesOnlyWhatChanged() {
        val ink = PageInk("p")
        val first = (0 until 300).map { stroke(it, if (it % 10 == 0) InkTool.HIGHLIGHTER else InkTool.BALLPOINT) }
        val list1 = ink.displayList(page, first, emptySet())
        assertEquals(300L, ink.outlinesBuilt)
        // Same items as the core's own display list (paper included).
        val core = PageRenderer.displayList(page, first, RenderOptions())
        for (layer in DisplayLayer.values()) assertEquals(layer.name, core.layers[layer]?.size, list1.layers[layer]?.size)
        assertEquals(core.layers[DisplayLayer.CONTENT], list1.layers[DisplayLayer.CONTENT])

        // One more stroke: one more outline; the others are the same objects.
        val second = first + stroke(300)
        val list2 = ink.displayList(page, second, emptySet())
        assertEquals(301L, ink.outlinesBuilt)
        val p1 = (list1.layers[DisplayLayer.CONTENT]!![0] as DisplayItem.Fill).path
        val p2 = (list2.layers[DisplayLayer.CONTENT]!![0] as DisplayItem.Fill).path
        assertSame(p1, p2)
        assertSame(list1.layers[DisplayLayer.PAPER], list2.layers[DisplayLayer.PAPER])

        // Excluded (selected) strokes are skipped without dropping their outlines.
        val list3 = ink.displayList(page, second, setOf("e1", "e2"))
        assertEquals(301L, ink.outlinesBuilt)
        assertEquals(list2.layers[DisplayLayer.CONTENT]!!.size - 2, list3.layers[DisplayLayer.CONTENT]!!.size)
        assertTrue(ink.ready(second))

        // A changed stroke (same id, other content) is outlined again; an erased one is forgotten.
        val moved = stroke(5).let { e -> e.copy(content = stroke(77).content) }
        val third = second.filter { it.id != "e5" && it.id != "e9" } + moved
        assertFalse(ink.ready(third))
        ink.displayList(page, third, emptySet())
        assertEquals(302L, ink.outlinesBuilt)
        assertFalse("e9 forgotten", ink.ready(third + stroke(9)))

        // A build for a superseded version stops at once and keeps nothing half-made.
        val fresh = PageInk("p")
        var thrown = false
        try {
            fresh.displayList(page, first, emptySet()) { true }
        } catch (_: PageInk.Superseded) {
            thrown = true
        }
        assertTrue(thrown)
        assertEquals(0L, fresh.outlinesBuilt)
    }

    /** Finding «Folder accessibility label says «1 elementos»». */
    @Test
    fun folderCountsInSpanish() {
        assertEquals("Carpeta «Física», 1 elemento", Formatting.folderLabel("Física", 1))
        assertEquals("Carpeta «Física», 0 elementos", Formatting.folderLabel("Física", 0))
        assertEquals("Carpeta «Física», 3 elementos", Formatting.folderLabel("Física", 3))
    }

    /** Finding «Papelera rows are bare text»: when each item goes for good, and the page's former number. */
    @Test
    fun trashRowsSayWhenAndWhichPage() {
        val day = 86_400_000L
        val now = 100 * day + 5_000
        assertEquals("Se elimina en 30 días", Formatting.purge(now, now))
        assertEquals("Se elimina en 29 días", Formatting.purge(now - day, now))
        assertEquals("Se elimina mañana", Formatting.purge(now - 29 * day, now))
        assertEquals("Se elimina hoy", Formatting.purge(now - 30 * day, now))
        assertEquals("Se elimina hoy", Formatting.purge(now - 40 * day, now))
        assertNull(Formatting.purge(null, now))

        fun p(id: String, key: String) = page.copy(id = id, sortKey = key)
        val live = listOf(p("a", "a0"), p("c", "a2"), p("e", "a4"))
        val trashed = listOf(p("b", "a1"), p("d", "a3"))
        assertEquals(2, TrashPages.formerNumber(trashed[0], live, trashed))
        assertEquals(4, TrashPages.formerNumber(trashed[1], live, trashed))
        assertEquals(1, TrashPages.formerNumber(p("z", "A"), live, emptyList()))
    }

    /** Finding ««Eliminar» permanently deletes … with no confirmation»: the Apple apps' wording, word for word. */
    @Test
    fun permanentDeletionWording() {
        assertEquals("¿Eliminar «Noche» definitivamente?", TrashConfirmation.notebook("Noche").title)
        assertEquals("Se eliminará para siempre la libreta con todas sus páginas.", TrashConfirmation.notebook("Noche").message)
        assertEquals("Eliminar definitivamente", TrashConfirmation.notebook("Noche").button)
        assertEquals("¿Eliminar la carpeta «Física» definitivamente?", TrashConfirmation.folder("Física").title)
        assertEquals("Se eliminará para siempre esta página de «Física II».", TrashConfirmation.page("Física II").message)
        assertEquals("Se eliminará para siempre todo lo que hay en la Papelera (1 elemento).", TrashConfirmation.emptyTrash(1).message)
        assertEquals("Se eliminará para siempre todo lo que hay en la Papelera (4 elementos).", TrashConfirmation.emptyTrash(4).message)
    }
}
