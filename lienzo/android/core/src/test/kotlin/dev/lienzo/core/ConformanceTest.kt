package dev.lienzo.core

import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized
import java.io.File
import java.nio.file.Files

/**
 * The shared conformance corpus (`conformance/`, goldens recorded from LienzoCore) against the Kotlin port
 * on the JVM: one JUnit case per fixture file, all of which must pass.
 */
@RunWith(Parameterized::class)
class ConformanceTest(private val case: String) {
    companion object {
        val root: File by lazy {
            val dir = System.getProperty("lienzo.conformance.dir") ?: error("lienzo.conformance.dir is not set")
            File(dir).also { require(it.isDirectory) { "conformance dir not found: $it" } }
        }

        private val corpus by lazy {
            // Pixels of re-encoded previews (Android uses BitmapFactory / PdfRenderer instead).
            JvmPreviewImaging.installIfNeeded()
            ConformanceCorpus(root) { Files.createTempDirectory("lienzo-conformance-").toFile() }
        }

        @JvmStatic
        @Parameterized.Parameters(name = "{0}")
        fun cases(): List<String> = corpus.cases()
    }

    @Test
    fun conforms() {
        val failures = corpus.run(case)
        if (failures.isNotEmpty()) fail("$case: ${failures.size} difference(s)\n" + failures.take(25).joinToString("\n"))
    }
}
