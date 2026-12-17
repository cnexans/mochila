package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.TrashEntry
import dev.lienzo.core.purgeTrash
import dev.lienzo.core.restoreTrash
import dev.lienzo.core.trashEntryForEntity
import dev.lienzo.core.trashList
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.SyncStructuralType
import dev.lienzo.core.setSyncTracking
import dev.lienzo.core.syncDirtyBoards
import dev.lienzo.core.syncGeneration
import dev.lienzo.core.syncPendingBoards
import dev.lienzo.core.syncQuery
import dev.lienzo.core.syncTypeID
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyCost
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncChangeFeed
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.SyncWire
import dev.mochila.sync.WireUuid

/** The Lienzo [SyncAdapter] (twin of Adapter.swift). */
class LienzoSyncAdapter(val store: LienzoStore) : SyncAdapter {
    val ids = LienzoSyncIds(store)

    /** Unsaved editor state probe (CanvasModel.editingId): true defers apply. */
    var isEditing: (boardId: String) -> Boolean = { false }

    /**
     * Documents every peer of this device may see (the union of its grants' scopes). The engine captures one revision
     * per change for all peers and passes only the document itself as visible; this widens it so that a card naming
     * another shared board keeps its target. Targets outside every scope stay redacted. null (the default, used by the
     * apps) reads the grants from the engine tables in this library ([grantScope]); tests may override it.
     */
    var scope: (() -> Set<WireUuid>)? = null

    /**
     * The grant scope the previous capture in this process saw. When it changes (a grant activated, narrowed or was
     * revoked) every board in the old or new scope is exported again, so its link targets follow the new visibility;
     * the engine skips exports equal to the head.
     */
    private var capturedScope: Set<WireUuid>? = null

    /** Creates the adapter tables and turns change capture on (idempotent; never run by a migration). */
    fun enable() {
        ids.enable()
        reviews.enable()
        store.setSyncTracking(true)
    }

    override val app: String get() = APP_ID
    override val adapterVersion: Long get() = 1
    override val supportedTypes: List<String> get() = SUPPORTED_TYPES

