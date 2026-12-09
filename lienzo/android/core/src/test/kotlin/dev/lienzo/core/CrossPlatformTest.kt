package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern

/**
 * `.lienzo` interchange between the Swift CLI and the Kotlin port (the only way content moves between the
 * Mac and Android in stage 1):
 *  - an archive exported by `lienzo export` imports in Kotlin exactly as `lienzo import` imports it;
 *  - an archive exported by Kotlin imports with `lienzo import`, identically to a Kotlin import.
 * "Identically" = both libraries re-export the same archive modulo ids and timestamps ([ArchiveCanon]).
 *
 * The CLI comes from the `lienzo.cli` system property (`LIENZO_CLI`, set by `make conformance`); without it
 * the CLI cases are skipped. Every library lives in a fresh temporary directory.
 */
class CrossPlatformTest {
    private val temps = ArrayList<File>()

    private fun temp(prefix: String): File = Files.createTempDirectory(prefix).toFile().also { temps.add(it) }

    @After
    fun cleanup() {
        temps.forEach { it.deleteRecursively() }
    }

    private val cli: File? = System.getProperty("lienzo.cli")?.let(::File)?.takeIf { it.canExecute() }

    /** Runs the Swift CLI on the library `home`; returns stdout (asserts exit 0). */
    private fun lienzo(home: File, vararg args: String): String {
        val exe = cli ?: error("no CLI")
        val pb = ProcessBuilder(listOf(exe.path) + args)
        pb.environment().apply {
            put("LIENZO_HOME", home.path)
            put("LIENZO_NO_NETWORK", "1")
            put("LIENZO_NO_OPEN", "1")
            put("LIENZO_ACTOR", "user")
        }
        val err = File(temp("lienzo-cli-err"), "stderr")
        pb.redirectError(err)
        val p = pb.start()
        val out = p.inputStream.bufferedReader().readText()
        assertTrue("lienzo ${args.joinToString(" ")} timed out", p.waitFor(60, TimeUnit.SECONDS))
        assertEquals("lienzo ${args.joinToString(" ")} failed: ${err.readText()}", 0, p.exitValue())
        return out
    }

    /** Imports `archive` into a fresh Swift library and re-exports the imported tree. */
    private fun swiftRoundTrip(archive: File): JsonValue {
        val home = temp("lienzo-swift-")
        val result = Json.parse(lienzo(home, "import", archive.path, "--format", "json"))
        val root = result.requireStr("rootBoardId")
        val out = File(temp("lienzo-swift-out"), "re.lienzo")
        lienzo(home, "export", root, "--with-children", "--format", "lienzo", "--output", out.path)
        return Json.parse(out.readBytes())
    }

    /** Imports `archive` into a fresh Kotlin library and re-exports the imported tree. */
    private fun kotlinRoundTrip(archive: ByteArray): JsonValue = LienzoStore(temp("lienzo-kotlin-")).use { store ->
        store.postsNotifications = false
        val decoded = LienzoArchive.decode(archive)
        val r = store.write(Actor.USER) { it.importArchive(decoded, null, null) }.value
        assertEquals(decoded.boards.size, r.boardCount)
        assertEquals(decoded.items.size, r.itemCount)
        assertEquals(decoded.connections.size, r.connectionCount)
        Json.parse(store.exportArchive(r.rootBoardId, withChildren = true).encoded())
    }

    @Test
    fun swiftCliArchiveFixtureImportsInKotlin() {
        // conformance/archives/swift-cli.lienzo was written by `lienzo export`: it must import cleanly and
        // keep its whole structure (also covered step by step by scenario s09).
        val file = File(ConformanceTest.root, "archives/swift-cli.lienzo")
        val original = ArchiveCanon.canonical(Json.parse(file.readBytes()))
        val reexported = ArchiveCanon.canonical(kotlinRoundTrip(file.readBytes()))
        assertEquals(ArchiveCanon.pretty(original), ArchiveCanon.pretty(reexported))
    }

    @Test
    fun kotlinArchiveFixtureIsCurrent() {
        val file = File(ConformanceTest.root, "archives/kotlin-core.lienzo")
        val fresh = LienzoStore(temp("lienzo-kotlin-fixture-")).use { store ->
            store.postsNotifications = false
            val root = KotlinFixture.build(store, File(ConformanceTest.root, "assets/pixel.png"))
            store.exportArchive(root, withChildren = true).encoded()
        }
        if (System.getProperty("lienzo.conformance.record") == "1") {
            file.writeBytes(fresh)
            return
        }
        assertTrue("missing ${file.path}: record it with LIENZO_CONFORMANCE_RECORD=1 ./gradlew :core:test", file.exists())
        assertEquals(
            "kotlin-core.lienzo is stale: re-record it (LIENZO_CONFORMANCE_RECORD=1), then the Swift goldens",
            ArchiveCanon.pretty(ArchiveCanon.canonical(Json.parse(fresh))),
            ArchiveCanon.pretty(ArchiveCanon.canonical(Json.parse(file.readBytes()))),
        )
    }

