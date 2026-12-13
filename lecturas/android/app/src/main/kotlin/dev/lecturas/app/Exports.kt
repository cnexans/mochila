package dev.lecturas.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Paint
import android.graphics.Path
import android.net.Uri
import android.widget.Toast
import androidx.core.content.FileProvider
import dev.lecturas.core.AnnotatedPdf
import dev.lecturas.core.AnnotationColor
import dev.lecturas.core.Book
import dev.lecturas.core.FileNaming
import dev.lecturas.core.LecturasArchive
import dev.lecturas.core.Library
import dev.lecturas.core.highlightHex
import dev.lecturas.core.highlights
import dev.lecturas.core.markerStrokes
import dev.lecturas.core.stickyIconHex
import dev.lecturas.core.stickyNotes
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Exports handed to the share sheet (docs/SPEC.md «.lecturas», «Annotated PDF»): written into `cache/share/` and
 * offered through the FileProvider `dev.lecturas.app.files` with a read grant; nothing is written outside the app.
 */
object Exports {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    fun shareDir(context: Context): File = File(context.cacheDir, "share").apply { mkdirs() }

    fun uri(context: Context, file: File): Uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)

    fun baseName(book: Book): String = FileNaming.name(book.author, book.title, book.year, "").removeSuffix(".").ifBlank { "libro" }

    /** Runs `make` off the main thread and shares its file (`mime`), or reports the error. */
    private fun share(context: Context, title: String, mime: String, say: (String) -> Unit, make: () -> File) {
        scope.launch {
            Toast.makeText(context, "Preparando…", Toast.LENGTH_SHORT).show()
            val file = try {
                withContext(Dispatchers.IO) { make() }
            } catch (e: Throwable) {
                say(LibraryModel.asLibreta(e).message)
                return@launch
            }
            val u = uri(context, file)
            val send = Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, u).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            send.clipData = ClipData.newRawUri(file.name, u)
            try {
                context.startActivity(Intent.createChooser(send, title).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } catch (e: ActivityNotFoundException) {
                say("No hay ninguna app para compartir el archivo")
            }
        }
    }

    /** Shares a PDF made off the main thread (notes as PDF, one page). */
    fun sharePdf(context: Context, book: Book, say: (String) -> Unit, make: () -> File) =
        share(context, "Exportar PDF", "application/pdf", say, make)

    /** «notas .libreta» (ficha «Exportar»): every sheet with content as a Libreta package (nothing recorded as sent). */
    fun shareNotesPackage(context: Context, book: Book, say: (String) -> Unit) =
        share(context, "Exportar notas .libreta", LibretaSend.MIME, say) {
            val lib = LecturasApp.library(context)
            val f = File(shareDir(context), Exports.baseName(book) + ".libreta")
            dev.lecturas.core.LibretaPackages.export(lib, book.id, dev.lecturas.core.LibretaPackages.Scope.Changed, f, record = false,
                channel = dev.lecturas.core.LibretaPackages.Channel.FILE)
            f
        }

    fun shareLecturas(context: Context, book: Book, say: (String) -> Unit) =
        share(context, "Exportar .lecturas", LecturasArchive.MIMETYPE, say) { exportLecturas(context, LecturasApp.library(context), book) }

    fun exportLecturas(context: Context, lib: Library, book: Book): File {
        val f = File(shareDir(context), baseName(book) + ".lecturas")
        LecturasArchive.export(lib, book.id, f)
        return f
    }

    fun shareOriginal(context: Context, book: Book, say: (String) -> Unit) =
        share(context, "Compartir el archivo", if (book.isPdf) "application/pdf" else "application/epub+zip", say) {
            val lib = LecturasApp.library(context)
            val f = File(shareDir(context), book.fileName)
            lib.fileOf(book).copyTo(f, overwrite = true)
            f
        }

    fun shareAnnotatedPdf(context: Context, book: Book, say: (String) -> Unit) =
        share(context, "Exportar PDF anotado", "application/pdf", say) { annotatedPdf(context, LecturasApp.library(context), book) }

    /**
     * The annotated PDF (docs/SPEC.md «Annotated PDF export», D43): LecturasCore Kotlin's [AnnotatedPdf] — an
     * incremental update that keeps the original bytes and appends real PDF annotations (byte-identical to the Apple
     * apps', conformance/notes/pdf); files A10 does not verify are redrawn under a vector overlay. Errors (nothing to
     * export, printing forbidden) are the core's Spanish messages.
     */
    fun annotatedPdf(context: Context, lib: Library, book: Book): File {
        val out = File(shareDir(context), baseName(book) + " (anotado).pdf")
        AnnotatedPdf.write(lib, book.id, out)
        return out
    }

    fun quadPath(q: List<Double>): Path = Path().apply {
        if (q.size < 8) return@apply
        // The core's line quads go around the line: lower-left, lower-right, upper-right, upper-left (R4).
        moveTo(q[0].toFloat(), q[1].toFloat()); lineTo(q[2].toFloat(), q[3].toFloat())
        lineTo(q[4].toFloat(), q[5].toFloat()); lineTo(q[6].toFloat(), q[7].toFloat()); close()
    }

    /** The sticky-note icon (a folded square), centered on (x, y), `size` points. */
    fun drawStickyIcon(c: android.graphics.Canvas, x: Float, y: Float, size: Float, color: AnnotationColor) {
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = hexArgb(color.stickyIconHex) }
        val h = size / 2
        val fold = size * 0.3f
        val path = Path().apply {
            moveTo(x - h, y - h); lineTo(x + h, y - h); lineTo(x + h, y + h - fold); lineTo(x + h - fold, y + h); lineTo(x - h, y + h); close()
        }
        c.drawPath(path, p)
        p.color = 0x33000000
        c.drawPath(Path().apply { moveTo(x + h, y + h - fold); lineTo(x + h - fold, y + h - fold); lineTo(x + h - fold, y + h); close() }, p)
        p.style = Paint.Style.STROKE
        p.strokeWidth = size * 0.06f
        p.color = 0x55000000
        c.drawPath(path, p)
    }
}
