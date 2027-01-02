package dev.libreta.sync

import dev.libreta.core.ElementKind
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncIncomingAsset
import dev.libreta.core.SyncNotebookImage
import dev.libreta.core.PaperTemplate
import dev.libreta.core.SyncStructure
import dev.libreta.core.folder
import dev.libreta.core.moveFolder
import dev.libreta.core.fromSyncTypeID
import dev.libreta.core.notebook
import dev.libreta.core.syncApplyFolder
import dev.libreta.core.syncApplyNotebook
import dev.libreta.core.syncHasAsset
import dev.libreta.core.syncLiveDocuments
import dev.libreta.core.syncUntracked
import dev.libreta.core.syncStoreIncomingAssets
import dev.libreta.core.syncTypeID
import dev.libreta.core.trashFolder
import dev.libreta.core.trashNotebook
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncAssetRef
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest

/** Unsaved editor state for a notebook (text session or active gesture): apply defers (Swift `LibretaDirtyEditorProbe`). */
fun interface LibretaDirtyEditorProbe {
    fun hasUnsavedEdits(notebookId: String): Boolean
}

/** What one applied revision changed (Swift `LibretaSyncChange`). */
data class LibretaSyncChange(val notebooks: List<String>, val folders: List<String>)

/**
 * Validated apply of received Libreta revisions (M12; Swift `LibretaSyncApplier`). Listeners get a [LibretaSyncChange]
 * after each applied revision: the Android app bridges them to a SharedFlow (data_version does not move for writes on
 * the same connection).
 */
class LibretaSyncApplier(val exporter: LibretaSyncExporter, var probe: LibretaDirtyEditorProbe? = null) {
    val store: LibretaStore get() = exporter.store
    private val ids: LibretaSyncIdMap get() = exporter.ids
    private val listeners = java.util.concurrent.CopyOnWriteArrayList<(LibretaSyncChange) -> Unit>()

    /**
     * The documents a received placement may name for the revision's sender ([LibretaSyncAdapter.pairScope]): a received
     * `parentId`/`folderId` outside it is ignored like a redacted one, so a peer can never move a shared document into a
     * folder it was not given. Null (the applier alone, in tests): every live folder is accepted. Swift twin `scope`.
     */
    @Volatile var scope: ((Sha256Hex) -> Set<WireUuid>)? = null

    fun addListener(listener: (LibretaSyncChange) -> Unit) { listeners += listener }
    fun removeListener(listener: (LibretaSyncChange) -> Unit) { listeners -= listener }

    internal class Decoded(val kind: SyncDocumentKind) {
        var folderTitle: String = ""
        var folderParent: WireUuid? = null
        var notebookJson: JsonValue? = null
        val pages = ArrayList<Pair<WireUuid, JsonValue>>()
        val elements = ArrayList<Triple<WireUuid, WireUuid, JsonValue>>()
        var assets: List<SyncAssetRef> = emptyList()
    }

    private fun fail(path: String) = SyncAdapterException(SyncErrorCode.INVALID_OBJECT, path)

    private fun logicalField(j: JsonValue, key: String, path: String): WireUuid? {
        val v = j[key] ?: throw fail(path)
        if (v.isNull) return null
        return v.stringValue?.let { WireUuid.parse(it) } ?: throw fail(path)
    }

    /**
     * A logical document keeps its kind: a root whose type differs from how this library already maps the document (a
     * folder here received as a notebook, or the reverse) is refused, so one ID never maps in both namespaces.
     */
    internal fun decode(revision: SyncStagedRevision): Decoded {
        val d = decodeRecords(revision)
        exporter.native(revision.manifest.doc)?.let { (kind, _) -> if (kind != d.kind) throw fail("manifest.root") }
        return d
    }

