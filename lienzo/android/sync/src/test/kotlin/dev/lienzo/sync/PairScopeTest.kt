package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/**
 * Review round 2 (fix2-lienzo), twin of PairScopeTests.swift: a paired peer B, granted «Tesis» recursively, must not
 * reach a board shared only with another peer C (or no longer shared) by naming its logical ID in a received revision.
 */
class PairScopeTest {
    private val rev = WireUuid("11111111-1111-4111-8111-111111111111")
    private val author = WireUuid("22222222-2222-4222-8222-222222222222")
    private lateinit var r: Replica
    private lateinit var b: Replica
    private var tesis = WireUuid("00000000-0000-4000-8000-000000000000")
    private var privado = tesis
    private lateinit var privadoLocal: String
    private lateinit var note: String

    @Before
    fun open() {
        r = Replica()
        val t = r.store.write(Actor.USER) { it.createBoard("Tesis").board.id }.value
        r.store.write(Actor.USER) { it.addItem(t, NewItem.note("en Tesis")) }
        privadoLocal = r.store.write(Actor.USER) { it.createBoard("Privado").board.id }.value
        note = r.store.write(Actor.USER) { it.addItem(privadoLocal, NewItem.note("secreto")).id }.value
        tesis = r.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, t)
        privado = r.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, privadoLocal)
        // B's grant: Tesis, recursive (computed the way the engine does, on every apply).
        r.adapter.pairScope = { r.adapter.documents(listOf(SyncMessage.SubscribeRoot(tesis, true))).toSet() }
        b = Replica()
        b.adapter.pairScope = { setOf(tesis) }
        val first = r.adapter.export(tesis, rev, emptyList(), author, SyncVisibility(setOf(tesis)))
        assertEquals(SyncApplyOutcome.APPLIED, b.apply(first, r.adapter))
    }

    @After
    fun close() {
        r.close(); b.close()
    }

    private fun bTesis() = b.adapter.ids.local(LienzoSyncIds.Kind.BOARD, tesis)!!

    @Test
    fun aBoardCardForARootBoardOutsideThePairScopeDoesNotAdoptIt() {
        b.store.write(Actor.USER) { w ->
            val fake = w.createBoard("Señuelo", bTesis()).board.id
            b.adapter.ids.map(LienzoSyncIds.Kind.BOARD, fake, privado)
        }
        val attack = b.export(tesis, WireUuid.random(), author, setOf(tesis, privado))
        assertTrue(attack.records.values.any { String(it, Charsets.UTF_8).contains(privado.value) })
        assertEquals(SyncApplyOutcome.APPLIED, r.adapter.apply(r.staged(attack, b.adapter), null))

        assertNull("Privado stays a root board", r.store.board(privadoLocal)?.parentId)
        val tLocal = r.adapter.ids.local(LienzoSyncIds.Kind.BOARD, tesis)!!
        assertEquals("the card stays a card", listOf(privadoLocal),
            r.store.items(tLocal).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
        assertFalse("nothing about Privado is planned to B",
            privado in r.adapter.documents(listOf(SyncMessage.SubscribeRoot(tesis, true))))
        assertEquals(listOf(note), r.store.items(privadoLocal).map { it.id })
        assertEquals(SyncApplyOutcome.APPLIED, r.adapter.apply(r.staged(attack, b.adapter), null))
        assertNull(r.store.board(privadoLocal)?.parentId)
    }

    @Test
    fun aCardNamingARecordOfABoardOutsideThePairScopeIsRefused() {
        val noteLogical = r.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.ITEM, note)
        b.store.write(Actor.USER) { w ->
            val fake = w.addItem(bTesis(), NewItem.note("sobrescrito")).id
            b.adapter.ids.map(LienzoSyncIds.Kind.ITEM, fake, noteLogical)
        }
        val attack = b.export(tesis, WireUuid.random(), author, setOf(tesis))
        try {
            r.adapter.apply(r.staged(attack, b.adapter), null)
            fail("applied")
        } catch (e: SyncAdapterException) {
            assertEquals(SyncErrorCode.INVALID_OBJECT, e.code)
        }
        val kept = r.store.item(note)!!
        assertEquals(privadoLocal, kept.boardId)
        assertEquals("secreto", kept.content.text)
        val tLocal = r.adapter.ids.local(LienzoSyncIds.Kind.BOARD, tesis)!!
        assertEquals("nothing was applied", listOf("en Tesis"), r.store.items(tLocal).mapNotNull { it.content.text })
    }

    @Test
    fun withoutAPairScopeAReceivedCardStillAdoptsItsTarget() {
        r.adapter.pairScope = { null }
        b.store.write(Actor.USER) { w ->
            val child = w.createBoard("Hijo", bTesis()).board.id
            b.adapter.ids.map(LienzoSyncIds.Kind.BOARD, child, privado)
        }
        val update = b.export(tesis, WireUuid.random(), author, setOf(tesis, privado))
        assertEquals(SyncApplyOutcome.APPLIED, r.adapter.apply(r.staged(update, b.adapter), null))
        assertEquals(r.adapter.ids.local(LienzoSyncIds.Kind.BOARD, tesis), r.store.board(privadoLocal)?.parentId)
    }
}
