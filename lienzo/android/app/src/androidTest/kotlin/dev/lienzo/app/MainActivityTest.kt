package dev.lienzo.app

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** First launch: an empty library offers "Crear tablero" / "Importar .lienzo"; creating a board opens its canvas. */
@RunWith(AndroidJUnit4::class)
class MainActivityTest {
    @get:Rule(order = 0)
    val lib = TestLibrary()

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun emptyLibraryCreatesTheFirstBoard() {
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("empty")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("import").assertIsDisplayed()
        compose.onNodeWithTag("empty.newBoard").performClick()
        // A '/' separates path components: the prompt says so (in Spanish) and does not let it reach the core.
        compose.onNodeWithTag("prompt.field").performTextInput("Ideas/2025")
        compose.onNodeWithTag("prompt.error", useUnmergedTree = true).assertTextEquals("El título no puede contener «/»")
        compose.onNodeWithTag("prompt.confirm").assertIsNotEnabled()
        compose.onNodeWithTag("prompt.field").performTextClearance()
        compose.onNodeWithTag("prompt.field").performTextInput("Ideas")
        compose.onNodeWithTag("prompt.confirm").assertIsEnabled()
        compose.onNodeWithTag("prompt.confirm").performClick()
        val board = lib.eventually(what = "board") { s -> s.boards().firstOrNull() }
        assertEquals("Ideas", board.title)
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("canvas")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("topbar.title").assertIsDisplayed()
        compose.onNodeWithTag("fab.newCard").assertIsDisplayed()
    }
}
