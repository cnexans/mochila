package dev.lecturas.app

import androidx.compose.ui.test.assertIsDisplayed

import android.graphics.Color
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performCustomAccessibilityActionWithLabel
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.Importer
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/**
 * «Nada recortado ni desbordado» on Android (review round 2): a phone in landscape (2992 × 1344) and an 800 dp tablet
 * in portrait (1600 × 2560 at 320 dpi), plus the Focus carousel's perspective. Key controls must lie inside the window;
 * the notes sheet keeps a real height.
 */
@OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class LayoutTest : LecturasTestBase() {
    @After
    fun restoreScreen() {
        DeviceState.shell("settings put system user_rotation 0")
        DeviceState.shell("wm size reset")
        DeviceState.shell("wm density reset")
        DeviceState.shell("settings put global animator_duration_scale 0")
        instrumentation.waitForIdleSync()
    }

    private fun landscapePhone() {
        DeviceState.shell("settings put system accelerometer_rotation 0")
        DeviceState.shell("settings put system user_rotation 1")
        waitUntil("landscape") { onActivity { it.window.decorView.width > it.window.decorView.height } }
        instrumentation.waitForIdleSync()
    }

    private fun tablet() {
        DeviceState.shell("wm size 1600x2560")
        DeviceState.shell("wm density 320")
        waitUntil("800 dp wide") { onActivity { it.resources.configuration.screenWidthDp } in 790..810 }
        instrumentation.waitForIdleSync()
    }

    private fun window(): Rect = onActivity { a ->
        val v = a.window.decorView
        Rect(0f, 0f, v.width.toFloat(), v.height.toFloat())
    }

    private fun assertInside(tag: String, byText: Boolean = false) {
        val nodes = if (byText) compose.onAllNodesWithText(tag, substring = true).fetchSemanticsNodes() else compose.onAllNodesWithTag(tag).fetchSemanticsNodes()
        assertTrue("no «$tag» on screen", nodes.isNotEmpty())
        val w = window()
        val b = nodes.first().boundsInWindow
        assertTrue("«$tag» $b is not inside the window $w", b.left >= w.left - 1 && b.top >= w.top - 1 && b.right <= w.right + 1 && b.bottom <= w.bottom + 1 && b.width > 0 && b.height > 0)
    }

    @Test
    fun landscapePhoneLibraryShowsCoverWithItsButtons() {
        importBook("reader/files/esquema.pdf", waitForText = false)
        launch()
        landscapePhone()
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        assertInside("focus-carousel")
        assertInside("focus-details")
        assertInside("Leer", byText = true)
        assertInside("Ficha", byText = true)
        // The cover and its buttons are visible together: the details are beside the covers, not below them.
        val carousel = compose.onNodeWithTag("focus-carousel").fetchSemanticsNode().boundsInWindow
        val details = compose.onNodeWithTag("focus-details").fetchSemanticsNode().boundsInWindow
        assertTrue("details beside the covers ($carousel, $details)", details.left >= carousel.right - 1)
        assertTrue("a cover of a real size (${carousel.height} px)", carousel.height > window().height * 0.45f)
    }

    @Test
    fun landscapePhoneNotesSheetHasRoomToWrite() {
        importBook("reader/files/esquema.pdf")
        launch()
        landscapePhone()
        openFromFocus()
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the notes panel") { hasTag("notes-panel") }
        waitUntil("a sheet") { runCatching { view("sheet-canvas") }.isSuccess }
        val sheet = view("sheet-canvas")
        val h = onActivity { sheet.height }
        val panel = compose.onNodeWithTag("notes-panel").fetchSemanticsNode().boundsInWindow
        assertTrue("the sheet is ${h}px in a ${panel.height}px panel", h > 0 && h >= panel.height * 0.6f)
        assertInside("send-notes")
        compose.onNodeWithTag("send-notes").performClick()
        waitUntil("send choices") { hasText("Solo esta hoja") && hasTag("send-caption") }
        compose.onNodeWithTag("send-caption").assertIsDisplayed()
        instrumentation.sendKeyDownUpSync(android.view.KeyEvent.KEYCODE_BACK)
    }

    @Test
    fun phoneToolRowKeepsUndoAndRedo() {
        importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        compose.onNodeWithTag("tool-MARCADOR").performClick()
        waitUntil("Marcador") { reader().tool == ReaderTool.MARCADOR }
        assertInside("deshacer")
        assertInside("rehacer")
    }

    @Test
    fun tabletPortraitCalcoRowFits() {
        importBook("reader/files/esquema.pdf")
        launch()
        tablet()
        openFromFocus()
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the notes panel") { hasTag("notes-panel") }
        compose.onAllNodesWithText("Calco")[0].performClick()
        waitUntil("the calco tools") { hasTag("calco-tools") }
        assertInside("calco-new-sheet")
        assertInside("calco-chip")
    }

    /** The side covers have perspective: the +1 cover's two vertical edges differ in height (review round 2). */
    @Test
    fun focusSideCoversHavePerspective() {
        // Two books with generated covers of different titles; the +1 cover is measured column by column.
        for (t in listOf("Alfa", "Omega")) {
            val f = java.io.File(app.cacheDir, "share/$t.epub")
            TestEpubs.write(f, t, listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1><p>Texto.</p>")))
            Importer.run(lib, listOf(f), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages))
        }
        // The test emulator runs without animations, which the carousel takes as «Reduce Motion» (flat covers).
        DeviceState.shell("settings put global animator_duration_scale 1")
        launch()
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        val node = compose.onNodeWithTag("focus-carousel")
        if (compose.onAllNodesWithText("1 de 2", substring = true).fetchSemanticsNodes().isEmpty()) node.performCustomAccessibilityActionWithLabel("Libro anterior")
        waitUntil("the first book focused") { hasText("1 de 2") }
        Thread.sleep(600)
        val img = node.captureToImage().asAndroidBitmap()
        DeviceState.outputDir()?.let { d -> java.io.File(d, "focus-perspective.png").outputStream().use { img.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) } }
        val bg = img.getPixel(4, img.height / 2)
        fun differs(c: Int) = abs(Color.red(c) - Color.red(bg)) + abs(Color.green(c) - Color.green(bg)) + abs(Color.blue(c) - Color.blue(bg)) > 36
        fun columnHeight(x: Int): Int {
            var top = -1; var bottom = -1
            for (y in 0 until img.height) if (differs(img.getPixel(x, y))) { if (top < 0) top = y; bottom = y }
            return if (top < 0) 0 else bottom - top
        }
        // The focused cover is centred; the +1 cover shows to its right. Measure two columns of the +1 cover.
        val w = img.width
        val heights = (w * 3 / 4 until w - 2).map { columnHeight(it) }.filter { it > img.height / 6 }
        assertTrue("the +1 cover is visible (${heights.size} columns; ${(w * 3 / 4 until w - 2 step 20).map { columnHeight(it) }})", heights.size > 10)
        val near = heights.first()
        val far = heights.last()
        assertTrue("one edge of the side cover is taller than the other ($near vs $far)", abs(near - far) > heights.max() * 0.04f)
    }
}
