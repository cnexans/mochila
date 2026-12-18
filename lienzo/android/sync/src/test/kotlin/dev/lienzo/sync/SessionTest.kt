package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.syncExecute
import dev.lienzo.core.syncGeneration
import dev.lienzo.core.syncQuery
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncFaultTransport
import dev.mochila.sync.SyncFixedFreeSpace
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncPlanDirection
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** One Lienzo installation on the real engine (twin of SyncDevice in SessionTests.swift). */
class SyncDevice(val name: String) : AutoCloseable {
    val home: File = Files.createTempDirectory("lienzo-sync-$name-").toFile()
    val store = LienzoStore(home).also { it.postsNotifications = false }
    val service = LienzoSyncService(store).also { it.enable() }
    val pin = Sha256Hex.digest("peer:$name".toByteArray())
    val hooks = LienzoSyncAutoHooks(approve = true)

    fun trust(other: SyncDevice) = service.trust(other.pin, other.name, SyncPlatform.MAC)

    fun session() = service.session(pin, hooks, SyncFixedFreeSpace(1L shl 40))

    fun local(doc: WireUuid): String? = service.adapter.ids.local(LienzoSyncIds.Kind.BOARD, doc)

    fun digest(doc: WireUuid) = service.adapter.export(doc, SessionTest.REV, emptyList(), SessionTest.AUTHOR, SyncVisibility(setOf(doc))).digest

    override fun close() {
        store.close()
        home.deleteRecursively()
    }
}

/** M20 vertical slice on the real engine (memory transport); twin of SessionTests.swift. */
class SessionTest {
    companion object {
        val REV = WireUuid("11111111-1111-4111-8111-111111111111")
        val AUTHOR = WireUuid("22222222-2222-4222-8222-222222222222")
    }

    private lateinit var a: SyncDevice
    private lateinit var b: SyncDevice
    private var doc = WireUuid("00000000-0000-0000-0000-000000000000")
    private var child = doc

    @Before
    fun open() {
        a = SyncDevice("a")
        b = SyncDevice("b")
        val fixture = SyncFixtures.load("board.json")
        SyncFixtures.seed(fixture, a.store, a.service.adapter.ids)
        val args = SyncFixtures.exportArgs(fixture)
        doc = args.doc
        child = args.visible.first { it != doc }
    }

    @After
    fun close() {
        a.close()
        b.close()
    }

    private fun offer(from: SyncDevice, to: SyncDevice) {
        from.trust(to)
        to.trust(from)
        from.service.propose(to.pin, listOf(SyncMessage.SubscribeRoot(doc, true)))
    }

    private fun run(x: SyncDevice, y: SyncDevice, faults: SyncFaultTransport.Faults = SyncFaultTransport.Faults()) = runBlocking {
        x.hooks.reset()
        y.hooks.reset()
        val (tx, ty) = SyncMemoryTransport.pair(x.pin, y.pin)
        val rx = async { x.session().run(SyncFaultTransport(tx, faults)) }
        val ry = async { y.session().run(ty) }
        rx.await() to ry.await()
    }

    private fun texts(d: SyncDevice): Set<String> = d.local(doc)?.let { b -> d.store.items(b).mapNotNull { it.content.text }.toSet() } ?: emptySet()

    private fun note(d: SyncDevice, text: String) {
        val board = d.local(doc)!!
        d.store.write(Actor.USER) { it.addItem(board, NewItem.note(text)) }
    }

