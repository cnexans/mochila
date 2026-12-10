package dev.libreta.app

import android.text.Spanned
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.font.FontWeight
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.ElementContent
import dev.libreta.core.OperationLog
import dev.libreta.core.PaperChange
import dev.libreta.core.PaperTemplate
import dev.libreta.core.Rect
import dev.libreta.core.TextData
import dev.libreta.core.TextFont
import dev.libreta.core.addElements
import dev.libreta.core.pages
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** Review round 6: typed text on ruled lines, search rows from `text` + `matches`, TeX error messages upright. */
@RunWith(AndroidJUnit4::class)
class RoundSixTest : EditorTestBase() {
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

    private fun baseline(data: TextData) = data.frame.y + TextBoxPainter.firstBaselineOffset(data)

    /**
     * The user's finding «Text boxes on ruled paper don't snap their baselines to the ruled lines»: a box started with
     * «Texto» in a line of a ruled page writes on that line's rule — while typing (the `EditText`) and once stored —,
     * and keeps it when its size changes; on a page without rules it starts where it did.
     */
    @Test
    fun typedTextSitsOnTheRuledLines() {
        db { OperationLog(library.store, notebookId).setPaper(PaperChange(template = PaperTemplate.RULED_MEDIUM), listOf(library.store.pages(notebookId)[0].id)) }
        val v = openEditor()
        val page = pageIds[0]
        val paper = model.page(page)!!.paper
        val rules = RuledText.rules(paper)
        assertTrue(rules.size > 20)
        ui { Tools.select(EditorTool.TEXT) }
        // A tap in the middle of the sixth line.
        Stylus.tap(screen(page, 100.0, rules[5] - 9))
        val ed = eventually(what = "text editor") { v.textEditor }
        ui { ed.setText("Hola mundo") }
        compose.waitForIdle()
        // While typing: the EditText's first baseline is on the rule (on screen).
        var edBaseline = 0f
        var scale = 0.0
        ui {
            val loc = IntArray(2)
            ed.getLocationOnScreen(loc)
            edBaseline = loc[1] + ed.totalPaddingTop + ed.layout.getLineBaseline(0).toFloat()
            scale = v.scale
        }
        val ruleOnScreen = screen(page, 100.0, rules[5]).y
        assertTrue("editor baseline $edBaseline vs rule $ruleOnScreen (scale $scale)", abs(edBaseline - ruleOnScreen) <= 0.75 * scale + 1.5)
        compose.onNodeWithTag("text.done").performClick()
        val stored = (waitElements(page, 1, "text box").single().content as ElementContent.Text).data
        assertEquals("first baseline on the rule", rules[5], baseline(stored), 0.3)

        // A larger size keeps the baseline on the rule.
        val id = elements(page).single().id
        ui { model.restyleText(id, page) { it.copy(size = 24.0) } }
        val bigger = eventually(what = "restyled") {
            (elements(page).single().content as ElementContent.Text).data.takeIf { it.size == 24.0 }
        }
        assertEquals("first baseline still on the rule", rules[5], baseline(bigger), 0.3)
        assertTrue(bigger.frame.y < stored.frame.y)

        // «Ajustar a los renglones» off (the text tool's chip): the box starts 10 pt above the tap.
        compose.onNodeWithTag("text.snapToRules").performClick()
        assertFalse(Tools.state.value.snapTextToRules)
        Stylus.tap(screen(page, 100.0, rules[12] - 9))
        val ed3 = eventually(what = "third editor") { v.textEditor }
        ui { ed3.setText("Libre") }
        compose.onNodeWithTag("text.done").performClick()
        val loose = eventually(what = "unsnapped box") {
            elements(page).map { (it.content as ElementContent.Text).data }.firstOrNull { it.markdown == "Libre" }
        }
        assertEquals(rules[12] - 19, loose.frame.y, 0.75)
        compose.onNodeWithTag("text.snapToRules").performClick()

        // The blank page: the box starts 10 pt above the tap, as before.
        val blank = pageIds[1]
        ui { v.scrollToPage(1) }
        compose.waitForIdle()
        Stylus.tap(screen(blank, 100.0, 300.0))
        val ed2 = eventually(what = "second editor") { v.textEditor?.takeIf { (it.tag as? TextSession)?.pageId == blank } }
        ui { ed2.setText("Sin renglones") }
        compose.onNodeWithTag("text.done").performClick()
        val free = (waitElements(blank, 1, "box on the blank page").single().content as ElementContent.Text).data
        assertEquals(290.0, free.frame.y, 0.01)
    }

