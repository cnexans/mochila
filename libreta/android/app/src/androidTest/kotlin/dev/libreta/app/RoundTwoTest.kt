package dev.libreta.app

import android.os.SystemClock
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.hasText
import androidx.core.content.FileProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.ElementContent
import dev.libreta.core.ImageData
import dev.libreta.core.OperationLog
import dev.libreta.core.Rect
import dev.libreta.core.TextData
import dev.libreta.core.TextMode
import dev.libreta.core.addElements
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import dev.libreta.core.exportNotebook
import dev.libreta.core.importImage
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.DataOutputStream
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.CRC32
import java.util.zip.Deflater

/** Regressions of the second Android review round (each test names the finding it pins). */
@RunWith(AndroidJUnit4::class)
class RoundTwoTest : EditorTestBase() {
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    private fun contentUri(file: File) = FileProvider.getUriForFile(context, context.packageName + ".files", file)

    private fun exportsDir() = File(context.cacheDir, "exports").apply { mkdirs() }

    /**
     * A PNG of random pixels (incompressible, stored deflate) of about `w × h × 3` bytes, written in 1 MiB IDAT chunks
     * so it never sits in memory.
     */
    private fun bigPng(file: File, w: Int, h: Int) {
        DataOutputStream(file.outputStream().buffered(1 shl 20)).use { out ->
            fun chunk(type: String, data: ByteArray, len: Int = data.size) {
                val t = type.toByteArray()
                out.writeInt(len); out.write(t); out.write(data, 0, len)
                out.writeInt(CRC32().apply { update(t); update(data, 0, len) }.value.toInt())
            }
            out.write(byteArrayOf(0x89.toByte(), 'P'.code.toByte(), 'N'.code.toByte(), 'G'.code.toByte(), 13, 10, 26, 10))
            chunk("IHDR", java.nio.ByteBuffer.allocate(13).putInt(w).putInt(h).put(8).put(2).put(0).put(0).put(0).array())
            val deflater = Deflater(Deflater.NO_COMPRESSION)
            val random = java.util.Random(7)
            val row = ByteArray(1 + w * 3)
            val buf = ByteArray(1 shl 20)
            var filled = 0
            fun drain(finish: Boolean) {
                while (true) {
                    val n = deflater.deflate(buf, filled, buf.size - filled)
                    filled += n
                    if (filled == buf.size) { chunk("IDAT", buf); filled = 0 }
                    if (n == 0 && (if (finish) deflater.finished() else deflater.needsInput())) break
                }
            }
            for (y in 0 until h) {
                random.nextBytes(row)
                row[0] = 0
                deflater.setInput(row)
                drain(false)
            }
            deflater.finish()
            drain(true)
            if (filled > 0) chunk("IDAT", buf, filled)
            chunk("IEND", ByteArray(0))
        }
    }

    private fun usedHeap(): Long = Runtime.getRuntime().let { it.totalMemory() - it.freeMemory() }

    /**
     * Finding «Apps still import .libreta archives fully into memory»: a `.libreta` opened from another app streams into
     * the core. A 24 MB archive (an 18 MB image) imports with the Java heap growing by far less than the file (the
     * byte-array path held the file twice over), and arrives intact.
     */
    @Test
    fun libretaFromAnotherAppIsImportedAsAStream() {
        val dir = exportsDir()
        val png = File(dir, "big.png")
        bigPng(png, 3000, 2000)
        val archive = File(dir, "Grande.libreta")
        val assetId = db {
            val store = library.store
            val asset = store.importImage(png)
            val nb = store.createNotebook("Grande", null)
            val page = store.pages(nb.id).first()
            store.addElements(listOf(ElementContent.Image(ImageData(Rect(50.0, 50.0, 300.0, 200.0), 0.0, null, asset.id))), page.id)
            store.exportNotebook(nb.id, archive)
            asset.id
        }
        png.delete()
        assertTrue("archive of ${archive.length()} bytes", archive.length() > 20L shl 20)

        val existing = db { library.store.notebooks() }.map { it.notebook.id }.toSet()
        repeat(3) { Runtime.getRuntime().gc(); SystemClock.sleep(100) }
        val before = usedHeap()
        val peak = AtomicLong(before)
        val sampling = AtomicBoolean(true)
        val sampler = Thread { while (sampling.get()) { peak.accumulateAndGet(usedHeap(), ::maxOf); SystemClock.sleep(2) } }.apply { start() }
        val imported = try {
            ui { vm.importDocument(contentUri(archive), open = false) }
            eventually(timeoutMs = 60_000, what = "imported notebook") {
                db { library.store.notebooks() }.firstOrNull { it.notebook.id !in existing }
            }
        } finally {
            sampling.set(false)
            sampler.join()
        }
        val growth = peak.get() - before
        android.util.Log.i("LibretaTest", "import of ${archive.length()} bytes: heap grew by at most $growth bytes")
        assertTrue("heap grew by $growth bytes for a ${archive.length()}-byte archive", growth < archive.length())
        assertEquals("Grande", imported.notebook.title)
        val els = db { library.store.elements(library.store.pages(imported.notebook.id).first().id) }
        assertEquals(assetId, (els.single().content as ElementContent.Image).data.assetId)
        archive.delete()
    }

