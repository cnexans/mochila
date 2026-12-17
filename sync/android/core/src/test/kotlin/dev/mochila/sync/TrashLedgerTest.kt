package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Twin of TrashLedgerTests.swift. */
class TrashLedgerTest {
    private val doc = SyncDerivedId.uuid("doc:notebook")
    private val day = 24L * 60 * 60 * 1000
    private lateinit var a: TestDevice
    private lateinit var b: TestDevice

    @Before
    fun setUp() {
        a = TestDevice("a")
        b = TestDevice("b")
        b.clock = a.clock - 5 * day
        b.receive(a.edit(doc, "base"), a)
    }

    @Test
    fun remoteDeletionIsTrashedWithDaysLeftAndRestoreSyncsBack() {
        val deletion = b.edit(doc, null)
        assertEquals(SyncHeadKind.DELETE, deletion.kind)
        assertEquals(SyncReconcileAction.Trash, a.decide(doc, b))
        a.receive(deletion, b)

        val marker = a.trash.trashed().first()
        assertEquals(doc, marker.doc)
        assertEquals(a.clock, marker.receivedAtMillis)
        assertEquals(30L, SyncTrashLedger.daysLeft(marker, a.clock))
        assertEquals(29L, SyncTrashLedger.daysLeft(marker, a.clock + day * 3 / 2))
        a.clock += 2 * day
        assertEquals(marker.receivedAtMillis, a.trash.recordDeletion(doc, deletion.rev, listOf(doc)).receivedAtMillis)

        val restore = a.trash.restore(doc, SyncVisibility(setOf(doc)))
        assertEquals(SyncHeadKind.RESTORE, restore.kind)
        assertEquals(listOf(deletion.rev), restore.parents)
        assertEquals("base", a.adapter.notes[doc])
        assertEquals(restore.rev, a.store.heads(doc).first().rev)
        assertEquals(emptyList<SyncTrashMarker>(), a.trash.trashed())
        assertEquals(restore, a.trash.restore(doc, SyncVisibility(setOf(doc))))
        assertEquals(SyncHeadKind.RESTORE, SyncManifestCodec.decode(a.store.manifest(restore.digest)!!, null).kind)

        assertEquals(SyncReconcileAction.Pull, b.decide(doc, a))
        b.receive(restore, a)
        assertEquals("base", b.adapter.notes[doc])
        assertEquals(emptyList<SyncTrashMarker>(), b.trash.trashed())
        assertEquals(SyncReconcileAction.Acknowledge, b.decide(doc, a))
    }

    @Test
    fun editConcurrentWithDeleteGoesToReviewOnBothSides() {
        a.edit(doc, "edited on A")
        b.edit(doc, null)
        val review = SyncReconcileAction.Review(SyncReviewReason.EDIT_VERSUS_DELETE)
        assertEquals(review, a.decide(doc, b))
        assertEquals(review, b.decide(doc, a))
    }

    @Test
    fun folderDeleteWithOneDivergedNotebookHoldsTheSubtree() {
        val folder = SyncDerivedId.uuid("doc:folder")
        val nb1 = SyncDerivedId.uuid("doc:nb1")
        val nb2 = SyncDerivedId.uuid("doc:nb2")
        val c = TestDevice("c")
        for (d in listOf(folder, nb1, nb2)) {
            val r = a.edit(d, "content of $d")
            b.receive(r, a)
            c.receive(r, a)
        }
        a.edit(nb2, "edited on A while B deletes the folder")
        val deletions = listOf(nb1, nb2, folder).associateWith { b.edit(it, null) }

        val folderDelete = SyncManifest(
            app = "libreta", doc = folder, rev = deletions.getValue(folder).rev, author = b.store.installation(),
            parents = emptyList(), kind = SyncHeadKind.DELETE, root = null, records = emptyList(),
            affected = listOf(nb1, nb2).sorted(), group = null,
        )
        val subtree = SyncSubtreeCheck.deletedDocuments(folderDelete, a.adapter.notes.keys.toSet())
        assertEquals(listOf(folder, nb1, nb2).sorted(), subtree)
        val actions = subtree.associateWith { a.decide(it, b) }
        assertEquals(SyncReconcileAction.Trash, actions[nb1])
        assertEquals(SyncReconcileAction.Review(SyncReviewReason.EDIT_VERSUS_DELETE), actions[nb2])
        assertEquals(SyncSubtreeCheck.Verdict.Hold(listOf(nb2)), SyncSubtreeCheck.evaluate(subtree, actions))
        assertEquals("nothing of the held subtree is applied", 4, a.adapter.notes.size)

        val clean = subtree.associateWith { c.decide(it, b) }
        assertEquals(SyncSubtreeCheck.Verdict.Apply(subtree), SyncSubtreeCheck.evaluate(subtree, clean))
    }

    /** A peer offline for more than 30 days (injected clock) reconnects: no resurrection, the marker wins. */
    @Test
    fun longOfflinePeerCannotResurrectAfterExpiry() {
        val deletion = a.edit(doc, null)
        a.clock += 31 * day
        assertEquals(listOf(doc), a.trash.maintenance(emptySet()))
        assertEquals(SyncMarkerState.EXPIRED, a.trash.markerState(doc))
        assertEquals(deletion.rev, a.store.heads(doc).first().rev)
        assertThrows(SyncReconcileException.NotRestorable::class.java) { a.trash.restore(doc, SyncVisibility(setOf(doc))) }

        assertEquals(SyncReconcileAction.KeepDeleted, a.decide(doc, b))
        assertEquals(SyncReconcileAction.Trash, b.decide(doc, a))

        b.edit(doc, "offline edit")
        assertEquals(SyncReconcileAction.KeepDeleted, a.decide(doc, b))
        assertEquals(SyncReconcileAction.Review(SyncReviewReason.EDIT_VERSUS_DELETE), b.decide(doc, a))
    }

    @Test
    fun maintenanceDoesNotPurgeSyncPinnedPayloadsEarly() {
        a.edit(doc, null)
        a.clock += 29 * day
        assertEquals(emptyList<WireUuid>(), a.trash.maintenance(emptySet()))
        a.clock += day
        assertEquals("a pending review input is exempt", emptyList<WireUuid>(), a.trash.maintenance(setOf(doc)))
        assertFalse(doc in a.adapter.purged)
        assertEquals(listOf(doc), a.trash.maintenance(emptySet()))
        assertTrue(doc in a.adapter.purged)
        val markers = a.store.trashMarkers()
        assertEquals("the compact marker stays", 1, markers.size)
        assertFalse(markers.first().restorable)
        assertEquals(emptyList<WireUuid>(), a.trash.maintenance(emptySet()))
    }
}
