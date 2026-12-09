package dev.lienzo.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import androidx.activity.result.ActivityResultRegistry
import androidx.activity.result.contract.ActivityResultContract
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.core.app.ActivityOptionsCompat
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Board
import dev.lienzo.core.Item
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoArchive
import dev.lienzo.core.NewItem
import dev.lienzo.core.Placement
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.Actor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.math.abs

/**
 * The system pickers ("Guardar .lienzo en Archivos", photos) outlive the activity that opened them: Android may
 * kill the process while the picker is in front, and the result then reaches a NEW MainActivity, restored from
 * its saved state. The board being exported and the point where photos go used to live in plain fields: the
 * export silently did nothing (leaving the picker's empty 0-byte `.lienzo` behind, which looks like a saved board)
 * and photos landed at the world origin.
 *
 * The pickers are answered through [LibraryConfig.activityResultsOverride], which outlives the activity like the
 * system's record of a pending request; [ActivityScenario.recreate] destroys the activity (saving its state) and
 * creates a new instance, as a process restart does.
 */
@RunWith(AndroidJUnit4::class)
class PickerProcessDeathTest {
    private lateinit var board: Board
    private lateinit var note: Item

    @get:Rule(order = 0)
    val lib = TestLibrary { w ->
        board = w.createBoard("Prueba").board
        // Far from the origin, so "near the visible centre" and "at (0,0)" are told apart.
        note = w.addItem(board.id, NewItem.note("Nota lejana", placement = Placement.At(3000.0, 2000.0)))
    }

    @get:Rule(order = 1)
    val compose = createEmptyComposeRule()

    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    /** Records launched requests instead of starting the system pickers; the test answers them. */
    private class Pickers : ActivityResultRegistry() {
        val launched = ArrayList<Pair<Int, Any?>>()

        override fun <I, O> onLaunch(requestCode: Int, contract: ActivityResultContract<I, O>, input: I, options: ActivityOptionsCompat?) {
            synchronized(launched) { launched += requestCode to input }
        }

        fun last(): Pair<Int, Any?> = synchronized(launched) { launched.last() }
    }

    private val pickers = Pickers()

    @Before
    fun answerPickersInTheTest() {
        LibraryConfig.activityResultsOverride = pickers
    }

    private fun launch(): ActivityScenario<MainActivity> {
        val scenario = ActivityScenario.launch(MainActivity::class.java)
        compose.waitUntil(15_000) { compose.onAllNodes(hasTestTag("card.${note.id}")).fetchSemanticsNodes().isNotEmpty() }
        return scenario
    }

    private fun answer(requestCode: Int, data: Intent) {
        instrumentation.runOnMainSync { pickers.dispatchResult(requestCode, Activity.RESULT_OK, data) }
    }

    private fun saveToFiles(): Int {
        compose.onNodeWithTag("topbar.more").performClick()
        compose.onNodeWithTag("more.save").performClick()
        compose.waitUntil(5_000) { synchronized(pickers.launched) { pickers.launched.any { it.second == "Prueba.lienzo" } } }
        return pickers.last().first
    }

    private fun waitForMessage(prefix: String) {
        compose.waitUntil(10_000) { compose.onAllNodes(hasText(prefix, substring = true)).fetchSemanticsNodes().isNotEmpty() }
    }

    /** The document the picker created (empty, as DocumentsUI leaves it until the app writes it). */
    private fun pickedDocument(): File = File(lib.dir, "Prueba.lienzo").apply { writeBytes(ByteArray(0)) }

    @Test
    fun exportPickedAfterTheActivityWasRecreatedIsWritten() {
        launch().use { scenario ->
            val request = saveToFiles()
            scenario.recreate()
            val doc = pickedDocument()
            answer(request, Intent().setData(Uri.fromFile(doc)))
            waitForMessage("Exportado")
            val archive = LienzoArchive.decode(doc.readBytes())
            assertEquals("Prueba", archive.boards.single { it.id == archive.root }.title)
            assertEquals(listOf("Nota lejana"), archive.items.map { it.content.text })
        }
    }

    @Test
    fun exportThatFailsDeletesTheEmptyDocument() {
        launch().use { scenario ->
            val request = saveToFiles()
            // The board goes away while the picker is open (e.g. undone from another window).
            lib.store.write(Actor.USER, "borrar") { it.deleteBoard(board.id) }
            scenario.recreate()
            val doc = pickedDocument()
            answer(request, Intent().setData(Uri.fromFile(doc)))
            waitForMessage("No se pudo exportar")
            compose.waitUntil(5_000) { !doc.exists() }
        }
    }

    @Test
    fun exportWhoseBoardIsUnknownDeletesTheDocumentAndSaysSo() {
        val request = launch().use { saveToFiles() }
        // The activity finished (its saved state is gone); a new one gets the picker's answer.
        launch().use {
            val doc = pickedDocument()
            answer(request, Intent().setData(Uri.fromFile(doc)))
            waitForMessage("no se sabe qué tablero guardar")
            compose.waitUntil(5_000) { !doc.exists() }
        }
        assertFalse(File(lib.dir, "Prueba.lienzo").exists())
    }

    @Test
    fun photosPickedAfterTheActivityWasRecreatedGoToTheVisibleCentre() {
        launch().use { scenario ->
            compose.onNodeWithTag("fab.newCard").performClick()
            compose.onNodeWithTag("newCard.image").performClick()
            compose.waitUntil(5_000) { synchronized(pickers.launched) { pickers.launched.isNotEmpty() } }
            val request = pickers.last().first
            scenario.recreate()
            val photo = TestLibrary.pngFile("recogida.png", 60, 40)
            answer(request, Intent().setData(Uri.fromFile(photo)))
            val image = lib.eventually(what = "image card") { s -> s.items(board.id).firstOrNull { it.kind == ItemKind.IMAGE } }
            // Next to the note the screen was showing, not at the world origin.
            val cx = image.x + image.w / 2
            val cy = image.y + (image.h ?: 0.0) / 2
            assertTrue("image at (${image.x}, ${image.y})", abs(cx - (note.x + note.w / 2)) < 1000 && abs(cy - 2000) < 1000)
        }
    }
}
