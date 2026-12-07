package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.Base64

/** The streaming `.lienzo` reader/writer agree with `LienzoArchive.decode` / `encoded()` (the in-memory forms). */
class ArchiveStreamTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-stream-test-").toFile()
        store = LienzoStore(File(home, "library"))
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private val corpus = File(System.getProperty("lienzo.conformance.dir") ?: error("lienzo.conformance.dir not set"))

    private fun stagingIsEmpty() = assertTrue(
        "staging left behind: ${store.location.stagingDir.list()?.toList()}",
        store.location.stagingDir.list().isNullOrEmpty(),
    )

    private fun read(bytes: ByteArray): StagedArchive = store.readArchive(ByteArrayInputStream(bytes))

    /** The streamed archive equals the decoded one, with each asset's base64 turned into the same bytes on disk. */
    private fun assertSameAsDecode(bytes: ByteArray) {
        val decoded = LienzoArchive.decode(bytes)
        read(bytes).use { staged ->
            val a = staged.archive
            assertEquals(decoded.copy(assets = emptyList()), a.copy(assets = emptyList()))
            assertEquals(decoded.assets.size, a.assets.size)
            for ((d, s) in decoded.assets.zip(a.assets)) {
                assertEquals(d.copy(data = null), s.copy(staged = null))
                assertNull(s.data)
                if (d.data == null) {
                    assertNull(s.staged)
                } else {
                    val raw = Base64.getDecoder().decode(d.data)
                    assertNotNull(s.staged)
                    val st = s.staged!!
                    assertArrayEquals(raw, st.file.readBytes())
                    assertEquals(AssetInspector.sha256(raw), st.sha256)
                    assertEquals(raw.size.toLong(), st.size)
                }
            }
        }
        stagingIsEmpty()
    }

    @Test
    fun corpusArchivesStreamLikeDecode() {
        val files = File(corpus, "archives").listFiles { f -> f.extension == "lienzo" }!!.sortedBy { it.name }
        assertTrue(files.size >= 3)
        for (f in files) {
            val bytes = f.readBytes()
            val decodable = runCatching { LienzoArchive.decode(bytes) }.isSuccess
            if (decodable) assertSameAsDecode(bytes)
        }
    }

    private fun seed(): String {
        val png = File(corpus, "assets").listFiles()!!.first { it.extension == "png" }
        return store.write(Actor.USER) { w ->
            val root = w.createBoard("Viaje").board
            val child = w.createBoard("Fotos", root.id).board
            val a = store.importAsset(png.readBytes(), png.name)
            w.addItem(child.id, NewItem.image(a.id, "Playa"))
            val b = store.importAsset(ByteArray(300_000) { (it * 31 % 251).toByte() }, "datos.bin", "application/octet-stream")
            w.addItem(root.id, NewItem.image(b.id))
            w.addItem(root.id, NewItem.note("Notas / con \"comillas\" y ñ 😀"))
            root.id
        }.value
    }

    @Test
    fun streamedExportIsByteIdenticalToEncoded() {
        val root = seed()
        val full = store.exportArchive(root, withChildren = true, includeAssetData = true)
        val meta = full.copy(assets = full.assets.map { it.copy(data = null) })
        val out = ByteArrayOutputStream()
        store.writeArchive(meta, out)
        assertEquals(String(full.encoded()), String(out.toByteArray()))
        // Archives that already carry their data are written as is.
        val again = ByteArrayOutputStream()
        store.writeArchive(full, again)
        assertArrayEquals(full.encoded(), again.toByteArray())
        assertSameAsDecode(out.toByteArray())
    }

    @Test
    fun streamedImportMatchesInMemoryImport() {
        val root = seed()
        val bytes = store.exportArchive(root, withChildren = true).encoded()
        val other = LienzoStore(File(home, "other"))
        try {
            val a = other.write(Actor.USER) { it.importArchive(LienzoArchive.decode(bytes), null) }.value
            val b = read(bytes).use { staged ->
                other.write(Actor.USER) { it.importArchive(staged.archive, null) }.value
            }
            stagingIsEmpty()
            assertEquals(a.assetCount, b.assetCount)
            assertEquals(2, b.assetCount)
            fun canon(id: String) = other.exportArchive(id, withChildren = true).let { x ->
                x.copy(root = "", exportedAt = 0.0, boards = emptyList(), items = emptyList(), connections = emptyList()) to
                    x.items.map { Triple(it.kind, it.content.assetId, it.content.text) }.sortedBy { it.toString() }
            }
            assertEquals(canon(a.rootBoardId), canon(b.rootBoardId))
            for (asset in other.exportArchive(b.rootBoardId, withChildren = true).assets) {
                val stored = other.asset(asset.id)!!
                assertEquals(store.asset(asset.id)!!.copy(createdAt = 0.0), stored.copy(createdAt = 0.0))
            }
        } finally {
            other.close()
        }
    }

    @Test
    fun escapedSlashesAndSplitChunksDecode() {
        val root = seed()
        val text = String(store.exportArchive(root, withChildren = true).encoded())
        // Foundation may escape "/" as "\/": the same bytes must come out.
        assertSameAsDecode(text.replace("/", "\\/").toByteArray())
        assertSameAsDecode(text.replace(",", " ,\n ").replace(":", " : ").toByteArray())
    }

    private fun invalid(bytes: ByteArray, expect: String? = null) {
        try {
            read(bytes).close()
            fail("expected invalid: ${String(bytes).take(80)}")
        } catch (e: LienzoException) {
            assertEquals(e.message, LienzoErrorCode.INVALID, e.code)
            if (expect != null) assertTrue(e.message, e.message.contains(expect))
        }
        stagingIsEmpty()
    }

    @Test
    fun invalidArchivesAreRejectedAndLeaveNoStaging() {
        val root = seed()
        val good = String(store.exportArchive(root, withChildren = true).encoded())
        val data = Regex("\"data\":\"([^\"]+)\"").find(good)!!.groupValues[1]
        invalid("".toByteArray())
        invalid("[]".toByteArray(), "missing \"root\"")
        invalid(good.dropLast(10).toByteArray(), "not a valid .lienzo file")
        invalid((good + "x").toByteArray(), "trailing")
        invalid(good.replace("\"format\":\"lienzo\"", "\"format\":\"otro\"").toByteArray(), "unexpected format")
        invalid(good.replaceFirst(data, data.substring(0, 8) + "!" + data.substring(9)).toByteArray(), "invalid base64")
        invalid(good.replaceFirst(data, "QQ==" + data).toByteArray(), "invalid base64")
        invalid(good.replaceFirst(data, data + "é").toByteArray(), "invalid base64")
        invalid(good.replaceFirst("\"assets\":[", "\"assets\":[1,").toByteArray(), "missing \"id\"")
        invalid(good.replaceFirst("\"assets\":[", "\"assets\":{\"a\":1},\"x\":[").toByteArray(), "missing \"assets\"")
        // Same verdicts as decode().
        for (bad in listOf("[]", good.dropLast(10), good.replace("\"format\":\"lienzo\"", "\"format\":\"otro\""))) {
            try {
                LienzoArchive.decode(bad.toByteArray())
                fail()
            } catch (e: LienzoException) {
                assertEquals(LienzoErrorCode.INVALID, e.code)
            }
        }
    }

    @Test
    fun emptyAssetDataFailsTheImportLikeDecode() {
        val root = seed()
        val good = String(store.exportArchive(root, withChildren = true).encoded())
        val data = Regex("\"data\":\"([^\"]+)\"").find(good)!!.groupValues[1]
        val bytes = good.replaceFirst(data, "").toByteArray()
        fun importFails(body: (Writer) -> Unit) = try {
            store.write(Actor.USER, "x", body)
            fail("expected invalid")
        } catch (e: LienzoException) {
            assertEquals(LienzoErrorCode.INVALID, e.code)
        }
        importFails { it.importArchive(LienzoArchive.decode(bytes), null) }
        read(bytes).use { s -> importFails { it.importArchive(s.archive, null) } }
        stagingIsEmpty()
    }

    @Test
    fun staleStagingIsCleanedOnTheNextRead() {
        val stale = File(store.location.stagingDir, "import-old").apply { mkdirs() }
        File(stale, "asset-0").writeBytes(ByteArray(10))
        stale.setLastModified(System.currentTimeMillis() - 2 * 60 * 60 * 1000L)
        val fresh = File(store.location.stagingDir, "import-busy").apply { mkdirs() }
        val root = seed()
        read(store.exportArchive(root).encoded()).close()
        assertTrue(!stale.exists())
        assertTrue(fresh.exists())
    }
}
