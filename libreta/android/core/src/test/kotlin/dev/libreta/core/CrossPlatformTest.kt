package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.BeforeClass
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit

/**
 * Interchange between the Swift CLI (LibretaCore) and the Kotlin core, the way notebooks move between the Mac/iPad
 * and Android:
 *  - `.libreta` files written by one core import in the other exactly as in the writer (same re-export modulo ids
 *    and timestamps, [ArchiveCanon]);
 *  - a library written by one core opens in the other (same schema): same export bytes, same search hits.
 *
 * The CLI comes from the `libreta.cli` system property (`LIBRETA_CLI`, set by `make conformance-kotlin`); without it
 * the CLI cases are skipped. Every library lives in a fresh temporary directory; the CLI always gets `--home`.
 */
class CrossPlatformTest {
    companion object {
        @BeforeClass
        @JvmStatic
        fun setUp() = JvmImageCodec.install()
    }

    private val temps = ArrayList<File>()

    private fun temp(prefix: String): File = Files.createTempDirectory(prefix).toFile().also { temps.add(it) }

    @After
    fun cleanup() {
        temps.forEach { it.deleteRecursively() }
    }

    private val root: File get() = Conformance.root
    private val cli: File? = System.getProperty("libreta.cli")?.let(::File)?.takeIf { it.canExecute() }

    /** Runs the Swift CLI on the library `home`; returns stdout (asserts exit 0). */
    private fun libreta(home: File, vararg args: String): String {
        val exe = cli ?: error("no CLI")
        val pb = ProcessBuilder(listOf(exe.path, *args, "--home", home.path))
        pb.environment()["LIBRETA_HOME"] = home.path
        val err = File(temp("libreta-cli-err"), "stderr")
        pb.redirectError(err)
        val p = pb.start()
        val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
        assertTrue("libreta ${args.joinToString(" ")} timed out", p.waitFor(120, TimeUnit.SECONDS))
        assertEquals("libreta ${args.joinToString(" ")} failed: ${err.readText()}", 0, p.exitValue())
        return out
    }

    private fun requireCli() = assumeTrue("set LIBRETA_CLI to run the Swift CLI cross-checks", cli != null)

    /** Imports `archive` with the Swift CLI into a fresh library and exports it back. */
    private fun swiftRoundTrip(archive: File): ByteArray {
        val home = temp("libreta-swift-")
        val r = JsonValue.parse(libreta(home, "import", archive.path, "--json"))
        val id = r["notebook"]?.get("id")?.stringValue ?: error("no notebook id")
        val out = File(temp("libreta-swift-out"), "re.libreta")
        libreta(home, "export", id, "--output", out.path)
        return out.readBytes()
    }

    /** Imports `archive` into a fresh Kotlin library and exports it back. */
    private fun kotlinRoundTrip(archive: ByteArray): ByteArray = LibretaStore(temp("libreta-kotlin-")).use { store ->
        val r = store.importNotebook(archive)
        store.exportNotebook(r.notebook.id)
    }

    // MARK: Without the CLI

    @Test
    fun basicArchiveRoundTripsByteIdentical() {
        val bytes = File(root, "archives/basic.libreta").readBytes()
        LibretaStore(temp("libreta-kotlin-")).use { store ->
            val r = store.importNotebook(bytes, preservingIds = true)
            assertArrayEquals(bytes, store.exportNotebook(r.notebook.id))
            assertEquals(3, r.pageCount)
            assertEquals(5, r.elementCount)
            assertEquals(2, r.assetCount)
        }
    }

    @Test
    fun kotlinNotebookRoundTripsThroughItsOwnArchive() {
        val bytes = LibretaStore(temp("libreta-kotlin-src-")).use { store ->
            store.exportNotebook(KotlinFixture.build(store, root))
        }
        assertEquals(ArchiveCanon.pretty(bytes), ArchiveCanon.pretty(kotlinRoundTrip(bytes)))
    }

    // MARK: With the Swift CLI

