package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.addRef
import dev.lienzo.core.createBoard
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

    private fun seed(childFirst: Boolean): Pair<WireUuid, WireUuid> {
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
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(tesis, true)))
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
}
