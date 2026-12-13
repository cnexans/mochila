package dev.libreta.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream

/**
 * A10 of Libreta SPEC «Core additions for Lecturas» (Kotlin side; Swift `LecturasSenderTests`): the object index on a
 * classic file, the dictionary and writer API, and hostile numbers (negative or huge offsets, lengths, `/Index` and
 * object-stream offsets) that must be refused or ignored exactly like the Swift core. The structures of
 * conformance/pdf/objindex.json are pinned there for both cores.
 */
@OptIn(LibretaInternalApi::class)
class PdfObjectIndexTest {
    private fun classic(objects: List<String>, trailerExtra: String = ""): ByteArray {
        val out = StringBuilder("%PDF-1.7\n")
        val offsets = ArrayList<Int>()
        objects.forEachIndexed { i, body ->
            offsets.add(out.length)
            out.append("${i + 1} 0 obj\n$body\nendobj\n")
        }
        val xref = out.length
        out.append("xref\n0 ${objects.size + 1}\n0000000000 65535 f \n")
        for (o in offsets) out.append(String.format("%010d 00000 n \n", o))
        out.append("trailer\n<< /Size ${objects.size + 1} /Root 1 0 R$trailerExtra >>\nstartxref\n$xref\n%%EOF\n")
        return out.toString().toByteArray(Charsets.ISO_8859_1)
    }

