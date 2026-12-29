package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.BoardPermission
import dev.lienzo.core.Item
import dev.lienzo.core.JsonValue
import dev.lienzo.core.Json
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.NewItem
import dev.lienzo.core.acceptBatch
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.discardBatch
import dev.lienzo.core.renameBoard
import dev.lienzo.core.setPermission
import dev.lienzo.core.syncExecute
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncProtocolId
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Base64

/** M19 twin of ExportTests.swift, plus the Swift CLI cross-check (lienzo.cli). */
class ExportTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore
    private lateinit var adapter: LienzoSyncAdapter

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-sync-export-").toFile()
        store = LienzoStore(home)
        store.postsNotifications = false
        adapter = LienzoSyncAdapter(store)
        adapter.enable()
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun seeded(): Pair<JsonValue, dev.mochila.sync.SyncExportedRevision> {
        val fixture = SyncFixtures.load("board.json")
        SyncFixtures.seed(fixture, store, adapter.ids)
        return fixture to SyncFixtures.export(fixture, adapter)
    }

    @Test
    fun fixtureExportsTheSwiftRecords() {
        val (_, r) = seeded()
        assertEquals(SyncFixtures.load("board.expected.json"), SyncFixtures.summary(r))
        val decoded = SyncManifestCodec.decode(r.manifestBytes, SyncProtocolId(1, "lienzo", 1))
        assertEquals(r.manifest, decoded)
        for (d in r.manifest.records) {
            val payload = r.records.getValue(d.hash)
            assertEquals(d.hash, Sha256Hex.digest(payload))
            LienzoSyncCodec.decode(payload, d.type, "record")
        }
        val image = r.manifest.records.first { it.type == "lienzo.image.v1" }
        val asset = image.assets.single()
        assertEquals("image/png", asset.mime)
        val bytes = adapter.readObject(asset.hash, 0, asset.bytes.toInt())
        assertEquals(asset.hash, Sha256Hex.digest(bytes))
        // Ranged reads (one per frame) return exactly that range; past the end is a protocol violation.
        val chunks = java.io.ByteArrayOutputStream()
        for (offset in 0 until asset.bytes step 7) chunks.write(adapter.readObject(asset.hash, offset, 7))
        assertTrue(bytes.contentEquals(chunks.toByteArray()))
        assertEquals(0, adapter.readObject(asset.hash, asset.bytes, 7).size)
        assertTrue(runCatching { adapter.readObject(asset.hash, asset.bytes + 1, 1) }.isFailure)
    }

    @Test
    fun noHiddenTargetLeaks() {
        val (fixture, r) = seeded()
        val blobs = listOf(r.manifestBytes) + r.records.values
        for (hidden in (fixture["hidden"] as JsonValue.Arr).items.map { it.stringValue!! }) {
            for (blob in blobs) assertFalse("hidden '$hidden' leaks", String(blob, Charsets.UTF_8).contains(hidden))
        }
    }

    @Test
    fun columnChildLayoutIsIgnored() {
        val (fixture, r) = seeded()
        assertEquals(r.digest, SyncFixtures.export(fixture, adapter).digest)
        store.syncExecute("UPDATE items SET x = x + 17, y = y + 33 WHERE parent_item_id IS NOT NULL")
        assertEquals(r.digest, SyncFixtures.export(fixture, adapter).digest)
        store.syncExecute("UPDATE items SET x = x + 1 WHERE id = 'colxmn2aaa'")
        assertNotEquals(r.digest, SyncFixtures.export(fixture, adapter).digest)
    }

    /** Twin of testRootsNeverDiscloseAPendingAgentBatch: ROOTS list the approved state of each board. */
    @Test
    fun rootsNeverDiscloseAPendingAgentBatch() {
        val board = store.write(Actor.USER) { it.createBoard("Revisado") }.value.board
        store.write(Actor.USER) { it.addItem(board.id, NewItem.note("base")) }
        store.write(Actor.USER) { it.setPermission(board.id, BoardPermission.CONFIRM) }
        val bytesBefore = adapter.roots().first { it.title == "Revisado" }.bytes
        val pending = store.write("agent:test") { w ->
            w.renameBoard(board.id, "Propuesto")
            w.createBoard("Hijo del agente", board.id)
            w.addItem(board.id, NewItem.note("propuesta del agente ".repeat(50)))
        }
        assertEquals(BatchStatus.PENDING, pending.batch?.status)
        val titles = adapter.roots().map { it.title }
        assertTrue("$titles", "Revisado" in titles)
        assertFalse("$titles", "Propuesto" in titles)
        assertFalse("$titles", "Hijo del agente" in titles)
        val root = adapter.roots().first { it.title == "Revisado" }
        assertEquals(bytesBefore, root.bytes)
        assertEquals(SyncRootKind.DOCUMENT, root.kind)
        store.write(Actor.USER) { it.acceptBatch(pending.batch!!.id) }
        val accepted = adapter.roots()
        assertTrue(accepted.any { it.title == "Propuesto" && it.kind == SyncRootKind.FOLDER })
        assertTrue(accepted.any { it.title == "Hijo del agente" })
    }

    @Test
    fun pendingAgentBatchIsExcludedUntilAccepted() {
        val board = store.write(Actor.USER) { it.createBoard("Revisado") }.value.board
        store.write(Actor.USER) { it.addItem(board.id, NewItem.note("base")) }
        store.write(Actor.USER) { it.setPermission(board.id, BoardPermission.CONFIRM) }
        val doc = adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, board.id)
        val rev = WireUuid("00000000-0000-4000-8000-000000000001")
        fun records(): List<String> {
            val r = adapter.export(doc, rev, emptyList(), doc, SyncVisibility(setOf(doc)))
            return r.manifest.records.map { String(r.records.getValue(it.hash), Charsets.UTF_8) }
        }
        val before = records()
        val g = adapter.generation()
        val pending = store.write("agent:test") { w ->
            w.renameBoard(board.id, "Propuesto")
            w.addItem(board.id, NewItem.note("propuesta del agente"))
        }
        assertEquals(BatchStatus.PENDING, pending.batch?.status)
        assertEquals(before, records())
        assertFalse(adapter.changes(g).documents.contains(doc))
        store.write(Actor.USER) { it.acceptBatch(pending.batch!!.id) }
        assertTrue(adapter.changes(g).documents.contains(doc))
        assertTrue(records().joinToString().contains("propuesta del agente"))
        assertTrue(records().joinToString().contains("Propuesto"))
        val accepted = records()
        val second = store.write("agent:test") { it.addItem(board.id, NewItem.note("otra propuesta")) }
        assertEquals(accepted, records())
        store.write(Actor.USER) { it.discardBatch(second.batch!!.id) }
        assertEquals(accepted, records())
    }

    @Test
    fun deletedBoardExportsADeleteManifest() {
        val board = store.write(Actor.USER) { it.createBoard("Borrar") }.value.board
        val doc = adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, board.id)
        store.write(Actor.USER) { it.deleteBoard(board.id) }
        val r = adapter.export(doc, WireUuid.random(), emptyList(), doc, SyncVisibility(setOf(doc)))
        assertEquals(SyncHeadKind.DELETE, r.manifest.kind)
        assertEquals(listOf(doc), r.manifest.affected)
        assertNull(r.manifest.root)
    }

    @Test
    fun realsRoundTripAsHex() {
        for (d in listOf(0.0, -0.0, 1.5, -1234.5625, 1765000000.25, 0.1, Double.MIN_VALUE)) {
            val h = LienzoSyncCodec.hex(d)
            assertEquals(16, h.length)
            assertEquals(if (d == 0.0) 0.0 else d, LienzoSyncCodec.real(h)!!, 0.0)
        }
        assertEquals("3ff8000000000000", LienzoSyncCodec.hex(1.5))
        assertNull(LienzoSyncCodec.real("7ff0000000000000"))
        assertNull(LienzoSyncCodec.real("8000000000000000"))
        assertNull(LienzoSyncCodec.real("3FF8000000000000"))
    }

    @Test
    fun changeFeedAndRoots() {
        val a = store.write(Actor.USER) { it.createBoard("A") }.value.board
        val b = store.write(Actor.USER) { it.createBoard("B", a.id) }.value.board
        val feed = adapter.changes(0)
        val la = adapter.ids.logical(LienzoSyncIds.Kind.BOARD, a.id)!!
        val lb = adapter.ids.logical(LienzoSyncIds.Kind.BOARD, b.id)!!
        assertEquals(setOf(la, lb), feed.documents.toSet())
        val roots = adapter.roots()
        assertEquals(SyncRootKind.LIBRARY, roots.first().kind)
        assertEquals(SyncRootKind.FOLDER, roots.first { it.id == la }.kind)
        assertEquals(SyncRootKind.DOCUMENT, roots.first { it.id == lb }.kind)
        // Review round 2: a board with sub-boards is still a document, listed on the device page.
        assertEquals(listOf(la, lb).sorted(), roots.filter { it.listsAsDocument }.map { it.id }.sorted())
        assertEquals(listOf(la, lb).sorted(), adapter.documents(listOf(SyncMessage.SubscribeRoot(la, true))))
        assertEquals(listOf(la), adapter.documents(listOf(SyncMessage.SubscribeRoot(la, false))))
        assertEquals(10, adapter.supportedTypes.size)
        store.write(Actor.USER) { it.addItem(b.id, NewItem.note("x")) }
        assertEquals(listOf(lb), adapter.changes(feed.generation).documents)
    }

    /** The Swift CLI exports the same library (written by Kotlin) to the same bytes, and each side decodes the other's. */
    @Test
    fun swiftCliExportsTheSameBytes() {
        assumeTrue("LIENZO_CLI not set", SyncFixtures.cli != null)
        val (fixture, r) = seeded()
        val a = SyncFixtures.exportArgs(fixture)
        val args = mutableListOf("sync", "export-doc", "--doc", a.doc.value, "--rev", a.rev.value, "--author", a.author.value)
        for (v in a.visible) args += listOf("--visible", v.value)
        val out = Json.parse(SyncFixtures.runCli(home, *args.toTypedArray()))
        assertEquals(r.digest.value, out["digest"]!!.stringValue)
        assertArrayEquals(r.manifestBytes, Base64.getDecoder().decode(out["manifest"]!!.stringValue))
        val swiftRecords = (out["records"] as JsonValue.Arr).items.associate { it["hash"]!!.stringValue!! to Base64.getDecoder().decode(it["data"]!!.stringValue!!) }
        assertEquals(r.records.keys.map { it.value }.toSet(), swiftRecords.keys)
        for (d in r.manifest.records) {
            val bytes = swiftRecords.getValue(d.hash.value)
            assertArrayEquals(r.records.getValue(d.hash), bytes)
            LienzoSyncCodec.decode(bytes, d.type, "record")
        }
    }
}
