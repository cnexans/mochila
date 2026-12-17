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
    /** The logical ID of a native row, allocated and mapped on first use. */
    fun logical(kind: String, local: String): WireUuid {
        ids.logicalId(kind, local)?.let { return it }
        val l = allocator.allocate()
        ids.map(kind, local, l)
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
        f.parentId?.let {
            val l = logical(LibretaSyncKind.FOLDER, it)
            if (visibility?.contains(l) != false) parent = JsonValue.Str(l.value)
        }
        val json = jsonObj("id" to doc.value.json, "title" to f.title.json, "parentId" to parent)
        return listOf(LibretaSyncRecord(doc, SyncStructure.FOLDER.syncTypeID, payload(json), emptyList(), emptyList()))
    }

    internal fun notebookRecords(n: Notebook, doc: WireUuid, visibility: SyncVisibility?): List<LibretaSyncRecord> {
        val records = ArrayList<LibretaSyncRecord>()
        var folder: JsonValue = JsonValue.Null
        n.folderId?.let {
            val l = logical(LibretaSyncKind.FOLDER, it)
            if (visibility?.contains(l) != false) folder = JsonValue.Str(l.value)
        }
        val nbJson = jsonObj(
            "id" to doc.value.json, "title" to n.title.json, "cover" to n.cover.json, "defaultPaper" to n.defaultPaper.json,
            "createdAt" to n.createdAt.json, "updatedAt" to n.updatedAt.json, "sortKey" to n.sortKey.json, "folderId" to folder,
        )
        records += LibretaSyncRecord(
            doc, SyncStructure.NOTEBOOK.syncTypeID, payload(nbJson), emptyList(),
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
            records += LibretaSyncRecord(pl, SyncStructure.PAGE.syncTypeID, payload(pageJson), refs, assets)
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
        val library = logical(LibretaSyncKind.LIBRARY, "library")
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

    /** Live documents under the roots (recursive roots include current descendants), deduplicated and sorted. */
    fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> {
        val (folders, notebooks) = store.syncLiveDocuments()
        val library = logical(LibretaSyncKind.LIBRARY, "library")
        val children = folders.groupBy({ it.parentId }, { it.id })
        val notebooksIn = notebooks.groupBy({ it.folderId }, { it.id })
        val out = HashSet<WireUuid>()
        fun expand(folder: String?) {
            for (n in notebooksIn[folder].orEmpty()) out += logical(LibretaSyncKind.NOTEBOOK, n)
            for (f in children[folder].orEmpty()) {
                out += logical(LibretaSyncKind.FOLDER, f)
                expand(f)
            }
        }
        for (r in roots) {
            if (r.id == library) {
                expand(null)
                continue
            }
            val (kind, local) = native(r.id) ?: continue
            when (kind) {
                SyncDocumentKind.FOLDER -> if (folders.any { it.id == local }) {
                    out += r.id
                    if (r.recursive) expand(local)
                }
                SyncDocumentKind.NOTEBOOK -> if (notebooks.any { it.id == local }) out += r.id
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

        fun pdfRecordId(notebook: WireUuid, hash: String): WireUuid =
            LibretaSyncIdAllocator.derived("libreta.pdf:${notebook.value}:$hash")

        internal fun payload(json: JsonValue): ByteArray = CanonicalJson.bytes(json)
    }
}
