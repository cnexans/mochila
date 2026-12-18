package dev.mochila.sync

import dev.mochila.sync.SyncSqlValue.Integer as I
import dev.mochila.sync.SyncSqlValue.Null as N
import dev.mochila.sync.SyncSqlValue.Text as T

/** Why the engine store refused a write. [detail] names tables and fields only. Swift twin: `SyncStoreError`. */
class SyncStoreException(val code: Code, val detail: String = "") : Exception(if (detail.isEmpty()) code.id else "${code.id}: $detail") {
    enum class Code(val id: String) {
        NOT_ENABLED("not_enabled"),
        REVISION_MISMATCH("revision_mismatch"),
        RECEIPT_MISMATCH("receipt_mismatch"),
        MAPPING_CONFLICT("mapping_conflict"),
        CORRUPT("corrupt"),
    }
}

/** One plan as the engine logged it (mochila_sync_plans). Swift twin: `SyncStoredPlan`. */
data class SyncStoredPlan(val plan: SyncMessage.Plan, val peer: Sha256Hex, val direction: SyncPlanDirection, val state: String)

/**
 * [SyncStore] over the host connection, with the `mochila_sync_*` tables of conformance/schema-sync.sql.
 * Swift twin: `SQLSyncStore`.
 */
class SqlSyncStore(override val sql: SyncSql) : SyncStore {
    companion object {
        const val SCHEMA_VERSION = 1
        val SCHEMA: String get() = SYNC_SCHEMA_SQL

        /** The statements of [SCHEMA], comment lines removed. */
        val schemaStatements: List<String>
            get() = SCHEMA.split("\n").filterNot { it.startsWith("--") }.joinToString("\n")
                .split(";").map { it.trim() }.filter { it.isNotEmpty() }

        fun stagedName(hash: Sha256Hex) = "${hash.value}.part"

        internal fun joinIds(ids: List<WireUuid>) = ids.joinToString(",") { it.value }
        internal fun splitIds(text: String): List<WireUuid> =
            if (text.isEmpty()) emptyList() else text.split(",").map { WireUuid.parse(it) ?: corrupt("id list") }

        private fun corrupt(what: String): Nothing = throw SyncStoreException(SyncStoreException.Code.CORRUPT, what)
    }

    private fun t(s: String) = T(s)
    private fun t(u: WireUuid) = T(u.value)
    private fun t(h: Sha256Hex) = T(h.value)
    private fun i(v: Long) = I(v)

    override fun enable() = enable(null)

    /** [enable] with a fixed installation UUID on first call (fixtures and transcripts). */
    fun enable(installation: WireUuid?) {
        sql.transaction {
            schemaStatements.forEach { sql.execute(it) }
            sql.execute("INSERT OR IGNORE INTO mochila_sync_meta (key, value) VALUES ('schema', ?)", listOf(t(SCHEMA_VERSION.toString())))
            sql.execute("INSERT OR IGNORE INTO mochila_sync_meta (key, value) VALUES ('installation', ?)", listOf(t(installation ?: WireUuid.random())))
        }
    }

    override fun isEnabled(): Boolean {
        val rows = sql.query("SELECT 1 AS present FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_meta'")
        return rows.isNotEmpty() && meta("installation") != null
    }

    override fun installation(): WireUuid {
        if (!isEnabled()) throw SyncStoreException(SyncStoreException.Code.NOT_ENABLED)
        val text = meta("installation") ?: throw SyncStoreException(SyncStoreException.Code.NOT_ENABLED)
        return WireUuid.parse(text) ?: corrupt("meta.installation")
    }

    override fun <T> transaction(body: () -> T): T = sql.transaction(body)

    private fun meta(key: String): String? =
        sql.query("SELECT value FROM mochila_sync_meta WHERE key = ?", listOf(t(key))).firstOrNull()?.text("value")

    private fun setMeta(key: String, value: String) {
        sql.execute(
            "INSERT INTO mochila_sync_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            listOf(t(key), t(value)),
        )
    }