    @Test
    fun swiftExportImportsIdenticallyInKotlin() {
        requireCli()
        val home = temp("libreta-swift-src-")
        val n = JsonValue.parse(libreta(home, "new", "notebook", "Desde Swift · ñandú", "--cover", "waves", "--pages", "2", "--json"))
        val id = n["notebook"]?.get("id")?.stringValue ?: error("no id")
        libreta(home, "new", "stroke", id, "--page", "1", "--tool", "fountain", "--color", "#2B59C3", "--width", "2", "--random", "3", "--seed", "7")
        libreta(home, "new", "stroke", id, "--page", "2", "--tool", "highlighter", "--color", "#FFE15A59", "--width", "14",
            "--points", "30,60;270,60")
        libreta(home, "new", "text", id, "## Leyes de *Newton*\n\n- F = ma\n- [ ] repasar", "--page", "1", "--font", "serif")
        libreta(home, "new", "image", id, File(root, "assets/pixel.png").path, "--page", "2")
        val export = File(temp("libreta-swift-export"), "swift.libreta")
        libreta(home, "export", id, "--output", export.path)

        val bySwift = swiftRoundTrip(export)
        val byKotlin = kotlinRoundTrip(export.readBytes())
        assertEquals(ArchiveCanon.pretty(bySwift), ArchiveCanon.pretty(byKotlin))
        assertEquals(ArchiveCanon.pretty(export.readBytes()), ArchiveCanon.pretty(byKotlin))
    }

    @Test
    fun basicArchiveImportsIdenticallyInBothCores() {
        requireCli()
        val file = File(root, "archives/basic.libreta")
        val bySwift = swiftRoundTrip(file)
        val byKotlin = kotlinRoundTrip(file.readBytes())
        assertEquals(ArchiveCanon.pretty(bySwift), ArchiveCanon.pretty(byKotlin))
        assertEquals(ArchiveCanon.pretty(file.readBytes()), ArchiveCanon.pretty(byKotlin))
    }

    @Test
    fun kotlinExportImportsWithSwiftCli() {
        requireCli()
        val bytes = LibretaStore(temp("libreta-kotlin-src-")).use { store ->
            store.exportNotebook(KotlinFixture.build(store, root))
        }
        val file = File(temp("libreta-kotlin-export"), "kotlin.libreta").apply { writeBytes(bytes) }
        val bySwift = swiftRoundTrip(file)
        assertEquals(ArchiveCanon.pretty(bytes), ArchiveCanon.pretty(bySwift))
        assertEquals(ArchiveCanon.pretty(kotlinRoundTrip(bytes)), ArchiveCanon.pretty(bySwift))
    }

    /** A library written by Kotlin opens with the Swift CLI: integrity, same export bytes, same search hits. */
    @Test
    fun swiftCliReadsKotlinLibrary() {
        requireCli()
        val home = temp("libreta-kotlin-lib-")
        val (id, kotlinBytes, hits) = LibretaStore(home).use { store ->
            val id = KotlinFixture.build(store, root)
            Triple(id, store.exportNotebook(id), JsonValue.Arr(store.search("Newton").map { it.json }))
        }
        libreta(home, "check")
        val out = File(temp("libreta-swift-out"), "k.libreta")
        libreta(home, "export", id, "--output", out.path)
        assertArrayEquals(kotlinBytes, out.readBytes())
        val swiftHits = JsonValue.parse(libreta(home, "search", "Newton", "--json"))["hits"] ?: JsonValue.Null
        assertEquals(CanonicalJson.string(hits), CanonicalJson.string(swiftHits))
        assertTrue((hits as JsonValue.Arr).items.isNotEmpty())
    }

    /** A library written by the Swift CLI opens in Kotlin: integrity, same export bytes, same search hits. */
    @Test
    fun kotlinReadsSwiftLibrary() {
        requireCli()
        val home = temp("libreta-swift-lib-")
        val pdf = JsonValue.parse(libreta(home, "import", File(root, "assets/two-pages.pdf").path, "--json"))
        val id = pdf["notebook"]?.get("id")?.stringValue ?: error("no id")
        libreta(home, "new", "text", id, "Apuntes de *óptica* con ñ", "--page", "1")
        libreta(home, "new", "stroke", id, "--page", "2", "--tool", "pencil", "--random", "2", "--seed", "3")
        val swiftOut = File(temp("libreta-swift-out"), "s.libreta")
        libreta(home, "export", id, "--output", swiftOut.path)
        val swiftHits = JsonValue.parse(libreta(home, "search", "óptica", "--json"))["hits"] ?: JsonValue.Null
        LibretaStore(home).use { store ->
            assertEquals("ok", store.integrityCheck())
            assertEquals(emptyList<String>(), store.foreignKeyCheck())
            assertArrayEquals(swiftOut.readBytes(), store.exportNotebook(id))
            assertEquals(CanonicalJson.string(swiftHits), CanonicalJson.string(JsonValue.Arr(store.search("óptica").map { it.json })))
        }
    }

    // MARK: Receiving from Lecturas (docs/SPEC.md «Receiving notes from Lecturas», LR8)

