package dev.libreta.app

import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.Base64
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.core.content.FileProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.ElementContent
import dev.libreta.core.ElementKind
import dev.libreta.core.JsonValue
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.Rect
import dev.libreta.core.TextData
import dev.libreta.core.elements
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * CA10 on Android: the `.libreta` the Swift CLI exported (build/cli-fixture, made by `make e2e-android`) imports
 * identically here and is sent back (android-roundtrip.libreta); a notebook made here with the pen, text, math and
 * an image is exported (android-export.libreta). `make e2e-android` imports both with the Swift CLI and compares.
 * Also PDF / PNG export (CA9's export half) and the share sheet.
 */
@RunWith(AndroidJUnit4::class)
class CrossPlatformTest : EditorTestBase() {
    private fun outDir(): File? = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")?.let { File(it).apply { mkdirs() } }
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

    @Test
    fun ca10_cliArchiveImportsIdenticallyAndGoesBack() {
        val ctx = InstrumentationRegistry.getInstrumentation()
        val bytes = runCatching { ctx.context.assets.open("fixtures/cli-export.libreta").use { it.readBytes() } }.getOrNull()
        assumeTrue("no CLI fixture packaged (run through make e2e-android)", bytes != null)
        val archive = JsonValue.parse(bytes!!)
        // Opened from another app (a content:// URI), as Files would hand it over.
        val dir = File(ctx.targetContext.cacheDir, "exports").apply { mkdirs() }
        val file = File(dir, "Desde la Mac.libreta").apply { writeBytes(bytes) }
        val uri = FileProvider.getUriForFile(ctx.targetContext, ctx.targetContext.packageName + ".files", file)
        ui { vm.importDocument(uri) }
        eventually(what = "imported notebook opened") { vm.editor.value?.takeIf { it.state.value.notebook.title == archive["notebook"]!!["title"]!!.stringValue } }
        val nb = vm.editor.value!!.state.value.notebook
        val pages = db { library.store.pages(nb.id) }
        assertEquals(archive["pages"]!!.arrayValue!!.size, pages.size)
        val els = pages.flatMap { p -> db { library.store.elements(p.id) } }
        val archived = archive["elements"]!!.arrayValue!!
        assertEquals(archived.size, els.size)
        // Stroke points byte-equal, assets included.
        val blobs = archived.mapNotNull { it["stroke"]?.stringValue }.map { Base64.decode(it, Base64.DEFAULT) }.sortedBy { Base64.encodeToString(it, Base64.NO_WRAP) }
        val mine = els.mapNotNull { (it.content as? ElementContent.Stroke)?.blob }.sortedBy { Base64.encodeToString(it, Base64.NO_WRAP) }
        assertEquals(blobs.size, mine.size)
        blobs.zip(mine).forEach { (a, b) -> assertArrayEquals(a, b) }
        val assetIds = archive["assets"]!!.arrayValue!!.map { it["id"]!!.stringValue!! }.toSet()
        assertEquals(assetIds, els.mapNotNull { (it.content as? ElementContent.Image)?.data?.assetId }.toSet())
        assertTrue("the fixture has strokes, text and an image", els.map { it.kind }.toSet() == setOf(ElementKind.STROKE, ElementKind.TEXT, ElementKind.IMAGE))

        val back = runBlocking { vm.exportLibreta(nb.id) }
        outDir()?.let { back.copyTo(File(it, "android-roundtrip.libreta"), overwrite = true) }
    }

    @Test
    fun ca10_notebookMadeOnAndroidIsExportedAndShared() {
        openEditor()
        val (p1, _) = pageIds
        ui { Tools.select(EditorTool.FOUNTAIN) }
        penLine(p1, 80.0, 100.0, 400.0, 160.0)
        ui { Tools.select(EditorTool.HIGHLIGHTER) }
        penLine(p1, 80.0, 200.0, 400.0, 200.0)
        ui {
            model.beginText(TextSession(null, p1, TextData.of(Rect(80.0, 260.0, 300.0, 24.0), "Hecho en **Android**: \$a^2+b^2=c^2\$")))
            model.endText("Hecho en **Android**: \$a^2+b^2=c^2\$")
            model.insertImage(p1, TestLibrary.png(90, 60), dev.libreta.core.Point(250.0, 450.0))
        }
        waitElements(p1, 4, "strokes, text, image")
        ui { model.addPage(PagePosition.End, PaperSpec.standard(PaperTemplate.GRID_5, PaperColor.YELLOW, PaperSize.A5)) }
        eventually(what = "third page") { storePages().takeIf { it.size == 3 } }
        settle()

        // Exportar → Compartir .libreta: the share sheet gets the file.
        MainActivity.lastShared = null
        compose.onNodeWithTag("editor.more").performClick()
        compose.onNodeWithTag("more.export").performClick()
        compose.onNodeWithTag("export.libreta").performClick()
        val shared = eventually(what = "shared .libreta") { MainActivity.lastShared }
        assertEquals("Prueba.libreta", shared.name)
        val json = JsonValue.parse(shared.readBytes())
        assertEquals(3, json["pages"]!!.arrayValue!!.size)
        assertEquals(4, json["elements"]!!.arrayValue!!.size)
        assertEquals(1, json["assets"]!!.arrayValue!!.size)
        outDir()?.let { shared.copyTo(File(it, "android-export.libreta"), overwrite = true) }

        // PDF: one page per notebook page, at the pages' sizes; PNG of a page.
        val pdf = runBlocking { vm.exportPdf(notebookId, emptyList()) }
        ParcelFileDescriptor.open(pdf, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { r ->
                assertEquals(3, r.pageCount)
                r.openPage(0).use { assertEquals(595, it.width) }
                r.openPage(2).use { assertEquals(420, it.width) }
            }
        }
        outDir()?.let { pdf.copyTo(File(it, "android-export.pdf"), overwrite = true) }
        val png = runBlocking { vm.exportImage(notebookId, p1, ImageFormat.PNG) }
        val bmp = android.graphics.BitmapFactory.decodeFile(png.path)
        assertEquals(1190.0, bmp.width.toDouble(), 2.0)
        assertTrue(compose.onAllNodes(hasTestTag("canvas")).fetchSemanticsNodes().isNotEmpty())
        assertEquals(1, db { library.store.notebooks() }.size)
    }
}