    override fun consent() = meta("consent") == "1"
    override fun setConsent(granted: Boolean) = setMeta("consent", if (granted) "1" else "0")
    override fun paused() = meta("paused") == "1"
    override fun setPaused(paused: Boolean) = setMeta("paused", if (paused) "1" else "0")
    override fun generationCursor(): Long = meta("generation")?.toLongOrNull() ?: 0
    override fun setGenerationCursor(generation: Long) = setMeta("generation", generation.toString())

    // Peers

    private fun peerOf(row: SyncSqlRow): SyncPeer {
        val pin = row.text("pin")?.let(Sha256Hex::parse) ?: corrupt("mochila_sync_peers")
        val inst = row.text("installation")?.let(WireUuid::parse) ?: corrupt("mochila_sync_peers")
        val platform = SyncPlatform.entries.firstOrNull { it.wire == row.text("platform") } ?: corrupt("mochila_sync_peers")
        return SyncPeer(pin, inst, row.text("name") ?: corrupt("mochila_sync_peers"), platform,
            row.long("paired_at") ?: corrupt("mochila_sync_peers"), row.long("last_contact"))
    }

    override fun peer(pin: Sha256Hex): SyncPeer? =
        sql.query("SELECT * FROM mochila_sync_peers WHERE pin = ?", listOf(t(pin))).firstOrNull()?.let(::peerOf)

    override fun peers(): List<SyncPeer> = sql.query("SELECT * FROM mochila_sync_peers ORDER BY pin").map(::peerOf)

    /**
     * Trusts [peer]. A pairing of an installation already trusted under another key replaces that key in the same
     * transaction: the old pin and its grants, pending transfers and acknowledgements are forgotten, so a changed key
     * never leaves the old one trusted beside it (hosts report it with [replacedPins] before they call this).
     */
    override fun trust(peer: SyncPeer) {
        sql.transaction {
            for (old in replacedPins(peer)) deletePeer(old)
            sql.execute(
                "INSERT OR REPLACE INTO mochila_sync_peers (pin, installation, name, platform, paired_at, last_contact) VALUES (?, ?, ?, ?, ?, ?)",
                listOf(t(peer.pin), t(peer.installation), t(peer.name), t(peer.platform.wire), i(peer.pairedAtMillis),
                    peer.lastContactMillis?.let(::i) ?: N),
            )
        }
    }

    /** Pins trusted for the same installation as [peer] under another key: what [trust] would replace. */
    fun replacedPins(peer: SyncPeer): List<Sha256Hex> =
        peers().filter { it.installation == peer.installation && it.pin != peer.pin }.map { it.pin }

    override fun forget(pin: Sha256Hex) {
        sql.transaction { deletePeer(pin) }
    }

    private fun deletePeer(pin: Sha256Hex) {
        val p = listOf(t(pin))
        sql.execute("DELETE FROM mochila_sync_peers WHERE pin = ?", p)
        sql.execute("DELETE FROM mochila_sync_grants WHERE peer = ?", p)
        sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ?", p)
        sql.execute("DELETE FROM mochila_sync_pending WHERE peer = ?", p)
        sql.execute("DELETE FROM mochila_sync_acks WHERE peer = ?", p)
        sql.execute("DELETE FROM mochila_sync_scope_exits WHERE peer = ?", p)
        // Non-final receipts are decided again when the plan returns under the new pin (Swift twin).
        sql.execute("DELETE FROM mochila_sync_receipts WHERE peer = ? AND outcome IN ('conflict', 'rejected')", p)
    }

    override fun recordContact(pin: Sha256Hex, atMillis: Long) {
        sql.execute("UPDATE mochila_sync_peers SET last_contact = ? WHERE pin = ?", listOf(i(atMillis), t(pin)))
    }

    // Grants

    override fun grants(peer: Sha256Hex): List<SyncGrant> =
        sql.query("SELECT epoch, state, updated_at FROM mochila_sync_grants WHERE peer = ? ORDER BY seq", listOf(t(peer))).map { row ->
            val epoch = row.text("epoch")?.let(WireUuid::parse) ?: corrupt("mochila_sync_grants")
            val state = SyncGrantState.entries.firstOrNull { it.wire == row.text("state") } ?: corrupt("mochila_sync_grants")
            SyncGrant(peer, epoch, roots(peer, epoch, "outgoing"), roots(peer, epoch, "incoming"), state,
                row.long("updated_at") ?: corrupt("mochila_sync_grants"))
        }

