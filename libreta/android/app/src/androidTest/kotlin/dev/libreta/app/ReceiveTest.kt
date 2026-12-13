package dev.libreta.app

import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.view.View
import android.view.ViewGroup
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.notebookLinks
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import dev.libreta.core.receivedItems
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

/**
 * LR7 on Android (docs/SPEC.md «Receiving notes from Lecturas»): Lecturas sends an explicit `ACTION_VIEW` (package
 * `dev.libreta.app`, a `content://` URI of its `FileProvider`, type `application/vnd.libreta+json`, read grant), or the
 * user shares the file to Libreta (`ACTION_SEND`). The URI comes from another package (the test APK's
 * [LecturasTestProvider]); the archives are the conformance corpus' `archives/lecturas-*.libreta`. Each delivery goes
 * through the core's `openArchive`, opens «Notas — …» at the first appended page and shows the confirmation.
 */
@RunWith(AndroidJUnit4::class)
class ReceiveTest {
    val library = TestLibrary()
    val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val chain: RuleChain = RuleChain.outerRule(library).around(compose)

    private val vm get() = compose.activity.vm
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

    private fun deliver(intent: Intent) {
        intent.setPackage(context.packageName)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        context.startActivity(intent)
    }

    private fun view(name: String) = Intent(Intent.ACTION_VIEW).setDataAndType(LecturasTestProvider.uri(name), LecturasTestProvider.MIME)

    private fun send(name: String) = Intent(Intent.ACTION_SEND).setType(LecturasTestProvider.MIME)
        .putExtra(Intent.EXTRA_STREAM, LecturasTestProvider.uri(name))

    private fun waitMessage(text: String) =
        compose.waitUntil(15_000) { compose.onAllNodes(hasText(text, substring = true)).fetchSemanticsNodes().isNotEmpty() }

    /** The canvases in the window (one, once the editor is up). */
    private fun canvases(): List<NotebookView> {
        val found = mutableListOf<NotebookView>()
        compose.runOnUiThread {
            fun walk(v: View) {
                if (v is NotebookView && v.isAttachedToWindow) found += v
                if (v is ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
            }
            walk(compose.activity.window.decorView)
        }
        return found
    }

    /**
     * Waits until the editor shows `title` at page index `index` of `count` pages, and the canvas on screen is that
     * editor's and has that page in the middle of the view — what the user sees, not only the «Página n de N» state
     * (review round 3: the state moved to the new page while the first canvas stayed on screen at page 1).
     */
    private fun waitEditor(title: String, index: Int, count: Int) = TestLibrary.eventually(what = "editor showing page $index of $count") {
        compose.waitForIdle()
        val model = vm.editor.value ?: return@eventually null
        val s = model.state.value
        if (s.notebook.title != title || s.pages.size != count || s.currentIndex != index) return@eventually null
        val canvas = canvases().singleOrNull() ?: return@eventually null
        var shown: String? = null
        compose.runOnUiThread { if (canvas.model === model && canvas.width > 0) shown = canvas.visibleCenter()?.first }
        (shown == s.pages[index].id).takeIf { it }
    }

    @Test
    fun lr7_explicitViewIntentResolvesToLibreta() {
        val resolved = context.packageManager.resolveActivity(view("lecturas-a.libreta").setPackage(context.packageName),
                                                              PackageManager.ResolveInfoFlags.of(0))
        assertEquals(ComponentName(context, MainActivity::class.java).className, resolved?.activityInfo?.name)
        val shared = context.packageManager.resolveActivity(send("lecturas-a.libreta").setPackage(context.packageName),
                                                            PackageManager.ResolveInfoFlags.of(0))
        assertEquals(MainActivity::class.java.name, shared?.activityInfo?.name)
    }

    @Test
    fun lr7_viewAndSendFromAnotherPackageReceiveIntoOneNotebook() {
        val title = "Notas — Física universitaria, vol. 2"
        compose.waitUntil(15_000) { compose.onAllNodes(hasTestTag("library.new")).fetchSemanticsNodes().isNotEmpty() }

        // «Enviar notas» from Lecturas: explicit VIEW, the notebook is created and opens at its first page.
        deliver(view("lecturas-a.libreta"))
        waitMessage("Se creó «$title» con 2 páginas de Lecturas")
        waitEditor(title, index = 0, count = 2)
        val nb = db { library.store.notebookLinks() }.single().notebookId

        // «Compartir → Libreta» with a later package: 1 known sheet skipped, 2 appended; the open editor shows the first.
        deliver(send("lecturas-b.libreta"))
        waitMessage("Se agregaron 2 páginas de Lecturas a «$title»")
        waitEditor(title, index = 2, count = 4)

        // The same package again: nothing new, the last page.
        deliver(view("lecturas-b.libreta"))
        waitMessage("Ya estaban en «$title»: 3 páginas de Lecturas")
        waitEditor(title, index = 3, count = 4)

        assertEquals(1, db { library.store.notebooks() }.size)
        assertEquals(4, db { library.store.pages(nb) }.size)
        assertEquals(4, db { library.store.receivedItems(nb) }.size)
    }
}
