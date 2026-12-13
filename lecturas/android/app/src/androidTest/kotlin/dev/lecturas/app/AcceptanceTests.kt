package dev.lecturas.app

import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lecturas.core.BookEdit
import dev.lecturas.core.edit
import dev.lecturas.core.requireBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Acceptance criteria of docs/SPEC.md with an Android UI test of their own (review round 2: CA2, CA6, CA21, CA23). */
@RunWith(AndroidJUnit4::class)
class AcceptanceTest : LecturasTestBase() {

    /** CA2 (`FilterTest`): tapping a category chip shows exactly that category's books; «Todos» brings them all back. */
    @Test
    fun chipsFilterTheShownBooks() {
        val pdf = importBook("reader/files/esquema.pdf", waitForText = false)
        val epub = importBook("reader/files/muestra2.epub", waitForText = false)
        lib.edit(epub.id, BookEdit(category = "novelas"))
        launch()
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        waitUntil("two books") { hasText("de 2") }
        compose.onAllNodesWithText("Novelas 1")[0].performClick()
        waitUntil("only the novel") { hasText("1 de 1") }
        assertTrue("the novel is shown", hasText(lib.requireBook(epub.id).title))
        assertTrue("the PDF is not", !hasText(lib.requireBook(pdf.id).title))
        compose.onAllNodesWithText("Todos")[0].performClick()
        waitUntil("both books again") { hasText("de 2") }
    }

    /** CA6: the three-level outline of `esquema.pdf` is complete, an entry jumps to its page, and the current one is marked. */
    @Test
    fun outlineShowsEveryLevelAndJumps() {
        importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        compose.onAllNodesWithContentDescription("Índice")[0].performClick()
        waitUntil("the outline") { hasTag("outline") }
        // Expand everything («Expandir» on each closed branch) until no branch is closed.
        repeat(10) {
            val closed = compose.onAllNodesWithContentDescription("Expandir").fetchSemanticsNodes()
            if (closed.isEmpty()) return@repeat
            compose.onAllNodesWithContentDescription("Expandir")[0].performClick()
            compose.waitForIdle()
        }
        for (t in listOf("PARTE I · FUNDAMENTOS", "1. Introducción", "1.1 Motivación", "Capítulo 2: Métodos", "Parte II", "Apéndice A", "Sin destino aquí")) {
            assertTrue("«$t» in the outline", hasText(t))
        }
        compose.onAllNodesWithText("Apéndice A")[0].performClick()
        waitUntil("page 6") { reader().page == 6 }
        if (!hasTag("outline")) compose.onAllNodesWithContentDescription("Índice")[0].performClick()
        waitUntil("the outline again") { hasTag("outline") }
        val current = dev.lecturas.core.BookOutline.current(reader().outline, reader().currentLocator)
        assertEquals("the current entry is Apéndice A", listOf(1, 0), current)
    }

    /** CA21: a book opens while its text is still being indexed. */
    @Test
    fun opensWhileIndexing() {
        val b = importBook("scenarios/files/largo.pdf", waitForText = false)
        launch()
        openFromFocus()
        assertTrue("the reader is open", hasTag("page-area"))
        assertEquals(b.id, reader().bookId)
    }

    /** CA23 (semantics walker): every control on the library and the reader has a label (Spanish text or description). */
    @Test
    fun everyControlHasALabel() {
        importBook("reader/files/esquema.pdf")
        launch()
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        assertLabelled("library")
        openFromFocus()
        assertLabelled("reader")
        compose.onAllNodesWithContentDescription("Índice")[0].performClick()
        waitUntil("the outline") { hasTag("outline") }
        assertLabelled("reader with the panel")
    }

    private fun assertLabelled(screen: String) {
        val missing = ArrayList<String>()
        fun walk(n: SemanticsNode) {
            val c = n.config
            if (c.getOrNull(SemanticsActions.OnClick) != null) {
                val text = c.getOrNull(SemanticsProperties.Text)?.joinToString(" ") { it.text }.orEmpty()
                val desc = c.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" ").orEmpty()
                val state = c.getOrNull(SemanticsProperties.StateDescription).orEmpty()
                if ((text + desc + state).isBlank()) missing += "${n.boundsInRoot} tag=${c.getOrNull(SemanticsProperties.TestTag)}"
            }
            n.children.forEach(::walk)
        }
        walk(compose.onRoot().fetchSemanticsNode())
        assertTrue("controls without a label on the $screen: $missing", missing.isEmpty())
    }
}
