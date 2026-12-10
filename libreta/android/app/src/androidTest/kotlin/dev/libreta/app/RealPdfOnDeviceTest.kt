package dev.libreta.app

import android.os.SystemClock
import androidx.core.content.FileProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.SearchHit
import dev.libreta.core.notebooks
import dev.libreta.core.search
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Optional check of a real PDF on the device (review round 6, the user's scanned book whose OCR text lives in Form
 * XObjects; the JVM twin is `:core` `RealPdfTest`): skipped unless the instrumentation argument `libreta.realPdf`
 * names a file on the device (`make android-real-pdf REAL_PDF=… REAL_PDF_WORDS=…` pushes one to /data/local/tmp and
 * removes it afterwards; the file never enters the repository). The PDF goes through the app's own import (content URI,
 * temporary copy, the core's import and text extraction on ART); every word of `libreta.realPdfWords` (comma-separated)
 * must then be found in its pages, and the import must take less than `libreta.realPdfBudget` seconds (default 60).
 */
@RunWith(AndroidJUnit4::class)
class RealPdfOnDeviceTest : EditorTestBase() {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun importsTheRealPdfAndFindsItsWords() {
        val args = InstrumentationRegistry.getArguments()
        val path = args.getString("libreta.realPdf").orEmpty()
        assumeTrue("libreta.realPdf not given", path.isNotEmpty())
        val words = args.getString("libreta.realPdfWords").orEmpty().split(',').map { it.trim() }.filter { it.isNotEmpty() }
        val budget = args.getString("libreta.realPdfBudget")?.toDoubleOrNull() ?: 60.0
        // The app cannot read /data/local/tmp itself: the shell copies the file into the app's cache.
        val pdf = File(File(context.cacheDir, "exports").apply { mkdirs() }, File(path).name)
        val ui = InstrumentationRegistry.getInstrumentation().uiAutomation
        android.os.ParcelFileDescriptor.AutoCloseInputStream(ui.executeShellCommand("cat $path")).use { input ->
            pdf.outputStream().use { input.copyTo(it) }
        }
        try {
            assumeTrue("$path is empty or missing on the device", pdf.length() > 0)
            val uri = FileProvider.getUriForFile(context, context.packageName + ".files", pdf)
            val before = db { library.store.notebooks() }.map { it.notebook.id }.toSet()
            val t0 = SystemClock.elapsedRealtime()
            compose.runOnUiThread { vm.importDocument(uri, open = false) }
            val nb = eventually(timeoutMs = (budget * 1000).toLong() + 30_000, what = "imported PDF") {
                db { library.store.notebooks() }.firstOrNull { it.notebook.id !in before }
            }
            val seconds = (SystemClock.elapsedRealtime() - t0) / 1000.0
            android.util.Log.i("LibretaRealPdf", "${pdf.name}: ${nb.pageCount} pages (${pdf.length()} bytes) imported in $seconds s")
            assertTrue("import took $seconds s (budget $budget s)", seconds < budget)
            for (w in words) {
                val hits = db { library.store.search(w) }.filter { it.kind == SearchHit.Kind.PDF && it.notebookId == nb.notebook.id }
                android.util.Log.i("LibretaRealPdf", "«$w»: ${hits.size} hits; first: ${hits.firstOrNull()?.let { "p. ${it.pageNumber}: ${it.text}" }}")
                assertTrue("«$w» not found in ${pdf.name}", hits.isNotEmpty())
            }
        } finally {
            pdf.delete()
        }
    }

    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }
}
