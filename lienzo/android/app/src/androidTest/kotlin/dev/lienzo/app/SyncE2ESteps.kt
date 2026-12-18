package dev.lienzo.app

import android.view.KeyEvent
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lienzo.app.sync.SyncServices
import dev.lienzo.core.Actor
import dev.lienzo.core.ItemPatch
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.Writer
import dev.lienzo.core.addNote
import dev.lienzo.core.connect
import dev.lienzo.core.createBoard
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.editItem
import dev.lienzo.core.moveBoard
import dev.lienzo.core.restoreTrash
import dev.lienzo.core.trashEntryForEntity
import dev.mochila.sync.e2e.SyncE2EDriver
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Device side of the same-network simulator harness (`make -C sync e2e APP=lienzo`, sync/e2e/README.md): one long
 * session that runs the orchestrator's steps on a throwaway library (files/mochila-e2e/library) through the shared
 * [SyncE2EDriver]. Started by `am instrument -e class dev.lienzo.app.SyncE2ESteps#session -e mochilaE2E 1`; in an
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

        /**
         * The «Dispositivos» tab (bottom bar or navigation rail). The tab keeps its last sync screen (pairing, a device),
         * so system back returns to the device list, as the user would (MainScreen's BackHandler).
         */
        override fun openDevices() {
            press("nav.devices")
            repeat(3) {
                if (exists("sync.pair") || exists("sync.enable")) return
                instrumentation.sendKeyDownUpSync(KeyEvent.KEYCODE_BACK)
                composeRule.waitForIdle()
            }
            if (!exists("sync.pair") && !exists("sync.enable")) throw StepFailure("«Mis dispositivos» did not appear")
        }

        override fun launch() {
            LibraryConfig.overrideRoot = libraryRoot
            LibraryConfig.networkEnabled = false  // link previews only; sync follows its own consent
            SyncServices.libraryChanged()  // Application.onCreate read consent before the override
            scenario = ActivityScenario.launch(MainActivity::class.java)
        }

        override fun finish() {
            scenario?.close()
            LibraryConfig.overrideRoot = null
            LibraryConfig.networkEnabled = true
        }

        // A second connection on the app's library, as the user (each operation one batch, like the app's edits).
        override fun apply(op: List<String>) {
            val store = LienzoStore(LibraryLocation(libraryRoot))
            try {
                store.write(Actor.USER, "e2e") { LienzoE2EOps.apply(it, op) }
            } finally {
                store.close()
            }
        }
    }

    @Test
    fun session() = driver.run()
}

/** The `lienzo …` CLI subset the e2e scenarios use (sync/e2e/orchestrator.py `seeds`/`edits`), on the Kotlin core. */
object LienzoE2EOps {
    fun apply(w: Writer, op: List<String>) {
        val store = w.store
        fun arg(name: String) = op.indexOf(name).takeIf { it >= 0 }?.let { op.getOrNull(it + 1) }
        fun board(title: String) = store.boards().firstOrNull { it.title == title }?.id
            ?: throw SyncE2EDriver.StepFailure("no board «$title»")
        // "<board>#<card text prefix>"
        fun card(ref: String): String {
            val (b, prefix) = ref.split("#", limit = 2).let { it[0] to it.getOrElse(1) { "" } }
            return store.items(board(b)).firstOrNull { (it.content.text ?: "").startsWith(prefix) }?.id
                ?: throw SyncE2EDriver.StepFailure("no card «$ref»")
        }
        when {
            op.size >= 3 && op[0] == "board" && op[1] == "new" -> w.createBoard(op[2], arg("--parent")?.let(::board))
            op.size >= 4 && op[0] == "add" && op[1] == "note" -> w.addNote(board(op[2]), op[3])
            op.size >= 2 && op[0] == "edit" -> w.editItem(card(op[1]), ItemPatch(text = arg("--text")))
            op.size >= 3 && op[0] == "connect" -> w.connect(card(op[1]), card(op[2]), label = arg("--label"))
            op.size >= 2 && op[0] == "mv" -> w.moveBoard(board(op[1]), arg("--parent")?.let(::board))
            op.size >= 3 && op[0] == "board" && op[1] == "rm" -> w.deleteBoard(board(op[2]))
            // `trash restore <deleted board or card id>` (orchestrator trash_scenario reads the ID from the copied DB)
            op.size >= 3 && op[0] == "trash" && op[1] == "restore" -> w.restoreTrash(
                store.trashEntryForEntity(op[2])?.id
                    ?: throw SyncE2EDriver.StepFailure("no restorable trash entry ${op[2]}"))
            else -> throw SyncE2EDriver.StepFailure("unsupported operation ${op.joinToString(" ")}")
        }
    }
}
