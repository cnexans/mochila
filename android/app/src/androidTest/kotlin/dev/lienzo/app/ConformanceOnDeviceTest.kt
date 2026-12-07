package dev.lienzo.app

import android.content.res.AssetManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.ConformanceCorpus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files

/**
 * The shared conformance corpus on Android itself: same goldens as the Swift core and the JVM tests, but
 * with Android's ICU regex/BreakIterator, its java.* libraries and the bundled SQLite built for the device.
 */
@RunWith(AndroidJUnit4::class)
class ConformanceOnDeviceTest {
    private fun copy(assets: AssetManager, path: String, to: File) {
        val children = assets.list(path).orEmpty()
        if (children.isEmpty()) {
            to.parentFile?.mkdirs()
            assets.open(path).use { input -> to.outputStream().use { input.copyTo(it) } }
        } else {
            for (c in children) copy(assets, "$path/$c", File(to, c))
        }
    }

    @Test
    fun corpusConformsOnDevice() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val testAssets = instrumentation.context.assets
        val root = File(instrumentation.targetContext.cacheDir, "conformance").apply { deleteRecursively() }
        for (dir in listOf("pure", "scenarios", "archives", "assets", "http")) copy(testAssets, dir, File(root, dir))
        copy(testAssets, "schema.json", File(root, "schema.json"))

        val tmp = instrumentation.targetContext.cacheDir
        val corpus = ConformanceCorpus(root) { Files.createTempDirectory(tmp.toPath(), "lienzo-conformance-").toFile() }
        val cases = corpus.cases()
        assertTrue("corpus not packaged: $cases", cases.count { it.startsWith("scenarios/") } >= 10)
        val failures = cases.associateWith { corpus.run(it) }.filterValues { it.isNotEmpty() }
        assertEquals(
            failures.entries.joinToString("\n\n") { (c, f) -> "$c: ${f.size} difference(s)\n" + f.take(10).joinToString("\n") },
            emptySet<String>(),
            failures.keys,
        )
        root.deleteRecursively()
    }
}
