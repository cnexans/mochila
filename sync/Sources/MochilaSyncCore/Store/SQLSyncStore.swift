import Foundation

/// Why the engine store refused a write. `detail` names tables and fields only, never values.
public struct SyncStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        /// `enable()` has not run on this database.
        case notEnabled = "not_enabled"
        /// The same (doc, rev) was saved with a different digest or parents.
        case revisionMismatch = "revision_mismatch"
        /// A receipt under a reused plan ID carries different plan fields.
        case receiptMismatch = "receipt_mismatch"
        /// A mapping would map one local ID or one logical ID twice.
        case mappingConflict = "mapping_conflict"
        /// A stored value could not be read back (corrupt or foreign row).
        case corrupt
    }

    public let code: Code
    public let detail: String

    public init(_ code: Code, _ detail: String = "") {
        self.code = code
        self.detail = detail
    }

    public var description: String { detail.isEmpty ? code.rawValue : "\(code.rawValue): \(detail)" }
}

/// One plan as the engine logged it (mochila_sync_plans): outgoing plans this device offered and incoming plans it
/// accepted, with their state ("queued", "committed", "stored", "conflict", "rejected", "cancelled").
public struct SyncStoredPlan: Equatable, Sendable {
    public var plan: SyncMessage.Plan
    public var peer: SHA256Hex
    public var direction: SyncPlanDirection
    public var state: String

    public init(plan: SyncMessage.Plan, peer: SHA256Hex, direction: SyncPlanDirection, state: String) {
        self.plan = plan
        self.peer = peer
        self.direction = direction
        self.state = state
    }
}

/// `SyncStore` over the host connection (`SyncSQL`), with the `mochila_sync_*` tables of conformance/schema-sync.sql.
/// Kotlin twin: `SqlSyncStore`. Every method is a short statement sequence; callers that need atomicity across calls
/// (and with the adapter's rows) wrap them in `transaction`.
public final class SQLSyncStore: SyncStore {
    public let sql: SyncSQL
    public static let schemaVersion = 1

    public init(sql: SyncSQL) {
        self.sql = sql
    }

    // MARK: Enable

    /// The statements of `schema`, comment lines removed.
    public static var schemaStatements: [String] {
        let text = schema.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("--") }
            .joined(separator: "\n")
        return text.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func enable() throws { try enable(installation: nil) }

    /// `enable()` with a fixed installation UUID on first call (fixtures and transcripts).
    public func enable(installation fixed: WireUUID?) throws {
        try sql.transaction {
            for statement in Self.schemaStatements { try sql.execute(statement) }
            try sql.execute("INSERT OR IGNORE INTO mochila_sync_meta (key, value) VALUES ('schema', ?)",
                            [.text(String(Self.schemaVersion))])
            try sql.execute("INSERT OR IGNORE INTO mochila_sync_meta (key, value) VALUES ('installation', ?)",
                            [.text((fixed ?? WireUUID.random()).string)])
        }
    }

    public func isEnabled() throws -> Bool {
        let rows = try sql.query("SELECT 1 AS present FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_meta'")
        guard !rows.isEmpty else { return false }
        return try meta("installation") != nil
    }

