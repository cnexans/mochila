package dev.lecturas.app

import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Test
import org.junit.runner.RunWith

/** «Estante» (docs/SPEC.md «Library UI» Estante): the view is remembered, a tap opens the card, the card reads. */
@RunWith(AndroidJUnit4::class)
class ShelfTests : LecturasTestBase() {
    @Test
    fun shelfCardOpensClosesWithBackAndResumesReading() {
        val book = importBook("reader/files/esquema.pdf", waitForText = false)
        LecturasApp.prefs(app).edit().putString("view", LibraryView.SHELF.saved).commit()
        scenario = launch()
        waitUntil("the book on the shelf", 20_000) { hasTag("shelf-${book.id}") }
        waitUntil("the section's board") { hasText("LIBROS · 1") }

        compose.onAllNodesWithTag("shelf-${book.id}")[0].performClick()
        waitUntil("the card") { hasTag("shelf-card-read") }
        instrumentation.sendKeyDownUpSync(android.view.KeyEvent.KEYCODE_BACK)
        waitUntil("the card closed") { !hasTag("shelf-card-read") }

        compose.onAllNodesWithTag("shelf-${book.id}")[0].performClick()
        waitUntil("the card again") { hasTag("shelf-card-read") }
        compose.onAllNodesWithTag("shelf-card-read")[0].performClick()
        waitUntil("the reader", 20_000) { hasTag("page-area") }
    }
}
