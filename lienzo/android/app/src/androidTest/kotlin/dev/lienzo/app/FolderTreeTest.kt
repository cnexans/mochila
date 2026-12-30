package dev.lienzo.app

import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lienzo.core.Board
import dev.lienzo.core.Folder
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.lienzo.core.createFolder
import dev.lienzo.core.folder
import dev.lienzo.core.folders
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Folders in the board tree of the drawer (docs/SPEC.md «Folders», «Apps»): «Nueva carpeta», «Nuevo tablero» in a
 * folder, «Mover a…» into a folder and back to the root, destinations that would make a cycle disabled, and
 * «Eliminar carpeta…» with its counts, undone from the snackbar. Checked against the library through a second
 * connection.
 */
@RunWith(AndroidJUnit4::class)
class FolderTreeTest {
    private lateinit var principal: Board
    private lateinit var hijo: Board
    private lateinit var notas: Board
    private lateinit var proyectos: Folder
    private lateinit var sub: Folder
    private lateinit var enSub: Board

    @get:Rule(order = 0)
    val lib = TestLibrary { w ->
        principal = w.createBoard("Principal").board
        hijo = w.createBoard("Hijo", principal.id).board
        notas = w.createBoard("Notas").board
        proyectos = w.createFolder("Proyectos")
        sub = w.createFolder("Sub", proyectos.id)
        enSub = w.createBoard("En sub", folderId = sub.id).board
        w.addItem(enSub.id, NewItem.note("una nota"))
    }

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<MainActivity>()

    /** A node of the drawer's tree (the "Tableros" tab composes another tree with the same tags). */
    private fun inDrawer(tag: String): SemanticsNodeInteraction =
        compose.onNode(hasTestTag(tag) and hasAnyAncestor(hasTestTag("drawer")))

    private fun waitFor(tag: String, inDrawer: Boolean = false) = compose.waitUntil(10_000) {
        val m = if (inDrawer) hasTestTag(tag) and hasAnyAncestor(hasTestTag("drawer")) else hasTestTag(tag)
        compose.onAllNodes(m).fetchSemanticsNodes().isNotEmpty()
    }

    private fun openDrawer() {
        waitFor("topbar.menu")
        compose.onNodeWithTag("topbar.menu").performClick()
        waitFor("boardTree.folder.${proyectos.id}", inDrawer = true)
    }

    private fun longPress(tag: String, menuItem: String) {
        waitFor(tag, inDrawer = true)
        inDrawer(tag).performTouchInput { longClick() }
        waitFor(menuItem)
        compose.onNodeWithTag(menuItem).performClick()
    }

    private fun prompt(text: String) {
        waitFor("prompt.field")
        compose.onNodeWithTag("prompt.field").performTextInput(text)
        compose.onNodeWithTag("prompt.confirm").performClick()
    }

    private fun moveTo(destination: String) {
        waitFor("moveTo.sheet")
        compose.onNodeWithTag("moveTo.sheet").assertIsDisplayed()
        compose.onNodeWithTag(destination).assertIsEnabled().performClick()
    }

    @Test
    fun createsAFolderAndABoardInsideIt() {
        openDrawer()
        inDrawer("tree.newFolder").performClick()
        prompt("Ideas")
        val ideas = lib.eventually(what = "folder") { s -> s.folders().firstOrNull { it.title == "Ideas" } }
        assertNull("at the root", ideas.parentId)
        waitFor("boardTree.folder.${ideas.id}", inDrawer = true)

        // «Nueva carpeta» inside a folder.
        longPress("boardTree.folder.${ideas.id}", "folderMenu.newFolder")
        prompt("Más")
        lib.eventually(what = "subfolder") { s -> s.folders().firstOrNull { it.title == "Más" && it.parentId == ideas.id } }

        // «Nuevo tablero» inside a folder: a top-level board in it, with no board card anywhere.
        longPress("boardTree.folder.${ideas.id}", "folderMenu.newBoard")
        prompt("Borrador")
        val board = lib.eventually(what = "board in folder") { s -> s.boards().firstOrNull { it.title == "Borrador" } }
        assertEquals(ideas.id, board.folderId)
        assertNull(board.parentId)
        waitFor("boardTree.${board.id}", inDrawer = true)
    }

