package dev.lecturas.app

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.pdf.PdfDocument
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.View
import dev.lecturas.core.Book
import dev.lecturas.core.Library
import dev.lecturas.core.LibretaPackage
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.sheets
import dev.libreta.core.PageRenderer
import kotlinx.coroutines.suspendCancellableCoroutine
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.coroutines.resume
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * «Enviar página actual» on an EPUB (docs/SPEC.md «Libreta integration», D41): the visible screen page as a PNG at 2×
 * (longest side ≤ 4096 px) with the white 18 pt band on top holding the reference at (12, 4), size 9, `#6B6863` — the
 * same picture as Apple's `PageBand`.
 */
object PageBand {
    const val SCALE = 2f
    const val MAX_SIDE = 4096f

    class Composed(val png: ByteArray, val width: Double, val height: Double)

    /** `shot` is the page as shown, `wPt × hPt` points. */
    fun compose(shot: Bitmap, wPt: Float, hPt: Float, reference: String): Composed {
        val band = LibretaPackage.BAND_HEIGHT.toFloat()
        var s = SCALE
        val longest = max(wPt, hPt + band) * s
        if (longest > MAX_SIDE) s *= MAX_SIDE / longest
        val pw = (wPt * s).roundToInt().coerceAtLeast(1)
        val ph = ((hPt + band) * s).roundToInt().coerceAtLeast(1)
        val out = Bitmap.createBitmap(pw, ph, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        c.drawColor(Color.WHITE)
        c.drawBitmap(shot, null, RectF(0f, band * s, pw.toFloat(), ph.toFloat()), Paint(Paint.FILTER_BITMAP_FLAG))
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = Fonts.coverAuthor
            textSize = LibretaPackage.REFERENCE_FONT_SIZE.toFloat() * s
            color = hexArgb(LibretaPackage.REFERENCE_COLOR)
        }
        c.drawText(reference, 12f * s, (4f + 10f) * s, text)
        val bytes = ByteArrayOutputStream().also { out.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        out.recycle()
        return Composed(bytes, wPt.toDouble(), (hPt + band).toDouble())
    }

    /** What the screen shows of `view` (web content and overlay), through `PixelCopy`; null when it cannot be read. */
    suspend fun capture(view: View): Bitmap? {
        val window = view.context.activity()?.window ?: return null
        if (view.width <= 0 || view.height <= 0) return null
        val loc = IntArray(2)
        view.getLocationInWindow(loc)
        val bmp = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        return suspendCancellableCoroutine { cont ->
            runCatching {
                PixelCopy.request(window, Rect(loc[0], loc[1], loc[0] + view.width, loc[1] + view.height), bmp, { r ->
                    cont.resume(if (r == PixelCopy.SUCCESS) bmp else null)
                }, Handler(Looper.getMainLooper()))
            }.onFailure { cont.resume(null) }
        }
    }
}

fun Context.activity(): Activity? {
    var c: Context? = this
    while (c is ContextWrapper) {
        if (c is Activity) return c
        c = c.baseContext
    }
    return null
}

/**
 * «Exportar PDF…» of the missing-Libreta dialog and «Notas como PDF» (D37): the book's sheets in page order drawn by the
 * Android painter (vector), each with its reference line, or one page («Enviar página actual»).
 */
object NotesPdf {
    /** Every sheet with content (or `only`), one PDF page per sheet. `invalid` when there is none. */
    fun sheets(context: Context, lib: Library, book: Book, only: List<String>? = null): File {
        val all = lib.sheets(book.id).filter { only == null || it.pageId in only }
        val store = lib.notesStore()
        val doc = PdfDocument()
        var n = 0
        try {
            for (s in all) {
                val dl = runCatching { PageRenderer.displayList(store, s.pageId) }.getOrNull() ?: continue
                if (only == null && dl.layers.values.all { it.isEmpty() }) continue
                val w = dl.size.width.roundToInt().coerceAtLeast(1)
                val h = dl.size.height.roundToInt().coerceAtLeast(1)
                val page = doc.startPage(PdfDocument.PageInfo.Builder(w, h, ++n).create())
                DisplayListPainter.draw(page.canvas, dl, PaintContext(null, 2f, pdfRaster = true))
                val ref = LibretaPackage.referenceText(book.title, s.refLabel)
                val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    typeface = Fonts.coverAuthor
                    textSize = LibretaPackage.REFERENCE_FONT_SIZE.toFloat()
                    color = hexArgb(LibretaPackage.REFERENCE_COLOR)
                }
                page.canvas.drawText(ref, 12f, 6f + 12f, p)
                doc.finishPage(page)
            }
            if (n == 0) throw dev.lecturas.core.Errors.invalid("No hay hojas con contenido para exportar")
            val f = File(Exports.shareDir(context), Exports.baseName(book) + " (notas).pdf")
            f.outputStream().buffered().use { doc.writeTo(it) }
            return f
        } finally {
            doc.close()
        }
    }

    /** One picture (an EPUB screen page with its band) as a one-page PDF of its size in points. */
    fun image(context: Context, book: Book, png: ByteArray, wPt: Double, hPt: Double, label: String): File {
        val bmp = android.graphics.BitmapFactory.decodeByteArray(png, 0, png.size) ?: throw dev.lecturas.core.Errors.invalid("La imagen de la página no se puede leer")
        val doc = PdfDocument()
        try {
            val page = doc.startPage(PdfDocument.PageInfo.Builder(wPt.roundToInt(), hPt.roundToInt(), 1).create())
            page.canvas.drawBitmap(bmp, null, RectF(0f, 0f, wPt.toFloat(), hPt.toFloat()), Paint(Paint.FILTER_BITMAP_FLAG))
            doc.finishPage(page)
            val f = File(Exports.shareDir(context), Exports.baseName(book) + " ($label).pdf")
            f.outputStream().buffered().use { doc.writeTo(it) }
            return f
        } finally {
            doc.close()
            bmp.recycle()
        }
    }

    /** One PDF page of the book as a PDF (vector through LibretaCore's `PdfComposer`). */
    fun pdfPage(context: Context, lib: Library, book: Book, page: Int): File {
        val src = lib.fileOf(book)
        if (src.length() > dev.lecturas.core.PdfBook.heapLimitBytes()) throw dev.lecturas.core.Errors.invalid(dev.lecturas.core.PdfBook.TOO_BIG_FOR_DEVICE)
        val (w, h) = PdfPages.pageSize(src, page - 1) ?: (612 to 792)
        val f = File(Exports.shareDir(context), Exports.baseName(book) + " (" + ReaderFormat.pageLabel(page, book.pageLabels) + ").pdf")
        f.outputStream().buffered().use { os ->
            dev.libreta.core.PdfComposer.compose(
                listOf(src.readBytes()),
                listOf(dev.libreta.core.PdfComposer.OutputPage(w.toDouble(), h.toDouble(), listOf(dev.libreta.core.PdfComposer.Layer(0, page - 1)))),
                os, book.title,
            )
        }
        return f
    }
}
