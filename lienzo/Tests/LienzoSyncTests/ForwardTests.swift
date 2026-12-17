import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// A device forwards a board whose child it has not received yet without cutting the link (A -> B -> C).
final class ForwardTests: LienzoSyncTestCase {
    let rev = WireUUID("11111111-1111-4111-8111-111111111111")!
    let author = WireUUID("22222222-2222-4222-8222-222222222222")!

    func testForwardingKeepsTargetsThatHaveNotArrived() throws {
        let fixture = try SyncFixtures.load("board.json")
        try SyncFixtures.seed(fixture, into: store, ids: adapter.ids)
        let e = fixture["export"]!
        let visible = Set((e["visible"]?.arrayValue ?? []).map { WireUUID($0.stringValue!)! })
        let doc = WireUUID(e["doc"]!.stringValue!)!
        let original = try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible))
        let b = try Replica()
        XCTAssertEqual(try b.apply(original, from: adapter), .applied)
        let forwarded = try b.export(doc, rev: rev, author: author, visible: visible)
        XCTAssertEqual(SyncFixtures.summary(forwarded), SyncFixtures.summary(original))
        XCTAssertEqual(forwarded.digest, original.digest)
        // Still redacted for a receiver that may not see the child.
        let narrow = try b.export(doc, rev: rev, author: author, visible: [doc])
        XCTAssertNotEqual(narrow.digest, original.digest)
    }
}
