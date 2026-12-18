package dev.mochila.sync

import java.io.File

/**
 * In-memory [SyncStore] for the reconciliation tests (twin of ReconcileFakes.swift). `transaction` rolls the whole
 * state back on a throw; `restarted()` models a process restart over the same durable state.
 */
class MemorySyncStore(private val installationId: WireUuid) : SyncStore {
    data class State(
        val consent: Boolean = false,
        val paused: Boolean = false,
        val peers: Map<Sha256Hex, SyncPeer> = emptyMap(),
        val grants: Map<Sha256Hex, SyncGrant> = emptyMap(),
        val revisions: Map<String, SyncStoredRevision> = emptyMap(),
        val heads: Map<WireUuid, WireUuid> = emptyMap(),
        val acknowledged: Map<String, WireUuid> = emptyMap(),
        val manifests: Map<Sha256Hex, ByteArray> = emptyMap(),
        val receipts: Map<WireUuid, SyncStoredReceipt> = emptyMap(),
        val mappings: Map<String, WireUuid> = emptyMap(),
        val pending: List<SyncPendingTransfer> = emptyList(),
        val reviews: Map<WireUuid, SyncReviewRecord> = emptyMap(),
        val markers: Map<String, SyncTrashMarker> = emptyMap(),
    )

    var state = State()

    fun restarted() = MemorySyncStore(installationId).also { it.state = state }

    override val sql: SyncSql get() = error("not used by the reconciliation tests")
    override fun enable() = Unit
    override fun isEnabled() = true
    override fun installation() = installationId

    override fun <T> transaction(body: () -> T): T {
        val saved = state
        try {
            return body()
        } catch (e: Throwable) {
            state = saved
            throw e
        }
    }

    override fun consent() = state.consent
    override fun setConsent(granted: Boolean) { state = state.copy(consent = granted) }
    override fun paused() = state.paused
    override fun setPaused(paused: Boolean) { state = state.copy(paused = paused) }

    override fun peer(pin: Sha256Hex) = state.peers[pin]
    override fun peers() = state.peers.values.toList()
    override fun trust(peer: SyncPeer) { state = state.copy(peers = state.peers + (peer.pin to peer)) }
    override fun forget(pin: Sha256Hex) { state = state.copy(peers = state.peers - pin, grants = state.grants - pin) }
    override fun recordContact(pin: Sha256Hex, atMillis: Long) = Unit

    override fun grant(peer: Sha256Hex) = state.grants[peer]
    override fun saveGrant(grant: SyncGrant) { state = state.copy(grants = state.grants + (grant.peer to grant)) }

    private fun key(doc: WireUuid, rev: WireUuid) = "$doc/$rev"

    override fun saveRevision(revision: SyncStoredRevision) {
        val known = state.revisions[key(revision.doc, revision.rev)]
        if (known != null) {
            check(known.digest == revision.digest) { "digest mismatch" }
            return
        }
        state = state.copy(revisions = state.revisions + (key(revision.doc, revision.rev) to revision))
    }

    override fun revision(doc: WireUuid, rev: WireUuid) = state.revisions[key(doc, rev)]

    override fun ancestry(doc: WireUuid, from: WireUuid, budget: Int): List<SyncRevisionRecord> {
        val out = ArrayList<SyncRevisionRecord>()
        val queue = ArrayDeque(listOf(from))
        val seen = HashSet<WireUuid>()
        while (queue.isNotEmpty() && out.size < budget) {
            val next = queue.removeLast()
            if (!seen.add(next)) continue
            val r = state.revisions[key(doc, next)] ?: continue
            out += r.record
            queue.addAll(r.parents)
        }
        return out
    }

    override fun heads(doc: WireUuid): List<SyncStoredRevision> =
        listOfNotNull(state.heads[doc]?.let { state.revisions[key(doc, it)] })

    override fun setHead(doc: WireUuid, rev: WireUuid) { state = state.copy(heads = state.heads + (doc to rev)) }
    override fun acknowledgedHead(peer: Sha256Hex, doc: WireUuid) = state.acknowledged["$peer/$doc"]
    override fun setAcknowledgedHead(peer: Sha256Hex, doc: WireUuid, rev: WireUuid) {
        state = state.copy(acknowledged = state.acknowledged + ("$peer/$doc" to rev))
    }
    override fun manifest(digest: Sha256Hex) = state.manifests[digest]
    override fun saveManifest(bytes: ByteArray, digest: Sha256Hex) {
        state = state.copy(manifests = state.manifests + (digest to bytes.copyOf()))
    }

    override fun receipt(plan: WireUuid) = state.receipts[plan]
    override fun saveReceipt(receipt: SyncStoredReceipt) {
        state = state.copy(receipts = state.receipts + (receipt.plan to receipt))
    }

