package dev.libreta.sync

import dev.libreta.core.ElementKind
import dev.libreta.core.JsonValue
import dev.libreta.core.fromSyncTypeID
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncIncomingAsset
import dev.libreta.core.SyncStructure
import dev.libreta.core.assetData
import dev.libreta.core.assetFile
import dev.libreta.core.deleteFolderForever
import dev.libreta.core.deleteNotebookForever
import dev.libreta.core.folder
import dev.libreta.core.notebook
import dev.libreta.core.restoreFolder
import dev.libreta.core.restoreNotebook
import dev.libreta.core.syncCreateAdapterTables
import dev.libreta.core.syncHasAsset
import dev.libreta.core.syncPinAssets
import dev.libreta.core.syncStoreIncomingAssets
import dev.libreta.core.syncTypeID
import dev.libreta.core.syncUnpinAssets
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
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStaging
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import java.io.File

/**
 * Durable review, trash and duplicate links for folders and notebooks (twin of LibretaSyncReviews.swift): the document
 * side the Libreta adapter delegates to, inside the engine's transaction.
 */
class LibretaSyncReviews(val applier: LibretaSyncApplier) {
    val exporter: LibretaSyncExporter get() = applier.exporter
    val store: LibretaStore get() = applier.store
    private val sql = LibretaSyncSql(applier.store)

    fun enable() {
        sql.transaction { for (s in SCHEMA) sql.execute(s, emptyList()) }
        store.syncCreateAdapterTables()
    }

