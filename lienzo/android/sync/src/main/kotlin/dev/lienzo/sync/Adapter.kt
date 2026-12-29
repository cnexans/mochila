package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.Board
import dev.lienzo.core.Item
import dev.lienzo.core.syncApprovedState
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
import dev.lienzo.core.syncExecute
import dev.lienzo.core.syncQuery
import dev.lienzo.core.syncTransaction
import dev.lienzo.core.allSyncTypeIDs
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
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifestCodec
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
     * Documents agreed with one peer, which bound what that peer's revisions may adopt or move here
     * ([LienzoSyncApplier.pairScope]). null (the default) reads that peer's active grants ([peerScope]); tests may
     * override it, and an override returning null lifts the restriction.
     */
    var pairScope: ((Sha256Hex) -> Set<WireUuid>?)? = null

    /** Creates the adapter tables and turns change capture on (idempotent; never run by a migration). */
    fun enable() {
        ids.enable()
        reviews.enable()
        store.setSyncTracking(true)
        // Generation 0 means «never captured» (changes(0) lists every board): start at 1 so the engine's cursor moves
        // past 0 at its first capture even without a tracked write, or «Al día» never shows (twin of Adapter.swift).
        store.syncTransaction { store.syncExecute("UPDATE sync_generation SET generation = 1 WHERE id = 1 AND generation = 0") }
    }

    override val app: String get() = APP_ID
    override val adapterVersion: Long get() = 1
    /** The types this build sends in HELLO; narrowed only to model an older build in tests (twin of Adapter.swift). */
    override var supportedTypes: List<String> = SUPPORTED_TYPES

    /**
     * The library root plus every live board in its approved state: a board a pending agent batch touches shows its
     * title, parent and size from before the batch, and one that exists only through a pending batch is left out, so a
     * selection proposal never discloses unapproved agent work (twin of Adapter.swift).
     */
    override fun roots(): List<SyncRoot> {
        val out = arrayListOf(SyncRoot(LIBRARY_ID, SyncRootKind.LIBRARY, "Lienzo", null, 0))
        val pending = store.syncPendingBoards()
        val boards = ArrayList<Pair<Board, List<Item>?>>()
        for (b in store.boards()) {
            if (b.id !in pending) { boards.add(b to null); continue }
            val state = store.syncApprovedState(b.id)
            val approved = state.board?.takeIf { !it.deleted } ?: continue
            boards.add(approved to state.items)
        }
        val parents = boards.mapNotNull { it.first.parentId }.toSet()
        for ((b, items) in boards) {
            out.add(
                SyncRoot(
                    ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, b.id),
                    if (b.id in parents) SyncRootKind.FOLDER else SyncRootKind.DOCUMENT,
                    b.title,
                    b.parentId?.let { ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, it) },
                    boardBytes(b.id, items),
                    // Every board is a document: one with sub-boards is still listed on the device page.
                    containerDocument = b.id in parents,
                ),
            )
        }
        return out
    }

    private fun boardBytes(boardId: String, items: List<Item>? = null): Long {
        var total = 0L
        val assets = HashSet<String>()
        for (i in items ?: store.items(boardId)) {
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
                out += libraryDocuments()
                continue
            }
            val local = ids.local(LienzoSyncIds.Kind.BOARD, root.id)
            if (local == null) {
                out.add(root.id)
                continue
            }
            if (local == LIBRARY_LOCAL_ID) {
                out += libraryDocuments()
                continue
            }
            // A selected board counts even before it arrives (or after it went to the trash): children that came first
            // hang under its allocated local ID, so the receiver's scope covers them too.
            out.add(root.id)
            if (root.recursive) for (d in ids.scopeDescendants(local)) out.add(ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, d))
        }
        return out.toList()
    }

    /**
     * Every live board plus every trashed board that was synced (has a logical ID): a deletion stays in the library
     * scope, or the peer that still advertises the board finds it outside this device's scope (UNAUTHORIZED).
     */
    internal fun libraryDocuments(): Set<WireUuid> {
        val out = HashSet<WireUuid>()
        for (b in store.boards()) out += ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, b.id)
        for (b in ids.trashedMappedChildren(null)) ids.logical(LienzoSyncIds.Kind.BOARD, b)?.let { out += it }
        return out
    }

    /**
     * Trashed boards whose parent is live first, then live boards parents before children, boards not held here next,
     * other trashed boards last, deepest first (twin of Adapter.swift, which explains why).
     */
    override fun planOrder(docs: List<WireUuid>): List<WireUuid> {
        val parentOf = HashMap<String, String>()
        val deleted = HashSet<String>()
        val live = HashSet<String>()
        for (b in store.boards(includeDeleted = true)) {
            b.parentId?.let { parentOf[b.id] = it }
            if (b.deleted) deleted += b.id else live += b.id
        }
        fun depth(id: String): Int {
            var d = 0
            var current: String? = id
            while (current != null && d < 64) {
                d += 1
                current = parentOf[current]
            }
            return d
        }
        data class Key(val group: Int, val depth: Int, val index: Int, val doc: WireUuid)
        val keyed = docs.mapIndexed { i, doc ->
            val local = ids.local(LienzoSyncIds.Kind.BOARD, doc)?.takeIf { it in live || it in deleted }
            when {
                local == null -> Key(2, 0, i, doc)
                local !in deleted -> Key(1, depth(local), i, doc)
                parentOf[local]?.let { it in live } == true -> Key(0, -depth(local), i, doc)
                else -> Key(3, -depth(local), i, doc)
            }
        }
        return keyed.sortedWith(compareBy({ it.group }, { it.depth }, { it.index })).map { it.doc }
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

    override fun title(doc: WireUuid): String? =
        ids.local(LienzoSyncIds.Kind.BOARD, doc)?.let { store.board(it, includeDeleted = true)?.title }

    /** Store generation plus one: cursor 0 means «never captured» (Swift twin documents why). */
    override fun generation(): Long = store.syncGeneration() + 1

    /**
     * Boards changed after [since] (all from 0) minus pending agent batches' boards; a board with a card whose asset
     * file is missing is deferred too, and the returned generation stays below its mark (twin of Adapter.swift).
     */
    override fun changes(since: Long): SyncChangeFeed {
        markScopeChange(this.scope?.invoke() ?: grantScope())
        var current = generation()
        val locals = java.util.TreeSet(store.syncDirtyBoards(maxOf(0L, since - 1)))
        if (since == 0L) locals.addAll(store.boards().map { it.id })
        locals.removeAll(store.syncPendingBoards())
        for (board in locals.toList()) {
            if (!missesAsset(board)) continue
            locals.remove(board)
            val mark = store.syncQuery("SELECT generation FROM sync_dirty WHERE board_id = ?", listOf(board))
                .firstOrNull()?.values?.firstOrNull() as? Long ?: 0L
            current = maxOf(since, minOf(current, mark)) // cursor = store generation + 1
        }
        return SyncChangeFeed(current, locals.map { ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, it) }.sorted())
    }

    /**
     * When the grant scope differs from the one the feed last saw (a grant activated, narrowed or was revoked), marks
     * every board in the old or new scope dirty under a new generation, so the next capture exports it again with the
     * new visibility (a child exported while nothing else was visible gains its `parentId`, a parent its board card);
     * the engine skips exports equal to the head. The scope is persisted (`lienzo_sync_scope`), never kept in memory:
     * a read of the feed (the status screen polls it) or a restart between the activation and the capture must not
     * lose the change, or the child arrives detached (parent=null). The first read only records it, like a fresh
     * install whose first capture lists every board anyway. A board applied from the peer joins the recorded scope
     * in [apply] (its export equals the head), so the receiver does not show «Cambios pendientes» after a clean
     * round. Swift twin: `markScopeChange`.
     */
    internal fun markScopeChange(scope: Set<WireUuid>) {
        // Read first: the status screen polls the feed, and an unchanged scope must not open a write transaction.
        if (storedScope() == scope) return
        store.syncTransaction {
            val stored = storedScope()
            if (stored == scope) return@syncTransaction
            // Only boards held here can be exported again: a scope that differs only in boards not here yet (the
            // children a received parent names, before they arrive) is recorded without marking anything.
            fun held(docs: Set<WireUuid>): Set<String> = docs.mapNotNull { doc ->
                ids.local(LienzoSyncIds.Kind.BOARD, doc)?.takeIf { store.board(it, includeDeleted = true) != null }
            }.toSet()
            if (stored != null) {
                val old = held(stored)
                val new = held(scope)
                if (old != new) {
                    store.syncExecute("UPDATE sync_generation SET generation = generation + 1 WHERE id = 1")
                    for (board in (old + new).sorted()) {
                        store.syncExecute(
                            "INSERT INTO sync_dirty (board_id, generation) SELECT ?, generation FROM sync_generation WHERE id = 1\n" +
                                "ON CONFLICT(board_id) DO UPDATE SET generation = excluded.generation",
                            listOf(board),
                        )
                    }
                }
            }
            // Scope exits (RFC «Lienzo moves across grants», row «Source only»): a board that leaves the recorded scope
            // while it is still held here exports as an `exit` until it is back in scope (twin of Adapter.swift).
            store.syncExecute("CREATE TABLE IF NOT EXISTS $EXIT_TABLE (doc TEXT PRIMARY KEY)")
            if (stored != null) {
                for (doc in (stored - scope).sorted()) store.syncExecute("INSERT OR IGNORE INTO $EXIT_TABLE (doc) VALUES (?)", listOf(doc.value))
            }
            for (doc in scope.sorted()) store.syncExecute("DELETE FROM $EXIT_TABLE WHERE doc = ?", listOf(doc.value))
            store.syncExecute("CREATE TABLE IF NOT EXISTS $SCOPE_TABLE (doc TEXT PRIMARY KEY)")
            store.syncExecute("DELETE FROM $SCOPE_TABLE")
            for (doc in scope.sorted()) store.syncExecute("INSERT INTO $SCOPE_TABLE (doc) VALUES (?)", listOf(doc.value))
        }
    }

    /** The grant scope the feed last saw: null before its first read. */
    internal fun storedScope(): Set<WireUuid>? {
        if (store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", listOf(SCOPE_TABLE)).isEmpty()) return null
        return store.syncQuery("SELECT doc FROM $SCOPE_TABLE").mapNotNull { row -> (row.values.firstOrNull() as? String)?.let { WireUuid.parse(it) } }.toSet()
    }

    /** True when [doc] is a live board here that left every grant's scope since it was shared: it exports as an exit. */
    internal fun exitsScope(doc: WireUuid, scope: Set<WireUuid>): Boolean {
        if (doc in scope) return false
        val local = ids.local(LienzoSyncIds.Kind.BOARD, doc) ?: return false
        if (store.board(local) == null) return false
        if (store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", listOf(EXIT_TABLE)).isEmpty()) return false
        return store.syncQuery("SELECT 1 FROM $EXIT_TABLE WHERE doc = ?", listOf(doc.value)).isNotEmpty()
    }

    /** True when a live card of [board] names an asset whose row or file is missing here. */
    internal fun missesAsset(board: String): Boolean =
        store.items(board).any { item ->
            item.content.assetIds.any { a -> Sha256Hex.parse(a) != null && (store.asset(a) == null || !store.assetFile(a).isFile) }
        }

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val shared = scope?.invoke() ?: grantScope()
        if (exitsScope(doc, shared)) {
            // RFC «Lienzo moves across grants», row «Source only»: a scope exit without destination metadata.
            val manifest = SyncManifest(
                app = APP_ID, doc = doc, rev = rev, author = author, parents = parents,
                kind = SyncHeadKind.EXIT, root = null, records = emptyList(), affected = listOf(doc), group = null,
            )
            return SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), emptyMap())
        }
        val visible = SyncVisibility(visibility.documents + shared)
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
        for (peer in engine.peers()) out += peerScope(peer.pin)
        return out
    }

    /** Documents in the scope of the active grants with [peer] (empty when the engine tables do not exist yet). */
    fun peerScope(peer: Sha256Hex): Set<WireUuid> {
        if (store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'").isEmpty()) return emptySet()
        val engine = SqlSyncStore(LienzoSyncSql(store))
        val out = HashSet<WireUuid>()
        for (g in engine.grants(peer)) {
            if (g.state != SyncGrantState.ACTIVE) continue
            val byId = LinkedHashMap<WireUuid, Boolean>()
            for (r in g.outgoing + g.incoming) byId[r.id] = (byId[r.id] ?: false) || r.recursive
            out += documents(byId.map { SyncMessage.SubscribeRoot(it.key, it.value) })
        }
        return out
    }

    internal fun scopeFor(peer: Sha256Hex): Set<WireUuid>? = pairScope.let { if (it != null) it(peer) else peerScope(peer) }

    /** Record payloads from the objects table; assets read only in the requested range (twin of Adapter.swift). */
    override fun readObject(hash: Sha256Hex, offset: Long, length: Int): ByteArray {
        if (offset < 0 || length < 0) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
        ids.obj(hash)?.let { data ->
            if (offset > data.size) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
            return data.copyOfRange(offset.toInt(), minOf(data.size.toLong(), offset + length).toInt())
        }
        if (store.asset(hash.value) == null) throw SyncAdapterException(SyncErrorCode.UNAUTHORIZED, "object")
        val file = store.assetFile(hash.value)
        if (!file.isFile) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "object")
        java.io.RandomAccessFile(file, "r").use { raf ->
            val size = raf.length()
            if (offset > size) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
            val out = ByteArray(minOf(length.toLong(), size - offset).toInt())
            raf.seek(offset)
            raf.readFully(out)
            return out
        }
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
    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?): SyncApplyOutcome {
        val tracked = storedScope() != null
        val before = if (tracked) currentScope() else emptySet()
        val outcome = LienzoSyncApplier(store, ids, isEditing, scopeFor(revision.peer)).apply(revision)
        if (outcome == SyncApplyOutcome.APPLIED && tracked) absorbScopeChange(before, currentScope(), revision.manifest)
        return outcome
    }

    private fun currentScope(): Set<WireUuid> = scope?.invoke() ?: grantScope()

    /**
     * Records in the stored scope what an apply changed, so the feed never takes it for a local scope change (twin of
     * Adapter.swift): the received board joins the scope as the peer exported it (a received exit leaves it outside,
     * and the next feed read records its own, equal exit); other boards the apply moved in or out of the scope (a
     * removed ownership card detaches a child until its new parent's card arrives) follow the sender's revisions, or
     * an interrupted move made this device send an `exit` for the child and a redacted re-export of the old parent.
     */
    private fun absorbScopeChange(before: Set<WireUuid>, after: Set<WireUuid>, m: dev.mochila.sync.SyncManifest) {
        val joined = (after - before).toMutableSet()
        val left = (before - after).toMutableSet()
        left.remove(m.doc)
        if (m.kind == SyncHeadKind.EXIT) joined.remove(m.doc) else joined.add(m.doc)
        store.syncExecute("CREATE TABLE IF NOT EXISTS $EXIT_TABLE (doc TEXT PRIMARY KEY)")
        for (doc in joined.sorted()) {
            store.syncExecute("INSERT OR IGNORE INTO $SCOPE_TABLE (doc) VALUES (?)", listOf(doc.value))
            store.syncExecute("DELETE FROM $EXIT_TABLE WHERE doc = ?", listOf(doc.value))
        }
        for (doc in left.sorted()) store.syncExecute("DELETE FROM $SCOPE_TABLE WHERE doc = ?", listOf(doc.value))
    }

    /** Board-side review storage and resolution (Review.kt). */
    val reviews: LienzoSyncReviews get() = LienzoSyncReviews(store, ids, isEditing) { scopeFor(it) }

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
        internal const val SCOPE_TABLE = "lienzo_sync_scope"
        internal const val EXIT_TABLE = "lienzo_sync_exits"
        /**
         * The library root («Todo Lienzo»): the same logical ID on every device, so a receiver recognizes a library
         * selection it does not own and expands it over its own boards. Never a board and never a document.
         */
        val LIBRARY_ID = WireUuid("6c69656e-7a6f-4000-8000-6c6962726172")

        /** Legacy local key of a per-device library root in the ID map (builds before the shared [LIBRARY_ID]). */
        internal const val LIBRARY_LOCAL_ID = "library"

        val SUPPORTED_TYPES: List<String> =
            (SyncStructuralType.entries.map { it.syncTypeID } + ItemKind.allSyncTypeIDs)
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
