import Foundation
import XCTest
@testable import MochilaSyncCore

/// The engine store over SyncSQL (twin of StoreTest.kt). The schema golden is shared with Kotlin.
final class StoreTests: XCTestCase {
    private struct Boom: Error {}

    static func uuid(_ label: String) -> WireUUID {
        let h = SHA256Hex.digest(of: Data(label.utf8)).string
        let a = Array(h)
        return WireUUID("\(String(a[0..<8]))-\(String(a[8..<12]))-\(String(a[12..<16]))-\(String(a[16..<20]))-\(String(a[20..<32]))")!
    }

    static func hash(_ label: String) -> SHA256Hex { SHA256Hex.digest(of: Data(label.utf8)) }

    private func store(_ path: String = ":memory:") throws -> SQLSyncStore {
        let s = SQLSyncStore(sql: try SyncSQLiteConnection(path: path))
        try s.enable()
        return s
    }

    /// sqlite_master rows of the engine tables, one per line: type|name|tbl_name|sql.
    static func master(_ sql: SyncSQL) throws -> String {
        try sql.query("SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name LIKE 'mochila_sync_%' OR tbl_name LIKE 'mochila_sync_%' ORDER BY type, name")
            .map { row in
                let s: String = { if case .text(let t) = row["sql"] { return t } else { return "NULL" } }()
                return [row.text("type") ?? "", row.text("name") ?? "", row.text("tbl_name") ?? "", s].joined(separator: "|")
            }.joined(separator: "\n") + "\n"
    }

    func testEmbeddedSchemaMatchesTheCorpus() throws {
        let file = String(decoding: try Corpus.data("schema-sync.sql"), as: UTF8.self)
        XCTAssertEqual(SQLSyncStore.schema + "\n", file)
    }

    func testSchemaMatchesTheSharedGolden() throws {
        let s = try store()
        let golden = String(decoding: try Corpus.data("schema-sync.golden.txt"), as: UTF8.self)
        XCTAssertEqual(try Self.master(s.sql), golden)
    }

    func testEnableIsIdempotentAndKeepsTheInstallation() throws {
        let sql = try SyncSQLiteConnection(path: ":memory:")
        let s = SQLSyncStore(sql: sql)
        XCTAssertFalse(try s.isEnabled())
        XCTAssertThrowsError(try s.installation()) { XCTAssertEqual(($0 as? SyncStoreError)?.code, .notEnabled) }
        try s.enable()
        let id = try s.installation()
        let before = try Self.master(sql)
        try s.enable()
        XCTAssertEqual(try s.installation(), id)
        XCTAssertEqual(try Self.master(sql), before)
        XCTAssertTrue(try s.isEnabled())
    }

    func testRollbackLeavesNoPartialPlanReceiptOrMapping() throws {
        let s = try store()
        let plan = SyncMessage.Plan(id: Self.uuid("plan:1"), doc: Self.uuid("doc:1"), base: nil, head: Self.uuid("rev:1"),
                                    epoch: Self.uuid("epoch:1"), manifestHash: Self.hash("m"), bytes: 10,
                                    requiredTypes: ["fake.note.v1"], mode: .apply)
        XCTAssertThrowsError(try s.transaction {
            try s.savePlan(SyncStoredPlan(plan: plan, peer: Self.hash("peer"), direction: .incoming, state: "queued"))
            try s.saveReceipt(SyncStoredReceipt(plan: plan.id, peer: Self.hash("peer"), doc: plan.doc, head: plan.head,
                                                manifestHash: plan.manifestHash, outcome: .committed, at: Date()))
            try s.map(kind: "note", local: "7", logical: Self.uuid("note:7"))
            throw Boom()
        } as Void)
        XCTAssertNil(try s.plan(id: plan.id))
        XCTAssertNil(try s.receipt(plan: plan.id))
        XCTAssertNil(try s.logicalID(kind: "note", local: "7"))
        try s.savePlan(SyncStoredPlan(plan: plan, peer: Self.hash("peer"), direction: .incoming, state: "queued"))
        XCTAssertEqual(try s.plan(id: plan.id)?.plan, plan)
    }