    @Test
    fun swiftExportImportsIdenticallyInKotlin() {
        assumeTrue("set LIENZO_CLI to run the Swift CLI cross-checks", cli != null)
        val home = temp("lienzo-swift-src-")
        val pixel = File(ConformanceTest.root, "assets/pixel.png")
        val root = Json.parse(lienzo(home, "board", "new", "Desde Swift", "--format", "json"))
        val rootId = root["board"]?.str("id") ?: root.requireStr("id")
        val plan = """
            {"ops":[
             {"op":"board_new","title":"Hija Swift","ref":"child","at":[0,700]},
             {"op":"add","text":"Dentro de la hija","board":"${'$'}child","ref":"inner","at":[0,0]},
             {"op":"add","kind":"column","title":"Columna","ref":"col","at":[0,0]},
             {"op":"add","text":"En columna","in":"${'$'}col"},
             {"op":"add","text":"Nota **principal**\nsegunda línea con [[Hija Swift]] ñandú 🇪🇸","ref":"main","at":[400,0],"color":"yellow"},
             {"op":"add","kind":"image","path":"${pixel.path}","ref":"img","at":[800,0]},
             {"op":"add","kind":"video","url":"https://youtu.be/dQw4w9WgXcQ","title":"Vídeo","ref":"vid","at":[1200,0]},
             {"op":"add","kind":"link","url":"https://example.org/a?b=1","title":"Web","summary":"Resumen","at":[1600,0]},
             {"op":"link","to":"${'$'}inner","at":[2000,0]},
             {"op":"connect","from":"${'$'}main","to":"${'$'}img","label":"enlaza","style":"dashed","color":"blue"},
             {"op":"connect","from":"${'$'}col","to":"${'$'}vid"}
            ]}
        """.trimIndent()
        val planFile = File(temp("lienzo-plan"), "plan.json").apply { writeText(plan) }
        lienzo(home, "apply", rootId, "--file", planFile.path, "--no-fetch", "--format", "json")
        val export = File(temp("lienzo-swift-export"), "swift.lienzo")
        lienzo(home, "export", rootId, "--with-children", "--format", "lienzo", "--output", export.path)

        val bySwift = ArchiveCanon.canonical(swiftRoundTrip(export))
        val byKotlin = ArchiveCanon.canonical(kotlinRoundTrip(export.readBytes()))
        assertEquals(ArchiveCanon.pretty(bySwift), ArchiveCanon.pretty(byKotlin))
        // And nothing is lost on the way.
        assertEquals(ArchiveCanon.pretty(ArchiveCanon.canonical(Json.parse(export.readBytes()))), ArchiveCanon.pretty(byKotlin))
    }

    @Test
    fun kotlinExportImportsWithSwiftCli() {
        assumeTrue("set LIENZO_CLI to run the Swift CLI cross-checks", cli != null)
        val bytes = LienzoStore(temp("lienzo-kotlin-src-")).use { store ->
            store.postsNotifications = false
            val root = KotlinFixture.build(store, File(ConformanceTest.root, "assets/pixel.png"))
            store.export(root, ExportFormat.LIENZO, withChildren = true)
        }
        val file = File(temp("lienzo-kotlin-export"), "kotlin.lienzo").apply { writeBytes(bytes) }

        val bySwift = ArchiveCanon.canonical(swiftRoundTrip(file))
        val byKotlin = ArchiveCanon.canonical(kotlinRoundTrip(bytes))
        assertEquals(ArchiveCanon.pretty(byKotlin), ArchiveCanon.pretty(bySwift))
        assertEquals(ArchiveCanon.pretty(ArchiveCanon.canonical(Json.parse(bytes))), ArchiveCanon.pretty(bySwift))
    }
}

