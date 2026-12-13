package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import dev.lecturas.core.conformance.NotesConformance
import dev.lecturas.core.conformance.ReaderConformance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The reader and notes halves of the shared corpus (`conformance/reader/`, `conformance/notes/`). Every ported function
 * must give the recorded outputs; the functions and fixtures not ported to Kotlin yet are listed in [PENDING] (also in
 * docs/ANDROID_NOTES.md «Port status»), so the gap is explicit and a newly ported function must leave the list.
 */
class ReaderNotesConformanceTest {
    private val root = LecturasConformance.root

    init {
        ReaderConformance.library = ::library
    }

    private fun check(failures: List<String>) {
        assertTrue(failures.take(40).joinToString("\n"), failures.isEmpty())
    }

    private fun readerFiles() = File(root, "reader").listFiles { f -> f.name.endsWith(".json") }!!.map { "reader/${it.name}" }.sorted()

    @Test
    fun reader() {
        check(readerFiles().flatMap { LecturasConformance.runGroups(it, HashSet(), ReaderConformance::eval) })
    }

    @Test
    fun notesPure() {
        val pending = HashSet<String>()
        check(LecturasConformance.runGroups("notes/pure.json", pending, NotesConformance::eval))
        assertEquals(emptySet<String>(), pending)
    }

    /** What is not ported yet, exactly (see docs/ANDROID_NOTES.md «Port status»). */
    @Test
    fun coverage() {
        val pending = sortedSetOf<String>()
        for (f in readerFiles()) LecturasConformance.runGroups(f, pending, ReaderConformance::eval)
        val fixtures = listOf("notes/scenarios/annotations.json", "notes/scenarios/sheets.json", "notes/libreta", "notes/pdf", "notes/archives")
        for (f in fixtures) assertTrue("falta $f", File(root, f).exists())
        assertEquals(PENDING.joinToString("\n"), pending.joinToString("\n"))
    }

    companion object {
        private val libraries = HashMap<String, Pair<Library, String>>()

        /** A temporary library holding one reader fixture, indexed or not (the Swift runner's `library(_:indexed:)`). */
        fun library(name: String, indexed: Boolean): Pair<Library, String> = libraries.getOrPut("$name#$indexed") {
            val root = java.nio.file.Files.createTempDirectory("lecturas-reader").toFile()
            root.deleteOnExit()
            val inputs = File(root, "inputs").apply { mkdirs() }
            val src = File(File(LecturasConformance.root, "reader/files"), name)
            val input = File(inputs, name)
            src.copyTo(input)
            val lib = Library(File(root, "home"), dev.libreta.core.LibretaClock.stepping(1_700_000_000_000))
            val r = Importer.run(lib, listOf(input), ImportOptions(minimumFreeBytes = 0))
            if (indexed) Indexer(lib, "test").runAll()
            val id = r.firstOrNull()?.book?.id ?: error("no se importó $name: ${r.firstOrNull()?.json}")
            lib to id
        }

        /**
         * Reader functions whose Kotlin port is pending (they need LibretaCore's positioned text, outline, links and
         * page labels on the JVM (A3–A6) or the EPUB package / sanitizer). The notes scenarios, `.libreta` packages
         * and annotated PDFs (notes/scenarios, notes/libreta, notes/pdf, notes/archives) are pending as a whole.
         */
        val PENDING = sortedSetOf<String>(
        )
    }
}
