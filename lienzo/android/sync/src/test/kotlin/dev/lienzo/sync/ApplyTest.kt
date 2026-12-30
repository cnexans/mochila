package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ConnectionPatch
import dev.lienzo.core.ConnectionPoint
import dev.lienzo.core.ConnectionShape
import dev.lienzo.core.Some
import dev.lienzo.core.batches
import dev.lienzo.core.updateConnection
import dev.lienzo.core.moveBoard
import dev.lienzo.core.BoardDestination
import dev.lienzo.core.createFolder
import dev.lienzo.core.createBoard
import dev.lienzo.core.syncPendingBoards
import dev.lienzo.core.setPermission
import dev.lienzo.core.editItem
import dev.lienzo.core.acceptBatch
import dev.lienzo.core.ItemPatch
import dev.lienzo.core.BoardPermission
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.addImage
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.syncGeneration
import dev.lienzo.core.trashList
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncJson
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncProtocolId
import dev.mochila.sync.SyncRecordDescriptor
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Base64

/** A library with its adapter enabled. */
class Replica(val home: File = Files.createTempDirectory("lienzo-sync-replica-").toFile()) : AutoCloseable {
    val store = LienzoStore(home).also { it.postsNotifications = false }
    val adapter = LienzoSyncAdapter(store).also { it.enable() }

    fun staged(r: SyncExportedRevision, source: LienzoSyncAdapter, skipping: Set<Sha256Hex> = emptySet()): SyncStagedRevision {
        val staging = LienzoMemoryStaging(File(home, ".staging/${java.util.UUID.randomUUID()}"))
        for ((hash, data) in r.records) if (hash !in skipping) staging.add(data)
        for (a in r.manifest.records.flatMap { it.assets }) if (a.hash !in skipping) staging.add(source.readObject(a.hash, 0, a.bytes.toInt()))
        return SyncStagedRevision(r.manifest, r.digest, Sha256Hex("ab".repeat(32)), staging)
    }

    fun apply(r: SyncExportedRevision, source: LienzoSyncAdapter) = adapter.apply(staged(r, source), null)

    fun export(doc: WireUuid, rev: WireUuid, author: WireUuid, visible: Set<WireUuid>) =
        adapter.export(doc, rev, emptyList(), author, SyncVisibility(visible))

    override fun close() {
        store.close()
        home.deleteRecursively()
    }
}

/** M20 twin of ApplyTests.swift, plus the Swift CLI interop in both directions (lienzo.cli). */
class ApplyTest {
    private lateinit var a: Replica
    private val rev = WireUuid("11111111-1111-4111-8111-111111111111")
    private val author = WireUuid("22222222-2222-4222-8222-222222222222")
    private var doc = WireUuid("00000000-0000-0000-0000-000000000000")
    private var child = doc
    private lateinit var visible: Set<WireUuid>

    @Before
    fun open() {
        a = Replica()
        val fixture = SyncFixtures.load("board.json")
        SyncFixtures.seed(fixture, a.store, a.adapter.ids)
        val args = SyncFixtures.exportArgs(fixture)
        doc = args.doc
        visible = args.visible.toSet()
        child = visible.first { it != doc }
    }

    @After
    fun close() = a.close()

    private fun exportA(d: WireUuid) = a.export(d, rev, author, visible)

