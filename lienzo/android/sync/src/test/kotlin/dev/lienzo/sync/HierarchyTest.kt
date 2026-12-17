package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.addRef
import dev.lienzo.core.createBoard
import dev.lienzo.core.moveBoard
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncFixedFreeSpace
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncOutOfSelection
import dev.mochila.sync.SyncSession
import dev.mochila.sync.SyncSessionConfiguration
import dev.mochila.sync.SyncSessionContext
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.WireUuid
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Twin of HierarchyTests.swift: a selected parent board arrives with its subtree, in both arrival orders. */
class HierarchyTest {
    private lateinit var a: SyncDevice
    private lateinit var b: SyncDevice

    @Before
    fun open() {
        a = SyncDevice("a")
        b = SyncDevice("b")
    }

    @After
    fun close() {
        a.close()
        b.close()
    }

    /** A session over a bare adapter, as the apps build it (SyncServices.kt, SyncAppHost.swift). */
    private fun appSession(d: SyncDevice): SyncSession {
        val adapter = LienzoSyncAdapter(d.store).also { it.enable() }
        val config = SyncSessionConfiguration(LienzoSyncAdapter.APP_ID, adapter.adapterVersion, localPin = d.pin)
        return SyncSession(
            SyncSessionContext(config, d.service.engine, adapter, SyncDefaultCapacityEstimator(), SyncFixedFreeSpace(1L shl 40), d.hooks, d.service.stagingDirectory),
        )
    }

    private fun run(x: SyncDevice, y: SyncDevice) = runBlocking {
        x.hooks.reset()
        y.hooks.reset()
        val (tx, ty) = SyncMemoryTransport.pair(x.pin, y.pin)
        val rx = async { appSession(x).run(tx) }
        val ry = async { appSession(y).run(ty) }
        rx.await() to ry.await()
    }

    private fun seed(childFirst: Boolean, childOnly: Boolean = false): Pair<WireUuid, WireUuid> {
        val low = WireUuid("00000000-0000-4000-8000-000000000001")
        val high = WireUuid("ffffffff-ffff-4fff-bfff-ffffffffffff")
        val (tesis, capitulo) = if (childFirst) high to low else low to high
        a.store.write(Actor.USER) { w ->
            val t = w.createBoard("E2E Tesis").board
            w.addItem(t.id, NewItem.note("Idea inicial"))
            val c = w.createBoard("E2E Capítulo", t.id).board
            w.addItem(c.id, NewItem.note("Borrador"))
            a.service.adapter.ids.map(LienzoSyncIds.Kind.BOARD, t.id, tesis)
            a.service.adapter.ids.map(LienzoSyncIds.Kind.BOARD, c.id, capitulo)
        }
        a.trust(b)
        b.trust(a)
        a.service.propose(b.pin, listOf(if (childOnly) SyncMessage.SubscribeRoot(capitulo, false) else SyncMessage.SubscribeRoot(tesis, true)))
        return tesis to capitulo
    }

    private fun check(ids: Pair<WireUuid, WireUuid>) {
        val t = b.local(ids.first)!!
        val c = b.local(ids.second)!!
        assertEquals(t, b.store.board(c)?.parentId)
        assertEquals(listOf("E2E Capítulo"), b.store.boards().filter { it.parentId == t }.map { it.title })
        assertEquals(listOf(c), b.store.items(t).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
    }

    private fun scenario(childFirst: Boolean) {
        val ids = seed(childFirst)
        val (sa, sb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        assertEquals(SyncSessionSummary.End.Done, sb.end)
        check(ids)
        run(b, a)
        run(a, b)
        check(ids)
    }

    @Test fun selectedParentArrivesWithItsSubtreeChildFirst() = scenario(childFirst = true)

    @Test fun selectedParentArrivesWithItsSubtreeParentFirst() = scenario(childFirst = false)

    /** Twin of testReferencedBoardOutsideTheSelectionIsOutOfSelection. */
    @Test
    fun referencedBoardOutsideTheSelectionIsOutOfSelection() {
        val (tesis, capitulo) = seed(childFirst = false)
        val archivo = a.store.write(Actor.USER) { w ->
            val archivo = w.createBoard("E2E Archivo").board.id
            w.addRef(a.local(tesis)!!, archivo)
            archivo
        }.value
        val (sa, _) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        val logical = a.service.adapter.ids.logical(LienzoSyncIds.Kind.BOARD, archivo)!!
        assertEquals(mapOf(logical to b.pin), SyncOutOfSelection.compute(a.service.engine, a.service.adapter))
        assertNull(b.local(logical)?.let { b.store.board(it) })
        assertEquals(emptyMap<WireUuid, Sha256Hex>(), SyncOutOfSelection.compute(b.service.engine, b.service.adapter))
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(tesis, true), SyncMessage.SubscribeRoot(logical, false)))
        run(a, b)
        assertEquals(emptyMap<WireUuid, Sha256Hex>(), SyncOutOfSelection.compute(a.service.engine, a.service.adapter))
        check(tesis to capitulo)
    }

