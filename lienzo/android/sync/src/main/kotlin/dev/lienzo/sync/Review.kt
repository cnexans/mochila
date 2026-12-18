package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.SyncStructuralType
import dev.lienzo.core.syncTypeID
import dev.lienzo.core.applySynced
import dev.lienzo.core.createBoard
import dev.lienzo.core.syncExecute
import dev.lienzo.core.syncQuery
import dev.lienzo.core.syncTransaction
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncDerivedId
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStaging
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import java.io.File

/**
 * Durable review for boards (twin of Review.swift): stores the received snapshot and pins both inputs, resolves by
 * keeping this device's board, taking the received one, or forking it into a new board with fresh card and connection
 * IDs and a fresh ownership card beside the original. Child-board cards in a fork become reference cards.
 */
class LienzoSyncReviews(
    val store: LienzoStore,
    val ids: LienzoSyncIds,
    val isEditing: (String) -> Boolean = { false },
    /** Documents agreed with a peer: taking a received board applies it under the limits of a sync apply from it. */
    val pairScope: (Sha256Hex) -> Set<WireUuid>? = { null },
) {
    fun enable() {
        store.syncTransaction { for (sql in SCHEMA) store.syncExecute(sql) }
    }

    fun storeInput(revision: SyncStagedRevision, review: SyncReviewRecord) {
        enable()
        val d = LienzoSyncApplier(store, ids).decode(revision)
        val manifestBytes = if (revision.staging.contains(revision.digest)) revision.staging.data(revision.digest)
        else SyncManifestCodec.encode(revision.manifest)
        if (Sha256Hex.digest(manifestBytes) != revision.digest) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "manifest")
        for (hash in d.assets.keys.sorted()) {
            if (store.asset(hash.value) != null) continue
            val asset = LienzoSyncApplier.importImage(store, revision.staging.file(hash), d.assets.getValue(hash))
            if (asset.id != hash.value) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "assets")
        }
        val pins = java.util.TreeSet<String>()
        for (r in revision.manifest.records) {
            val data = (if (revision.staging.contains(r.hash)) revision.staging.data(r.hash) else ids.obj(r.hash))
                ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "records")
            ids.saveObject(r.hash, data)
            pins += r.hash.value
            for (a in r.assets) pins += a.hash.value
        }
        ids.local(LienzoSyncIds.Kind.BOARD, review.doc)?.let { local -> for (i in store.items(local)) pins.addAll(i.content.assetIds) }
        store.syncExecute(
            "INSERT OR REPLACE INTO lienzo_sync_reviews (review, doc, remote_head, manifest) VALUES (?, ?, ?, ?)",
            listOf(review.id.value, review.doc.value, review.remoteHead.value, manifestBytes),
        )
        for (p in pins) store.syncExecute("INSERT OR IGNORE INTO lienzo_sync_pins (review, hash) VALUES (?, ?)", listOf(review.id.value, p))
    }

    /** The stored remote input of a review, if this device holds it. */
    fun remoteInput(review: WireUuid): Pair<SyncManifest, Sha256Hex>? {
        enable()
        val bytes = store.syncQuery("SELECT manifest FROM lienzo_sync_reviews WHERE review = ?", listOf(review.value))
            .firstOrNull()?.values?.firstOrNull() as? ByteArray ?: return null
        return SyncManifestCodec.decode(bytes, null) to Sha256Hex.digest(bytes)
    }

    fun pinnedHashes(): Set<String> {
        enable()
        return store.syncQuery("SELECT hash FROM lienzo_sync_pins").mapNotNull { it.values.firstOrNull() as? String }.toSet()
    }

    fun preview(review: SyncReviewRecord): SyncReviewPreview {
        val local = ids.local(LienzoSyncIds.Kind.BOARD, review.doc)
        val board = local?.let { store.board(it, includeDeleted = true) }
        var localEditedAt: Long? = null
        var localTexts: List<String> = emptyList()
        var localSummary = if (local != null && board != null && !board.deleted) {
            val items = store.items(local)
            localTexts = items.mapNotNull { it.content.text ?: it.content.title }
            val connections = store.connections(local)
            // The board's latest local edit (fix round 2). The peer's version has no edit time: updatedAt is per-device
            // and stays off the wire (WIRE.md «Lienzo boards»), so its card reads «Hora desconocida».
            localEditedAt = (listOf(board.updatedAt) + items.map { it.updatedAt } + connections.map { it.updatedAt }).max()
                .let { (it * 1000).toLong() }
            summary(items.size, connections.size)
        } else {
            "Eliminado en este dispositivo"
        }
        var title = board?.title ?: "Tablero"
        val input = remoteInput(review.id)
        val remoteSummary = when {
            input == null -> "Esperando la otra versión"
            input.first.kind == SyncHeadKind.DELETE || input.first.kind == SyncHeadKind.EXIT -> "Eliminado en el otro dispositivo"
            else -> {
                val m = input.first
                val connections = m.records.count { it.type == SyncStructuralType.CONNECTION.syncTypeID }
                if (board == null) {
                    val root = m.records.firstOrNull { it.type == SyncStructuralType.ROOT.syncTypeID }
                    val data = root?.let { ids.obj(it.hash) }
                    if (root != null && data != null) (LienzoSyncCodec.decode(data, root.type, "root") as? LienzoSyncCodec.Root)?.let { title = it.title }
                }
                val remoteTexts = m.records.filter {
                    it.type != SyncStructuralType.ROOT.syncTypeID && it.type != SyncStructuralType.CONNECTION.syncTypeID
                }.mapNotNull { d ->
                    val r = ids.obj(d.hash)?.let { runCatching { LienzoSyncCodec.decode(it, d.type, "item") }.getOrNull() }
                        as? LienzoSyncCodec.ItemRecord ?: return@mapNotNull null
                    ((r.content["text"] ?: r.content["title"]) as? dev.mochila.sync.SyncJson.Str)?.value
                }
                if (localEditedAt != null) localSummary += excerpt(localTexts.firstOrNull { it !in remoteTexts })
                summary(m.records.size - connections - 1, connections) + excerpt(remoteTexts.firstOrNull { it !in localTexts })
            }
        }
        return SyncReviewPreview(title, localSummary, remoteSummary, localEditedAtMillis = localEditedAt)
    }

    fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) {
        val (manifest, digest) = remoteInput(review.id) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "review")
        val staged = SyncStagedRevision(manifest, digest, review.peer, LienzoHeldStaging(store, ids))
        when (choice) {
            SyncReviewChoice.KEEP_LOCAL -> Unit
            SyncReviewChoice.KEEP_REMOTE -> {
                if (LienzoSyncApplier(store, ids, isEditing, pairScope(review.peer)).apply(staged) != SyncApplyOutcome.APPLIED) {
                    throw SyncAdapterException(SyncErrorCode.STALE_BASE, "review.editing")
                }
            }
            SyncReviewChoice.KEEP_BOTH -> {
                if (fork == null) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "review.fork")
                if (manifest.kind == SyncHeadKind.DELETE || manifest.kind == SyncHeadKind.EXIT) {
                    throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "review.choice")
                }
                forkBoard(staged, review.doc, fork)
            }
        }
        store.syncExecute("DELETE FROM lienzo_sync_pins WHERE review = ?", listOf(review.id.value))
    }

    private fun forkBoard(staged: SyncStagedRevision, doc: WireUuid, fork: WireUuid) {
        ids.local(LienzoSyncIds.Kind.BOARD, fork)?.let { if (store.board(it) != null) return }
        val applier = LienzoSyncApplier(store, ids)
        val d = applier.decode(staged)
        fun derived(kind: String, id: WireUuid) = SyncDerivedId.uuid("fork-$kind:$fork:$id")
        val remapped = LienzoSyncApplier.Decoded(
            d.manifest,
            d.root!!.copy(id = fork),
            d.items.map { r ->
                r.copy(
                    id = derived("item", r.id),
                    parentItemId = r.parentItemId?.let { derived("item", it) },
                    kind = if (r.kind == ItemKind.BOARD) ItemKind.REF else r.kind,
                )
            },
            d.connections.map { c -> c.copy(id = derived("connection", c.id), fromId = derived("item", c.fromId), toId = derived("item", c.toId)) },
            d.assets,
        )
        var parent: String? = ids.local(LienzoSyncIds.Kind.BOARD, doc)?.let { store.board(it, includeDeleted = true)?.parentId }
        if (parent == null) parent = d.root.parentId?.let { ids.local(LienzoSyncIds.Kind.BOARD, it) }
        if (parent != null && store.board(parent) == null) parent = null
        store.write(Actor.USER, "conservar ambas versiones") { w ->
            val creation = w.createBoard(d.root.title, parent)
            ids.map(LienzoSyncIds.Kind.BOARD, creation.board.id, fork)
            val synced = applier.native(remapped, creation.board.id)
            synced.board.parentId = parent
            w.applySynced(synced)
        }
    }

    fun relink(doc: WireUuid, remote: WireUuid) {
        val local = ids.local(LienzoSyncIds.Kind.BOARD, doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "relink.doc")
        if (ids.local(LienzoSyncIds.Kind.BOARD, remote) != null) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "relink.remote")
        store.syncExecute(
            "UPDATE lienzo_sync_ids SET logical = ? WHERE kind = ? AND local = ?",
            listOf(remote.value, LienzoSyncIds.Kind.BOARD.raw, local),
        )
    }

    companion object {
        val SCHEMA = listOf(
            "CREATE TABLE IF NOT EXISTS lienzo_sync_reviews (\n    review TEXT PRIMARY KEY,\n    doc TEXT NOT NULL,\n    remote_head TEXT NOT NULL,\n    manifest BLOB NOT NULL\n)",
            "CREATE TABLE IF NOT EXISTS lienzo_sync_pins (\n    review TEXT NOT NULL,\n    hash TEXT NOT NULL,\n    PRIMARY KEY (review, hash)\n)",
        )

        /**
         * « · «solo B»»: a card text only this version has, so two versions with the same counts can be told apart
         * (fix round 2). Swift twin: `LienzoSyncReviews.excerpt`.
         */
        fun excerpt(text: String?): String {
            val t = text?.lineSequence()?.firstOrNull()?.trim().orEmpty()
            if (t.isEmpty()) return ""
            return " · «" + (if (t.length > 40) t.take(39) + "…" else t) + "»"
        }

        fun summary(cards: Int, connections: Int) =
            "$cards ${if (cards == 1) "tarjeta" else "tarjetas"}, $connections ${if (connections == 1) "conexión" else "conexiones"}"
    }
}

/** Staging over held record payloads and imported assets (twin of LienzoHeldStaging). */
class LienzoHeldStaging(val store: LienzoStore, val ids: LienzoSyncIds) : SyncStaging {
    override fun contains(hash: Sha256Hex) = ids.obj(hash) != null || store.asset(hash.value) != null
    override fun data(hash: Sha256Hex): ByteArray = ids.obj(hash)
        ?: if (store.asset(hash.value) != null) store.assetData(hash.value) else throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "held")
    override fun file(hash: Sha256Hex): File {
        if (store.asset(hash.value) == null) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "held")
        return store.assetFile(hash.value)
    }
}
