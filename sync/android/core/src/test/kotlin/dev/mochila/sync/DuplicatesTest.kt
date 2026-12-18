package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of DuplicatesTests.swift. */
class DuplicatesTest {
    private fun id(n: Int) = WireUuid.parse("00000000-0000-4000-8000-%012d".format(n))!!

    @Test
    fun suspectedDuplicatesMatchKindAndNormalizedTitleOnly() {
        val local = listOf(
            SyncRoot(id(1), SyncRootKind.LIBRARY, "Lienzo", null, 0),
            SyncRoot(id(2), SyncRootKind.DOCUMENT, "Plan  de viaje", null, 10),
            SyncRoot(id(3), SyncRootKind.FOLDER, "Notas", null, 0),
            SyncRoot(id(4), SyncRootKind.DOCUMENT, "Otro", null, 0),
            SyncRoot(id(5), SyncRootKind.DOCUMENT, "Compartido", null, 0),
            SyncRoot(id(6), SyncRootKind.DOCUMENT, "Cafe\u0301", null, 0),
        )
        val remote = listOf(
            SyncMessage.RootEntry(id(11), SyncRootKind.LIBRARY, "Lienzo"),
            SyncMessage.RootEntry(id(12), SyncRootKind.DOCUMENT, " plan de VIAJE "),
            SyncMessage.RootEntry(id(13), SyncRootKind.FOLDER, "NOTAS"),
            SyncMessage.RootEntry(id(14), SyncRootKind.DOCUMENT, "Notas"),
            SyncMessage.RootEntry(id(5), SyncRootKind.DOCUMENT, "Compartido"),
            SyncMessage.RootEntry(id(15), SyncRootKind.DOCUMENT, "Compartido"),
            SyncMessage.RootEntry(id(16), SyncRootKind.DOCUMENT, "Café"),
        )
        val found = SyncDuplicates.suspected(local, remote).map { listOf(it.local, it.remote) }
        assertEquals(listOf(listOf(id(2), id(12)), listOf(id(3), id(13)), listOf(id(6), id(16))), found)
        assertEquals("a b c", SyncDuplicates.normalizedTitle("  A\tB\n c "))
    }

    @Test
    fun independentByDefaultAndConfirmedLinkGoesToReview() {
        val a = TestDevice("a")
        val b = TestDevice("b")
        val local = id(21)
        val remote = id(22)
        a.edit(local, "hola")
        val rb = b.edit(remote, "chau")
        assertEquals(SyncReconcileAction.Pull, SyncReconciler.decide(null, null, SyncHeadKind.UPDATE, null))
        assertEquals("hola", a.adapter.notes[local])

        val candidate = SyncDuplicateCandidate(local, remote, SyncRootKind.DOCUMENT, "hola", "chau")
        val linked = SyncDuplicates.link(candidate, a.store, a.adapter)
        assertEquals(emptyList<WireUuid>(), linked.parents)
        assertEquals("hola", a.adapter.notes[remote])
        assertNull(a.adapter.notes[local])
        assertEquals(remote, SyncDuplicates.linkedRemote(local, a.store))
        assertEquals(linked, SyncDuplicates.link(candidate, a.store, a.adapter))

        val relation = SyncRevisionGraph.classify(
            SyncRevisionRef(linked.rev, linked.digest), SyncRevisionRef(rb.rev, rb.digest), listOf(linked.record, rb.record),
        )
        assertTrue(relation is SyncRevisionRelation.UnknownBase)
        assertEquals(
            SyncReconcileAction.Review(SyncReviewReason.UNKNOWN_BASE),
            SyncReconciler.decide(relation, SyncHeadKind.UPDATE, SyncHeadKind.UPDATE, null),
        )
        assertEquals("hola", a.adapter.notes[remote])
        assertEquals("chau", b.adapter.notes[remote])
    }

    @Test
    fun linkRefusedWhenRemoteAlreadyHeld() {
        val a = TestDevice("a")
        a.edit(id(31), "uno")
        a.edit(id(32), "dos")
        val candidate = SyncDuplicateCandidate(id(31), id(32), SyncRootKind.DOCUMENT, "", "")
        assertThrows(SyncAdapterException::class.java) { SyncDuplicates.link(candidate, a.store, a.adapter) }
        assertEquals("uno", a.adapter.notes[id(31)])
    }

    @Test
    fun staleMoveGroupIsHeldForReview() {
        val a = TestDevice("a")
        val peer = Sha256Hex.digest("pin:b".toByteArray(Charsets.UTF_8))
        val child = a.edit(id(41), "child")
        val parent = a.edit(id(42), "parent")
        val edited = a.edit(id(42), "parent edited")
        val members = listOf(
            SyncMoveGroupCheck.Member(id(41), child.rev, id(141)),
            SyncMoveGroupCheck.Member(id(42), parent.rev, id(142)),
        )
        val (verdict, reviews) = SyncMoveGroupCheck.hold(members, peer, a.reviews)
        assertEquals(SyncMoveGroupCheck.Verdict.Review(listOf(id(42))), verdict)
        assertEquals(listOf(id(42)), reviews.map { it.doc })
        assertEquals(edited.rev, reviews.single().localHead)
        assertEquals(SyncReviewRecord.State.WAITING, reviews.single().state)
        assertEquals(child.rev, a.store.heads(id(41)).first().rev)
        assertEquals(edited.rev, a.store.heads(id(42)).first().rev)
        val fresh = listOf(SyncMoveGroupCheck.Member(id(41), child.rev, id(141)))
        assertEquals(SyncMoveGroupCheck.Verdict.Commit, SyncMoveGroupCheck.hold(fresh, peer, a.reviews).first)
    }
}
