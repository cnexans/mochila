package dev.lienzo.app

import dev.lienzo.core.Board
import dev.lienzo.core.BoardListEntry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WikiAutocompleteTest {
    private fun entry(title: String, path: String, id: String = title.lowercase().take(10)) =
        BoardListEntry(Board(id = id, title = title), path, path.count { it == '/' } - 1, 0, 0)

    private val boards = listOf(
        entry("Investigación", "/Investigación", "inv"),
        entry("Roadmap", "/Investigación/Roadmap", "road1"),
        entry("Roadmap", "/Producto/Roadmap", "road2"),
        entry("Producto", "/Producto", "prod"),
        entry("Lanzamiento Q1", "/Producto/Lanzamiento Q1", "lan"),
    )

    @Test
    fun detectsAnOpenWikiLinkBeforeTheCursor() {
        assertEquals(WikiAutocomplete.Query(4, "Road"), WikiAutocomplete.query("Ver [[Road", 10))
        assertEquals(WikiAutocomplete.Query(0, ""), WikiAutocomplete.query("[[", 2))
        assertNull(WikiAutocomplete.query("Ver [[Roadmap]] y", 17))
        assertNull(WikiAutocomplete.query("[[a\nb", 5))
        assertNull(WikiAutocomplete.query("sin enlace", 5))
    }

    @Test
    fun ranksPrefixMatchesFirst() {
        assertEquals(listOf("road1", "road2"), WikiAutocomplete.suggestions(boards, "road").map { it.board.id })
        assertEquals(listOf("lan"), WikiAutocomplete.suggestions(boards, "q1").map { it.board.id })
        assertEquals(listOf("prod", "road2", "lan"), WikiAutocomplete.suggestions(boards, "producto").map { it.board.id })
    }

    @Test
    fun usesThePathWhenTitlesRepeat() {
        assertEquals("/Producto/Roadmap", WikiAutocomplete.linkTarget(boards[2], boards))
        assertEquals("Lanzamiento Q1", WikiAutocomplete.linkTarget(boards[4], boards))
    }

    @Test
    fun completesAndSkipsAutoClosedBrackets() {
        val q = WikiAutocomplete.query("Ver [[Lan]] hoy", 9)!!
        assertEquals("Ver [[Lanzamiento Q1]] hoy" to 22, WikiAutocomplete.complete("Ver [[Lan]] hoy", 9, q, "Lanzamiento Q1"))
    }
}