    public func installation() throws -> WireUUID {
        guard try isEnabled(), let text = try meta("installation") else { throw SyncStoreError(.notEnabled) }
        guard let id = WireUUID(text) else { throw SyncStoreError(.corrupt, "meta.installation") }
        return id
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T { try sql.transaction(body) }

    private func meta(_ key: String) throws -> String? {
        try sql.query("SELECT value FROM mochila_sync_meta WHERE key = ?", [.text(key)]).first?.text("value")
    }

    private func setMeta(_ key: String, _ value: String) throws {
        try sql.execute("INSERT INTO mochila_sync_meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                        [.text(key), .text(value)])
    }

    // MARK: Consent

    public func consent() throws -> Bool { try meta("consent") == "1" }
    public func setConsent(_ granted: Bool) throws { try setMeta("consent", granted ? "1" : "0") }
    public func paused() throws -> Bool { try meta("paused") == "1" }
    public func setPaused(_ paused: Bool) throws { try setMeta("paused", paused ? "1" : "0") }

    public func generationCursor() throws -> Int64 { Int64(try meta("generation") ?? "0") ?? 0 }
    public func setGenerationCursor(_ generation: Int64) throws { try setMeta("generation", String(generation)) }

    // MARK: Peers

    private func peer(row: SyncSQLRow) throws -> SyncPeer {
        guard let pin = row.text("pin").flatMap(SHA256Hex.init), let inst = row.text("installation").flatMap(WireUUID.init),
              let name = row.text("name"), let platform = row.text("platform").flatMap(SyncPlatform.init(rawValue:)),
              let paired = row.int("paired_at")
        else { throw SyncStoreError(.corrupt, "mochila_sync_peers") }
        return SyncPeer(pin: pin, installation: inst, name: name, platform: platform, pairedAt: Self.date(paired),
                        lastContact: row.int("last_contact").map(Self.date))
    }

    public func peer(pin: SHA256Hex) throws -> SyncPeer? {
        try sql.query("SELECT * FROM mochila_sync_peers WHERE pin = ?", [.text(pin.string)]).first.map(peer(row:))
    }

    public func peers() throws -> [SyncPeer] {
        try sql.query("SELECT * FROM mochila_sync_peers ORDER BY pin").map(peer(row:))
    }

    /// Trusts `peer`. A pairing of an installation already trusted under another key replaces that key in the same
    /// transaction: the old pin and its grants, pending transfers and acknowledgements are forgotten, so a changed key
    /// never leaves the old one trusted beside it (RFC «Never accept a changed key silently»: hosts report it with
    /// `replacedPins(for:)` before they call this).
    public func trust(_ peer: SyncPeer) throws {
        try sql.transaction {
            for old in try replacedPins(for: peer) { try deletePeer(old) }
            try sql.execute("INSERT OR REPLACE INTO mochila_sync_peers (pin, installation, name, platform, paired_at, last_contact) VALUES (?, ?, ?, ?, ?, ?)",
                            [.text(peer.pin.string), .text(peer.installation.string), .text(peer.name),
                             .text(peer.platform.rawValue), .int(Self.millis(peer.pairedAt)),
                             peer.lastContact.map { .int(Self.millis($0)) } ?? .null])
        }
    }

    /// Pins trusted for the same installation as `peer` under another key: what `trust` would replace.
    public func replacedPins(for peer: SyncPeer) throws -> [SHA256Hex] {
        try peers().filter { $0.installation == peer.installation && $0.pin != peer.pin }.map(\.pin)
    }

    public func forget(pin: SHA256Hex) throws {
        try sql.transaction { try deletePeer(pin) }
    }

    private func deletePeer(_ pin: SHA256Hex) throws {
        let p: [SyncSQLValue] = [.text(pin.string)]
        try sql.execute("DELETE FROM mochila_sync_peers WHERE pin = ?", p)
        try sql.execute("DELETE FROM mochila_sync_grants WHERE peer = ?", p)
        try sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ?", p)
        try sql.execute("DELETE FROM mochila_sync_pending WHERE peer = ?", p)
        try sql.execute("DELETE FROM mochila_sync_acks WHERE peer = ?", p)
        try sql.execute("DELETE FROM mochila_sync_scope_exits WHERE peer = ?", p)
        // Non-final receipts (conflict, rejected) are decided again when the plan returns; the plan ID derives from
        // the sender's installation, so after a key change the same plan arrives under the new pin and an old row
        // would refuse it forever (INVALID_OBJECT). Committed and stored receipts stay final.
        try sql.execute("DELETE FROM mochila_sync_receipts WHERE peer = ? AND outcome IN ('conflict', 'rejected')", p)
    }

    public func recordContact(pin: SHA256Hex, at: Date) throws {
        try sql.execute("UPDATE mochila_sync_peers SET last_contact = ? WHERE pin = ?",
                        [.int(Self.millis(at)), .text(pin.string)])
    }

    // MARK: Grants

    public func grants(peer: SHA256Hex) throws -> [SyncGrant] {
        let rows = try sql.query("SELECT epoch, state, updated_at FROM mochila_sync_grants WHERE peer = ? ORDER BY seq",
                                 [.text(peer.string)])
        return try rows.map { row in
            guard let epoch = row.text("epoch").flatMap(WireUUID.init),
                  let state = row.text("state").flatMap(SyncGrantState.init(rawValue:)), let at = row.int("updated_at")
            else { throw SyncStoreError(.corrupt, "mochila_sync_grants") }
            return SyncGrant(peer: peer, epoch: epoch, outgoing: try roots(peer, epoch, "outgoing"),
                             incoming: try roots(peer, epoch, "incoming"), state: state, updatedAt: Self.date(at))
        }
    }

    private func roots(_ peer: SHA256Hex, _ epoch: WireUUID, _ direction: String) throws -> [SyncMessage.SubscribeRoot] {
        try sql.query("SELECT root, recursive FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ? AND direction = ? ORDER BY position",
                      [.text(peer.string), .text(epoch.string), .text(direction)]).map { row in
            guard let id = row.text("root").flatMap(WireUUID.init), let r = row.int("recursive") else {
                throw SyncStoreError(.corrupt, "mochila_sync_grant_roots")
            }
            return SyncMessage.SubscribeRoot(id: id, recursive: r != 0)
        }
    }

    public func grant(peer: SHA256Hex) throws -> SyncGrant? { try grants(peer: peer).last }

    /// Saves the grant as the newest row for the peer. An active grant replaces every other active or revoked epoch
    /// (pending proposals stay); the roots of an epoch are replaced wholesale.
    public func saveGrant(_ grant: SyncGrant) throws {
        try sql.transaction {
            let peer = SyncSQLValue.text(grant.peer.string), epoch = SyncSQLValue.text(grant.epoch.string)
            if grant.state == .active {
                let stale = try sql.query("SELECT epoch FROM mochila_sync_grants WHERE peer = ? AND epoch <> ? AND state IN ('active', 'revoked')",
                                          [peer, epoch])
                for row in stale {
                    let old = SyncSQLValue.text(row.text("epoch") ?? "")
                    try sql.execute("DELETE FROM mochila_sync_grants WHERE peer = ? AND epoch = ?", [peer, old])
                    try sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ?", [peer, old])
                }
            }
            let seq = try sql.query("SELECT COALESCE(MAX(seq), 0) + 1 AS next FROM mochila_sync_grants WHERE peer = ?",
                                    [peer]).first?.int("next") ?? 1
            try sql.execute("INSERT OR REPLACE INTO mochila_sync_grants (peer, epoch, state, updated_at, seq) VALUES (?, ?, ?, ?, ?)",
                            [peer, epoch, .text(grant.state.rawValue), .int(Self.millis(grant.updatedAt)), .int(seq)])
            try sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ?", [peer, epoch])
            for (direction, list) in [("outgoing", grant.outgoing), ("incoming", grant.incoming)] {
                for (i, root) in list.enumerated() {
                    try sql.execute("INSERT INTO mochila_sync_grant_roots (peer, epoch, direction, position, root, recursive) VALUES (?, ?, ?, ?, ?, ?)",
                                    [peer, epoch, .text(direction), .int(Int64(i)), .text(root.id.string),
                                     .int(root.recursive ? 1 : 0)])
                }
            }
        }
    }

    /// Removes one epoch (a cancelled or superseded proposal).
    public func deleteGrant(peer: SHA256Hex, epoch: WireUUID) throws {
        try sql.transaction {
            try sql.execute("DELETE FROM mochila_sync_grants WHERE peer = ? AND epoch = ?", [.text(peer.string), .text(epoch.string)])
            try sql.execute("DELETE FROM mochila_sync_grant_roots WHERE peer = ? AND epoch = ?", [.text(peer.string), .text(epoch.string)])
        }
    }

    // MARK: Revisions

    static func joinIDs(_ ids: [WireUUID]) -> String { ids.map(\.string).joined(separator: ",") }

    static func splitIDs(_ text: String) throws -> [WireUUID] {
        guard !text.isEmpty else { return [] }
        return try text.split(separator: ",").map {
            guard let id = WireUUID(String($0)) else { throw SyncStoreError(.corrupt, "id list") }
            return id
        }
    }

    private func record(row: SyncSQLRow) throws -> SyncRevisionRecord {
        guard let rev = row.text("rev").flatMap(WireUUID.init), let digest = row.text("digest").flatMap(SHA256Hex.init),
              let parents = row.text("parents") else { throw SyncStoreError(.corrupt, "mochila_sync_revisions") }
        return SyncRevisionRecord(rev: rev, parents: try Self.splitIDs(parents), digest: digest)
    }

    private func insertRecord(doc: WireUUID, record: SyncRevisionRecord, kind: SyncHeadKind?, author: WireUUID?) throws {
        let existing = try sql.query("SELECT rev, parents, digest, kind, author FROM mochila_sync_revisions WHERE doc = ? AND rev = ?",
                                     [.text(doc.string), .text(record.rev.string)]).first
        if let existing {
            guard try self.record(row: existing) == record else {
                throw SyncStoreError(.revisionMismatch, "mochila_sync_revisions")
            }
            if let kind, let author, existing.text("kind") == nil {
                try sql.execute("UPDATE mochila_sync_revisions SET kind = ?, author = ? WHERE doc = ? AND rev = ?",
                                [.text(kind.rawValue), .text(author.string), .text(doc.string), .text(record.rev.string)])
            }
            return
        }
        try sql.execute("INSERT INTO mochila_sync_revisions (doc, rev, parents, digest, kind, author) VALUES (?, ?, ?, ?, ?, ?)",
                        [.text(doc.string), .text(record.rev.string), .text(Self.joinIDs(record.parents)),
                         .text(record.digest.string), kind.map { .text($0.rawValue) } ?? .null,
                         author.map { .text($0.string) } ?? .null])
    }

    public func saveRevision(_ revision: SyncStoredRevision) throws {
        try sql.transaction {
            try insertRecord(doc: revision.doc, record: revision.record, kind: revision.kind, author: revision.author)
        }
    }

    public func saveHistory(doc: WireUUID, records: [SyncRevisionRecord]) throws {
        try sql.transaction {
            for record in records { try insertRecord(doc: doc, record: record, kind: nil, author: nil) }
        }
    }

    public func revision(doc: WireUUID, rev: WireUUID) throws -> SyncStoredRevision? {
        guard let row = try sql.query("SELECT * FROM mochila_sync_revisions WHERE doc = ? AND rev = ?",
                                      [.text(doc.string), .text(rev.string)]).first,
              let kind = row.text("kind").flatMap(SyncHeadKind.init(rawValue:)),
              let author = row.text("author").flatMap(WireUUID.init) else { return nil }
        let r = try record(row: row)
        return SyncStoredRevision(doc: doc, rev: r.rev, parents: r.parents, digest: r.digest, kind: kind, author: author)
    }

    /// Breadth-first from `rev` over parents in manifest order, at most `budget` records (the per-round bound).
    public func ancestry(doc: WireUUID, from rev: WireUUID, budget: Int) throws -> [SyncRevisionRecord] {
        var out: [SyncRevisionRecord] = []
        var seen: Set<WireUUID> = [rev]
        var queue = [rev]
        var i = 0
        while i < queue.count, out.count < budget {
            let next = queue[i]
            i += 1
            guard let row = try sql.query("SELECT rev, parents, digest FROM mochila_sync_revisions WHERE doc = ? AND rev = ?",
                                          [.text(doc.string), .text(next.string)]).first else { continue }
            let r = try record(row: row)
            out.append(r)
            for parent in r.parents where seen.insert(parent).inserted { queue.append(parent) }
        }
        return out
    }

    public func heads(doc: WireUUID) throws -> [SyncStoredRevision] {
        try sql.query("SELECT rev FROM mochila_sync_heads WHERE doc = ?", [.text(doc.string)])
            .compactMap { $0.text("rev").flatMap(WireUUID.init) }
            .compactMap { try revision(doc: doc, rev: $0) }
    }

    /// Every document with a head, sorted.
    public func headDocuments() throws -> [WireUUID] {
        try sql.query("SELECT doc FROM mochila_sync_heads ORDER BY doc").compactMap { $0.text("doc").flatMap(WireUUID.init) }
    }

    public func setHead(doc: WireUUID, rev: WireUUID) throws {
        try sql.execute("INSERT INTO mochila_sync_heads (doc, rev) VALUES (?, ?) ON CONFLICT (doc) DO UPDATE SET rev = excluded.rev",
                        [.text(doc.string), .text(rev.string)])
    }

    public func acknowledgedHead(peer: SHA256Hex, doc: WireUUID) throws -> WireUUID? {
        try sql.query("SELECT rev FROM mochila_sync_acks WHERE peer = ? AND doc = ?", [.text(peer.string), .text(doc.string)])
            .first?.text("rev").flatMap(WireUUID.init)
    }

    public func setAcknowledgedHead(peer: SHA256Hex, doc: WireUUID, rev: WireUUID) throws {
        try sql.execute("INSERT INTO mochila_sync_acks (peer, doc, rev) VALUES (?, ?, ?) ON CONFLICT (peer, doc) DO UPDATE SET rev = excluded.rev",
                        [.text(peer.string), .text(doc.string), .text(rev.string)])
    }

    public func manifest(digest: SHA256Hex) throws -> Data? {
        try sql.query("SELECT bytes FROM mochila_sync_manifests WHERE digest = ?", [.text(digest.string)]).first?.blob("bytes")
    }

    public func saveManifest(_ bytes: Data, digest: SHA256Hex) throws {
        try sql.execute("INSERT OR IGNORE INTO mochila_sync_manifests (digest, bytes) VALUES (?, ?)",
                        [.text(digest.string), .blob(bytes)])
    }

    // MARK: Plans

    public func savePlan(_ stored: SyncStoredPlan) throws {
        let p = stored.plan
        try sql.execute("INSERT OR REPLACE INTO mochila_sync_plans (id, peer, direction, doc, base, head, epoch, manifest_hash, bytes, required_types, mode, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                        [.text(p.id.string), .text(stored.peer.string), .text(stored.direction.rawValue),
                         .text(p.doc.string), p.base.map { .text($0.string) } ?? .null, .text(p.head.string),
                         .text(p.epoch.string), .text(p.manifestHash.string), .int(Int64(p.bytes)),
                         .text(p.requiredTypes.joined(separator: ",")), .text(p.mode.rawValue), .text(stored.state)])
    }

    public func plan(id: WireUUID) throws -> SyncStoredPlan? {
        guard let row = try sql.query("SELECT * FROM mochila_sync_plans WHERE id = ?", [.text(id.string)]).first else { return nil }
        guard let peer = row.text("peer").flatMap(SHA256Hex.init),
              let direction = row.text("direction").flatMap(SyncPlanDirection.init(rawValue:)),
              let doc = row.text("doc").flatMap(WireUUID.init), let head = row.text("head").flatMap(WireUUID.init),
              let epoch = row.text("epoch").flatMap(WireUUID.init),
              let hash = row.text("manifest_hash").flatMap(SHA256Hex.init), let bytes = row.int("bytes"),
              let types = row.text("required_types"), let mode = row.text("mode").flatMap(SyncPlanMode.init(rawValue:)),
              let state = row.text("state") else { throw SyncStoreError(.corrupt, "mochila_sync_plans") }
        let plan = SyncMessage.Plan(id: id, doc: doc, base: row.text("base").flatMap(WireUUID.init), head: head,
                                    epoch: epoch, manifestHash: hash, bytes: Int(bytes),
                                    requiredTypes: types.isEmpty ? [] : types.split(separator: ",").map(String.init),
                                    mode: mode)
        return SyncStoredPlan(plan: plan, peer: peer, direction: direction, state: state)
    }

    // MARK: Receipts

    public func receipt(plan: WireUUID) throws -> SyncStoredReceipt? {
        guard let row = try sql.query("SELECT * FROM mochila_sync_receipts WHERE plan = ?", [.text(plan.string)]).first else {
            return nil
        }
        guard let peer = row.text("peer").flatMap(SHA256Hex.init), let doc = row.text("doc").flatMap(WireUUID.init),
              let head = row.text("head").flatMap(WireUUID.init),
              let hash = row.text("manifest_hash").flatMap(SHA256Hex.init), let kind = row.text("outcome"),
              let detail = row.text("detail"), let at = row.int("at") else {
            throw SyncStoreError(.corrupt, "mochila_sync_receipts")
        }
        let outcome: SyncReceiptOutcome
        switch kind {
        case "committed": outcome = .committed
        case "stored": outcome = .stored
        case "conflict": outcome = .conflict(heads: try Self.splitIDs(detail))
        case "rejected":
            guard let code = SyncErrorCode(rawValue: detail) else { throw SyncStoreError(.corrupt, "mochila_sync_receipts") }
            outcome = .rejected(code)
        default: throw SyncStoreError(.corrupt, "mochila_sync_receipts")
        }
        return SyncStoredReceipt(plan: plan, peer: peer, doc: doc, head: head, manifestHash: hash, outcome: outcome,
                                 at: Self.date(at))
    }

    /// Saves the durable outcome of a plan. A reused plan ID with different peer, doc, head or manifest throws
    /// `receiptMismatch`. Committed and stored are final and kept, so replay is stable; a conflict or a rejection is
    /// replaced by the next decision (WIRE «Session engine» 10: a held deletion is retried).
    public func saveReceipt(_ receipt: SyncStoredReceipt) throws {
        try sql.transaction {
            if let old = try self.receipt(plan: receipt.plan) {
                guard old.peer == receipt.peer, old.doc == receipt.doc, old.head == receipt.head,
                      old.manifestHash == receipt.manifestHash else {
                    throw SyncStoreError(.receiptMismatch, "mochila_sync_receipts")
                }
                // Committed and stored are final; a conflict or a rejection is replaced by the next decision.
                switch old.outcome {
                case .committed, .stored: return
                case .conflict, .rejected: break
                }
            }
            let (kind, detail): (String, String)
            switch receipt.outcome {
            case .committed: (kind, detail) = ("committed", "")
            case .stored: (kind, detail) = ("stored", "")
            case .conflict(let heads): (kind, detail) = ("conflict", Self.joinIDs(heads))
            case .rejected(let code): (kind, detail) = ("rejected", code.rawValue)
            }
            try sql.execute("INSERT OR REPLACE INTO mochila_sync_receipts (plan, peer, doc, head, manifest_hash, outcome, detail, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                            [.text(receipt.plan.string), .text(receipt.peer.string), .text(receipt.doc.string),
                             .text(receipt.head.string), .text(receipt.manifestHash.string), .text(kind), .text(detail),
                             .int(Self.millis(receipt.at))])
        }
    }

