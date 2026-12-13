package dev.lecturas.app

import android.os.ParcelFileDescriptor
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.Importer
import dev.lecturas.core.Locator
import dev.libreta.core.JsonValue
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.performClick
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Review aid (skipped unless asked): `-e lecturasProbeEpub /data/local/tmp/x.epub` copies that EPUB (pushed by the
 * reviewer; never part of the repo) into the throwaway library and compares, item by item, the web view's DOM text map
 * with the core's (the paths and offsets highlights and positions are stored with).
 */
@RunWith(AndroidJUnit4::class)
class EpubProbeTest : LecturasTestBase() {
    @Test
    fun domTextMapMatchesTheCore() {
        val args = InstrumentationRegistry.getArguments()
        val src = args.getString("lecturasProbeEpub")
        assumeTrue("no lecturasProbeEpub", src != null)
        val out = File(app.cacheDir, "share/probe.epub").apply { parentFile?.mkdirs() }
        instrumentation.uiAutomation.executeShellCommand("cat $src").use { fd ->
            ParcelFileDescriptor.AutoCloseInputStream(fd).use { i -> out.outputStream().use { i.copyTo(it) } }
        }
        Importer.run(lib, listOf(out), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        launch()
        openFromFocus()
        waitUntil("the EPUB page", 60_000) { reader().epubLocator != null }
        val v = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }
        val e = reader().epub!!
        val only = args.getString("lecturasProbeSpine")?.toIntOrNull()
        val report = StringBuilder()
        for (i in e.spine.indices) {
            if (only != null && i != only) continue
            onActivity { reader().jumpTo(Locator.Epub(i, emptyList(), 0, 0.0)) }
            waitUntil("item $i", 30_000) { onActivity { v.spineForTests == i && v.readyForTests } }
            var got: String? = null
            onActivity { v.evalForTests("LecturasPaginator.textMap()") { got = it } }
            waitUntil("text map of $i") { got != null }
            // The DOM's map starts with <body> itself (path []); the core's with its first child.
            val dom = JsonValue.parse(got!!).arrayValue!!.map { q -> q.arrayValue!![0].arrayValue!!.map { it.intValue!! } to q.arrayValue!![1].intValue!! }
                .filter { it.first.isNotEmpty() }
            val core = e.document(i).textMap.entries.map { it.path to it.length }
            val first = (0 until minOf(dom.size, core.size)).firstOrNull { dom[it] != core[it] }
            val line = "item $i ${e.spine[i].path}: dom ${dom.size} core ${core.size} " +
                if (first == null && dom.size == core.size) "same" else "first difference at $first: dom ${first?.let { dom[it] }} core ${first?.let { core[it] }}"
            Log.i("LecturasProbe", line)
            report.appendLine(line)
        }
        DeviceState.outputDir()?.let { File(it, "epub-probe.txt").writeText(report.toString()) }
    }
}

@RunWith(AndroidJUnit4::class)
class EpubProbeReopenTest : LecturasTestBase() {
    private fun state(v: EpubReaderView): String {
        var got: String? = null
        onActivity { v.stateForTests { got = it } }
        waitUntil("state") { got != null }
        return got!!
    }

    @Test
    fun reopenKeepsThePage() {
        val args = InstrumentationRegistry.getArguments()
        val src = args.getString("lecturasProbeEpub")
        assumeTrue("no lecturasProbeEpub", src != null)
        val spine = args.getString("lecturasProbeSpine")?.toIntOrNull() ?: 8
        val turns = args.getString("lecturasProbeTurns")?.toIntOrNull() ?: 12
        val out = File(app.cacheDir, "share/probe.epub").apply { parentFile?.mkdirs() }
        instrumentation.uiAutomation.executeShellCommand("cat $src").use { fd ->
            ParcelFileDescriptor.AutoCloseInputStream(fd).use { i -> out.outputStream().use { i.copyTo(it) } }
        }
        Importer.run(lib, listOf(out), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        launch()
        openFromFocus()
        waitUntil("the EPUB page", 60_000) { reader().epubLocator != null }
        var v = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }
        onActivity { reader().jumpTo(Locator.Epub(spine, emptyList(), 0, 0.0)) }
        waitUntil("item", 30_000) { onActivity { v.spineForTests == spine && v.readyForTests } }
        Thread.sleep(1500)
        repeat(turns) { onActivity { v.turn(1) }; Thread.sleep(700); Log.i("LecturasProbe", "turn ${it + 1}: ${state(v)}") }
        Thread.sleep(3000)
        Log.i("LecturasProbe", "before close: ${state(v)} loc ${reader().epubLocator}")
        // Chrome toggles.
        repeat(2) {
            onActivity { reader().chrome = !reader().chrome }
            Thread.sleep(1500)
            Log.i("LecturasProbe", "chrome ${reader().chrome}: ${state(v)} loc ${reader().epubLocator}")
        }
        Thread.sleep(1000)
        Log.i("LecturasProbe", "before back: ${state(v)} loc ${reader().epubLocator}")
        compose.onAllNodesWithTag("volver")[0].performClick()
        waitUntil("library") { hasTag("focus-carousel") }
        Thread.sleep(1000)
        openFromFocus()
        waitUntil("the EPUB page again", 60_000) { reader().epubLocator != null }
        v = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }
        for (k in 0 until 8) {
            Thread.sleep(700)
            Log.i("LecturasProbe", "reopen +${(k + 1) * 700}ms: ${runCatching { state(v) }.getOrNull()} loc ${reader().epubLocator}")
        }
        onActivity { v.turn(1) }
        Thread.sleep(1500)
        Log.i("LecturasProbe", "after next: ${state(v)} loc ${reader().epubLocator}")
    }
}
