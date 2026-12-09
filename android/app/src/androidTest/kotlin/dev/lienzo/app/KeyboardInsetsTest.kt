package dev.lienzo.app

import android.view.inputmethod.InputMethodManager
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.performTouchInput
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lienzo.core.createBoard
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/**
 * Regression: with the phone layout (bottom navigation bar shown) opening the keyboard left an empty band of
 * background between the canvas and the keyboard, because the Scaffold padding (bottom bar + navigation bar) and
 * the canvas' imePadding() were both applied. The canvas must end exactly where the keyboard begins.
 */
@RunWith(AndroidJUnit4::class)
class KeyboardInsetsTest {
    @get:Rule(order = 0)
    val lib = TestLibrary { w -> w.createBoard("Teclado") }

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<MainActivity>()

    private fun imeBottom(): Int {
        var bottom = 0
        compose.runOnUiThread {
            val insets = ViewCompat.getRootWindowInsets(compose.activity.window.decorView)
            bottom = insets?.getInsets(WindowInsetsCompat.Type.ime())?.bottom ?: 0
        }
        return bottom
    }

    @Test
    fun canvasEndsWhereTheKeyboardBegins() {
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("canvas.background")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("canvas.background").performTouchInput { doubleClick(Offset(width * 0.5f, height * 0.3f)) }
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("note.editor")).fetchSemanticsNodes().isNotEmpty() }
        compose.runOnUiThread {
            val view = compose.activity.currentFocus ?: compose.activity.window.decorView
            compose.activity.getSystemService(InputMethodManager::class.java).showSoftInput(view, 0)
        }
        val shown = runCatching { compose.waitUntil(10_000) { imeBottom() > 0 } }.isSuccess
        assumeTrue("the emulator did not show a soft keyboard", shown)
        // Let the IME animation settle.
        var last = -1
        compose.waitUntil(10_000) { val now = imeBottom(); val stable = now == last; last = now; Thread.sleep(150); stable }
        compose.waitForIdle()

        val windowHeight = compose.activity.window.decorView.height
        val keyboardTop = windowHeight - imeBottom()
        val canvasBottom = compose.onNodeWithTag("canvas").fetchSemanticsNode().boundsInWindow.bottom
        // A short IME (e.g. only a suggestion strip) can sit below the bottom navigation bar: then the canvas ends at
        // the bar. Otherwise it must end right at the keyboard, never leaving an empty band above it.
        val barTop = compose.onAllNodes(hasTestTag("bottomNav")).fetchSemanticsNodes().firstOrNull()?.boundsInWindow?.top
        val expected = minOf(keyboardTop.toFloat(), barTop ?: Float.MAX_VALUE)
        val tolerance = 2 * compose.activity.resources.displayMetrics.density
        assertTrue(
            "canvas bottom $canvasBottom should end at ${expected} (keyboard top $keyboardTop, bottom bar top $barTop)",
            abs(expected - canvasBottom) <= tolerance,
        )
    }
}
