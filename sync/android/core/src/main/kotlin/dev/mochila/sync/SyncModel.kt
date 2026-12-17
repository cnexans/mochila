package dev.mochila.sync

// Value types shared by the frozen wave-1 interfaces (sync/CONTRACTS.md). Swift twin: Contracts/SyncModel.swift.
// Times are local wall-clock epoch milliseconds for display only (RFC «Identity, scope and persistence»).

/** Thrown by a compile-only stub until the owning track lands its implementation (CONTRACTS.md names the owner). */
class SyncNotImplemented(val what: String) : UnsupportedOperationException("not implemented: $what")

/** The platform a peer reported while pairing. Display only. */
enum class SyncPlatform(override val wire: String) : WireEnum {
    MAC("mac"), IPAD("ipad"), IPHONE("iphone"), ANDROID("android"), OTHER("other"),
}

/** A paired installation of the same app, identified by its pinned key. [name] is never written to diagnostics. */
data class SyncPeer(
    /** SHA-256 of the peer's DER SubjectPublicKeyInfo, as pinned at pairing. */
    val pin: Sha256Hex,
    val installation: WireUuid,
    val name: String,
    val platform: SyncPlatform,
    val pairedAtMillis: Long,
    /** The last authenticated encounter that finished (DONE in both directions), if any. */
    val lastContactMillis: Long? = null,
)

/** Lifecycle of a bilateral grant (RFC «Bilateral grants»). */
enum class SyncGrantState(override val wire: String) : WireEnum {
    PROPOSED("proposed"),
    APPROVED_LOCALLY("approvedLocally"),
    ACTIVE("active"),
    REVOKED("revoked"),
}

/** One selection for one pair under one epoch. */
data class SyncGrant(
    val peer: Sha256Hex,
    val epoch: WireUuid,
    val outgoing: List<SyncMessage.SubscribeRoot>,
    val incoming: List<SyncMessage.SubscribeRoot>,
    val state: SyncGrantState,
    val updatedAtMillis: Long,
)

/** One revision this store holds for a document. */
data class SyncStoredRevision(
    val doc: WireUuid,
    val rev: WireUuid,
    val parents: List<WireUuid>,
    val digest: Sha256Hex,
    val kind: SyncHeadKind,
    val author: WireUuid,
) {
    val record get() = SyncRevisionRecord(rev, parents, digest)
    val ref get() = SyncRevisionRef(rev, digest)
}

/** The durable outcome of one plan: replay returns it unchanged. */
sealed interface SyncReceiptOutcome {
    data object Committed : SyncReceiptOutcome
    data object Stored : SyncReceiptOutcome
    data class Conflict(val heads: List<WireUuid>) : SyncReceiptOutcome
    data class Rejected(val code: SyncErrorCode) : SyncReceiptOutcome
}

data class SyncStoredReceipt(
    val plan: WireUuid,
    val peer: Sha256Hex,
    val doc: WireUuid,
    val head: WireUuid,
    val manifestHash: Sha256Hex,
    val outcome: SyncReceiptOutcome,
    val atMillis: Long,
)

/** A partially received object: resumable only for the same digest and a verified prefix. */
data class SyncPendingTransfer(
    val plan: WireUuid,
    val peer: Sha256Hex,
    val hash: Sha256Hex,
    val bytes: Long,
    /** Length of the verified prefix already in staging. */
    val received: Long,
)

/** A durable review keyed by document and the unordered head pair (RFC «Durable review»). */
data class SyncReviewRecord(
    val id: WireUuid,
    val doc: WireUuid,
    val localHead: WireUuid,
    val remoteHead: WireUuid,
    val peer: Sha256Hex,
    val state: State,
    val openedAtMillis: Long,
) {
    enum class State(override val wire: String) : WireEnum {
        /** «Esperando la otra versión»: resolution disabled. */
        WAITING("waiting"),
        READY("ready"),
        RESOLVED("resolved"),
    }
}

/** How a review is resolved. Every choice archives both inputs first. */
enum class SyncReviewChoice(override val wire: String) : WireEnum {
    KEEP_LOCAL("keepLocal"), KEEP_REMOTE("keepRemote"), KEEP_BOTH("keepBoth"),
}

/** A deletion: payloads restorable for 30 days from local receipt; the compact marker stays after expiry. */
data class SyncTrashMarker(
    val doc: WireUuid,
    val deletion: WireUuid,
    val affected: List<WireUuid>,
    val receivedAtMillis: Long,
    val restorable: Boolean,
) {
    val expiresAtMillis get() = receivedAtMillis + RETENTION_MILLIS

    companion object {
        const val RETENTION_MILLIS = 30L * 24 * 60 * 60 * 1000
    }
}

/**
 * Names of paired devices as the UI shows them. Devices can share a name (every iPad advertises «iPad»), so repeats get
 * «(2)», «(3)» in pairing order; the pin, never the name, identifies a device. Swift twin: `SyncDisplayNames`.
 */
object SyncDisplayNames {
    fun names(peers: List<SyncPeer>): Map<Sha256Hex, String> {
        val out = HashMap<Sha256Hex, String>()
        for (group in peers.groupBy { it.name }.values) {
            group.sortedWith(compareBy({ it.pairedAtMillis }, { it.pin.value })).forEachIndexed { i, p ->
                out[p.pin] = if (i == 0) p.name else "${p.name} (${i + 1})"
            }
        }
        return out
    }
}
