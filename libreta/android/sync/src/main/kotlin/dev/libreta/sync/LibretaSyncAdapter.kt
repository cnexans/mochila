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
import dev.libreta.core.restoreFolder
import dev.libreta.core.restoreNotebook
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
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncNotImplemented
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewPreview
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncRoot
import dev.mochila.sync.SyncSql
import dev.mochila.sync.SyncSqlValue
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

    /** Creates the adapter tables and turns change capture on (idempotent; never run by a migration). */
    fun enable() {
        store.syncCreateAdapterTables()
        sql.execute(SCHEMA, emptyList())
        if (!store.isSyncTrackingEnabled) store.enableSyncTracking()
    }

    override val app: String get() = LibretaSyncExporter.APP
    override val adapterVersion: Long get() = 1
    override val supportedTypes: List<String> get() = SUPPORTED_TYPES

    override fun roots(): List<SyncRoot> = exporter.roots()
    override fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid> = exporter.documents(roots)

    override fun title(doc: WireUuid): String? {
        val (kind, local) = exporter.native(doc) ?: return null
        return when (kind) {
            SyncDocumentKind.FOLDER -> store.folder(local)?.title
            SyncDocumentKind.NOTEBOOK -> store.notebook(local)?.title
        }
    }

    override fun generation(): Long = store.syncGeneration()
    override fun changes(since: Long): SyncChangeFeed = exporter.changes(since)

    internal fun keep(payloads: Map<Sha256Hex, ByteArray>) {
        for ((hash, data) in payloads) {
            sql.execute(
                "INSERT OR IGNORE INTO libreta_sync_objects (hash, payload) VALUES (?, ?)",
                listOf(SyncSqlValue.Text(hash.value), SyncSqlValue.Blob(data)),
            )
        }
    }

    internal fun record(hash: Sha256Hex): ByteArray? =
        sql.query("SELECT payload FROM libreta_sync_objects WHERE hash = ?", listOf(SyncSqlValue.Text(hash.value)))
            .firstOrNull()?.blob("payload")

    override fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val r = exporter.export(doc, rev, parents, author, visibility)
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
        val outcome = applier.apply(staged)
        if (outcome == SyncApplyOutcome.APPLIED) keep(revision.manifest.records.associate { it.hash to staged.staging.data(it.hash) })
        return outcome
    }

    // Review and trash: the engine reports divergence as CONFLICT for now; review storage is later work.
    override fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord) =
        throw SyncNotImplemented("libreta review input")

    override fun reviewPreview(review: SyncReviewRecord) = SyncReviewPreview(title(review.doc) ?: "", "", "")

    override fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?) =
        throw SyncNotImplemented("libreta review resolve")

    override fun restore(doc: WireUuid) {
        val (kind, local) = exporter.native(doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "doc")
        when (kind) {
            SyncDocumentKind.FOLDER -> store.restoreFolder(local)
            SyncDocumentKind.NOTEBOOK -> store.restoreNotebook(local)
        }
    }

    /** Trashed content stays in Libreta's own trash, which empties on its own schedule. */
    override fun purge(doc: WireUuid) {}

    companion object {
        const val SCHEMA = "CREATE TABLE IF NOT EXISTS libreta_sync_objects (hash TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL)"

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
