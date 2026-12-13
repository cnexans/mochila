package dev.lecturas.app

import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.Importer
import dev.lecturas.core.books
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * `make perf-android` (informational, review round 3): the `make corpus` library (50 PDFs, 10 EPUBs) on lecturas_e2e —
 * launch to the Focus carousel, opening a PDF and an EPUB, page turns. Numbers go to the log and to
 * `android-perf.json` in the test output; nothing is asserted (an emulator's timings are not the device's). Runs only
 * with `-e lecturasPerf 1`.
 */
@RunWith(AndroidJUnit4::class)
class PerfTest : AcceptanceBase() {
    @Test
    fun informationalTimings() {
        assumeTrue("perf runs only with -e lecturasPerf 1 (make perf-android)", InstrumentationRegistry.getArguments().getString("lecturasPerf") == "1")
        val out = LinkedHashMap<String, Double>()
        fun ms(t0: Long) = (SystemClock.elapsedRealtimeNanos() - t0) / 1e6
        val files = caCorpus("pdf", 50) + caCorpus("epub", 10)
        var t = SystemClock.elapsedRealtimeNanos()
        Importer.run(lib, files, ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages))
        out["import_60_ms"] = ms(t)
        t = SystemClock.elapsedRealtimeNanos()
        launch()
        waitUntil("the Focus carousel", 60_000) { hasTag("focus-carousel") }
        out["launch_to_focus_ms"] = ms(t)
        // The Focus book (whichever the carousel shows first), opened, then turned.
        t = SystemClock.elapsedRealtimeNanos()
        openFromFocus()
        waitUntil("the reader", 60_000) { runCatching { reader().let { r -> if (r.isPdf) hasTag("page-area") else r.epubLocator != null } }.getOrDefault(false) }
        val r = reader()
        out[if (r.isPdf) "open_pdf_ms" else "open_epub_ms"] = ms(t)
        val turns = 20
        if (r.isPdf) {
            val n = minOf(turns, r.book.pageCount - 1)
            t = SystemClock.elapsedRealtimeNanos()
            for (k in 1..n) {
                onActivity { r.jumpTo(dev.lecturas.core.Locator.Pdf(k + 1, null)) }
                waitUntil("page ${k + 1}") { r.page == k + 1 }
            }
            out["pdf_page_change_avg_ms"] = ms(t) / n
        } else {
            val v = epubView()
            settled(v)
            t = SystemClock.elapsedRealtimeNanos()
            repeat(turns) { onActivity { v.turn(1) }; settled(v, "turn") }
            out["epub_turn_settled_avg_ms"] = ms(t) / turns
        }
        val json = out.entries.joinToString(",\n  ", "{\n  ", "\n}\n") { (k, x) -> "\"$k\": ${"%.1f".format(java.util.Locale.ROOT, x)}" }
        Log.i("LecturasPerf", json)
        DeviceState.outputDir()?.let { File(it, "android-perf.json").writeText(json) }
    }
}
