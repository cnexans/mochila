package dev.libreta.sync

import dev.libreta.core.ElementKind
import dev.libreta.core.LibretaStore
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncStructure
import dev.libreta.core.assetFile
import dev.libreta.core.enableSyncTracking
import dev.libreta.core.folder
import dev.libreta.core.isSyncTrackingEnabled
import dev.libreta.core.notebook
import dev.libreta.core.syncAllDocuments
import dev.libreta.core.syncCreateAdapterTables
import dev.libreta.core.syncGeneration
import dev.libreta.core.syncHasAsset
import dev.libreta.core.syncTypeID
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyCost
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncChangeFeed
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncGrant
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncSql
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStaging
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.SyncWire
import dev.mochila.sync.WireUuid
import java.io.File
import java.io.RandomAccessFile

/**
 * The Libreta [SyncAdapter] (RFC «Adapter obligations»). Record payloads are kept by hash in `libreta_sync_objects`, so
 * unchanged records are never requested again and a relay serves revisions it received. Swift twin:
 * `LibretaSyncAdapter` in the LibretaSync target.
 */
class LibretaSyncAdapter(
    val store: LibretaStore,
    val sql: SyncSql,
    ids: LibretaSyncIdMap,
    allocator: LibretaSyncIdAllocator = LibretaSyncIdAllocator.random,
    probe: LibretaDirtyEditorProbe? = null,
) : SyncAdapter {
    val exporter = LibretaSyncExporter(store, ids, allocator)
    val applier = LibretaSyncApplier(exporter, probe)

    /** Review inputs, resolution, trash and duplicate links (M26–M28). */
    val reviews = LibretaSyncReviews(applier)

    init {
        applier.scope = { peer -> pairScope(peer) }
    }

    /**
     * Documents any peer of this device may see. Null (the apps, the service) means [grantScope]: the union of the active
     * grants read from this library, so every host widens the same way; tests may override it. The engine
     * captures one revision per change for all peers and passes only the document itself as visible, so export widens
     * visibility with this set: a folder or notebook placed in a granted folder keeps its parent (WIRE.md «Libreta
     * documents»). Parents outside every grant stay redacted.
     */
    @Volatile var scope: (() -> Set<WireUuid>)? = null

    /** The scope computed at the start of the current capture ([changes]), reused by its exports. */
    @Volatile private var capturedScope: Set<WireUuid>? = null

    /** Creates the adapter tables and turns change capture on (idempotent; never run by a migration). */
    fun enable() {
        store.syncCreateAdapterTables()
        sql.execute(SCHEMA, emptyList())
        sql.execute(SCOPE_SCHEMA, emptyList())
        sql.execute(EXITS_SCHEMA, emptyList())
        sql.execute(DETACHED_SCHEMA, emptyList())
        sql.execute(LibretaSyncExporter.PENDING_SCHEMA, emptyList())
        if (!store.isSyncTrackingEnabled) store.enableSyncTracking()
        reviews.enable()
        collectObjects()
    }

    override val app: String get() = LibretaSyncExporter.APP
    override val adapterVersion: Long get() = 1
    /**
     * The types this build sends in HELLO. Narrowed only to model an older build (tests): a document with a record of a
     * missing type is refused with UNSUPPORTED_TYPE and arrives after the upgrade.
     */
    @Volatile override var supportedTypes: List<String> = SUPPORTED_TYPES

    override fun roots(): List<SyncRoot> = exporter.roots()
    override fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> = exporter.documents(roots)

    /** Containers before contents, contents' deletions before their folder's (Swift twin documents it). */
    override fun planOrder(docs: List<WireUuid>): List<WireUuid> {
        val (folders, notebooks) = store.syncAllDocuments()
        val folderById = folders.associateBy { it.id }
        val trashedNotebooks = notebooks.filter { it.deletedAt != null }.map { it.id }.toSet()
        fun depth(id: String): Int {
            var d = 0
            var current: String? = id
            while (current != null && d < 64) {
                d += 1
                current = folderById[current]?.parentId
            }
            return d
        }
        data class Key(val group: Int, val depth: Int, val index: Int, val doc: WireUuid)
        val keyed = docs.mapIndexed { i, doc ->
            val native = exporter.native(doc)
            when {
                native == null -> Key(2, 0, i, doc)
                native.first == SyncDocumentKind.FOLDER ->
                    if (folderById[native.second]?.deletedAt == null) Key(0, depth(native.second), i, doc) else Key(3, -depth(native.second), i, doc)
                else -> Key(if (native.second in trashedNotebooks) 2 else 1, 0, i, doc)
            }
        }
        return keyed.sortedWith(compareBy({ it.group }, { it.depth }, { it.index })).map { it.doc }
    }

    /**
     * The wire document ID of the local folder or notebook [local], read-only: null for one never captured (no ID is
     * allocated). The app's «Mover a la Papelera» warning checks it against the synchronized documents.
     */
    fun wireId(local: String): WireUuid? = runCatching {
        exporter.ids.logicalId(LibretaSyncKind.FOLDER, local) ?: exporter.ids.logicalId(LibretaSyncKind.NOTEBOOK, local)
    }.getOrNull()

    override fun title(doc: WireUuid): String? {
        val (kind, local) = exporter.native(doc) ?: return null
        return when (kind) {
            SyncDocumentKind.FOLDER -> store.folder(local)?.title
            SyncDocumentKind.NOTEBOOK -> store.notebook(local)?.title
        }
    }

    override fun generation(): Long = store.syncGeneration()
    override fun changes(since: Long): SyncChangeFeed {
        capturedScope = null
        val current = currentScope()
        markScopeChange(current)
        capturedScope = current
        return exporter.changes(since)
    }

    /** The scope export widens visibility with: [scope] when a test overrides it, otherwise [grantScope]. */
    fun currentScope(): Set<WireUuid> = scope?.invoke() ?: grantScope()

    /**
     * Documents in the scope of any active grant with any peer, plus the library ID when one covers the whole library
     * (then root placement is visible), read from the `mochila_sync_*` tables on this library's connection; empty before
     * the engine tables exist. A proposed or locally approved grant discloses nothing yet (PRD «App or scope
     * unauthorized»). Accepted exception (REVIEW.md): one revision serves every peer. Swift twin: `grantScope`.
     */
    fun grantScope(): Set<WireUuid> {
        if (sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'", emptyList()).isEmpty()) {
            return emptySet()
        }
        val engine = SqlSyncStore(sql)
        val out = HashSet<WireUuid>()
        for (peer in engine.peers()) {
            for (g in engine.grants(peer.pin)) if (g.state == SyncGrantState.ACTIVE) out += grantDocuments(g)
        }
        return out
    }

    /**
     * What [peer] may name as a placement: the documents of its active grants (plus the library ID when one covers the
     * library). A sender without an active grant here (a stored review input carries no peer) gets [currentScope].
     */
    fun pairScope(peer: Sha256Hex): Set<WireUuid> {
        if (sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'", emptyList()).isEmpty()) {
            return currentScope()
        }
        val grants = SqlSyncStore(sql).grants(peer).filter { it.state == SyncGrantState.ACTIVE }
        if (grants.isEmpty()) return currentScope()
        return grants.flatMapTo(HashSet()) { grantDocuments(it) }
    }

    /** The documents one grant covers, plus the library ID when it covers the whole library. */
    internal fun grantDocuments(g: SyncGrant): Set<WireUuid> {
        val roots = g.outgoing + g.incoming
        val out = exporter.documents(roots).toHashSet()
        if (roots.any { it.id == LibretaSyncExporter.LIBRARY_ID }) out += LibretaSyncExporter.LIBRARY_ID
        return out
    }

    /**
     * When the scope changed since the last capture, marks every document in the old or new scope dirty, so the next
     * capture exports them again with the new visibility (a notebook captured before its folder was granted gains its
     * `folderId`). Unchanged exports are skipped by the engine, so this costs only the re-export.
     */
    internal fun markScopeChange(current: Set<WireUuid>) {
        val stored = sql.query("SELECT doc FROM libreta_sync_scope", emptyList()).mapNotNull { it.text("doc")?.let(WireUuid::parse) }.toSet()
        if (stored == current) return
        sql.transaction {
            for (doc in stored + current) {
                val (kind, local) = exporter.native(doc) ?: continue
                sql.execute(
                    """
                    INSERT INTO sync_dirty (doc_kind, native_id, generation) VALUES (?, ?, (SELECT value FROM sync_generation) + 1)
                    ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation
                    """.trimIndent(),
                    listOf(SyncSqlValue.Text(kind.raw), SyncSqlValue.Text(local)),
                )
            }
            // Scope exits (RFC «Send a scope exit … when coverage ends»): a document that leaves every grant's scope while
            // it is still live here exports as an `exit` until it is back in scope ([export]).
            for (doc in stored - current) {
                if (isLive(doc)) sql.execute("INSERT OR IGNORE INTO libreta_sync_exits (doc) VALUES (?)", listOf(SyncSqlValue.Text(doc.value)))
            }
            for (doc in current) {
                sql.execute("DELETE FROM libreta_sync_exits WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value)))
                sql.execute("DELETE FROM libreta_sync_detached WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value)))
            }
            sql.execute("DELETE FROM libreta_sync_scope", emptyList())
            for (doc in current) sql.execute("INSERT INTO libreta_sync_scope (doc) VALUES (?)", listOf(SyncSqlValue.Text(doc.value)))
        }
    }

    internal fun isLive(doc: WireUuid): Boolean {
        val (kind, local) = exporter.native(doc) ?: return false
        return when (kind) {
            SyncDocumentKind.FOLDER -> store.folder(local)?.let { it.deletedAt == null } == true
            SyncDocumentKind.NOTEBOOK -> store.notebook(local)?.let { it.deletedAt == null } == true
        }
    }

    /** True when [doc] is live here and left every grant's scope since it was shared: it exports as a scope exit. */
    internal fun exitsScope(doc: WireUuid, scope: Set<WireUuid>): Boolean =
        doc !in scope && isLive(doc) &&
            sql.query("SELECT doc FROM libreta_sync_exits WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value))).isNotEmpty()

    /**
     * Records in the stored scope what an apply changed, so the next capture never takes it for a local scope change
     * (Swift twin `absorbScopeChange` documents why). A received exit leaves its document in the stored scope.
     */
    internal fun absorbScopeChange(before: Set<WireUuid>, after: Set<WireUuid>, applied: SyncManifest) {
        val joined = (after - before).toMutableSet()
        val left = (before - after).toMutableSet()
        left.remove(applied.doc)
        if (applied.kind == SyncHeadKind.EXIT) joined.remove(applied.doc) else joined.add(applied.doc)
        for (doc in joined) {
            sql.execute("INSERT OR IGNORE INTO libreta_sync_scope (doc) VALUES (?)", listOf(SyncSqlValue.Text(doc.value)))
            sql.execute("DELETE FROM libreta_sync_exits WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value)))
            sql.execute("DELETE FROM libreta_sync_detached WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value)))
        }
        for (doc in left) sql.execute("DELETE FROM libreta_sync_scope WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value)))
    }

    /**
     * True when [doc], outside the scope since an exit, was edited here after that exit (RFC «Preserve detached local
     * content and require review of divergent edits on relink»): its edits export as content revisions that stay local
     * instead of another exit equal to the head, so a peer that relinks the document never fast-forwards over them.
     * Swift twin `detachedEdits` documents the rules.
     */
    internal fun detachedEdits(doc: WireUuid, parents: List<WireUuid>): Boolean {
        if (sql.query("SELECT doc FROM libreta_sync_detached WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value))).isNotEmpty()) return true
        val head = parents.firstOrNull() ?: return false
        if (sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_revisions'", emptyList()).isEmpty()) return false
        val engine = SqlSyncStore(sql)
        var base = engine.revision(doc, head) ?: return false
        if (base.kind != SyncHeadKind.EXIT) return false
        var steps = 0
        while (base.kind == SyncHeadKind.EXIT && steps < 64) {
            base = base.parents.firstOrNull()?.let { engine.revision(doc, it) } ?: break
            steps++
        }
        if (base.kind == SyncHeadKind.EXIT || base.kind == SyncHeadKind.DELETE) return false
        val old = engine.manifest(base.digest)?.let { runCatching { SyncManifestCodec.decode(it, null) }.getOrNull() } ?: return false
        val now = exporter.export(doc, head, emptyList(), head, SyncVisibility(emptySet()))
        if (sameContent(old, now) { record(it) }) return false
        sql.execute("INSERT OR IGNORE INTO libreta_sync_detached (doc) VALUES (?)", listOf(SyncSqlValue.Text(doc.value)))
        return true
    }

    internal fun keep(payloads: Map<Sha256Hex, ByteArray>) {
        for ((hash, data) in payloads) {
            sql.execute(
                "INSERT OR IGNORE INTO libreta_sync_objects (hash, payload) VALUES (?, ?)",
                listOf(SyncSqlValue.Text(hash.value), SyncSqlValue.Blob(data)),
            )
        }
    }

    /**
     * Deletes record payloads that no current head, queued plan or open review of the engine references (on enable and
     * after each purge), so content purged after the retention does not survive here. Review inputs keep their own copy
     * in `libreta_sync_review_objects`. A payload collected too early is only fetched again. Swift twin: `collectObjects`.
     */
    fun collectObjects() {
        if (sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_heads'", emptyList()).isEmpty()) return
        val keep = HashSet<String>()
        for (row in sql.query(REFERENCED_MANIFESTS, emptyList())) {
            // A manifest that does not decode keeps everything: never collect on a partial view.
            val bytes = row.blob("bytes") ?: return
            val m = runCatching { SyncManifestCodec.decode(bytes, null) }.getOrNull() ?: return
            m.records.mapTo(keep) { it.hash.value }
        }
        val dead = sql.query("SELECT hash FROM libreta_sync_objects", emptyList()).mapNotNull { it.text("hash") }.filter { it !in keep }
        if (dead.isEmpty()) return
        sql.transaction { for (h in dead) sql.execute("DELETE FROM libreta_sync_objects WHERE hash = ?", listOf(SyncSqlValue.Text(h))) }
    }

    internal fun record(hash: Sha256Hex): ByteArray? =
        sql.query("SELECT payload FROM libreta_sync_objects WHERE hash = ?", listOf(SyncSqlValue.Text(hash.value)))
            .firstOrNull()?.blob("payload")

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val shared = capturedScope ?: currentScope()
        if (exitsScope(doc, shared) && !detachedEdits(doc, parents)) {
            // A scope exit without destination metadata (root null, no records, affected [doc]); the peer keeps its copy.
            val manifest = SyncManifest(
                adapter = 1, app = app, doc = doc, rev = rev, author = author, parents = parents,
                kind = SyncHeadKind.EXIT, root = null, records = emptyList(), affected = listOf(doc), group = null,
            )
            return SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), emptyMap())
        }
        val widened = SyncVisibility(visibility.documents + shared)
        val r = exporter.export(doc, rev, parents, author, widened)
        keep(r.records)
        return r
    }

    override fun readObject(hash: Sha256Hex, offset: Long, length: Int): ByteArray {
        val data = record(hash)
        if (data == null) {
            if (!store.syncHasAsset(hash.value)) throw SyncAdapterException(SyncErrorCode.UNAUTHORIZED, "object")
            RandomAccessFile(store.assetFile(hash.value), "r").use { f ->
                if (offset < 0 || length < 0 || offset > f.length()) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
                val n = minOf(length.toLong(), f.length() - offset).toInt()
                val out = ByteArray(n)
                f.seek(offset)
                f.readFully(out)
                return out
            }
        }
        if (offset < 0 || length < 0 || offset > data.size) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
        return data.copyOfRange(offset.toInt(), minOf(data.size.toLong(), offset + length).toInt())
    }

    override fun holds(hash: Sha256Hex): Boolean =
        record(hash) != null || (store.syncHasAsset(hash.value) && store.assetFile(hash.value).isFile)

    /** Records decode in memory and assets move by rename from staging: only the journal grows. */
    override fun estimateApply(manifest: SyncManifest): SyncApplyCost =
        SyncApplyCost(0, 0, 2 * manifest.records.sumOf { it.bytes })

    private fun withHeld(revision: SyncStagedRevision) =
        SyncStagedRevision(revision.manifest, revision.digest, revision.peer, HeldStaging(revision.staging, this))

    override fun validate(revision: SyncStagedRevision) = applier.validate(withHeld(revision))

    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?): SyncApplyOutcome {
        val staged = withHeld(revision)
        val before = currentScope()
        val outcome = applier.apply(staged)
        if (outcome == SyncApplyOutcome.APPLIED) {
            keep(revision.manifest.records.associate { it.hash to staged.staging.data(it.hash) })
            absorbScopeChange(before, currentScope(), revision.manifest)
        }
        return outcome
    }

    // Review, trash and duplicate links: LibretaSyncReviews. The input is read like validate and apply, over staging plus
    // held records: the engine does not fetch records this device holds.
    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) =
        reviews.storeInput(withHeld(revision), review)

    override fun reviewPreview(review: SyncReviewRecord) = reviews.preview(review)

    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) =
        reviews.resolve(review, choice, fork)

    override fun restore(doc: WireUuid) = reviews.restore(doc)

    /** Deletes a trashed document for good once the engine's retention has passed. */
    override fun purge(doc: WireUuid) {
        reviews.purge(doc)
        collectObjects()
    }

    override fun relink(doc: WireUuid, remote: WireUuid) = reviews.relink(doc, remote)

    companion object {
        const val SCHEMA = "CREATE TABLE IF NOT EXISTS libreta_sync_objects (hash TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL)"
        /** Manifests whose records must stay: current heads, queued plans, both inputs of open reviews (Swift twin). */
        const val REFERENCED_MANIFESTS = """
            SELECT bytes FROM mochila_sync_manifests WHERE digest IN (
                SELECT r.digest FROM mochila_sync_heads h JOIN mochila_sync_revisions r ON r.doc = h.doc AND r.rev = h.rev
                UNION SELECT manifest_hash FROM mochila_sync_plans WHERE state = 'queued'
                UNION SELECT r.digest FROM mochila_sync_reviews v JOIN mochila_sync_revisions r
                    ON r.doc = v.doc AND r.rev IN (v.local_head, v.remote_head) WHERE v.state <> 'resolved')
        """
        const val SCOPE_SCHEMA = "CREATE TABLE IF NOT EXISTS libreta_sync_scope (doc TEXT PRIMARY KEY NOT NULL)"
        const val EXITS_SCHEMA = "CREATE TABLE IF NOT EXISTS libreta_sync_exits (doc TEXT PRIMARY KEY NOT NULL)"
        const val DETACHED_SCHEMA = "CREATE TABLE IF NOT EXISTS libreta_sync_detached (doc TEXT PRIMARY KEY NOT NULL)"

        /** Equal records, the root's placement aside (Swift twin `sameContent`); a root payload no longer held differs. */
        internal fun sameContent(old: SyncManifest, now: SyncExportedRevision, held: (Sha256Hex) -> ByteArray?): Boolean {
            val m = now.manifest
            val root = m.root ?: return false
            if (m.kind == SyncHeadKind.DELETE || old.root != root) return false
            if (old.records.filter { it.id != root } != m.records.filter { it.id != root }) return false
            val a = old.records.firstOrNull { it.id == root } ?: return false
            val b = m.records.firstOrNull { it.id == root } ?: return false
            if (a.hash == b.hash) return true
            fun unplaced(data: ByteArray?): String? {
                val o = data?.let { runCatching { dev.libreta.core.JsonValue.parse(it) }.getOrNull() }?.objectValue ?: return null
                return dev.libreta.core.CanonicalJson.string(dev.libreta.core.JsonValue.Obj(o - "folderId" - "parentId"))
            }
            val x = unplaced(held(a.hash)) ?: return false
            val y = unplaced(now.records[b.hash]) ?: return false
            return x == y
        }

        val SUPPORTED_TYPES: List<String> =
            (SyncStructure.entries.map { it.syncTypeID } + ElementKind.entries.map { it.syncTypeID })
                .sortedWith { a, b -> if (SyncWire.precedes(a, b)) -1 else if (SyncWire.precedes(b, a)) 1 else 0 }
    }
}

/** Staging that falls back to record payloads the library already holds. */
internal class HeldStaging(val inner: SyncStaging, val adapter: LibretaSyncAdapter) : SyncStaging {
    override fun contains(hash: Sha256Hex) = inner.contains(hash) || adapter.record(hash) != null
    override fun data(hash: Sha256Hex): ByteArray =
        if (inner.contains(hash)) inner.data(hash)
        else adapter.record(hash) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "object")
    override fun file(hash: Sha256Hex): File = inner.file(hash)
}