    private val pages = listOf(
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 600 800] >>",
        "<< /Type /Page /Parent 2 0 R /CropBox [10 20 590 780] /Rotate 90 /Annots 5 0 R >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595.276 841.89] >>",
        "[6 0 R]",
        "<< /Type /Annot /Subtype /Text /Rect [0 0 1 1] >>",
    )

    /** Swift `LecturasSenderTests.xrefStreamPDF`. */
    private fun xrefStream(xrefDict: String = "", extra: List<Pair<Int, String>> = emptyList(), extraRows: List<Triple<Int, Int, Int>> = emptyList()): ByteArray {
        val out = ByteArrayOutputStream()
        fun put(s: String) = out.write(s.toByteArray(Charsets.ISO_8859_1))
        put("%PDF-1.7\n")
        val offsets = HashMap<Int, Int>()
        val objects = listOf(
            1 to "<< /Type /Catalog /Pages 2 0 R >>", 2 to "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", 3 to "<< /Type /Page /Parent 2 0 R >>",
        ) + extra
        for ((n, body) in objects) {
            offsets[n] = out.size()
            put("$n 0 obj\n$body\nendobj\n")
        }
        val xref = out.size()
        val rows = ByteArrayOutputStream()
        fun row(t: Int, a: Int, b: Int) {
            rows.write(t)
            rows.write(a shr 24 and 255); rows.write(a shr 16 and 255); rows.write(a shr 8 and 255); rows.write(a and 255)
            rows.write(b shr 8 and 255); rows.write(b and 255)
        }
        row(0, 0, 65535)
        for (n in 1..3) row(1, offsets.getValue(n), 0)
        for ((t, a, b) in extraRows) row(t, if (a == -1) xref else if (a < -1) offsets.getValue(-a) else a, b)
        put("9 0 obj\n<< /Type /XRef /Size ${4 + extraRows.size} /W [1 4 2] /Root 1 0 R $xrefDict >>\nstream\n")
        out.write(rows.toByteArray())
        put("\nendstream\nendobj\nstartxref\n$xref\n%%EOF\n")
        return out.toByteArray()
    }

    @Test
    fun classicTable() {
        val index = PdfObjectIndex.read(classic(pages))
        assertTrue(index.problems.toString(), index.verified)
        assertEquals(PdfObjectIndex.SectionKind.TABLE, index.lastSection)
        assertEquals(7L, index.size)
        assertEquals(listOf(3L, 4L), index.pages.map { it.number })
        assertEquals(90, index.pages[0].rotate)
        assertEquals(listOf(10.0, 20.0, 590.0, 780.0), index.pages[0].cropBox)
        assertEquals(listOf<PdfObject>(PdfObject.Ref(6, 0)), index.pages[0].annots)
        assertEquals(listOf(0.0, 0.0, 595.276, 841.89), index.pages[1].mediaBox)
        assertEquals(
            PdfObject.Arr(listOf(PdfObject.Integer(0), PdfObject.Integer(0), PdfObject.Real("595.276"), PdfObject.Real("841.89"))),
            index.pages[1].dictionary["MediaBox"],
        )
        assertEquals(PdfObject.Ref(1, 0), index.trailer["Root"])
        assertFalse(index.hasEncryption)
        try {
            PdfObjectIndex.read("hola".toByteArray())
            fail("not a PDF")
        } catch (e: LibretaException) {
            assertEquals("El archivo no es un PDF", e.message)
        }
    }

    @Test
    fun dictionaryAndWriter() {
        val d = PdfDictionary(
            "Type" to PdfObject.Name("Annot"), "C" to PdfObject.Arr(listOf(PdfObject.number(1.0), PdfObject.number(0.84), PdfObject.number(0.28))),
            "Contents" to PdfObject.Str("Nota (con) \\ barra".toByteArray()), "NM" to PdfObject.Str(byteArrayOf(-2, -1, 0, 0x41)),
            "P" to PdfObject.Ref(3, 0), "Odd" to PdfObject.Name("a b#/"), "Dup" to PdfObject.Integer(1),
        )
        d.entries.add(PdfDictionary.Entry("Dup", PdfObject.Integer(2)))
        assertEquals(PdfObject.Integer(1), d["Dup"])
        d["Dup"] = PdfObject.Bool(true)
        assertEquals(listOf("Type", "C", "Contents", "NM", "P", "Odd", "Dup"), d.keys)
        assertEquals(
            "<</Type /Annot /C [1 0.84 0.28] /Contents (Nota \\(con\\) \\\\ barra) /NM <FEFF0041> /P 3 0 R /Odd /a#20b#23#2F /Dup true>>",
            PdfObjectWriter.string(PdfObject.Dict(d)),
        )
        // Round trip through the index's lexer (non-printable strings come back as hex).
        val parsed = PdfObjectIndex.parseObject(PdfObjectWriter.serialize(PdfObject.Dict(d)))
        d["NM"] = PdfObject.Str(byteArrayOf(-2, -1, 0, 0x41), hex = true)
        assertEquals(PdfObject.Dict(d), parsed)
        d["Odd"] = null
        assertFalse("Odd" in d.keys)
        assertEquals(
            "12 0 obj\n<</Type /XObject /Length 3>>\nstream\nq Q\nendstream\nendobj\n",
            String(PdfObjectWriter.indirectObject(12, 0, PdfObject.Dict(PdfDictionary("Type" to PdfObject.Name("XObject"))), "q Q".toByteArray())),
        )
    }

    /** Swift `testObjectIndexHostileNumbers`: the same inputs, the same problems. */
    @Test
    fun hostileNumbers() {
        val base = String(classic(pages.take(4)), Charsets.ISO_8859_1)
        // A negative offset in a classic table.
        val afterFree = base.indexOf("65535 f") + 7
        val entry = Regex("\\d{10} 00000 n").find(base, afterFree)!!
        var index = PdfObjectIndex.read(base.replaceRange(entry.range, "-000000005 00000 n").toByteArray(Charsets.ISO_8859_1))
        assertFalse(index.verified)
        assertEquals(listOf("el objeto 1 no está donde dice la tabla", "sin /Root /Pages"), index.problems)
        // A negative /Prev.
        index = PdfObjectIndex.read(base.replace("/Size 5", "/Size 5 /Prev -7").toByteArray(Charsets.ISO_8859_1))
        assertEquals(listOf("sección xref rota en -7"), index.problems)
        // A subsection that would run past Long.MAX_VALUE.
        index = PdfObjectIndex.read(
            base.replace("xref\n0 5\n", "xref\n9223372036854775807 2\n0000000000 65535 f \n0000000000 65535 f \n0 5\n").toByteArray(Charsets.ISO_8859_1),
        )
        assertTrue(index.problems.toString(), index.problems.first().startsWith("sección xref rota en"))
        // A huge /Length: the stream ends at endstream.
        index = PdfObjectIndex.read(xrefStream("/Length 9223372036854775807"))
        assertTrue(index.problems.toString(), index.verified)
        assertEquals(listOf(3L), index.pages.map { it.number })
        // /Index near the limits.
        for (idx in listOf("[9223372036854775000 4]", "[2147483000 5000]")) {
            index = PdfObjectIndex.read(xrefStream("/Index $idx"))
            assertFalse(idx, index.verified)
            assertTrue(idx, index.problems.first().startsWith("sección xref rota en"))
        }
        // An object stream whose offset for the page is huge: the page is unreadable, nothing overflows.
        val objstm = "3 9223372036854775807 << /Type /Page >>"
        val bytes = xrefStream(
            extra = listOf(5 to "<< /Type /ObjStm /N 1 /First 22 /Length ${objstm.length} >>\nstream\n$objstm\nendstream"),
            extraRows = listOf(Triple(0, 0, 0), Triple(1, -5, 0)),
        )
        val marker = ">>\nstream\n".toByteArray()
        val rowsStart = (bytes.size - marker.size downTo 0).first { i -> marker.indices.all { bytes[i + it] == marker[it] } } + marker.size
        byteArrayOf(2, 0, 0, 0, 5, 0, 0).copyInto(bytes, rowsStart + 21)
        index = PdfObjectIndex.read(bytes)
        assertFalse(index.verified)
        assertTrue(index.problems.toString(), "objeto 3 ilegible" in index.problems)
        // Names take two hex digits after #, nothing else; the writer clamps magnitudes it cannot print.
        assertEquals(PdfObject.Name("A#+F"), PdfObjectIndex.parseObject("/A#+F".toByteArray()))
        assertEquals("999999999999999", PdfObjectWriter.number(1e300))
        assertEquals("-999999999999999", PdfObjectWriter.number(-1e20))
        assertEquals("0", PdfObjectWriter.number(Double.NaN))
    }

    @Test
    fun readsFromAFileSource() {
        val f = kotlin.io.path.createTempFile("objindex", ".pdf").toFile()
        try {
            f.writeBytes(classic(pages))
            PdfSource.file(f).use { src ->
                val index = PdfObjectIndex.read(src)
                assertTrue(index.verified)
                assertEquals(listOf(3L, 4L), index.pages.map { it.number })
            }
        } finally {
            f.delete()
        }
    }
}