    private fun roots(peer: Sha256Hex, epoch: WireUuid, direction: String) =
        sql.query(
            "SELECT root, recursive FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ? AND direction = ? ORDER BY position",
            listOf(t(peer), t(epoch), t(direction)),
        ).map {
            SyncMessage.SubscribeRoot(it.text("root")?.let(WireUuid::parse) ?: corrupt("mochila_sync_grant_roots"),
                (it.long("recursive") ?: corrupt("mochila_sync_grant_roots")) != 0L)
        }

    override fun grant(peer: Sha256Hex): SyncGrant? = grants(peer).lastOrNull()

    override fun saveGrant(grant: SyncGrant) {
        sql.transaction {
            val peer = t(grant.peer)
            val epoch = t(grant.epoch)
            if (grant.state == SyncGrantState.ACTIVE) {
                sql.query(
                    "SELECT epoch FROM mochila_sync_grants WHERE peer = ? AND epoch <> ? AND state IN ('active', 'revoked')",
                    listOf(peer, epoch),
                ).forEach { row ->
                    val old = t(row.text("epoch") ?: "")
                    sql.execute("DELETE FROM mochila_sync_grants WHERE peer = ? AND epoch = ?", listOf(peer, old))
                    sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ?", listOf(peer, old))
                }
            }
            val seq = sql.query("SELECT COALESCE(MAX(seq), 0) + 1 AS next FROM mochila_sync_grants WHERE peer = ?", listOf(peer))
                .firstOrNull()?.long("next") ?: 1
            sql.execute(
                "INSERT OR REPLACE INTO mochila_sync_grants (peer, epoch, state, updated_at, seq) VALUES (?, ?, ?, ?, ?)",
                listOf(peer, epoch, t(grant.state.wire), i(grant.updatedAtMillis), i(seq)),
            )
            sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ?", listOf(peer, epoch))
            for ((direction, list) in listOf("outgoing" to grant.outgoing, "incoming" to grant.incoming)) {
                list.forEachIndexed { index, root ->
                    sql.execute(
                        "INSERT INTO mochila_sync_grant_roots (peer, epoch, direction, position, root, recursive) VALUES (?, ?, ?, ?, ?, ?)",
                        listOf(peer, epoch, t(direction), i(index.toLong()), t(root.id), i(if (root.recursive) 1 else 0)),
                    )
                }
            }
        }
    }

    /** Removes one epoch (a cancelled or superseded proposal). */
    fun deleteGrant(peer: Sha256Hex, epoch: WireUuid) {
        sql.transaction {
            sql.execute("DELETE FROM mochila_sync_grants WHERE peer = ? AND epoch = ?", listOf(t(peer), t(epoch)))
            sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ?", listOf(t(peer), t(epoch)))
        }
    }

    // Revisions

    private fun recordOf(row: SyncSqlRow) = SyncRevisionRecord(
        row.text("rev")?.let(WireUuid::parse) ?: corrupt("mochila_sync_revisions"),
        splitIds(row.text("parents") ?: corrupt("mochila_sync_revisions")),
        row.text("digest")?.let(Sha256Hex::parse) ?: corrupt("mochila_sync_revisions"),
    )

    private fun insertRecord(doc: WireUuid, record: SyncRevisionRecord, kind: SyncHeadKind?, author: WireUuid?) {
        val existing = sql.query(
            "SELECT rev, parents, digest, kind, author FROM mochila_sync_revisions WHERE doc = ? AND rev = ?",
            listOf(t(doc), t(record.rev)),
        ).firstOrNull()
        if (existing != null) {
            if (recordOf(existing) != record) {
                throw SyncStoreException(SyncStoreException.Code.REVISION_MISMATCH, "mochila_sync_revisions")
            }
            if (kind != null && author != null && existing.text("kind") == null) {
                sql.execute("UPDATE mochila_sync_revisions SET kind = ?, author = ? WHERE doc = ? AND rev = ?",
                    listOf(t(kind.wire), t(author), t(doc), t(record.rev)))
            }
            return
        }
        sql.execute(
            "INSERT INTO mochila_sync_revisions (doc, rev, parents, digest, kind, author) VALUES (?, ?, ?, ?, ?, ?)",
            listOf(t(doc), t(record.rev), t(joinIds(record.parents)), t(record.digest), kind?.let { t(it.wire) } ?: N,
                author?.let { t(it) } ?: N),
        )
    }

