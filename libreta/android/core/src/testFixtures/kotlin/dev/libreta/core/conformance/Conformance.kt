package dev.libreta.core.conformance

import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import java.io.File
import kotlin.math.abs

/**
 * The Kotlin runner of the shared conformance corpus (`conformance/`, see conformance/README.md): the same fixtures,
 * the same functions and the same expected outputs as the Swift runner (Tests/LibretaCoreTests/Conformance). Expected
 * files are recorded by the Swift runner only; this one never writes them.
 *
 * Pure functions dispatch by name to [StoragePure], [InkConformance], [RenderConformance] and
 * [HandwritingConformance]; scenarios run through
 * [ScenarioRun].
 */
object Conformance {
    /** `conformance/` at the repository root: the `libreta.conformance.dir` system property, else found upwards. */
    val root: File by lazy {
        System.getProperty("libreta.conformance.dir")?.let { File(it) }?.takeIf { it.isDirectory }
            ?: generateSequence(File("").absoluteFile) { it.parentFile }
                .map { File(it, "conformance") }
                .firstOrNull { File(it, "pure").isDirectory }
            ?: error("conformance/ not found: set -Dlibreta.conformance.dir")
    }

    /** Ink fixtures compare numbers with this tolerance (docs/SPEC.md "Ink"); everything else exactly. */
    const val INK_TOLERANCE = 0.02

    fun runPure(fn: String, input: JsonValue): JsonValue =
        StoragePure.run(fn, input, root)
            ?: InkConformance.run(fn, input, root)
            ?: RenderConformance.run(fn, input, root)
            ?: HandwritingConformance.run(fn, input, root)
            ?: throw LibretaException.invalid("conformance: unknown fn $fn")

    fun errorJson(e: LibretaException): JsonValue = e.jsonObject

    /** The `*.json` inputs of `conformance/<dir>` (expected files excluded), by name. */
    fun fixtures(dir: String): List<File> =
        (File(root, dir).listFiles() ?: emptyArray())
            .filter { it.name.endsWith(".json") && !it.name.endsWith(".expected.json") }
            .sortedBy { it.name }

    fun load(file: File): JsonValue = JsonValue.parse(file.readBytes())

    fun expectedFile(file: File): File = File(file.parentFile, file.name.removeSuffix(".json") + ".expected.json")

    /**
     * Runs a `{cases: [{fn, in, name?}]}` fixture: `{results: [{fn, out, name?}]}`. Errors of the core become
     * `{"error": …}` outputs; anything else is a harness failure (reported in [failures]).
     */
    fun runCases(file: File, keepNames: Boolean, failures: MutableList<String>): JsonValue {
        val cases = load(file)["cases"]?.arrayValue
        if (cases == null) {
            failures += "${file.name}: no cases"
            return JsonValue.Null
        }
        val outputs = cases.mapIndexed { index, c ->
            val fn = c["fn"]?.stringValue ?: ""
            val out = try {
                runPure(fn, c["in"] ?: JsonValue.Null)
            } catch (e: LibretaException) {
                errorJson(e)
            } catch (t: Throwable) {
                failures += "${file.name} case #$index ($fn): $t"
                JsonValue.Null
            }
            val o = linkedMapOf("fn" to fn.json, "out" to out)
            if (keepNames) c["name"]?.let { o["name"] = it }
            JsonValue.Obj(o)
        }
        return jsonObj("results" to JsonValue.Arr(outputs))
    }

    /** Differences between `<file>.expected.json` and [actual] (numbers exactly, or within [tolerance]). */
    fun check(file: File, actual: JsonValue, tolerance: Double? = null, expectedOnly: Boolean = false): List<String> {
        val expected = if (expectedOnly) file else expectedFile(file)
        if (!expected.isFile) return listOf("missing ${expected.name}: record it with the Swift runner (LIBRETA_CONFORMANCE_RECORD=1)")
        val out = ArrayList<String>()
        compare(load(expected), actual, "$", tolerance, out)
        return out.map { "${file.parentFile.name}/${file.name}: $it" }
    }

    fun compare(e: JsonValue, a: JsonValue, path: String, tolerance: Double?, out: MutableList<String>) {
        when {
            e is JsonValue.Obj && a is JsonValue.Obj -> {
                for (k in (e.fields.keys + a.fields.keys).sorted()) {
                    val ev = e.fields[k]
                    val av = a.fields[k]
                    when {
                        ev == null -> out += "$path.$k: unexpected key"
                        av == null -> out += "$path.$k: missing"
                        else -> compare(ev, av, "$path.$k", tolerance, out)
                    }
                }
            }
            e is JsonValue.Arr && a is JsonValue.Arr -> {
                if (e.items.size != a.items.size) out += "$path: ${e.items.size} items expected, got ${a.items.size}"
                for (i in 0 until minOf(e.items.size, a.items.size)) compare(e.items[i], a.items[i], "$path[$i]", tolerance, out)
            }
            tolerance != null && e is JsonValue.Num && a is JsonValue.Num -> {
                if (!(abs(e.value - a.value) <= tolerance + 1e-9)) out += "$path: expected ${e.value}, got ${a.value}"
            }
            else -> if (e != a) out += "$path: expected ${short(e)}, got ${short(a)}"
        }
    }

    private fun short(v: JsonValue): String {
        val s = CanonicalJson.string(v)
        return if (s.length > 300) s.take(300) + "…" else s
    }

    /** `schema.json`: user_version, the schema objects (FTS5 shadow tables excluded) and every table's columns. */
    fun schemaDump(store: LibretaStore): JsonValue = StoreAccess.schemaDump(store)

    fun tempHome(prefix: String = "libreta-conformance-"): File =
        java.nio.file.Files.createTempDirectory(prefix).toFile()
}
