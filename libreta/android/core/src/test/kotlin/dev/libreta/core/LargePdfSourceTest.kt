package dev.libreta.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.TimeUnit

/**
 * A9 (Libreta SPEC «Core additions for Lecturas»): a synthetic PDF over 400 MB, written into a temporary directory at
 * test time (never committed), is opened, its outline, page 1 text and facts read, its object index read (A10), and
 * one page composed, by a JVM with `-Xmx256m` — so nothing on those paths loads the file whole. The work runs in a child JVM ([main]) because the
 * test JVM's own heap is larger. `LIBRETA_SKIP_LARGE=1` skips it.
 */
class LargePdfSourceTest {
    @Test
    fun largePdfOnSmallHeap() {
        assumeTrue("LIBRETA_SKIP_LARGE=1", System.getenv("LIBRETA_SKIP_LARGE") != "1")
        val dir = kotlin.io.path.createTempDirectory("libreta-large-pdf").toFile()
        try {
            val pdf = File(dir, "grande.pdf")
            write(pdf, BIG_STREAM_BYTES)
            assertTrue("the fixture is over 400 MB", pdf.length() > 400L * 1024 * 1024)
            val java = File(System.getProperty("java.home"), "bin/java").path
            val process = ProcessBuilder(
                java, "-Xmx256m", "-cp", System.getProperty("java.class.path"), LargePdfSourceTest::class.java.name, pdf.path,
            ).redirectErrorStream(true).start()
            val output = process.inputStream.bufferedReader().readText()
            assertTrue("child JVM finished in time", process.waitFor(5, TimeUnit.MINUTES))
            assertEquals(output, 0, process.exitValue())
            val lines = output.lines().filter { it.startsWith("OK ") }.associate { it.removePrefix("OK ").substringBefore('=') to it.substringAfter('=') }
            assertEquals("3", lines["pages"])
            assertEquals("Capítulo uno|1|0", lines["outline"])
            assertEquals("Hola desde la página uno", lines["text"])
            assertEquals("1", lines["images"])
            assertTrue(output, (lines["composed"]?.toIntOrNull() ?: 0) > 200)
            assertEquals("Texto de la página dos", lines["composedText"])
            assertEquals("true|table|3,4,5", lines["index"])
        } finally {
            dir.deleteRecursively()
        }
    }

    companion object {
        /** Size of the page-3 image's raw stream (stored, never decoded by these paths). */
        const val BIG_STREAM_BYTES = 420L * 1024 * 1024

        /**
         * Writes a three-page PDF: page 1 text + a small image + an outline entry, page 2 text, page 3 an image whose
         * stream holds `bigBytes` bytes. Classic cross-reference table with exact offsets.
         */
        fun write(file: File, bigBytes: Long) {
            FileOutputStream(file).buffered(1 shl 20).use { out ->
                var at = 0L
                val offsets = HashMap<Int, Long>()
                fun put(s: String) { val b = s.toByteArray(Charsets.ISO_8859_1); out.write(b); at += b.size }
                fun obj(n: Int, body: String) { offsets[n] = at; put("$n 0 obj\n$body\nendobj\n") }
                fun stream(n: Int, dict: String, data: String) =
                    obj(n, "<< $dict /Length ${data.toByteArray(Charsets.ISO_8859_1).size} >>\nstream\n$data\nendstream")
                put("%PDF-1.4\n%âãÏÓ\n")
                obj(1, "<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R >>")
                obj(2, "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>")
                obj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 6 0 R " +
                    "/Resources << /Font << /F1 7 0 R >> /XObject << /Im1 8 0 R >> >> >>")
                obj(4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 9 0 R /Resources << /Font << /F1 7 0 R >> >> >>")
                obj(5, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 11 0 R /Resources << /XObject << /Big 12 0 R >> >> >>")
                // «Hola desde la página uno» in WinAnsi (á = \341).
                stream(6, "", "BT /F1 18 Tf 72 700 Td (Hola desde la p\\341gina uno) Tj ET\nq 100 0 0 100 72 400 cm /Im1 Do Q")
                obj(7, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
                stream(8, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8", "\u0000ÿÿ\u0000")
                stream(9, "", "BT /F1 18 Tf 72 700 Td (Texto de la p\\341gina dos) Tj ET")
                obj(10, "<< /Type /Outlines /First 13 0 R /Last 13 0 R /Count 1 >>")
                stream(11, "", "q 612 0 0 792 0 0 cm /Big Do Q")
                offsets[12] = at
                put("12 0 obj\n<< /Type /XObject /Subtype /Image /Width 20480 /Height ${bigBytes / 20480} /ColorSpace /DeviceGray " +
                    "/BitsPerComponent 8 /Length $bigBytes >>\nstream\n")
                val zeros = ByteArray(1 shl 20)
                var left = bigBytes
                while (left > 0) { val n = minOf(left, zeros.size.toLong()).toInt(); out.write(zeros, 0, n); at += n; left -= n }
                put("\nendstream\nendobj\n")
                obj(13, "<< /Title (Cap\\355tulo uno) /Parent 10 0 R /Dest [3 0 R /Fit] >>")
                val xref = at
                put("xref\n0 14\n0000000000 65535 f \n")
                for (n in 1..13) put(String.format("%010d 00000 n \n", offsets.getValue(n)))
                put("trailer\n<< /Size 14 /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n")
            }
        }

        /** Child JVM: reads `args[0]` with Lecturas' limits and prints `OK key=value` lines. */
        @JvmStatic
        fun main(args: Array<String>) {
            val f = File(args[0])
            val limits = PdfLimits(2L shl 30, 10_000)
            PdfImporter.open(f, limits).use { file ->
                println("OK pages=${file.pageCount}")
                val outline = PdfOutline.read(file)
                println("OK outline=${outline.joinToString(";") { "${it.title}|${it.level}|${it.pageIndex}" }}")
                val session = PdfTextExtractor.session(file, ExtractionLimits.LECTURAS)
                println("OK text=${session.text(0).trim()}")
                val facts = PdfPageFacts.facts(file, 0, ExtractionLimits.LECTURAS)
                println("OK images=${facts.images}")
            }
            PdfSource.file(f).use { src ->
                val index = PdfObjectIndex.read(src)
                println("OK index=${index.verified}|${index.lastSection.raw}|${index.pages.joinToString(",") { it.number.toString() }}")
            }
            val out = ByteArrayOutputStream()
            PdfSource.file(f).use { src ->
                PdfComposer.compose(listOf(src), listOf(PdfComposer.OutputPage(612.0, 792.0, listOf(PdfComposer.Layer(0, 1)))), out, limits = limits)
            }
            println("OK composed=${out.size()}")
            val composed = PdfImporter.open(out.toByteArray())
            println("OK composedText=${PdfTextExtractor.session(composed).text(0).trim()}")
            System.out.flush()
        }
    }
}
