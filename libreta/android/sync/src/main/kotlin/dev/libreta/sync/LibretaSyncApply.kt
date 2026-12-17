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
import dev.libreta.core.SyncStructure
import dev.libreta.core.folder
import dev.libreta.core.fromSyncTypeID
import dev.libreta.core.notebook
import dev.libreta.core.syncApplyFolder
import dev.libreta.core.syncApplyNotebook
import dev.libreta.core.syncHasAsset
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

    internal fun decode(revision: SyncStagedRevision): Decoded {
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
        when (rootDesc.type) {
            SyncStructure.FOLDER.syncTypeID -> {
                if (m.records.size != 1 || rootJson.objectValue?.keys != setOf("id", "title", "parentId")) throw fail("records")
                return Decoded(SyncDocumentKind.FOLDER).apply {
                    folderTitle = rootJson["title"]?.stringValue ?: throw fail("records.title")
                    folderParent = logicalField(rootJson, "parentId", "records.parentId")
                }
            }
            SyncStructure.NOTEBOOK.syncTypeID -> {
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
                    when (desc.type) {
                        SyncStructure.NOTEBOOK.syncTypeID -> if (desc.id != rootId) throw fail("records[$i].type")
                        SyncStructure.PDF.syncTypeID -> {}
                        SyncStructure.PAGE.syncTypeID -> {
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

    /** A folder named before its own revision arrives: a placeholder at the root that its revision fills in later. */
    private fun folderNative(logical: WireUuid): String {
        ids.localId(LibretaSyncKind.FOLDER, logical)?.let { if (store.folder(it) != null) return it }
        val n = native(LibretaSyncKind.FOLDER, logical)
        store.syncApplyFolder(n, "", null)
        return n
    }

    private fun translated(j: JsonValue, fields: Map<String, String>): JsonValue {
        val o = LinkedHashMap(j.objectValue ?: return j)
        for ((k, v) in fields) o[k] = JsonValue.Str(v)
        return JsonValue.Obj(o)
    }

    /** One store write that joins the caller's transaction; invalid content throws [SyncAdapterException] and writes nothing. */
    fun apply(revision: SyncStagedRevision): SyncApplyOutcome {
        val m = revision.manifest
        exporter.native(m.doc)?.let { (kind, local) ->
            if (kind == SyncDocumentKind.NOTEBOOK && probe?.hasUnsavedEdits(local) == true) return SyncApplyOutcome.DEFERRED
        }
        val notebooks = ArrayList<String>()
        val folders = ArrayList<String>()
        val decoded = if (m.kind == SyncHeadKind.DELETE || m.kind == SyncHeadKind.EXIT) null else decode(revision)
        try {
            store.write {
                if (decoded == null) {
                    val (kind, local) = exporter.native(m.doc) ?: return@write
                    when (kind) {
                        SyncDocumentKind.FOLDER -> if (store.folder(local)?.deletedAt == null && store.folder(local) != null) {
                            store.trashFolder(local)
                            folders += local
                        }
                        SyncDocumentKind.NOTEBOOK -> if (store.notebook(local)?.deletedAt == null && store.notebook(local) != null) {
                            store.trashNotebook(local)
                            notebooks += local
                        }
                    }
                    return@write
                }
                when (decoded.kind) {
                    SyncDocumentKind.FOLDER -> {
                        val id = native(LibretaSyncKind.FOLDER, m.doc)
                        val parent = decoded.folderParent?.let { folderNative(it) }
                        store.syncApplyFolder(id, decoded.folderTitle, parent)
                        folders += id
                    }
                    SyncDocumentKind.NOTEBOOK -> {
                        val nbId = native(LibretaSyncKind.NOTEBOOK, m.doc)
                        val fields = hashMapOf("id" to nbId)
                        val root = decoded.notebookJson!!
                        val folder = root["folderId"]?.stringValue?.let { WireUuid.parse(it) }
                        if (folder != null) {
                            fields["folderId"] = folderNative(folder)
                        } else {
                            // A null folder is a parent redacted outside the peer's visibility (WIRE.md «Libreta
                            // documents»): the local placement stays.
                            store.notebook(nbId)?.folderId?.let { fields["folderId"] = it }
                        }
                        val nbJson = translated(root, fields)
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