    override fun logicalId(kind: String, local: String) = state.mappings["$kind/$local"]
    override fun localId(kind: String, logical: WireUuid) =
        state.mappings.entries.firstOrNull { it.key.startsWith("$kind/") && it.value == logical }?.key?.substring(kind.length + 1)
    override fun map(kind: String, local: String, logical: WireUuid) {
        state = state.copy(mappings = state.mappings + ("$kind/$local" to logical))
    }

    override fun pendingTransfers(peer: Sha256Hex) = state.pending.filter { it.peer == peer }
    override fun savePendingTransfer(transfer: SyncPendingTransfer) { state = state.copy(pending = state.pending + transfer) }
    override fun removePendingTransfer(plan: WireUuid, hash: Sha256Hex) {
        state = state.copy(pending = state.pending.filterNot { it.plan == plan && it.hash == hash })
    }

    override fun reviews() = state.reviews.values.toList()
    override fun review(id: WireUuid) = state.reviews[id]
    override fun saveReview(review: SyncReviewRecord) { state = state.copy(reviews = state.reviews + (review.id to review)) }

    override fun trashMarkers() = state.markers.values.toList()
    override fun saveTrashMarker(marker: SyncTrashMarker) {
        state = state.copy(markers = state.markers + ("${marker.doc}/${marker.deletion}" to marker))
    }
    override fun expireTrash(nowMillis: Long): List<WireUuid> {
        val expired = state.markers.filterValues { it.restorable && nowMillis >= it.expiresAtMillis }
        state = state.copy(markers = state.markers + expired.mapValues { it.value.copy(restorable = false) })
        return expired.values.map { it.doc }.sorted()
    }
}

class MemoryStaging(private val objects: Map<Sha256Hex, ByteArray>) : SyncStaging {
    override fun contains(hash: Sha256Hex) = hash in objects
    override fun data(hash: Sha256Hex) = objects[hash]?.copyOf() ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "staging")
    override fun file(hash: Sha256Hex): File = throw SyncNotImplemented("files")
}

/** A one-record-per-document adapter: each document is a text note. Counts the writes the ledgers trigger. */
class NoteAdapter : SyncAdapter {
    override val app = "libreta"
    override val adapterVersion = 1L
    override val supportedTypes = listOf("libreta.note.v1")

    val notes = HashMap<WireUuid, String>()
    val trash = HashMap<WireUuid, String>()
    val purged = HashSet<WireUuid>()
    val reviewInputs = HashMap<WireUuid, String>()
    var resolveCalls = 0
    var storeCalls = 0
    var failNextStore = false
    val library = WireUuid("00000000-0000-4000-8000-000000000000")
    val children = HashMap<WireUuid, List<WireUuid>>()

    override fun roots(): List<SyncRoot> = emptyList()
    override fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> {
        val out = HashSet<WireUuid>()
        for (root in roots) {
            if (root.id == library) {
                out += notes.keys
            } else {
                out += root.id
                if (root.recursive) out += children[root.id].orEmpty()
            }
        }
        return out.sorted()
    }
    override fun title(doc: WireUuid) = notes[doc] ?: trash[doc]
    override fun generation() = 0L
    override fun changes(since: Long) = SyncChangeFeed(0, emptyList())

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val text = notes[doc]
        val records = HashMap<Sha256Hex, ByteArray>()
        val manifest = if (text != null) {
            val data = text.toByteArray(Charsets.UTF_8)
            val hash = Sha256Hex.digest(data)
            records[hash] = data
            val id = recordId(doc)
            SyncManifest(
                app = app, doc = doc, rev = rev, author = author, parents = parents, kind = SyncHeadKind.UPDATE, root = id,
                records = listOf(SyncRecordDescriptor(id, "libreta.note.v1", hash, data.size.toLong(), emptyList(), emptyList())),
                affected = emptyList(), group = null,
            )
        } else {
            SyncManifest(
                app = app, doc = doc, rev = rev, author = author, parents = parents, kind = SyncHeadKind.DELETE, root = null,
                records = emptyList(), affected = listOf(doc), group = null,
            )
        }
        return SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), records)
    }

    /** A staged copy of an exported revision, as the session hands it over after the object flow. */
    fun staged(exported: SyncExportedRevision, peer: Sha256Hex): SyncStagedRevision =
        SyncStagedRevision(exported.manifest, exported.digest, peer, MemoryStaging(exported.records + (exported.digest to exported.manifestBytes)))

    override fun readObject(hash: Sha256Hex, offset: Long, length: Int) = ByteArray(0)
    override fun holds(hash: Sha256Hex) = false
    override fun estimateApply(manifest: SyncManifest) = SyncApplyCost.ZERO
    override fun validate(revision: SyncStagedRevision) = Unit
    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?) = SyncApplyOutcome.APPLIED

    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) {
        if (failNextStore) {
            failNextStore = false
            throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "interrupted")
        }
        storeCalls++
        val hash = revision.manifest.records.first().hash
        reviewInputs[review.id] = String(revision.staging.data(hash), Charsets.UTF_8)
    }

    override fun reviewPreview(review: SyncReviewRecord) =
        SyncReviewPreview(notes[review.doc].orEmpty(), notes[review.doc].orEmpty(), reviewInputs[review.id].orEmpty())

    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) {
        resolveCalls++
        val remote = reviewInputs[review.id].orEmpty()
        when (choice) {
            SyncReviewChoice.KEEP_LOCAL -> Unit
            SyncReviewChoice.KEEP_REMOTE -> notes[review.doc] = remote
            SyncReviewChoice.KEEP_BOTH -> notes[fork!!] = remote
        }
    }

    override fun restore(doc: WireUuid) {
        notes[doc] = trash.remove(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "trash")
    }

    override fun purge(doc: WireUuid) {
        trash.remove(doc)
        purged += doc
    }

    /** A confirmed duplicate link: the note moves to the remote logical ID. */
    override fun relink(doc: WireUuid, remote: WireUuid) {
        notes[remote] = notes.remove(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "relink")
    }

    /** Local deletion: the note moves to the Papelera. */
    fun delete(doc: WireUuid) {
        notes.remove(doc)?.let { trash[doc] = it }
    }

    companion object {
        fun recordId(doc: WireUuid) = SyncDerivedId.uuid("record:$doc")
    }
}

