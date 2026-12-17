import Foundation
import XCTest
@testable import MochilaSyncCore

/// Corpus-driven: conformance/reconcile (decisions, subtree verdicts and derived IDs), shared with ReconcileTest.kt.
final class ReconcileTests: XCTestCase {
    static func doc(_ label: String) -> WireUUID {
        let h = Array(SHA256Hex.digest(of: Array("doc:\(label)".utf8)).string.utf8.prefix(32))
        func part(_ r: Range<Int>) -> String { String(decoding: h[r], as: UTF8.self) }
        return WireUUID("\(part(0..<8))-\(part(8..<12))-\(part(12..<16))-\(part(16..<20))-\(part(20..<32))")!
    }

    static func relation(_ name: String) -> SyncRevisionRelation? {
        switch name {
        case "same": .same
        case "ancestor": .ancestor
        case "descendant": .descendant
        case "divergent": .divergent(base: doc("base"))
        case "unknown_base": .unknownBase(.disjoint)
        case "needs_history": .needsHistory([doc("missing")])
        case "abort": .abort(.cycle)
        case "absent": nil
        default: fatalError("unknown relation \(name)")
        }
    }

    static func action(_ label: String) -> SyncReconcileAction {
        switch label {
        case "acknowledge": .acknowledge
        case "pull": .pull
        case "push": .push
        case "trash": .trash
        case "keep_deleted": .keepDeleted
        case "history": .requestHistory([])
        default:
            if label.hasPrefix("review:") { .review(SyncReviewReason(rawValue: String(label.dropFirst(7)))!) }
            else { .abort(SyncRevisionRelation.Abort(rawValue: String(label.dropFirst(6)))!) }
        }
    }

