package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import dev.libreta.core.conformance.RenderConformance
import dev.libreta.core.conformance.ScenarioRun
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.BeforeClass
import org.junit.Test
import java.io.File

/**
 * The shared conformance corpus (`conformance/`, conformance/README.md) through the Kotlin core: the same fixtures
 * and expected outputs as the Swift `ConformanceTests`. Expected files are recorded by the Swift runner only.
 */
class ConformanceTest {
    companion object {
        val root: File get() = Conformance.root
        lateinit var math: CachedMathEngine

        @BeforeClass
        @JvmStatic
        fun setUp() {
            JvmImageCodec.install()
            val repo = root.parentFile
            val cache = System.getProperty("libreta.mathjax.cache")?.let(::File) ?: File("src/test/resources/mathjax-cache.json")
            math = CachedMathEngine(cache, File(repo, "shared/mathjax/mathjax-tex-svg.js"), File(repo, "shared/mathjax/VERSION"))
            RenderConformance.mathEngine = math
        }

        @AfterClass
        @JvmStatic
        fun tearDown() {
            if (System.getProperty("libreta.mathjax.record") == "1") math.save()
        }
    }

    private fun report(failures: List<String>) {
        if (failures.isNotEmpty()) {
            fail("${failures.size} difference(s):\n" + failures.take(40).joinToString("\n"))
        }
    }

    private fun runCaseDirectory(dir: String, tolerance: Double?, keepNames: Boolean) {
        val files = Conformance.fixtures(dir)
        assertTrue("no fixtures in conformance/$dir", files.isNotEmpty())
        val failures = ArrayList<String>()
        for (file in files) {
            val actual = Conformance.runCases(file, keepNames, failures)
            failures += Conformance.check(file, actual, tolerance)
        }
        report(failures)
    }

    @Test
    fun pureFunctions() = runCaseDirectory("pure", null, keepNames = false)

    @Test
    fun inkCorpus() = runCaseDirectory("ink", Conformance.INK_TOLERANCE, keepNames = true)

    @Test
    fun handwriting() = runCaseDirectory("handwriting", Conformance.INK_TOLERANCE, keepNames = true)

    @Test
    fun paper() = runCaseDirectory("paper", null, keepNames = false)

    @Test
    fun covers() = runCaseDirectory("covers", null, keepNames = false)

    @Test
    fun render() = runCaseDirectory("render", null, keepNames = false)

    @Test
    fun math() = runCaseDirectory("math", null, keepNames = false)

    @Test
    fun pdf() = runCaseDirectory("pdf", null, keepNames = false)

    @Test
    fun everyCorpusDirectoryIsRun() {
        // `sync` is run by dev.libreta:sync (LibretaSyncExportTest, LibretaSyncApplyTest), which this module cannot see.
        val known = setOf("pure", "ink", "handwriting", "scenarios", "archives", "assets", "sync") + RenderConformance.directories
        val dirs = root.listFiles()!!.filter { it.isDirectory }.map { it.name }.toSet()
        assertEquals("conformance directories without a Kotlin runner", emptySet<String>(), dirs - known)
    }

    @Test
    fun schema() {
        val home = Conformance.tempHome()
        try {
            LibretaStore(home).use { store ->
                report(Conformance.check(File(root, "schema.json"), Conformance.schemaDump(store), expectedOnly = true))
            }
        } finally {
            home.deleteRecursively()
        }
    }

    @Test
    fun scenarios() {
        val files = Conformance.fixtures("scenarios")
        assertTrue("no scenarios", files.isNotEmpty())
        val failures = ArrayList<String>()
        for (file in files) {
            val input = Conformance.load(file)
            val home = Conformance.tempHome()
            try {
                ScenarioRun(home, root).use { run ->
                    val outputs = (input["steps"]?.arrayValue ?: emptyList()).mapIndexed { index, step ->
                        val out = run.step(step)
                        jsonObj("step" to index.json, "do" to (step["do"] ?: JsonValue.Null), "out" to out)
                    }
                    assertEquals(file.name, "ok", run.store.integrityCheck())
                    assertEquals(file.name, emptyList<String>(), run.store.foreignKeyCheck())
                    failures += Conformance.check(file, run.normalize(jsonObj("steps" to JsonValue.Arr(outputs))))
                }
            } finally {
                home.deleteRecursively()
            }
        }
        report(failures)
    }

    /** The MathJax cache still matches the bundle (only checkable with Node.js installed). */
    @Test
    fun mathCacheMatchesBundle() {
        val changed = math.verifyWithNode() ?: return
        assertEquals("cached MathJax output differs from the bundle: re-record with LIBRETA_MATHJAX_RECORD=1", emptyList<String>(), changed)
    }
}
