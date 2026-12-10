package dev.libreta.app

import android.graphics.PointF
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.FrameMetrics
import android.view.Window
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.PageBackground
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperSpec
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.addElements
import dev.libreta.core.createNotebook
import dev.libreta.core.insertPages
import dev.libreta.core.pages
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.Collections
import kotlin.math.cos
import kotlin.math.sin

/**
 * CA12 on Android, informational (`make perf-android`; skipped by `make e2e-android`): frame times while a page with
 * 2000 strokes is panned and zoomed with two fingers (budget p95 ≤ 33 ms), frame times while the pen writes (wet
 * ink), and the time to open a 300-page notebook (budget < 1 s). Numbers go to logcat and to `perf-android.json` in
 * the additional test output, with the emulator's renderer (`libreta.gpu`: `make perf-android` boots it with the Mac's
 * GPU, `-gpu host`; the software renderer of e2e-android is several times slower). The window's frame times are
 * capped by the emulator's 60 Hz display (one frame ≈ 17 ms); the pen's wet ink itself goes through the front buffer,
 * outside these frames. The test never fails on a budget.
 */
@RunWith(AndroidJUnit4::class)
class PerfTest : EditorTestBase() {
    @Before
    fun onlyWhenAsked() {
        assumeTrue(
            "performance probe: run with make perf-android (instrumentation argument libreta.perf=1)",
            InstrumentationRegistry.getArguments().getString("libreta.perf") == "1",
        )
    }

    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

    /** Frame durations (ms) of the editor's window while `body` runs. */
    private fun frames(body: () -> Unit): List<Double> {
        val out = Collections.synchronizedList(ArrayList<Double>())
        val thread = HandlerThread("frame-metrics").apply { start() }
        val listener = Window.OnFrameMetricsAvailableListener { _, metrics, _ ->
            if (metrics.getMetric(FrameMetrics.FIRST_DRAW_FRAME) == 0L) out += metrics.getMetric(FrameMetrics.TOTAL_DURATION) / 1e6
        }
        ui { compose.activity.window.addOnFrameMetricsAvailableListener(listener, Handler(thread.looper)) }
        try {
            body()
            SystemClock.sleep(300)
        } finally {
            ui { compose.activity.window.removeOnFrameMetricsAvailableListener(listener) }
            thread.quitSafely()
        }
        return out.toList()
    }

    private fun percentile(values: List<Double>, p: Double): Double {
        if (values.isEmpty()) return Double.NaN
        val sorted = values.sorted()
        return sorted[((sorted.size - 1) * p).toInt()]
    }

    private fun summary(name: String, values: List<Double>, budget: Double): String {
        val p50 = percentile(values, 0.5)
        val p95 = percentile(values, 0.95)
        val line = "$name: ${values.size} frames, p50 %.1f ms, p95 %.1f ms (budget p95 ≤ %.0f ms)%s".format(
            p50, p95, budget, if (p95 <= budget) "" else " — over budget (informational)",
        )
        Log.i("LibretaPerf", line)
        return "\"$name\": {\"frames\": ${values.size}, \"p50\": %.2f, \"p95\": %.2f, \"budget\": %.0f}".format(p50, p95, budget)
    }

    @Test
    fun ca12_performance() {
        // A page with 2000 strokes (short pressure strokes of every pen but the highlighter), as perf.sh writes on Mac.
        val page = db { library.store.pages(notebookId).first().id }
        db {
            val random = java.util.Random(12)
            val tools = listOf(InkTool.BALLPOINT, InkTool.FOUNTAIN, InkTool.PENCIL, InkTool.MARKER)
            val contents = (0 until 2000).map { k ->
                val x0 = 30 + random.nextDouble() * 520
                val y0 = 30 + random.nextDouble() * 760
                val a = random.nextDouble() * Math.PI * 2
                val pts = (0 until 24).map { i ->
                    val t = i / 23.0
                    StrokePoint(x0 + cos(a) * 40 * t + sin(t * 9) * 3, y0 + sin(a) * 40 * t, 0.3 + 0.6 * t, 20.0, 45.0, i * 8.0)
                }
                ElementContent.Stroke(StrokeStyle.of(tools[k % tools.size], "#1C1C1E", 1.5 + (k % 3)), StrokeBlob.encode(pts))
            }
            library.store.addElements(contents, page)
        }
        val v = openEditor()
        Thread.sleep(1500)
        compose.waitForIdle()
        var center = PointF()
        ui {
            val loc = IntArray(2)
            v.getLocationOnScreen(loc)
            center = PointF(loc[0] + v.width / 2f, loc[1] + v.height / 2f)
        }
        val pan = frames {
            repeat(6) { k ->
                val dy = if (k % 2 == 0) -300f else 300f
                Stylus.pinch(center, 300f, 300f, PointF(0f, dy), steps = 20)
            }
        }
        val zoom = frames {
            repeat(3) {
                Stylus.pinch(center, 200f, 500f, steps = 20)
                Stylus.pinch(center, 500f, 200f, steps = 20)
            }
        }
        ui { v.fitWidth() }
        compose.waitForIdle()
        val ink = frames {
            repeat(4) { k ->
                val y = center.y - 200 + k * 120
                Stylus.stroke(Stylus.line(PointF(center.x - 300, y), PointF(center.x + 300, y), steps = 40), stepMs = 8)
            }
        }

        // Opening a 300-page notebook (from the library to its first page drawn in the editor).
        val big = db {
            val nb = library.store.createNotebook("300 páginas", null)
            library.store.insertPages(nb.id, PagePosition.End, List(299) { PaperSpec.default to PageBackground.None })
            nb.id
        }
        ui { vm.closeEditor() }
        eventually(what = "library") { if (vm.screen.value is Screen.Library && view() == null) true else null }
        val start = SystemClock.elapsedRealtime()
        ui { vm.openNotebook(big) }
        eventually(timeoutMs = 30_000, what = "300-page notebook open") {
            view()?.takeIf { nv ->
                var ok = false
                ui { ok = nv.width > 0 && nv.model.notebookId == big && nv.model.state.value.pages.size == 300 && nv.model.scene(nv.model.state.value.pages[0].id) != null }
                ok
            }
        }
        val openMs = SystemClock.elapsedRealtime() - start
        Log.i("LibretaPerf", "open 300-page notebook: $openMs ms (budget < 1000 ms)")

        val json = "{" + listOf(
            summary("pan2000", pan, 33.0), summary("zoom2000", zoom, 33.0), summary("wetInk", ink, 16.7),
            "\"open300Ms\": $openMs",
            "\"gpu\": \"" + (InstrumentationRegistry.getArguments().getString("libreta.gpu") ?: "unknown") + "\"",
        ).joinToString(", ") + "}"
        DeviceState.outputDir()?.let { File(it, "perf-android.json").writeText(json + "\n") }
    }
}
