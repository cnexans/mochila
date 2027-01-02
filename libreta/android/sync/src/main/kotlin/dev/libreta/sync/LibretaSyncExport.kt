package dev.libreta.sync

import dev.libreta.core.CanonicalJson
import dev.libreta.core.Folder
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaStore
import dev.libreta.core.Notebook
import dev.libreta.core.PageBackground
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncStructure
import dev.libreta.core.elements
import dev.libreta.core.folder
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import dev.libreta.core.notebook
import dev.libreta.core.pages
import dev.libreta.core.requireAsset
import dev.libreta.core.syncChanges
import dev.libreta.core.syncAllDocuments
import dev.libreta.core.syncLiveDocuments
import dev.libreta.core.syncNotebookBytes
import dev.libreta.core.syncTypeID
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncAssetRef
import dev.mochila.sync.SyncChangeFeed
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncRecordDescriptor
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest

/** One record of an exported document before it becomes a manifest descriptor. */
internal class LibretaSyncRecord(
    val id: WireUuid,
    val type: String,
    val payload: ByteArray,
    val refs: List<WireUuid>,
    val assets: List<SyncAssetRef>,
) {
    val descriptor: SyncRecordDescriptor
        get() = SyncRecordDescriptor(
            id, type, Sha256Hex.digest(payload), payload.size.toLong(), refs.distinct().sorted(),
            assets.distinctBy { it.hash }.sortedBy { it.hash },
        )
}

/**
 * Export of Libreta folders and notebooks as WIRE manifests (WIRE.md «Libreta documents»). Swift twin:
 * `LibretaSyncExporter` in the LibretaSync target; both produce the same bytes (conformance/sync/library.expected.json).
 */