    /** Twin of testWholeLibrarySelectionSurvivesRoundsBothWays. */
    @Test
    fun wholeLibrarySelectionSurvivesRoundsBothWays() {
        val ids = seed(childFirst = true)
        b.store.write(Actor.USER) { it.createBoard("E2E Solo B") }
        val library = a.service.library()
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(library, true)))
        for (round in 0 until 2) {
            val (sa, sb) = run(a, b)
            assertEquals("round $round A→B", SyncSessionSummary.End.Done, sa.end)
            assertEquals("round $round A→B", SyncSessionSummary.End.Done, sb.end)
            check(ids)
            b.store.write(Actor.USER) { it.addItem(b.local(ids.first)!!, NewItem.note("B $round")) }
            val (rb, ra) = run(b, a)
            assertEquals("round $round B→A", SyncSessionSummary.End.Done, rb.end)
            assertEquals("round $round B→A", SyncSessionSummary.End.Done, ra.end)
            assertTrue(a.store.items(a.local(ids.first)!!).any { it.content.text == "B $round" })
        }
        val titles = setOf("E2E Tesis", "E2E Capítulo", "E2E Solo B")
        assertEquals(titles, a.store.boards().map { it.title }.toSet())
        assertEquals(titles, b.store.boards().map { it.title }.toSet())
        assertNull("the library ID is never a board", b.local(library)?.let { b.store.board(it) })
        assertEquals(a.digest(ids.first), b.digest(ids.first))
    }

    /** Twin of testChildOnlyGrantKeepsTheOwnersHierarchy: a redacted (null) parent from B is no detachment on A. */
    @Test
    fun childOnlyGrantKeepsTheOwnersHierarchy() {
        val (tesis, capitulo) = seed(childFirst = true, childOnly = true)
        val (sa, sb) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, sa.end)
        assertEquals(SyncSessionSummary.End.Done, sb.end)
        val cb = b.local(capitulo)!!
        assertNull("B holds the child as a local root", b.store.board(cb)?.parentId)
        assertNull("the parent never reaches B", b.local(tesis)?.let { b.store.board(it) })
        b.store.write(Actor.USER) { it.addItem(cb, NewItem.note("Editado en B")) }
        val (rb, ra) = run(b, a)
        assertEquals(SyncSessionSummary.End.Done, rb.end)
        assertEquals(SyncSessionSummary.End.Done, ra.end)
        fun checkOwner(label: String) {
            val t = a.local(tesis)!!
            val c = a.local(capitulo)!!
            assertTrue("$label: the edit returned", a.store.items(c).any { it.content.text == "Editado en B" })
            assertEquals("$label: Capítulo still under Tesis on A", t, a.store.board(c)?.parentId)
            assertEquals(label, listOf(c), a.store.items(t).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
        }
        checkOwner("first return")
        for (round in 0 until 2) {
            val (x, y) = run(a, b)
            assertEquals("repeat $round", SyncSessionSummary.End.Done, x.end)
            assertEquals("repeat $round", SyncSessionSummary.End.Done, y.end)
            val (z, w) = run(b, a)
            assertEquals("repeat $round", SyncSessionSummary.End.Done, z.end)
            assertEquals("repeat $round", SyncSessionSummary.End.Done, w.end)
            checkOwner("repeat $round")
            assertNull("repeat $round: B keeps a local root", b.store.board(cb)?.parentId)
        }
        assertEquals(a.digest(capitulo), b.digest(capitulo))
    }

    /**
     * Twin of testInterruptedMoveConvergesWithoutEchoingTheTransientDetachment: A moves Capítulo from Tesis to Destino;
     * the session drops right after B committed Tesis. B sends no exit for Capítulo nor a redacted Tesis, opens no review,
     * and both sides converge (A keeps its deep link to Capítulo).
     */
    @Test
    fun interruptedMoveConvergesWithoutEchoingTheTransientDetachment() {
        val tesis = WireUuid("00000000-0000-4000-8000-000000000001")
        val destino = WireUuid("80000000-0000-4000-8000-000000000002")
        val capitulo = WireUuid("ffffffff-ffff-4fff-bfff-ffffffffffff")
        val (t, c, d) = a.store.write(Actor.USER) { w ->
            val t = w.createBoard("E2E Tesis").board
            val c = w.createBoard("E2E Capítulo", t.id).board
            w.addItem(c.id, NewItem.note("Borrador"))
            val d = w.createBoard("E2E Destino", t.id).board
            w.addItem(t.id, NewItem.note("Ver lienzo://b/${c.id}"))
            a.service.adapter.ids.map(LienzoSyncIds.Kind.BOARD, t.id, tesis)
            a.service.adapter.ids.map(LienzoSyncIds.Kind.BOARD, c.id, capitulo)
            a.service.adapter.ids.map(LienzoSyncIds.Kind.BOARD, d.id, destino)
            Triple(t.id, c.id, d.id)
        }.value
        a.trust(b)
        b.trust(a)
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(tesis, true)))
        val (s0, r0) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, s0.end)
        assertEquals(SyncSessionSummary.End.Done, r0.end)
        val link = "Ver lienzo://b/$c"

        a.store.write(Actor.USER) { it.moveBoard(c, d) }
        val (cutA, cutB) = runBlocking {
            a.hooks.reset()
            b.hooks.reset()
            val (tx, ty) = SyncMemoryTransport.pair(a.pin, b.pin)
            val rx = async { appSession(a).run(tx) }
            val ry = async { appSession(b).run(CuttingTransport(ty, 1)) }
            rx.await() to ry.await()
        }
        assertTrue("${cutA.end}", cutA.end != SyncSessionSummary.End.Done)
        assertTrue("${cutB.end}", cutB.end != SyncSessionSummary.End.Done)
        assertNull("B holds the transient detachment", b.store.board(b.local(capitulo)!!)?.parentId)

        val (s1, r1) = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, s1.end)
        assertEquals(SyncSessionSummary.End.Done, r1.end)
        assertTrue("no review", b.service.engine.reviews().none { it.state != dev.mochila.sync.SyncReviewRecord.State.RESOLVED })
        assertEquals("no exit from B", listOf(dev.mochila.sync.SyncHeadKind.UPDATE), b.service.engine.heads(capitulo).map { it.kind })
        assertTrue("A keeps its deep link", a.store.items(t).any { it.content.text == link })
        val bc = b.local(capitulo)!!
        val bd = b.local(destino)!!
        assertEquals(bd, b.store.board(bc)?.parentId)
        assertEquals(listOf(bd), b.store.items(b.local(tesis)!!).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
        assertEquals(listOf(bc), b.store.items(bd).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
        val visible = dev.mochila.sync.SyncVisibility(setOf(tesis, capitulo, destino))
        for (doc in listOf(tesis, capitulo, destino)) {
            fun digest(x: SyncDevice) = x.service.adapter.export(doc, SessionTest.REV, emptyList(), SessionTest.AUTHOR, visible).digest
            assertEquals("$doc", digest(a), digest(b))
        }
        run(a, b) // Capítulo's own revision, once Destino's card brought it back into B's scope
        assertEquals(a.service.engine.heads(capitulo).map { it.rev }, b.service.engine.heads(capitulo).map { it.rev })
        for ((x, y) in listOf(b to a, a to b)) {
            val (s3, r3) = run(x, y)
            assertEquals(SyncSessionSummary.End.Done, s3.end)
            assertEquals(SyncSessionSummary.End.Done, r3.end)
            assertEquals("a clean repeat round", listOf(0L, 0L), listOf(s3.bytesIn, s3.bytesOut))
        }
        assertTrue("A keeps its deep link", a.store.items(t).any { it.content.text == link })
    }

    /** Closes the connection right after this side sent [limit] COMMITTED receipts (a connection dropped mid-session). */
    private class CuttingTransport(private val inner: dev.mochila.sync.SyncTransport, private val limit: Int) : dev.mochila.sync.SyncTransport by inner {
        private var commits = 0

        override suspend fun send(frame: dev.mochila.sync.SyncFrame) {
            inner.send(frame)
            if (frame.kind == dev.mochila.sync.SyncFrameKind.JSON &&
                dev.mochila.sync.SyncMessageCodec.decode(frame.body) is SyncMessage.Committed && ++commits >= limit
            ) inner.close()
        }
    }
}
