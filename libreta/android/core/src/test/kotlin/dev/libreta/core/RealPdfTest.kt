package dev.libreta.core

import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * Optional check against a real PDF that is not part of the repository (review round 6: a scanned book whose OCR
 * text lives in Form XObjects). Skipped unless `LIBRETA_REAL_PDF` names a file; `LIBRETA_REAL_PDF_WORDS` lists words
 * (comma-separated) that must be found after importing it; with `LIBRETA_REAL_PDF_DUMP` the page texts are written
 * there (one page per line, `\n` escaped) to diff with the Swift core's. Prints the import time. Swift twin:
 * `PDFTests.test_realPDFFromTheEnvironment`.
 */
class RealPdfTest {
    @Test
    fun importsAndFindsWords() {
        val path = System.getenv("LIBRETA_REAL_PDF")
        assumeTrue("LIBRETA_REAL_PDF not set", !path.isNullOrEmpty())
        val file = File(path!!)
        assumeTrue("$path does not exist", file.isFile)
        val words = System.getenv("LIBRETA_REAL_PDF_WORDS").orEmpty().split(',').map { it.trim() }.filter { it.isNotEmpty() }
        val home = Files.createTempDirectory("libreta-real-pdf").toFile()
        JvmImageCodec.install()
        val store = LibretaStore(home)
        try {
            val t0 = System.nanoTime()
            val result = store.importPdf(file)
            val seconds = (System.nanoTime() - t0) / 1e9
            println(String.format(java.util.Locale.ROOT, "[real-pdf] %s: %d pages imported in %.2f s", file.name, result.pages.size, seconds))
            System.getenv("LIBRETA_REAL_PDF_DUMP")?.takeIf { it.isNotEmpty() }?.let { out ->
                val texts = PdfTextExtractor.pageTexts(file.readBytes())
                File(out).writeText(texts.joinToString("\n") { it.replace("\\", "\\\\").replace("\n", "\\n") } + "\n")
            }
            for (w in words) {
                val hits = store.search(w)
                println("[real-pdf] «$w»: ${hits.size} hits; first: ${hits.firstOrNull()?.let { "p. ${it.pageNumber}: ${it.text}" }}")
                assertTrue("«$w» not found", hits.isNotEmpty())
            }
        } finally {
            store.close()
            home.deleteRecursively()
        }
    }
}