/** One device of a pair: an in-memory store, a note adapter and an injectable clock. */
class TestDevice(val name: String) {
    var store = MemorySyncStore(SyncDerivedId.uuid("installation:$name"))
    val adapter = NoteAdapter()
    var clock = 1_800_000_000_000L
    val pin = Sha256Hex.digest("pin:$name".toByteArray(Charsets.UTF_8))

    val reviews get() = SyncReviewLedger(store, adapter) { clock }
    val trash get() = SyncTrashLedger(store, adapter) { clock }
    val everything get() = SyncVisibility(adapter.notes.keys.toSet())

    /** A local edit (or deletion when `text` is null) committed as a new revision on top of the current head. */
    fun edit(doc: WireUuid, text: String?, rev: WireUuid = WireUuid.random()): SyncStoredRevision {
        if (text != null) adapter.notes[doc] = text else adapter.delete(doc)
        val parents = store.heads(doc).map { it.rev }
        return store.transaction {
            val r = reviews.commit(doc, rev, parents, store.installation(), everything, null)
            if (text == null) trash.recordDeletion(doc, rev, listOf(doc))
            r
        }
    }

    /** Receives `revision` from `peer` and applies it as a fast-forward (what the session does for pull/trash). */
    fun receive(revision: SyncStoredRevision, peer: TestDevice) {
        val bytes = peer.store.manifest(revision.digest)!!
        val manifest = SyncManifestCodec.decode(bytes, null)
        store.transaction {
            if (manifest.kind == SyncHeadKind.DELETE) {
                adapter.delete(revision.doc)
                trash.recordDeletion(revision.doc, revision.rev, manifest.affected)
            } else {
                val text = peer.adapter.notes[revision.doc]!!
                check(Sha256Hex.digest(text.toByteArray(Charsets.UTF_8)) == manifest.records.first().hash)
                adapter.notes[revision.doc] = text
            }
            store.saveManifest(bytes, revision.digest)
            store.saveRevision(revision)
            store.setHead(revision.doc, revision.rev)
        }
    }

    /** The review-mode plan and staged closure this device sends for its head after WANT_BRANCH. */
    fun branch(doc: WireUuid, peer: TestDevice): Pair<SyncMessage.Plan, SyncStagedRevision> {
        val head = store.heads(doc).first()
        val exported = adapter.export(doc, head.rev, head.parents, head.author, everything)
        check(exported.digest == head.digest)
        val plan = SyncMessage.Plan(
            SyncDerivedId.uuid("plan:$name:${head.rev}"), doc, peer.store.heads(doc).firstOrNull()?.rev, head.rev,
            SyncDerivedId.uuid("epoch:1"), exported.digest, exported.manifestBytes.size.toLong(),
            exported.manifest.requiredTypes, SyncPlanMode.REVIEW,
        )
        return plan to adapter.staged(exported, pin)
    }

    /** Classifies local against the peer's head with both histories (what HEADS/HISTORY give the session). */
    fun decide(doc: WireUuid, peer: TestDevice): SyncReconcileAction {
        val remote = peer.store.heads(doc).first()
        val local = store.heads(doc).firstOrNull()
            ?: return SyncReconciler.decide(null, null, remote.kind, null)
        val records = store.ancestry(doc, local.rev, 4096) + peer.store.ancestry(doc, remote.rev, 4096)
        val relation = SyncRevisionGraph.classify(local.ref, remote.ref, records)
        return SyncReconciler.decide(relation, local.kind, remote.kind, trash.markerState(doc))
    }
}
