package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import dev.libreta.core.CanonicalJson
import dev.libreta.core.PdfPageFacts
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaClock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** A library in a fresh temporary directory (never the user's), with a stepping clock. */
class TempLibrary(clockStart: Long = 1_700_000_000_000) : AutoCloseable {
    val root: File = Files.createTempDirectory("lecturas-test").toFile()
    val library = Library(File(root, "home"), LibretaClock.stepping(clockStart))

    override fun close() {
        library.close()
        root.deleteRecursively()
    }
}

/** The shared corpus (conformance/): the Swift runner's `ConformanceTests`, in Kotlin. */
class ConformanceTest {
    private val root = LecturasConformance.root

    private fun check(failures: List<String>) {
        assertTrue(failures.take(40).joinToString("\n") + if (failures.size > 40) "\n… ${failures.size - 40} más" else "", failures.isEmpty())
    }

    @Test
    fun pure() {
        val files = File(root, "pure").listFiles { f -> f.name.endsWith(".json") }!!.map { it.name }.sorted()
        assertTrue(files.isNotEmpty())
        check(files.flatMap { LecturasConformance.runGroups("pure/$it") })
    }

    @Test
    fun covers() {
        check(LecturasConformance.runGroups("covers/hash.json") + LecturasConformance.runGroups("covers/layout.json"))
    }

    /**
     * `pdf/facts.json`: the import cover step on six synthetic first pages. The JVM cannot draw a page, so the ink of
     * the page drawn small is the one Swift measured (pinned in each case; the Android app measures it with
     * `PdfRenderer`, AndroidImages.inkCoverage); letters, image coverage, whether ink is needed and the decision are
     * computed here.
     */
    @Test
    fun pdfCoverFacts() {
        check(
            LecturasConformance.runGroups("pdf/facts.json", evaluate = { fn, input ->
                if (fn != "pdf.coverFacts") return@runGroups null
                val name = input.stringValue!!
                val want = JsonValue.parse(File(root, "pdf/facts.json").readBytes()).objectValue!!["groups"]!!.arrayValue!!
                    .flatMap { it.objectValue!!["cases"]!!.arrayValue!! }.first { it.objectValue!!["in"]?.stringValue == name }
                val ink = want.objectValue!!["out"]?.objectValue?.get("ink")?.doubleValue ?: 0.0
                PdfBook.openFile(File(root, "pdf/$name")).use { pdf ->
                    val facts = PdfPageFacts.facts(pdf, 0)
                    val needsInk = CoverRules.needsInk(facts.letters, facts.largestImageCoverage)
                    obj(
                        "letters" to JsonValue.Num(facts.letters.toDouble()), "coverage" to JsonValue.Num(facts.largestImageCoverage),
                        "needsInk" to JsonValue.Bool(needsInk), "ink" to JsonValue.Num(ink),
                        "cover" to JsonValue.Bool(CoverRules.looksLikeCover(facts.letters, facts.largestImageCoverage, if (needsInk) ink else 0.0)),
                    )
                }
            }),
        )
    }

    /** `schema.json`: every table, index, trigger and virtual table of a fresh library plus `user_version` and the built-in categories. */
    @Test
    fun schema() {
        TempLibrary().use { t ->
            val db = t.library.db
            val objects = db.query(
                "SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY name",
            ).map { r ->
                val sql = (r.string("sql") ?: "").split('\n', '\r').joinToString(" ") { it.trim(' ', '\t') }
                obj("type" to JsonValue.Str(r.string("type") ?: ""), "name" to JsonValue.Str(r.string("name") ?: ""), "sql" to JsonValue.Str(sql))
            }
            val cats = db.query("SELECT id, name, name_key, builtin, sort_key FROM categories ORDER BY sort_key").map { r ->
                obj(
                    "id" to JsonValue.Str(r.string("id") ?: ""), "name" to JsonValue.Str(r.string("name") ?: ""),
                    "nameKey" to JsonValue.Str(r.string("name_key") ?: ""), "builtin" to JsonValue.Str(r.string("builtin") ?: ""),
                    "sortKey" to JsonValue.Str(r.string("sort_key") ?: ""),
                )
            }
            val doc = obj(
                "userVersion" to JsonValue.Num(t.library.schemaVersion.toDouble()), "objects" to JsonValue.Arr(objects),
                "categories" to JsonValue.Arr(cats),
            )
            val stored = JsonValue.parse(File(root, "schema.json").readBytes())
            assertEquals("el esquema difiere del de Swift", CanonicalJson.string(stored), CanonicalJson.string(doc))
            assertEquals(LecturasVersion.schema, t.library.schemaVersion)
        }
    }

    /** `archives/basic.lecturas`: imported into an empty library (ids kept) and exported again, byte-identical. */
    @Test
    fun archive() {
        val archive = File(root, "archives/basic.lecturas")
        TempLibrary(clockStart = 1_800_000_000_000).use { t ->
            val r = LecturasArchive.importArchive(t.library, archive)
            assertEquals("basicbkbasicbk22", r.book.id)
            val again = File(t.root, "again.lecturas")
            LecturasArchive.export(t.library, r.book.id, again)
            assertTrue("la exportación no es idéntica byte a byte", archive.readBytes().contentEquals(again.readBytes()))
        }
    }

    /** `hostile/` (Swift `testHostile`): each file imported into an empty library within its budget; outcome = `expected.json`. */
    @Test
    fun hostile() {
        val dir = File(root, "hostile")
        val stored = JsonValue.parse(File(dir, "expected.json").readBytes())
        val want: Map<String, String> = (stored["cases"]?.arrayValue ?: emptyList()).associate { c ->
            (c["file"]?.stringValue ?: "") to CanonicalJson.string(c["out"] ?: JsonValue.Null)
        }
        val files = dir.listFiles()!!.map { it.name }.filter { it != "expected.json" && !it.startsWith(".") }.sorted()
        assertEquals("hostile/: archivos sin grabar", want.keys, files.toSet())
        val failures = ArrayList<String>()
        for (name in files) {
            TempLibrary().use { t ->
                val file = File(dir, name)
                val start = System.nanoTime()
                val out = linkedMapOf<String, JsonValue>()
                if (name.endsWith(".lecturas")) {
                    try {
                        val r = LecturasArchive.importArchive(t.library, file)
                        out["status"] = JsonValue.Str("added"); out["title"] = JsonValue.Str(r.book.title)
                    } catch (e: dev.libreta.core.LibretaException) {
                        out["status"] = JsonValue.Str("failed"); out["error"] = JsonValue.Str(e.code.raw); out["label"] = JsonValue.Str(e.message)
                    }
                } else {
                    val r = Importer.run(t.library, listOf(file), ImportOptions(minimumFreeBytes = 0)).first()
                    Indexer(t.library, "test").runAll()
                    val done = if (r.book != null) r.copy(book = t.library.book(r.book!!.id)) else r
                    out["status"] = JsonValue.Str(done.status.raw); out["label"] = JsonValue.Str(done.label)
                    done.error?.let { out["error"] = JsonValue.Str(it.code.raw) }
                }
                val seconds = (System.nanoTime() - start) / 1e9
                if (seconds > 20) failures.add("$name: $seconds s")
                for (escaped in listOf("evil.txt", "evil.pdf")) {
                    if (File(t.root, escaped).exists() || File(t.root.parentFile, escaped).exists()) failures.add("$name: escribió $escaped")
                }
                val got = CanonicalJson.string(JsonValue.Obj(out))
                if (got != want[name]) failures.add("$name: $got ≠ ${want[name]}")
            }
        }
        check(failures)
    }
}
