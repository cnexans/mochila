package dev.libreta.app

import android.view.inputmethod.InputMethodManager
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.ElementContent
import dev.libreta.core.MathTypesetter
import dev.libreta.core.Rect
import dev.libreta.core.TextData
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** CA7 (keyboard text with Markdown; `$…$` / `$$…$$` typeset offline; TeX errors shown) and the keyboard insets. */
@RunWith(AndroidJUnit4::class)
class TextTest : EditorTestBase() {
    private fun type(text: String) {
        val v = view()!!
        eventually(what = "text editor") { v.textEditor }
        ui { v.textEditor!!.setText(text) }
        compose.onNodeWithTag("text.done").performClick()
    }

    @Test
    fun ca7_markdownAndMathTypesetOffline_errorsShowTheirMessage() {
        assertTrue("MathJax runs on the device", runBlocking { MathSupport.awaitReady(30_000) })
        openEditor()
        val page = pageIds[0]
        ui { Tools.select(EditorTool.TEXT) }
        Stylus.tap(screen(page, 80.0, 120.0))
        type("# Título\n- **uno** y *dos*\n- [x] hecho\n\nInline \$E=mc^2\$ y\n\n\$\$\\int_0^1 x\\,dx\$\$")
        val e = waitElements(page, 1, "text box").single()
        val data = (e.content as ElementContent.Text).data
        assertTrue(data.markdown.startsWith("# Título"))
        assertEquals(setOf("E=mc^2" to false, "\\int_0^1 x\\,dx" to true), data.math.map { it.tex to it.display }.toSet())
        assertTrue(data.math.all { it.svg.startsWith("<svg") && it.width > 0 })
        assertTrue("frame grows with the content", data.frame.h > 60)
        // The painter lays it out (headings, list, task, display math).
        val layout = TextBoxPainter.layout(data)
        assertNotNull(layout)
        assertTrue(TextBoxPainter.contentHeight(data) > 60)

        // A TeX error: the box keeps the source and the typesetter reports the message.
        ui { model.clearSelection() }
        Stylus.tap(screen(page, 80.0, 600.0))
        // While typing, MathJax's message shows under the box.
        val v = view()!!
        eventually(what = "text editor") { v.textEditor }
        ui { v.textEditor!!.setText("Mal: \$\\frac{a\$") }
        val shown = eventually(what = "TeX error under the box") { v.mathErrorText }
        assertTrue("message: $shown", shown.startsWith("\$\\frac{a\$: ") && shown.length > 12)
        ui { v.textEditor!!.setText("Mal: \$\\frac{a}{b}\$") }
        eventually(what = "error cleared") { if (v.mathErrorText == null) true else null }
        ui { v.textEditor!!.setText("Mal: \$\\frac{a\$") }
        eventually(what = "TeX error again") { v.mathErrorText }
        compose.onNodeWithTag("text.done").performClick()
        val bad = eventually(what = "second box") { elements(page).takeIf { it.size == 2 } }
            .map { (it.content as ElementContent.Text).data }.first { it.markdown.startsWith("Mal") }
        val error = runCatching { MathTypesetter.shared!!.typeset("\\frac{a", false) }.exceptionOrNull()
        assertTrue("TeX error with a message: $error", error is dev.libreta.core.MathError && error.message.isNotBlank())
        assertTrue("no SVG for the broken formula", bad.math.none { it.tex == "\\frac{a" })
        // Rendered (review finding 13): the source in red followed by MathJax's message, in the box and on new devices.
        val laidOut = TextBoxPainter.layout(bad).text.toString()
        assertTrue("rendered with the message: $laidOut", laidOut.contains("\$\\frac{a\$ (") && laidOut.contains(error!!.message!!))
        ui { model.undo() }
        waitElements(page, 1)
    }

