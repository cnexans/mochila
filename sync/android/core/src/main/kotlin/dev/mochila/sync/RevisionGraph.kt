package dev.mochila.sync

/** One known revision of a document: its parents and the digest of its manifest (a HISTORY entry or a stored one). */
data class SyncRevisionRecord(val rev: WireUuid, val parents: List<WireUuid>, val digest: Sha256Hex)

/** A document head as HEADS advertises it. */
data class SyncRevisionRef(val rev: WireUuid, val digest: Sha256Hex)

/** How the local head of one document relates to the remote head (RFC «Reconciliation»). */
sealed interface SyncRevisionRelation {
    /** Same revision and digest: acknowledge locally. */
    data object Same : SyncRevisionRelation

    /** The local head is an ancestor of the remote head: advance the local replica. */
    data object Ancestor : SyncRevisionRelation

    /** The local head descends from the remote head: the peer advances. */
    data object Descendant : SyncRevisionRelation

    /** Both moved on from one verified common base. */
    data class Divergent(val base: WireUuid) : SyncRevisionRelation

    /** No usable base: retain both branches and open review. */
    data class UnknownBase(val reason: Reason) : SyncRevisionRelation {
        enum class Reason(val id: String) {
            /** The two histories share no revision. */
            DISJOINT("disjoint"),

            /** The traversal reached the per-round record bound before deciding: incomplete ancestry. */
            BUDGET("budget"),

            /** More than one maximal common ancestor (criss-cross merges). */
            MULTIPLE_BASES("multiple_bases"),
        }
    }

    /** Ancestry is not known yet: request these revisions (ascending) with WANT_HISTORY and classify again. */
    data class NeedsHistory(val missing: List<WireUuid>) : SyncRevisionRelation

    /** The history is corrupt: abort the document for this round. */
    data class Abort(val reason: Reason) : SyncRevisionRelation {
        enum class Reason(val id: String) {
            CYCLE("cycle"),

            /** One revision with two digests or two parent lists, or a head digest that differs from its record. */
            DIGEST_MISMATCH("digest_mismatch"),
        }
    }
}

/**
 * Classifies two heads of one document over the revision records known this round (WIRE.md «Revision graph»). Ancestry
 * is never inferred from names, native IDs or hashes alone: only from records whose digests agree. Must stay in step
 * with RevisionGraph.swift.
 */
object SyncRevisionGraph {
    /** At most this many distinct revisions are touched per document per round (RFC «Session protocol v1»). */
    const val MAX_REVISIONS_PER_ROUND = 4096

    fun classify(
        local: SyncRevisionRef,
        remote: SyncRevisionRef,
        records: List<SyncRevisionRecord>,
        budget: Int = MAX_REVISIONS_PER_ROUND,
    ): SyncRevisionRelation {
        val mismatch = SyncRevisionRelation.Abort(SyncRevisionRelation.Abort.Reason.DIGEST_MISMATCH)
        val index = HashMap<WireUuid, SyncRevisionRecord>()
        for (record in records) {
            val known = index.putIfAbsent(record.rev, record)
            if (known != null && known != record) return mismatch
        }
        for (head in listOf(local, remote)) {
            val record = index[head.rev]
            if (record != null && record.digest != head.digest) return mismatch
        }
        if (local.rev == remote.rev) return if (local.digest == remote.digest) SyncRevisionRelation.Same else mismatch

        val walk = Walk(index, budget, hashSetOf(local.rev, remote.rev))
        // Two breadth-first searches advance in turns, the remote one first: one looks for the local head among the
        // remote ancestors, the other for the remote head among the local ancestors. The first hit decides.
        val up = Search(remote.rev, local.rev)
        val down = Search(local.rev, remote.rev)
        var outcome: SyncRevisionRelation? = null
        while (outcome == null && (up.queue.isNotEmpty() || down.queue.isNotEmpty())) {
            if (up.queue.isNotEmpty()) {
                outcome = when (walk.step(up)) {
                    Step.FOUND -> SyncRevisionRelation.Ancestor
                    Step.OVER_BUDGET -> SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.BUDGET)
                    Step.CONTINUE -> null
                }
            }
            if (outcome == null && down.queue.isNotEmpty()) {
                outcome = when (walk.step(down)) {
                    Step.FOUND -> SyncRevisionRelation.Descendant
                    Step.OVER_BUDGET -> SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.BUDGET)
                    Step.CONTINUE -> null
                }
            }
        }
        if (walk.hasCycle()) return SyncRevisionRelation.Abort(SyncRevisionRelation.Abort.Reason.CYCLE)
        if (outcome != null) return outcome

        val missing = up.missing + down.missing
        if (missing.isNotEmpty()) return SyncRevisionRelation.NeedsHistory(missing.sorted())
        // Both ancestries are complete, so the common set is closed under ancestry and a common revision is a merge base
        // exactly when it is no common revision's parent.
        val common = up.seen intersect down.seen
        if (common.isEmpty()) return SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.DISJOINT)
        val shadowed = common.flatMap { index[it]?.parents.orEmpty() }.toSet()
        val bases = common - shadowed
        if (bases.size != 1) return SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.MULTIPLE_BASES)
        return SyncRevisionRelation.Divergent(bases.single())
    }

    private class Search(start: WireUuid, val target: WireUuid) {
        val queue = ArrayDeque(listOf(start))

        /** The start and every ancestor discovered so far. */
        val seen = hashSetOf(start)
        val missing = HashSet<WireUuid>()
    }

    private enum class Step { FOUND, OVER_BUDGET, CONTINUE }

    private class Walk(val index: Map<WireUuid, SyncRevisionRecord>, val budget: Int, val touched: HashSet<WireUuid>) {
        val expanded = ArrayList<WireUuid>()

        /**
         * Expands the next queued revision of [search]. A parent that is the target is a hit; any other new revision
         * counts against the budget shared by both searches.
         */
        fun step(search: Search): Step {
            val rev = search.queue.removeFirst()
            val record = index[rev]
            if (record == null) {
                search.missing += rev
                return Step.CONTINUE
            }
            expanded += rev
            for (parent in record.parents) {
                if (parent == search.target) return Step.FOUND
                if (!search.seen.add(parent)) continue
                if (touched.add(parent) && touched.size > budget) return Step.OVER_BUDGET
                search.queue.addLast(parent)
            }
            return Step.CONTINUE
        }

        /** A cycle among the expanded records (depth-first, iterative). */
        fun hasCycle(): Boolean {
            val nodes = expanded.toHashSet()
            val finished = HashMap<WireUuid, Boolean>() // false: on the stack, true: finished
            for (start in expanded) {
                if (start in finished) continue
                val stack = ArrayDeque<Pair<WireUuid, Int>>()
                stack.addLast(start to 0)
                finished[start] = false
                while (stack.isNotEmpty()) {
                    val (rev, next) = stack.last()
                    val parents = index[rev]?.parents.orEmpty()
                    if (next < parents.size) {
                        stack[stack.size - 1] = rev to next + 1
                        val parent = parents[next]
                        if (parent !in nodes) continue
                        when (finished[parent]) {
                            false -> return true
                            true -> continue
                            null -> {
                                finished[parent] = false
                                stack.addLast(parent to 0)
                            }
                        }
                    } else {
                        finished[rev] = true
                        stack.removeLast()
                    }
                }
            }
            return false
        }
    }
}
