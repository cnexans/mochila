package dev.libreta.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.LruCache
import dev.libreta.core.PdfFile
import dev.libreta.core.PdfImporter
import dev.libreta.core.PdfRenderBudget
import dev.libreta.core.PdfThumbnailRenderer
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * PDF pages drawn by the platform (`android.graphics.pdf.PdfRenderer`, docs/SPEC.md "PDF": Android rasterizes PDF
 * backgrounds at the current zoom, tiled and cached by the page renderer). Only pages that pass the core's
 * [PdfRenderBudget.canRender] are handed to `PdfRenderer` (hostile PDFs stay blank, as on Apple).
 */
object PdfPages {
    private class Doc(val file: File) {
        val fd: ParcelFileDescriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = PdfRenderer(fd)
        fun close() {
            runCatching { renderer.close() }
            runCatching { fd.close() }
        }
    }

    private val docs = object : LruCache<String, Doc>(4) {
        override fun entryRemoved(evicted: Boolean, key: String, oldValue: Doc, newValue: Doc?) {
            synchronized(oldValue) { oldValue.close() }
        }
    }
    private val parsed = LruCache<String, PdfFile>(2)
    private val budget = HashMap<String, Boolean>()

    /** Whether page `index` of the PDF in `file` may be drawn (decoding and operator budgets; cached). */
    fun canRender(file: File, index: Int): Boolean {
        val key = file.path + "#" + index
        synchronized(budget) { budget[key]?.let { return it } }
        val ok = runCatching {
            val pdf = synchronized(parsed) { parsed.get(file.path) } ?: PdfImporter.open(file.readBytes()).also {
                synchronized(parsed) { parsed.put(file.path, it) }
            }
            PdfRenderBudget.canRender(pdf, index)
        }.getOrDefault(false)
        synchronized(budget) { budget[key] = ok }
        return ok
    }

    private fun doc(file: File): Doc? = synchronized(docs) {
        docs.get(file.path) ?: runCatching { Doc(file) }.getOrNull()?.also { docs.put(file.path, it) }
    }

    /**
     * Draws page `index` into `bitmap` with `pageToBitmap` mapping the page's own size (PdfRenderer points) to
     * bitmap pixels. Returns false when the page cannot be drawn.
     */
    fun render(file: File, index: Int, bitmap: Bitmap, pageToBitmap: (pageWidth: Int, pageHeight: Int) -> Matrix): Boolean {
        if (!canRender(file, index)) return false
        val d = doc(file) ?: return false
        return synchronized(d) {
            runCatching {
                if (index !in 0 until d.renderer.pageCount) return@runCatching false
                d.renderer.openPage(index).use { page ->
                    page.render(bitmap, null, pageToBitmap(page.width, page.height), PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                }
                true
            }.getOrDefault(false)
        }
    }

    /** Page `index` scaled to a bitmap of `w × h` pixels on white (thumbnails, 300-dpi PDF export backgrounds). */
    fun pageBitmap(file: File, index: Int, w: Int, h: Int): Bitmap? {
        if (w <= 0 || h <= 0) return null
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(Color.WHITE)
        val ok = render(file, index, bitmap) { pw, ph -> Matrix().apply { setScale(w.toFloat() / pw, h.toFloat() / ph) } }
        if (!ok) {
            bitmap.recycle()
            return null
        }
        return bitmap
    }

    /** The first-page JPEG the core asks for when importing a PDF (photo cover). */
    fun thumbnailRenderer(context: Context): PdfThumbnailRenderer = PdfThumbnailRenderer { data, pageIndex, maxPixels ->
        val dir = File(context.cacheDir, "pdf-thumbnails").apply { mkdirs() }
        val tmp = File.createTempFile("import", ".pdf", dir)
        try {
            tmp.writeBytes(data)
            val fd = ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY)
            fd.use {
                PdfRenderer(fd).use { renderer ->
                    if (pageIndex !in 0 until renderer.pageCount) return@PdfThumbnailRenderer null
                    renderer.openPage(pageIndex).use { page ->
                        val k = maxPixels.toDouble() / max(page.width, page.height)
                        val w = max(1, (page.width * k).roundToInt())
                        val h = max(1, (page.height * k).roundToInt())
                        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                        Canvas(bitmap).drawColor(Color.WHITE)
                        page.render(bitmap, null, Matrix().apply { setScale(w.toFloat() / page.width, h.toFloat() / page.height) },
                            PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        val out = ByteArrayOutputStream()
                        bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
                        bitmap.recycle()
                        out.toByteArray()
                    }
                }
            }
        } catch (e: Exception) {
            null
        } finally {
            tmp.delete()
        }
    }

    fun evictAll() {
        synchronized(docs) { docs.evictAll() }
        synchronized(parsed) { parsed.evictAll() }
        synchronized(budget) { budget.clear() }
    }
}