    /** Links and received items written by the Swift CLI are honoured by Kotlin, and the other way round. */
    @Test
    fun receivedNotebooksKeepTheirLinksAcrossCores() {
        requireCli()
        val a = File(root, "archives/lecturas-a.libreta")
        val b = File(root, "archives/lecturas-b.libreta")
        val page = File(root, "archives/lecturas-page.libreta")
        // Swift receives first; Kotlin appends only the new sheets to the same notebook.
        val home = temp("libreta-receive-swift-")
        val first = JsonValue.parse(libreta(home, "import", a.path, "--json"))
        val id = first["notebook"]?.get("id")?.stringValue ?: error("no id")
        assertEquals(JsonValue.Bool(true), first["received"]?.get("created"))
        val firstPages = first["received"]?.get("pages")?.arrayValue?.mapNotNull { it.stringValue } ?: error("no pages")
        LibretaStore(home).use { store ->
            assertEquals(listOf(id), store.notebookLinks().map { it.notebookId })
            val r = store.receiveArchive(b)
            assertEquals(id, r.notebook.id)
            assertEquals(1, r.skippedCount)
            assertEquals(2, r.appendedPageIds.size)
            assertEquals(firstPages + r.appendedPageIds, store.pages(id).map { it.id })
            assertEquals("ok", store.integrityCheck())
        }
        // Back in Swift: everything is there (nothing appended), then a new page arrives after Kotlin's ones.
        val again = JsonValue.parse(libreta(home, "import", b.path, "--json"))
        assertEquals(JsonValue.Num(0.0), again["received"]?.get("appended"))
        assertEquals(JsonValue.Num(3.0), again["received"]?.get("skipped"))
        val sent = JsonValue.parse(libreta(home, "import", page.path, "--json"))
        assertEquals(id, sent["notebook"]?.get("id")?.stringValue)
        assertEquals(JsonValue.Num(1.0), sent["received"]?.get("appended"))
        // The same three receives in Kotlin alone give the same notebook (export bytes modulo ids and timestamps).
        val swiftExport = File(temp("libreta-receive-out"), "s.libreta").also { libreta(home, "export", id, "--output", it.path) }
        val kotlinExport = LibretaStore(temp("libreta-receive-kotlin-")).use { store ->
            val n = store.receiveArchive(a).notebook.id
            store.receiveArchive(b)
            store.receiveArchive(page)
            store.exportNotebook(n)
        }
        assertEquals(ArchiveCanon.pretty(swiftExport.readBytes()), ArchiveCanon.pretty(kotlinExport))
    }

    /** A library where Kotlin received a package: the Swift CLI skips the same keys and appends new ones after them. */
    @Test
    fun swiftCliHonoursKotlinReceives() {
        requireCli()
        val home = temp("libreta-receive-kotlin-lib-")
        val id = LibretaStore(home).use { it.receiveArchive(File(root, "archives/lecturas-a.libreta")).notebook.id }
        val again = JsonValue.parse(libreta(home, "import", File(root, "archives/lecturas-a.libreta").path, "--json"))
        assertEquals(id, again["notebook"]?.get("id")?.stringValue)
        assertEquals(JsonValue.Num(2.0), again["received"]?.get("skipped"))
        val later = JsonValue.parse(libreta(home, "import", File(root, "archives/lecturas-b.libreta").path, "--json"))
        assertEquals(id, later["notebook"]?.get("id")?.stringValue)
        assertEquals(JsonValue.Num(2.0), later["received"]?.get("appended"))
        libreta(home, "check")
    }
}