    func testDecisions() throws {
        let corpus = try Corpus.json("reconcile/decisions.json")
        let cases = try XCTUnwrap(corpus["cases"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(cases.count, 20)
        for c in cases {
            let name = try XCTUnwrap(c["name"]?.stringValue)
            let relation = Self.relation(try XCTUnwrap(c["relation"]?.stringValue))
            let local = c["local"]?.stringValue.flatMap(SyncHeadKind.init(rawValue:))
            let remote = try XCTUnwrap(c["remote"]?.stringValue.flatMap(SyncHeadKind.init(rawValue:)))
            let marker = c["marker"]?.stringValue.flatMap(SyncMarkerState.init(rawValue:))
            let action = SyncReconciler.decide(relation: relation, localKind: local, remoteKind: remote, marker: marker)
            XCTAssertEqual(action.label, c["action"]?.stringValue, name)
        }
    }

    func testSubtreeVerdicts() throws {
        let corpus = try Corpus.json("reconcile/decisions.json")
        for c in try XCTUnwrap(corpus["subtree"]?.arrayValue) {
            let name = try XCTUnwrap(c["name"]?.stringValue)
            let docs = try XCTUnwrap(c["documents"]?.arrayValue).compactMap(\.stringValue).map(Self.doc)
            var actions: [WireUUID: SyncReconcileAction] = [:]
            for member in try XCTUnwrap(c["actions"]?.membersValue) {
                actions[Self.doc(member.key)] = Self.action(try XCTUnwrap(member.value.stringValue))
            }
            let result = try XCTUnwrap(c["result"]?.arrayValue).compactMap(\.stringValue).map(Self.doc).sorted()
            switch (SyncSubtreeCheck.evaluate(documents: docs, actions: actions), c["verdict"]?.stringValue) {
            case (.apply(let trash), "apply"): XCTAssertEqual(trash, result, name)
            case (.hold(let diverged), "hold"): XCTAssertEqual(diverged, result, name)
            case (.needsHistory(let missing), "history"): XCTAssertEqual(missing.keys.sorted(), result, name)
            case (let verdict, let expected): XCTFail("\(name): \(verdict) is not \(expected ?? "?")")
            }
        }
    }

    func testDerivedIDs() throws {
        let corpus = try Corpus.json("reconcile/ids.json")
        func uuid(_ value: SyncJSON?) throws -> WireUUID { try XCTUnwrap(value?.stringValue.flatMap(WireUUID.init)) }
        for v in try XCTUnwrap(corpus["uuid"]?.arrayValue) {
            XCTAssertEqual(SyncDerivedID.uuid(try XCTUnwrap(v["label"]?.stringValue)), try uuid(v["uuid"]))
        }
        for v in try XCTUnwrap(corpus["review"]?.arrayValue) {
            XCTAssertEqual(SyncDerivedID.review(doc: try uuid(v["doc"]), try uuid(v["a"]), try uuid(v["b"])),
                           try uuid(v["id"]))
        }
        let installation = try uuid(corpus["installation"])
        let resolution = try XCTUnwrap(corpus["resolution"])
        XCTAssertEqual(SyncDerivedID.resolution(installation: installation, review: try uuid(resolution["review"])),
                       try uuid(resolution["rev"]))
        let fork = try XCTUnwrap(corpus["fork"])
        XCTAssertEqual(SyncDerivedID.fork(installation: installation, review: try uuid(fork["review"])),
                       try uuid(fork["doc"]))
        XCTAssertEqual(SyncDerivedID.forkRevision(installation: installation, review: try uuid(fork["review"])),
                       try uuid(fork["rev"]))
        let restore = try XCTUnwrap(corpus["restore"])
        XCTAssertEqual(SyncDerivedID.restore(installation: installation, deletion: try uuid(restore["deletion"])),
                       try uuid(restore["rev"]))
    }

    func testOnlyDeleteManifestsDeleteAndOnlyHeldDocuments() throws {
        let a = WireUUID.random(), folder = Self.doc("folder"), nb1 = Self.doc("nb1"), other = Self.doc("other")
        let delete = SyncManifest(app: "libreta", doc: folder, rev: a, author: a, parents: [], kind: .delete,
                                  root: nil, records: [], affected: [nb1, other].sorted(), group: nil)
        XCTAssertEqual(SyncSubtreeCheck.deletedDocuments(delete, held: [folder, nb1]), [folder, nb1].sorted())
        // An update that drops its reference to `nb1` never deletes it.
        var update = delete
        update.kind = .update
        update.affected = []
        XCTAssertEqual(SyncSubtreeCheck.deletedDocuments(update, held: [folder, nb1]), [])
    }

    func testReceiptMatchingAndReplay() throws {
        let plan = SyncMessage.Plan(id: .random(), doc: .random(), base: nil, head: .random(), epoch: .random(),
                                    manifestHash: SHA256Hex.digest(of: Array("m".utf8)), bytes: 1, requiredTypes: [],
                                    mode: .review)
        let receipt = SyncMessage.Receipt(id: plan.id, doc: plan.doc, head: plan.head, manifestHash: plan.manifestHash)
        XCTAssertTrue(SyncReceiptCheck.matches(receipt, plan))
        var other = receipt
        other.head = .random()
        XCTAssertFalse(SyncReceiptCheck.matches(other, plan))

        let peer = SHA256Hex.digest(of: Array("peer".utf8))
        XCTAssertNil(try SyncReceiptCheck.replay(plan, peer: peer, stored: nil))
        let stored = SyncStoredReceipt(plan: plan.id, peer: peer, doc: plan.doc, head: plan.head,
                                       manifestHash: plan.manifestHash, outcome: .stored, at: Date())
        XCTAssertEqual(try SyncReceiptCheck.replay(plan, peer: peer, stored: stored), stored)
        var changed = plan
        changed.manifestHash = SHA256Hex.digest(of: Array("n".utf8))
        XCTAssertThrowsError(try SyncReceiptCheck.replay(changed, peer: peer, stored: stored)) {
            XCTAssertEqual($0 as? SyncReconcileError, .replayMismatch(plan: plan.id))
            XCTAssertEqual(($0 as? SyncReconcileError)?.code, .invalidObject)
        }
    }
}
