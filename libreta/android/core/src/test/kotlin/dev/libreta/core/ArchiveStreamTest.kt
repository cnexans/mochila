package dev.libreta.core

import dev.libreta.core.conformance.ManualClock
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.TimeUnit

/** Streaming `.libreta` reading/writing (ArchiveStream.kt) and the carried-image rules (mirrors ArchiveStreamTests.swift). */
class ArchiveStreamTest {
    private lateinit var home: File
    private lateinit var store: LibretaStore

    @Before
    fun setUp() {
        home = Files.createTempDirectory("libreta-archive-test").toFile()
        store = LibretaStore(home, ManualClock().clock)
    }

    @After
    fun tearDown() {
        store.close()
        home.deleteRecursively()
    }

    private fun streamParse(data: ByteArray, maxAssetText: Long = 1L shl 30): Pair<JsonValue, Map<Int, CarriedAssetData>> {
        val parser = ArchiveJsonParser(ArchiveInput(ByteArrayInputStream(data), 1L shl 30), store.location.makeTemporaryDir("test"), maxAssetText)
        return parser.parseDocument() to parser.carried
    }

    private class SplitMix64(var state: Long) {
        fun next(): Long {
            state += -0x61c8864680b583ebL
            var z = state
            z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
            z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
            return z xor (z ushr 31)
        }

        fun below(n: Int): Int = java.lang.Long.remainderUnsigned(next(), n.toLong()).toInt()
    }

    @Test
    fun streamingParserMatchesStrictParser() {
        val rng = SplitMix64(0x5EED)
        val pieces = listOf(
            "{", "}", "[", "]", ",", ":", "\"", "\\", "\\u", "D800", "\\uDC00", "é", "1", "-", "0", ".", "e", "+", "true",
            "null", "fals", " ", "\n", "\"a\"", "\"assets\"", "\"data\"", "1e400", "\u0001",
        )
        fun randomValue(depth: Int): JsonValue = when (rng.below(if (depth > 3) 4 else 6)) {
            0 -> JsonValue.Num(rng.below(2001) / 8.0 - 100)
            1 -> JsonValue.Str(listOf("", "hola", "a\"b\\c", "ñ\uD83D\uDE00", "\u0000\u001F", "aG9sYQ==")[rng.below(6)])
            2 -> listOf(JsonValue.Null, JsonValue.Bool(true), JsonValue.Bool(false))[rng.below(3)]
            3 -> JsonValue.Str("x".repeat(rng.below(70_000)))
            4 -> JsonValue.Arr((0 until rng.below(4)).map { randomValue(depth + 1) })
            else -> {
                val o = LinkedHashMap<String, JsonValue>()
                repeat(rng.below(4)) { o[listOf("a", "data", "assets", "id", "é")[rng.below(5)]] = randomValue(depth + 1) }
                JsonValue.Obj(o)
            }
        }
        for (i in 0 until 1500) {
            val bytes = CanonicalJson.bytes(randomValue(0)).toMutableList()
            if (i % 3 != 0) {
                repeat(rng.below(3) + 1) {
                    val at = rng.below(bytes.size + 1)
                    when (rng.below(3)) {
                        0 -> bytes.addAll(at, pieces[rng.below(pieces.size)].toByteArray(Charsets.UTF_8).toList())
                        1 -> if (at < bytes.size) bytes.removeAt(at)
                        else -> if (at < bytes.size) bytes[at] = rng.next().toByte()
                    }
                }
            }
            val data = bytes.toByteArray()
            val strict = runCatching { JsonParser.parse(data) }.getOrNull()
            val streamed = try {
                streamParse(data).first
            } catch (e: ArchiveJsonError) {
                null
            }
            assertEquals("document $i: ${String(data.copyOf(minOf(200, data.size)), Charsets.UTF_8)}", strict, streamed)
        }
    }

