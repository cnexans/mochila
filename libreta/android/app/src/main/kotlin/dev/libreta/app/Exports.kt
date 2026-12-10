package dev.libreta.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.pdf.PdfDocument
import dev.libreta.core.DisplayLayer
import dev.libreta.core.DisplayList
import dev.libreta.core.Element
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.Page
import dev.libreta.core.PageBackground
import dev.libreta.core.PageRenderer
import dev.libreta.core.PaperSpec
import dev.libreta.core.PdfComposer
import dev.libreta.core.Rect
import dev.libreta.core.Size
import dev.libreta.core.elements
import dev.libreta.core.exportNotebook
import dev.libreta.core.pages
import dev.libreta.core.requireNotebook
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.coroutines.coroutineContext
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sqrt

fun Rect.copy(x: Double = this.x, y: Double = this.y, w: Double = this.w, h: Double = this.h) = Rect(x, y, w, h)

enum class ImageFormat(val extension: String, val mime: String) { PNG("png", "image/png"), JPEG("jpg", "image/jpeg") }

/**
 * Exports (docs/SPEC.md "PDF" and "`.libreta`"): PDF through `android.graphics.pdf.PdfDocument` — paper, ink and
 * math as vector paths, text boxes as real (selectable) text, PDF backgrounds embedded from the original PDF as vector
 * content ([PdfComposer]) —, PNG/JPEG of a page, and `.libreta` (the core's byte-identical export). Files go to
 * `cacheDir/exports` for the share sheet.
 */
object Exports {
    const val LIBRETA_MIME = "application/vnd.libreta+json"
    const val MAX_IMAGE_PIXELS = 64_000_000.0

    fun exportDir(context: Context): File = File(context.cacheDir, "exports").apply { mkdirs() }

    /** A fresh file in the exports directory (old exports are removed first). */
    fun exportFile(context: Context, name: String): File {
        val dir = exportDir(context)
        dir.listFiles()?.forEach { if (System.currentTimeMillis() - it.lastModified() > 60_000) it.delete() }
        return File(dir, name)
    }

    /** `.libreta` streamed to `out` (buffered; `out` is flushed, not closed). */
    fun libreta(store: LibretaStore, notebookId: String, out: java.io.OutputStream) {
        val buffered = java.io.BufferedOutputStream(out, 1 shl 20)
        store.exportNotebook(notebookId, buffered)
        buffered.flush()
    }

    /** `.libreta` streamed to a file (memory does not grow with the notebook's assets). */
    fun libreta(store: LibretaStore, notebookId: String, file: File) = store.exportNotebook(notebookId, file)

    /**
     * Where exports draw and write: neither the store thread (strokes drawn meanwhile keep saving, each page's elements
     * are read there one at a time) nor the main thread.
     */
    val dispatcher = Executors.newSingleThreadExecutor { r -> Thread(r, "libreta-export").apply { isDaemon = true } }.asCoroutineDispatcher()

    /**
     * PDF of the given pages (all live pages when empty), one PDF page per page at its size, written to `file`.
     * Paper, ink and math are vector paths, text boxes real text. A PDF background is the original page embedded as
     * vector content ([PdfComposer]: its text stays selectable and the file stays small); the platform draws the paper
     * under it and the ink over it into a separate PDF. Pages whose PDF fails the render budget keep a blank
     * background, as on Apple; if the original cannot be embedded at all, backgrounds fall back to a 300-dpi raster.
     * `progress(done, total)` after each page; cancellable between pages.
     */
    suspend fun pdf(
        store: LibretaStore, render: RenderService, notebookId: String, pageIds: List<String>, file: File,
        progress: (Int, Int) -> Unit = { _, _ -> },
    ) {
        val (title, all) = withContext(Libraries.dispatcher) { title(store, notebookId) to store.pages(notebookId) }
        val pages = if (pageIds.isEmpty()) all else all.filter { it.id in pageIds }
        withContext(dispatcher) {
            // Original PDFs that can be embedded (one source per asset), and each page's background in them.
            val sourceFiles = LinkedHashMap<String, File>()
            val backgrounds = pages.map { page ->
                val bg = page.background as? PageBackground.Pdf ?: return@map null
                val f = render.assets.file(bg.assetId) ?: return@map null
                if (!PdfPages.canRender(f, bg.pageIndex)) return@map null
                sourceFiles.getOrPut(bg.assetId) { f }
                bg
            }
            val vector = backgrounds.any { it != null }
            try {
                writePdf(store, render, pages, if (vector) backgrounds else pages.map { null }, sourceFiles, title, file, progress)
            } catch (e: CancellationException) {
                throw e
            } catch (e: LibretaException) {
                if (!vector) throw e
                // The original PDF could not be embedded (unreadable for the composer): raster backgrounds instead.
                writePdf(store, render, pages, pages.map { null }, emptyMap(), title, file, progress)
            }
        }
    }