    fun storeInput(revision: SyncStagedRevision, review: SyncReviewRecord) {
        enable()
        applier.validate(revision)
        val m = revision.manifest
        val manifestBytes = if (revision.staging.contains(revision.digest)) revision.staging.data(revision.digest) else SyncManifestCodec.encode(m)
        if (Sha256Hex.digest(manifestBytes) != revision.digest) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "manifest")
        sql.transaction {
            val assets = m.records.flatMap { it.assets }.distinctBy { it.hash }
            val incoming = assets.filter { !store.syncHasAsset(it.hash.value) }.map { SyncIncomingAsset(it.hash.value, it.mime, revision.staging.file(it.hash)) }
            try {
                store.syncStoreIncomingAssets(incoming)
            } catch (_: LibretaException) {
                throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "assets")
            }
            sql.execute(
                "INSERT OR REPLACE INTO libreta_sync_reviews (review, doc, remote_head, manifest) VALUES (?, ?, ?, ?)",
                listOf(text(review.id.value), text(review.doc.value), text(review.remoteHead.value), SyncSqlValue.Blob(manifestBytes)),
            )
            for (r in m.records) {
                sql.execute(
                    "INSERT OR REPLACE INTO libreta_sync_review_objects (review, hash, data) VALUES (?, ?, ?)",
                    listOf(text(review.id.value), text(r.hash.value), SyncSqlValue.Blob(revision.staging.data(r.hash))),
                )
            }
            val pins = assets.map { it.hash.value }.toSortedSet()
            if (exporter.native(review.doc) != null) {
                val local = exporter.export(review.doc, review.localHead, emptyList(), review.localHead, null)
                pins.addAll(local.manifest.records.flatMap { it.assets }.map { it.hash.value })
            }
            store.syncPinAssets(pins.toList(), pinReason(review.id))
        }
    }

    /** The stored remote input with a staging over its payloads and the library's assets. */
    fun remoteInput(review: WireUuid): SyncStagedRevision? {
        enable()
        val row = sql.query("SELECT manifest FROM libreta_sync_reviews WHERE review = ?", listOf(text(review.value))).firstOrNull() ?: return null
        val bytes = (row.values.first() as SyncSqlValue.Blob).value
        val objects = HashMap<Sha256Hex, ByteArray>()
        for (r in sql.query("SELECT hash, data FROM libreta_sync_review_objects WHERE review = ?", listOf(text(review.value)))) {
            val h = Sha256Hex.parse((r.values[0] as SyncSqlValue.Text).value) ?: continue
            objects[h] = (r.values[1] as SyncSqlValue.Blob).value
        }
        return SyncStagedRevision(SyncManifestCodec.decode(bytes, null), Sha256Hex.digest(bytes), Sha256Hex("0".repeat(64)), LibretaHeldStaging(store, objects))
    }

    fun preview(review: SyncReviewRecord): SyncReviewPreview {
        var title = title(review.doc)
        val native = exporter.native(review.doc)
        var localEditedAt: Long? = null
        var remoteEditedAt: Long? = null
        val localSummary = if (native != null && isLive(native)) {
            val local = exporter.export(review.doc, review.localHead, emptyList(), review.localHead, null)
            localEditedAt = editedAt(local.manifest) { local.records[it] }
            summary(local.manifest) { local.records[it] }
        } else {
            "Eliminado en este dispositivo"
        }
        val input = remoteInput(review.id)
        val remoteSummary = when {
            input == null -> "Esperando la otra versión"
            // A scope exit keeps the document on both devices (RFC «Preserve detached local content»).
            input.manifest.kind == SyncHeadKind.EXIT -> "Ya no se comparte desde el otro dispositivo"
            input.manifest.kind == SyncHeadKind.DELETE -> "Eliminado en el otro dispositivo"
            else -> {
                val m = input.manifest
                if (title == null) {
                    m.records.firstOrNull { it.id == m.root }?.let { d ->
                        title = runCatching { JsonValue.parse(input.staging.data(d.hash))["title"]?.stringValue }.getOrNull()
                    }
                }
                remoteEditedAt = editedAt(m) { runCatching { input.staging.data(it) }.getOrNull() }
                summary(m) { runCatching { input.staging.data(it) }.getOrNull() }
            }
        }
        return SyncReviewPreview(title ?: "Cuaderno", localSummary, remoteSummary, localEditedAt, remoteEditedAt)
    }

    /**
     * The latest `updatedAt` (ms) of the version's notebook and page records: the edit time each preview card shows
     * («Hoy, 14:32»), so the two versions can be told apart. Swift twin: `LibretaSyncReviews.editedAt`.
     */
    internal fun editedAt(m: SyncManifest, data: (dev.mochila.sync.Sha256Hex) -> ByteArray?): Long? {
        val types = setOf(SyncStructure.NOTEBOOK, SyncStructure.PAGE)
        return m.records.filter { SyncStructure.fromSyncTypeID(it.type) in types }.mapNotNull { d ->
            data(d.hash)?.let { runCatching { JsonValue.parse(it)["updatedAt"]?.longValue }.getOrNull() }
        }.maxOrNull()
    }

    private fun title(doc: WireUuid): String? {
        val (kind, local) = exporter.native(doc) ?: return null
        return when (kind) {
            SyncDocumentKind.FOLDER -> store.folder(local)?.title
            SyncDocumentKind.NOTEBOOK -> store.notebook(local)?.title
        }
    }

    private fun isLive(native: Pair<SyncDocumentKind, String>): Boolean = when (native.first) {
        SyncDocumentKind.FOLDER -> store.folder(native.second)?.let { it.deletedAt == null } ?: false
        SyncDocumentKind.NOTEBOOK -> store.notebook(native.second)?.let { it.deletedAt == null } ?: false
    }

    fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) {
        val input = remoteInput(review.id) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "review")
        when (choice) {
            SyncReviewChoice.KEEP_LOCAL -> Unit
            SyncReviewChoice.KEEP_REMOTE ->
                if (applier.apply(input) != SyncApplyOutcome.APPLIED) throw SyncAdapterException(SyncErrorCode.STALE_BASE, "review.editing")
            SyncReviewChoice.KEEP_BOTH -> {
                if (fork == null) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "review.fork")
                if (input.manifest.kind == SyncHeadKind.DELETE || input.manifest.kind == SyncHeadKind.EXIT) {
                    throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "review.choice")
                }
                // Placed beside the original (WIRE «Review storage» 2): trusted, not checked against the sender's scope.
                if (exporter.native(fork) == null && applier.apply(forked(input, fork), unrestricted = true) != SyncApplyOutcome.APPLIED) {
                    throw SyncAdapterException(SyncErrorCode.STALE_BASE, "review.editing")
                }
            }
        }
        store.syncUnpinAssets(pinReason(review.id))
    }

    /** The received document as a new document [fork] with derived page and element IDs and recomputed PDF records. */
    internal fun forked(input: SyncStagedRevision, fork: WireUuid): SyncStagedRevision {
        val m = input.manifest
        fun derived(kind: String, id: WireUuid) = SyncDerivedId.uuid("fork-$kind:$fork:$id")
        val json = HashMap<WireUuid, Map<String, JsonValue>>()
        val newId = HashMap<WireUuid, WireUuid>()
        for (d in m.records) {
            val o = JsonValue.parse(input.staging.data(d.hash)).objectValue ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "records")
            json[d.id] = o
            newId[d.id] = when (SyncStructure.fromSyncTypeID(d.type)) {
                SyncStructure.FOLDER, SyncStructure.NOTEBOOK -> fork
                SyncStructure.PDF -> LibretaSyncExporter.pdfRecordId(
                    fork, o["assetHash"]?.stringValue ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "records"),
                )
                SyncStructure.PAGE -> derived("page", d.id)
                else -> derived("element", d.id)
            }
        }
        // WIRE «Review storage» 2: the copy goes in the same folder as the original here (Swift twin).
        val placement = originalParent(m.doc)
        val records = m.records.map { d ->
            val o = LinkedHashMap(json.getValue(d.id))
            o["id"] = JsonValue.Str(newId.getValue(d.id).value)
            if (placement != null && d.id == m.root) {
                if (SyncStructure.fromSyncTypeID(d.type) == SyncStructure.NOTEBOOK) o["folderId"] = JsonValue.Str(placement.value)
                if (d.type == SyncStructure.FOLDER.syncTypeID) o["parentId"] = JsonValue.Str(placement.value)
            }
            if (SyncStructure.fromSyncTypeID(d.type) == SyncStructure.PAGE) o["notebookId"] = JsonValue.Str(fork.value)
            o["pageId"]?.stringValue?.let { WireUuid.parse(it) }?.let { p -> newId[p]?.let { o["pageId"] = JsonValue.Str(it.value) } }
            LibretaSyncRecord(newId.getValue(d.id), d.type, LibretaSyncExporter.payload(JsonValue.Obj(o)), d.refs.map { newId[it] ?: it }, d.assets)
        }
        val staging = LibretaHeldStaging(store, HashMap())
        for (r in records) staging.objects[Sha256Hex.digest(r.payload)] = r.payload
        val manifest = SyncManifest(
            v = 1, adapter = 1, app = LibretaSyncExporter.APP, doc = fork, rev = derived("rev", m.rev), author = m.author, parents = emptyList(),
            kind = SyncHeadKind.UPDATE, root = fork, records = records.sortedBy { it.id }.map { it.descriptor }, affected = emptyList(), group = null,
        )
        val bytes = SyncManifestCodec.encode(manifest)
        return SyncStagedRevision(manifest, Sha256Hex.digest(bytes), input.peer, staging)
    }

    /** The logical parent of the original document here (the library ID at the root), null when it is not held. */
    internal fun originalParent(doc: WireUuid): WireUuid? {
        val (kind, local) = exporter.native(doc) ?: return null
        val parent = when (kind) {
            SyncDocumentKind.NOTEBOOK -> (store.notebook(local) ?: return null).folderId
            SyncDocumentKind.FOLDER -> (store.folder(local) ?: return null).parentId
        }
        return parent?.let { exporter.logical(LibretaSyncKind.FOLDER, it) } ?: LibretaSyncExporter.LIBRARY_ID
    }

    // Trash (M27)

    /** Restores a trashed folder or notebook with what was trashed with it; a live document needs nothing. */
    fun restore(doc: WireUuid) {
        val (kind, local) = exporter.native(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "restore.doc")
        when (kind) {
            SyncDocumentKind.FOLDER -> {
                val f = store.folder(local) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "restore.doc")
                if (f.deletedAt != null) store.restoreFolder(local)
            }
            SyncDocumentKind.NOTEBOOK -> {
                val n = store.notebook(local) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "restore.doc")
                if (n.deletedAt != null) store.restoreNotebook(local)
            }
        }
    }

    /** Deletes a trashed document for good after the retention; gone or restored documents need nothing. */
    fun purge(doc: WireUuid) {
        val (kind, local) = exporter.native(doc) ?: return
        when (kind) {
            SyncDocumentKind.FOLDER -> if (store.folder(local)?.deletedAt != null) store.deleteFolderForever(local)
            SyncDocumentKind.NOTEBOOK -> if (store.notebook(local)?.deletedAt != null) store.deleteNotebookForever(local)
        }
    }

    // Duplicate link

    fun relink(doc: WireUuid, remote: WireUuid) {
        val (kind, local) = exporter.native(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "relink.doc")
        if (exporter.native(remote) != null) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "relink.remote")
        val namespace = if (kind == SyncDocumentKind.FOLDER) LibretaSyncKind.FOLDER else LibretaSyncKind.NOTEBOOK
        val ids = exporter.ids
        if (ids is SyncStoreIdMap) {
            ids.store.sql.execute(
                "UPDATE mochila_sync_mappings SET logical = ? WHERE namespace = ? AND local_id = ?",
                listOf(text(remote.value), text(namespace), text(local)),
            )
        } else {
            ids.map(namespace, local, remote)
        }
    }

    companion object {
        val SCHEMA = listOf(
            "CREATE TABLE IF NOT EXISTS libreta_sync_reviews (\n    review TEXT PRIMARY KEY,\n    doc TEXT NOT NULL,\n    remote_head TEXT NOT NULL,\n    manifest BLOB NOT NULL\n)",
            "CREATE TABLE IF NOT EXISTS libreta_sync_review_objects (\n    review TEXT NOT NULL,\n    hash TEXT NOT NULL,\n    data BLOB NOT NULL,\n    PRIMARY KEY (review, hash)\n)",
        )

        fun pinReason(review: WireUuid) = "review:$review"

        private fun text(s: String) = SyncSqlValue.Text(s)

        /**
         * «3 páginas, 7 elementos · «Teorema 1: ida y vuelta»»: counts plus an excerpt of the latest edited text, so two
         * versions with the same page count can be told apart (review fix 3). Swift twin: `LibretaSyncReviews.summary`.
         */
        internal fun summary(m: SyncManifest, data: (Sha256Hex) -> ByteArray?): String {
            if (m.records.any { it.type == SyncStructure.FOLDER.syncTypeID }) return "Carpeta"
            val pages = m.records.count { SyncStructure.fromSyncTypeID(it.type) == SyncStructure.PAGE }
            val elements = m.records.filter { ElementKind.fromSyncTypeID(it.type) != null }
            var out = "$pages ${if (pages == 1) "página" else "páginas"}, ${elements.size} ${if (elements.size == 1) "elemento" else "elementos"}"
            val latest = elements.filter { it.type == ElementKind.TEXT.syncTypeID }.mapNotNull { d ->
                val j = data(d.hash)?.let { runCatching { JsonValue.parse(it) }.getOrNull() } ?: return@mapNotNull null
                val md = j["data"]?.get("markdown")?.stringValue ?: return@mapNotNull null
                Triple(j["updatedAt"]?.longValue ?: 0L, d.id.value, md)
            }.maxWithOrNull(compareBy<Triple<Long, String, String>> { it.first }.thenBy { it.second })
            latest?.let { excerpt(it.third) }?.let { out += " · «$it»" }
            return out
        }

        /** One line of at most 40 characters, without Markdown marks; null when nothing is left. */
        internal fun excerpt(markdown: String): String? {
            val marks = setOf('*', '_', '#', '`', '>', '~', '[', ']')
            val line = markdown.filterNot { it in marks }.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
            if (line.isEmpty()) return null
            return if (line.length > 40) line.take(39) + "…" else line
        }
    }
}

/** Staging over stored review payloads and the library's assets (twin of LibretaHeldStaging). */
class LibretaHeldStaging(val store: LibretaStore, internal val objects: HashMap<Sha256Hex, ByteArray>) : SyncStaging {
    override fun contains(hash: Sha256Hex) = objects.containsKey(hash) || store.syncHasAsset(hash.value)
    override fun data(hash: Sha256Hex): ByteArray = objects[hash]
        ?: if (store.syncHasAsset(hash.value)) store.assetData(hash.value) else throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "held")
    override fun file(hash: Sha256Hex): File {
        if (!store.syncHasAsset(hash.value)) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "held")
        return store.assetFile(hash.value)
    }
}