    @Test
    fun textBarAndCanvasEndWhereTheKeyboardBegins() {
        val v = openEditor()
        val page = pageIds[0]
        ui { v.newTextBox(page, dev.libreta.core.Point(80.0, 700.0), "") }
        eventually(what = "text editor") { v.textEditor }
        compose.runOnUiThread {
            compose.activity.getSystemService(InputMethodManager::class.java).showSoftInput(v.textEditor!!, 0)
        }
        fun imeBottom(): Int {
            var b = 0
            compose.runOnUiThread { b = ViewCompat.getRootWindowInsets(compose.activity.window.decorView)?.getInsets(WindowInsetsCompat.Type.ime())?.bottom ?: 0 }
            return b
        }
        val shown = runCatching { compose.waitUntil(10_000) { imeBottom() > 0 } }.isSuccess
        assumeTrue("the emulator did not show a soft keyboard", shown)
        var last = -1
        compose.waitUntil(10_000) { val now = imeBottom(); val stable = now == last; last = now; Thread.sleep(150); stable }
        compose.waitForIdle()
        val keyboardTop = compose.activity.window.decorView.height - imeBottom()
        val bar = compose.onNodeWithTag("text.bar").fetchSemanticsNode().boundsInWindow
        val canvas = compose.onNodeWithTag("canvas").fetchSemanticsNode().boundsInWindow
        val tol = 2 * compose.activity.resources.displayMetrics.density
        assertTrue("canvas ends at the text bar: ${canvas.bottom} vs ${bar.top}", abs(canvas.bottom - bar.top) <= tol)
        // The bar's content sits right above the keyboard (its bottom padding is the keyboard).
        assertTrue("bar reaches the keyboard: ${bar.bottom} vs $keyboardTop", bar.bottom >= keyboardTop - tol)
        // The box being edited stays visible above the keyboard.
        var edBottom = 0
        compose.runOnUiThread { val loc = IntArray(2); v.textEditor!!.getLocationInWindow(loc); edBottom = loc[1] + v.textEditor!!.height }
        assertTrue("editor visible: $edBottom <= ${bar.top}", edBottom <= bar.top + tol)
        assertTrue(compose.onAllNodes(hasTestTag("text.done")).fetchSemanticsNodes().isNotEmpty())
        @Suppress("UNUSED_VARIABLE") val unused = TextData.of(Rect(0.0, 0.0, 1.0, 1.0), "")
    }

    /**
     * Round 5, finding «A text box near the bottom of the page shows its TeX error cut off by the keyboard's text bar»:
     * a box on the last line of the last page, with a formula that does not typeset, keeps the box and its whole note
     * 16 dp above the canvas's bottom (the text bar when the keyboard is up): the canvas scrolls past the page for it,
     * and goes back when the editing ends.
     */
    @Test
    fun texErrorUnderABoxAtTheBottomOfTheLastPageStaysVisible() {
        assumeTrue("MathJax runs on the device", runBlocking { MathSupport.awaitReady(30_000) })
        val v = openEditor()
        val last = pageIds.last()
        val height = storePages().last().paper.height
        ui { v.scrollToPage(pageIds.size - 1) }
        ui { v.newTextBox(last, dev.libreta.core.Point(80.0, height - 14), "") }
        eventually(what = "text editor") { v.textEditor }
        compose.runOnUiThread {
            compose.activity.getSystemService(InputMethodManager::class.java).showSoftInput(v.textEditor!!, 0)
        }
        ui { v.textEditor!!.setText("Hola mundo \$\\foo\$") }
        val shown = eventually(what = "TeX error under the box") { v.mathErrorText }
        assertTrue("message: $shown", shown.contains("\\foo"))
        val density = compose.activity.resources.displayMetrics.density
        // Box and note above the canvas's bottom edge by 16 dp, once laid out (the keyboard may still be sliding in).
        eventually(timeoutMs = 20_000, what = "box and note above the bar") {
            var ok = false
            ui { ok = (v.editorBottomWithNote ?: Int.MAX_VALUE) + 16 * density <= v.height + 2 * density }
            if (ok) true else null
        }
        compose.onNodeWithTag("text.done").performClick()
        // The room below the page goes away with the editing.
        eventually(what = "canvas back to the page's end") {
            var ok = false
            ui { ok = v.pageScreenRect(pageIds.size - 1).bottom >= v.height - 40 * density }
            if (ok) true else null
        }
    }

    /**
     * Round 5, finding «Android: a formula inside a heading is drawn at body size»: a formula takes its run's size (the
     * cached SVG rescaled), so in a `##` heading it is 1.35× the body's, as in the Apple drawer.
     */
    @Test
    fun formulaInAHeadingIsHeadingSized() {
        assumeTrue("MathJax runs on the device", runBlocking { MathSupport.awaitReady(30_000) })
        val m = MathTypesetter.shared!!.typeset("x^2", false, 14.0)
        fun formula(markdown: String): TextBoxPainter.MathRun {
            val data = TextData.of(Rect(0.0, 0.0, 400.0, 40.0), markdown).copy(math = listOf(m))
            val text = TextBoxPainter.layout(data).text as android.text.Spanned
            return text.getSpans(0, text.length, TextBoxPainter.MathRun::class.java).single()
        }
        val body = formula("Titulo y \$x^2\$")
        val heading = formula("## Titulo **negrita** y \$x^2\$")
        assertEquals(m.height, body.math.height, 0.011)
        assertEquals(m.height * 1.35, heading.math.height, 0.02)
        assertEquals(m.width * 1.35, heading.math.width, 0.02)
    }
}