    private suspend fun writePdf(
        store: LibretaStore, render: RenderService, pages: List<Page>, backgrounds: List<PageBackground.Pdf?>,
        sourceFiles: Map<String, File>, title: String, file: File, progress: (Int, Int) -> Unit,
    ) {
        val doc = PdfDocument()
        val layout = ArrayList<PdfComposer.OutputPage>()
        val sourceIndex = sourceFiles.keys.withIndex().associate { (i, id) -> id to i + 1 }
        var drawn = 0
        try {
            fun page(w: Int, h: Int, paper: PaperSpec, list: DisplayList, fill: Boolean) {
                val p = doc.startPage(PdfDocument.PageInfo.Builder(w, h, ++drawn).create())
                p.canvas.scale((w / paper.width).toFloat(), (h / paper.height).toFloat())
                DisplayListPainter.draw(p.canvas, list, PaintContext(render.assets, 300f / 72f, pdfRaster = true), fillBackground = fill)
                doc.finishPage(p)
            }
            for ((i, page) in pages.withIndex()) {
                coroutineContext.ensureActive()
                val elements = withContext(Libraries.dispatcher) { store.elements(page.id) }
                val list = PageRenderer.displayList(page, elements)
                val w = max(1, page.paper.width.roundToInt())
                val h = max(1, page.paper.height.roundToInt())
                val bg = backgrounds[i]
                if (bg == null) {
                    page(w, h, page.paper, list, fill = true)
                    layout += PdfComposer.OutputPage(w.toDouble(), h.toDouble(), listOf(PdfComposer.Layer(0, drawn - 1)))
                } else {
                    // Paper under the original page, highlighter and content over it.
                    page(w, h, page.paper, DisplayList(list.size, list.background, list.layers.filterKeys { it == DisplayLayer.PAPER }), fill = true)
                    val under = drawn - 1
                    val over = list.layers.filterKeys { it == DisplayLayer.HIGHLIGHTER || it == DisplayLayer.CONTENT }
                    page(w, h, page.paper, DisplayList(list.size, list.background, over), fill = false)
                    layout += PdfComposer.OutputPage(w.toDouble(), h.toDouble(), listOf(
                        PdfComposer.Layer(0, under), PdfComposer.Layer(sourceIndex.getValue(bg.assetId), bg.pageIndex),
                        PdfComposer.Layer(0, drawn - 1),
                    ))
                }
                progress(i + 1, pages.size)
            }
            if (sourceFiles.isEmpty()) {
                file.outputStream().buffered().use { doc.writeTo(it) }
                return
            }
            val drawnBytes = ByteArrayOutputStream().also { doc.writeTo(it) }.toByteArray()
            val sources = listOf(drawnBytes) + sourceFiles.values.map { it.readBytes() }
            val ctx = coroutineContext
            file.outputStream().buffered().use { out ->
                PdfComposer.compose(sources, layout, out, title) { ctx.ensureActive() }
            }
        } finally {
            doc.close()
        }
    }

    /** A page as PNG or JPEG (0.9) at `scale` px per point (capped at 64 Mpx), drawn on the export thread. */
    suspend fun image(store: LibretaStore, render: RenderService, page: Page, format: ImageFormat, scale: Double = 2.0): ByteArray {
        val elements = withContext(Libraries.dispatcher) { store.elements(page.id) }
        return withContext(dispatcher) { image(render, page, elements, format, scale) }
    }

    fun image(render: RenderService, page: Page, elements: List<Element>, format: ImageFormat, scale: Double = 2.0): ByteArray {
        val list = PageRenderer.displayList(page, elements)
        var s = scale
        val px = page.paper.width * page.paper.height * s * s
        if (px > MAX_IMAGE_PIXELS) s *= sqrt(MAX_IMAGE_PIXELS / px)
        val bitmap = Bitmap.createBitmap(max(1, (page.paper.width * s).roundToInt()), max(1, (page.paper.height * s).roundToInt()), Bitmap.Config.ARGB_8888)
        val canvas = DeviceCanvas(bitmap)
        canvas.scale((bitmap.width / page.paper.width).toFloat(), (bitmap.height / page.paper.height).toFloat())
        DisplayListPainter.draw(canvas, list, PaintContext(render.assets, s.toFloat()))
        val out = ByteArrayOutputStream()
        bitmap.compress(if (format == ImageFormat.PNG) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, 90, out)
        bitmap.recycle()
        return out.toByteArray()
    }

    /** Elements (a selection) drawn on transparent, cropped to `bounds` (Captura). */
    fun renderElements(render: RenderService, page: Page, elements: List<Element>, bounds: Rect, scale: Float): Bitmap? {
        val pad = 4.0
        val r = Rect(bounds.x - pad, bounds.y - pad, bounds.w + 2 * pad, bounds.h + 2 * pad)
        var s = scale.toDouble()
        val px = r.w * r.h * s * s
        if (px > 16e6) s *= sqrt(16e6 / px)
        val bitmap = Bitmap.createBitmap(max(1, (r.w * s).roundToInt()), max(1, (r.h * s).roundToInt()), Bitmap.Config.ARGB_8888)
        val canvas = DeviceCanvas(bitmap)
        canvas.scale(s.toFloat(), s.toFloat())
        canvas.translate(-r.x.toFloat(), -r.y.toFloat())
        val full = PageRenderer.displayList(page, elements)
        val list = DisplayList(Size(page.paper.width, page.paper.height), full.background,
            full.layers.filterKeys { it == DisplayLayer.HIGHLIGHTER || it == DisplayLayer.CONTENT })
        DisplayListPainter.draw(canvas, list, PaintContext(render.assets, s.toFloat()), fillBackground = false)
        return bitmap
    }

    fun title(store: LibretaStore, notebookId: String): String = store.requireNotebook(notebookId).title

    /** Writes `bytes` to a shareable cache file. */
    fun writeShareFile(context: Context, name: String, bytes: ByteArray): File = exportFile(context, name).apply { writeBytes(bytes) }

    @Suppress("unused")
    private fun unused(c: Canvas) = c
}
