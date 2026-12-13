package dev.lecturas.app

import android.app.Activity
import android.content.Intent
import android.graphics.PointF
import android.graphics.RectF
import android.os.SystemClock
import android.view.View
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import dev.lecturas.core.Book
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.ImportStatus
import dev.lecturas.core.Importer
import dev.lecturas.core.Library
import dev.lecturas.core.TextState
import dev.lecturas.core.requireBook
import org.junit.After
import org.junit.Before
import org.junit.Rule
import java.io.File

/**
 * Every instrumented test runs against its own throwaway library (a fresh directory under the app's cache, never the
 * real `files/lecturas`) and with the device prefs (tool, view…) cleared. Test books come from the synthetic corpus
 * (`conformance/`, packaged as androidTest assets), never from real user files.
 */
abstract class LecturasTestBase {
    @get:Rule
    val compose = createEmptyComposeRule()

    @get:Rule
    val diagnostics = DiagnosticsOnFailure()

    protected val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    protected val app get() = instrumentation.targetContext.applicationContext as LecturasApp
    protected lateinit var home: File
    protected var scenario: ActivityScenario<MainActivity>? = null
    protected val lib: Library get() = LecturasApp.library(app)

    @Before
    fun setUpLibrary() {
        home = File(app.cacheDir, "test-home-" + System.nanoTime()).apply { mkdirs() }
        LecturasApp.prefs(app).edit().clear().commit()
        LecturasApp.useHome(home)
    }

    @After
    fun tearDownLibrary() {
        runCatching { scenario?.close() }
        LecturasApp.useHome(null)
        home.deleteRecursively()
        File(app.cacheDir, "share").deleteRecursively()
    }

    /** An asset of the conformance corpus copied to `cache/share/<name>` (where the app's FileProvider serves from). */
    protected fun corpusFile(path: String, name: String = path.substringAfterLast('/')): File {
        val out = File(app.cacheDir, "share/$name").apply { parentFile?.mkdirs() }
        instrumentation.context.assets.open(path).use { i -> out.outputStream().use { i.copyTo(it) } }
        return out
    }

    /** Imports a corpus file straight through the core (the UI import path has its own test). */
    protected fun importBook(path: String, waitForText: Boolean = true): Book {
        val f = corpusFile(path)
        val r = Importer.run(lib, listOf(f), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        check(r.status == ImportStatus.ADDED) { "import of $path: ${r.label}" }
        val id = r.book!!.id
        if (waitForText) waitUntil("text of $path indexed", 60_000) {
            LecturasApp.startIndexing(app)
            lib.requireBook(id).textState.let { it == TextState.DONE || it == TextState.NONE }
        }
        return lib.requireBook(id)
    }

    protected fun launch(intent: Intent? = null): ActivityScenario<MainActivity> {
        val s = if (intent == null) ActivityScenario.launch(MainActivity::class.java) else ActivityScenario.launch<MainActivity>(intent)
        scenario = s
        instrumentation.waitForIdleSync()
        return s
    }

    protected fun waitUntil(what: String, timeoutMs: Long = 15_000, cond: () -> Boolean) {
        val end = SystemClock.uptimeMillis() + timeoutMs
        while (SystemClock.uptimeMillis() < end) {
            if (runCatching(cond).getOrDefault(false)) return
            // Under the Compose test rule the app's recompositions wait for the test to sync with Compose: a condition on
            // views alone (`view("sheet-canvas")`) would never let a pending recomposition run. Sync on every poll.
            runCatching { compose.onAllNodes(androidx.compose.ui.test.isRoot()).fetchSemanticsNodes() }
            instrumentation.waitForIdleSync()
            SystemClock.sleep(100)
        }
        throw AssertionError("timed out waiting for $what")
    }

    protected fun hasText(text: String) = compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
    protected fun hasTag(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    protected fun <T> onActivity(block: (MainActivity) -> T): T {
        var out: Any? = null
        scenario!!.onActivity { out = block(it) }
        @Suppress("UNCHECKED_CAST")
        return out as T
    }

    /** The view with `tag` (the reader's page views are tagged «pdf-view» / «epub-view»). */
    protected fun view(tag: String): View = onActivity { a ->
        a.window.decorView.findViewWithTag<View>(tag)
            // Dialog windows too (the sticky card).
            ?: android.view.inspector.WindowInspector.getGlobalWindowViews().firstNotNullOfOrNull { it.findViewWithTag<View>(tag) }
    } ?: throw AssertionError("no view tagged $tag")

    /** A point of a PDF page (page points) on the screen. */
    protected fun screenPoint(page: Int, x: Double, y: Double): PointF = onActivity {
        val v = it.window.decorView.findViewWithTag<PdfReaderView>("pdf-view")
        val loc = IntArray(2)
        v.getLocationOnScreen(loc)
        val m = v.pageMatrix(page)
        val pts = floatArrayOf(x.toFloat(), y.toFloat())
        m.mapPoints(pts)
        PointF(loc[0] + pts[0], loc[1] + pts[1])
    }

    protected fun viewRect(v: View): RectF = onActivity {
        val loc = IntArray(2)
        v.getLocationOnScreen(loc)
        RectF(loc[0].toFloat(), loc[1].toFloat(), (loc[0] + v.width).toFloat(), (loc[1] + v.height).toFloat())
    }

    protected fun ensureInput(v: View, name: String) {
        val act = onActivity<Activity> { it }
        DeviceState.ensureInputReaches(act, v, { r -> scenario!!.onActivity { r() } }, name)
    }

    /** The reader model on screen (the last one opened). */
    protected fun reader(): ReaderModel = ReaderModel.lastForTests?.get() ?: throw AssertionError("no reader open")

    /**
     * Taps a reader action by its tag: in the top bar on wide screens, in «⋯» on compact widths (D23: Buscar, Marcar
     * página and Enviar página live there on phones).
     */
    protected fun action(tag: String) {
        if (!hasTag(tag)) {
            compose.onAllNodesWithTag("mas-opciones")[0].performClick()
            waitUntil("$tag in the menu") { hasTag(tag) }
        }
        compose.onAllNodesWithTag(tag)[0].performClick()
    }

    /** Opens the only book of the library from the Focus carousel («Leer» / «Seguir en …»). */
    protected fun openFromFocus() {
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        waitUntil("the read button") { hasText("Leer") || hasText("Seguir en") || hasText("Seguir leyendo") }
        val label = when { hasText("Leer") -> "Leer"; hasText("Seguir en") -> "Seguir en"; else -> "Seguir leyendo" }
        compose.onAllNodesWithText(label, substring = true)[0].performClick()
        waitUntil("the reader", 20_000) { hasTag("page-area") }
    }
}