    @Test
    fun boardWithColumnConnectionAndChildArrivesWithEqualRecordsThenRepeatIsFree() {
        offer(a, b)
        val (sa, sb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        assertEquals(SyncSessionSummary.End.Done, sb.end)
        val got = b.hooks.outcomes(SyncPlanDirection.INCOMING)
        assertEquals(SyncReceiptOutcome.Committed, got[doc])
        assertEquals(SyncReceiptOutcome.Committed, got[child])
        assertEquals(a.digest(doc), b.digest(doc))
        assertEquals(a.digest(child), b.digest(child))
        val main = b.local(doc)!!
        assertEquals(main, b.store.board(b.local(child)!!)?.parentId)
        val items = b.store.items(main)
        assertEquals(2, items.count { it.parentItemId != null })
        assertEquals(1, b.store.connections(main).size)
        val image = items.first { it.kind == ItemKind.IMAGE }.content.assetIds.first()
        assertEquals(image, Sha256Hex.digest(b.store.assetData(image)).value)
        val ref = items.first { it.kind == ItemKind.REF }
        assertEquals(LienzoSyncCodec.UNAVAILABLE.value, ref.content.linkedBoardId)
        assertFalse(b.store.boards().any { it.title == "Secreto" || it.title == "Privado" })
        val (ra, rb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, rb.end)
        assertEquals(listOf(0L, 0L, 0L, 0L), listOf(ra.bytesIn, ra.bytesOut, rb.bytesIn, rb.bytesOut))
    }

    /**
     * Security review round 2: a proposed grant discloses nothing to exports; the round that activates it re-exports
     * the board under the new scope, so the child link arrives (twin of the Swift test).
     */
    @Test
    fun onlyActiveGrantsWidenExportVisibility() {
        offer(a, b)
        assertEquals("a proposed grant discloses nothing", emptySet<WireUuid>(), a.service.adapter.grantScope())
        val (sa, sb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        assertEquals(SyncSessionSummary.End.Done, sb.end)
        assertTrue(a.service.adapter.grantScope().containsAll(listOf(doc, child)))
        assertNotNull("the child board arrived with its parent in the activation round", b.local(child))
    }

    @Test
    fun interruptedTransferPublishesNothingThenResumes() {
        offer(a, b)
        val asset = a.service.adapter.export(doc, REV, emptyList(), AUTHOR, SyncVisibility(setOf(doc))).manifest.records.flatMap { it.assets }.first()
        val (sa, _) = run(a, b, SyncFaultTransport.Faults(closeWhen = { it.kind == SyncFrameKind.BINARY && it.body.size.toLong() == asset.bytes }))
        assertNotEquals(SyncSessionSummary.End.Done, sa.end)
        assertNull(b.hooks.outcomes(SyncPlanDirection.INCOMING)[doc])
        assertNull(b.local(doc)?.let { b.store.board(it) })
        val (ra, _) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, ra.end)
        assertEquals(SyncReceiptOutcome.Committed, b.hooks.outcomes(SyncPlanDirection.INCOMING)[doc])
        assertEquals(a.digest(doc), b.digest(doc))
    }

    @Test
    fun corruptObjectIsRejectedWithoutPartialPublicationThenConverges() {
        offer(a, b)
        run(a, b, SyncFaultTransport.Faults(corruptBinary = 0))
        val got = b.hooks.outcomes(SyncPlanDirection.INCOMING)
        assertNotEquals(2, got.values.count { it == SyncReceiptOutcome.Committed })
        for (d in listOf(doc, child)) if (got[d] != SyncReceiptOutcome.Committed) assertNull(b.local(d)?.let { b.store.board(it) })
        val (_, rb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, rb.end)
        assertEquals(a.digest(doc), b.digest(doc))
    }

    @Test
    fun chainABCThenCBackToAConverges() = SyncDevice("c").use { c ->
        offer(a, b)
        run(a, b)
        offer(b, c)
        run(b, c)
        assertEquals(SyncReceiptOutcome.Committed, c.hooks.outcomes(SyncPlanDirection.INCOMING)[doc])
        note(c, "desde C")
        c.trust(a)
        a.trust(c)
        c.service.propose(a.pin, listOf(SyncMessage.SubscribeRoot(doc, true)))
        val (sca, _) = run(c, a)
        assertEquals(SyncSessionSummary.End.Done, sca.end)
        assertTrue("desde C" in texts(a))
        assertEquals(c.digest(doc), a.digest(doc))
        run(a, b)
        assertEquals(c.digest(doc), b.digest(doc))
    }

    /** Review round 2 (twin of SyncSessionCLITests.testDeletingOrMovingAChildBoardConvergesWithoutConflicts). */
    @Test
    fun deletingAChildBoardConvergesInOneRoundWithoutConflicts() {
        offer(a, b)
        run(a, b)
        a.store.write(Actor.USER) { it.deleteBoard(a.local(child)!!) }
        for (round in 1..3) {
            val (sa, sb) = run(a, b)
            assertEquals("round $round", SyncSessionSummary.End.Done, sa.end)
            assertEquals("round $round", SyncSessionSummary.End.Done, sb.end)
            val got = b.hooks.outcomes(SyncPlanDirection.INCOMING).values
            assertTrue("round $round: $got", got.all { it == SyncReceiptOutcome.Committed })
            assertTrue("round $round: ${b.hooks.planErrors}", b.hooks.planErrors.isEmpty())
            if (round > 1) assertEquals("round $round moves nothing", 0L, sb.bytesIn)
        }
        assertNull(b.store.board(b.local(child)!!))
        assertEquals(a.digest(doc), b.digest(doc))
    }

    /** Review round 2: a library at store generation 0 had every board pending forever (twin in SessionTests.swift). */
    @Test
    fun aLibraryAtGenerationZeroHasNoPendingChangesAfterItsFirstCapture() {
        val home = Files.createTempDirectory("lienzo-gen0-").toFile()
        val store = LienzoStore(home).also { it.postsNotifications = false }
        try {
            store.write(Actor.USER) { it.createBoard("Antes") }
            val service = LienzoSyncService(store).also { it.enable() }
            // `enable` now raises generation 0 to 1 (fix-lienzo); reset it to cover a library enabled by an older build.
            store.syncExecute("UPDATE sync_generation SET generation = 0 WHERE id = 1")
            assertEquals(0L, store.syncGeneration())
            val first = service.adapter.changes(0)
            assertEquals("cursor 0 captures every board", 1, first.documents.size)
            assertEquals("nothing pending after capture", emptyList<WireUuid>(), service.adapter.changes(first.generation).documents)
            store.write(Actor.USER) { it.createBoard("Después") }
            assertEquals("a later edit is pending", 1, service.adapter.changes(first.generation).documents.size)
        } finally {
            store.close()
            home.deleteRecursively()
        }
    }

    /** Review round 2: acknowledged commits must survive power loss (synchronous=FULL; Swift twin). */
    @Test
    fun theSyncConnectionIsDurableBeforeAcknowledging() {
        assertEquals(2L, (a.store.syncQuery("PRAGMA synchronous").first().values.first() as Number).toLong())
    }

    @Test
    fun revokeLeavesFurtherEditsLocal() {
        offer(a, b)
        run(a, b)
        a.service.revoke(b.pin)
        note(a, "solo aquí")
        run(a, b)
        assertTrue(b.hooks.outcomes(SyncPlanDirection.INCOMING).isEmpty())
        assertFalse("solo aquí" in texts(b))
        assertFalse(b.service.engine.grants(a.pin).any { it.state == SyncGrantState.ACTIVE })
    }

    /** SyncController.pendingDocuments: changed since the engine's cursor, or head not acknowledged by the peer. */
    private fun pending(d: SyncDevice, peer: Sha256Hex, docs: List<WireUuid>): Int {
        val engine = d.service.engine
        val waiting = d.service.adapter.changes(engine.generationCursor()).documents.filter { it in docs }.toMutableSet()
        for (doc in docs) {
            if (doc in waiting) continue
            val head = engine.heads(doc).firstOrNull()?.rev ?: continue
            if (engine.acknowledgedHead(peer, doc) != head) waiting += doc
        }
        return waiting.size
    }

    /** Twin of testFirstSyncWithoutEditsIsUpToDate: «Al día» after one clean round with no edit since enabling. */
    @Test
    fun firstSyncWithoutEditsIsUpToDate() {
        assertEquals(2, pending(a, b.pin, listOf(doc, child)))
        offer(a, b)
        val (sa, sb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        assertEquals(SyncSessionSummary.End.Done, sb.end)
        assertEquals(0, pending(a, b.pin, listOf(doc, child)))
        assertEquals(0, pending(b, a.pin, listOf(doc, child)))
        assertTrue(a.service.engine.generationCursor() > 0)
    }

    /** Twin of testBoardWithAMissingAssetFileWaitsInsteadOfDroppingTheImage. */
    @Test
    fun boardWithAMissingAssetFileWaitsInsteadOfDroppingTheImage() {
        offer(a, b)
        run(a, b)
        fun image(d: SyncDevice) = d.store.items(d.local(doc)!!).firstOrNull { it.kind == ItemKind.IMAGE }
        val asset = image(a)!!.content.assetId!!
        val file = a.store.assetFile(asset)
        val aside = File(file.path + ".aside")
        assertTrue(file.renameTo(aside))
        note(a, "sin archivo")
        assertTrue(runCatching { a.service.adapter.export(doc, REV, emptyList(), AUTHOR, SyncVisibility(setOf(doc))) }.isFailure)
        val (sa, sb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        assertEquals(SyncSessionSummary.End.Done, sb.end)
        assertFalse("sin archivo" in texts(b))
        assertEquals(asset, image(b)?.content?.assetId)
        assertFalse(doc in a.service.adapter.changes(a.service.engine.generationCursor()).documents)
        assertTrue(aside.renameTo(file))
        val (ra, rb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, ra.end)
        assertEquals(SyncSessionSummary.End.Done, rb.end)
        assertTrue("sin archivo" in texts(b))
        assertEquals(asset, image(b)?.content?.assetId)
        assertEquals(a.digest(doc), b.digest(doc))
        assertEquals(0, pending(a, b.pin, listOf(doc, child)))
    }
}