/** The library behind conformance/archives/kotlin-core.lienzo (and the Kotlin → Swift cross-check). */
internal object KotlinFixture {
    /** Builds the fixture tree in `store`; returns the root board id. */
    fun build(store: LienzoStore, pixel: File): String {
        val root = store.write(Actor.USER, "fixture") { it.createBoard("Exportado desde Kotlin") }.value.board.id
        val plan = Plan.parse(
            """
            {"ops":[
             {"op":"board_new","title":"Hija Kotlin","ref":"child","at":[0,700]},
             {"op":"add","text":"Dentro de la hija","board":"${'$'}child","ref":"inner","at":[0,0]},
             {"op":"add","kind":"column","title":"Columna","ref":"col","at":[0,0],"color":"purple"},
             {"op":"add","text":"En columna","in":"${'$'}col"},
             {"op":"add","text":"Segunda en columna","in":"${'$'}col"},
             {"op":"add","text":"Nota **principal**\nsegunda línea con [[Hija Kotlin]] ñandú 🇪🇸","ref":"main","at":[400,0],"color":"yellow"},
             {"op":"add","kind":"image","path":${Json.encode(JsonValue.Str(pixel.path))},"ref":"img","at":[800,0]},
             {"op":"add","kind":"video","url":"https://www.youtube.com/watch?v=dQw4w9WgXcQ","title":"Vídeo","ref":"vid","at":[1200,0]},
             {"op":"add","kind":"link","url":"https://example.org/a?b=1","title":"Web","summary":"Resumen","siteName":"Example","at":[1600,0]},
             {"op":"link","to":"${'$'}inner","at":[2000,0]},
             {"op":"connect","from":"${'$'}main","to":"${'$'}img","label":"enlaza","style":"dashed","color":"blue"}
            ]}
            """.trimIndent(),
        )
        val r = store.apply(plan, root, Actor.USER, "fixture")
        val main = r.refs.getValue("main")
        val child = r.refs.getValue("child")
        val inner = r.refs.getValue("inner")
        store.write(Actor.USER) {
            it.editItem(main, ItemPatch(text = "Nota **principal**\nsegunda línea con [[Hija Kotlin]] ñandú 🇪🇸\nver ${DeepLink.item(child, inner)}"))
        }
        return root
    }
}

/**
 * Canonical form of an archive for comparisons across libraries: ids (random per import) become structural
 * names; timestamps, entity versions and authorship go; lists are sorted by name.
 */
internal object ArchiveCanon {
    private val idRegex = Pattern.compile("(?<![A-Za-z0-9])[a-km-np-z2-9]{10}(?![A-Za-z0-9])")
    // Imports start every entity at version 1 and stamp the importer as author: not part of the content.
    private val dropped = setOf("createdAt", "updatedAt", "exportedAt", "updatedBy", "version")

    fun canonical(archive: JsonValue): JsonValue {
        val boards = archive["boards"]?.arrayValue ?: emptyList()
        val items = archive["items"]?.arrayValue ?: emptyList()
        val connections = archive["connections"]?.arrayValue ?: emptyList()
        val byId = boards.associateBy { it.requireStr("id") }
        val names = HashMap<String, String>()
        fun boardPath(id: String, depth: Int = 0): String {
            val b = byId[id] ?: return "?"
            val parent = b.str("parentId")
            return if (parent == null || parent !in byId || depth > boards.size) "/" + b.requireStr("title")
            else boardPath(parent, depth + 1) + "/" + b.requireStr("title")
        }
        for (b in boards) names[b.requireStr("id")] = "B" + boardPath(b.requireStr("id"))
        for (i in items) {
            val n = "I:" + (names[i.requireStr("boardId")] ?: "?") + ":" + i.requireStr("kind") + "@" + num(i["x"]) + "," + num(i["y"])
            names[i.requireStr("id")] = n
        }
        for (i in items) {
            val parent = i.str("parentItemId") ?: continue
            // Column children share the column's auto layout: name them by column and order.
            names[i.requireStr("id")] = (names[parent] ?: "?") + "/" + i.requireStr("kind") + "#" + num(i["sortIndex"])
        }
        for (c in connections) {
            names[c.requireStr("id")] = "C:" + (names[c.requireStr("fromId")] ?: "?") + "->" + (names[c.requireStr("toId")] ?: "?")
        }
        fun rename(v: JsonValue): JsonValue = when (v) {
            is JsonValue.Str -> JsonValue.Str(replaceIds(v.value, names))
            is JsonValue.Arr -> JsonValue.Arr(v.items.map(::rename))
            is JsonValue.Obj -> JsonValue.Obj(v.fields.filterKeys { it !in dropped }.mapValues { rename(it.value) }.toSortedMap())
            else -> v
        }
        fun sorted(list: List<JsonValue>, key: (JsonValue) -> String) = JsonValue.Arr(list.map(::rename).sortedBy(key))
        return jsonObject(
            "format" to (archive["format"] ?: JsonValue.Null),
            "version" to (archive["version"] ?: JsonValue.Null),
            "root" to rename(archive["root"] ?: JsonValue.Null),
            "boards" to sorted(boards) { it.str("id") ?: "" },
            "items" to sorted(items) { it.str("id") ?: "" },
            "connections" to sorted(connections) { it.str("id") ?: "" },
            "assets" to sorted(archive["assets"]?.arrayValue ?: emptyList()) { it.str("id") ?: "" },
        )
    }

    fun pretty(v: JsonValue): String = Json.encode(v, pretty = true)

    private fun num(v: JsonValue?): String = v?.doubleValue?.let(::swiftDouble) ?: "-"

    private fun replaceIds(s: String, names: Map<String, String>): String {
        val m = idRegex.matcher(s)
        val out = StringBuilder()
        var last = 0
        while (m.find()) {
            val name = names[m.group()] ?: continue
            out.append(s, last, m.start()).append(name)
            last = m.end()
        }
        return out.append(s, last, s.length).toString()
    }
}
