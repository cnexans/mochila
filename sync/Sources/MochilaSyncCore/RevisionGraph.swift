import Foundation

/// One known revision of a document: its parents and the digest of its manifest (a HISTORY entry or a stored one).
public struct SyncRevisionRecord: Equatable, Sendable {
    public var rev: WireUUID
    public var parents: [WireUUID]
    public var digest: SHA256Hex

    public init(rev: WireUUID, parents: [WireUUID], digest: SHA256Hex) {
        self.rev = rev
        self.parents = parents
        self.digest = digest
    }
}

/// A document head as HEADS advertises it.
public struct SyncRevisionRef: Equatable, Sendable {
    public var rev: WireUUID
    public var digest: SHA256Hex

    public init(rev: WireUUID, digest: SHA256Hex) {
        self.rev = rev
        self.digest = digest
    }
}

/// How the local head of one document relates to the remote head (RFC «Reconciliation»).
public enum SyncRevisionRelation: Equatable, Sendable {
    /// Same revision and digest: acknowledge locally.
    case same
    /// The local head is an ancestor of the remote head: advance the local replica.
    case ancestor
    /// The local head descends from the remote head: the peer advances.
    case descendant
    /// Both moved on from one verified common base.
    case divergent(base: WireUUID)
    /// No usable base: retain both branches and open review.
    case unknownBase(UnknownBase)
    /// Ancestry is not known yet: request these revisions (ascending) with WANT_HISTORY and classify again.
    case needsHistory([WireUUID])
    /// The history is corrupt: abort the document for this round.
    case abort(Abort)

    public enum UnknownBase: String, CaseIterable, Sendable {
        /// The two histories share no revision.
        case disjoint
        /// The traversal reached the per-round record bound before deciding: incomplete ancestry.
        case budget
        /// More than one maximal common ancestor (criss-cross merges).
        case multipleBases = "multiple_bases"
    }

    public enum Abort: String, CaseIterable, Sendable {
        case cycle
        /// One revision with two digests or two parent lists, or a head digest that differs from its record.
        case digestMismatch = "digest_mismatch"
    }
}

/// Classifies two heads of one document over the revision records known this round (WIRE.md «Revision graph»).
/// Ancestry is never inferred from names, native IDs or hashes alone: only from records whose digests agree. Must stay
/// in step with RevisionGraph.kt.
public enum SyncRevisionGraph {
    /// At most this many distinct revisions are touched per document per round (RFC «Session protocol v1»).
    public static let maxRevisionsPerRound = 4096

    public static func classify(local: SyncRevisionRef, remote: SyncRevisionRef, records: [SyncRevisionRecord],
                                budget: Int = maxRevisionsPerRound) -> SyncRevisionRelation {
        var index: [WireUUID: SyncRevisionRecord] = [:]
        for record in records {
            if let known = index[record.rev] {
                guard known == record else { return .abort(.digestMismatch) }
            } else {
                index[record.rev] = record
            }
        }
        for head in [local, remote] {
            if let record = index[head.rev], record.digest != head.digest { return .abort(.digestMismatch) }
        }
        if local.rev == remote.rev {
            return local.digest == remote.digest ? .same : .abort(.digestMismatch)
        }

        var walk = Walk(index: index, budget: budget, touched: [local.rev, remote.rev])
        // Two breadth-first searches advance in turns, the remote one first: one looks for the local head among the
        // remote ancestors, the other for the remote head among the local ancestors. The first hit decides.
        var up = Search(start: remote.rev, target: local.rev)
        var down = Search(start: local.rev, target: remote.rev)
        var outcome: SyncRevisionRelation?
        while outcome == nil && (!up.queue.isEmpty || !down.queue.isEmpty) {
            if !up.queue.isEmpty {
                switch walk.step(&up) {
                case .found: outcome = .ancestor
                case .overBudget: outcome = .unknownBase(.budget)
                case .continue: break
                }
            }
            if outcome == nil && !down.queue.isEmpty {
                switch walk.step(&down) {
                case .found: outcome = .descendant
                case .overBudget: outcome = .unknownBase(.budget)
                case .continue: break
                }
            }
        }
        if walk.hasCycle() { return .abort(.cycle) }
        if let outcome { return outcome }

        let missing = up.missing.union(down.missing)
        if !missing.isEmpty { return .needsHistory(missing.sorted()) }
        // Both ancestries are complete, so the common set is closed under ancestry and a common revision is a merge
        // base exactly when it is no common revision's parent.
        let common = up.seen.intersection(down.seen)
        if common.isEmpty { return .unknownBase(.disjoint) }
        let shadowed = Set(common.flatMap { index[$0]?.parents ?? [] })
        let bases = common.subtracting(shadowed)
        guard bases.count == 1, let base = bases.first else { return .unknownBase(.multipleBases) }
        return .divergent(base: base)
    }

    private struct Search {
        let target: WireUUID
        var queue: [WireUUID]
        var head = 0
        /// The start and every ancestor discovered so far.
        var seen: Set<WireUUID>
        var missing: Set<WireUUID> = []

        init(start: WireUUID, target: WireUUID) {
            self.target = target
            queue = [start]
            seen = [start]
        }
    }

    private enum Step { case found, overBudget, `continue` }

    private struct Walk {
        let index: [WireUUID: SyncRevisionRecord]
        let budget: Int
        var touched: Set<WireUUID>
        var expanded: [WireUUID] = []

        /// Expands the next queued revision of `search`. A parent that is the target is a hit; any other new revision
        /// counts against the budget shared by both searches.
        mutating func step(_ search: inout Search) -> Step {
            let rev = search.queue[search.head]
            search.head += 1
            if search.head == search.queue.count {
                search.queue.removeAll()
                search.head = 0
            }
            guard let record = index[rev] else {
                search.missing.insert(rev)
                return .continue
            }
            expanded.append(rev)
            for parent in record.parents {
                if parent == search.target { return .found }
                guard search.seen.insert(parent).inserted else { continue }
                if touched.insert(parent).inserted && touched.count > budget { return .overBudget }
                search.queue.append(parent)
            }
            return .continue
        }

        /// A cycle among the expanded records (depth-first, iterative).
        func hasCycle() -> Bool {
            let nodes = Set(expanded)
            var state: [WireUUID: Bool] = [:] // false: on the stack, true: finished
            for start in expanded where state[start] == nil {
                var stack: [(WireUUID, Int)] = [(start, 0)]
                state[start] = false
                while let (rev, next) = stack.last {
                    let parents = index[rev]?.parents ?? []
                    if next < parents.count {
                        stack[stack.count - 1].1 += 1
                        let parent = parents[next]
                        guard nodes.contains(parent) else { continue }
                        switch state[parent] {
                        case .some(false): return true
                        case .some(true): continue
                        case .none:
                            state[parent] = false
                            stack.append((parent, 0))
                        }
                    } else {
                        state[rev] = true
                        stack.removeLast()
                    }
                }
            }
            return false
        }
    }
}
