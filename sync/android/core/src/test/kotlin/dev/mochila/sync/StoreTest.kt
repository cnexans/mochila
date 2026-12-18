package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files

/** The engine store over SyncSql (twin of StoreTests.swift). The schema golden is shared with Swift. */
class StoreTest {
    private class Boom : RuntimeException()

    companion object {
        fun uuid(label: String): WireUuid {
            val h = Sha256Hex.digest(label.toByteArray()).value
            return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
        }

        fun hash(label: String) = Sha256Hex.digest(label.toByteArray())

        fun master(sql: SyncSql): String = sql.query(
            "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name LIKE 'mochila_sync_%' OR tbl_name LIKE 'mochila_sync_%' ORDER BY type, name",
        ).joinToString("") { row ->
            listOf(row.text("type") ?: "", row.text("name") ?: "", row.text("tbl_name") ?: "", row.text("sql") ?: "NULL").joinToString("|") + "\n"
        }
    }

    private fun store(path: String = ":memory:") = SqlSyncStore(SyncSqlConnection.open(path)).apply { enable() }

    @Test
    fun embeddedSchemaMatchesTheCorpus() {
        assertEquals(String(Corpus.bytes("schema-sync.sql")), SqlSyncStore.SCHEMA)
    }

    @Test
    fun schemaMatchesTheSharedGolden() {
        assertEquals(String(Corpus.bytes("schema-sync.golden.txt")), master(store().sql))
    }

    @Test
    fun enableIsIdempotentAndKeepsTheInstallation() {
        val sql = SyncSqlConnection.open(":memory:")
        val s = SqlSyncStore(sql)
        assertFalse(s.isEnabled())
        assertThrows(SyncStoreException::class.java) { s.installation() }
        s.enable()
        val id = s.installation()
        val before = master(sql)
        s.enable()
        assertEquals(id, s.installation())
        assertEquals(before, master(sql))
        assertTrue(s.isEnabled())
    }

    @Test
    fun rollbackLeavesNoPartialPlanReceiptOrMapping() {
        val s = store()
        val plan = SyncMessage.Plan(uuid("plan:1"), uuid("doc:1"), null, uuid("rev:1"), uuid("epoch:1"), hash("m"), 10,
            listOf("fake.note.v1"), SyncPlanMode.APPLY)
        assertThrows(Boom::class.java) {
            s.transaction {
                s.savePlan(SyncStoredPlan(plan, hash("peer"), SyncPlanDirection.INCOMING, "queued"))
                s.saveReceipt(SyncStoredReceipt(plan.id, hash("peer"), plan.doc, plan.head, plan.manifestHash, SyncReceiptOutcome.Committed, 0))
                s.map("note", "7", uuid("note:7"))
                throw Boom()
            }
        }
        assertNull(s.plan(plan.id))
        assertNull(s.receipt(plan.id))
        assertNull(s.logicalId("note", "7"))
        s.savePlan(SyncStoredPlan(plan, hash("peer"), SyncPlanDirection.INCOMING, "queued"))
        assertEquals(plan, s.plan(plan.id)?.plan)
    }

    @Test
    fun receiptReplayAndReusedIdWithChangedFields() {
        val s = store()
        val r = SyncStoredReceipt(uuid("plan:1"), hash("peer"), uuid("doc:1"), uuid("rev:2"), hash("m2"),
            SyncReceiptOutcome.Committed, 5000)
        s.saveReceipt(r)
        s.saveReceipt(r.copy(outcome = SyncReceiptOutcome.Conflict(listOf(uuid("rev:1"), uuid("rev:2")))))
        assertEquals("a final outcome is kept on replay", r, s.receipt(r.plan))
        // A conflict is not final (RFC «Compare current heads again after replay»): the next decision replaces it.
        val held = r.copy(plan = uuid("plan:3"), outcome = SyncReceiptOutcome.Conflict(listOf(uuid("rev:1"), uuid("rev:2"))))
        s.saveReceipt(held)
        s.saveReceipt(held.copy(outcome = SyncReceiptOutcome.Committed))
        assertEquals("a held plan may apply later", SyncReceiptOutcome.Committed, s.receipt(held.plan)?.outcome)
        val e = assertThrows(SyncStoreException::class.java) { s.saveReceipt(r.copy(manifestHash = hash("other"))) }
        assertEquals(SyncStoreException.Code.RECEIPT_MISMATCH, e.code)
        val rejected = r.copy(plan = uuid("plan:2"), outcome = SyncReceiptOutcome.Rejected(SyncErrorCode.UNSUPPORTED_TYPE))
        s.saveReceipt(rejected)
        assertEquals(rejected.outcome, s.receipt(rejected.plan)?.outcome)
        s.saveReceipt(rejected.copy(outcome = SyncReceiptOutcome.Committed))
        assertEquals("a rejection may be retried", SyncReceiptOutcome.Committed, s.receipt(rejected.plan)?.outcome)
    }

