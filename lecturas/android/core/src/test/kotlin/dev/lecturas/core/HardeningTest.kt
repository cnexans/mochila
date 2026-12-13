package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Regression tests of the round-1 review fixes (Swift `HardeningTests`). */
class HardeningTest {
    /** More than 5 000 matching units: recency order (opened first, then added desc), snippets only for the hits. */
    @Test
    fun searchRecencyPath() {
        TempLibrary().use { t ->
            val root = LecturasConformance.root
            val files = listOf(File(root, "files/basic.pdf"), File(root, "hostile/ciclo.pdf"), File(root, "hostile/xmp-gigante.pdf"))
            val ids = files.map { f -> Importer.run(t.library, listOf(f), ImportOptions(minimumFreeBytes = 0)).first().book!!.id }
            t.library.write {
                for (id in ids) for (k in 0 until 1700) {
                    t.library.db.run("INSERT INTO page_text (book_id, unit, text) VALUES (?, ?, ?)", id, 100 + k, "texto de relleno con la palabra número $k y más texto")
                }
                t.library.db.run("UPDATE books SET opened_at = 1800000000000 WHERE id = ?", ids[1])
                // The one-line pages made them «Sin texto»; with the synthetic units they have text (CR1).
                t.library.db.run("UPDATE books SET text_state = 'done'")
            }
            val r = Search.run(t.library, "palabra", limit = 50)
            assertTrue(r.textCapped)
            assertEquals(50, r.text.size)
            assertTrue(r.text.all { it.bookId == ids[1] })
            assertEquals((100 until 150).toList(), r.text.map { it.unit })
            assertTrue(r.text.all { it.matches.isNotEmpty() && it.text.contains("palabra") })
            assertEquals(ids[2], Search.run(t.library, "palabra", limit = 1750).text.last().bookId)
        }
    }

    /**
     * Review round 2 (finding 4): a PDF larger than a third of the heap used to be refused (R15); LibretaCore's Kotlin
     * reader now reads it at random (A9), so it is imported, indexed, searched with geometry and its text selected
     * whatever the heap. (LibretaCore's `LargePdfSourceTest` opens a 420 MB PDF on a 256 MB heap.)
     */
    @Test
    fun pdfLargerThanTheHeapLimitIsReadAtRandom() {
        val saved = PdfBook.maxHeapBytes
        try {
            PdfBook.maxHeapBytes = { 3L * 1024 }
            TempLibrary().use { t ->
                val f = File(LecturasConformance.root, "reader/files/esquema.pdf")
                assertTrue(f.length() > PdfBook.heapLimitBytes())
                val r = Importer.run(t.library, listOf(f), ImportOptions(minimumFreeBytes = 0)).first()
                assertEquals(ImportStatus.ADDED, r.status)
                val id = r.book!!.id
                Indexer(t.library, "test").runAll()
                assertEquals(TextState.DONE, t.library.requireBook(id).textState)
                val hits = InBookSearch.run(t.library, id, "sonda")
                assertTrue(hits.isNotEmpty())
                assertTrue("hits carry their rectangles", hits.all { it.quads.isNotEmpty() })
                PdfBook.open(t.library, id).use { book -> assertTrue(book.positionedText(1).quads.any { it != null }) }
            }
        } finally {
            PdfBook.maxHeapBytes = saved
        }
    }

    /**
     * Android review round 1: a PDF the device cannot open (R15) is still searched in the reader, over its indexed text
     * only — the same pages, labels and snippets as the full search, no geometry, and no second copy of the file.
     */
    @Test
    fun inBookSearchOfAnIndexedPdfWithoutOpeningIt() {
        TempLibrary().use { t ->
            val f = File(LecturasConformance.root, "reader/files/esquema.pdf")
            val id = Importer.run(t.library, listOf(f), ImportOptions(minimumFreeBytes = 0)).first().book!!.id
            Indexer(t.library, "test").runAll()
            val full = InBookSearch.run(t.library, id, "sonda", geometry = false)
            assertTrue(full.isNotEmpty())
            val saved = PdfBook.maxHeapBytes
            try {
                PdfBook.maxHeapBytes = { 3L * 1024 }
                val only = InBookSearch.run(t.library, id, "sonda", indexedOnly = true)
                assertEquals(full.map { Triple(it.unit, it.label, it.text) }, only.map { Triple(it.unit, it.label, it.text) })
                assertTrue(only.all { it.quads.isEmpty() })
            } finally {
                PdfBook.maxHeapBytes = saved
            }
        }
    }
}
