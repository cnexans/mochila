package dev.libreta.app

import android.content.ComponentName
import android.content.pm.PackageManager
import android.net.TrafficStats
import android.os.Process
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.importPdf
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * CA15 (airplane mode, zero network) on Android: the app holds INTERNET only for the consented one-time download of
 * the handwriting model (docs/SPEC.md "Escritura a texto"). Everything else — the library, ink, text with formulas
 * (MathJax), PDF import and export, images — makes no network traffic at all, and ML Kit's usage logging has no
 * transport (its network backend is left out of the build). Sync between devices stays off without consent: no key,
 * listener or NSD. NetworkSourceTest checks the sources.
 */
@RunWith(AndroidJUnit4::class)
class NoNetworkTest : EditorTestBase() {
    @Test
    fun internetOnlyForTheModelDownload() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS or PackageManager.GET_SERVICES)
        val requested = info.requestedPermissions?.toList() ?: emptyList()
        assertTrue("INTERNET for the model download: $requested", "android.permission.INTERNET" in requested)
        // ML Kit's logging transport (Google's CCT backend) is not registered: its events have nowhere to go.
        val discovery = runCatching {
            context.packageManager.getServiceInfo(
                ComponentName(context, "com.google.android.datatransport.runtime.backends.TransportBackendDiscovery"),
                PackageManager.GET_META_DATA,
            )
        }.getOrNull()
        val backends = discovery?.metaData?.keySet()?.filter { it.startsWith("backend:") } ?: emptyList()
        assertEquals("no transport backend registered", emptyList<String>(), backends)
    }

    /** A whole session without «Escritura a texto»'s download: zero bytes in or out for the app. */
    @Test
    fun aSessionMakesNoTraffic() {
        val uid = Process.myUid()
        fun bytes() = TrafficStats.getUidTxBytes(uid) + TrafficStats.getUidRxBytes(uid)
        assumeTrue("traffic statistics unsupported", TrafficStats.getUidTxBytes(uid) != TrafficStats.UNSUPPORTED.toLong())
        val start = bytes()
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 200.0, 400.0, 260.0)
        waitElements(page, 1)
        // Text with a formula (MathJax runs on device).
        ui { Tools.select(EditorTool.TEXT) }
        Stylus.tap(screen(page, 100.0, 400.0))
        val ed = eventually(what = "text editor") { v.textEditor }
        ui { ed.setText("Área: \$\\pi r^2\$") }
        compose.onNodeWithTag("text.done").performClick()
        waitElements(page, 2)
        // Exports and an import of the exported PDF.
        val pdf = runBlocking { vm.exportPdf(notebookId, emptyList()) }
        runBlocking { vm.exportImage(notebookId, page, ImageFormat.PNG) }
        runBlocking { vm.exportLibreta(notebookId) }
        runBlocking { kotlinx.coroutines.withContext(Libraries.dispatcher) { library.store.importPdf(pdf.readBytes(), "Exportada", null) } }
        // The handwriting tool without consent: no download, no traffic.
        ui { Tools.select(EditorTool.HANDWRITING) }
        compose.waitForIdle()
        runCatching { compose.onNodeWithTag("handwriting.notNow").performClick() }
        Thread.sleep(1500)
        settle()
        assertEquals("bytes sent or received by the app", start, bytes())
        // Sync was never turned on: the controller exists but built nothing (no key, listener or NSD).
        val sync = dev.libreta.app.sync.SyncServices.controller
        if (sync != null) {
            assertTrue("sync started without consent", !sync.isStarted)
            assertTrue("sync activity without consent", sync.lifecycle.activity.isEmpty())
        }
    }
}
