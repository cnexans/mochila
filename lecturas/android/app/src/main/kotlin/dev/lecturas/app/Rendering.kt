package dev.lecturas.app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.LruCache
import dev.lecturas.core.Book
import dev.lecturas.core.BookCover
import dev.lecturas.core.CoverLayout
import dev.lecturas.core.Library
import dev.lecturas.core.coverLayout
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Covers as bitmaps (docs/SPEC.md «Generated covers», «Library UI» Performance): the book's own image cropped to 2:3,
 * or the generated cover drawn from the core's layout (the same line boxes on every platform, CA11) with the bundled
 * STIX Two Text SemiBold / Inter Medium. Cached by book, version and pixel width.
 */
object CoverBitmaps {
    private val cache = object : LruCache<String, Bitmap>(48 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }

    fun evictAll() = cache.evictAll()

    fun cached(book: Book, widthPx: Int): Bitmap? = cache.get(key(book, widthPx))

    private fun key(book: Book, widthPx: Int) = "${book.id}|${book.updatedAt}|${book.cover.json}|${book.title}|${book.author}|$widthPx"

    /** The cover of `book` `widthPx` wide (2:3). Off the main thread. */
    fun cover(library: Library, book: Book, widthPx: Int): Bitmap {
        val k = key(book, widthPx)
        cache.get(k)?.let { return it }
        val w = max(8, widthPx)
        val own = library.location.coverFile(book.id)
        val bmp = if (book.cover.mode == BookCover.Mode.BOOK && own.isFile) bookImage(own, w) else null
        val out = bmp ?: generated(library.coverLayout(book.id, CoverLayout.Variant.forWidth(w / 2.0)), w)
        cache.put(k, out)
        return out
    }

    fun shape(r: RectF, left: Float, right: Float): Path = Path().apply {
        addRoundRect(r, floatArrayOf(left, left, right, right, right, right, left, left), Path.Direction.CW)
    }

    /** The generated cover of a layout, `w` px wide. */
    fun generated(layout: CoverLayout, w: Int): Bitmap {
        val h = (w * 1.5).roundToInt()
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        draw(layout, Canvas(bmp), RectF(0f, 0f, w.toFloat(), h.toFloat()))
        return bmp
    }

    fun draw(layout: CoverLayout, c: Canvas, rect: RectF) {
        val s = rect.width() / layout.width.toFloat()
        c.save()
        c.clipPath(shape(rect, max((layout.cornerLeft * s).toFloat(), 1f), max((layout.cornerRight * s).toFloat(), 1.5f)))
        c.drawColor(hexArgb(layout.background))
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        p.style = Paint.Style.STROKE
        p.color = hexArgb(layout.ink)
        p.alpha = 41
        p.strokeWidth = rect.width() * 0.0035f
        repeat(8) { c.drawCircle(rect.right, rect.bottom, rect.width() * (0.22f + it * 0.055f), p) }
        p.style = Paint.Style.FILL
        p.color = hexArgb(layout.spineShade)
        c.drawRect(rect.left, rect.top, rect.left + (layout.spineWidth * s).toFloat(), rect.bottom, p)
        p.color = hexArgb(layout.spineLine)
        val x0 = rect.left + (layout.spineWidth * s).toFloat()
        c.drawRect(x0, rect.top, x0 + (layout.spineLineWidth * s).toFloat(), rect.bottom, p)
        block(layout.title, layout.ink, c, rect, s, Fonts.coverTitle)
        layout.author?.let { block(it, layout.ink, c, rect, s, Fonts.coverAuthor) }
        c.restore()
    }