    private fun decodeRecords(revision: SyncStagedRevision): Decoded {
        val m = revision.manifest
        val rootId = m.root
        if (m.app != LibretaSyncExporter.APP || rootId == null) throw fail("manifest.root")
        val byId = HashMap<WireUuid, JsonValue>()
        for ((i, d) in m.records.withIndex()) {
            if (!revision.staging.contains(d.hash)) throw fail("records[$i].hash")
            val bytes = revision.staging.data(d.hash)
            if (bytes.size.toLong() != d.bytes || Sha256Hex.digest(bytes) != d.hash) throw fail("records[$i].hash")
            val json = runCatching { JsonValue.parse(bytes) }.getOrNull()
            if (json == null || json["id"]?.stringValue != d.id.value) throw fail("records[$i]")
            byId[d.id] = json
        }
        val rootDesc = m.records.firstOrNull { it.id == rootId } ?: throw fail("manifest.root")
        val rootJson = byId.getValue(rootId)
        // The record's type must be the one its paper template travels with; a template this build does not know asks for
        // an update.
        fun checkPaper(s: SyncStructure, type: String, paper: JsonValue?, path: String) {
            val raw = paper?.get("template")?.stringValue ?: throw fail(path)
            val t = PaperTemplate.of(raw) ?: throw SyncAdapterException(SyncErrorCode.UNSUPPORTED_TYPE, path)
            if (s.syncTypeID(t) != type) throw fail(path)
        }
        when (SyncStructure.fromSyncTypeID(rootDesc.type)) {
            SyncStructure.FOLDER -> {
                if (m.records.size != 1 || rootJson.objectValue?.keys != setOf("id", "title", "parentId")) throw fail("records")
                return Decoded(SyncDocumentKind.FOLDER).apply {
                    folderTitle = rootJson["title"]?.stringValue ?: throw fail("records.title")
                    folderParent = logicalField(rootJson, "parentId", "records.parentId")
                }
            }
            SyncStructure.NOTEBOOK -> {
                checkPaper(SyncStructure.NOTEBOOK, rootDesc.type, rootJson["defaultPaper"], "records.defaultPaper")
                val d = Decoded(SyncDocumentKind.NOTEBOOK)
                d.notebookJson = rootJson
                logicalField(rootJson, "folderId", "records.folderId")
                rootJson["cover"]?.get("imageAssetId")?.stringValue?.let { a ->
                    if (rootDesc.assets.none { it.hash.value == a }) throw fail("records.cover")
                }
                val pdfs = HashMap<WireUuid, String>()
                for ((i, desc) in m.records.withIndex()) {
                    if (desc.type != SyncStructure.PDF.syncTypeID) continue
                    val j = byId.getValue(desc.id)
                    val h = j["assetHash"]?.stringValue
                    if (j.objectValue?.keys != setOf("id", "assetHash") || h == null ||
                        desc.assets.none { it.hash.value == h && it.mime == "application/pdf" }
                    ) throw fail("records[$i]")
                    pdfs[desc.id] = h
                }
                val pageIds = HashSet<WireUuid>()
                for ((i, desc) in m.records.withIndex()) {
                    val j = byId.getValue(desc.id)
                    when (SyncStructure.fromSyncTypeID(desc.type)) {
                        SyncStructure.NOTEBOOK -> if (desc.id != rootId) throw fail("records[$i].type")
                        SyncStructure.PDF -> {}
                        SyncStructure.PAGE -> {
                            checkPaper(SyncStructure.PAGE, desc.type, j["paper"], "records[$i].paper")
                            if (logicalField(j, "notebookId", "records[$i].notebookId") != rootId || rootId !in desc.refs) {
                                throw fail("records[$i].notebookId")
                            }
                            val bg = j["background"]
                            when (bg?.get("kind")?.stringValue) {
                                "pdf" -> {
                                    val h = bg["assetId"]?.stringValue
                                    if (h == null || desc.refs.none { pdfs[it] == h }) throw fail("records[$i].background")
                                }
                                "image" -> {
                                    val h = bg["assetId"]?.stringValue
                                    if (h == null || desc.assets.none { it.hash.value == h }) throw fail("records[$i].background")
                                }
                            }
                            pageIds += desc.id
                            d.pages += desc.id to j
                        }
                        else -> {
                            val kind = j["kind"]?.stringValue?.let { k -> ElementKind.entries.firstOrNull { it.raw == k } }
                            if (ElementKind.fromSyncTypeID(desc.type) == null || kind?.syncTypeID != desc.type) {
                                throw SyncAdapterException(SyncErrorCode.UNSUPPORTED_TYPE, "records[$i].type")
                            }
                            val page = logicalField(j, "pageId", "records[$i].pageId")
                            if (page == null || page !in desc.refs) throw fail("records[$i].pageId")
                            j["data"]?.get("assetId")?.stringValue?.let { a ->
                                if (desc.assets.none { it.hash.value == a }) throw fail("records[$i].assets")
                            }
                            d.elements += Triple(desc.id, page, j)
                        }
                    }
                }
                if (d.elements.any { it.second !in pageIds }) throw fail("records.pageId")
                d.assets = m.records.flatMap { it.assets }.distinctBy { it.hash }
                for ((i, a) in d.assets.withIndex()) {
                    if (!store.syncHasAsset(a.hash.value) && !revision.staging.contains(a.hash)) throw fail("assets[$i]")
                }
                return d
            }
            else -> throw fail("manifest.root")
        }
    }

