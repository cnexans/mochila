package dev.libreta.app

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.CoverDesign
import dev.libreta.core.ElementContent
import dev.libreta.core.NotebookFilter
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperTemplate
import dev.libreta.core.Rect
import dev.libreta.core.TextData
import dev.libreta.core.allFolders
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import dev.libreta.core.trash
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

/** CA1 (new notebook with the chosen cover and paper, shown in the library) and CA13 (library management, search). */
@RunWith(AndroidJUnit4::class)
class LibraryTest {
    val library = TestLibrary()
    val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val chain: RuleChain = RuleChain.outerRule(library).around(compose)

    private val vm get() = compose.activity.vm
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }
    private fun waitTag(tag: String) = compose.waitUntil(15_000) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun ca1_createNotebookWithCoverAndPaper_appearsInTheLibrary() {
        waitTag("library.new")
        compose.onNodeWithTag("library.new").performClick()
        compose.onNodeWithTag("new.notebook").performClick()
        waitTag("newNotebook.title")
        compose.onNodeWithTag("newNotebook.title").performTextInput("Física")
        compose.onNodeWithTag("cover:stripes").performScrollTo().performClick()
        compose.onNodeWithTag("template:grid-5").performScrollTo().performClick()
        compose.onNodeWithTag("paperColor:yellow").performScrollTo().performClick()
        compose.onNodeWithTag("newNotebook.create").performClick()
        // The new notebook opens in the editor.
        waitTag("canvas")
        val nb = db { library.store.notebooks() }.single().notebook
        assertEquals("Física", nb.title)
        assertEquals(CoverDesign.STRIPES, nb.cover.design)
        assertEquals(PaperTemplate.GRID_5, nb.defaultPaper.template)
        assertEquals(PaperColor.YELLOW, nb.defaultPaper.color)
        assertEquals(PaperTemplate.GRID_5, db { library.store.pages(nb.id) }.single().paper.template)
        compose.onNodeWithTag("editor.back").performClick()
        waitTag("notebook:Física")
        compose.onNodeWithTag("notebook:Física").assertIsDisplayed()
    }

    @Test
    fun ca13_foldersMoveRenameDuplicateFavoritesTrashRestoreSearch() {
        val nb = db { library.store.createNotebook("Química") }
        db {
            val log = dev.libreta.core.OperationLog(library.store, nb.id)
            val page = library.store.pages(nb.id)[0]
            log.addElements(listOf(ElementContent.Text(TextData.of(Rect(72.0, 72.0, 200.0, 40.0), "La **entalpía** de formación"))), page.id)
        }
        compose.runOnUiThread { vm.refresh() }
        waitTag("notebook:Química")

        // Folder.
        compose.onNodeWithTag("library.new").performClick()
        compose.onNodeWithTag("new.folder").performClick()
        compose.onNodeWithTag("dialog.input").performTextReplacement("Ciencias")
        compose.onNodeWithTag("dialog.confirm").performClick()
        waitTag("folder:Ciencias")
        val folder = db { library.store.allFolders() }.single()

        // Rename through the card menu.
        compose.onNodeWithTag("notebookMenu:Química").performClick()
        compose.onNodeWithTag("menu.rename").performClick()
        compose.onNodeWithTag("dialog.input").performTextReplacement("Química orgánica")
        compose.onNodeWithTag("dialog.confirm").performClick()
        waitTag("notebook:Química orgánica")

        // Move into the folder.
        compose.onNodeWithTag("notebookMenu:Química orgánica").performClick()
        compose.onNodeWithTag("menu.move").performClick()
        compose.onNodeWithTag("pick:Ciencias").performClick()
        compose.waitUntil(10_000) { db { library.store.notebooks(NotebookFilter.InFolder(folder.id)) }.size == 1 }

        // Duplicate, favorite.
        compose.onNodeWithTag("notebookMenu:Química orgánica").performClick()
        compose.onNodeWithTag("menu.duplicate").performClick()
        compose.waitUntil(10_000) { db { library.store.notebooks() }.size == 2 }
        compose.onAllNodes(hasTestTag("notebookMenu:Química orgánica"))[0].performClick()
        compose.onNodeWithTag("menu.favorite").performClick()
        compose.waitUntil(10_000) { db { library.store.notebooks(NotebookFilter.Favorites) }.size == 1 }

        // Trash and restore.
        val victim = db { library.store.notebooks() }.first { !it.notebook.favorite }.notebook
        compose.runOnUiThread { vm.trashNotebook(victim.id) }
        compose.waitUntil(10_000) { db { library.store.trash() }.notebooks.size == 1 }
        compose.runOnUiThread { vm.show(LibraryFilter.Trash) }
        waitTag("trash.list")
        compose.onNodeWithTag("restore:Libreta «${victim.title}»").performClick()
        compose.waitUntil(10_000) { db { library.store.trash() }.notebooks.isEmpty() && db { library.store.notebooks() }.size == 2 }

        // Search: titles and typed text.
        compose.runOnUiThread { vm.show(LibraryFilter.All) }
        compose.onNodeWithTag("library.searchButton").performClick()
        compose.onNodeWithTag("library.search").performTextInput("entalpía")
        waitTag("search.results")
        compose.waitUntil(10_000) { vm.library.value.hits.isNotEmpty() }
        assertTrue(vm.library.value.hits.all { it.pageId != null })
        compose.onNodeWithTag("library.search").performTextReplacement("orgánica")
        compose.waitUntil(10_000) { vm.library.value.hits.any { it.kind == dev.libreta.core.SearchHit.Kind.NOTEBOOK } }
    }

    /**
     * Review round 4: Back undoes the last navigation step before leaving the app — it closes the drawer, then the
     * search (clearing it), then goes from a folder to its parent and from there (or Favoritas) to «Todas»; only at
     * «Todas», with nothing open, does it reach the system. Opening the search focuses its field.
     */
    @Test
    fun backClosesDrawerSearchAndFolders() {
        val (parent, child) = db {
            val p = library.store.createFolder("Ciencias")
            p to library.store.createFolder("Física", p.id)
        }
        compose.runOnUiThread { vm.refresh() }
        waitTag("library.new")
        fun handled(): Boolean {
            var h = false
            compose.runOnUiThread { h = compose.activity.onBackPressedDispatcher.hasEnabledCallbacks() }
            return h
        }
        // Back as the system sends it, refused (instead of closing the app) when the library has nothing to take it.
        fun back(step: String) {
            compose.waitForIdle()
            assertTrue("Back is the library's at «$step»", handled())
            compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
            compose.waitForIdle()
        }
        fun drawerOpen() = compose.onAllNodes(hasTestTag("library.drawer")).fetchSemanticsNodes().any { n ->
            val right = n.boundsInRoot.right
            right > 10f
        }

        // The drawer (phones).
        val compact = compose.onAllNodes(hasContentDescription("Menú de la biblioteca")).fetchSemanticsNodes().isNotEmpty()
        if (compact) {
            compose.onNodeWithContentDescription("Menú de la biblioteca").performClick()
            compose.waitUntil(10_000) { drawerOpen() }
            back("drawer")
            compose.waitUntil(10_000) { !drawerOpen() }
            assertFalse("the app stays", compose.activity.isFinishing)
        }

        // The search: focused when it opens, Back closes and clears it.
        compose.onNodeWithTag("library.searchButton").performClick()
        compose.waitUntil(10_000) {
            compose.onAllNodes(hasTestTag("library.search") and isFocused()).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithTag("library.search").performTextInput("mundo")
        compose.waitUntil(10_000) { vm.library.value.query == "mundo" }
        back("search")
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("library.search")).fetchSemanticsNodes().isEmpty() }
        assertEquals("", vm.library.value.query)
        assertFalse(compose.activity.isFinishing)

        // Folders: a subfolder goes to its parent, a top folder (and Favoritas) to «Todas».
        compose.runOnUiThread { vm.show(LibraryFilter.InFolder(child.id)) }
        compose.waitUntil(10_000) { vm.library.value.filter == LibraryFilter.InFolder(child.id) }
        back("subfolder")
        compose.waitUntil(10_000) { vm.library.value.filter == LibraryFilter.InFolder(parent.id) }
        back("folder")
        compose.waitUntil(10_000) { vm.library.value.filter == LibraryFilter.All }
        compose.runOnUiThread { vm.show(LibraryFilter.Favorites) }
        compose.waitUntil(10_000) { vm.library.value.filter == LibraryFilter.Favorites }
        back("Favoritas")
        compose.waitUntil(10_000) { vm.library.value.filter == LibraryFilter.All }
        assertFalse(compose.activity.isFinishing)
        // At «Todas» with nothing open, Back is the system's (the app goes away).
        compose.waitForIdle()
        assertFalse("nothing left for the library to close", handled())
    }
}