    private fun block(b: CoverLayout.Block, ink: String, c: Canvas, rect: RectF, s: Float, tf: android.graphics.Typeface) {
        val p = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
            typeface = tf
            textSize = (b.size * s).toFloat()
            color = hexArgb(ink, (b.alpha * 255).roundToInt())
            fontFeatureSettings = "'liga' 0, 'kern' 0"
        }
        for (line in b.lines) {
            val y = rect.top + (line.baseline * s).toFloat()
            for (cl in line.clusters) c.drawText(cl.text, rect.left + (cl.x * s).toFloat(), y, p)
        }
    }

    /** The book's own cover image cropped to fill 2:3, with the spine shade. */
    fun bookImage(file: File, w: Int): Bitmap? {
        val h = (w * 1.5).roundToInt()
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= w && bounds.outHeight / (sample * 2) >= h) sample *= 2
        val src = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        val k = minOf(w.toFloat() / src.width, h.toFloat() / src.height)
        val dw = src.width * k
        val dh = src.height * k
        val rect = RectF((w - dw) / 2, (h - dh) / 2, (w + dw) / 2, (h + dh) / 2)
        c.clipPath(shape(rect, max(2f, dw * 0.008f), max(4f, dw * 0.016f)))
        c.drawBitmap(src, null, rect, Paint(Paint.FILTER_BITMAP_FLAG))
        return out
    }
}

/**
 * PDF pages drawn by the platform (`android.graphics.pdf.PdfRenderer`): one open renderer per file (LRU), every call
 * serialized on it. Pages are rendered on white into bitmaps sized by the caller (fit, zoom tiles, thumbnails).
 */
object PdfPages {
    private class Doc(file: File) {
        val fd: ParcelFileDescriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = PdfRenderer(fd)
        fun close() {
            runCatching { renderer.close() }
            runCatching { fd.close() }
        }
    }

    private val docs = object : LruCache<String, Doc>(3) {
        override fun entryRemoved(evicted: Boolean, key: String, oldValue: Doc, newValue: Doc?) {
            synchronized(oldValue) { oldValue.close() }
        }
    }

    private fun doc(file: File): Doc? = synchronized(docs) {
        docs.get(file.path) ?: runCatching { Doc(file) }.getOrNull()?.also { docs.put(file.path, it) }
    }

    fun evictAll() = synchronized(docs) { docs.evictAll() }

    /**
     * Page sizes in PDF points measured with a renderer of their own, in `order` (0-based), each reported as it is read.
     * The reader's size pass: it never waits on the drawing renderer's lock (a multi-second render of an art-heavy page
     * of a 300 MB book held it, and the UI thread waited on it, review round 2), and it never runs on the main thread.
     * False when the file cannot be opened.
     */
    fun measure(file: File, order: List<Int>, cancelled: () -> Boolean = { false }, each: (Int, Pair<Int, Int>) -> Unit): Boolean {
        val fd = runCatching { ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY) }.getOrNull() ?: return false
        try {
            val r = runCatching { PdfRenderer(fd) }.getOrNull() ?: return false
            try {
                for (i in order) {
                    if (cancelled()) break
                    if (i !in 0 until r.pageCount) continue
                    runCatching { r.openPage(i).use { each(i, it.width to it.height) } }
                }
            } finally {
                runCatching { r.close() }
            }
            return true
        } finally {
            runCatching { fd.close() }
        }
    }

    /** Page size in PDF points as PdfRenderer sees it (rotation applied), null when it cannot be opened. Off the main thread. */
    fun pageSize(file: File, index: Int): Pair<Int, Int>? {
        val d = doc(file) ?: return null
        return synchronized(d) {
            runCatching {
                if (index !in 0 until d.renderer.pageCount) null else d.renderer.openPage(index).use { it.width to it.height }
            }.getOrNull()
        }
    }

    /**
     * Draws page `index` into `bitmap` (already cleared to white by the caller) with `transform` mapping page points to
     * bitmap pixels. False when it cannot be drawn.
     */
    fun render(file: File, index: Int, bitmap: Bitmap, transform: Matrix): Boolean {
        val d = doc(file) ?: return false
        return synchronized(d) {
            runCatching {
                if (index !in 0 until d.renderer.pageCount) return@runCatching false
                d.renderer.openPage(index).use { it.render(bitmap, null, transform, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY) }
                true
            }.getOrDefault(false)
        }
    }

    /** Page `index` scaled into a `w × h` bitmap on white (fit renders and thumbnails). */
    fun bitmap(file: File, index: Int, w: Int, h: Int): Bitmap? {
        if (w <= 0 || h <= 0) return null
        val (pw, ph) = pageSize(file, index) ?: return null
        val b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        b.eraseColor(Color.WHITE)
        if (!render(file, index, b, Matrix().apply { setScale(w.toFloat() / pw, h.toFloat() / ph) })) {
            b.recycle()
            return null
        }
        return b
    }
}