    /**
     * Round-5 leftover «Android's `Snippet` still reads the « » snippet»: result rows show the hit's `text` with the
     * `matches` in bold (the user's own guillemets shown as typed), and TalkBack reads the text.
     */
    @Test
    fun searchRowsShowTheTextWithItsMatches() {
        db {
            val page = library.store.pages(notebookId)[0].id
            library.store.addElements(listOf(ElementContent.Text(TextData.of(Rect(60.0, 80.0, 300.0, 40.0), "Dijo «hola» antes de Gauss"))), page)
        }
        ui { vm.closeEditor(); vm.refresh() }
        eventually(what = "library") { compose.onAllNodes(hasTestTag("library.searchButton")).fetchSemanticsNodes().firstOrNull() }
        compose.onNodeWithTag("library.searchButton").performClick()
        compose.onNodeWithTag("library.search").performTextInput("Gauss")
        val hit = eventually(what = "hit") { vm.library.value.hits.firstOrNull { it.pageId != null } }
        assertEquals("Dijo «hola» antes de Gauss", hit.text)
        val node = eventually(what = "snippet") { compose.onAllNodes(hasTestTag("search.snippet"), useUnmergedTree = true).fetchSemanticsNodes().firstOrNull() }
        val shown = node.config.getOrNull(SemanticsProperties.Text)!!.single()
        assertEquals(hit.text, shown.text)
        val bold = shown.spanStyles.filter { it.item.fontWeight == FontWeight.Bold }.map { shown.text.substring(it.start, it.end) }
        assertEquals(listOf("Gauss"), bold)
        val described = compose.onAllNodes(hasTestTag("search.results")).fetchSemanticsNodes().isNotEmpty()
        assertTrue(described)
        assertTrue(searchResultDescription(hit).endsWith(": Dijo «hola» antes de Gauss"))
    }

    /**
     * Round-5 leftover «Android's `TextBoxPainter` still draws the TeX error message in italics»: the message after the
     * red source is upright at the run's size, and the TeX it quotes is in the source's monospace (as the Apple drawers).
     */
    @Test
    fun texErrorMessageIsUprightWithTheQuotedTexInMonospace() {
        MathErrors.remember("\\foo", false, "Undefined control sequence \\foo")
        val data = TextData.of(Rect(0.0, 0.0, 400.0, 40.0), "Mal: \$\\foo\$")
        val text = TextBoxPainter.layout(data).text as Spanned
        val s = text.toString()
        assertEquals("Mal: \$\\foo\$ (Undefined control sequence \\foo)", s)
        fun style(at: Int) = text.getSpans(at, at + 1, TextBoxPainter.RunStyle::class.java).single()
        val prose = style(s.indexOf("Undefined"))
        val quoted = style(s.lastIndexOf("\\foo"))
        val source = style(s.indexOf("\$\\foo"))
        assertFalse("message upright", prose.typeface.isItalic)
        assertEquals("message at the run's size", style(0).sizePx, prose.sizePx)
        assertEquals("quoted TeX in the source's monospace", source.typeface, quoted.typeface)
        assertEquals(Fonts.typeface(TextFont.MONO), quoted.typeface)
        assertTrue(prose.typeface != quoted.typeface)
    }
}
