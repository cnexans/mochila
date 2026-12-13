package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaClock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

/**
 * Cross-checks with the Swift CLI (`lecturas`): a library written by one core is read by the other and both see the
 * same books, search results and `.lecturas` bytes. The CLI comes from the `lecturas.cli` system property
 * (`LECTURAS_CLI`, set by `make conformance-kotlin`); without it these tests are skipped. Every run uses throwaway
 * `--home`, `LECTURAS_HOME` and `LIBRETA_HOME` directories.
 */
class CrossPlatformTest {
    private val cli: File? = System.getProperty("lecturas.cli")?.let(::File)?.takeIf { it.canExecute() }
    private val archive = File(LecturasConformance.root, "archives/basic.lecturas")
    private val bookId = "basicbkbasicbk22"

    private fun requireCli() = assumeTrue("set LECTURAS_CLI to run the Swift CLI cross-checks", cli != null)

    private fun temp(prefix: String): File = Files.createTempDirectory(prefix).toFile()

    private class Run(val exit: Int, val out: String, val err: String)

    private fun run(home: File, vararg args: String, okExit: Boolean = true): Run {
        val exe = cli!!
        val pb = ProcessBuilder(listOf(exe.path, *args, "--home", home.path))
        val libreta = temp("libreta-cli-home")
        pb.environment()["LECTURAS_HOME"] = home.path
        pb.environment()["LIBRETA_HOME"] = libreta.path
        pb.environment()["LECTURAS_CLOCK"] = "1900000000000"
        val errFile = File(temp("lecturas-cli-err"), "stderr")
        pb.redirectError(errFile)
        val p = pb.start()
        val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
        if (!p.waitFor(120, TimeUnit.SECONDS)) { p.destroyForcibly(); error("lecturas ${args.joinToString(" ")}: timeout") }
        val err = errFile.readText()
        libreta.deleteRecursively()
        errFile.parentFile.deleteRecursively()
        if (okExit) assertEquals("lecturas ${args.joinToString(" ")}: $err", 0, p.exitValue())
        return Run(p.exitValue(), out, err)
    }

    private fun json(home: File, vararg args: String): JsonValue = JsonValue.parse(run(home, *args, "--json").out.trim())

    private fun canonical(v: JsonValue) = CanonicalJson.string(v)

    private fun booksJson(library: Library, sort: BookSort): String =
        canonical(obj("books" to JsonValue.Arr(library.books(sort = sort).map { it.json })))

