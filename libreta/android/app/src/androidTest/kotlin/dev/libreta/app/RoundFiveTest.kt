package dev.libreta.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PointF
import android.os.SystemClock
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverSpec
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperLineRole
import dev.libreta.core.PaperPalette
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.addElements
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import dev.libreta.core.trash
import dev.libreta.core.trashNotebook
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/** Regressions of the fifth Android review round (each test names the finding it pins). */
@RunWith(AndroidJUnit4::class)
class RoundFiveTest : EditorTestBase() {
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

    private val density get() = compose.activity.resources.displayMetrics.density

    private fun waitDrawn(v: NotebookView, timeoutMs: Long = 15_000) {
        eventually(timeoutMs = timeoutMs, what = "current tiles drawn") {
            var ok = false
            ui { v.invalidate() }
            compose.waitForIdle()
            ui { ok = v.drawComplete }
            if (ok) true else null
        }
    }

    /**
     * The review's page: 1000 ballpoint, 800 pencil and 200 highlighter strokes (random walks, seeded) on one page of
     * the notebook [EditorTestBase] opens, on `paper`.
     */
    private fun heavyPage(paper: PaperSpec? = null): String {
        if (paper != null) {
            notebookId = db { library.store.createNotebook("2000 trazos", null, CoverSpec.of(CoverDesign.CLASSIC_BLUE), paper).id }
        }
        val page = storePages()[0].id
        db {
            val random = java.util.Random(2000)
            val contents = (0 until 2000).map { k ->
                val tool = when {
                    k < 1000 -> InkTool.BALLPOINT
                    k < 1800 -> InkTool.PENCIL
                    else -> InkTool.HIGHLIGHTER
                }
                var x = 30 + random.nextDouble() * 520
                var y = 40 + random.nextDouble() * 740
                var a = random.nextDouble() * Math.PI * 2
                val pts = (0 until 40).map { i ->
                    a += (random.nextDouble() - 0.5) * 0.6
                    x = (x + cos(a) * 2.5).coerceIn(5.0, 590.0)
                    y = (y + sin(a) * 2.5).coerceIn(5.0, 836.0)
                    StrokePoint(x, y, 0.3 + 0.5 * random.nextDouble(), 30.0, 45.0, i * 8.0)
                }
                val color = if (tool == InkTool.HIGHLIGHTER) "#F4C84259" else "#1C1C1EFF"
                ElementContent.Stroke(StrokeStyle.of(tool, color, if (tool == InkTool.HIGHLIGHTER) 12.0 else 1.5 + k % 3), StrokeBlob.encode(pts))
            }
            library.store.addElements(contents, page)
        }
        return page
    }

    /** Samples the Java heap in use every 20 ms while `body` runs; returns the peak (bytes). */
    private fun peakHeap(body: () -> Unit): Long {
        val rt = Runtime.getRuntime()
        val peak = AtomicLong(rt.totalMemory() - rt.freeMemory())
        val running = java.util.concurrent.atomic.AtomicBoolean(true)
        val sampler = Thread {
            while (running.get()) {
                val used = rt.totalMemory() - rt.freeMemory()
                peak.accumulateAndGet(used) { a, b -> maxOf(a, b) }
                SystemClock.sleep(20)
            }
        }.apply { isDaemon = true; start() }
        try {
            body()
        } finally {
            running.set(false)
            sampler.join()
        }
        return peak.get()
    }

