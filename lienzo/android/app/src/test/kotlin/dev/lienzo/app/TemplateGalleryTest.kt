package dev.lienzo.app

import dev.lienzo.core.Board
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.TemplateLanguage
import dev.lienzo.core.Templates
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

/** What the template gallery lists (docs/SPEC.md «Templates»). */
class TemplateGalleryTest {
    private fun entry(title: String, parent: String? = null) = BoardListEntry(Board(title = title, parentId = parent), "/$title", 0, 0, 0)

    @Test
    fun categoriesStartWithTheFeaturedOnesAndCountTheirTemplates() {
        val categories = TemplateGallery.categories
        assertEquals(TemplateGallery.FEATURED, categories.first().id)
        assertEquals("Sugeridas", categories.first().title)
        assertEquals(Templates.featured.size, categories.first().count)
        assertEquals(Templates.all.size, categories.drop(1).sumOf { it.count })
        assertTrue(categories.all { it.count > 0 })
        assertEquals("Planificación", categories.first { it.id == "planning" }.title)
    }

    @Test
    fun aSearchWinsOverTheCategory() {
        assertEquals(Templates.featured, TemplateGallery.found("", TemplateGallery.FEATURED))
        assertEquals(Templates.inCategory("retros"), TemplateGallery.found("  ", "retros"))
        assertEquals(listOf("mind-map"), TemplateGallery.found("mapa mental", "retros").map { it.id })
        assertEquals("1 resultado", TemplateGallery.heading("mapa mental", "retros", 1))
        assertEquals("0 resultados", TemplateGallery.heading("zzz", "retros", 0))
        assertEquals("Retros", TemplateGallery.heading("", "retros", 5))
    }

    @Test
    fun englishOnlyOnAnEnglishDevice() {
        assertEquals(TemplateLanguage.EN, TemplateGallery.defaultLanguage(Locale.US))
        assertEquals(TemplateLanguage.ES, TemplateGallery.defaultLanguage(Locale("es", "AR")))
        assertEquals(TemplateLanguage.ES, TemplateGallery.defaultLanguage(Locale.FRANCE))
    }

    @Test
    fun aNewBoardGetsATitleNoTopLevelBoardHas() {
        assertEquals("Kanban", TemplateGallery.uniqueTitle("Kanban", emptyList()))
        assertEquals("Kanban", TemplateGallery.uniqueTitle("Kanban", listOf(entry("Kanban", parent = "p"))))
        assertEquals("Kanban 2", TemplateGallery.uniqueTitle("Kanban", listOf(entry("kanban"))))
        assertEquals("Kanban 3", TemplateGallery.uniqueTitle("Kanban", listOf(entry("Kanban"), entry("Kanban 2"))))
    }
}
