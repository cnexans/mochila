package dev.lecturas.app

import dev.lecturas.core.ImportOptions
import dev.lecturas.core.Importer
import dev.lecturas.core.LecturasArchive
import dev.lecturas.core.LecturasLocation
import dev.lecturas.core.Library
import dev.lecturas.core.Locator
import dev.lecturas.core.requireBook
import dev.lecturas.core.markOpened
import dev.lecturas.core.setProgress
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** The app's Spanish labels and file sniffing, on the JVM with a throwaway library and the synthetic corpus. */
class BookTextTest {
    private lateinit var home: File
    private lateinit var lib: Library
    private val corpus = File("../../conformance")

    @Before
    fun setUp() {
        home = Files.createTempDirectory("lecturas-app-test").toFile()
        lib = Library(LecturasLocation(home))
    }

    @After
    fun tearDown() {
        home.deleteRecursively()
    }

    private fun add(path: String) = Importer.run(lib, listOf(File(corpus, path)), ImportOptions(minimumFreeBytes = 0)).single().book!!

    @Test
    fun labelsForAnUnopenedAndAStartedPdf() {
        val b = add("reader/files/esquema.pdf")
        assertEquals("6 p.", BookText.pages(b))
        assertEquals("Sin abrir", BookText.readState(b))
        assertEquals("Leer", BookText.readButton(b))
        assertTrue(BookText.accessibility(b), BookText.accessibility(b).endsWith("6 p., sin abrir"))
        lib.setProgress(b.id, Locator.Pdf(4, null), 4.0 / 6)
        val started = lib.requireBook(b.id)
        assertEquals("Leído 67 %", BookText.readState(started))
        // Page labels i, ii, 1, 2…: the 4th page is «2».
        assertEquals("Seguir en p. 2", BookText.readButton(started))
        assertTrue(BookText.continueLine(started), BookText.continueLine(started).startsWith("p. 2 de 6"))
    }

    /** Review round 1 (F29): a book opened without a saved position is never «Sin abrir» in Focus. */
    @Test
    fun anOpenedBookWithoutPositionReadsLikeSeguirLeyendo() {
        val b = add("reader/files/esquema.pdf")
        lib.markOpened(b.id)
        val opened = lib.requireBook(b.id)
        assertEquals("Leído 0 %", BookText.readState(opened))
        assertTrue(BookText.continueLine(opened), BookText.continueLine(opened).startsWith("p. i de 6 · "))
        assertFalse(BookText.continueLine(opened).endsWith("·"))
    }

    @Test
    fun epubCountsChaptersAndApproximatePages() {
        val b = add("reader/files/muestra3.epub")
        assertTrue(BookText.pages(b), BookText.pages(b).contains("≈"))
        assertEquals("Leer", BookText.readButton(b))
    }

    /** Review round 2: «Seguir en el cap. 7» only for numbered chapters; a section title is never glued after «el». */
    @Test
    fun epubContinueButtonNamesOnlyNumberedChapters() {
        val b = add("reader/files/muestra3.epub")
        lib.setProgress(b.id, Locator.Epub(1, emptyList(), 0, 0.41), 0.41, "7 La peste del insomnio")
        assertEquals("Seguir en el cap. 7", BookText.readButton(lib.requireBook(b.id)))
        lib.setProgress(b.id, Locator.Epub(1, emptyList(), 0, 0.42), 0.42, "What’s Changed Since the First Edition?")
        assertEquals("Seguir leyendo", BookText.readButton(lib.requireBook(b.id)))
    }

    @Test
    fun recognisesLecturasArchivesByNameAndBySignature() {
        val named = File(corpus, "archives/basic.lecturas")
        assertTrue(LibraryModel.isLecturasArchive(named))
        val renamed = File(home, "descarga.bin").apply { writeBytes(named.readBytes()) }
        assertTrue("a .lecturas without its extension", LibraryModel.isLecturasArchive(renamed))
        assertFalse(LibraryModel.isLecturasArchive(File(corpus, "files/basic.pdf")))
        val zip = File(home, "otro.zip").apply { writeBytes(byteArrayOf(0x50, 0x4B, 3, 4) + ByteArray(100)) }
        assertFalse(LibraryModel.isLecturasArchive(zip))
        assertEquals("application/vnd.lecturas+zip", LecturasArchive.MIMETYPE)
    }
}