    /**
     * Finding «Writing a few strokes on a 2000-stroke page crashes the app (OutOfMemoryError)»: with the page drawn,
     * ten quick strokes keep the heap well under the limit (one set of outlines for the page, shared by every version;
     * jobs of superseded versions dropped), each new version outlines only the new stroke, and the process lives on.
     */
    @Test
    fun tenQuickStrokesOnA2000StrokePageKeepTheHeap() {
        val page = heavyPage()
        val v = openEditor()
        eventually(timeoutMs = 30_000, what = "2000 elements loaded") { model.loadedElements(page).size.takeIf { it == 2000 } }
        waitDrawn(v, 180_000)
        val ink = model.ink(page)
        val outlined = ink.outlinesBuilt
        val max = Runtime.getRuntime().maxMemory()
        val peak = peakHeap {
            repeat(10) { k ->
                val y = 120.0 + k * 55
                Stylus.stroke(Stylus.line(screen(page, 80.0, y), screen(page, 480.0, y + 12), steps = 16), stepMs = 6)
                SystemClock.sleep(120)
            }
            eventually(timeoutMs = 60_000, what = "2010 strokes stored") { elements(page).size.takeIf { it == 2010 } }
            waitDrawn(v, 180_000)
        }
        android.util.Log.i("LibretaTest", "peak heap ${peak / 1048576} MB of ${max / 1048576} MB; outlines ${ink.outlinesBuilt - outlined}")
        assertTrue("peak heap ${peak / 1048576} MB stays under 70 % of ${max / 1048576} MB", peak < max * 0.7)
        assertTrue("only the new strokes were outlined: ${ink.outlinesBuilt - outlined}", ink.outlinesBuilt - outlined <= 10 + 10)
        assertEquals(2010, model.loadedElements(page).size)
    }

    /**
     * Same finding, cold: strokes written while the heavy page is still being rendered for the first time do not
     * outline it again per stroke (a superseded build stops and the next one continues from what it outlined).
     */
    @Test
    fun strokesWhileAHeavyPageStillRendersDoNotOutlineItAgain() {
        val page = heavyPage()
        val v = openEditor()
        eventually(timeoutMs = 30_000, what = "2000 elements loaded") { model.loadedElements(page).size.takeIf { it == 2000 } }
        val max = Runtime.getRuntime().maxMemory()
        val peak = peakHeap {
            repeat(3) { k ->
                val y = 150.0 + k * 80
                Stylus.stroke(Stylus.line(screen(page, 80.0, y), screen(page, 480.0, y + 10), steps = 16), stepMs = 6)
                SystemClock.sleep(150)
            }
            eventually(timeoutMs = 60_000, what = "2003 strokes stored") { elements(page).size.takeIf { it == 2003 } }
            waitDrawn(v, 180_000)
        }
        val ink = model.ink(page)
        assertTrue("peak heap ${peak / 1048576} MB stays under 70 % of ${max / 1048576} MB", peak < max * 0.7)
        assertTrue("the page was outlined once: ${ink.outlinesBuilt}", ink.outlinesBuilt <= 2003 + 20)
    }

    /**
     * Finding «Cold open of a 2000-stroke page shows blank paper for about 5 s»: the paper's rules are drawn from the
     * first frame (before any stroke is outlined), with a thin bar while the ink renders; the ink follows.
     */
    @Test
    fun coldOpenShowsThePaperAtOnce() {
        val paper = PaperSpec.standard(PaperTemplate.RULED_MEDIUM, PaperColor.ORGANIC, PaperSize.A4)
        val page = heavyPage(paper)
        val start = SystemClock.elapsedRealtime()
        val v = openEditor()
        var bmp: Bitmap? = null
        var complete = false
        var hint = false
        ui { bmp = v.capture(); complete = v.drawComplete; hint = v.loadingHint }
        val colors = PaperPalette.colors(PaperColor.ORGANIC)
        val rules = PaperGeometry.layout(paper).lines.filter { it.role == PaperLineRole.RULE }.take(12)
        assertTrue(rules.size >= 10)
        var shown = 0
        for (rule in rules) {
            var p = PointF()
            ui { p = v.pageToScreen(page, 14.0, rule.from.y) }
            if (p.y < 0 || p.y >= bmp!!.height - 2) continue
            // The darkest pixel across the rule (its width is under a pixel or two).
            val px = (p.y.toInt() - 2..p.y.toInt() + 2).map { bmp!!.getPixel(p.x.toInt(), it.coerceIn(0, bmp!!.height - 1)) }
                .minByOrNull { Color.red(it) + Color.green(it) + Color.blue(it) }!!
            val paperC = colors.paper
            if (Color.red(px) < paperC.r - 8 || Color.green(px) < paperC.g - 8) shown++
        }
        assertTrue("rules drawn in the first frame ($shown of ${rules.size}; complete=$complete hint=$hint)", shown >= rules.size / 2)
        if (!complete) assertTrue("a loading bar while the ink renders", hint)
        waitDrawn(v, 180_000)
        android.util.Log.i("LibretaTest", "cold open of 2000 strokes: ink drawn after ${SystemClock.elapsedRealtime() - start} ms")
        var after = true
        ui { v.invalidate() }
        compose.waitForIdle()
        ui { after = v.loadingHint }
        assertTrue("no bar once drawn", !after)
    }

