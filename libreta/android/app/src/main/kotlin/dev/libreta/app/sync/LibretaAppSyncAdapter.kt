@file:OptIn(dev.libreta.core.LibretaSyncApi::class, dev.libreta.core.LibretaInternalApi::class)

package dev.libreta.app.sync

import dev.libreta.core.ElementKind
import dev.libreta.core.LibretaStore
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncStructure
import dev.libreta.core.asset
import dev.libreta.core.assetData
import dev.libreta.core.assetFile
import dev.libreta.core.enableSyncTracking
import dev.libreta.core.folder
import dev.libreta.core.notebook
import dev.libreta.core.restoreFolder
import dev.libreta.core.restoreNotebook
import dev.libreta.core.syncGeneration
import dev.libreta.core.syncLiveDocuments
import dev.libreta.core.syncTypeID
import dev.libreta.sync.LibretaDirtyEditorProbe
import dev.libreta.sync.LibretaSyncApplier
import dev.libreta.sync.LibretaSyncChange
import dev.libreta.sync.LibretaSyncExporter
import dev.libreta.sync.LibretaSyncKind
import dev.libreta.sync.SyncStoreIdMap
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapter
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyCost
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncChangeFeed
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncNotImplemented
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStore
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.SyncWire
import dev.mochila.sync.WireUuid

/**
 * The app's [SyncAdapter] for Libreta, composed from the `dev.libreta:sync` exporter and applier (WIRE.md «Libreta
 * documents»). Record payloads are served from the exports of this process; a miss re-exports the live documents
 * once (the engine then serves the current bytes or the plan fails and the next round re-plans). Review inputs and
 * resolution are not wired yet (as in LienzoSyncAdapter). If `dev.libreta:sync` grows its own adapter, this file
 * becomes a one-line factory.
 */
class LibretaAppSyncAdapter(val library: LibretaStore, syncStore: SyncStore, probe: LibretaDirtyEditorProbe? = null) : SyncAdapter {
    val exporter = LibretaSyncExporter(library, SyncStoreIdMap(syncStore))
    val applier = LibretaSyncApplier(exporter, probe)
    private val payloads = object : LinkedHashMap<Sha256Hex, ByteArray>(256, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Sha256Hex, ByteArray>?) = size > MAX_CACHED
    }

    /** Turns change capture on and creates the adapter tables (on consent; never at migration time). */
    fun enable() = library.enableSyncTracking()

    fun addListener(listener: (LibretaSyncChange) -> Unit) = applier.addListener(listener)

    override val app: String get() = LibretaSyncExporter.APP
    override val adapterVersion: Long get() = 1
    override val supportedTypes: List<String> get() = SUPPORTED_TYPES

    override fun roots(): List<SyncRoot> = exporter.roots()
    override fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> = exporter.documents(roots)

    override fun title(doc: WireUuid): String? = exporter.native(doc)?.let { (kind, id) ->
        when (kind) {
            SyncDocumentKind.FOLDER -> library.folder(id)?.title
            SyncDocumentKind.NOTEBOOK -> library.notebook(id)?.title
        }
    }

    override fun generation(): Long = library.syncGeneration()
    override fun changes(since: Long): SyncChangeFeed = exporter.changes(since)

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision =
        exporter.export(doc, rev, parents, author, visibility).also { e -> synchronized(payloads) { payloads.putAll(e.records) } }

    private fun cached(hash: Sha256Hex): ByteArray? = synchronized(payloads) { payloads[hash] }

    private fun reexport() {
        val (folders, notebooks) = library.syncLiveDocuments()
        val docs = folders.map { exporter.logical(LibretaSyncKind.FOLDER, it.id) } + notebooks.map { exporter.logical(LibretaSyncKind.NOTEBOOK, it.id) }
        for (d in docs) runCatching { export(d, WireUuid.random(), emptyList(), WireUuid.random(), SyncVisibility(docs.toSet())) }
    }

    override fun readObject(hash: Sha256Hex, offset: Long, length: Int): ByteArray {
        val data = cached(hash)
            ?: library.asset(hash.value)?.let { library.assetData(hash.value) }
            ?: run { reexport(); cached(hash) }
            ?: throw SyncAdapterException(SyncErrorCode.UNAUTHORIZED, "object")
        if (offset < 0 || length < 0 || offset > data.size) throw SyncAdapterException(SyncErrorCode.PROTOCOL, "offset")
        return data.copyOfRange(offset.toInt(), minOf(data.size.toLong(), offset + length).toInt())
    }

    override fun holds(hash: Sha256Hex): Boolean =
        cached(hash) != null || (library.asset(hash.value) != null && library.assetFile(hash.value).isFile)

    /** Journal growth ~2x the record bytes plus 4 KiB per record (pages, elements, search rows); assets are copied once. */
    override fun estimateApply(manifest: SyncManifest): SyncApplyCost {
        val records = manifest.records.sumOf { it.bytes }
        val assets = manifest.records.flatMap { it.assets }.distinctBy { it.hash }.filter { !holds(it.hash) }.sumOf { it.bytes }
        return SyncApplyCost(0, assets, 2 * records + 4096L * manifest.records.size + 65536)
    }

    override fun validate(revision: SyncStagedRevision) = applier.validate(revision)

    override fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?): SyncApplyOutcome = applier.apply(revision)

    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) {
        throw SyncNotImplemented("LibretaAppSyncAdapter.storeReviewInput")
    }

    override fun reviewPreview(review: SyncReviewRecord): SyncReviewPreview =
        SyncReviewPreview(title(review.doc) ?: "Libreta", "Versión de este dispositivo", "Versión recibida")

    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) {
        throw SyncNotImplemented("LibretaAppSyncAdapter.resolve")
    }

    override fun restore(doc: WireUuid) {
        val (kind, id) = exporter.native(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "restore.doc")
        when (kind) {
            SyncDocumentKind.FOLDER -> library.restoreFolder(id)
            SyncDocumentKind.NOTEBOOK -> library.restoreNotebook(id)
        }
    }

    /** Trashed rows stay in the app's own trash, which empties itself after 30 days. */
    override fun purge(doc: WireUuid) = Unit

    companion object {
        const val MAX_CACHED = 20_000

        val SUPPORTED_TYPES: List<String> =
            (SyncStructure.entries.map { it.syncTypeID } + ElementKind.entries.map { it.syncTypeID }).distinct()
                .sortedWith { a, b -> if (a == b) 0 else if (SyncWire.precedes(a, b)) -1 else 1 }
    }
}
