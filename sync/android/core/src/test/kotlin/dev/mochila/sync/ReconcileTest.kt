package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Corpus-driven: conformance/reconcile (decisions, subtree verdicts and derived IDs), shared with ReconcileTests.swift. */
class ReconcileTest {
    companion object {
        fun doc(label: String): WireUuid {
            val h = Sha256Hex.digest("doc:$label".toByteArray(Charsets.UTF_8)).value
            return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
        }

        fun relation(name: String): SyncRevisionRelation? = when (name) {
            "same" -> SyncRevisionRelation.Same
            "ancestor" -> SyncRevisionRelation.Ancestor
            "descendant" -> SyncRevisionRelation.Descendant
            "divergent" -> SyncRevisionRelation.Divergent(doc("base"))
            "unknown_base" -> SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.DISJOINT)
            "needs_history" -> SyncRevisionRelation.NeedsHistory(listOf(doc("missing")))
            "abort" -> SyncRevisionRelation.Abort(SyncRevisionRelation.Abort.Reason.CYCLE)
            "absent" -> null
            else -> error("unknown relation $name")
        }

        fun action(label: String): SyncReconcileAction = when {
            label == "acknowledge" -> SyncReconcileAction.Acknowledge
            label == "pull" -> SyncReconcileAction.Pull
            label == "push" -> SyncReconcileAction.Push
            label == "trash" -> SyncReconcileAction.Trash
            label == "keep_deleted" -> SyncReconcileAction.KeepDeleted
            label == "history" -> SyncReconcileAction.RequestHistory(emptyList())
            label.startsWith("review:") ->
                SyncReconcileAction.Review(SyncReviewReason.entries.first { it.wire == label.removePrefix("review:") })
            else -> SyncReconcileAction.Abort(
                SyncRevisionRelation.Abort.Reason.entries.first { it.id == label.removePrefix("abort:") },
            )
        }
    }

    @Test
    fun decisions() {
        val cases = Corpus.json("reconcile/decisions.json")["cases"]!!.items!!
        assertTrue(cases.size >= 20)
        for (c in cases) {
            val name = c["name"]!!.str!!
            val local = c["local"]?.str?.let { s -> SyncHeadKind.entries.first { it.wire == s } }
            val remote = c["remote"]!!.str!!.let { s -> SyncHeadKind.entries.first { it.wire == s } }
            val marker = c["marker"]?.str?.let { s -> SyncMarkerState.entries.first { it.wire == s } }
            val action = SyncReconciler.decide(relation(c["relation"]!!.str!!), local, remote, marker)
            assertEquals(name, c["action"]!!.str, action.label)
        }
    }

    @Test
    fun subtreeVerdicts() {
        for (c in Corpus.json("reconcile/decisions.json")["subtree"]!!.items!!) {
            val name = c["name"]!!.str!!
            val docs = c["documents"]!!.items!!.map { doc(it.str!!) }
            val actions = c["actions"]!!.members!!.associate { (k, v) -> doc(k) to action(v.str!!) }
            val result = c["result"]!!.items!!.map { doc(it.str!!) }.sorted()
            when (val verdict = SyncSubtreeCheck.evaluate(docs, actions)) {
                is SyncSubtreeCheck.Verdict.Apply -> { assertEquals(name, "apply", c["verdict"]!!.str); assertEquals(name, result, verdict.trash) }
                is SyncSubtreeCheck.Verdict.Hold -> { assertEquals(name, "hold", c["verdict"]!!.str); assertEquals(name, result, verdict.diverged) }
                is SyncSubtreeCheck.Verdict.NeedsHistory -> {
                    assertEquals(name, "history", c["verdict"]!!.str)
                    assertEquals(name, result, verdict.missing.keys.sorted())
                }
            }
        }
    }

    @Test
    fun derivedIds() {
        val corpus = Corpus.json("reconcile/ids.json")
        fun uuid(v: SyncJson?) = WireUuid(v!!.str!!)
        for (v in corpus["uuid"]!!.items!!) assertEquals(uuid(v["uuid"]), SyncDerivedId.uuid(v["label"]!!.str!!))
        for (v in corpus["review"]!!.items!!) {
            assertEquals(uuid(v["id"]), SyncDerivedId.review(uuid(v["doc"]), uuid(v["a"]), uuid(v["b"])))
        }
        val installation = uuid(corpus["installation"])
        val resolution = corpus["resolution"]!!
        assertEquals(uuid(resolution["rev"]), SyncDerivedId.resolution(installation, uuid(resolution["review"])))
        val fork = corpus["fork"]!!
        assertEquals(uuid(fork["doc"]), SyncDerivedId.fork(installation, uuid(fork["review"])))
        assertEquals(uuid(fork["rev"]), SyncDerivedId.forkRevision(installation, uuid(fork["review"])))
        val restore = corpus["restore"]!!
        assertEquals(uuid(restore["rev"]), SyncDerivedId.restore(installation, uuid(restore["deletion"])))
    }

    @Test
    fun onlyDeleteManifestsDeleteAndOnlyHeldDocuments() {
        val a = WireUuid.random()
        val folder = doc("folder")
        val nb1 = doc("nb1")
        val other = doc("other")
        val delete = SyncManifest(
            app = "libreta", doc = folder, rev = a, author = a, parents = emptyList(), kind = SyncHeadKind.DELETE,
            root = null, records = emptyList(), affected = listOf(nb1, other).sorted(), group = null,
        )
        assertEquals(listOf(folder, nb1).sorted(), SyncSubtreeCheck.deletedDocuments(delete, setOf(folder, nb1)))
        val update = delete.copy(kind = SyncHeadKind.UPDATE, affected = emptyList())
        assertEquals(emptyList<WireUuid>(), SyncSubtreeCheck.deletedDocuments(update, setOf(folder, nb1)))
    }

    @Test
    fun receiptMatchingAndReplay() {
        val plan = SyncMessage.Plan(
            WireUuid.random(), WireUuid.random(), null, WireUuid.random(), WireUuid.random(),
            Sha256Hex.digest("m".toByteArray()), 1, emptyList(), SyncPlanMode.REVIEW,
        )
        assertTrue(SyncReceiptCheck.matches(SyncMessage.Stored(plan.id, plan.doc, plan.head, plan.manifestHash), plan))
        assertTrue(SyncReceiptCheck.matches(SyncMessage.Committed(plan.id, plan.doc, plan.head, plan.manifestHash), plan))
        assertFalse(SyncReceiptCheck.matches(SyncMessage.Stored(plan.id, plan.doc, WireUuid.random(), plan.manifestHash), plan))

        val peer = Sha256Hex.digest("peer".toByteArray())
        assertNull(SyncReceiptCheck.replay(plan, peer, null))
        val stored = SyncStoredReceipt(plan.id, peer, plan.doc, plan.head, plan.manifestHash, SyncReceiptOutcome.Stored, 0)
        assertEquals(stored, SyncReceiptCheck.replay(plan, peer, stored))
        try {
            SyncReceiptCheck.replay(plan.copy(manifestHash = Sha256Hex.digest("n".toByteArray())), peer, stored)
            fail("replay with changed metadata")
        } catch (e: SyncReconcileException.ReplayMismatch) {
            assertEquals(plan.id, e.plan)
            assertEquals(SyncErrorCode.INVALID_OBJECT, e.code)
        }
    }
}