    // MARK: Mappings

    public func logicalID(kind: String, local: String) throws -> WireUUID? {
        try sql.query("SELECT logical FROM mochila_sync_mappings WHERE namespace = ? AND local_id = ?", [.text(kind), .text(local)])
            .first?.text("logical").flatMap(WireUUID.init)
    }

    public func localID(kind: String, logical: WireUUID) throws -> String? {
        try sql.query("SELECT local_id FROM mochila_sync_mappings WHERE namespace = ? AND logical = ?",
                      [.text(kind), .text(logical.string)]).first?.text("local_id")
    }

    /// Idempotent for the same pair; mapping either side to something else throws `mappingConflict`.
    public func map(kind: String, local: String, logical: WireUUID) throws {
        let byLocal = try logicalID(kind: kind, local: local)
        let byLogical = try localID(kind: kind, logical: logical)
        if byLocal == logical && byLogical == local { return }
        guard byLocal == nil, byLogical == nil else { throw SyncStoreError(.mappingConflict, "mochila_sync_mappings") }
        try sql.execute("INSERT INTO mochila_sync_mappings (namespace, local_id, logical) VALUES (?, ?, ?)",
                        [.text(kind), .text(local), .text(logical.string)])
    }

    // MARK: Pending transfers

    /// Staged file name of an object, relative to the staging directory.
    public static func stagedName(_ hash: SHA256Hex) -> String { hash.string + ".part" }

