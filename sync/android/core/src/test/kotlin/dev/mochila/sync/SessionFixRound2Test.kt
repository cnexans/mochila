package dev.mochila.sync

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * Engine regressions from review round 2 (twin of SessionFixRound2Tests.swift): out-of-scope plans, deletions never
 * held, review plans checked against the local relation, revoked selections and re-paired keys.
 */
class SessionFixRound2Test {
    private lateinit var root: File
    private lateinit var a: TestPeer
    private lateinit var b: TestPeer

    @Before
    fun setUp() {
        root = Sessions.tempRoot()
        a = TestPeer("a", root)
        b = TestPeer("b", root)
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    private fun seed(p: TestPeer, label: String, note: String = "hola", image: ByteArray? = null) {
        val d = p.doc(label)
        p.adapter.createDoc(d, "Doc $label")
        p.adapter.setNote(d, SyncIds.label("note:$label"), note)
        if (image != null) p.adapter.addImage(d, SyncIds.label("image:$label"), image)
    }

    private fun outcomes(s: SyncSessionSummary, doc: WireUuid, r: Sessions.Result): List<SyncReceiptOutcome> {
        val plans = r.all.filterIsInstance<SyncMessage.Plan>().filter { it.doc == doc }.map { it.id }.toSet()
        return s.sent.filterKeys { it in plans }.values.toList() + s.received.filterKeys { it in plans }.values.toList()
    }

    @Test
    fun aPlanForADocumentHeldOutsideTheReceiversScopeIsRefusedWithoutClosingTheRound() = runBlocking {
        val c = TestPeer("c", root)
        seed(a, "shared")
        seed(a, "relayed")
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"))
        Sessions.run(a, c)
        Sessions.grantAll(c, b, SyncIds.label("epoch:cb"), listOf(a.library))
        Sessions.run(c, b)
        assertNotNull("B holds it through C", b.adapter.snapshot(a.doc("relayed")))
        a.trust(b)
        b.trust(a)
        val epoch = SyncIds.label("epoch:ab")
        a.store.saveGrant(SyncGrant(b.pin, epoch, listOf(SyncMessage.SubscribeRoot(a.library, true)), emptyList(), SyncGrantState.ACTIVE, 0))
        b.store.saveGrant(SyncGrant(a.pin, epoch, emptyList(), listOf(SyncMessage.SubscribeRoot(a.doc("shared"), false)), SyncGrantState.ACTIVE, 0))
        a.adapter.setNote(a.doc("shared"), SyncIds.label("note:shared"), "editado en A")
        for ((x, y) in listOf(a to b, b to a)) {
            val r = Sessions.run(x, y)
            assertEquals("never UNAUTHORIZED for the whole pair", SyncSessionSummary.End.Done, r.a.end)
            assertEquals(SyncSessionSummary.End.Done, r.b.end)
            val relayed = outcomes(r.a, a.doc("relayed"), r) + outcomes(r.b, a.doc("relayed"), r)
            assertTrue("$relayed", relayed.all { it == SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT) })
        }
        assertEquals("the shared document still syncs", a.adapter.snapshot(a.doc("shared")), b.adapter.snapshot(a.doc("shared")))
        assertEquals(a.store.heads(a.doc("shared")), b.store.heads(a.doc("shared")))
    }

    @Test
    fun aDeletionOfADocumentNeverHeldChangesNothing() = runBlocking {
        val c = TestPeer("c", root)
        seed(a, "gone")
        val gone = a.doc("gone")
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"))
        Sessions.run(a, c)
        a.adapter.deleteDoc(gone)
        Sessions.grantAll(a, b)
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertNull("the adapter is never asked to write it", b.adapter.snapshot(gone))
        assertEquals(0, b.adapter.totalApplies())
        val ledger = SyncTrashLedger(b.store, b.adapter) { System.currentTimeMillis() }
        assertNull("nothing in the Papelera", ledger.marker(gone))
        assertTrue(ledger.trashed().isEmpty())
        assertTrue(b.hooks.events.none { it is SyncSessionEvent.Trashed })
        assertEquals(a.store.heads(gone).map { it.rev }, b.store.heads(gone).map { it.rev })
        val again = Sessions.run(b, a)
        assertEquals(SyncSessionSummary.End.Done, again.a.end)
        assertTrue("both compare equal", again.a.sent.isEmpty() && again.b.sent.isEmpty())
    }
}