    fun validate(revision: SyncStagedRevision) {
        when (revision.manifest.kind) {
            SyncHeadKind.DELETE, SyncHeadKind.EXIT -> {}
            else -> decode(revision)
        }
    }

    private fun native(kind: String, logical: WireUuid): String {
        ids.localId(kind, logical)?.let { return it }
        val n = IdGenerator.make()
        ids.map(kind, n, logical)
        return n
    }

    private val sql get() = exporter.sql

    /**
     * The native parent for a received `parentId`/`folderId` (WIRE.md «Libreta documents»): null is a parent redacted
     * outside the sender's grants, so the local placement stays; the library ID is the root; a live folder this library
     * holds is used as is. A folder that has not arrived yet is never created as a placeholder (it would be captured as
     * a local document and fork the peer's history): the child keeps its placement and waits in
     * `libreta_sync_pending_parents` until that folder's own revision arrives.
     *
     * The applied document is live, so it never stays in a folder that is missing or in the local trash (the trash purge
     * would hard-delete it with that folder): like `restoreNotebook`/`restoreFolder`, it goes to the root and waits for
     * that folder in `libreta_sync_pending_parents`, so a later revival of the folder by a peer adopts it.
     */
    private fun parent(received: WireUuid?, current: String?, kind: SyncDocumentKind, child: String, allowed: Set<WireUuid>?): String? {
        clearWaiting(kind, child)
        if (received == LibretaSyncExporter.LIBRARY_ID) return null
        // A folder this pair does not share is ignored like a redacted parent: the current placement stays.
        val wire = received?.takeUnless { w ->
            allowed != null && w !in allowed && ids.localId(LibretaSyncKind.FOLDER, w) != null
        }
        if (wire != null) {
            ids.localId(LibretaSyncKind.FOLDER, wire)?.let { l ->
                if (store.folder(l)?.let { it.deletedAt == null } == true) {
                    // F-095: concurrent folder moves that would form a cycle: the received move loses here and the current
                    // placement stays, re-exported as a new local revision (Swift twin documents it).
                    if (kind == SyncDocumentKind.FOLDER && (l == child || isInside(l, child))) {
                        markDirty(kind, child)
                        return current
                    }
                    return l
                }
            }
        }
        // Redacted (null) or not live here: the current placement stays when that folder is live; otherwise the root.
        val live = current?.let { store.folder(it) }?.let { it.deletedAt == null } == true
        val waiting = wire ?: if (live) null else current?.let { ids.logicalId(LibretaSyncKind.FOLDER, it) }
        if (waiting != null) {
            sql.execute(
                "INSERT INTO libreta_sync_pending_parents (kind, native_id, parent) VALUES (?, ?, ?)",
                listOf(SyncSqlValue.Text(kind.raw), SyncSqlValue.Text(child), SyncSqlValue.Text(waiting.value)),
            )
        }
        return if (live) current else null
    }

    private fun clearWaiting(kind: SyncDocumentKind, child: String) {
        // On every call, not cached: DDL is transactional, so a table created by an apply that rolled back is gone.
        sql.execute(LibretaSyncExporter.PENDING_SCHEMA, emptyList())
        sql.execute(
            "DELETE FROM libreta_sync_pending_parents WHERE kind = ? AND native_id = ?",
            listOf(SyncSqlValue.Text(kind.raw), SyncSqlValue.Text(child)),
        )
    }

    /** True when the live folder [id] is [folder] or lies below it. */
    private fun isInside(id: String, folder: String): Boolean {
        var current: String? = id
        var steps = 0
        while (current != null && steps < 4096) {
            if (current == folder) return true
            current = store.folder(current)?.parentId
            steps += 1
        }
        return false
    }

    /** Marks a document changed outside the untracked apply, so the next capture exports its local state. */
    private fun markDirty(kind: SyncDocumentKind, local: String) {
        sql.execute(
            """
            INSERT INTO sync_dirty (doc_kind, native_id, generation) VALUES (?, ?, (SELECT value FROM sync_generation) + 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation
            """.trimIndent(),
            listOf(SyncSqlValue.Text(kind.raw), SyncSqlValue.Text(local)),
        )
    }