    @Test
    fun swiftWritesKotlinReads() {
        requireCli()
        val root = temp("lecturas-cross")
        try {
            val home = File(root, "home")
            run(home, "import", archive.path)
            run(home, "category", "create", "Mis apuntes")
            run(home, "edit", bookId, "--add-tag", "Física", "--category", "Mis apuntes", "--year", "1999")
            run(home, "index", "--all")
            val swiftList = canonical(json(home, "list", "--sort", "titulo"))
            val swiftSearch = canonical(json(home, "search", "libro"))
            val swiftShort = canonical(json(home, "search", "Fí"))
            val swiftExport = File(root, "swift.lecturas")
            run(home, "export", bookId, "-o", swiftExport.path)
            Library(home, LibretaClock.stepping(1_950_000_000_000)).use { lib ->
                assertEquals(swiftList, booksJson(lib, BookSort.TITULO))
                assertEquals(swiftSearch, canonical(Search.run(lib, "libro").json))
                assertEquals(swiftShort, canonical(Search.run(lib, "Fí").json))
                val kotlinExport = File(root, "kotlin.lecturas")
                LecturasArchive.export(lib, bookId, kotlinExport)
                assertTrue("el .lecturas de Kotlin difiere del de Swift", swiftExport.readBytes().contentEquals(kotlinExport.readBytes()))
            }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun kotlinWritesSwiftReads() {
        requireCli()
        val root = temp("lecturas-cross")
        try {
            val home = File(root, "home")
            val kotlinExport = File(root, "kotlin.lecturas")
            val kotlinList: String
            Library(home, LibretaClock.stepping(1_800_000_000_000)).use { lib ->
                LecturasArchive.importArchive(lib, archive)
                lib.createCategory("Guías de Álgebra")
                lib.edit(bookId, BookEdit(addTags = listOf("Ñandú", "#física"), removeTags = listOf("año"), category = "Guías de Álgebra", year = YearChange(null)))
                lib.setProgress(bookId, Locator.Pdf(4, 0.5))
                lib.markOpened(bookId)
                lib.setCover(bookId, CoverChange(color = "marino", showAuthor = false))
                kotlinList = booksJson(lib, BookSort.LEIDO)
                LecturasArchive.export(lib, bookId, kotlinExport)
            }
            assertEquals(kotlinList, canonical(json(home, "list", "--sort", "leido")))
            val swiftExport = File(root, "swift.lecturas")
            run(home, "export", bookId, "-o", swiftExport.path)
            assertTrue("el .lecturas de Swift difiere del de Kotlin", swiftExport.readBytes().contentEquals(kotlinExport.readBytes()))
            val check = json(home, "check")
            assertEquals(canonical(check), JsonValue.Bool(true), check.objectValue?.get("ok"))
            // The Swift CLI imports the Kotlin export into a fresh library and lists the same book.
            val other = File(root, "other")
            run(other, "import", kotlinExport.path)
            val books = json(other, "list").objectValue?.get("books")?.arrayValue
            assertEquals(1, books?.size)
            assertEquals(bookId, books?.first()?.objectValue?.get("id")?.stringValue)
        } finally {
            root.deleteRecursively()
        }
    }

    /**
     * Ids and clock readings differ between two imports of the same files, and so does the mean color of a cover image
     * (CoreGraphics decodes it; the JVM tests use `FakeImages`, D7); everything else must not.
     */
    private fun stripVolatile(v: JsonValue): JsonValue = when (v) {
        is JsonValue.Obj -> {
            val imageCover = v.fields["cover"]?.objectValue?.get("mode")?.stringValue == "book"
            JsonValue.Obj(
                v.fields.filterKeys { it !in setOf("id", "bookId", "addedAt", "updatedAt", "path") && !(imageCover && it == "coverColor") }
                    .mapValues { stripVolatile(it.value) },
            )
        }
        is JsonValue.Arr -> JsonValue.Arr(v.items.map(::stripVolatile))
        else -> v
    }

    /**
     * The import pipeline and the indexer of both cores: the same synthetic files (every reader and notes fixture, a
     * duplicate and a file that is neither PDF nor EPUB) imported by the Swift CLI and by Kotlin give the same results,
     * books (metadata, pages, chapters, toc, page labels, cover, text state) and search results.
     */
    @Test
    fun importAndIndexMatch() {
        requireCli()
        val root = temp("lecturas-cross-import")
        try {
            val inputs = File(root, "inputs").apply { mkdirs() }
            val sources = listOf(File(LecturasConformance.root, "files"), File(LecturasConformance.root, "reader/files"), File(LecturasConformance.root, "notes/files"))
                .flatMap { d -> d.listFiles()!!.filter { it.isFile }.sortedBy { it.name } }
            for (f in sources) f.copyTo(File(inputs, f.name))
            File(inputs, "copia.pdf").writeBytes(File(LecturasConformance.root, "files/basic.pdf").readBytes())
            File(inputs, "nota.pdf").writeText("esto no es un PDF")
            val home = File(root, "home")
            // Exit 7: some files were rejected or failed (the non-PDF one).
            val swiftAdd = JsonValue.parse(run(home, "add", inputs.path, "--json", okExit = false).out.trim())
            val swiftList = canonical(stripVolatile(json(home, "list", "--sort", "titulo")))
            val queries = listOf("libro", "prueba", "Fí", "\"de prueba\"", "capítulo")
            val swiftSearch = queries.map { canonical(stripVolatile(json(home, "search", it))) }
            val kHome = File(root, "kotlin")
            Library(kHome, LibretaClock.stepping(1_900_000_000_000)).use { lib ->
                val results = Importer.run(lib, listOf(inputs), ImportOptions(minimumFreeBytes = 0))
                Indexer(lib, "test").runAll()
                val swiftResults = swiftAdd.objectValue?.get("results")?.arrayValue ?: emptyList()
                assertEquals(swiftResults.size, results.size)
                for ((i, r) in results.withIndex()) {
                    val sw = swiftResults[i].objectValue ?: emptyMap()
                    assertEquals("estado de ${r.path}", sw["status"]?.stringValue, r.status.raw)
                    if (r.status != ImportStatus.ADDED) assertEquals("etiqueta de ${r.path}", sw["label"]?.stringValue, r.label)
                    assertEquals("error de ${r.path}", sw["error"]?.let { canonical(it) }, r.json.objectValue?.get("error")?.let { canonical(it) })
                }
                assertEquals(swiftList, canonical(stripVolatile(obj("books" to JsonValue.Arr(lib.books(sort = BookSort.TITULO).map { it.json })))))
                for ((k, q) in queries.withIndex()) {
                    assertEquals("búsqueda «$q»", swiftSearch[k], canonical(stripVolatile(Search.run(lib, q).json)))
                }
            }
        } finally {
            root.deleteRecursively()
        }
    }
}