    @Test
    fun assetDataIsDecodedIntoFilesWhileReading() {
        val blob = ByteArray(100_000) { (it * 31).toByte() }
        val b64 = Base64.getEncoder().encodeToString(blob)
        val text = "{\"assets\":[{\"data\":\"${b64.replace("/", "\\/")}\",\"id\":\"x\"},{\"data\":\"\\u0041AAA\"}],\"x\":{\"data\":\"aG9sYQ==\"}}"
        val (root, carried) = streamParse(text.toByteArray())
        assertEquals("only the root assets' data is streamed", 2, carried.size)
        val first = carried.getValue(0)
        assertTrue(first.canonical)
        assertEquals(blob.size.toLong(), first.byteCount)
        assertEquals(AssetInspector.sha256(blob), first.sha256)
        assertTrue(first.file.readBytes().contentEquals(blob))
        assertEquals(3L, carried.getValue(1).byteCount)
        assertEquals("aG9sYQ==", root["x"]?.get("data")?.stringValue)
        val bad = "{\"assets\":[{\"data\":\"aG9s".toByteArray() + byteArrayOf(0xC3.toByte(), 0x28) + "YQ==\"}]}".toByteArray()
        try {
            streamParse(bad)
            fail("invalid UTF-8 accepted")
        } catch (e: ArchiveJsonError) {
            // expected
        }
        val capped = streamParse("{\"assets\":[{\"data\":\"aG9sYSBtdW5kbw==\"}]}".toByteArray(), maxAssetText = 8).second
        assertTrue(capped.getValue(0).tooLarge)
        assertEquals(16L, capped.getValue(0).textLength)
    }

    @Test
    fun exportToFileMatchesBytesAndRoundTrips() {
        JvmImageCodec.install()
        val n = store.createNotebook("Con imagen")
        val png = File(dev.libreta.core.conformance.Conformance.root, "assets/pixel.png").readBytes()
        val a = store.importImage(png)
        store.addElements(listOf(ElementContent.Image(ImageData(Rect(10.0, 10.0, 100.0, 60.0), 0.0, null, a.id))), store.pages(n.id)[0].id)
        val file = File(home, "out.libreta")
        store.exportNotebook(n.id, file)
        assertTrue(file.readBytes().contentEquals(store.exportNotebook(n.id)))
        store.exportNotebook(n.id, file)
        assertTrue(home.listFiles()!!.none { it.name.endsWith(".tmp") })
        assertEquals(1, store.importNotebook(file).assetCount)
        assertEquals("scratch directory removed", 0, store.location.tempDir.listFiles()?.size ?: 0)
        store.assetFile(a.id).writeText("dañado")
        val damaged = File(home, "damaged.libreta")
        try {
            store.exportNotebook(n.id, damaged)
            fail("damaged asset exported")
        } catch (e: LibretaException) {
            assertEquals("El recurso ${a.id.take(12)} está dañado en la biblioteca", e.message)
        }
        assertFalse(damaged.exists())
    }

