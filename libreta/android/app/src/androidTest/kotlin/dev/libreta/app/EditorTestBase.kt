package dev.libreta.app

import android.graphics.PointF
import android.view.View
import android.view.ViewGroup
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverSpec
import dev.libreta.core.Element
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import dev.libreta.core.pages
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Rule
import org.junit.rules.RuleChain

/** A notebook (2 blank white A4 pages) in a throwaway library, opened in the editor by [openEditor]. */
abstract class EditorTestBase {
    lateinit var notebookId: String
    val library = TestLibrary { store ->
        notebookId = store.createNotebook("Prueba", null, CoverSpec.of(CoverDesign.CLASSIC_BLUE), PaperSpec.standard(PaperTemplate.BLANK, PaperColor.WHITE, PaperSize.A4)).id
        dev.libreta.core.OperationLog(store, notebookId).addPage()
    }
    val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val testName = org.junit.rules.TestName()

    /** Innermost: a failing test's screenshot and window/input state are saved while its activity is still up. */
    @get:Rule
    val chain: RuleChain = RuleChain.outerRule(library).around(compose).around(DiagnosticsOnFailure())

    val vm: AppViewModel get() = compose.activity.vm
    val model: EditorModel get() = vm.editor.value ?: error("no editor")
    val pageIds: List<String> get() = model.state.value.pages.map { it.id }

    fun openEditor(pageId: String? = null): NotebookView {
        compose.runOnUiThread { vm.openNotebook(notebookId, pageId) }
        val view = try {
            eventually(what = "the editor") {
                view()?.takeIf { v ->
                    var ok = false
                    ui { ok = v.width > 0 && v.model.state.value.pages.isNotEmpty() && v.model.scene(v.model.state.value.pages[0].id) != null }
                    ok
                }
            }.also { compose.waitForIdle() }
        } catch (e: AssertionError) {
            val v = view()
            throw AssertionError(
                "editor not ready: screen=${vm.screen.value} editor=${vm.editor.value} view=$v width=${v?.width} " +
                    "pages=${vm.editor.value?.state?.value?.pages?.size}", e,
            )
        }
        // Injected pen and finger events must reach this window (DeviceState: on a cold emulator another window can
        // be in the way); proven with a harmless probe before the test injects anything.
        DeviceState.ensureInputReaches(compose.activity, view, ::ui, javaClass.simpleName + "." + testName.methodName)
        return view
    }

    fun view(): NotebookView? {
        var found: NotebookView? = null
        compose.runOnUiThread {
            fun walk(v: View) {
                if (v is NotebookView) found = v
                if (v is ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
            }
            walk(compose.activity.window.decorView)
        }
        return found
    }

    /** Screen pixel of a page point. */
    fun screen(pageId: String, x: Double, y: Double): PointF {
        val v = view()!!
        var p = PointF()
        compose.runOnUiThread {
            val loc = IntArray(2)
            v.getLocationOnScreen(loc)
            val q = v.pageToScreen(pageId, x, y)
            p = PointF(q.x + loc[0], q.y + loc[1])
        }
        return p
    }

    fun elements(pageId: String): List<Element> = runBlocking { withContext(Libraries.dispatcher) { library.store.elements(pageId) } }

    fun storePages() = runBlocking { withContext(Libraries.dispatcher) { library.store.pages(notebookId) } }

    fun waitElements(pageId: String, count: Int, what: String = "$count elements"): List<Element> =
        eventually(what = what) { elements(pageId).takeIf { it.size == count } }

    fun ui(block: () -> Unit) = compose.runOnUiThread(block)

    /**
     * Polls `check` until non-null, letting Compose run between polls (under the test rule, frames and recomposition
     * only happen while the test waits for idle).
     */
    fun <T : Any> eventually(timeoutMs: Long = 15_000, what: String = "condition", check: () -> T?): T {
        val end = android.os.SystemClock.uptimeMillis() + timeoutMs
        var last: Throwable? = null
        while (android.os.SystemClock.uptimeMillis() < end) {
            compose.waitForIdle()
            try {
                check()?.let { return it }
            } catch (e: Throwable) {
                last = e
            }
            Thread.sleep(40)
        }
        throw AssertionError("timed out waiting for $what", last)
    }

    /** Waits for queued store work and for the main thread. */
    fun settle() {
        runBlocking { model.idle() }
        compose.waitForIdle()
    }

    /** A stroke with the pen across a page (page points). */
    fun penLine(pageId: String, x0: Double, y0: Double, x1: Double, y1: Double, button: Boolean = false, tool: Int = android.view.MotionEvent.TOOL_TYPE_STYLUS) =
        Stylus.stroke(Stylus.line(screen(pageId, x0, y0), screen(pageId, x1, y1)), tool = tool, button = button)
}
