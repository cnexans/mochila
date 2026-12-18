package dev.mochila.sync

import java.io.File

/**
 * A selectable root offered to a peer and shown in the selection UI. [parent] is local only, never sent.
 * [containerDocument]: a folder that is also a document with content of its own (a Lienzo board with sub-boards and its
 * own cards), listed with the documents on the device page; local only (Swift twin: `containerDocument`).
 */
data class SyncRoot(
    val id: WireUuid,
    val kind: SyncRootKind,
    val title: String,
    val parent: WireUuid?,
    val bytes: Long,
    val containerDocument: Boolean = false,
) {
    /** Listed as a document on the device page: documents and container documents; never the library or a plain folder. */
    val listsAsDocument: Boolean get() = kind == SyncRootKind.DOCUMENT || (kind == SyncRootKind.FOLDER && containerDocument)

    companion object {
        /**
         * Bytes a selection of each root covers, as ROOTS discloses them: a document its own size; a folder its own size
         * plus everything under it; the library every other root once (adapters differ in what they report for library
         * and folder rows themselves, so containers are summed from their contents). Swift twin: `SyncRoot.subtreeBytes`.
         */
        fun subtreeBytes(roots: List<SyncRoot>): Map<WireUuid, Long> {
            val library = roots.filter { it.kind == SyncRootKind.LIBRARY }.map { it.id }.toSet()
            val children = roots.filter { it.kind != SyncRootKind.LIBRARY && it.parent != null }.groupBy { it.parent!! }
            val memo = HashMap<WireUuid, Long>()
            fun size(r: SyncRoot, depth: Int): Long {
                memo[r.id]?.let { return it }
                if (depth >= 64) return r.bytes
                val total = r.bytes + (children[r.id] ?: emptyList()).sumOf { size(it, depth + 1) }
                memo[r.id] = total
                return total
            }
            val everything = roots.filter { it.kind != SyncRootKind.LIBRARY }.sumOf { it.bytes }
            return roots.associate { r -> r.id to if (r.id in library) maxOf(r.bytes, everything) else size(r, 0) }
        }
    }
}

/** Documents touched since a generation. [documents] is sorted and includes deletions. */
data class SyncChangeFeed(val generation: Long, val documents: List<WireUuid>)

/** What the receiving peer may see of this device's tree, for projecting moves and redacting references. */
data class SyncVisibility(val documents: Set<WireUuid>) {
    operator fun contains(doc: WireUuid) = doc in documents
}

/** One exported revision: canonical manifest bytes plus every record payload by hash. Assets are read on demand. */
class SyncExportedRevision(val manifest: SyncManifest, manifestBytes: ByteArray, val records: Map<Sha256Hex, ByteArray>) {
    private val bytes = manifestBytes.copyOf()
    val manifestBytes: ByteArray get() = bytes.copyOf()
    val digest: Sha256Hex get() = Sha256Hex.digest(bytes)
}

/** Verified objects of one incoming plan, staged privately before commit (owner: T2). */
interface SyncStaging {
    fun contains(hash: Sha256Hex): Boolean
    fun data(hash: Sha256Hex): ByteArray
    fun file(hash: Sha256Hex): File
}

/** An incoming revision whose manifest validated and whose closure is staged. */
class SyncStagedRevision(val manifest: SyncManifest, val digest: Sha256Hex, val peer: Sha256Hex, val staging: SyncStaging)

/** The adapter's answer to apply. */
enum class SyncApplyOutcome { APPLIED, STALE_BASE, DEFERRED }

/** A validation failure mapped to an ERROR code. [path] names fields and indexes only. */
class SyncAdapterException(val code: SyncErrorCode, val path: String) : Exception("${code.wire} at $path")

/** Text the review screen shows for each input; produced locally, never sent. */
data class SyncReviewPreview(
    val title: String,
    val localSummary: String,
    val remoteSummary: String,
    /** When each version was last edited, as far as the adapter knows; null reads «Hora desconocida» (fix round 2). */
    val localEditedAtMillis: Long? = null,
    val remoteEditedAtMillis: Long? = null,
)

/**
 * What each app implements (owners: T5 Libreta, T6 Lienzo). Swift twin: `SyncAdapter` in Contracts/SyncAdapter.swift,
 * which documents each method. Methods marked «in transaction» run inside [SyncStore.transaction].
 */
interface SyncAdapter {
    val app: String
    val adapterVersion: Long

    /** Structural and element type IDs with a working codec, strictly ascending. */
    val supportedTypes: List<String>

    // Selection
    fun roots(): List<SyncRoot>
    fun documents(roots: List<SyncMessage.SubscribeRoot>): List<WireUuid>
    fun title(doc: WireUuid): String?

    /**
     * Documents outside [scope] that documents inside it reference (a Lienzo board or ref card naming a board the pair
     * does not keep): the UI shows them «Fuera de la selección» (PRD «First use»). Default: none.
     */
    fun referencedOutside(scope: Set<WireUuid>): Set<WireUuid> = emptySet()

    // Change feed
    fun generation(): Long
    fun changes(since: Long): SyncChangeFeed

    // Export
    fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision
    fun readObject(hash: Sha256Hex, offset: Long, length: Int): ByteArray
    fun holds(hash: Sha256Hex): Boolean

    // Apply
    fun estimateApply(manifest: SyncManifest): SyncApplyCost

    /** Throws [SyncAdapterException]. */
    fun validate(revision: SyncStagedRevision)

    /** In transaction. */
    fun apply(revision: SyncStagedRevision, expectedHead: WireUuid?): SyncApplyOutcome

    // Review
    /** In transaction. */
    fun storeReviewInput(revision: SyncStagedRevision, review: SyncReviewRecord)
    fun reviewPreview(review: SyncReviewRecord): SyncReviewPreview

    /** In transaction. [fork] is a fresh logical doc for KEEP_BOTH, reused on retry. */
    fun resolve(review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUuid?)

    // Trash
    /** In transaction. */
    fun restore(doc: WireUuid)
    fun purge(doc: WireUuid)

    // Existing libraries
    /**
     * In transaction: the local document [doc] takes the logical ID [remote] after the user confirmed a suspected
     * duplicate ([SyncDuplicates.link]). Its records keep their own logical IDs. Default: unsupported.
     */
    fun relink(doc: WireUuid, remote: WireUuid) {
        throw SyncNotImplemented("${this::class.simpleName}.relink")
    }

    /**
     * Whether a document this device does not hold yet lies inside [roots] (the agreed scope), judged from its
     * validated manifest. Called only when a recursive container root could cover it. Default: true.
     */
    fun admitsNew(manifest: SyncManifest, roots: List<SyncMessage.SubscribeRoot>): Boolean = true

    /** The order to offer [docs] in (given in UUID order); Swift twin documents it. Default: unchanged. */
    fun planOrder(docs: List<WireUuid>): List<WireUuid> = docs
}