    @Test
    fun carriedImagesMustBeNormalized() {
        // A JPEG header whose EXIF says "rotate 90°" (orientation 6), then a 60×20 frame header.
        val exif = byteArrayOf(
            0x45, 0x78, 0x69, 0x66, 0, 0, 0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0,
        )
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE1.toByte(), 0, (exif.size + 2).toByte()))
        out.write(exif)
        out.write(byteArrayOf(0xFF.toByte(), 0xC0.toByte(), 0, 11, 8, 0, 20, 0, 60, 1, 1, 0x11, 0))
        out.write(byteArrayOf(0xFF.toByte(), 0xD9.toByte()))
        val rotated = File(home, "rotated.jpg").apply { writeBytes(out.toByteArray()) }
        assertEquals(6, ImageHeaders.read(rotated.readBytes())?.orientation)
        try {
            LibretaArchive.checkCarriedImage(rotated, "image/jpeg")
            fail("rotated image accepted")
        } catch (e: LibretaException) {
            assertEquals(
                "Una imagen del archivo .libreta no es válida: debe ser PNG o JPEG sin rotación y de hasta 4096 px de lado",
                e.message,
            )
        }
        val huge = File(home, "huge.png")
        java.io.RandomAccessFile(huge, "rw").use { it.setLength(ImageImport.MAX_INPUT_BYTES + 1L) }
        try {
            LibretaArchive.checkCarriedImage(huge, "image/png")
            fail("huge image accepted")
        } catch (e: LibretaException) {
            assertEquals("Una imagen del archivo .libreta es demasiado grande", e.message)
        }
    }

    /**
     * A `.libreta` carrying a 60 MB PDF imports and exports inside a 256 MB heap (the usual Android heap limit
     * without `largeHeap`), in a child JVM started with `-Xmx256m`.
     */
    @Test
    fun largeArchiveFitsA256MbHeap() {
        val pdf = File(home, "grande.pdf").apply { writeBytes(bigPdf(60_000_000)) }
        val n = store.importPdf(pdf.readBytes(), "grande.pdf").notebook
        val archive = File(home, "grande.libreta")
        store.exportNotebook(n.id, archive)
        val back = File(home, "vuelta.libreta")
        val java = File(System.getProperty("java.home"), "bin/java").path
        val child = ProcessBuilder(
            java, "-Xmx256m", "-cp", System.getProperty("java.class.path"), LargeArchiveChild::class.java.name,
            File(home, "child").path, archive.path, back.path,
        ).redirectErrorStream(true).start()
        val output = child.inputStream.bufferedReader().readText()
        assertTrue("child JVM timed out", child.waitFor(5, TimeUnit.MINUTES))
        assertEquals("child JVM failed:\n$output", 0, child.exitValue())
        assertTrue(output, output.contains("ok"))
        assertEquals(archive.length(), back.length())
    }

    /**
     * Review round 4: a `.libreta` with 200 000 strokes (≈ 95 MB) imports and exports inside the 256 MB heap: the
     * elements are spooled to disk while reading and inserted one at a time (before, the parsed list alone filled it).
     */
    @Test
    fun strokeHeavyArchiveFitsA256MbHeap() {
        val n = store.createNotebook("Plantilla")
        val page = store.pages(n.id).first()
        val pts = (0 until 40).map { i ->
            val d = i.toDouble()
            StrokePoint(72 + d * 4.1, 120 + kotlin.math.sin(d / 3) * 9.5, 0.3 + (i % 7) * 0.08, 20 + d, 30 + d * 5, d * 8.0)
        }
        store.addElements(listOf(ElementContent.stroke(StrokeStyle(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), pts)), page.id)
        val doc = JsonValue.parse(store.exportNotebook(n.id))
        val archive = File(home, "trazos.libreta")
        strokeArchive(archive, doc["notebook"]!!, doc["elements"]!!.arrayValue!!.first(), pages = 100, perPage = 2000)
        assertTrue(archive.length() > 60_000_000)
        val back = File(home, "trazos-vuelta.libreta")
        val java = File(System.getProperty("java.home"), "bin/java").path
        val child = ProcessBuilder(
            java, "-Xmx256m", "-cp", System.getProperty("java.class.path"), LargeArchiveChild::class.java.name,
            File(home, "child-trazos").path, archive.path, back.path,
        ).redirectErrorStream(true).start()
        val output = child.inputStream.bufferedReader().readText()
        assertTrue("child JVM timed out", child.waitFor(10, TimeUnit.MINUTES))
        assertEquals("child JVM failed:\n$output", 0, child.exitValue())
        assertTrue(output, output.contains("ok") && output.contains("200000 elements"))
        assertTrue(back.length() > 60_000_000)
    }

    companion object {
        /** A one-page PDF carrying an uncompressed image of `bytes` bytes (as LargeArchiveCLITests.bigPDF). */
        fun bigPdf(bytes: Int): ByteArray {
            val out = ByteArrayOutputStream()
            out.write("%PDF-1.4\n".toByteArray())
            val offsets = ArrayList<Int>()
            fun obj(body: ByteArray) {
                offsets.add(out.size())
                out.write("${offsets.size} 0 obj\n".toByteArray())
                out.write(body)
                out.write("\nendobj\n".toByteArray())
            }
            obj("<< /Type /Catalog /Pages 2 0 R >>".toByteArray())
            obj("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".toByteArray())
            obj("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /XObject << /Im1 5 0 R >> >> /Contents 4 0 R >>".toByteArray())
            obj("<< /Length 3 >>\nstream\nq Q\nendstream".toByteArray())
            val image = ByteArrayOutputStream()
            image.write(
                ("<< /Type /XObject /Subtype /Image /Width ${bytes / 1000} /Height 1000 /ColorSpace /DeviceGray " +
                    "/BitsPerComponent 8 /Length $bytes >>\nstream\n").toByteArray(),
            )
            image.write(ByteArray(bytes) { 0x5A })
            image.write("\nendstream".toByteArray())
            obj(image.toByteArray())
            val xref = out.size()
            out.write("xref\n0 ${offsets.size + 1}\n0000000000 65535 f \n".toByteArray())
            for (o in offsets) out.write("%010d 00000 n \n".format(o).toByteArray())
            out.write("trailer\n<< /Size ${offsets.size + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n".toByteArray())
            return out.toByteArray()
        }

        /** A `.libreta` of `pages` pages with `perPage` copies of `element`, streamed to `file` (as LargeArchiveCLITests). */
        fun strokeArchive(file: File, notebook: JsonValue, element: JsonValue, pages: Int, perPage: Int) {
            val digits = SortKey.DIGITS
            fun key(i: Int) = "b" + digits[i / 62] + digits[i % 62]
            val template = LinkedHashMap(element.objectValue!!)
            val paper = notebook["defaultPaper"]!!
            file.outputStream().buffered(1 shl 20).use { out ->
                fun put(s: String) = out.write(s.toByteArray(Charsets.UTF_8))
                put("{\"assets\":[],\"elements\":[")
                for (p in 0 until pages) for (e in 0 until perPage) {
                    template["id"] = JsonValue.Str("e$p-$e")
                    template["pageId"] = JsonValue.Str("p$p")
                    template["zKey"] = JsonValue.Str(key(e))
                    put((if (p == 0 && e == 0) "" else ",") + CanonicalJson.string(JsonValue.Obj(template)))
                }
                put("],\"format\":\"libreta\",\"notebook\":" + CanonicalJson.string(notebook) + ",\"pages\":[")
                for (p in 0 until pages) {
                    val pg = JsonValue.Obj(
                        mapOf(
                            "background" to JsonValue.Null, "bookmarked" to JsonValue.Bool(false), "createdAt" to JsonValue.int(1),
                            "id" to JsonValue.Str("p$p"), "paper" to paper, "sortKey" to JsonValue.Str(key(p)), "updatedAt" to JsonValue.int(1),
                        ),
                    )
                    put((if (p == 0) "" else ",") + CanonicalJson.string(pg))
                }
                put("],\"version\":1}")
            }
        }
    }
}

/** Runs in the `-Xmx256m` child JVM: import a `.libreta` from a file, export it to another file. */
object LargeArchiveChild {
    @JvmStatic
    fun main(args: Array<String>) {
        val store = LibretaStore(File(args[0]), ManualClock().clock)
        val r = store.importNotebook(File(args[1]))
        store.exportNotebook(r.notebook.id, File(args[2]))
        store.close()
        val heap = Runtime.getRuntime().maxMemory() / 1_048_576
        println("ok (max heap $heap MB, ${r.assetCount} assets, ${r.elementCount} elements)")
    }
}