    @Test
    fun mappingsAreUniqueInBothDirections() {
        val s = store()
        s.map("page", "1", uuid("a"))
        s.map("page", "1", uuid("a"))
        s.map("card", "1", uuid("a"))
        for ((local, logical) in listOf("1" to uuid("b"), "2" to uuid("a"))) {
            val e = assertThrows(SyncStoreException::class.java) { s.map("page", local, logical) }
            assertEquals(SyncStoreException.Code.MAPPING_CONFLICT, e.code)
        }
        assertEquals("1", s.localId("page", uuid("a")))
        assertEquals(uuid("a"), s.logicalId("card", "1"))
    }

    /** The per-object lookup and per-plan removal the session uses instead of scanning every pending row. */
    @Test
    fun pendingLookupsAndRemovalAreKeyedByPeerHashAndPlan() {
        val s = store()
        val (p1, p2, p3) = listOf(uuid("plan:1"), uuid("plan:2"), uuid("plan:3"))
        fun t(plan: WireUuid, peer: String, obj: String) = SyncPendingTransfer(plan, hash(peer), hash(obj), 10, 5)
        listOf(t(p2, "peer", "x"), t(p1, "peer", "x"), t(p1, "peer", "y"), t(p2, "peer", "z"), t(p3, "other", "x")).forEach(s::savePendingTransfer)
        assertEquals(listOf(t(p1, "peer", "x"), t(p2, "peer", "x")), s.pendingTransfers(hash("peer"), hash("x")))
        assertEquals(emptyList<SyncPendingTransfer>(), s.pendingTransfers(hash("peer"), hash("w")))
        s.removePendingTransfers(hash("peer"), p1, setOf(hash("z")))
        assertEquals(listOf(t(p2, "peer", "x")), s.pendingTransfers(hash("peer")))
        s.removePendingTransfers(hash("peer"), null, setOf(hash("x")))
        assertEquals(emptyList<SyncPendingTransfer>(), s.pendingTransfers(hash("peer")))
        assertEquals(listOf(t(p3, "other", "x")), s.pendingTransfers(hash("other")))
    }

