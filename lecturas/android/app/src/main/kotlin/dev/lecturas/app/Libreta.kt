package dev.lecturas.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import dev.lecturas.core.Book
import dev.lecturas.core.ExportedPackage
import dev.lecturas.core.LibretaPackages
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * «Enviar a Libreta» (docs/SPEC.md «Libreta integration» Android): the package is written to `cache/outbox/` and handed
 * to Libreta with an explicit `ACTION_VIEW` to `dev.libreta.app` (FileProvider URI, read grant, type
 * `application/vnd.libreta+json`). The send is recorded only after `startActivity` returned (channel `intent`). When
 * Libreta is not installed a dialog explains it and offers the package as a file or the annotated PDF.
 */
object LibretaSend {
    const val PACKAGE = "dev.libreta.app"
    const val MIME = "application/vnd.libreta+json"

    fun installed(context: Context): Boolean = runCatching {
        context.packageManager.getPackageInfo(PACKAGE, PackageManager.PackageInfoFlags.of(0)); true
    }.getOrDefault(false)

    fun outbox(context: Context): File = File(context.cacheDir, "outbox").apply { mkdirs() }

    /** Hand-off folders older than this are swept when the next one is made. */
    const val OUTBOX_MAX_AGE_MS = 24L * 60 * 60 * 1000

    /**
     * A folder of its own in the outbox for one hand-off (`cache/outbox/<stamp>-<uuid>/`), as the Mac's
     * `uniqueOutboxFolder`: Libreta reads the FileProvider URI when it gets to it, so two sends of a book in a row
     * (a page, then the notes) must never share a path (review round 3). Folders older than a day are swept here.
     */
    fun handOffFolder(context: Context, now: Long = System.currentTimeMillis()): File {
        val box = outbox(context)
        box.listFiles()?.forEach { if (now - it.lastModified() > OUTBOX_MAX_AGE_MS) it.deleteRecursively() }
        val stamp = java.lang.Long.toString(now, 36)
        return File(box, "$stamp-" + java.util.UUID.randomUUID().toString().take(8)).apply { mkdirs() }
    }

    /** Writes the package of `scope` into a hand-off folder of its own (not recorded). */
    fun write(context: Context, book: Book, scope: LibretaPackages.Scope): ExportedPackage {
        val lib = LecturasApp.library(context)
        val name = LibretaPackages.outboxFile(lib, book).name
        return LibretaPackages.export(lib, book.id, scope, File(handOffFolder(context), name), record = false, channel = LibretaPackages.Channel.INTENT)
    }

    /**
     * The banner's count of a notes send (the Mac's `LibretaActions.sentWhat`): «Enviar notas» (`Changed`) carries every
     * non-empty sheet (D40) but Libreta skips what it has, so the count is of the sheets not yet sent (`unsent`); with
     * none the wording stays neutral, since Libreta may still add everything (its notebook went to the Papelera) and its
     * own banner gives the exact count (review round 3: Android said «3 hojas» when nothing was new).
     */
    fun sentWhat(scope: LibretaPackages.Scope, items: Int, unsent: Int): String = when (scope) {
        is LibretaPackages.Scope.Changed -> when (unsent) {
            0 -> "Libreta agrega lo que le falte"
            1 -> "1 hoja nueva"
            else -> "${dev.lecturas.core.Format.number(unsent)} hojas nuevas"
        }
        else -> if (items == 1) "1 hoja" else "${dev.lecturas.core.Format.number(items)} hojas"
    }

    /** Hands a written package to Libreta; true when Libreta took it (and the send was recorded). */
    fun hand(context: Context, book: Book, pkg: ExportedPackage): Boolean {
        val uri = Exports.uri(context, pkg.file)
        val intent = Intent(Intent.ACTION_VIEW).setPackage(PACKAGE).setDataAndType(uri, MIME)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.clipData = ClipData.newRawUri(pkg.file.name, uri)
        if (!start(context, intent)) return false
        LibretaPackages.recordSend(LecturasApp.library(context), book.id, pkg, LibretaPackages.Channel.INTENT)
        LecturasApp.changed()
        return true
    }

    /** Tests: replaces `startActivity` for intents to Libreta (true = taken). Null = the real system. */
    @Volatile
    var starter: ((Intent) -> Boolean)? = null