    /**
     * Finding «Texto: a tap in the gray area below the last page opens the keyboard with no text box»: off the paper a
     * finger (or pen) tap with «Texto» starts nothing; a box asked for beyond the page starts on it.
     */
    @Test
    fun textTapBelowTheLastPageStartsNoBox() {
        val v = openEditor()
        val pages = pageIds
        val last = pages.last()
        ui { Tools.stylusSeen() }
        // Zoomed out, the gray under the last page is in view (as on a tall phone or a tablet).
        ui { v.setZoom(0.4) }
        settle()
        var rect = android.graphics.RectF()
        ui { rect = v.pageScreenRect(pages.size - 1) }
        val loc = IntArray(2)
        ui { v.getLocationOnScreen(loc) }
        val below = PointF(loc[0] + rect.centerX(), loc[1] + rect.bottom + 40 * density)
        assertTrue("gray under the last page in view: ${rect.bottom} / ${v.height}", rect.bottom + 40 * density < v.height)
        ui { Tools.select(EditorTool.TEXT) }
        Stylus.fingerTap(below)
        settle()
        SystemClock.sleep(300)
        compose.waitForIdle()
        assertNull("a finger tap under the page starts no text", model.state.value.text)
        assertNull(v.textEditor)
        Stylus.tap(below)
        settle()
        assertNull("a pen tap under the page starts no text", model.state.value.text)
        // A box asked for beyond the page's bottom starts on the paper.
        val height = storePages().last().paper.height
        ui { v.newTextBox(last, Point(100.0, height + 60), "") }
        val frame = eventually(what = "text session") { model.state.value.text?.data?.frame }
        assertTrue("box on the page: $frame (page $height)", frame.y >= 0 && frame.y + frame.h <= height)
        ui { v.finishEditing() }
        // On the paper a tap still writes.
        ui { Tools.select(EditorTool.TEXT) }
        Stylus.fingerTap(PointF(loc[0] + rect.centerX(), loc[1] + rect.bottom - 30 * density))
        eventually(what = "text editor on the page") { v.textEditor }
    }

    /**
     * Finding «Android Papelera: «Eliminar» permanently deletes … with one tap and no confirmation», and «Papelera rows
     * are bare text»: «Eliminar» asks first with the Apple apps' wording (Cancelar keeps it); notebooks show their
     * cover, pages their thumbnail and former number, every row when it goes for good.
     */
    @Test
    fun trashAsksBeforeDeletingForever() {
        val (night, pageId) = db {
            val nb = library.store.createNotebook("Noche", null, CoverSpec.of(CoverDesign.CLASSIC_RED))
            val log = dev.libreta.core.OperationLog(library.store, notebookId)
            log.addPage()
            val pages = library.store.pages(notebookId)
            library.store.trashNotebook(nb.id)
            log.deletePages(listOf(pages[1].id))
            nb to pages[1].id
        }
        ui { vm.refresh(); vm.show(LibraryFilter.Trash) }
        eventually(what = "trash list") { compose.onAllNodes(hasTestTag("trash.list")).fetchSemanticsNodes().firstOrNull() }
        // The page row: its thumbnail and «Página 2 de «Prueba»», when it goes.
        eventually(what = "page number") { compose.onAllNodes(hasText("Página 2 de «Prueba»")).fetchSemanticsNodes().firstOrNull() }
        assertTrue(compose.onAllNodes(hasText("Se elimina en 30 días")).fetchSemanticsNodes().size >= 2)
        // «Eliminar» asks; «Cancelar» keeps the notebook.
        compose.onNodeWithTag("delete:Libreta «Noche»").performClick()
        compose.onNodeWithText("¿Eliminar «Noche» definitivamente?").assertExists()
        compose.onNodeWithText("Se eliminará para siempre la libreta con todas sus páginas.").assertExists()
        compose.onNodeWithText("Cancelar").performClick()
        compose.waitForIdle()
        SystemClock.sleep(300)
        assertEquals(1, db { library.store.trash() }.notebooks.size)
        compose.onNodeWithTag("delete:Libreta «Noche»").performClick()
        compose.onNodeWithTag("dialog.confirm").performClick()
        eventually(what = "deleted for good") { db { library.store.trash() }.notebooks.takeIf { it.isEmpty() } }
        assertTrue(db { library.store.notebooks() }.none { it.notebook.id == night.id })
        // The page: asked too, with its notebook's name.
        compose.onNodeWithTag("delete:$pageId").performClick()
        compose.onNodeWithText("Se eliminará para siempre esta página de «Prueba».").assertExists()
        compose.onNodeWithTag("dialog.confirm").performClick()
        eventually(what = "page deleted") { db { library.store.trash() }.pages.takeIf { it.isEmpty() } }
        // «Vaciar Papelera» says how many.
        db { library.store.trashNotebook(notebookId) }
        ui { vm.refresh() }
        eventually(what = "trash row") { compose.onAllNodes(hasTestTag("trash.emptyAll")).fetchSemanticsNodes().firstOrNull() }
        compose.onNodeWithTag("trash.emptyAll").performClick()
        compose.onNodeWithText("Se eliminará para siempre todo lo que hay en la Papelera (1 elemento).").assertExists()
        compose.onNodeWithText("Cancelar").performClick()
    }

