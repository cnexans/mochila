package dev.lecturas.app

import android.app.Application
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import dev.lecturas.core.Book
import dev.lecturas.core.BookFormat
import dev.lecturas.core.CoverRules
import dev.lecturas.core.Errors
import dev.lecturas.core.FakeImages
import dev.lecturas.core.ImageDecoder
import dev.lecturas.core.Indexer
import dev.lecturas.core.Library
import dev.lecturas.core.PageRasterizer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * The process-wide state: one [Library] (docs/SPEC.md «Architecture»: `filesDir/lecturas`; tests point it at a
 * temporary directory with [useHome]), the Android image codecs the core asks for (D7), and the background text
 * indexer (docs/SPEC.md «Import pipeline» step 7: a book can be read while it is being indexed, CA21).
 */
class LecturasApp : Application() {
    override fun onCreate() {
        super.onCreate()
        instance = this
        Fonts.init(this)
    }

    companion object {
        @Volatile
        lateinit var instance: LecturasApp
            private set

        private val lock = Any()
        private var current: Library? = null
        private var currentHome: File? = null
        private var homeOverride: File? = null

        /** Bumped after every change the screens should reload for (imports, edits, deletions, indexing batches). */
        val changes = MutableStateFlow(0L)

        fun changed() {
            changes.value = changes.value + 1
        }

        /** The library home: `filesDir/lecturas`, or the directory tests chose. */
        fun home(context: Context): File = homeOverride ?: File(context.filesDir, "lecturas")

        /** The open library (opened on first use; maintenance runs once per process). */
        fun library(context: Context = instance): Library = synchronized(lock) {
            val home = home(context)
            val lib = current
            if (lib != null && currentHome == home) return lib
            runCatching { lib?.close() }
            Library(dev.lecturas.core.LecturasLocation(home)).also {
                current = it
                currentHome = home
            }
        }

        /** Tests: switch to another library home (closes the open one). Null = the real one. */
        fun useHome(dir: File?) = synchronized(lock) {
            runCatching { current?.close() }
            current = null
            currentHome = null
            homeOverride = dir
            PdfPages.evictAll()
            CoverBitmaps.evictAll()
            changed()
        }

        fun prefs(context: Context = instance): SharedPreferences = context.getSharedPreferences("lecturas", Context.MODE_PRIVATE)

        // MARK: Background indexing

        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        private var indexJob: Job? = null
        private val _indexing = MutableStateFlow<IndexProgress?>(null)
        val indexing: StateFlow<IndexProgress?> = _indexing

        data class IndexProgress(val bookId: String, val done: Int, val total: Int)

        /** Starts the indexer when it is not running (it claims pending books one by one; resumable). */
        fun startIndexing(context: Context = instance) {
            synchronized(lock) {
                if (indexJob?.isActive == true) return
                val lib = library(context)
                indexJob = scope.launch {
                    var last = 0L
                    runCatching {
                        Indexer(lib, "android-${android.os.Process.myPid()}", AndroidImages::recognize).runAll({ id, d, t ->
                            _indexing.value = IndexProgress(id, d, t)
                            val now = System.currentTimeMillis()
                            if (now - last > 1500 || d == t) {
                                last = now
                                changed()
                            }
                        }, { current !== lib })
                    }
                    _indexing.value = null
                    changed()
                }
            }
        }
    }
}

