package dev.mochila.sync

/**
 * Pins of paired peers for one app. The TLS layer asks it whether a presented key may open a session; only pairing
 * adds pins. A changed key is never accepted silently. Swift twin: `SyncTrustStore`.
 */
interface SyncTrustStore {
    fun peer(pin: Sha256Hex): SyncPeer?
    fun peers(): List<SyncPeer>

    /** Adds or replaces the peer with this pin (pairing only). */
    fun trust(peer: SyncPeer)

    /** Drops the pin and every grant, pending transfer and cursor for it. Received content and reviews stay. */
    fun forget(pin: Sha256Hex)
}

/**
 * Persistence of the engine's `mochila_sync_*` tables (owner: track T1, CONTRACTS.md). Runs on the host's connection
 * through [SyncSql]; callers group calls with [transaction] so the adapter's rows, mappings, history and receipt commit
 * in one SQLite transaction. Tables are created idempotently by [enable], never by an app migration.
 * Swift twin: `SyncStore` in Contracts/SyncStore.swift.
 */
interface SyncStore : SyncTrustStore {
    val sql: SyncSql

    fun enable()
    fun isEnabled(): Boolean
    fun installation(): WireUuid
    fun <T> transaction(body: () -> T): T

    // Consent (per app, default off)
    fun consent(): Boolean
    fun setConsent(granted: Boolean)
    fun paused(): Boolean
    fun setPaused(paused: Boolean)

    // Peers
    fun recordContact(pin: Sha256Hex, atMillis: Long)

    // Grants and epochs
    fun grant(peer: Sha256Hex): SyncGrant?
    fun saveGrant(grant: SyncGrant)

    // Revisions and heads
    /** Idempotent for the same (doc, rev, digest); a different digest for a known (doc, rev) throws. */
    fun saveRevision(revision: SyncStoredRevision)
    fun revision(doc: WireUuid, rev: WireUuid): SyncStoredRevision?
    fun ancestry(doc: WireUuid, from: WireUuid, budget: Int): List<SyncRevisionRecord>
    fun heads(doc: WireUuid): List<SyncStoredRevision>
    fun setHead(doc: WireUuid, rev: WireUuid)

    /** The head the peer last acknowledged with COMMITTED. STORED never advances it. */
    fun acknowledgedHead(peer: Sha256Hex, doc: WireUuid): WireUuid?
    fun setAcknowledgedHead(peer: Sha256Hex, doc: WireUuid, rev: WireUuid)
    fun manifest(digest: Sha256Hex): ByteArray?
    fun saveManifest(bytes: ByteArray, digest: Sha256Hex)

    // Receipts
    fun receipt(plan: WireUuid): SyncStoredReceipt?
    fun saveReceipt(receipt: SyncStoredReceipt)

    // Logical ID mappings; kind is an adapter namespace such as "notebook" or "card"
    fun logicalId(kind: String, local: String): WireUuid?
    fun localId(kind: String, logical: WireUuid): String?
    fun map(kind: String, local: String, logical: WireUuid)

    // Pending transfers
    fun pendingTransfers(peer: Sha256Hex): List<SyncPendingTransfer>
    fun savePendingTransfer(transfer: SyncPendingTransfer)
    fun removePendingTransfer(plan: WireUuid, hash: Sha256Hex)
    /** The peer's pending rows for one object, ordered by plan (one indexed lookup, not a scan of every row). */
    fun pendingTransfers(peer: Sha256Hex, hash: Sha256Hex): List<SyncPendingTransfer> = pendingTransfers(peer).filter { it.hash == hash }
    /** Removes the peer's rows of [plan] (when given) and every row of theirs for one of [hashes]. */
    fun removePendingTransfers(peer: Sha256Hex, plan: WireUuid?, hashes: Set<Sha256Hex>) {
        pendingTransfers(peer).filter { it.plan == plan || it.hash in hashes }.forEach { removePendingTransfer(it.plan, it.hash) }
    }

    // Reviews
    fun reviews(): List<SyncReviewRecord>
    fun review(id: WireUuid): SyncReviewRecord?
    fun saveReview(review: SyncReviewRecord)

    // Trash markers
    fun trashMarkers(): List<SyncTrashMarker>
    fun saveTrashMarker(marker: SyncTrashMarker)

    /** Marks payloads older than the retention as not restorable and returns the affected documents. */
    fun expireTrash(nowMillis: Long): List<WireUuid>

    // Engine bookkeeping (added by the engine track; defaulted so other implementations still compile)

    /** Every grant row for the peer, oldest first: at most one active agreement plus pending or revoked epochs. */
    fun grants(peer: Sha256Hex): List<SyncGrant> = listOfNotNull(grant(peer))

    /** The adapter generation up to which local changes were captured as revisions. */
    fun generationCursor(): Long = throw SyncNotImplemented("generationCursor")
    fun setGenerationCursor(generation: Long): Unit = throw SyncNotImplemented("setGenerationCursor")

    /** Records ancestry learned from HISTORY (no kind or author); [ancestry] walks these too. */
    fun saveHistory(doc: WireUuid, records: List<SyncRevisionRecord>): Unit = throw SyncNotImplemented("saveHistory")
}
