package dev.mochila.sync

import java.security.MessageDigest

// Reconciliation decisions (RFC «Reconciliation», «Deletion and restore»). Twin of Reconcile.swift; pinned by
// conformance/reconcile/.

/**
 * UUIDs derived from a label, for IDs that must be stable on retry without extra state (WIRE.md «Derived IDs»): the
 * first 16 bytes of SHA-256(label) with the version nibble set to 8 and the RFC 4122 variant.
 */
object SyncDerivedId {
    fun uuid(label: String): WireUuid {
        val b = MessageDigest.getInstance("SHA-256").digest(label.toByteArray(Charsets.UTF_8)).copyOf(16)
        b[6] = ((b[6].toInt() and 0x0f) or 0x80).toByte()
        b[8] = ((b[8].toInt() and 0x3f) or 0x80).toByte()
        val h = b.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
        return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
    }

    /** A review is keyed by document and the unordered head pair, so both peers and every retry name it alike. */
    fun review(doc: WireUuid, a: WireUuid, b: WireUuid): WireUuid {
        val (lo, hi) = if (a < b) a to b else b to a
        return uuid("review:$doc:$lo:$hi")
    }

    /** The resolution revision of a review on this installation (two parents). Stable on retry, distinct per device. */
    fun resolution(installation: WireUuid, review: WireUuid) = uuid("resolution:$installation:$review")

    /** The document ID of the branch kept under «Conservar ambas». */
    fun fork(installation: WireUuid, review: WireUuid) = uuid("fork:$installation:$review")

    /** The first revision of that forked document. */
    fun forkRevision(installation: WireUuid, review: WireUuid) = uuid("fork-rev:$installation:$review")

    /** The restore revision that descends from one deletion. */
    fun restore(installation: WireUuid, deletion: WireUuid) = uuid("restore:$installation:$deletion")
}

/** Why a document goes to durable review instead of advancing. */
enum class SyncReviewReason(override val wire: String) : WireEnum {
    DIVERGENT("divergent"),
    UNKNOWN_BASE("unknown_base"),
    EDIT_VERSUS_DELETE("edit_versus_delete"),
}

/** The local trash marker of a document whose current head is its deletion. */
enum class SyncMarkerState(override val wire: String) : WireEnum {
    RESTORABLE("restorable"),

    /** Payloads purged; only the compact marker remains. It still prevents resurrection. */
    EXPIRED("expired"),
}

/** What to do with one document after comparing heads (RFC «Reconciliation» table). */
sealed interface SyncReconcileAction {
    val label: String

    data object Acknowledge : SyncReconcileAction { override val label get() = "acknowledge" }
    data object Pull : SyncReconcileAction { override val label get() = "pull" }
    data object Push : SyncReconcileAction { override val label get() = "push" }
    data object Trash : SyncReconcileAction { override val label get() = "trash" }
    data object KeepDeleted : SyncReconcileAction { override val label get() = "keep_deleted" }
    data class Review(val reason: SyncReviewReason) : SyncReconcileAction {
        override val label get() = "review:${reason.wire}"
    }
    data class RequestHistory(val missing: List<WireUuid>) : SyncReconcileAction {
        override val label get() = "history"
    }
    data class Abort(val reason: SyncRevisionRelation.Abort.Reason) : SyncReconcileAction {
        override val label get() = "abort:${reason.id}"
    }
}

object SyncReconciler {
    /**
     * Decides one document. `relation` and `localKind` are null when this device holds no head for it. `marker`
     * describes the local trash marker when the local head is a deletion.
     */
    fun decide(
        relation: SyncRevisionRelation?,
        localKind: SyncHeadKind?,
        remoteKind: SyncHeadKind,
        marker: SyncMarkerState?,
    ): SyncReconcileAction {
        if (relation == null || localKind == null) {
            return if (remoteKind == SyncHeadKind.DELETE || remoteKind == SyncHeadKind.EXIT) {
                SyncReconcileAction.Acknowledge
            } else {
                SyncReconcileAction.Pull
            }
        }
        return when (relation) {
            SyncRevisionRelation.Same -> SyncReconcileAction.Acknowledge
            SyncRevisionRelation.Ancestor ->
                if (remoteKind == SyncHeadKind.DELETE) SyncReconcileAction.Trash else SyncReconcileAction.Pull
            SyncRevisionRelation.Descendant ->
                if (localKind == SyncHeadKind.DELETE) SyncReconcileAction.KeepDeleted else SyncReconcileAction.Push
            is SyncRevisionRelation.NeedsHistory -> SyncReconcileAction.RequestHistory(relation.missing)
            is SyncRevisionRelation.Abort -> SyncReconcileAction.Abort(relation.reason)
            is SyncRevisionRelation.Divergent, is SyncRevisionRelation.UnknownBase -> {
                val localDeleted = localKind == SyncHeadKind.DELETE
                val remoteDeleted = remoteKind == SyncHeadKind.DELETE
                when {
                    localDeleted != remoteDeleted ->
                        if (localDeleted && marker == SyncMarkerState.EXPIRED) {
                            SyncReconcileAction.KeepDeleted
                        } else {
                            SyncReconcileAction.Review(SyncReviewReason.EDIT_VERSUS_DELETE)
                        }
                    relation is SyncRevisionRelation.Divergent -> SyncReconcileAction.Review(SyncReviewReason.DIVERGENT)
                    else -> SyncReconcileAction.Review(SyncReviewReason.UNKNOWN_BASE)
                }
            }
        }
    }
}