/** The JPEGs and colors the core asks for (D7), drawn with `PdfRenderer` and decoded with `BitmapFactory`. */
object AndroidImages : PageRasterizer, ImageDecoder {
    private val recognizer by lazy { TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS) }

    // Called on the import/index worker, never on the UI thread.
    fun recognize(file: File, index: Int): String {
        val bytes = render(file, index, 1680) ?: return ""
        val image = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return ""
        return try {
            Tasks.await(recognizer.process(InputImage.fromBitmap(image, 0))).text
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            throw e
        } catch (_: java.util.concurrent.ExecutionException) { "" }
        finally { image.recycle() }
    }

    override fun render(file: File, pageIndex: Int, heightPx: Int): ByteArray? = runCatching {
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { r ->
                if (pageIndex !in 0 until r.pageCount) return@runCatching null
                r.openPage(pageIndex).use { page ->
                    val k = heightPx.toDouble() / max(1, max(page.width, page.height))
                    val w = max(1, (page.width * k).roundToInt())
                    val h = max(1, (page.height * k).roundToInt())
                    val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    Canvas(bmp).drawColor(Color.WHITE)
                    page.render(bmp, null, Matrix().apply { setScale(w.toFloat() / page.width, h.toFloat() / page.height) },
                        PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val out = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.JPEG, (CoverRules.JPEG_QUALITY * 100).roundToInt(), out)
                    bmp.recycle()
                    out.toByteArray()
                }
            }
        }
    }.getOrNull()

    /**
     * Swift `CoverRules.inkCoverage` of the page drawn small: the page at [CoverRules.INK_PROBE_PIXELS] px tall on white
     * (as Swift's probe), scaled to 48 × 64, share of pixels with any channel below 232, rounded to 0.0001.
     */
    override fun inkCoverage(file: File, pageIndex: Int): Double? = runCatching {
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { r ->
                if (pageIndex !in 0 until r.pageCount) return@runCatching null
                r.openPage(pageIndex).use { page ->
                    val h = CoverRules.INK_PROBE_PIXELS
                    val w = max(1, (page.width * h.toDouble() / max(1, page.height)).roundToInt())
                    if (w > 8 * h) return@runCatching null
                    val probe = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    Canvas(probe).drawColor(Color.WHITE)
                    page.render(probe, null, Matrix().apply { setScale(w.toFloat() / page.width, h.toFloat() / page.height) },
                        PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val small = Bitmap.createBitmap(48, 64, Bitmap.Config.ARGB_8888)
                    Canvas(small).apply {
                        drawColor(Color.WHITE)
                        drawBitmap(probe, null, android.graphics.Rect(0, 0, 48, 64), android.graphics.Paint(android.graphics.Paint.FILTER_BITMAP_FLAG))
                    }
                    probe.recycle()
                    val px = IntArray(48 * 64)
                    small.getPixels(px, 0, 48, 0, 0, 48, 64)
                    small.recycle()
                    val inked = px.count { Color.red(it) < 232 || Color.green(it) < 232 || Color.blue(it) < 232 }
                    Math.round(inked.toDouble() / px.size * 10_000) / 10_000.0
                }
            }
        }
    }.getOrNull()

    override fun coverJpeg(data: ByteArray, maxPixels: Int): ByteArray {
        if (data.size > CoverRules.MAX_IMAGE_BYTES) throw Errors.invalid("La imagen supera 50 MB")
        if (FakeImages.imageType(data) == null) throw Errors.invalid("La imagen no se puede leer (JPEG, PNG, GIF o WebP)")
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw Errors.invalid("La imagen no se puede leer (JPEG, PNG, GIF o WebP)")
        if (bounds.outWidth.toLong() * bounds.outHeight > CoverRules.MAX_IMAGE_PIXELS) throw Errors.invalid("La imagen es demasiado grande")
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxPixels) sample *= 2
        val bmp = BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample })
            ?: throw Errors.invalid("La imagen no se puede leer (JPEG, PNG, GIF o WebP)")
        val k = minOf(1.0, maxPixels.toDouble() / max(bmp.width, bmp.height))
        val scaled = if (k < 1) Bitmap.createScaledBitmap(bmp, max(1, (bmp.width * k).roundToInt()), max(1, (bmp.height * k).roundToInt()), true) else bmp
        val flat = Bitmap.createBitmap(scaled.width, scaled.height, Bitmap.Config.ARGB_8888)
        Canvas(flat).apply { drawColor(Color.WHITE); drawBitmap(scaled, 0f, 0f, null) }
        val out = ByteArrayOutputStream()
        flat.compress(Bitmap.CompressFormat.JPEG, (CoverRules.JPEG_QUALITY * 100).roundToInt(), out)
        return out.toByteArray()
    }

    override fun meanColor(jpeg: ByteArray): String {
        val bmp = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) ?: return "#808080"
        val small = Bitmap.createScaledBitmap(bmp, 16, 24, true)
        var r = 0L
        var g = 0L
        var b = 0L
        for (y in 0 until 24) for (x in 0 until 16) {
            val c = small.getPixel(x, y)
            r += Color.red(c); g += Color.green(c); b += Color.blue(c)
        }
        val n = 16 * 24
        return "#%02X%02X%02X".format((r / n).toInt(), (g / n).toInt(), (b / n).toInt())
    }
}

/** The stored copy of a book. */
fun Library.fileOf(book: Book): File = location.bookFile(book.fileName)

val Book.isPdf: Boolean get() = format == BookFormat.PDF