    override fun saveRevision(revision: SyncStoredRevision) {
        sql.transaction { insertRecord(revision.doc, revision.record, revision.kind, revision.author) }
    }

    override fun saveHistory(doc: WireUuid, records: List<SyncRevisionRecord>) {
        sql.transaction { records.forEach { insertRecord(doc, it, null, null) } }
    }

    override fun revision(doc: WireUuid, rev: WireUuid): SyncStoredRevision? {
        val row = sql.query("SELECT * FROM mochila_sync_revisions WHERE doc = ? AND rev = ?", listOf(t(doc), t(rev))).firstOrNull()
            ?: return null
        val kind = SyncHeadKind.entries.firstOrNull { it.wire == row.text("kind") } ?: return null
        val author = row.text("author")?.let(WireUuid::parse) ?: return null
        val r = recordOf(row)
        return SyncStoredRevision(doc, r.rev, r.parents, r.digest, kind, author)
    }

    override fun ancestry(doc: WireUuid, from: WireUuid, budget: Int): List<SyncRevisionRecord> {
        val out = ArrayList<SyncRevisionRecord>()
        val seen = hashSetOf(from)
        val queue = arrayListOf(from)
        var i = 0
        while (i < queue.size && out.size < budget) {
            val next = queue[i++]
            val row = sql.query("SELECT rev, parents, digest FROM mochila_sync_revisions WHERE doc = ? AND rev = ?",
                listOf(t(doc), t(next))).firstOrNull() ?: continue
            val r = recordOf(row)
            out += r
            r.parents.forEach { if (seen.add(it)) queue += it }
        }
        return out
    }

    override fun heads(doc: WireUuid): List<SyncStoredRevision> =
        sql.query("SELECT rev FROM mochila_sync_heads WHERE doc = ?", listOf(t(doc)))
            .mapNotNull { it.text("rev")?.let(WireUuid::parse) }.mapNotNull { revision(doc, it) }

    /** Every document with a head, sorted. */
    fun headDocuments(): List<WireUuid> =
        sql.query("SELECT doc FROM mochila_sync_heads ORDER BY doc").mapNotNull { it.text("doc")?.let(WireUuid::parse) }

    override fun setHead(doc: WireUuid, rev: WireUuid) {
        sql.execute("INSERT INTO mochila_sync_heads (doc, rev) VALUES (?, ?) ON CONFLICT (doc) DO UPDATE SET rev = excluded.rev",
            listOf(t(doc), t(rev)))
    }

    override fun acknowledgedHead(peer: Sha256Hex, doc: WireUuid): WireUuid? =
        sql.query("SELECT rev FROM mochila_sync_acks WHERE peer = ? AND doc = ?", listOf(t(peer), t(doc)))
            .firstOrNull()?.text("rev")?.let(WireUuid::parse)

    override fun setAcknowledgedHead(peer: Sha256Hex, doc: WireUuid, rev: WireUuid) {
        sql.execute("INSERT INTO mochila_sync_acks (peer, doc, rev) VALUES (?, ?, ?) ON CONFLICT (peer, doc) DO UPDATE SET rev = excluded.rev",
            listOf(t(peer), t(doc), t(rev)))
    }

    override fun manifest(digest: Sha256Hex): ByteArray? =
        sql.query("SELECT bytes FROM mochila_sync_manifests WHERE digest = ?", listOf(t(digest))).firstOrNull()?.blob("bytes")

    override fun saveManifest(bytes: ByteArray, digest: Sha256Hex) {
        sql.execute("INSERT OR IGNORE INTO mochila_sync_manifests (digest, bytes) VALUES (?, ?)", listOf(t(digest), SyncSqlValue.Blob(bytes)))
    }

    // Plans

