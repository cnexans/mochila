package dev.libreta.core

import java.io.File
import java.util.concurrent.TimeUnit

/**
 * [MathEngine] for JVM tests: the output of the shared MathJax bundle (shared/mathjax/mathjax-tex-svg.js) cached in
 * `src/test/resources/mathjax-cache.json`, keyed by the bundle's sha256 (shared/mathjax/VERSION). The JVM has no
 * JavaScript engine of its own; the app runs the same bundle in androidx.javascriptengine, and Swift in
 * JavaScriptCore, so the cache pins exactly what both platforms typeset.
 *
 * A formula missing from the cache (or a stale cache) is typeset with Node.js when it is installed (`node` on the
 * PATH or `LIBRETA_NODE`); with `LIBRETA_MATHJAX_RECORD=1` the cache file is rewritten at the end ([save]).
 * Without Node, a miss fails the test with instructions.
 */
class CachedMathEngine(private val cacheFile: File, private val bundle: File, versionFile: File) : MathEngine {
    val bundleSha: String = versionFile.takeIf { it.isFile }?.readLines()
        ?.firstOrNull { it.startsWith("sha256 ") }?.split(" ")?.getOrNull(1) ?: "unknown"

    private val entries = sortedMapOf<String, String>()
    private var dirty = false

    init {
        if (cacheFile.isFile) {
            val json = JsonValue.parse(cacheFile.readBytes())
            if (json["bundleSha256"]?.stringValue == bundleSha) {
                json["entries"]?.objectValue?.forEach { (k, v) -> v.stringValue?.let { entries[k] = it } }
            } else {
                dirty = true
            }
        } else {
            dirty = true
        }
    }

    val isDirty: Boolean get() = dirty

    @Synchronized
    override fun typeset(tex: String, display: Boolean): String {
        val key = key(tex, display)
        entries[key]?.let { return it }
        val raw = node(tex, display)
            ?: throw AssertionError(
                "MathJax output for ${if (display) "display" else "inline"} «$tex» is not in ${cacheFile.name} and Node.js " +
                    "is not available: run LIBRETA_MATHJAX_RECORD=1 ./gradlew :core:test with node on the PATH",
            )
        entries[key] = raw
        dirty = true
        return raw
    }

    /** Typesets every cached formula again with Node (null without Node): the keys whose output changed. */
    fun verifyWithNode(): List<String>? {
        if (nodeExecutable() == null) return null
        return entries.entries.filter { (k, v) -> node(k.substring(2), k[0] == 'D') != v }.map { it.key }
    }

    /** Writes the cache (sorted keys, one entry per line) when it changed. */
    @Synchronized
    fun save() {
        if (!dirty) return
        val sb = StringBuilder()
        sb.append("{\n  \"bundleSha256\": ").append(CanonicalJson.string(bundleSha.json)).append(",\n  \"entries\": {")
        entries.entries.forEachIndexed { i, (k, v) ->
            sb.append(if (i == 0) "\n    " else ",\n    ")
            sb.append(CanonicalJson.string(k.json)).append(": ").append(CanonicalJson.string(v.json))
        }
        sb.append("\n  }\n}\n")
        cacheFile.parentFile.mkdirs()
        cacheFile.writeText(sb.toString())
        dirty = false
    }

    private fun key(tex: String, display: Boolean) = (if (display) "D|" else "I|") + tex

    private fun nodeExecutable(): String? {
        System.getenv("LIBRETA_NODE")?.takeIf { File(it).canExecute() }?.let { return it }
        val path = System.getenv("PATH") ?: return null
        return path.split(File.pathSeparator).map { File(it, "node") }.firstOrNull { it.canExecute() }?.path
    }

    /** One `LibretaMath.typeset` call in a fresh Node process (no state carried between formulas). */
    private fun node(tex: String, display: Boolean): String? {
        val exe = nodeExecutable() ?: return null
        val script = """
            const fs = require('fs'); const vm = require('vm');
            vm.runInThisContext(fs.readFileSync(process.argv[1], 'utf8'));
            const input = JSON.parse(fs.readFileSync(0, 'utf8'));
            process.stdout.write(globalThis.LibretaMath.typeset(input.tex, input.display));
        """.trimIndent()
        val p = ProcessBuilder(exe, "-e", script, bundle.path).redirectErrorStream(false).start()
        p.outputStream.use { it.write(CanonicalJson.bytes(jsonObj("tex" to tex.json, "display" to display.json))) }
        val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
        p.errorStream.readBytes()
        check(p.waitFor(60, TimeUnit.SECONDS) && p.exitValue() == 0) { "node failed typesetting «$tex»" }
        return out
    }
}