/** The notebook the Kotlin → Swift cross-checks export: every kind of content the format carries. */
internal object KotlinFixture {
    fun build(store: LibretaStore, root: File): String {
        val n = store.createNotebook(
            "Exportado desde Kotlin · ñandú 🇪🇸", null, CoverSpec(CoverDesign.LEATHER, "#5A1F24"),
            PaperSpec.standard(PaperTemplate.RULED_NARROW, PaperColor.YELLOW, PaperSize.LETTER, margin = true),
        )
        val p1 = store.pages(n.id)[0]
        val p2 = store.addPage(n.id, PagePosition.End, PaperSpec.standard(PaperTemplate.GRID_5, PaperColor.WHITE, PaperSize.A4, PaperOrientation.LANDSCAPE))
        val pdfPages = store.insertPdfPages(File(root, "assets/two-pages.pdf").readBytes(), n.id, PagePosition.End)
        store.setBookmarked(pdfPages[0].id, true)
        val png = store.importImage(File(root, "assets/pixel.png"))
        val pen = (0 until 12).map { i ->
            val d = i.toDouble()
            StrokePoint(72 + d * 7.35, 120 + kotlin.math.sin(d / 2) * 9.5, 0.3 + d * 0.05, 20 + d, 30 + d * 10, d * 8.3)
        }
        store.addElements(
            listOf(
                ElementContent.stroke(StrokeStyle(InkTool.FOUNTAIN, "#1C1C1EFF", 1.4), pen),
                ElementContent.Text(
                    TextData(Rect(72.0, 200.0, 320.0, 80.0), "## Leyes de *Newton*\n\n- F = ma\n- [ ] repasar", font = TextFont.SERIF, size = 16.0),
                ),
                ElementContent.stroke(
                    StrokeStyle(InkTool.MARKER, "#2B59C3FF", 5.0),
                    listOf(StrokePoint(300.0, 300.0), StrokePoint(350.5, 330.25, time = 16.0), StrokePoint(401.05, 299.95, time = 33.0)),
                ),
                ElementContent.Image(ImageData(Rect(400.0, 500.0, 120.0, 90.0), 15.0, Rect(0.0, 0.0, 3.0, 2.0), png.id)),
            ),
            p1.id,
        )
        store.addElements(
            listOf(
                ElementContent.stroke(
                    StrokeStyle(InkTool.HIGHLIGHTER, "#FFE15A59", 14.0),
                    listOf(StrokePoint(30.0, 60.0, 1.0), StrokePoint(270.0, 60.0, 1.0, time = 120.0)),
                ),
                ElementContent.stroke(
                    StrokeStyle(InkTool.PENCIL, "#8E2C2CFF", 2.0),
                    listOf(StrokePoint(10.0, 10.0, 0.5, 40.0, 90.0), StrokePoint(60.0, 40.0, 0.7, 45.0, 95.0, 20.0)),
                ),
            ),
            pdfPages[1].id,
        )
        store.addElements(listOf(ElementContent.Text(TextData(Rect(40.0, 40.0, 200.0, 60.0), "Cuadros *apaisados*", mode = TextMode.PLAIN))), p2.id)
        return n.id
    }
}

/**
 * Canonical form of an archive for comparisons across libraries: ids (random per import) become `@idN` by first
 * appearance in canonical order; timestamps go (imports stamp their own).
 */
internal object ArchiveCanon {
    private val dropped = setOf("createdAt", "updatedAt")

    /**
     * Ids become `@idN` and timestamps go. A pencil stroke without `grain` gets its implicit one (its id's seed) made
     * explicit first: an imported copy (new id) carries the original's seed, and must compare equal to it.
     */
    fun canonical(archive: JsonValue): JsonValue {
        val names = HashMap<String, String>()
        val elements = archive["elements"]?.arrayValue
        val explicit = if (elements == null) archive else JsonValue.Obj(
            archive.objectValue!! + ("elements" to JsonValue.Arr(elements.map { e ->
                val data = e["data"]?.objectValue
                val id = e["id"]?.stringValue
                if (e["kind"]?.stringValue != "stroke" || data == null || id == null || data["tool"]?.stringValue != "pencil" ||
                    data.containsKey("grain")
                ) e else JsonValue.Obj(
                    e.objectValue!! + ("data" to JsonValue.Obj(data + ("grain" to StrokeStyle.grainHex(InkGeometry.seed(id)).json)))
                )
            })),
        )
        fun walk(v: JsonValue): JsonValue = when (v) {
            is JsonValue.Str -> if (IdGenerator.isId(v.value)) names.getOrPut(v.value) { "@id${names.size + 1}" }.json else v
            is JsonValue.Arr -> JsonValue.Arr(v.items.map { walk(it) })
            is JsonValue.Obj -> {
                val out = LinkedHashMap<String, JsonValue>()
                for (k in CanonicalJson.sortedKeys(v.fields)) if (k !in dropped) out[k] = walk(v.fields.getValue(k))
                JsonValue.Obj(out)
            }
            else -> v
        }
        return walk(explicit)
    }

    /** One line per page / element / asset (assets abbreviated), for readable assertion diffs. */
    fun pretty(bytes: ByteArray): String {
        val c = canonical(JsonValue.parse(bytes)) as JsonValue.Obj
        val sb = StringBuilder()
        for (k in CanonicalJson.sortedKeys(c.fields)) {
            val v = c.fields.getValue(k)
            if (v is JsonValue.Arr) {
                sb.append(k).append(":\n")
                for (item in v.items) {
                    val text = if (k == "assets") {
                        val o = (item as JsonValue.Obj).fields
                        "${o["id"]} ${o["mime"]} ${dev.libreta.core.AssetInspector.sha256((o["data"]?.stringValue ?: "").toByteArray())}"
                    } else {
                        CanonicalJson.string(item)
                    }
                    sb.append("  ").append(text).append('\n')
                }
            } else {
                sb.append(k).append(": ").append(CanonicalJson.string(v)).append('\n')
            }
        }
        return sb.toString()
    }
}
