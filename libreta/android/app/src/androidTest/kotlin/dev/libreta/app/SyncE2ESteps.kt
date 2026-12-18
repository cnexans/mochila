package dev.libreta.app

import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.app.sync.SyncServices
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.LibretaStore
import dev.libreta.core.OperationLog
import dev.libreta.core.Rect
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.allFolders
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.moveFolder
import dev.libreta.core.moveNotebook
import dev.libreta.core.restoreFolder
import dev.libreta.core.restoreNotebook
import dev.libreta.core.trash
import dev.libreta.core.trashFolder
import dev.libreta.core.trashNotebook
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import dev.mochila.sync.e2e.SyncE2EDriver
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.random.Random

/**
 * Device side of the same-network simulator harness (`make -C sync e2e APP=libreta`, sync/e2e/README.md): one long
 * session that runs the orchestrator's steps on a throwaway library (files/mochila-e2e/library) through the shared
 * [SyncE2EDriver]. Started by `am instrument -e class dev.libreta.app.SyncE2ESteps#session -e mochilaE2E 1`; in an
 * ordinary connectedCheck it does nothing and passes.
 */
@RunWith(AndroidJUnit4::class)
class SyncE2ESteps {
    /** Finds the launched activity's Compose tree: the steps press the sync screens' own controls. */
    @get:Rule
    val composeRule = createEmptyComposeRule()

    private val driver = object : SyncE2EDriver() {
        private var scenario: ActivityScenario<MainActivity>? = null

        override fun service() = SyncServices.service()
        override fun decodeQr(text: String) = SyncServices.decodeQr(text)
        override val compose get() = composeRule

        /** «Mis dispositivos» in the library drawer (opened with «Menú de la biblioteca» unless it is permanent). */
        override fun openDevices() {
            val menu = composeRule.onAllNodes(hasContentDescription("Menú de la biblioteca"))
            if (menu.fetchSemanticsNodes().isNotEmpty()) {
                menu[0].performClick()
                composeRule.waitForIdle()
            }
            press("drawer.devices")
        }

        override fun launch() {
            LibraryConfig.overrideRoot = libraryRoot
            LibraryConfig.ephemeralSettings = true
            SyncServices.libraryChanged()  // Application.onCreate read consent before the override
            scenario = ActivityScenario.launch(MainActivity::class.java)
        }

        override fun finish() {
            scenario?.close()
            LibraryConfig.overrideRoot = null
            LibraryConfig.ephemeralSettings = false
        }

        // In the app's process, on its store thread, as the app's own writes. The library list only reloads on its own
        // writes and on received revisions, so the op tells it (otherwise «Todas las libretas» stays stale).
        override fun apply(op: List<String>) {
            runBlocking(Libraries.dispatcher) { LibretaE2EOps.apply(Libraries.store(context), op) }
            SyncServices.notifyExternalWrite()
        }
    }

    @Test
    fun session() = driver.run()
}

/**
 * The `libreta new|mv|rm|restore …` subset the e2e scenarios use (sync/e2e/orchestrator.py `seeds`, `edits` and
 * `libreta_folder_scenario`), on the Kotlin core.
 */
object LibretaE2EOps {
    fun apply(store: LibretaStore, op: List<String>) {
        fun arg(name: String) = op.indexOf(name).takeIf { it >= 0 }?.let { op.getOrNull(it + 1) }
        fun notebookOrNull(title: String) = store.notebooks().firstOrNull { it.notebook.title == title }?.notebook?.id
        fun notebook(title: String) = notebookOrNull(title) ?: throw SyncE2EDriver.StepFailure("no notebook «$title»")
        fun folder(title: String) = store.allFolders().firstOrNull { it.title == title }?.id
            ?: throw SyncE2EDriver.StepFailure("no folder «$title»")
        when (op.getOrNull(0)) {
            "mv" -> {
                val dest = if ("--root" in op) null else folder(arg("--folder") ?: throw SyncE2EDriver.StepFailure("mv needs --folder or --root"))
                notebookOrNull(op[1])?.let { store.moveNotebook(it, dest) } ?: store.moveFolder(folder(op[1]), dest)
                return
            }
            "rm" -> {
                notebookOrNull(op[1])?.let { store.trashNotebook(it) } ?: store.trashFolder(folder(op[1]))
                return
            }
            "restore" -> {
                val trash = store.trash()
                trash.notebooks.firstOrNull { it.title == op[1] || it.id == op[1] }?.let { store.restoreNotebook(it.id); return }
                trash.folders.firstOrNull { it.title == op[1] || it.id == op[1] }?.let { store.restoreFolder(it.id); return }
                throw SyncE2EDriver.StepFailure("nothing named «${op[1]}» in the Papelera")
            }
        }
        require(op.size >= 3 && op[0] == "new") { "unsupported operation $op" }
        when (op[1]) {
            "folder" -> store.createFolder(op[2], arg("--parent")?.let { folder(it) })
            "notebook" -> {
                val id = store.createNotebook(op[2], arg("--folder")?.let { folder(it) }).id
                val extra = (arg("--pages")?.toInt() ?: 1) - 1
                if (extra > 0) OperationLog(store, id, "e2e").let { log -> repeat(extra) { log.addPage() } }
            }
            "page" -> OperationLog(store, notebook(op[2]), "e2e").addPage()
            "text" -> {
                val id = notebook(op[2])
                OperationLog(store, id, "e2e").addElements(
                    listOf(ElementContent.Text(TextData(Rect(72.0, 72.0, 300.0, 100.0), op[3]))), store.pages(id).last().id)
            }
            "stroke" -> {
                val id = notebook(op[2])
                val random = Random(arg("--seed")?.toLong() ?: 1L)
                val points = (0 until 12).map { i -> StrokePoint(100.0 + i * 8, 200.0 + random.nextDouble() * 40, time = i * 16.0) }
                OperationLog(store, id, "e2e").addElements(
                    listOf(ElementContent.Stroke(StrokeStyle(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), StrokeBlob.encode(points))),
                    store.pages(id).last().id)
            }
            else -> throw SyncE2EDriver.StepFailure("unsupported operation ${op.joinToString(" ")}")
        }
    }
}