    fun savePlan(stored: SyncStoredPlan) {
        val p = stored.plan
        sql.execute(
            "INSERT OR REPLACE INTO mochila_sync_plans (id, peer, direction, doc, base, head, epoch, manifest_hash, bytes, required_types, mode, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            listOf(t(p.id), t(stored.peer), t(stored.direction.wire), t(p.doc), p.base?.let { t(it) } ?: N, t(p.head),
                t(p.epoch), t(p.manifestHash), i(p.bytes), t(p.requiredTypes.joinToString(",")), t(p.mode.wire), t(stored.state)),
        )
    }

    fun plan(id: WireUuid): SyncStoredPlan? {
        val row = sql.query("SELECT * FROM mochila_sync_plans WHERE id = ?", listOf(t(id))).firstOrNull() ?: return null
        fun c(): Nothing = corrupt("mochila_sync_plans")
        val types = row.text("required_types") ?: c()
        val plan = SyncMessage.Plan(
            id, row.text("doc")?.let(WireUuid::parse) ?: c(), row.text("base")?.let(WireUuid::parse),
            row.text("head")?.let(WireUuid::parse) ?: c(), row.text("epoch")?.let(WireUuid::parse) ?: c(),
            row.text("manifest_hash")?.let(Sha256Hex::parse) ?: c(), row.long("bytes") ?: c(),
            if (types.isEmpty()) emptyList() else types.split(","),
            SyncPlanMode.entries.firstOrNull { it.wire == row.text("mode") } ?: c(),
        )
        return SyncStoredPlan(plan, row.text("peer")?.let(Sha256Hex::parse) ?: c(),
            SyncPlanDirection.entries.firstOrNull { it.wire == row.text("direction") } ?: c(), row.text("state") ?: c())
    }

    // Receipts

    override fun receipt(plan: WireUuid): SyncStoredReceipt? {
        val row = sql.query("SELECT * FROM mochila_sync_receipts WHERE plan = ?", listOf(t(plan))).firstOrNull() ?: return null
        fun c(): Nothing = corrupt("mochila_sync_receipts")
        val detail = row.text("detail") ?: c()
        val outcome = when (row.text("outcome")) {
            "committed" -> SyncReceiptOutcome.Committed
            "stored" -> SyncReceiptOutcome.Stored
            "conflict" -> SyncReceiptOutcome.Conflict(splitIds(detail))
            "rejected" -> SyncReceiptOutcome.Rejected(SyncErrorCode.entries.firstOrNull { it.wire == detail } ?: c())
            else -> c()
        }
        return SyncStoredReceipt(plan, row.text("peer")?.let(Sha256Hex::parse) ?: c(), row.text("doc")?.let(WireUuid::parse) ?: c(),
            row.text("head")?.let(WireUuid::parse) ?: c(), row.text("manifest_hash")?.let(Sha256Hex::parse) ?: c(), outcome,
            row.long("at") ?: c())
    }

    override fun saveReceipt(receipt: SyncStoredReceipt) {
        sql.transaction {
            val old = receipt(receipt.plan)
            if (old != null) {
                if (old.peer != receipt.peer || old.doc != receipt.doc || old.head != receipt.head || old.manifestHash != receipt.manifestHash) {
                    throw SyncStoreException(SyncStoreException.Code.RECEIPT_MISMATCH, "mochila_sync_receipts")
                }
                // Committed and stored are final; a conflict or a rejection is replaced by the next decision.
                if (old.outcome == SyncReceiptOutcome.Committed || old.outcome == SyncReceiptOutcome.Stored) return@transaction
            }
            val (kind, detail) = when (val o = receipt.outcome) {
                SyncReceiptOutcome.Committed -> "committed" to ""
                SyncReceiptOutcome.Stored -> "stored" to ""
                is SyncReceiptOutcome.Conflict -> "conflict" to joinIds(o.heads)
                is SyncReceiptOutcome.Rejected -> "rejected" to o.code.wire
            }
            sql.execute(
                "INSERT OR REPLACE INTO mochila_sync_receipts (plan, peer, doc, head, manifest_hash, outcome, detail, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                listOf(t(receipt.plan), t(receipt.peer), t(receipt.doc), t(receipt.head), t(receipt.manifestHash), t(kind), t(detail),
                    i(receipt.atMillis)),
            )
        }
    }

    // Mappings

    override fun logicalId(kind: String, local: String): WireUuid? =
        sql.query("SELECT logical FROM mochila_sync_mappings WHERE namespace = ? AND local_id = ?", listOf(t(kind), t(local)))
            .firstOrNull()?.text("logical")?.let(WireUuid::parse)

    override fun localId(kind: String, logical: WireUuid): String? =
        sql.query("SELECT local_id FROM mochila_sync_mappings WHERE namespace = ? AND logical = ?", listOf(t(kind), t(logical)))
            .firstOrNull()?.text("local_id")

    override fun map(kind: String, local: String, logical: WireUuid) {
        val byLocal = logicalId(kind, local)
        val byLogical = localId(kind, logical)
        if (byLocal == logical && byLogical == local) return
        if (byLocal != null || byLogical != null) {
            throw SyncStoreException(SyncStoreException.Code.MAPPING_CONFLICT, "mochila_sync_mappings")
        }
        sql.execute("INSERT INTO mochila_sync_mappings (namespace, local_id, logical) VALUES (?, ?, ?)", listOf(t(kind), t(local), t(logical)))
    }

    // Pending transfers

    private fun pendingOf(row: SyncSqlRow): SyncPendingTransfer {
        fun c(): Nothing = corrupt("mochila_sync_pending")
        return SyncPendingTransfer(row.text("plan")?.let(WireUuid::parse) ?: c(), row.text("peer")?.let(Sha256Hex::parse) ?: c(),
            row.text("hash")?.let(Sha256Hex::parse) ?: c(), row.long("bytes") ?: c(), row.long("received") ?: c())
    }

    override fun pendingTransfers(peer: Sha256Hex): List<SyncPendingTransfer> =
        sql.query("SELECT * FROM mochila_sync_pending WHERE peer = ? ORDER BY plan, hash", listOf(t(peer))).map(::pendingOf)

    fun allPendingTransfers(): List<SyncPendingTransfer> =
        sql.query("SELECT * FROM mochila_sync_pending ORDER BY plan, hash").map(::pendingOf)

    override fun savePendingTransfer(transfer: SyncPendingTransfer) {
        sql.execute(
            "INSERT OR REPLACE INTO mochila_sync_pending (plan, hash, peer, bytes, received, path) VALUES (?, ?, ?, ?, ?, ?)",
            listOf(t(transfer.plan), t(transfer.hash), t(transfer.peer), i(transfer.bytes), i(transfer.received), t(stagedName(transfer.hash))),
        )
    }

    override fun removePendingTransfer(plan: WireUuid, hash: Sha256Hex) {
        sql.execute("DELETE FROM mochila_sync_pending WHERE plan = ? AND hash = ?", listOf(t(plan), t(hash)))
    }

    override fun pendingTransfers(peer: Sha256Hex, hash: Sha256Hex): List<SyncPendingTransfer> =
        sql.query("SELECT * FROM mochila_sync_pending WHERE peer = ? AND hash = ? ORDER BY plan", listOf(t(peer), t(hash))).map(::pendingOf)

    override fun removePendingTransfers(peer: Sha256Hex, plan: WireUuid?, hashes: Set<Sha256Hex>) {
        if (plan != null) sql.execute("DELETE FROM mochila_sync_pending WHERE peer = ? AND plan = ?", listOf(t(peer), t(plan)))
        for (hash in hashes) sql.execute("DELETE FROM mochila_sync_pending WHERE peer = ? AND hash = ?", listOf(t(peer), t(hash)))
    }

    // Reviews

    private fun reviewOf(row: SyncSqlRow): SyncReviewRecord {
        fun c(): Nothing = corrupt("mochila_sync_reviews")
        return SyncReviewRecord(row.text("id")?.let(WireUuid::parse) ?: c(), row.text("doc")?.let(WireUuid::parse) ?: c(),
            row.text("local_head")?.let(WireUuid::parse) ?: c(), row.text("remote_head")?.let(WireUuid::parse) ?: c(),
            row.text("peer")?.let(Sha256Hex::parse) ?: c(),
            SyncReviewRecord.State.entries.firstOrNull { it.wire == row.text("state") } ?: c(), row.long("opened_at") ?: c())
    }

    override fun reviews(): List<SyncReviewRecord> = sql.query("SELECT * FROM mochila_sync_reviews ORDER BY opened_at, id").map(::reviewOf)

    override fun review(id: WireUuid): SyncReviewRecord? =
        sql.query("SELECT * FROM mochila_sync_reviews WHERE id = ?", listOf(t(id))).firstOrNull()?.let(::reviewOf)

    override fun saveReview(review: SyncReviewRecord) {
        sql.execute(
            "INSERT OR REPLACE INTO mochila_sync_reviews (id, doc, local_head, remote_head, peer, state, opened_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
            listOf(t(review.id), t(review.doc), t(review.localHead), t(review.remoteHead), t(review.peer), t(review.state.wire),
                i(review.openedAtMillis)),
        )
    }

    // Trash

    private fun markerOf(row: SyncSqlRow): SyncTrashMarker {
        fun c(): Nothing = corrupt("mochila_sync_trash")
        return SyncTrashMarker(row.text("doc")?.let(WireUuid::parse) ?: c(), row.text("deletion")?.let(WireUuid::parse) ?: c(),
            splitIds(row.text("affected") ?: c()), row.long("received_at") ?: c(), (row.long("restorable") ?: c()) != 0L)
    }

    override fun trashMarkers(): List<SyncTrashMarker> = sql.query("SELECT * FROM mochila_sync_trash ORDER BY received_at, doc").map(::markerOf)

    override fun saveTrashMarker(marker: SyncTrashMarker) {
        sql.execute(
            "INSERT OR REPLACE INTO mochila_sync_trash (doc, deletion, affected, received_at, restorable) VALUES (?, ?, ?, ?, ?)",
            listOf(t(marker.doc), t(marker.deletion), t(joinIds(marker.affected)), i(marker.receivedAtMillis), i(if (marker.restorable) 1 else 0)),
        )
    }

    override fun expireTrash(nowMillis: Long): List<WireUuid> = sql.transaction {
        val cutoff = nowMillis - SyncTrashMarker.RETENTION_MILLIS
        val docs = sql.query("SELECT doc FROM mochila_sync_trash WHERE restorable = 1 AND received_at <= ? ORDER BY doc", listOf(i(cutoff)))
            .mapNotNull { it.text("doc")?.let(WireUuid::parse) }
        sql.execute("UPDATE mochila_sync_trash SET restorable = 0 WHERE restorable = 1 AND received_at <= ?", listOf(i(cutoff)))
        docs
    }

    // Scope exits and move groups

    fun saveScopeExit(peer: Sha256Hex, doc: WireUuid, rev: WireUuid, atMillis: Long) {
        sql.execute("INSERT OR REPLACE INTO mochila_sync_scope_exits (peer, doc, rev, at) VALUES (?, ?, ?, ?)",
            listOf(t(peer), t(doc), t(rev), i(atMillis)))
    }

    fun scopeExit(peer: Sha256Hex, doc: WireUuid): WireUuid? =
        sql.query("SELECT rev FROM mochila_sync_scope_exits WHERE peer = ? AND doc = ?", listOf(t(peer), t(doc)))
            .firstOrNull()?.text("rev")?.let(WireUuid::parse)

    fun saveMoveMember(group: WireUuid, doc: WireUuid, rev: WireUuid, source: String) {
        sql.execute("INSERT OR REPLACE INTO mochila_sync_move_groups (grp, doc, rev, source) VALUES (?, ?, ?, ?)",
            listOf(t(group), t(doc), t(rev), t(source)))
    }

    fun moveGroup(group: WireUuid): List<Pair<WireUuid, WireUuid>> =
        sql.query("SELECT doc, rev FROM mochila_sync_move_groups WHERE grp = ? ORDER BY doc", listOf(t(group))).mapNotNull { row ->
            val d = row.text("doc")?.let(WireUuid::parse)
            val r = row.text("rev")?.let(WireUuid::parse)
            if (d != null && r != null) d to r else null
        }
}