    private fun start(context: Context, intent: Intent): Boolean {
        starter?.let { return it(intent) }
        if (intent.resolveActivity(context.packageManager) == null) return false
        return try {
            context.startActivity(intent)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    /** Libreta's PDF limits (Libreta SPEC): over them «Abrir en Libreta» explains instead. */
    const val MAX_PAGES = 2000
    const val MAX_BYTES = 500L * 1024 * 1024
    const val LIMITS = "Libreta abre PDFs de hasta 2000 páginas y 500 MB"

    /**
     * «Abrir en Libreta» (docs/SPEC.md «Libreta integration» row 1, D41): a copy «<Título>.pdf» in `cache/outbox/`
     * handed to Libreta with an explicit `ACTION_VIEW` (type `application/pdf`, read grant). False when Libreta is
     * missing; `invalid` with [LIMITS] over Libreta's limits, or for an EPUB.
     */
    fun openPdf(context: Context, book: Book): Boolean {
        if (!book.isPdf) throw dev.lecturas.core.Errors.invalid("Libreta abre PDF, no EPUB")
        if (book.pageCount > MAX_PAGES || book.byteSize > MAX_BYTES) throw dev.lecturas.core.Errors.invalid(LIMITS)
        val lib = LecturasApp.library(context)
        val name = dev.lecturas.core.FileNaming.fit(dev.lecturas.core.FileNaming.sanitize(book.title.ifBlank { "Libro" }), "pdf")
        val out = File(handOffFolder(context), name)
        lib.fileOf(book).copyTo(out, overwrite = true)
        val uri = Exports.uri(context, out)
        val intent = Intent(Intent.ACTION_VIEW).setPackage(PACKAGE).setDataAndType(uri, "application/pdf")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        intent.clipData = ClipData.newRawUri(out.name, uri)
        return start(context, intent)
    }
}

/** A send that found no Libreta: what was written and what it was for. */
class MissingLibreta(val book: Book, val pkg: ExportedPackage?, val scope: LibretaPackages.Scope?)

/** State of a send in progress: the package written, waiting for the missing-Libreta answer. */
class LibretaSender {
    var missing by mutableStateOf<MissingLibreta?>(null)
}

/** The text of the missing-Libreta dialog (docs/SPEC.md «Libreta integration»). */
const val MISSING_LIBRETA = "Para enviar a Libreta necesitás tener Libreta instalada."

/**
 * Returns a `send(book, scope)` function and shows the missing-Libreta dialog when needed: «Guardar paquete
 * .libreta…» (system «Guardar como», recorded as channel `file`), «Exportar PDF…» (the sheets drawn as PDF, or the
 * single page for «Enviar página actual»; PDF and EPUB books alike), «Cancelar». A send that reached Libreta says so.
 */
@Composable
fun rememberLibretaSend(say: (String) -> Unit): (Book, LibretaPackages.Scope) -> Unit {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val sender = remember { LibretaSender() }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(LibretaSend.MIME)) { uri ->
        val m = sender.missing ?: return@rememberLauncherForActivityResult
        val pkg = m.pkg ?: return@rememberLauncherForActivityResult
        sender.missing = null
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    context.contentResolver.openOutputStream(uri)?.use { o -> pkg.file.inputStream().use { it.copyTo(o) } }
                    LibretaPackages.recordSend(LecturasApp.library(context), m.book.id, pkg, LibretaPackages.Channel.FILE)
                }
                LecturasApp.changed()
                say("Paquete guardado")
            } catch (e: Throwable) {
                say(LibraryModel.asLibreta(e).message)
            }
        }
    }
    sender.missing?.let { m ->
        AlertDialog(
            onDismissRequest = { sender.missing = null },
            text = { Text(MISSING_LIBRETA, modifier = androidx.compose.ui.Modifier.testTag("missing-libreta")) },
            confirmButton = {
                androidx.compose.foundation.layout.Column(horizontalAlignment = androidx.compose.ui.Alignment.End) {
                    if (m.pkg != null) TextButton(onClick = { save.launch(m.pkg.file.name) }) { Text("Guardar paquete .libreta…") }
                    if (m.scope != null) TextButton(onClick = {
                        sender.missing = null
                        Exports.sharePdf(context, m.book, say) { exportPdf(context, m.book, m.scope) }
                    }) { Text("Exportar PDF…") }
                    TextButton(onClick = { sender.missing = null }) { Text("Cancelar") }
                }
            },
        )
    }
    return { book, s ->
        scope.launch {
            try {
                // What Libreta will add is counted before the package is written (and the send recorded).
                val (pkg, unsent) = withContext(Dispatchers.IO) {
                    val n = runCatching { dev.lecturas.core.NotesSheets.unsentCount(LecturasApp.library(context), book.id) }.getOrDefault(0)
                    LibretaSend.write(context, book, s) to n
                }
                if (!LibretaSend.hand(context, book, pkg)) sender.missing = MissingLibreta(book, pkg, s)
                else say(
                    if (pkg.kind == "sheets") "Enviado a «${dev.lecturas.core.NotesNotebook.title(book.title)}» · ${LibretaSend.sentWhat(s, pkg.items, unsent)}"
                    else "Página enviada a Libreta",
                )
            } catch (e: Throwable) {
                say(LibraryModel.asLibreta(e).message)
            }
        }
    }
}

/** «Exportar PDF…» of the dialog: the sheets of the scope, or the one page. */
fun exportPdf(context: Context, book: Book, scope: LibretaPackages.Scope): File {
    val lib = LecturasApp.library(context)
    return when (scope) {
        is LibretaPackages.Scope.PdfPage -> NotesPdf.pdfPage(context, lib, book, scope.page)
        is LibretaPackages.Scope.Image -> NotesPdf.image(context, book, scope.png, scope.width, scope.height, "página")
        is LibretaPackages.Scope.Sheets -> NotesPdf.sheets(context, lib, book, scope.ids)
        is LibretaPackages.Scope.Copies -> NotesPdf.sheets(context, lib, book, scope.ids)
        else -> NotesPdf.sheets(context, lib, book)
    }
}

/**
 * «Abrir en Libreta» from the ficha: the whole PDF; over Libreta's limits it says so; without Libreta the missing
 * dialog (only «Cancelar»: there is no package to keep).
 */
@Composable
fun rememberOpenInLibreta(say: (String) -> Unit): (Book) -> Unit {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var missing by remember { mutableStateOf(false) }
    if (missing) AlertDialog(
        onDismissRequest = { missing = false },
        text = { Text("Para abrir el libro en Libreta necesitás tener Libreta instalada.", modifier = androidx.compose.ui.Modifier.testTag("missing-libreta")) },
        confirmButton = { TextButton(onClick = { missing = false }) { Text("Cancelar") } },
    )
    return { book ->
        scope.launch {
            try {
                val ok = withContext(Dispatchers.IO) { LibretaSend.openPdf(context, book) }
                if (!ok) missing = true
            } catch (e: Throwable) {
                say(LibraryModel.asLibreta(e).message)
            }
        }
    }
}
