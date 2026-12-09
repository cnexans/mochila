package dev.lienzo.app

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Stage 1 moves boards between devices as `.lienzo` files, and other apps rarely type them: Files, Downloads,
 * Quick Share and mail say application/octet-stream (often behind a URI without the file name). Opening such a
 * file ("Abrir con") or sharing it ("Compartir") must reach Lienzo and import it.
 */
@RunWith(AndroidJUnit4::class)
class ArchiveIntentTest {
    @get:Rule
    val lib = TestLibrary()

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val main = MainActivity::class.java.name

    private fun handlers(intent: Intent): List<String> =
        context.packageManager.queryIntentActivities(intent.setPackage(context.packageName), PackageManager.MATCH_DEFAULT_ONLY)
            .map { it.activityInfo.name }

    private fun opens(uri: String, type: String) = main in handlers(Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse(uri), type))

    private fun shares(type: String) = main in handlers(Intent(Intent.ACTION_SEND).setType(type))

    @Test
    fun lienzoFilesResolveToLienzoWhateverTypeTheyCarry() {
        // Downloads / MediaStore: generic type and no name in the URI.
        assertTrue(opens("content://com.android.providers.downloads.documents/document/msf%3A1000000033", "application/octet-stream"))
        assertTrue(opens("content://media/external/downloads/42", "application/octet-stream"))
        // Files (external storage provider), named *.lienzo, with whatever type the provider guessed.
        val named = "content://com.android.externalstorage.documents/document/primary%3ADownload%2FViaje.lienzo"
        assertTrue(opens(named, "application/octet-stream"))
        assertTrue(opens(named, "application/json"))
        assertTrue(opens(named, "text/plain"))
        assertTrue(opens(named, MainActivity.LIENZO_MIME))
        assertTrue(opens("content://com.google.android.gm.sapi/cuenta/message_attachment_external/1/2/Viaje.lienzo", "application/json"))
        // Other documents are not offered to Lienzo.
        assertFalse(opens("content://com.android.externalstorage.documents/document/primary%3ADownload%2FInforme.pdf", "application/pdf"))
        assertFalse(opens("content://com.android.externalstorage.documents/document/primary%3ADownload%2Fdatos.json", "application/json"))
        assertFalse(opens("content://com.android.externalstorage.documents/document/primary%3ADownload%2Fnotas.txt", "text/plain"))
        // "Compartir" a .lienzo: typed by Lienzo apps, or generic.
        assertTrue(shares(MainActivity.LIENZO_MIME))
        assertTrue(shares("application/octet-stream"))
        // Text and images keep going to "Guardar en Lienzo", not to the importer.
        assertFalse(shares("text/plain"))
        assertFalse(shares("image/png"))
        assertTrue(ShareActivity::class.java.name in handlers(Intent(Intent.ACTION_SEND).setType("image/png")))
    }

    private fun archive(): File {
        val f = File(lib.dir, "Recibido.lienzo")
        instrumentation.context.assets.open("archives/swift-cli.lienzo").use { input -> f.outputStream().use { input.copyTo(it) } }
        return f
    }

    @Test
    fun sharingALienzoFileWithLienzoImportsIt() {
        val uri = Uri.fromFile(archive())
        val send = Intent(Intent.ACTION_SEND).setClass(context, MainActivity::class.java)
            .setType("application/octet-stream")
            .putExtra(Intent.EXTRA_STREAM, uri)
        assertEquals(MainActivity.Incoming.Archive(uri), MainActivity.incoming(send))
        ActivityScenario.launch<MainActivity>(send).use {
            val root = lib.eventually(what = "shared archive imported") { s -> s.rootBoards().firstOrNull() }
            assertEquals("Exportado desde Swift", root.title)
        }
    }

    @Test
    fun openingAGenericallyTypedLienzoFileImportsIt() {
        val uri = Uri.fromFile(archive())
        val view = Intent(Intent.ACTION_VIEW).setClass(context, MainActivity::class.java).setDataAndType(uri, "application/octet-stream")
        ActivityScenario.launch<MainActivity>(view).use {
            val root = lib.eventually(what = "opened archive imported") { s -> s.rootBoards().firstOrNull() }
            assertEquals("Exportado desde Swift", root.title)
        }
    }
}