    /**
     * A received scope exit (RFC «Send a scope exit … Preserve detached local content»): the document stays and is never
     * trashed. When it still sits inside the sender's selection it is detached to the library root; one whose parent
     * already left (the children of an exited folder) keeps its place. Swift twin `detach`.
     */
    private fun detach(doc: WireUuid, allowed: Set<WireUuid>?, notebooks: MutableList<String>, folders: MutableList<String>) {
        val (kind, local) = exporter.native(doc) ?: return
        clearWaiting(kind, local)
        fun shared(parent: String): Boolean =
            allowed == null || ids.logicalId(LibretaSyncKind.FOLDER, parent)?.let { it in allowed } == true
        when (kind) {
            SyncDocumentKind.NOTEBOOK -> {
                val n = store.notebook(local)?.takeIf { it.deletedAt == null } ?: return
                val f = n.folderId ?: return
                if (!shared(f)) return
                place(local, null)
                notebooks += local
            }
            SyncDocumentKind.FOLDER -> {
                val f = store.folder(local)?.takeIf { it.deletedAt == null } ?: return
                val p = f.parentId ?: return
                if (!shared(p)) return
                store.moveFolder(local, null)
                folders += local
            }
        }
    }

    /**
     * Sets only the notebook's folder: its sort key and `updatedAt` are the received ones, so the notebook's export still
     * matches the revision it came from and the placement is not captured as a local edit.
     */
    private fun place(notebook: String, folder: String?) {
        sql.execute(
            "UPDATE notebooks SET folder_id = ? WHERE id = ?",
            listOf(folder?.let { SyncSqlValue.Text(it) } ?: SyncSqlValue.Null, SyncSqlValue.Text(notebook)),
        )
    }

    /**
     * Moves the children that were waiting for the folder [logical] (now live as [folder]) under it. Runs after [parent]
     * in the same apply, so the table exists.
     */
    private fun adoptWaiting(logical: WireUuid, folder: String, notebooks: MutableList<String>, folders: MutableList<String>) {
        val rows = sql.query("SELECT kind, native_id FROM libreta_sync_pending_parents WHERE parent = ?", listOf(SyncSqlValue.Text(logical.value)))
        sql.execute("DELETE FROM libreta_sync_pending_parents WHERE parent = ?", listOf(SyncSqlValue.Text(logical.value)))
        for (r in rows) {
            val id = r.text("native_id") ?: continue
            when (r.text("kind")) {
                SyncDocumentKind.NOTEBOOK.raw -> if (store.notebook(id)?.let { it.deletedAt == null } == true) {
                    place(id, folder)
                    notebooks += id
                }
                SyncDocumentKind.FOLDER.raw -> if (store.folder(id)?.let { it.deletedAt == null } == true) {
                    try {
                        store.moveFolder(id, folder)
                        folders += id
                    } catch (e: LibretaException) {
                        // It would make a cycle: the child keeps its placement.
                        if (e.code != LibretaErrorCode.INVALID) throw e
                    }
                }
            }
        }
    }

    /**
     * A remote folder delete trashes that folder only (RFC «Deletion and restore»): its live children move to its parent
     * (or the root) first, so notebooks and subfolders with concurrent local work, or never shared with the sender, are
     * not trashed with it. Each child the sender deleted arrives as its own `delete` revision, which the engine checks
     * against this device's head (a concurrent edit becomes a review instead).
     */
    private fun trashFolderAlone(id: String, notebooks: MutableList<String>, folders: MutableList<String>) {
        val f = store.folder(id) ?: return
        if (f.deletedAt != null) return
        val target = f.parentId?.takeIf { p -> store.folder(p)?.deletedAt == null }
        val (liveFolders, liveNotebooks) = store.syncLiveDocuments()
        for (n in liveNotebooks) if (n.folderId == id) {
            place(n.id, target)
            notebooks += n.id
        }
        for (c in liveFolders) if (c.parentId == id) {
            store.moveFolder(c.id, target)
            folders += c.id
        }
        store.trashFolder(id)
        folders += id
    }

    private fun translated(j: JsonValue, fields: Map<String, String>): JsonValue {
        val o = LinkedHashMap(j.objectValue ?: return j)
        for ((k, v) in fields) o[k] = JsonValue.Str(v)
        return JsonValue.Obj(o)
    }

