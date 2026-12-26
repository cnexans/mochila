package dev.lecturas.app

import dev.lecturas.core.BookEdit
import dev.lecturas.core.BookFilter
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.Importer
import dev.lecturas.core.LecturasLocation
import dev.lecturas.core.Library
import dev.lecturas.core.Locator
import dev.lecturas.core.books
import dev.lecturas.core.categories
import dev.lecturas.core.continueReading
import dev.lecturas.core.edit
import dev.lecturas.core.markOpened
import dev.lecturas.core.setProgress
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** «Estante» (docs/SPEC.md «Library UI» Estante): the shelf's sections and rows, on the JVM with a throwaway library. */
class ShelfTest {
    private lateinit var home: File
    private lateinit var lib: Library
    private val corpus = File("../../conformance")

    @Before
    fun setUp() {
        home = Files.createTempDirectory("lecturas-shelf-test").toFile()
        lib = Library(LecturasLocation(home))
    }

    @After
    fun tearDown() {
        home.deleteRecursively()
    }

    private fun add(path: String) = Importer.run(lib, listOf(File(corpus, path)), ImportOptions(minimumFreeBytes = 0)).single().book!!

    @Test
    fun readingComesFirstThenOneSectionPerType() {
        val reading = add("reader/files/esquema.pdf")
        val book = add("reader/files/columnas.pdf")
        val paper = add("reader/files/ligaduras.pdf")
        lib.edit(paper.id, BookEdit(category = "papers"))
        lib.markOpened(reading.id)
        lib.setProgress(reading.id, Locator.Pdf(3, null), 0.5)

        val sections = Shelf.sections(lib.books(), lib.continueReading(), lib.categories())
        assertEquals(listOf("Leyendo", "Libros", "Papers"), sections.map { it.title })
        assertEquals(listOf(true, false, false), sections.map { it.featured })
        // A book being read stands on «Leyendo» only.
        assertEquals(listOf(listOf(reading.id), listOf(book.id), listOf(paper.id)), sections.map { s -> s.books.map { it.id } })

        val rows = Shelf.rows(sections, 380.0)
        assertEquals(listOf("LEYENDO · 1", "LIBROS · 1", "PAPERS · 1"), rows.map { it.label })
        assertEquals(listOf(reading.id, book.id, paper.id), rows.flatMap { r -> r.entries.map { it.book.id } })
        assertTrue(rows.all { r -> r.entries.all { it.item.x >= 0 && it.item.x + it.item.width <= 380.0 } })

        // The filters apply to every section, «Leyendo» included.
        val papers = lib.books(BookFilter(categoryIds = setOf(sections[2].books.single().category.id)))
        assertEquals(listOf("Papers"), Shelf.sections(papers, lib.continueReading(), lib.categories()).map { it.title })
    }

    @Test
    fun aLongSectionFillsSeveralRowsWithOneLabel() {
        val b = add("reader/files/esquema.pdf")
        val many = (1..40).map { b.copy(id = "b$it", title = "Libro número $it", pageCount = 40 * it) }
        val rows = Shelf.rows(Shelf.sections(many, emptyList(), lib.categories()), 320.0)
        assertTrue(rows.size > 1)
        assertEquals("LIBROS · 40", rows.first().label)
        assertTrue(rows.drop(1).all { it.label == null })
        assertEquals(many.map { it.id }.toSet(), rows.flatMap { r -> r.entries.map { it.book.id } }.toSet())
        assertEquals(40, rows.sumOf { it.entries.size })
    }

    @Test
    fun spineShowsTheFirstAuthorsSurname() {
        assertEquals("Márquez", Shelf.surname("Gabriel García Márquez"))
        assertEquals("Paz", Shelf.surname("Ana Paz; Leo Sosa"))
        assertEquals("", Shelf.surname(""))
    }

    @Test
    fun cardLineIsTheLengthUntilTheBookIsOpened() {
        val b = add("reader/files/esquema.pdf")
        assertEquals("6 páginas", Shelf.progressLine(b))
        lib.setProgress(b.id, Locator.Pdf(4, null), 4.0 / 6)
        val started = lib.books().single()
        assertTrue(Shelf.progressLine(started), Shelf.progressLine(started).startsWith("p. 2 de 6"))
    }

    @Test
    fun theViewIsRestoredFromItsSavedName() {
        assertEquals(LibraryView.SHELF, LibraryView.restored(LibraryView.SHELF.saved))
        assertEquals(LibraryView.GRID, LibraryView.restored("grid"))
        assertEquals(LibraryView.FOCUS, LibraryView.restored("focus"))
        // The gallery is never restored; an unknown or missing value is Focus.
        assertEquals(LibraryView.FOCUS, LibraryView.restored("topics"))
        assertEquals(LibraryView.FOCUS, LibraryView.restored(null))
    }
}