    func testReceiptReplayAndReusedIDWithChangedFields() throws {
        let s = try store()
        let r = SyncStoredReceipt(plan: Self.uuid("plan:1"), peer: Self.hash("peer"), doc: Self.uuid("doc:1"),
                                  head: Self.uuid("rev:2"), manifestHash: Self.hash("m2"),
                                  outcome: .committed, at: Date(timeIntervalSince1970: 5))
        try s.saveReceipt(r)
        var replay = r
        replay.outcome = .conflict(heads: [Self.uuid("rev:1"), Self.uuid("rev:2")])
        try s.saveReceipt(replay)
        XCTAssertEqual(try s.receipt(plan: r.plan), r, "a final outcome is kept on replay")
        // A conflict is not final (RFC «Compare current heads again after replay»): the next decision replaces it.
        var held = r
        held.plan = Self.uuid("plan:3")
        held.outcome = .conflict(heads: [Self.uuid("rev:1"), Self.uuid("rev:2")])
        try s.saveReceipt(held)
        held.outcome = .committed
        try s.saveReceipt(held)
        XCTAssertEqual(try s.receipt(plan: held.plan)?.outcome, .committed, "a held plan may apply later")
        var changed = r
        changed.manifestHash = Self.hash("other")
        XCTAssertThrowsError(try s.saveReceipt(changed)) {
            XCTAssertEqual(($0 as? SyncStoreError)?.code, .receiptMismatch)
        }
        var rejected = r
        rejected.plan = Self.uuid("plan:2")
        rejected.outcome = .rejected(.unsupportedType)
        try s.saveReceipt(rejected)
        XCTAssertEqual(try s.receipt(plan: rejected.plan)?.outcome, .rejected(.unsupportedType))
        rejected.outcome = .committed
        try s.saveReceipt(rejected)
        XCTAssertEqual(try s.receipt(plan: rejected.plan)?.outcome, .committed, "a rejection may be retried")
    }

    func testMappingsAreUniqueInBothDirections() throws {
        let s = try store()
        try s.map(kind: "page", local: "1", logical: Self.uuid("a"))
        try s.map(kind: "page", local: "1", logical: Self.uuid("a"))
        try s.map(kind: "card", local: "1", logical: Self.uuid("a"))
        for (local, logical) in [("1", Self.uuid("b")), ("2", Self.uuid("a"))] {
            XCTAssertThrowsError(try s.map(kind: "page", local: local, logical: logical)) {
                XCTAssertEqual(($0 as? SyncStoreError)?.code, .mappingConflict)
            }
        }
        XCTAssertEqual(try s.localID(kind: "page", logical: Self.uuid("a")), "1")
        XCTAssertEqual(try s.logicalID(kind: "card", local: "1"), Self.uuid("a"))
    }

    func testStagedPrefixSurvivesAReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("lib.sqlite").path
        let t = SyncPendingTransfer(plan: Self.uuid("plan:1"), peer: Self.hash("peer"), hash: Self.hash("obj"),
                                    bytes: 1000, received: 400)
        do {
            let s = try store(path)
            try s.savePendingTransfer(t)
        }
        let s = try store(path)
        XCTAssertEqual(try s.pendingTransfers(peer: Self.hash("peer")), [t])
        try s.removePendingTransfer(plan: t.plan, hash: t.hash)
        XCTAssertEqual(try s.allPendingTransfers(), [])
    }

    /// The per-object lookup and the per-plan removal the session uses instead of scanning every pending row
    /// (a 600-object plan used to rescan all rows once per object). They never touch another peer's rows.
    func testPendingLookupsAndRemovalAreKeyedByPeerHashAndPlan() throws {
        let s = try store()
        let (p1, p2, p3, other) = (Self.uuid("plan:1"), Self.uuid("plan:2"), Self.uuid("plan:3"), Self.hash("other"))
        func t(_ plan: WireUUID, _ peer: String, _ obj: String) -> SyncPendingTransfer {
            SyncPendingTransfer(plan: plan, peer: Self.hash(peer), hash: Self.hash(obj), bytes: 10, received: 5)
        }
        for row in [t(p2, "peer", "x"), t(p1, "peer", "x"), t(p1, "peer", "y"), t(p2, "peer", "z"), t(p3, "other", "x")] {
            try s.savePendingTransfer(row)
        }
        XCTAssertEqual(try s.pendingTransfers(peer: Self.hash("peer"), hash: Self.hash("x")), [t(p1, "peer", "x"), t(p2, "peer", "x")])
        XCTAssertEqual(try s.pendingTransfers(peer: Self.hash("peer"), hash: Self.hash("w")), [])
        try s.removePendingTransfers(peer: Self.hash("peer"), plan: p1, hashes: [Self.hash("z")])
        XCTAssertEqual(try s.pendingTransfers(peer: Self.hash("peer")), [t(p2, "peer", "x")])
        try s.removePendingTransfers(peer: Self.hash("peer"), plan: nil, hashes: [Self.hash("x")])
        XCTAssertEqual(try s.pendingTransfers(peer: Self.hash("peer")), [])
        XCTAssertEqual(try s.pendingTransfers(peer: other), [t(p3, "other", "x")])
    }

    func testAncestryIsBoundedAt4096() throws {
        let s = try store()
        let doc = Self.uuid("doc:long")
        var parent: WireUUID?
        let author = Self.uuid("author")
        try s.transaction {
            for i in 0..<5000 {
                let rev = Self.uuid("rev:\(i)")
                try s.saveRevision(SyncStoredRevision(doc: doc, rev: rev, parents: parent.map { [$0] } ?? [],
                                                      digest: Self.hash("manifest:\(i)"), kind: .update, author: author))
                parent = rev
            }
        }
        let records = try s.ancestry(doc: doc, from: parent!, budget: SyncRevisionGraph.maxRevisionsPerRound)
        XCTAssertEqual(records.count, 4096)
        XCTAssertEqual(records.first?.rev, parent)
        XCTAssertEqual(try s.ancestry(doc: doc, from: Self.uuid("rev:2"), budget: 4096).map(\.rev),
                       [Self.uuid("rev:2"), Self.uuid("rev:1"), Self.uuid("rev:0")])
    }

    func testRevisionsAreIdempotentAndRejectAChangedDigest() throws {
        let s = try store()
        let r = SyncStoredRevision(doc: Self.uuid("d"), rev: Self.uuid("r"), parents: [], digest: Self.hash("x"),
                                   kind: .update, author: Self.uuid("a"))
        try s.saveHistory(doc: r.doc, records: [r.record])
        XCTAssertNil(try s.revision(doc: r.doc, rev: r.rev), "history alone has no kind or author")
        try s.saveRevision(r)
        try s.saveRevision(r)
        XCTAssertEqual(try s.revision(doc: r.doc, rev: r.rev), r)
        var bad = r
        bad.digest = Self.hash("y")
        XCTAssertThrowsError(try s.saveRevision(bad))
        try s.setHead(doc: r.doc, rev: r.rev)
        XCTAssertEqual(try s.heads(doc: r.doc), [r])
    }

    func testGrantsReplaceOnlyWhenActiveAndRevokeImmediately() throws {
        let s = try store()
        let peer = Self.hash("peer")
        let root = SyncMessage.SubscribeRoot(id: Self.uuid("root"), recursive: true)
        let e1 = SyncGrant(peer: peer, epoch: Self.uuid("e1"), outgoing: [root], incoming: [], state: .active, updatedAt: Date(timeIntervalSince1970: 1))
        try s.saveGrant(e1)
        var e2 = SyncGrant(peer: peer, epoch: Self.uuid("e2"), outgoing: [root], incoming: [root], state: .proposed, updatedAt: Date(timeIntervalSince1970: 2))
        try s.saveGrant(e2)
        XCTAssertEqual(try s.grants(peer: peer).map(\.epoch), [e1.epoch, e2.epoch])
        XCTAssertEqual(try s.grant(peer: peer), e2)
        e2.state = .active
        try s.saveGrant(e2)
        XCTAssertEqual(try s.grants(peer: peer), [e2])
        e2.state = .revoked
        try s.saveGrant(e2)
        XCTAssertEqual(try s.grant(peer: peer)?.state, .revoked)
        try s.trust(SyncPeer(pin: peer, installation: Self.uuid("inst"), name: "iPad", platform: .ipad,
                             pairedAt: Date(timeIntervalSince1970: 3)))
        try s.forget(pin: peer)
        XCTAssertNil(try s.grant(peer: peer))
        XCTAssertNil(try s.peer(pin: peer))
    }

    /// Security review round 2: re-pairing an installation under a new key replaces the old pin and its grants in the
    /// same transaction; another installation is untouched.
    func testTrustingANewKeyForAKnownInstallationReplacesTheOldPin() throws {
        let s = try store()
        let old = Self.hash("old"), new = Self.hash("new"), other = Self.hash("other")
        let inst = Self.uuid("inst"), at = Date(timeIntervalSince1970: 1)
        let root = SyncMessage.SubscribeRoot(id: Self.uuid("root"), recursive: true)
        try s.trust(SyncPeer(pin: old, installation: inst, name: "iPad", platform: .ipad, pairedAt: at))
        try s.trust(SyncPeer(pin: other, installation: Self.uuid("inst2"), name: "Mac", platform: .mac, pairedAt: at))
        try s.saveGrant(SyncGrant(peer: old, epoch: Self.uuid("e"), outgoing: [root], incoming: [], state: .active, updatedAt: at))
        let replacement = SyncPeer(pin: new, installation: inst, name: "iPad", platform: .ipad, pairedAt: at)
        XCTAssertEqual(try s.replacedPins(for: replacement), [old])
        try s.trust(replacement)
        XCTAssertEqual(Set(try s.peers().map(\.pin)), [new, other])
        XCTAssertEqual(try s.grants(peer: old), [])
        XCTAssertEqual(try s.replacedPins(for: replacement), [])
    }

    func testTrashExpiryKeepsMarkers() throws {
        let s = try store()
        let m = SyncTrashMarker(doc: Self.uuid("d"), deletion: Self.uuid("r"), affected: [Self.uuid("d")],
                                receivedAt: Date(timeIntervalSince1970: 0), restorable: true)
        try s.saveTrashMarker(m)
        XCTAssertEqual(try s.expireTrash(now: Date(timeIntervalSince1970: 29 * 86400)), [])
        XCTAssertEqual(try s.expireTrash(now: Date(timeIntervalSince1970: 30 * 86400)), [m.doc])
        XCTAssertEqual(try s.trashMarkers().map(\.restorable), [false])
    }

    func testCapacityEstimatorDeduplicatesAndBlocksTheTemporaryStorageCase() {
        let est = SyncDefaultCapacityEstimator(safetyReserveBytes: 0)
        let h1 = Self.hash("1"), h2 = Self.hash("2")
        let plans = [
            SyncPlanCost(plan: Self.uuid("p1"), objects: [.init(hash: h1, bytes: 30_000_000), .init(hash: h2, bytes: 20_000_000)],
                         apply: SyncApplyCost(scratchBytes: 5_000_000, finalCopyBytes: 0, journalBytes: 15_000_000)),
            SyncPlanCost(plan: Self.uuid("p2"), objects: [.init(hash: h1, bytes: 30_000_000)], apply: .zero),
        ]
        let e = est.estimate(plans: plans, held: { _ in 0 }, freeBytes: 60_000_000)
        XCTAssertEqual([e.downloadBytes, e.peakBytes], [50_000_000, 70_000_000])
        XCTAssertFalse(e.ready)
        let held = est.estimate(plans: plans, held: { $0 == h2 ? 20_000_000 : 0 }, freeBytes: 60_000_000)
        XCTAssertEqual(held.downloadBytes, 30_000_000)
        XCTAssertTrue(held.ready)
        let unknown = est.estimate(plans: [SyncPlanCost(plan: Self.uuid("p"), objects: [],
                                                        apply: SyncApplyCost(scratchBytes: nil, finalCopyBytes: 0, journalBytes: 0))],
                                   held: { _ in 0 }, freeBytes: 1)
        XCTAssertFalse(unknown.measured)
    }
}