class LibretaSyncExporter(
    val store: LibretaStore,
    val ids: LibretaSyncIdMap,
    val allocator: LibretaSyncIdAllocator = LibretaSyncIdAllocator.random,
) {
    internal val sql = LibretaSyncSql(store)

    private fun hasWaitingTable(): Boolean =
        sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'libreta_sync_pending_parents'", emptyList()).isNotEmpty()

    /** The folder a received document waits for, if any: its export names that folder, not the placement it waits at. */
    internal fun waitingParent(kind: SyncDocumentKind, local: String): WireUuid? {
        if (!hasWaitingTable()) return null
        return sql.query(
            "SELECT parent FROM libreta_sync_pending_parents WHERE kind = ? AND native_id = ?",
            listOf(SyncSqlValue.Text(kind.raw), SyncSqlValue.Text(local)),
        ).firstOrNull()?.text("parent")?.let(WireUuid::parse)
    }

    /**
     * Received documents waiting for a folder that has not arrived ([LibretaSyncApplier]), by that folder's logical ID.
     * A grant on the folder covers them already, so the folder's revision is accepted where they wait.
     */
    internal fun waiting(): Map<WireUuid, List<Pair<SyncDocumentKind, String>>> {
        if (!hasWaitingTable()) return emptyMap()
        val out = HashMap<WireUuid, MutableList<Pair<SyncDocumentKind, String>>>()
        for (r in sql.query("SELECT kind, native_id, parent FROM libreta_sync_pending_parents", emptyList())) {
            val kind = SyncDocumentKind.entries.firstOrNull { it.raw == r.text("kind") } ?: continue
            val id = r.text("native_id") ?: continue
            val parent = r.text("parent")?.let(WireUuid::parse) ?: continue
            out.getOrPut(parent) { ArrayList() } += kind to id
        }
        return out
    }

    /**
     * The logical ID of a native row, allocated and mapped on first use. A round and the UI («Qué sincronizar») can
     * both meet a new folder or notebook at once: when another caller mapped it between the lookup and the insert, its
     * mapping wins (fix round 3: the loser's MAPPING_CONFLICT failed «Editar» or the round).
     */
    fun logical(kind: String, local: String): WireUuid {
        ids.logicalId(kind, local)?.let { return it }
        val l = allocator.allocate()
        try {
            ids.map(kind, local, l)
        } catch (e: Exception) {
            ids.logicalId(kind, local)?.let { return it }
            throw e
        }
        return l
    }

    fun logical(kind: SyncDocumentKind, local: String): WireUuid =
        logical(if (kind == SyncDocumentKind.FOLDER) LibretaSyncKind.FOLDER else LibretaSyncKind.NOTEBOOK, local)

    /** The native document behind a logical document ID, if it was ever mapped. */
    fun native(doc: WireUuid): Pair<SyncDocumentKind, String>? {
        ids.localId(LibretaSyncKind.FOLDER, doc)?.let { return SyncDocumentKind.FOLDER to it }
        ids.localId(LibretaSyncKind.NOTEBOOK, doc)?.let { return SyncDocumentKind.NOTEBOOK to it }
        return null
    }

    private fun assetRef(id: String): SyncAssetRef {
        val a = store.requireAsset(id)
        val hash = Sha256Hex.parse(a.id) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "asset")
        return SyncAssetRef(hash, a.byteSize, a.mime)
    }

    // MARK: Records

    internal fun folderRecords(f: Folder, doc: WireUuid, visibility: SyncVisibility?): List<LibretaSyncRecord> {
        var parent: JsonValue = JsonValue.Null
        // A waiting parent came from the peer's own revision: always named (Swift twin documents it).
        val waiting = waitingParent(SyncDocumentKind.FOLDER, f.id)
        val p = waiting ?: f.parentId?.let { logical(LibretaSyncKind.FOLDER, it) } ?: LIBRARY_ID
        if (waiting != null || visibility?.contains(p) != false) parent = JsonValue.Str(p.value)
        val json = jsonObj("id" to doc.value.json, "title" to f.title.json, "parentId" to parent)
        return listOf(LibretaSyncRecord(doc, SyncStructure.FOLDER.syncTypeID, payload(json), emptyList(), emptyList()))
    }

    internal fun notebookRecords(n: Notebook, doc: WireUuid, visibility: SyncVisibility?): List<LibretaSyncRecord> {
        val records = ArrayList<LibretaSyncRecord>()
        var folder: JsonValue = JsonValue.Null
        val waiting = waitingParent(SyncDocumentKind.NOTEBOOK, n.id)
        val f = waiting ?: n.folderId?.let { logical(LibretaSyncKind.FOLDER, it) } ?: LIBRARY_ID
        if (waiting != null || visibility?.contains(f) != false) folder = JsonValue.Str(f.value)
        val nbJson = jsonObj(
            "id" to doc.value.json, "title" to n.title.json, "cover" to n.cover.json, "defaultPaper" to n.defaultPaper.json,
            "createdAt" to n.createdAt.json, "updatedAt" to n.updatedAt.json, "sortKey" to n.sortKey.json, "folderId" to folder,
        )
        records += LibretaSyncRecord(
            doc, SyncStructure.NOTEBOOK.syncTypeID(n.defaultPaper.template), payload(nbJson), emptyList(),
            n.cover.imageAssetId?.let { listOf(assetRef(it)) } ?: emptyList(),
        )
        val pdfs = HashMap<String, WireUuid>()
        for (p in store.pages(n.id)) {
            val pl = logical(LibretaSyncKind.PAGE, p.id)
            val refs = arrayListOf(doc)
            val assets = ArrayList<SyncAssetRef>()
            when (val bg = p.background) {
                PageBackground.None -> {}
                is PageBackground.Pdf -> {
                    val rid = pdfRecordId(doc, bg.assetId)
                    if (pdfs[bg.assetId] == null) {
                        pdfs[bg.assetId] = rid
                        val json = jsonObj("id" to rid.value.json, "assetHash" to bg.assetId.json)
                        records += LibretaSyncRecord(rid, SyncStructure.PDF.syncTypeID, payload(json), emptyList(), listOf(assetRef(bg.assetId)))
                    }
                    refs += rid
                }
                is PageBackground.Image -> assets += assetRef(bg.assetId)
            }
            val pageJson = jsonObj(
                "id" to pl.value.json, "notebookId" to doc.value.json, "sortKey" to p.sortKey.json, "paper" to p.paper.json,
                "background" to p.background.json, "bookmarked" to p.bookmarked.json, "createdAt" to p.createdAt.json,
                "updatedAt" to p.updatedAt.json,
            )
            records += LibretaSyncRecord(pl, SyncStructure.PAGE.syncTypeID(p.paper.template), payload(pageJson), refs, assets)
            for (e in store.elements(p.id)) {
                val el = logical(LibretaSyncKind.ELEMENT, e.id)
                val o = LinkedHashMap((e.copy(content = e.content.keepingGrain(e.id)).json as JsonValue.Obj).fields)
                o["id"] = el.value.json
                o["pageId"] = pl.value.json
                records += LibretaSyncRecord(
                    el, e.kind.syncTypeID, payload(JsonValue.Obj(o)), listOf(pl),
                    e.content.assetId?.let { listOf(assetRef(it)) } ?: emptyList(),
                )
            }
        }
        return records
    }

    // MARK: Export

    /** Exports [doc] at the store's current state (one read transaction). [visibility] null = everything visible. */
    fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility?): SyncExportedRevision {
        val (kind, local) = native(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "doc")
        val records: List<LibretaSyncRecord>? = store.read {
            when (kind) {
                SyncDocumentKind.FOLDER -> store.folder(local)?.takeIf { it.deletedAt == null }?.let { folderRecords(it, doc, visibility) }
                SyncDocumentKind.NOTEBOOK -> store.notebook(local)?.takeIf { it.deletedAt == null }?.let { notebookRecords(it, doc, visibility) }
            }
        }
        val payloads = LinkedHashMap<Sha256Hex, ByteArray>()
        val manifest = if (records != null) {
            val sorted = records.sortedBy { it.id }
            for (r in sorted) payloads[Sha256Hex.digest(r.payload)] = r.payload
            SyncManifest(
                app = APP, doc = doc, rev = rev, author = author, parents = parents, kind = SyncHeadKind.UPDATE, root = doc,
                records = sorted.map { it.descriptor }, affected = emptyList(), group = null,
            )
        } else {
            SyncManifest(
                app = APP, doc = doc, rev = rev, author = author, parents = parents, kind = SyncHeadKind.DELETE, root = null,
                records = emptyList(), affected = listOf(doc), group = null,
            )
        }
        return SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), payloads)
    }

    // MARK: Enumeration

    /** The library root plus every live folder and notebook, for ROOTS and the selection UI. */
    fun roots(): List<SyncRoot> {
        val (folders, notebooks) = store.syncLiveDocuments()
        val library = LIBRARY_ID
        val out = ArrayList<SyncRoot>()
        var total = 0L
        for (f in folders) {
            out += SyncRoot(
                logical(LibretaSyncKind.FOLDER, f.id), SyncRootKind.FOLDER, f.title,
                f.parentId?.let { logical(LibretaSyncKind.FOLDER, it) } ?: library, 0,
            )
        }
        for (n in notebooks) {
            val bytes = store.syncNotebookBytes(n.id)
            total += bytes
            out += SyncRoot(
                logical(LibretaSyncKind.NOTEBOOK, n.id), SyncRootKind.DOCUMENT, n.title,
                n.folderId?.let { logical(LibretaSyncKind.FOLDER, it) } ?: library, bytes,
            )
        }
        return listOf(SyncRoot(library, SyncRootKind.LIBRARY, "Biblioteca", null, total)) + out
    }

    /**
     * Documents under the roots (recursive roots include current descendants), deduplicated and sorted. Trashed documents
     * that were already synced stay covered, so their deletes reach the peer and the peer's revisions for them are
     * compared instead of refused.
     */
    fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> {
        val (folders, notebooks) = store.syncAllDocuments()
        val library = LIBRARY_ID
        val children = folders.groupBy { it.parentId }
        val notebooksIn = notebooks.groupBy { it.folderId }
        val waiting = waiting()
        val folderById = folders.associateBy { it.id }
        val notebookById = notebooks.associateBy { it.id }
        val out = HashSet<WireUuid>()
        fun add(kind: String, local: String, live: Boolean) {
            if (live) out += logical(kind, local) else ids.logicalId(kind, local)?.let { out += it }
        }
        val expanded = HashSet<String?>()
        lateinit var expandWaiting: (WireUuid) -> Unit
        fun expand(folder: String?) {
            if (!expanded.add(folder)) return
            for (n in notebooksIn[folder].orEmpty()) add(LibretaSyncKind.NOTEBOOK, n.id, n.deletedAt == null)
            for (f in children[folder].orEmpty()) {
                add(LibretaSyncKind.FOLDER, f.id, f.deletedAt == null)
                expand(f.id)
            }
            if (folder != null) ids.logicalId(LibretaSyncKind.FOLDER, folder)?.let { expandWaiting(it) }
        }
        expandWaiting = { parent ->
            for ((kind, id) in waiting[parent].orEmpty()) {
                when (kind) {
                    SyncDocumentKind.NOTEBOOK -> notebookById[id]?.let { add(LibretaSyncKind.NOTEBOOK, id, it.deletedAt == null) }
                    SyncDocumentKind.FOLDER -> folderById[id]?.let {
                        add(LibretaSyncKind.FOLDER, id, it.deletedAt == null)
                        expand(id)
                    }
                }
            }
        }
        for (r in roots) {
            if (r.id == library) {
                expand(null)
                continue
            }
            val native = native(r.id)
            if (native == null) {
                // A folder that has not arrived yet: what already waits for it.
                if (r.recursive) expandWaiting(r.id)
                continue
            }
            val (kind, local) = native
            when (kind) {
                SyncDocumentKind.FOLDER -> if (folderById.containsKey(local)) {
                    out += r.id
                    if (r.recursive) expand(local)
                }
                SyncDocumentKind.NOTEBOOK -> if (notebookById.containsKey(local)) out += r.id
            }
        }
        return out.sorted()
    }

    /** Logical documents changed after [generation] (deletions included). */
    fun changes(since: Long): SyncChangeFeed {
        val c = store.syncChanges(since)
        return SyncChangeFeed(c.generation, c.documents.map { logical(it.kind, it.nativeId) }.distinct().sorted())
    }

    companion object {
        const val APP = "libreta"

        /**
         * The library's logical ID, the same on every device (RFC «Library scope unions both libraries»): a peer's
         * library root names this library too. As a `parentId` or `folderId` it means «at the library root», sent only
         * when the library is visible; null stays «parent redacted» (WIRE.md «Libreta documents»).
         */
        val LIBRARY_ID: WireUuid = LibretaSyncIdAllocator.derived("libreta.library")

        const val PENDING_SCHEMA = """CREATE TABLE IF NOT EXISTS libreta_sync_pending_parents (
            kind TEXT NOT NULL, native_id TEXT NOT NULL, parent TEXT NOT NULL, PRIMARY KEY (kind, native_id))"""

        fun pdfRecordId(notebook: WireUuid, hash: String): WireUuid =
            LibretaSyncIdAllocator.derived("libreta.pdf:${notebook.value}:$hash")

        internal fun payload(json: JsonValue): ByteArray = CanonicalJson.bytes(json)
    }
}