    @Test
    fun stagedPrefixSurvivesAReopen() {
        val dir = Files.createTempDirectory("store").toFile()
        try {
            val path = dir.resolve("lib.sqlite").path
            val t = SyncPendingTransfer(uuid("plan:1"), hash("peer"), hash("obj"), 1000, 400)
            (store(path).sql as SyncSqlConnection).use { SqlSyncStore(it).savePendingTransfer(t) }
            val s = store(path)
            assertEquals(listOf(t), s.pendingTransfers(hash("peer")))
            s.removePendingTransfer(t.plan, t.hash)
            assertEquals(emptyList<SyncPendingTransfer>(), s.allPendingTransfers())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun ancestryIsBoundedAt4096() {
        val s = store()
        val doc = uuid("doc:long")
        var parent: WireUuid? = null
        s.transaction {
            for (i in 0 until 5000) {
                val rev = uuid("rev:$i")
                s.saveRevision(SyncStoredRevision(doc, rev, listOfNotNull(parent), hash("manifest:$i"), SyncHeadKind.UPDATE, uuid("author")))
                parent = rev
            }
        }
        val records = s.ancestry(doc, parent!!, SyncRevisionGraph.MAX_REVISIONS_PER_ROUND)
        assertEquals(4096, records.size)
        assertEquals(parent, records.first().rev)
        assertEquals(listOf(uuid("rev:2"), uuid("rev:1"), uuid("rev:0")), s.ancestry(doc, uuid("rev:2"), 4096).map { it.rev })
    }

    @Test
    fun revisionsAreIdempotentAndRejectAChangedDigest() {
        val s = store()
        val r = SyncStoredRevision(uuid("d"), uuid("r"), emptyList(), hash("x"), SyncHeadKind.UPDATE, uuid("a"))
        s.saveHistory(r.doc, listOf(r.record))
        assertNull("history alone has no kind or author", s.revision(r.doc, r.rev))
        s.saveRevision(r)
        s.saveRevision(r)
        assertEquals(r, s.revision(r.doc, r.rev))
        assertThrows(SyncStoreException::class.java) { s.saveRevision(r.copy(digest = hash("y"))) }
        s.setHead(r.doc, r.rev)
        assertEquals(listOf(r), s.heads(r.doc))
    }

    @Test
    fun grantsReplaceOnlyWhenActiveAndRevokeImmediately() {
        val s = store()
        val peer = hash("peer")
        val root = SyncMessage.SubscribeRoot(uuid("root"), true)
        val e1 = SyncGrant(peer, uuid("e1"), listOf(root), emptyList(), SyncGrantState.ACTIVE, 1000)
        s.saveGrant(e1)
        val e2 = SyncGrant(peer, uuid("e2"), listOf(root), listOf(root), SyncGrantState.PROPOSED, 2000)
        s.saveGrant(e2)
        assertEquals(listOf(e1.epoch, e2.epoch), s.grants(peer).map { it.epoch })
        assertEquals(e2, s.grant(peer))
        s.saveGrant(e2.copy(state = SyncGrantState.ACTIVE))
        assertEquals(listOf(e2.copy(state = SyncGrantState.ACTIVE)), s.grants(peer))
        s.saveGrant(e2.copy(state = SyncGrantState.REVOKED))
        assertEquals(SyncGrantState.REVOKED, s.grant(peer)?.state)
        s.trust(SyncPeer(peer, uuid("inst"), "iPad", SyncPlatform.IPAD, 3000))
        s.forget(peer)
        assertNull(s.grant(peer))
        assertNull(s.peer(peer))
    }

    /** Security review round 2: re-pairing an installation under a new key replaces the old pin and its grants. */
    @Test
    fun trustingANewKeyForAKnownInstallationReplacesTheOldPin() {
        val s = store()
        val old = hash("old")
        val new = hash("new")
        val other = hash("other")
        val inst = uuid("inst")
        val root = SyncMessage.SubscribeRoot(uuid("root"), true)
        s.trust(SyncPeer(old, inst, "iPad", SyncPlatform.IPAD, 1000))
        s.trust(SyncPeer(other, uuid("inst2"), "Mac", SyncPlatform.MAC, 1000))
        s.saveGrant(SyncGrant(old, uuid("e"), listOf(root), emptyList(), SyncGrantState.ACTIVE, 1000))
        val replacement = SyncPeer(new, inst, "iPad", SyncPlatform.IPAD, 1000)
        assertEquals(listOf(old), s.replacedPins(replacement))
        s.trust(replacement)
        assertEquals(setOf(new, other), s.peers().map { it.pin }.toSet())
        assertTrue(s.grants(old).isEmpty())
        assertTrue(s.replacedPins(replacement).isEmpty())
    }

    @Test
    fun trashExpiryKeepsMarkers() {
        val s = store()
        val m = SyncTrashMarker(uuid("d"), uuid("r"), listOf(uuid("d")), 0, true)
        s.saveTrashMarker(m)
        val day = 86_400_000L
        assertEquals(emptyList<WireUuid>(), s.expireTrash(29 * day))
        assertEquals(listOf(m.doc), s.expireTrash(30 * day))
        assertEquals(listOf(false), s.trashMarkers().map { it.restorable })
    }

    @Test
    fun capacityEstimatorDeduplicatesAndBlocksTheTemporaryStorageCase() {
        val est = SyncDefaultCapacityEstimator(safetyReserveBytes = 0)
        val h1 = hash("1")
        val h2 = hash("2")
        val plans = listOf(
            SyncPlanCost(uuid("p1"), listOf(SyncMessage.ObjectEntry(h1, 30_000_000), SyncMessage.ObjectEntry(h2, 20_000_000)),
                SyncApplyCost(5_000_000, 0, 15_000_000)),
            SyncPlanCost(uuid("p2"), listOf(SyncMessage.ObjectEntry(h1, 30_000_000)), SyncApplyCost.ZERO),
        )
        val e = est.estimate(plans, { 0 }, 60_000_000)
        assertEquals(listOf(50_000_000L, 70_000_000L), listOf(e.downloadBytes, e.peakBytes))
        assertFalse(e.ready)
        val held = est.estimate(plans, { if (it == h2) 20_000_000 else 0 }, 60_000_000)
        assertEquals(30_000_000L, held.downloadBytes)
        assertTrue(held.ready)
        assertFalse(est.estimate(listOf(SyncPlanCost(uuid("p"), emptyList(), SyncApplyCost(null, 0, 0))), { 0 }, 1).measured)
    }
}