    public func pendingTransfers(peer: SHA256Hex) throws -> [SyncPendingTransfer] {
        try sql.query("SELECT * FROM mochila_sync_pending WHERE peer = ? ORDER BY plan, hash", [.text(peer.string)]).map(pending(row:))
    }

    /// Every pending transfer, for orphan cleanup of the staging directory.
    public func allPendingTransfers() throws -> [SyncPendingTransfer] {
        try sql.query("SELECT * FROM mochila_sync_pending ORDER BY plan, hash").map(pending(row:))
    }

    private func pending(row: SyncSQLRow) throws -> SyncPendingTransfer {
        guard let plan = row.text("plan").flatMap(WireUUID.init), let peer = row.text("peer").flatMap(SHA256Hex.init),
              let hash = row.text("hash").flatMap(SHA256Hex.init), let bytes = row.int("bytes"),
              let received = row.int("received") else { throw SyncStoreError(.corrupt, "mochila_sync_pending") }
        return SyncPendingTransfer(plan: plan, peer: peer, hash: hash, bytes: Int(bytes), received: Int(received))
    }

    public func savePendingTransfer(_ t: SyncPendingTransfer) throws {
        try sql.execute("INSERT OR REPLACE INTO mochila_sync_pending (plan, hash, peer, bytes, received, path) VALUES (?, ?, ?, ?, ?, ?)",
                        [.text(t.plan.string), .text(t.hash.string), .text(t.peer.string), .int(Int64(t.bytes)),
                         .int(Int64(t.received)), .text(Self.stagedName(t.hash))])
    }