    @Test
    fun roundTripPreservesLogicalRecordsAndAssets() = Replica().use { b ->
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(exportA(child), a.adapter))
        val main = exportA(doc)
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(main, a.adapter))
        val again = b.export(doc, rev, author, visible)
        assertEquals(SyncFixtures.summary(main), SyncFixtures.summary(again))
        for (d in main.manifest.records) {
            assertTrue(b.adapter.holds(d.hash))
            for (asset in d.assets) assertEquals(asset.hash, Sha256Hex.digest(b.adapter.readObject(asset.hash, 0, asset.bytes.toInt())))
        }
        val childLocal = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, child)!!
        val mainLocal = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!
        assertEquals(mainLocal, b.store.board(childLocal)?.parentId)
        // Link and video cards (RFC «Mandatory type allowlist») arrive with their preview image and poster.
        for ((kind, title) in listOf(ItemKind.LINK to "Artículo de ejemplo", ItemKind.VIDEO to "Video de ejemplo")) {
            val card = b.store.items(mainLocal).first { it.kind == kind }
            assertEquals(title, card.content.title)
            val asset = card.content.imageAssetId!!
            assertEquals(asset, Sha256Hex.digest(b.store.assetData(asset)).value)
        }
        assertEquals("dQw4w9WgXcQ", b.store.items(mainLocal).first { it.kind == ItemKind.VIDEO }.content.videoId)
        val g = b.store.syncGeneration()
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(main, a.adapter))
        assertEquals(g, b.store.syncGeneration())
    }

    /**
     * Twin of testSyncedEditsAreNotAgentWritesOnRestrictedBoards: synced edits are the user's own work from another
     * device, so a board whose agent permission is «confirm» or «readonly» still takes them, applied (not pending), and
     * they never count as agent presence.
     */
    @Test
    fun syncedEditsAreNotAgentWritesOnRestrictedBoards() = Replica().use { b ->
        val board = a.store.write(Actor.USER) { it.createBoard("Restringido") }.value.board
        a.store.write(Actor.USER) { it.addItem(board.id, NewItem.note("base")) }
        val d = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, board.id)
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(a.export(d, rev, author, setOf(d)), a.adapter))
        val local = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, d)!!
        for ((k, permission) in listOf(BoardPermission.CONFIRM, BoardPermission.READONLY).withIndex()) {
            b.store.write(Actor.USER) { it.setPermission(local, permission) }
            a.store.write(Actor.USER) { it.addItem(board.id, NewItem.note("desde el otro dispositivo $k")) }
            val next = a.adapter.export(d, WireUuid.random(), listOf(rev), author, SyncVisibility(setOf(d)))
            assertEquals("$permission", SyncApplyOutcome.APPLIED, b.apply(next, a.adapter))
            val batch = b.store.batches(boardId = local, limit = 1).first()
            assertEquals("$permission: a synced edit is never a pending agent batch", BatchStatus.APPLIED, batch.status)
            assertFalse(Actor.isAgent(batch.actor))
            assertTrue(b.store.items(local).any { (it.content.text ?: "").contains("desde el otro dispositivo $k") })
        }
    }

    /** Folders are local (docs/SPEC.md «Folders», Sync): a received board keeps the folder it has here; a new one lands at the root. */
    @Test
    fun aReceivedBoardKeepsTheFolderItHasOnThisDevice() = Replica().use { b ->
        val folderA = a.store.write(Actor.USER) { it.createFolder("Carpeta A") }.value
        val board = a.store.write(Actor.USER) { it.createBoard("Organizado", folderId = folderA.id) }.value.board
        val d = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, board.id)
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(a.export(d, rev, author, setOf(d)), a.adapter))
        val local = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, d)!!
        assertNull("the sender's folder does not travel", b.store.board(local)?.folderId)
        val folderB = b.store.write(Actor.USER) { it.createFolder("Carpeta B") }.value
        b.store.write(Actor.USER) { it.moveBoard(local, BoardDestination.InFolder(folderB.id)) }
        a.store.write(Actor.USER) { it.addItem(board.id, NewItem.note("desde el otro dispositivo")) }
        val next = a.adapter.export(d, WireUuid.random(), listOf(rev), author, SyncVisibility(setOf(d)))
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(next, a.adapter))
        assertEquals(folderB.id, b.store.board(local)?.folderId)
        assertTrue(b.store.items(local).any { (it.content.text ?: "").contains("desde el otro dispositivo") })
    }

    /** Security review round 2: a received image bomb is rejected with INVALID_OBJECT before it is stored. */
    @Test
    fun aReceivedImageBombIsRejectedBeforeItIsStored() = Replica().use { b ->
        val bomb = File(System.getProperty("lienzo.conformance.dir"), "http/round7/bomba.png").readBytes()
        val asset = a.store.importAsset(bomb, "bomba.png")
        val board = a.store.write(Actor.USER) { w ->
            val created = w.createBoard("Fotos").board
            w.addImage(created.id, asset.id)
            created.id
        }.value
        val d = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, board)
        val export = a.export(d, rev, author, setOf(d))
        try {
            b.apply(export, a.adapter)
            fail("the image bomb must be rejected")
        } catch (e: SyncAdapterException) {
            assertEquals(SyncErrorCode.INVALID_OBJECT, e.code)
        }
        assertNull(b.store.asset(asset.id))
    }

    @Test
    fun unselectedRefTargetIsUnavailableOnTheReceiver() = Replica().use { b ->
        b.apply(exportA(doc), a.adapter)
        val local = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!
        val ref = b.store.items(local).first { it.kind == ItemKind.REF }
        assertEquals(LienzoSyncCodec.UNAVAILABLE.value, ref.content.linkedBoardId)
        assertNull(ref.content.linkedItemId)
        assertNull(b.store.board(ref.content.linkedBoardId!!))
        assertFalse(b.store.boards().any { it.title == "Secreto" || it.title == "Privado" })
    }

    @Test
    fun interruptedTransferWritesNothingThenResumes() = Replica().use { b ->
        val r = exportA(doc)
        try {
            b.adapter.apply(b.staged(r, a.adapter, setOf(r.manifest.records[3].hash)), null)
            fail("expected INVALID_OBJECT")
        } catch (e: SyncAdapterException) {
            assertEquals(SyncErrorCode.INVALID_OBJECT, e.code)
        }
        assertTrue(b.store.boards().isEmpty())
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(r, a.adapter))
    }

    private fun crafted(d: WireUuid, records: List<Triple<WireUuid, String, Pair<String, List<WireUuid>>>>): SyncExportedRevision {
        val payloads = LinkedHashMap<Sha256Hex, ByteArray>()
        val descriptors = records.map { (id, type, p) ->
            val data = p.first.toByteArray(Charsets.UTF_8)
            val hash = Sha256Hex.digest(data)
            payloads[hash] = data
            SyncRecordDescriptor(id, type, hash, data.size.toLong(), p.second.sorted(), emptyList())
        }.sortedBy { it.id }
        val m = SyncManifest(app = "lienzo", doc = d, rev = rev, author = author, parents = emptyList(), kind = SyncHeadKind.UPDATE, root = d, records = descriptors, affected = emptyList(), group = null)
        return SyncExportedRevision(m, SyncManifestCodec.encode(m), payloads)
    }

    private fun u(n: Int) = WireUuid("aaaaaaaa-0000-4000-8000-%012d".format(n))
    private fun root(id: WireUuid) = """{"createdAt":"41da4cf0d0100000","id":"${id.value}","parentId":null,"title":"Recibido"}"""
    private fun note(id: WireUuid, parent: WireUuid? = null): String {
        val p = parent?.let { "\"${it.value}\"" } ?: "null"
        val xy = if (parent == null) """"x":"4044000000000000","y":"4044000000000000"""" else """"x":null,"y":null"""
        return """{"color":null,"content":{"text":"hola"},"createdAt":"41da4cf0d0100000","h":null,"id":"${id.value}","parentItemId":$p,"sortIndex":"0000000000000000","w":"406b800000000000",$xy,"z":1}"""
    }

    private fun expectCode(code: SyncErrorCode, body: () -> Unit) {
        try {
            body()
            fail("expected $code")
        } catch (e: SyncAdapterException) {
            assertEquals(code, e.code)
        }
    }

    /** Twin of testBentConnectionsTravelAndMalformedShapesAreRejected (WIRE.md: `shape` and `points` only when set). */
    @Test
    fun bentConnectionsTravelAndMalformedShapesAreRejected() = Replica().use { b ->
        val plain = exportA(doc).manifest.records.first { it.type == "lienzo.connection.v1" }
        val local = a.adapter.ids.local(LienzoSyncIds.Kind.CONNECTION, plain.id)!!
        assertFalse(String(a.adapter.readObject(plain.hash, 0, plain.bytes.toInt())).contains("shape"))
        val points = listOf(ConnectionPoint(10.5, -20.0), ConnectionPoint(0.0, 40.0))
        a.store.write(Actor.USER, "doblar") { it.updateConnection(local, ConnectionPatch(shape = Some(ConnectionShape.CURVED), points = Some(points))) }
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(exportA(child), a.adapter))
        val main = exportA(doc)
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(main, a.adapter))
        val received = b.store.connection(b.adapter.ids.local(LienzoSyncIds.Kind.CONNECTION, plain.id)!!)!!
        assertEquals(ConnectionShape.CURVED, received.shape)
        assertEquals(points, received.points)
        assertEquals(SyncFixtures.summary(main), SyncFixtures.summary(b.export(doc, rev, author, visible)))

        val one = "\"3ff0000000000000\""
        fun payload(points: String, shape: String = "") =
            """{"color":null,"createdAt":"41da4cf0d0100000","fromId":"${u(2).value}","id":"${u(3).value}","label":null,$points$shape"style":null,"toId":"${u(4).value}"}"""
        fun decode(json: String) = LienzoSyncCodec.decode(json.toByteArray(), "lienzo.connection.v1", "r") as LienzoSyncCodec.ConnectionRecord
        assertEquals(listOf(ConnectionPoint(1.0, 1.0)), decode(payload("\"points\":[$one,$one],")).points)
        assertEquals(ConnectionShape.ELBOW, decode(payload("", "\"shape\":\"elbow\",")).shape)
        val bad = listOf(
            payload("\"points\":[],"), payload("\"points\":[$one],"), payload("\"points\":null,"), payload("\"points\":[1,2],"),
            payload("\"points\":[${List(66) { one }.joinToString(",")}],"), payload("\"points\":[\"7fe0000000000000\",$one],"),
            payload("", "\"shape\":null,"), payload("", "\"shape\":\"wavy\","),
        )
        for (json in bad) expectCode(SyncErrorCode.INVALID_OBJECT) { decode(json) }
    }

    /** Twin of testFontSizeOnlyTravelsAsNoteV3: a size travels only on `lienzo.note.v3`, which always has one. */
    @Test
    fun fontSizeOnlyTravelsAsNoteV3() {
        fun payload(content: String) =
            """{"color":null,"content":{$content},"createdAt":"41da4cf0d0100000","h":null,"id":"${u(1).value}","parentItemId":null,"sortIndex":"0000000000000000","w":"406b800000000000","x":"4044000000000000","y":"4044000000000000","z":1}"""
        fun decode(json: String, type: String) = LienzoSyncCodec.decode(json.toByteArray(), type, "r") as LienzoSyncCodec.ItemRecord
        val size = "\"fontSize\":\"4048000000000000\""
        assertEquals(SyncJson.Str("4048000000000000"), decode(payload("$size,\"look\":\"text\",\"text\":\"T\""), "lienzo.note.v3").content["fontSize"])
        val bad = listOf(
            payload("$size,\"look\":\"text\",\"text\":\"T\"") to "lienzo.note.v2",
            payload("$size,\"text\":\"T\"") to "lienzo.note.v1",
            payload("\"look\":\"text\",\"text\":\"T\"") to "lienzo.note.v3",
            payload("$size,\"text\":\"T\"") to "lienzo.note.v3",
            payload("\"fontSize\":48,\"look\":\"text\",\"text\":\"T\"") to "lienzo.note.v3",
            payload("\"fontSize\":\"0000000000000000\",\"look\":\"text\",\"text\":\"T\"") to "lienzo.note.v3",
            payload("\"fontSize\":\"bff0000000000000\",\"look\":\"text\",\"text\":\"T\"") to "lienzo.note.v3",
        )
        for ((json, type) in bad) expectCode(SyncErrorCode.INVALID_OBJECT) { decode(json, type) }
    }

    @Test
    fun invalidConnectionEndpointOrColumnParentPublishesNothing() = Replica().use { b ->
        val d = u(1)
        val badConnection = crafted(
            d,
            listOf(
                Triple(d, "lienzo.root.v1", root(d) to emptyList()),
                Triple(u(2), "lienzo.note.v1", note(u(2)) to emptyList()),
                Triple(
                    u(3), "lienzo.connection.v1",
                    """{"color":null,"createdAt":"41da4cf0d0100000","fromId":"${u(2).value}","id":"${u(3).value}","label":null,"style":null,"toId":"${d.value}"}""" to listOf(u(2), d),
                ),
            ),
        )
        expectCode(SyncErrorCode.INVALID_OBJECT) { b.adapter.apply(b.staged(badConnection, a.adapter), null) }
        val badColumn = crafted(
            d,
            listOf(
                Triple(d, "lienzo.root.v1", root(d) to emptyList()),
                Triple(u(2), "lienzo.note.v1", note(u(2)) to emptyList()),
                Triple(u(4), "lienzo.note.v1", note(u(4), u(2)) to listOf(u(2))),
            ),
        )
        expectCode(SyncErrorCode.INVALID_OBJECT) { b.adapter.apply(b.staged(badColumn, a.adapter), null) }
        assertTrue(b.store.boards().isEmpty())
    }

    @Test
    fun unsupportedTypeBlocksOnlyThatBoardAndSucceedsAfterUpgrade() = Replica().use { b ->
        val d = u(1)
        val future = crafted(d, listOf(Triple(d, "lienzo.root.v1", root(d) to emptyList()), Triple(u(2), "lienzo.image.v2", note(u(2)) to emptyList())))
        expectCode(SyncErrorCode.UNSUPPORTED_TYPE) { b.adapter.apply(b.staged(future, a.adapter), null) }
        assertTrue(b.store.boards().isEmpty())
        val other = WireUuid("bbbbbbbb-0000-4000-8000-000000000001")
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(crafted(other, listOf(Triple(other, "lienzo.root.v1", root(other) to emptyList()))), a.adapter))
        val supported = crafted(d, listOf(Triple(d, "lienzo.root.v1", root(d) to emptyList()), Triple(u(2), "lienzo.note.v1", note(u(2)) to emptyList())))
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(supported, a.adapter))
        assertEquals(2, b.store.boards().size)
    }

    @Test
    fun chainABCThenCBackToAConverges() = Replica().use { b ->
        Replica().use { c ->
            for (d in listOf(child, doc)) {
                b.apply(exportA(d), a.adapter)
                c.apply(b.export(d, rev, author, visible), b.adapter)
            }
            val mainOnC = c.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!
            c.store.write(Actor.USER) { it.addItem(mainOnC, NewItem.note("desde C")) }
            val rev2 = WireUuid("33333333-3333-4333-8333-333333333333")
            val fromC = c.export(doc, rev2, author, visible)
            assertEquals(SyncApplyOutcome.APPLIED, a.adapter.apply(c.staged(fromC, c.adapter), null))
            assertEquals(fromC.digest, a.export(doc, rev2, author, visible).digest)
        }
    }

    @Test
    fun deferredWhileEditingAndDeleteGoesThroughTheBoard() = Replica().use { b ->
        val r = exportA(doc)
        b.apply(r, a.adapter)
        val local = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!
        b.adapter.isEditing = { it == local }
        assertEquals(SyncApplyOutcome.DEFERRED, b.apply(r, a.adapter))
        b.adapter.isEditing = { false }
        a.store.write(Actor.USER) { it.deleteBoard(a.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!) }
        val deletion = a.adapter.export(doc, WireUuid.random(), listOf(rev), author, SyncVisibility(visible))
        assertEquals(SyncHeadKind.DELETE, deletion.manifest.kind)
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(deletion, a.adapter))
        assertNull(b.store.board(local))
        assertNotNull(b.store.board(local, includeDeleted = true))
        // M28: the synced deletion is in B's trash; the adapter restores it with the same content.
        assertEquals(listOf(local), b.store.trashList().map { it.entityId })
        b.adapter.restore(doc)
        assertNotNull(b.store.board(local))
        assertEquals(SyncFixtures.summary(r), SyncFixtures.summary(b.export(doc, rev, author, visible)))
        b.adapter.restore(doc)
        b.store.write(Actor.USER) { it.deleteBoard(local) }
        b.adapter.purge(doc)
        assertTrue(b.store.trashList().isEmpty())
        expectCode(SyncErrorCode.INVALID_OBJECT) { b.adapter.restore(doc) }
    }

    @Test
    fun pendingAgentBatchOnTheReceiverDefersTheApplyAndSurvivesAcceptance() = Replica().use { b ->
        b.apply(exportA(doc), a.adapter)
        val local = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!
        // An agent works on B's copy (permission confirm): a pending batch with a new card and an edited one.
        b.store.write(Actor.USER) { it.setPermission(local, BoardPermission.CONFIRM) }
        val edited = b.store.items(local).first { it.kind == ItemKind.NOTE }
        val pending = b.store.write("agent:test") { w ->
            w.editItem(edited.id, ItemPatch(text = "editado por el agente"))
            w.addItem(local, NewItem.note("propuesta del agente"))
        }
        assertEquals(BatchStatus.PENDING, pending.batch?.status)
        // A remote edit of the same board arrives: deferred, nothing of the batch is touched.
        a.store.write(Actor.USER) { it.addItem(a.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)!!, NewItem.note("remota")) }
        val update = a.adapter.export(doc, WireUuid.random(), listOf(rev), author, SyncVisibility(visible))
        assertEquals(SyncApplyOutcome.DEFERRED, b.apply(update, a.adapter))
        fun texts() = b.store.items(local).mapNotNull { it.content.text }.toSet()
        assertTrue(texts().containsAll(listOf("propuesta del agente", "editado por el agente")))
        assertFalse("remota" in texts())
        // A remote deletion defers too.
        val deletion = SyncManifest(
            app = LienzoSyncAdapter.APP_ID, doc = doc, rev = WireUuid.random(), author = author, parents = listOf(rev),
            kind = SyncHeadKind.DELETE, root = null, records = emptyList(), affected = listOf(doc), group = null,
        )
        assertEquals(SyncApplyOutcome.DEFERRED, b.apply(SyncExportedRevision(deletion, SyncManifestCodec.encode(deletion), emptyMap()), a.adapter))
        assertNotNull(b.store.board(local))
        // Accepted: its cards are all there; the board applies again afterwards (the engine decides on divergence).
        b.store.write(Actor.USER) { it.acceptBatch(pending.batch!!.id) }
        assertTrue(texts().containsAll(listOf("propuesta del agente", "editado por el agente")))
        assertTrue(b.store.syncPendingBoards().isEmpty())
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(update, a.adapter))
    }

    /** Twin of testRemovedOwnershipCardDetachesTheChild. */
    @Test
    fun removedOwnershipCardDetachesTheChild() = Replica().use { b ->
        val (tesis, capitulo, archivo) = a.store.write(Actor.USER) { w ->
            val t = w.createBoard("Tesis").board.id
            val c = w.createBoard("Capítulo", t).board.id
            Triple(t, c, w.createBoard("Archivo").board.id)
        }.value
        val tDoc = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, tesis)
        val cDoc = a.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, capitulo)
        val vis = setOf(tDoc, cDoc)
        b.apply(a.export(cDoc, rev, author, vis), a.adapter)
        b.apply(a.export(tDoc, rev, author, vis), a.adapter)
        val bt = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, tDoc)!!
        val bc = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, cDoc)!!
        assertEquals(bt, b.store.board(bc)?.parentId)
        a.store.write(Actor.USER) { it.moveBoard(capitulo, archivo) }
        val update = a.adapter.export(tDoc, WireUuid.random(), listOf(rev), author, SyncVisibility(vis))
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(update, a.adapter))
        assertNotNull(b.store.board(bc))
        assertNull(b.store.board(bc)?.parentId)
        assertTrue(b.store.items(bt).none { it.kind == ItemKind.BOARD })
        val echo = b.export(cDoc, WireUuid.random(), author, vis)
        val root = echo.manifest.records.first { it.id == cDoc }
        assertTrue(String(echo.records.getValue(root.hash), Charsets.UTF_8).contains("\"parentId\":null"))
    }

    // MARK: Swift CLI interop (make sync-interop)

    private fun docJson(r: SyncExportedRevision, source: LienzoSyncAdapter): ByteArray {
        val b64 = Base64.getEncoder()
        fun entry(hash: String, data: ByteArray) = JsonValue.Obj(mapOf("hash" to JsonValue.Str(hash), "data" to JsonValue.Str(b64.encodeToString(data))))
        val assets = r.manifest.records.flatMap { it.assets }.distinctBy { it.hash }.map { entry(it.hash.value, source.readObject(it.hash, 0, it.bytes.toInt())) }
        return Json.encode(
            JsonValue.Obj(
                mapOf(
                    "digest" to JsonValue.Str(r.digest.value),
                    "manifest" to JsonValue.Str(b64.encodeToString(r.manifestBytes)),
                    "records" to JsonValue.Arr(r.records.map { (h, d) -> entry(h.value, d) }),
                    "assets" to JsonValue.Arr(assets),
                ),
            ),
        ).toByteArray(Charsets.UTF_8)
    }

    private fun cliExport(home: File, d: WireUuid): JsonValue {
        val args = mutableListOf("sync", "export-doc", "--doc", d.value, "--rev", rev.value, "--author", author.value, "--with-assets")
        for (v in visible) args += listOf("--visible", v.value)
        return Json.parse(SyncFixtures.runCli(home, *args.toTypedArray()))
    }

    /** Kotlin → Swift: the Swift CLI applies Kotlin's exports into its own library and re-exports the same bytes. */
    @Test
    fun kotlinToSwiftCli() {
        assumeTrue("LIENZO_CLI not set", SyncFixtures.cli != null)
        val home = Files.createTempDirectory("lienzo-sync-swift-").toFile()
        try {
            for (d in listOf(child, doc)) {
                val out = Json.parse(SyncFixtures.runCli(home, "sync", "apply-doc", stdin = docJson(exportA(d), a.adapter)))
                assertEquals("applied", out["outcome"]!!.stringValue)
            }
            val main = exportA(doc)
            val swift = cliExport(home, doc)
            assertEquals(main.digest.value, swift["digest"]!!.stringValue)
            assertArrayEquals(main.manifestBytes, Base64.getDecoder().decode(swift["manifest"]!!.stringValue))
            // Original asset bytes came back unchanged.
            for (asset in (swift["assets"] as JsonValue.Arr).items) {
                assertEquals(asset["hash"]!!.stringValue, Sha256Hex.digest(Base64.getDecoder().decode(asset["data"]!!.stringValue)).value)
            }
        } finally {
            home.deleteRecursively()
        }
    }

    /** Swift → Kotlin: Kotlin applies the Swift CLI's exports and re-exports the same bytes. */
    @Test
    fun swiftCliToKotlin() = Replica().use { c ->
        assumeTrue("LIENZO_CLI not set", SyncFixtures.cli != null)
        a.store.close()
        val reopened = Replica(a.home)
        try {
            var swiftMain: JsonValue? = null
            for (d in listOf(child, doc)) {
                val json = cliExport(a.home, d)
                if (d == doc) swiftMain = json
                val manifestBytes = Base64.getDecoder().decode(json["manifest"]!!.stringValue)
                val manifest = SyncManifestCodec.decode(manifestBytes, SyncProtocolId(1, "lienzo", 1))
                val staging = LienzoMemoryStaging(File(c.home, ".staging/swift"))
                for (e in (json["records"] as JsonValue.Arr).items + (json["assets"] as JsonValue.Arr).items) {
                    staging.add(Base64.getDecoder().decode(e["data"]!!.stringValue))
                }
                val outcome = c.adapter.apply(SyncStagedRevision(manifest, Sha256Hex.digest(manifestBytes), Sha256Hex("cd".repeat(32)), staging), null)
                assertEquals(SyncApplyOutcome.APPLIED, outcome)
            }
            val again = c.export(doc, rev, author, visible)
            assertEquals(swiftMain!!["digest"]!!.stringValue, again.digest.value)
        } finally {
            reopened.close()
            a = Replica()
        }
    }
}