    @Test
    fun movesABoardIntoAFolderAndBackToTheRoot() {
        openDrawer()
        longPress("boardTree.${notas.id}", "boardMenu.moveTo")
        moveTo("moveTo.destination.${sub.id}")
        lib.eventually(what = "in Sub") { s -> s.board(notas.id)?.takeIf { it.folderId == sub.id } }

        // A sub-board goes to a folder too: its board card leaves the parent.
        longPress("boardTree.${hijo.id}", "boardMenu.moveTo")
        moveTo("moveTo.destination.${proyectos.id}")
        lib.eventually(what = "Hijo in Proyectos") { s -> s.board(hijo.id)?.takeIf { it.parentId == null && it.folderId == proyectos.id } }
        assertEquals(0, lib.items(principal.id).size)

        longPress("boardTree.${notas.id}", "boardMenu.moveTo")
        moveTo("moveTo.destination.root")
        lib.eventually(what = "at the root") { s -> s.board(notas.id)?.takeIf { it.folderId == null && it.parentId == null } }
    }

    @Test
    fun destinationsThatWouldBeACycleAreDisabled() {
        openDrawer()
        // A folder: itself and the folders inside it, and every board.
        longPress("boardTree.folder.${proyectos.id}", "folderMenu.moveTo")
        waitFor("moveTo.sheet")
        compose.onNodeWithTag("moveTo.destination.root").assertIsEnabled()
        compose.onNodeWithTag("moveTo.destination.${proyectos.id}").assertIsNotEnabled()
        compose.onNodeWithTag("moveTo.destination.${sub.id}").assertIsNotEnabled()
        compose.onNodeWithTag("moveTo.destination.${notas.id}").assertIsNotEnabled()
        // Tapping a disabled destination changes nothing.
        compose.onNodeWithTag("moveTo.destination.${sub.id}").performClick()
        compose.onNodeWithTag("moveTo.sheet").assertIsDisplayed()
        compose.onNodeWithTag("moveTo.cancel").performClick()
        assertNull(lib.store.folder(proyectos.id)?.parentId)

        // A board: itself and its sub-boards; folders and other boards are fine.
        longPress("boardTree.${principal.id}", "boardMenu.moveTo")
        waitFor("moveTo.sheet")
        compose.onNodeWithTag("moveTo.destination.${principal.id}").assertIsNotEnabled()
        compose.onNodeWithTag("moveTo.destination.${hijo.id}").assertIsNotEnabled()
        compose.onNodeWithTag("moveTo.destination.${sub.id}").assertIsEnabled()
        compose.onNodeWithTag("moveTo.destination.${notas.id}").assertIsEnabled()
        compose.onNodeWithTag("moveTo.cancel").performClick()
    }

    @Test
    fun deletesAFolderWithEverythingInsideAndUndoes() {
        openDrawer()
        longPress("boardTree.folder.${proyectos.id}", "folderMenu.delete")
        // Proyectos and Sub, «En sub» and its note.
        waitFor("confirm.ok")
        compose.onNodeWithText("Se eliminarán 2 carpetas, 1 tablero y 1 tarjeta", substring = true).assertIsDisplayed()
        compose.onNodeWithTag("confirm.ok").performClick()
        lib.eventually(what = "deleted") { s -> if (s.folder(proyectos.id) == null && s.folder(sub.id) == null && s.board(enSub.id) == null) true else null }

        // One undo brings everything back («Deshacer» of the overflow menu, once the drawer is closed).
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("topbar.more")
        compose.onNodeWithTag("topbar.more").performClick()
        waitFor("more.undo")
        compose.onNodeWithTag("more.undo").performClick()
        lib.eventually(what = "restored") { s ->
            s.board(enSub.id)?.takeIf { it.folderId == sub.id && s.folder(sub.id)?.parentId == proyectos.id && s.items(enSub.id).size == 1 }
        }
        openDrawer()
    }
}