    /** Same finding: a PDF opened from another app goes through a temporary file, and «Insertar PDF» too. */
    @Test
    fun pdfsAreImportedThroughTemporaryFiles() {
        val pdf = File(exportsDir(), "Dos páginas.pdf")
        InstrumentationRegistry.getInstrumentation().context.assets.open("assets/two-pages.pdf").use { input -> pdf.outputStream().use { input.copyTo(it) } }
        ui { vm.importDocument(contentUri(pdf), open = false) }
        val nb = eventually(what = "imported PDF") { db { library.store.notebooks() }.firstOrNull { it.notebook.id != notebookId } }
        assertEquals(2, nb.pageCount)
        assertTrue("no temporary copy left", File(context.cacheDir, "imports").listFiles().orEmpty().isEmpty())

        openEditor()
        val copy = File(context.cacheDir, "imports").apply { mkdirs() }.let { File(it, "insert.pdf") }
        pdf.copyTo(copy, overwrite = true)
        ui { model.insertPdf(copy, atEnd = true, deleteAfter = true) }
        eventually(what = "4 pages") { storePages().takeIf { it.size == 4 } }
        assertFalse("the temporary file is removed", copy.exists())
        pdf.delete()
    }

    /**
     * Finding «undo conflict message»: when another session (another window or device) changed the ink since, undo
     * says so with the core's message (no «Deshacer:» prefix), changes nothing, and the canvas shows the other change.
     */
    @Test
    fun undoOverAnotherSessionsChangeSaysWhy() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 120.0, 300.0, 160.0)
        val stroke = waitElements(page, 1).single()
        settle()
        assertTrue(model.state.value.canUndo)
        // Another session removes that stroke.
        db { OperationLog(library.store, notebookId, "otra-sesion").removeElements(listOf(stroke.id)) }
        ui { model.undo() }
        eventually(what = "conflict message") {
            compose.onAllNodes(hasText(OperationLog.UNDO_CONFLICT)).fetchSemanticsNodes().takeIf { it.isNotEmpty() }
        }
        assertTrue("shown as it is", compose.onAllNodes(hasText("Deshacer: " + OperationLog.UNDO_CONFLICT)).fetchSemanticsNodes().isEmpty())
        eventually(what = "canvas reloaded") { var n = -1; ui { n = v.model.loadedElements(page).size }; if (n == 0) true else null }
        assertEquals(0, elements(page).size)
        eventually(what = "nothing left to undo") { if (!model.state.value.canUndo) true else null }
    }

    /**
     * Finding «formula-limit notice not adopted»: a text box with more distinct formulas than a box caches shows the
     * core's notice when selected and while it is edited.
     */
    @Test
    fun textBoxWithTooManyFormulasShowsTheNotice() {
        val markdown = (1..501).joinToString(" ") { "\$a_{$it}\$" }
        val page = db { library.store.pages(notebookId).first().id }
        val id = db {
            library.store.addElements(listOf(ElementContent.Text(TextData.of(Rect(40.0, 60.0, 500.0, 300.0), markdown, TextMode.MARKDOWN))), page)
        }.single().id
        val v = openEditor()
        ui { model.select(page, listOf(id)) }
        val notice = dev.libreta.core.MathTypesetter.TOO_MANY_FORMULAS
        eventually(what = "notice under the selection menu") {
            compose.onAllNodes(hasTestTag("selection.formulaNotice") and hasText(notice)).fetchSemanticsNodes().takeIf { it.isNotEmpty() }
        }
        ui { v.editText(page, id) }
        eventually(what = "notice under the box being edited") { var t: String? = null; ui { t = v.mathErrorText }; t?.takeIf { it.contains(notice) } }
        // A box with few formulas has none.
        ui { v.textEditor?.setText("Solo \$x\$") }
        eventually(what = "notice gone") { var t: String? = "x"; ui { t = v.mathErrorText }; if (t == null || !t!!.contains(notice)) true else null }
    }


    /** Runs `body` with the screen of another device (`wm size` / `wm density`), then restores the emulator's own. */
    private fun asDevice(width: Int, height: Int, density: Int, minDp: Int, maxDp: Int, body: () -> Unit) {
        try {
            DeviceState.shell("wm size ${width}x$height")
            DeviceState.shell("wm density $density")
            eventually(timeoutMs = 20_000, what = "screen of $minDp–$maxDp dp") {
                compose.activity.resources.configuration.screenWidthDp.takeIf { it in minDp..maxDp }
            }
            compose.waitForIdle()
            body()
        } finally {
            DeviceState.shell("wm size reset")
            DeviceState.shell("wm density reset")
        }
    }

    private fun bounds(tag: String) = eventually(what = tag) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().firstOrNull() }.boundsInWindow

    /**
     * Finding «tablet layouts»: a tablet in landscape (≈ 1460 dp) gets the permanent library sidebar, larger covers,
     * the new-notebook sheet in two panes, the thumbnails rail, and the tools and their contextual row in one bar.
     */
    @Test
    fun tabletLandscapeLayout() = asDevice(2560, 1600, 280, 1100, 2000) {
        // Library: the sidebar is part of the screen (no menu button to open it).
        eventually(what = "permanent sidebar") { compose.onAllNodes(hasTestTag("library.drawer")).fetchSemanticsNodes().firstOrNull() }
        assertTrue(compose.onAllNodes(hasContentDescription("Menú de la biblioteca")).fetchSemanticsNodes().isEmpty())
        // New notebook: preview pane on the left, choices on the right.
        compose.onNodeWithTag("library.new").performClick()
        compose.onNodeWithTag("new.notebook").performClick()
        val summary = bounds("newNotebook.summary")
        val choices = bounds("newNotebook")
        assertTrue("two panes side by side: $summary | $choices", summary.right <= choices.left + 1 && choices.top < summary.bottom)
        compose.onNodeWithText("Cancelar").performClick()

        openEditor()
        bounds("pages.grid")
        // Pages are reordered by dragging in the rail too (long press, move onto another thumbnail).
        val first = storePages()[0].id
        val from = bounds("page:1")
        val to = bounds("page:2")
        compose.onNodeWithTag("page:1").performTouchInput {
            down(center)
            advanceEventTime(900)
            moveBy(Offset(2f, 2f))
            val delta = to.center - from.center
            for (k in 1..12) moveTo(center + delta * (k / 12f))
            up()
        }
        eventually(what = "page 1 dragged after page 2 in the rail") { storePages().takeIf { it[1].id == first } }
        val tools = bounds("tool:ballpoint")
        val context = bounds("contextRow")
        assertTrue("tools and contextual row in one bar: $tools / $context", context.left > tools.right && context.top < tools.bottom && context.bottom > tools.top)
        // The actions are in the top bar.
        assertTrue(compose.onAllNodes(hasContentDescription("Exportar")).fetchSemanticsNodes().isNotEmpty())
    }

    /**
     * Finding «tablet layouts»: an unfolded foldable / tablet in portrait (600–839 dp) gets the actions in the top bar
     * and the thumbnails as a rail on demand (not a bottom sheet), with the tools above their contextual row.
     */
    @Test
    fun foldableLayout() = asDevice(1400, 1800, 280, 600, 839) {
        openEditor()
        assertTrue(compose.onAllNodes(hasContentDescription("Buscar")).fetchSemanticsNodes().isNotEmpty())
        assertTrue("no rail until asked", compose.onAllNodes(hasTestTag("pages.grid")).fetchSemanticsNodes().isEmpty())
        compose.onNodeWithTag("editor.pages").performClick()
        val rail = bounds("pages.grid")
        val canvas = bounds("canvas")
        assertTrue("rail beside the canvas: $rail | $canvas", rail.right <= canvas.left + 1)
        val tools = bounds("tool:ballpoint")
        val context = bounds("contextRow")
        assertTrue("tools above the contextual row", context.top >= tools.bottom - 1)
    }
}