    override fun roots(): List<SyncRoot> {
        val out = arrayListOf(SyncRoot(LIBRARY_ID, SyncRootKind.LIBRARY, "Lienzo", null, 0))
        val boards = store.boards()
        val parents = boards.mapNotNull { it.parentId }.toSet()
        for (b in boards) {
            out.add(
                SyncRoot(
                    ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, b.id),
                    if (b.id in parents) SyncRootKind.FOLDER else SyncRootKind.DOCUMENT,
                    b.title,
                    b.parentId?.let { ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, it) },
                    boardBytes(b.id),
                ),
            )
        }
        return out
    }

    private fun boardBytes(boardId: String): Long {
        var total = 0L
        val assets = HashSet<String>()
        for (i in store.items(boardId)) {
            total += (i.content.text?.toByteArray(Charsets.UTF_8)?.size ?: 0) + 256
            assets.addAll(i.content.assetIds)
        }
        for (a in assets) total += store.asset(a)?.size ?: 0
        return total
    }

    override fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> {
        val out = java.util.TreeSet<WireUuid>()
        for (root in roots) {
            if (root.id == LIBRARY_ID) {
                for (b in store.boards()) out.add(ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, b.id))
                continue
            }
            val local = ids.local(LienzoSyncIds.Kind.BOARD, root.id)
            if (local == null) {
                out.add(root.id)
                continue
            }
            if (local == LIBRARY_LOCAL_ID) {
                for (b in store.boards()) out.add(ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, b.id))
                continue
            }
            // A selected board counts even before it arrives (or after it went to the trash): children that came first
            // hang under its allocated local ID, so the receiver's scope covers them too.
            out.add(root.id)
            if (root.recursive) for (d in ids.scopeDescendants(local)) out.add(ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, d))
        }
        return out.toList()
    }

    /** Boards named by the board and ref cards of the boards in [scope] that are outside it (twin of Adapter.swift). */
    override fun referencedOutside(scope: Set<WireUuid>): Set<WireUuid> {
        val out = HashSet<WireUuid>()
        for (doc in scope) {
            val local = ids.local(LienzoSyncIds.Kind.BOARD, doc)?.takeIf { store.board(it) != null } ?: continue
            for (item in store.items(local)) {
                if (item.kind != ItemKind.BOARD && item.kind != ItemKind.REF) continue
                val target = item.content.linkedBoardId?.takeIf { store.board(it) != null } ?: continue
                val logical = ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, target)
                if (logical !in scope) out += logical
            }
        }
        return out
    }

    /**
     * Deleted boards first, then live boards, each deepest first: a child's plan applies before its (old) parent's, so
     * the parent dropping the ownership card never detaches the child here as a side effect, which would become a local
     * revision and make the child's own plan (its deletion or its move) stale (WIRE «Lienzo records»).
     */
    override fun planOrder(docs: List<WireUuid>): List<WireUuid> {
        val all = store.boards(includeDeleted = true)
        val parent = all.mapNotNull { b -> b.parentId?.let { b.id to it } }.toMap()
        val deleted = all.filter { it.deleted }.map { it.id }.toSet()
        fun depth(id: String): Int {
            var d = 0
            var current: String? = id
            while (current != null && d < 64) { d++; current = parent[current] }
            return d
        }
        data class Key(val group: Int, val depth: Int, val index: Int, val doc: WireUuid)
        val keyed = docs.mapIndexed { i, doc ->
            val local = ids.local(LienzoSyncIds.Kind.BOARD, doc)
            if (local == null) Key(1, 0, i, doc) else Key(if (local in deleted) 0 else 1, -depth(local), i, doc)
        }
        return keyed.sortedWith(compareBy<Key>({ it.group }, { it.depth }, { it.index })).map { it.doc }
    }

    override fun title(doc: WireUuid): String? =
        ids.local(LienzoSyncIds.Kind.BOARD, doc)?.let { store.board(it, includeDeleted = true)?.title }

    /** Store generation plus one: cursor 0 means «never captured» (Swift twin documents why). */
    override fun generation(): Long = store.syncGeneration() + 1

    override fun changes(since: Long): SyncChangeFeed {
        val current = generation()
        val locals = HashSet(store.syncDirtyBoards(maxOf(0L, since - 1)))
        if (since == 0L) locals.addAll(store.boards().map { it.id })
        val scope = this.scope?.invoke() ?: grantScope()
        val last = capturedScope
        if (last != null && last != scope) {
            for (doc in last + scope) ids.local(LienzoSyncIds.Kind.BOARD, doc)?.let { locals += it }
        }
        capturedScope = scope
        locals.removeAll(store.syncPendingBoards())
        return SyncChangeFeed(current, locals.map { ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, it) }.sorted())
    }

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val visible = SyncVisibility(visibility.documents + (scope?.invoke() ?: grantScope()))
        return LienzoSyncExporter(store, ids).export(doc, rev, parents, author, visible)
    }

    /**
     * Documents in the scope of any active grant with any peer, read from the `mochila_sync_*` tables on this
     * library's connection; empty when the engine tables do not exist yet. A proposed or locally approved grant
     * discloses nothing yet (PRD «App or scope unauthorized»). Accepted exception (REVIEW.md): one revision serves
     * every peer, so a link target active with peer C stays visible by ID in a manifest that peer B receives.
     */
    fun grantScope(): Set<WireUuid> {
        if (store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'").isEmpty()) return emptySet()
        val engine = SqlSyncStore(LienzoSyncSql(store))
        val out = HashSet<WireUuid>()
        for (peer in engine.peers()) for (g in engine.grants(peer.pin)) {
            if (g.state != SyncGrantState.ACTIVE) continue
            val byId = LinkedHashMap<WireUuid, Boolean>()
            for (r in g.outgoing + g.incoming) byId[r.id] = (byId[r.id] ?: false) || r.recursive
            out += documents(byId.map { SyncMessage.SubscribeRoot(it.key, it.value) })
        }
        return out
    }

    override fun readObject(hash: Sha256Hex, offset: Long, length: Int): ByteArray {
        val data = ids.obj(hash) ?: if (store.asset(hash.value) != null) store.assetData(hash.value) else null
            ?: throw SyncAdapterException(SyncErrorCode.UNAUTHORIZED, "object")
        if (offset < 0 || length < 0 || offset > data.size) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
        val end = minOf(data.size.toLong(), offset + length).toInt()
        return data.copyOfRange(offset.toInt(), end)
    }

    override fun holds(hash: Sha256Hex): Boolean {
        if (ids.obj(hash) != null) return true
        if (store.asset(hash.value) == null) return false
        return store.assetFile(hash.value).isFile
    }

    override fun estimateApply(manifest: SyncManifest): SyncApplyCost = LienzoSyncEstimator.cost(manifest)

    override fun validate(revision: SyncStagedRevision) {
        LienzoSyncApplier(store, ids).decode(revision)
    }

    /** The engine checks [expectedHead] against its own heads; the adapter only defers on unsaved edits. */
    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?): SyncApplyOutcome =
        LienzoSyncApplier(store, ids, isEditing).apply(revision)

    /** Board-side review storage and resolution (Review.kt). */
    val reviews: LienzoSyncReviews get() = LienzoSyncReviews(store, ids, isEditing)

    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) = reviews.storeInput(revision, review)

    override fun reviewPreview(review: SyncReviewRecord): SyncReviewPreview = reviews.preview(review)

    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) = reviews.resolve(review, choice, fork)

    override fun relink(doc: WireUuid, remote: WireUuid) = reviews.relink(doc, remote)

    override fun restore(doc: WireUuid) {
        val local = ids.local(LienzoSyncIds.Kind.BOARD, doc) ?: return
        if (store.board(local) != null) return
        val entry = store.trashEntryForEntity(local) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "restore.doc")
        store.write(Actor.USER, "restaurar de la papelera") { it.restoreTrash(entry.id) }
    }

    override fun purge(doc: WireUuid) {
        val local = ids.local(LienzoSyncIds.Kind.BOARD, doc) ?: return
        store.write(Actor.USER, "vaciar papelera") { w ->
            for (entry in store.trashList()) if (entry.entity == TrashEntry.Entity.BOARD && entry.entityId == local) w.purgeTrash(entry.id)
        }
    }

    companion object {
        const val APP_ID = "lienzo"
        /**
         * The library root («Todo Lienzo»): the same logical ID on every device, so a receiver recognizes a library
         * selection it does not own and expands it over its own boards. Never a board and never a document.
         */
        val LIBRARY_ID = WireUuid("6c69656e-7a6f-4000-8000-6c6962726172")

        /** Legacy local key of a per-device library root in the ID map (builds before the shared [LIBRARY_ID]). */
        internal const val LIBRARY_LOCAL_ID = "library"

        val SUPPORTED_TYPES: List<String> =
            (SyncStructuralType.entries.map { it.syncTypeID } + ItemKind.entries.map { it.syncTypeID })
                .sortedWith { a, b -> if (a == b) 0 else if (SyncWire.precedes(a, b)) -1 else 1 }
    }
}

/** Apply cost model (M14 capacity): journal growth ~2x the record bytes plus 4 KiB per record for links/FTS rows. */
object LienzoSyncEstimator {
    fun cost(manifest: SyncManifest): SyncApplyCost {
        val recordBytes = manifest.records.sumOf { it.bytes }
        return SyncApplyCost(0, 0, 2 * recordBytes + 4096L * manifest.records.size + 65536)
    }
}