    public func removePendingTransfer(plan: WireUUID, hash: SHA256Hex) throws {
        try sql.execute("DELETE FROM mochila_sync_pending WHERE plan = ? AND hash = ?", [.text(plan.string), .text(hash.string)])
    }

    public func pendingTransfers(peer: SHA256Hex, hash: SHA256Hex) throws -> [SyncPendingTransfer] {
        try sql.query("SELECT * FROM mochila_sync_pending WHERE peer = ? AND hash = ? ORDER BY plan",
                      [.text(peer.string), .text(hash.string)]).map(pending(row:))
    }

    public func removePendingTransfers(peer: SHA256Hex, plan: WireUUID?, hashes: Set<SHA256Hex>) throws {
        if let plan {
            try sql.execute("DELETE FROM mochila_sync_pending WHERE peer = ? AND plan = ?", [.text(peer.string), .text(plan.string)])
        }
        for hash in hashes {
            try sql.execute("DELETE FROM mochila_sync_pending WHERE peer = ? AND hash = ?", [.text(peer.string), .text(hash.string)])
        }
    }

    // MARK: Reviews

    private func review(row: SyncSQLRow) throws -> SyncReviewRecord {
        guard let id = row.text("id").flatMap(WireUUID.init), let doc = row.text("doc").flatMap(WireUUID.init),
              let l = row.text("local_head").flatMap(WireUUID.init), let r = row.text("remote_head").flatMap(WireUUID.init),
              let peer = row.text("peer").flatMap(SHA256Hex.init),
              let state = row.text("state").flatMap(SyncReviewRecord.State.init(rawValue:)), let at = row.int("opened_at")
        else { throw SyncStoreError(.corrupt, "mochila_sync_reviews") }
        return SyncReviewRecord(id: id, doc: doc, localHead: l, remoteHead: r, peer: peer, state: state, openedAt: Self.date(at))
    }

