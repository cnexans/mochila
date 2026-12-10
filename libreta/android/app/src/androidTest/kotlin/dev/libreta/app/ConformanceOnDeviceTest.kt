package dev.libreta.app

import android.content.res.AssetManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaStore
import dev.libreta.core.conformance.Conformance
import dev.libreta.core.conformance.RenderConformance
import dev.libreta.core.conformance.ScenarioRun
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * CA3 on Android itself: the shared corpus (`conformance/`) through the Kotlin core on the device — Android's ICU,
 * java.* and bundled SQLite, the app's image codec, and MathJax running in the device's JavaScript engine (math SVG
 * must equal the Swift core's, byte for byte).
 */
@RunWith(AndroidJUnit4::class)
class ConformanceOnDeviceTest {
    companion object {
        lateinit var root: File

        private fun copy(assets: AssetManager, path: String, to: File) {
            val children = assets.list(path).orEmpty()
            if (children.isEmpty()) {
                to.parentFile?.mkdirs()
                assets.open(path).use { input -> to.outputStream().use { input.copyTo(it) } }
            } else {
                for (c in children) copy(assets, "$path/$c", File(to, c))
            }
        }

        /** Every corpus directory the on-device run copies and checks (the JVM runner's list, kept equal below). */
        val directories = listOf("pure", "ink", "handwriting", "scenarios", "archives", "assets") + RenderConformance.directories

        @BeforeClass
        @JvmStatic
        fun setUp() {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            root = File(instrumentation.targetContext.cacheDir, "conformance").apply { deleteRecursively() }
            val assets = instrumentation.context.assets
            for (dir in directories) copy(assets, dir, File(root, dir))
            copy(assets, "schema.json", File(root, "schema.json"))
            System.setProperty("libreta.conformance.dir", root.path)
            assertTrue("MathJax ready on the device", runBlocking { MathSupport.awaitReady(60_000) })
            RenderConformance.mathEngine = MathSupport.engine!!
        }
    }

    private fun report(failures: List<String>) {
        assertEquals("${failures.size} difference(s):\n" + failures.take(30).joinToString("\n"), 0, failures.size)
    }

    private fun runDir(dir: String, tolerance: Double?, keepNames: Boolean) {
        val files = Conformance.fixtures(dir)
        assertTrue("no fixtures in conformance/$dir (packaging)", files.isNotEmpty())
        val failures = ArrayList<String>()
        for (file in files) failures += Conformance.check(file, Conformance.runCases(file, keepNames, failures), tolerance)
        report(failures)
    }

    @Test fun pure() = runDir("pure", null, false)
    @Test fun ink() = runDir("ink", Conformance.INK_TOLERANCE, true)
    @Test fun handwriting() = runDir("handwriting", Conformance.INK_TOLERANCE, true)
    @Test fun paper() = runDir("paper", null, false)
    @Test fun covers() = runDir("covers", null, false)
    @Test fun render() = runDir("render", null, false)
    @Test fun math() = runDir("math", null, false)
    @Test fun pdf() = runDir("pdf", null, false)

    /**
     * A corpus directory added later must be run here too: `conformance-dirs.txt` lists the repository's
     * `conformance/` directories at build time (app/build.gradle.kts, `libretaConformanceIndex`).
     */
    @Test
    fun everyCorpusDirectoryIsRun() {
        val listed = InstrumentationRegistry.getInstrumentation().context.assets.open("conformance-dirs.txt")
            .use { it.readBytes().toString(Charsets.UTF_8) }.lines().filter { it.isNotBlank() }.toSet()
        assertTrue("conformance-dirs.txt is empty", listed.isNotEmpty())
        assertEquals("conformance directories without an on-device run", emptySet<String>(), listed - directories.toSet())
    }

    @Test
    fun schema() {
        val home = Conformance.tempHome()
        try {
            LibretaStore(home).use { store -> report(Conformance.check(File(root, "schema.json"), Conformance.schemaDump(store), expectedOnly = true)) }
        } finally {
            home.deleteRecursively()
        }
    }

    @Test
    fun scenarios() {
        val files = Conformance.fixtures("scenarios")
        assertTrue(files.isNotEmpty())
        val failures = ArrayList<String>()
        for (file in files) {
            val input = Conformance.load(file)
            val home = Conformance.tempHome()
            try {
                ScenarioRun(home, root).use { run ->
                    val outputs = (input["steps"]?.arrayValue ?: emptyList()).mapIndexed { index, step ->
                        jsonObj("step" to index.json, "do" to (step["do"] ?: JsonValue.Null), "out" to run.step(step))
                    }
                    assertEquals(file.name, "ok", run.store.integrityCheck())
                    failures += Conformance.check(file, run.normalize(jsonObj("steps" to JsonValue.Arr(outputs))))
                }
            } finally {
                home.deleteRecursively()
            }
        }
        report(failures)
    }
}