/** Subtree deletions (RFC «Deletion and restore»): every affected descendant is checked for concurrent work first. */
object SyncSubtreeCheck {
    sealed interface Verdict {
        /** Apply the whole deletion: these held documents move to trash together (ascending). */
        data class Apply(val trash: List<WireUuid>) : Verdict

        /** Concurrent work below the deleted root: hold the whole subtree for review; apply nothing. */
        data class Hold(val diverged: List<WireUuid>) : Verdict

        /** Ancestry is missing for these documents: fetch it and check again. */
        data class NeedsHistory(val missing: Map<WireUuid, List<WireUuid>>) : Verdict
    }

    /**
     * The documents a revision deletes on this device: the deleted document and its `affected` IDs that this device
     * holds. Only `delete` manifests delete; dropping a reference in an update never deletes its target.
     */
    fun deletedDocuments(manifest: SyncManifest, held: Set<WireUuid>): List<WireUuid> =
        if (manifest.kind != SyncHeadKind.DELETE) emptyList()
        else (listOf(manifest.doc) + manifest.affected).toSet().intersect(held).sorted()

    /**
     * `actions` holds the decision for each held document of the subtree (the deleted root included). A held document
     * without an entry was never seen by the deleting peer: concurrent work, so it holds the subtree.
     */
    fun evaluate(documents: List<WireUuid>, actions: Map<WireUuid, SyncReconcileAction>): Verdict {
        val missing = LinkedHashMap<WireUuid, List<WireUuid>>()
        val diverged = ArrayList<WireUuid>()
        val trash = ArrayList<WireUuid>()
        for (doc in documents.sorted()) {
            when (val action = actions[doc]) {
                is SyncReconcileAction.RequestHistory -> missing[doc] = action.missing
                SyncReconcileAction.Trash -> trash += doc
                SyncReconcileAction.Acknowledge, SyncReconcileAction.KeepDeleted -> Unit
                SyncReconcileAction.Pull, SyncReconcileAction.Push, is SyncReconcileAction.Review,
                is SyncReconcileAction.Abort, null -> diverged += doc
            }
        }
        return when {
            missing.isNotEmpty() -> Verdict.NeedsHistory(missing)
            diverged.isNotEmpty() -> Verdict.Hold(diverged)
            else -> Verdict.Apply(trash)
        }
    }
}

/** Matching acknowledgments to plans (WIRE «Planning and receipts»): all fields must agree. */
object SyncReceiptCheck {
    fun matches(receipt: SyncMessage.Committed, plan: SyncMessage.Plan) =
        matches(receipt.id, receipt.doc, receipt.head, receipt.manifestHash, plan)

    fun matches(receipt: SyncMessage.Stored, plan: SyncMessage.Plan) =
        matches(receipt.id, receipt.doc, receipt.head, receipt.manifestHash, plan)

    private fun matches(id: WireUuid, doc: WireUuid, head: WireUuid, hash: Sha256Hex, plan: SyncMessage.Plan) =
        id == plan.id && doc == plan.doc && head == plan.head && hash == plan.manifestHash

    /**
     * A replayed plan ID: the stored receipt when the metadata is identical (returned unchanged, nothing rewritten),
     * null for a new plan, and [SyncReconcileException.ReplayMismatch] when the ID is reused with changed metadata.
     */
    fun replay(plan: SyncMessage.Plan, peer: Sha256Hex, stored: SyncStoredReceipt?): SyncStoredReceipt? {
        if (stored == null) return null
        if (stored.peer != peer || stored.doc != plan.doc || stored.head != plan.head ||
            stored.manifestHash != plan.manifestHash
        ) {
            throw SyncReconcileException.ReplayMismatch(plan.id)
        }
        return stored
    }
}

/** Failures of the reconciliation layer. `code` is the ERROR to send when the failure concerns a peer's plan. */
sealed class SyncReconcileException(message: String) : Exception(message) {
    open val code: SyncErrorCode? get() = null

    /** One input is not durable yet («Esperando la otra versión»): resolution is disabled. */
    data class WaitingForOtherVersion(val review: WireUuid) : SyncReconcileException("waiting for the other version")

    data class UnknownReview(val review: WireUuid) : SyncReconcileException("unknown review")

    /** A plan ID reused with different metadata. */
    data class ReplayMismatch(val plan: WireUuid) : SyncReconcileException("plan reused with changed metadata") {
        override val code get() = SyncErrorCode.INVALID_OBJECT
    }

    /** A review input arrived under an apply-mode plan, or its manifest does not match the plan. */
    data class InvalidReviewPlan(val plan: WireUuid) : SyncReconcileException("invalid review plan") {
        override val code get() = SyncErrorCode.INVALID_OBJECT
    }

    /** The document is not in trash, or its payload expired. */
    data class NotRestorable(val doc: WireUuid) : SyncReconcileException("not restorable")
}