    /** One store write that joins the caller's transaction; invalid content throws [SyncAdapterException] and writes nothing. */
    fun apply(revision: SyncStagedRevision): SyncApplyOutcome = apply(revision, unrestricted = false)

    /** [unrestricted]: a placement this device chose itself (a «Conservar ambas» copy), not checked against [scope]. */
    internal fun apply(revision: SyncStagedRevision, unrestricted: Boolean): SyncApplyOutcome {
        val m = revision.manifest
        exporter.native(m.doc)?.let { (kind, local) ->
            if (kind == SyncDocumentKind.NOTEBOOK && probe?.hasUnsavedEdits(local) == true) return SyncApplyOutcome.DEFERRED
        }
        val notebooks = ArrayList<String>()
        val folders = ArrayList<String>()
        val decoded = if (m.kind == SyncHeadKind.DELETE || m.kind == SyncHeadKind.EXIT) null else decode(revision)
        val allowed = if (unrestricted) null else scope?.invoke(revision.peer)
        try {
            // Untracked: the received revision or writes implied by it, never a local edit (Swift twin documents why).
            store.syncUntracked {
                if (m.kind == SyncHeadKind.EXIT) {
                    detach(m.doc, allowed, notebooks, folders)
                    return@syncUntracked
                }
                if (decoded == null) {
                    val (kind, local) = exporter.native(m.doc) ?: return@syncUntracked
                    when (kind) {
                        SyncDocumentKind.FOLDER -> trashFolderAlone(local, notebooks, folders)
                        SyncDocumentKind.NOTEBOOK -> if (store.notebook(local)?.deletedAt == null && store.notebook(local) != null) {
                            store.trashNotebook(local)
                            notebooks += local
                        }
                    }
                    return@syncUntracked
                }
                when (decoded.kind) {
                    SyncDocumentKind.FOLDER -> {
                        val id = native(LibretaSyncKind.FOLDER, m.doc)
                        val parent = parent(decoded.folderParent, store.folder(id)?.parentId, SyncDocumentKind.FOLDER, id, allowed)
                        store.syncApplyFolder(id, decoded.folderTitle, parent)
                        folders += id
                        adoptWaiting(m.doc, id, notebooks, folders)
                    }
                    SyncDocumentKind.NOTEBOOK -> {
                        val nbId = native(LibretaSyncKind.NOTEBOOK, m.doc)
                        val root = decoded.notebookJson!!
                        val folder = parent(
                            root["folderId"]?.stringValue?.let { WireUuid.parse(it) }, store.notebook(nbId)?.folderId,
                            SyncDocumentKind.NOTEBOOK, nbId, allowed,
                        )
                        val nbJson = JsonValue.Obj(
                            LinkedHashMap((translated(root, mapOf("id" to nbId)) as JsonValue.Obj).fields).also {
                                it["folderId"] = folder?.let { f -> JsonValue.Str(f) } ?: JsonValue.Null
                            },
                        )
                        val pageNative = HashMap<WireUuid, String>()
                        val pages = decoded.pages.map { (l, j) ->
                            val n = native(LibretaSyncKind.PAGE, l)
                            pageNative[l] = n
                            translated(j, mapOf("id" to n, "notebookId" to nbId))
                        }
                        val elements = decoded.elements.map { (l, page, j) ->
                            translated(j, mapOf("id" to native(LibretaSyncKind.ELEMENT, l), "pageId" to pageNative.getValue(page)))
                        }
                        val incoming = decoded.assets.filter { !store.syncHasAsset(it.hash.value) }
                            .map { SyncIncomingAsset(it.hash.value, it.mime, revision.staging.file(it.hash)) }
                        store.syncStoreIncomingAssets(incoming)
                        store.syncApplyNotebook(SyncNotebookImage.decode(nbJson, pages, elements))
                        notebooks += nbId
                    }
                }
            }
        } catch (e: SyncAdapterException) {
            throw e
        } catch (e: LibretaException) {
            throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, if (e.code == LibretaErrorCode.INVALID) "content" else "store")
        }
        if (notebooks.isNotEmpty() || folders.isNotEmpty()) {
            val change = LibretaSyncChange(notebooks, folders)
            for (l in listeners) l(change)
        }
        return SyncApplyOutcome.APPLIED
    }
}
