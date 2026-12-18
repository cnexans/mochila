package dev.mochila.sync

import java.text.Normalizer
import java.util.Locale

// First pairing of existing libraries (RFC «Bilateral grants»; PRD «Existing libraries») and stale move groups (RFC
// «Lienzo moves across grants»). Twin of Reconcile/Duplicates.swift.

/**
 * A local and a remote document that look alike (same kind and normalized title) but share no lineage: different
 * logical IDs. Shown before linking; kept independent unless the user confirms.
 */
data class SyncDuplicateCandidate(
    val local: WireUuid,
    val remote: WireUuid,
    val kind: SyncRootKind,
    val localTitle: String,
    val remoteTitle: String,
)

object SyncDuplicates {
    /** Mapping namespace in [SyncStore.map]: local = the document's previous logical ID, logical = the remote ID. */
    const val LINK_MAPPING = "sync.link"

    /** NFC, whitespace runs collapsed to one space and trimmed, lowercased (root locale). Display only. */
    fun normalizedTitle(title: String): String {
        val nfc = Normalizer.normalize(title, Normalizer.Form.NFC)
        val words = mutableListOf<String>()
        val word = StringBuilder()
        for (c in nfc) {
            if (c.isWhitespace()) {
                if (word.isNotEmpty()) words += word.toString()
                word.setLength(0)
            } else {
                word.append(c)
            }
        }
        if (word.isNotEmpty()) words += word.toString()
        return words.joinToString(" ").lowercase(Locale.ROOT)
    }

    /**
     * Every pair of a local and a remote folder or document with the same kind and normalized title whose logical IDs
     * differ. A document either side lists under the same ID shares lineage and is never a candidate. Library roots
     * are excluded. Sorted by (local, remote).
     */
    fun suspected(local: List<SyncRoot>, remote: List<SyncMessage.RootEntry>): List<SyncDuplicateCandidate> {
        val localIds = local.map { it.id }.toSet()
        val remoteIds = remote.map { it.id }.toSet()
        val byKey = HashMap<String, MutableList<SyncMessage.RootEntry>>()
        for (r in remote) {
            if (r.kind == SyncRootKind.LIBRARY || r.id in localIds) continue
            byKey.getOrPut("${r.kind.wire}\u0000${normalizedTitle(r.title)}") { mutableListOf() }.add(r)
        }
        val out = mutableListOf<SyncDuplicateCandidate>()
        for (l in local) {
            if (l.kind == SyncRootKind.LIBRARY || l.id in remoteIds) continue
            for (r in byKey["${l.kind.wire}\u0000${normalizedTitle(l.title)}"].orEmpty()) {
                out += SyncDuplicateCandidate(l.id, r.id, l.kind, l.title, r.title)
            }
        }
        return out.sortedWith(compareBy<SyncDuplicateCandidate> { it.local }.thenBy { it.remote })
    }

    /** The parentless revision a confirmed link gives the local content under the remote ID. Stable on retry. */
    fun linkRevision(installation: WireUuid, remote: WireUuid) = SyncDerivedId.uuid("link:$installation:$remote")

    /**
     * Confirmed link: the local document takes the remote logical ID under a fresh revision without parents, so the
     * next comparison finds disjoint histories (unknown base) and opens a review, never a silent merge. A retry
     * returns the same revision. Refused when this device already holds the remote document.
     */
    fun link(candidate: SyncDuplicateCandidate, store: SyncStore, adapter: SyncAdapter): SyncStoredRevision =
        store.transaction {
            val installation = store.installation()
            val rev = linkRevision(installation, candidate.remote)
            val heads = store.heads(candidate.remote)
            heads.firstOrNull { it.rev == rev }?.let { return@transaction it }
            if (heads.isNotEmpty() || candidate.local == candidate.remote) {
                throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "link.remote")
            }
            adapter.relink(candidate.local, candidate.remote)
            store.map(LINK_MAPPING, candidate.local.toString(), candidate.remote)
            SyncReviewLedger(store, adapter).commit(
                candidate.remote, rev, emptyList(), installation, SyncVisibility(setOf(candidate.remote)), null,
            )
        }

    fun linkedRemote(local: WireUuid, store: SyncStore): WireUuid? = store.logicalId(LINK_MAPPING, local.toString())
}

/** Move groups: a group commits only when every member's local head is still the plan's base; else review. */
object SyncMoveGroupCheck {
    data class Member(val doc: WireUuid, val base: WireUuid?, val head: WireUuid)

    sealed interface Verdict {
        data object Commit : Verdict
        /** Members whose local head moved past the base (ascending). Nothing of the group is applied. */
        data class Review(val stale: List<WireUuid>) : Verdict
    }

    fun evaluate(members: List<Member>, localHead: (WireUuid) -> WireUuid?): Verdict {
        val stale = members.filter { localHead(it.doc) != it.base }.map { it.doc }.sorted()
        return if (stale.isEmpty()) Verdict.Commit else Verdict.Review(stale)
    }

    /** Checks against the store's heads and opens a review per stale member holding a local head. Heads never move. */
    fun hold(members: List<Member>, peer: Sha256Hex, ledger: SyncReviewLedger): Pair<Verdict, List<SyncReviewRecord>> {
        val store = ledger.store
        val verdict = evaluate(members) { store.heads(it).firstOrNull()?.rev }
        if (verdict !is Verdict.Review) return verdict to emptyList()
        val reviews = verdict.stale.mapNotNull { doc ->
            val member = members.first { it.doc == doc }
            val local = store.heads(doc).firstOrNull() ?: return@mapNotNull null
            ledger.open(doc, local.rev, member.head, peer)
        }
        return verdict to reviews
    }
}