    public func reviews() throws -> [SyncReviewRecord] {
        try sql.query("SELECT * FROM mochila_sync_reviews ORDER BY opened_at, id").map(review(row:))
    }

    public func review(id: WireUUID) throws -> SyncReviewRecord? {
        try sql.query("SELECT * FROM mochila_sync_reviews WHERE id = ?", [.text(id.string)]).first.map(review(row:))
    }

    public func saveReview(_ r: SyncReviewRecord) throws {
        try sql.execute("INSERT OR REPLACE INTO mochila_sync_reviews (id, doc, local_head, remote_head, peer, state, opened_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                        [.text(r.id.string), .text(r.doc.string), .text(r.localHead.string), .text(r.remoteHead.string),
                         .text(r.peer.string), .text(r.state.rawValue), .int(Self.millis(r.openedAt))])
    }

    // MARK: Trash

    private func marker(row: SyncSQLRow) throws -> SyncTrashMarker {
        guard let doc = row.text("doc").flatMap(WireUUID.init), let del = row.text("deletion").flatMap(WireUUID.init),
              let affected = row.text("affected"), let at = row.int("received_at"), let r = row.int("restorable")
        else { throw SyncStoreError(.corrupt, "mochila_sync_trash") }
        return SyncTrashMarker(doc: doc, deletion: del, affected: try Self.splitIDs(affected), receivedAt: Self.date(at),
                               restorable: r != 0)
    }

    public func trashMarkers() throws -> [SyncTrashMarker] {
        try sql.query("SELECT * FROM mochila_sync_trash ORDER BY received_at, doc").map(marker(row:))
    }

    public func saveTrashMarker(_ m: SyncTrashMarker) throws {
        try sql.execute("INSERT OR REPLACE INTO mochila_sync_trash (doc, deletion, affected, received_at, restorable) VALUES (?, ?, ?, ?, ?)",
                        [.text(m.doc.string), .text(m.deletion.string), .text(Self.joinIDs(m.affected)),
                         .int(Self.millis(m.receivedAt)), .int(m.restorable ? 1 : 0)])
    }

    public func expireTrash(now: Date) throws -> [WireUUID] {
        try sql.transaction {
            let cutoff = Self.millis(now) - Int64(SyncTrashMarker.retention * 1000)
            let docs = try sql.query("SELECT doc FROM mochila_sync_trash WHERE restorable = 1 AND received_at <= ? ORDER BY doc",
                                     [.int(cutoff)]).compactMap { $0.text("doc").flatMap(WireUUID.init) }
            try sql.execute("UPDATE mochila_sync_trash SET restorable = 0 WHERE restorable = 1 AND received_at <= ?", [.int(cutoff)])
            return docs
        }
    }

    // MARK: Scope exits and move groups

    public func saveScopeExit(peer: SHA256Hex, doc: WireUUID, rev: WireUUID, at: Date) throws {
        try sql.execute("INSERT OR REPLACE INTO mochila_sync_scope_exits (peer, doc, rev, at) VALUES (?, ?, ?, ?)",
                        [.text(peer.string), .text(doc.string), .text(rev.string), .int(Self.millis(at))])
    }

    public func scopeExit(peer: SHA256Hex, doc: WireUUID) throws -> WireUUID? {
        try sql.query("SELECT rev FROM mochila_sync_scope_exits WHERE peer = ? AND doc = ?", [.text(peer.string), .text(doc.string)])
            .first?.text("rev").flatMap(WireUUID.init)
    }

    /// Maps a move group member to its projected revision; `source` is the local change it projects. Reused on retry.
    public func saveMoveMember(group: WireUUID, doc: WireUUID, rev: WireUUID, source: String) throws {
        try sql.execute("INSERT OR REPLACE INTO mochila_sync_move_groups (grp, doc, rev, source) VALUES (?, ?, ?, ?)",
                        [.text(group.string), .text(doc.string), .text(rev.string), .text(source)])
    }

    public func moveGroup(_ group: WireUUID) throws -> [(doc: WireUUID, rev: WireUUID)] {
        try sql.query("SELECT doc, rev FROM mochila_sync_move_groups WHERE grp = ? ORDER BY doc", [.text(group.string)])
            .compactMap { row in
                guard let d = row.text("doc").flatMap(WireUUID.init), let r = row.text("rev").flatMap(WireUUID.init) else { return nil }
                return (d, r)
            }
    }

    // MARK: Time

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ millis: Int64) -> Date { Date(timeIntervalSince1970: Double(millis) / 1000) }
}