    /**
     * Finding «Android library shows stale search results under «Todas las libretas» after opening a hit»: back from
     * the hit, the search field is open with the query (and Back clears it).
     */
    @Test
    fun searchQueryStaysVisibleAfterOpeningAHit() {
        db {
            val page = library.store.pages(notebookId)[0].id
            library.store.addElements(listOf(ElementContent.Text(TextData.of(Rect(60.0, 80.0, 300.0, 40.0), "Ley de Gauss"))), page)
        }
        ui { vm.closeEditor(); vm.refresh() }
        eventually(what = "library") { compose.onAllNodes(hasTestTag("library.searchButton")).fetchSemanticsNodes().firstOrNull() }
        compose.onNodeWithTag("library.searchButton").performClick()
        compose.onNodeWithTag("library.search").performTextInput("Gauss")
        eventually(what = "hits") { vm.library.value.hits.takeIf { it.any { h -> h.pageId != null } } }
        eventually(what = "results") { compose.onAllNodes(hasTestTag("search.results")).fetchSemanticsNodes().firstOrNull() }
        val hit = vm.library.value.hits.first { it.pageId != null }
        ui { vm.openNotebook(hit.notebookId, hit.pageId) }
        eventually(what = "editor") { view() }
        ui { vm.closeEditor() }
        val field = eventually(what = "search field with the query") {
            compose.onAllNodes(hasTestTag("library.search")).fetchSemanticsNodes().firstOrNull()
        }
        val text = field.config.getOrNull(SemanticsProperties.EditableText)?.text
        assertEquals("Gauss", text)
        compose.onNodeWithTag("library.closeSearch").assertExists()
        ui { compose.activity.onBackPressedDispatcher.onBackPressed() }
        eventually(what = "search closed") { if (compose.onAllNodes(hasTestTag("library.search")).fetchSemanticsNodes().isEmpty()) true else null }
        assertEquals("", vm.library.value.query)
        eventually(what = "grid back") { compose.onAllNodes(hasTestTag("library.grid")).fetchSemanticsNodes().firstOrNull() }
    }

    /** Finding «Folder accessibility label says «1 elementos»»: the chip says «1 elemento». */
    @Test
    fun folderWithOneItemIsSingular() {
        db {
            val f = library.store.createFolder("Física")
            // Named: with a non-null String second argument the call would resolve to the opt-in
            // `createNotebook(id, title, …)` that LibretaCore exposes to Lecturas (Senders.kt).
            library.store.createNotebook("Mecánica", folderId = f.id)
        }
        ui { vm.closeEditor(); vm.refresh() }
        eventually(what = "folder chip") {
            compose.onAllNodes(hasTestTag("folder:Física")).fetchSemanticsNodes().firstOrNull()
                ?.config?.getOrNull(SemanticsProperties.ContentDescription)?.takeIf { it == listOf("Carpeta «Física», 1 elemento") }
        }
    }

    @Suppress("unused")
    private fun near(a: Float, b: Float, tol: Float) = abs(a - b) <= tol
}
