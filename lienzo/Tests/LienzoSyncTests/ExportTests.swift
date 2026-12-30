import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// M19: board documents export to logical records (conformance/sync/board.json), identical from Swift and Kotlin.
final class ExportTests: LienzoSyncTestCase {
    func seeded() throws -> (JSONValue, SyncExportedRevision) {
        let fixture = try SyncFixtures.load("board.json")
        try SyncFixtures.seed(fixture, into: store, ids: adapter.ids)
        return (fixture, try SyncFixtures.export(fixture, adapter: adapter))
    }

    func testFixtureExportsTheExpectedRecords() throws {
        let (_, r) = try seeded()
        try SyncFixtures.check(SyncFixtures.summary(r), against: "board.expected.json")
        // The manifest is canonical, validates and declares exactly the types of its records.
        let decoded = try SyncManifestCodec.decode(r.manifestBytes, expecting: SyncProtocolID(app: "lienzo"))
        XCTAssertEqual(decoded, r.manifest)
        // Every advertised type (conformance/sync-types.txt) plus the structural ones: link and video included.
        XCTAssertEqual(decoded.requiredTypes, ["lienzo.board.v1", "lienzo.column.v1", "lienzo.connection.v1", "lienzo.image.v1",
                                               "lienzo.link.v1", "lienzo.note.v1", "lienzo.note.v2", "lienzo.note.v3", "lienzo.ref.v1", "lienzo.root.v1",
                                               "lienzo.video.v1"])
        XCTAssertEqual(Set(decoded.requiredTypes), Set(LienzoSyncAdapter.supportedTypes))
        // Every payload decodes strictly and hashes to its descriptor.
        for d in r.manifest.records {
            let payload = try XCTUnwrap(r.records[d.hash])
            XCTAssertEqual(SHA256Hex.digest(of: payload), d.hash)
            XCTAssertEqual(payload.count, d.bytes)
            _ = try LienzoSyncCodec.decode(payload, type: d.type, path: "record")
        }
        // The image record carries its asset by hash, with the original bytes readable through readObject.
        let image = try XCTUnwrap(r.manifest.records.first { $0.type == "lienzo.image.v1" })
        let asset = try XCTUnwrap(image.assets.first)
        XCTAssertEqual(asset.mime, "image/png")
        let bytes = try adapter.readObject(asset.hash, offset: 0, length: asset.bytes)
        XCTAssertEqual(SHA256Hex.digest(of: bytes), asset.hash)
        // Ranged reads (one per frame) return exactly that range; past the end is a protocol violation.
        var chunks = Data()
        for offset in stride(from: 0, to: asset.bytes, by: 7) { chunks += try adapter.readObject(asset.hash, offset: offset, length: 7) }
        XCTAssertEqual(chunks, bytes)
        XCTAssertEqual(try adapter.readObject(asset.hash, offset: asset.bytes, length: 7), Data())
        XCTAssertThrowsError(try adapter.readObject(asset.hash, offset: asset.bytes + 1, length: 1))
    }

    func testNoHiddenTargetLeaks() throws {
        let (fixture, r) = try seeded()
        let blobs = [r.manifestBytes] + Array(r.records.values)
        for hidden in fixture["hidden"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            for blob in blobs {
                XCTAssertNil(blob.range(of: Data(hidden.utf8)), "hidden value '\(hidden)' appears in the export")
            }
        }
        // The ref card and the deep link to the hidden board point at the unavailable target.
        let ref = try XCTUnwrap(r.manifest.records.first { $0.type == "lienzo.ref.v1" })
        let payload = String(decoding: r.records[ref.hash]!, as: UTF8.self)
        XCTAssertTrue(payload.contains(LienzoSyncCodec.unavailable.string))
        XCTAssertFalse(payload.contains("linkedItemId"))
        // The root's hidden parent is null.
        let root = String(decoding: r.records[r.manifest.records.first { $0.type == "lienzo.root.v1" }!.hash]!, as: UTF8.self)
        XCTAssertTrue(root.contains("\"parentId\":null"))
    }

    func testRepeatedExportIsStableAndColumnChildLayoutIsIgnored() throws {
        let (fixture, r) = try seeded()
        XCTAssertEqual(try SyncFixtures.export(fixture, adapter: adapter).digest, r.digest)
        // Derived x/y of cards inside a column change: same digest.
        try store.syncExecute("UPDATE items SET x = x + 17, y = y + 33 WHERE parent_item_id IS NOT NULL")
        XCTAssertEqual(try SyncFixtures.export(fixture, adapter: adapter).digest, r.digest)
        // Moving the column itself is a real change.
        try store.syncExecute("UPDATE items SET x = x + 1 WHERE id = 'colxmn2aaa'")
        XCTAssertNotEqual(try SyncFixtures.export(fixture, adapter: adapter).digest, r.digest)
    }

    func testPendingAgentBatchIsExcludedUntilAccepted() throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Revisado") }.value.board
        _ = try store.write(actor: Actor.user) { try $0.addNote(to: board.id, text: "base") }
        try store.write(actor: Actor.user) { _ = try $0.setPermission(board.id, .confirm) }
        let doc = try adapter.ids.logicalOrCreate(.board, board.id)
        func records() throws -> [String] {
            let r = try adapter.export(doc: doc, rev: WireUUID(UUID(uuidString: "00000000-0000-4000-8000-000000000001")!),
                                       parents: [], author: doc, visibility: SyncVisibility(documents: [doc]))
            return r.manifest.records.map { String(decoding: r.records[$0.hash]!, as: UTF8.self) }
        }
        let before = try records()
        let g = try adapter.generation()
        // An agent edits the board (pending) and renames it: nothing of it is exported, the board is deferred.
        let pending = try store.write(actor: "agent:test") { w -> Item in
            _ = try w.renameBoard(board.id, title: "Propuesto")
            return try w.addNote(to: board.id, text: "propuesta del agente")
        }
        XCTAssertEqual(pending.batch?.status, .pending)
        XCTAssertEqual(try records(), before)
        XCTAssertFalse(try adapter.changes(since: g).documents.contains(doc))
        XCTAssertFalse(try records().joined().contains("propuesta"))
        // Accept: exportable, and the board is reported again.
        try store.write(actor: Actor.user) { _ = try $0.acceptBatch(pending.batch!.id) }
        XCTAssertTrue(try adapter.changes(since: g).documents.contains(doc))
        XCTAssertTrue(try records().joined().contains("propuesta del agente"))
        XCTAssertTrue(try records().joined().contains("Propuesto"))
        // A second pending batch, discarded: the board is back at its pre-batch state.
        let accepted = try records()
        let second = try store.write(actor: "agent:test") { try $0.addNote(to: board.id, text: "otra propuesta") }
        XCTAssertEqual(try records(), accepted)
        try store.write(actor: Actor.user) { _ = try $0.discardBatch(second.batch!.id) }
        XCTAssertEqual(try records(), accepted)
    }

    /// Regression: `roots()` read the current board rows, so a selection proposal (ROOTS) disclosed the title, size and
    /// existence of boards a pending agent batch renamed or created. It lists the approved state now.
    func testRootsNeverDiscloseAPendingAgentBatch() throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Revisado") }.value.board
        _ = try store.write(actor: Actor.user) { try $0.addNote(to: board.id, text: "base") }
        try store.write(actor: Actor.user) { _ = try $0.setPermission(board.id, .confirm) }
        let bytesBefore = try XCTUnwrap(try adapter.roots().first { $0.title == "Revisado" }).bytes
        let pending = try store.write(actor: "agent:test") { w -> Item in
            _ = try w.renameBoard(board.id, title: "Propuesto")
            _ = try w.createBoard(title: "Hijo del agente", parentId: board.id)
            return try w.addNote(to: board.id, text: String(repeating: "propuesta del agente ", count: 50))
        }
        XCTAssertEqual(pending.batch?.status, .pending)
        let titles = try adapter.roots().map(\.title)
        XCTAssertTrue(titles.contains("Revisado"), "\(titles)")
        XCTAssertFalse(titles.contains("Propuesto"), "\(titles)")
        XCTAssertFalse(titles.contains("Hijo del agente"), "\(titles)")
        let root = try XCTUnwrap(try adapter.roots().first { $0.title == "Revisado" })
        XCTAssertEqual(root.bytes, bytesBefore)
        XCTAssertEqual(root.kind, .document)
        try store.write(actor: Actor.user) { _ = try $0.acceptBatch(pending.batch!.id) }
        let accepted = try adapter.roots()
        XCTAssertTrue(accepted.contains { $0.title == "Propuesto" && $0.kind == .folder })
        XCTAssertTrue(accepted.contains { $0.title == "Hijo del agente" })
    }

    func testDeletedBoardExportsADeleteManifest() throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Borrar") }.value.board
        let doc = try adapter.ids.logicalOrCreate(.board, board.id)
        try store.write(actor: Actor.user) { _ = try $0.deleteBoard(board.id) }
        let r = try adapter.export(doc: doc, rev: WireUUID.random(), parents: [], author: doc, visibility: SyncVisibility(documents: [doc]))
        XCTAssertEqual(r.manifest.kind, .delete)
        XCTAssertEqual(r.manifest.affected, [doc])
        XCTAssertNil(r.manifest.root)
    }

    func testRealsRoundTripAsHex() {
        for d in [0.0, -0.0, 1.5, -1234.5625, 1765000000.25, 0.1, Double.leastNonzeroMagnitude] {
            let h = LienzoSyncCodec.hex(d)
            XCTAssertEqual(h.count, 16)
            XCTAssertEqual(LienzoSyncCodec.real(h), d == 0 ? 0 : d)
        }
        XCTAssertEqual(LienzoSyncCodec.hex(1.5), "3ff8000000000000")
        XCTAssertNil(LienzoSyncCodec.real("7ff0000000000000"), "infinity")
        XCTAssertNil(LienzoSyncCodec.real("8000000000000000"), "-0")
        XCTAssertNil(LienzoSyncCodec.real("3FF8000000000000"), "uppercase")
    }

    func testChangeFeedAndRoots() throws {
        let a = try store.write(actor: Actor.user) { try $0.createBoard(title: "A") }.value.board
        let b = try store.write(actor: Actor.user) { try $0.createBoard(title: "B", parentId: a.id) }.value.board
        let feed = try adapter.changes(since: 0)
        let la = try XCTUnwrap(adapter.ids.logical(.board, a.id)), lb = try XCTUnwrap(adapter.ids.logical(.board, b.id))
        XCTAssertEqual(Set(feed.documents), [la, lb])
        let roots = try adapter.roots()
        XCTAssertEqual(roots.first?.kind, .library)
        XCTAssertEqual(roots.first { $0.id == la }?.kind, .folder)
        XCTAssertEqual(roots.first { $0.id == lb }?.kind, .document)
        // Review round 2: a board with sub-boards is still a document, listed on the device page.
        XCTAssertEqual(roots.filter(\.listsAsDocument).map(\.id).sorted(), [la, lb].sorted())
        XCTAssertEqual(try adapter.documents(in: [SyncMessage.SubscribeRoot(id: la, recursive: true)]), [la, lb].sorted())
        XCTAssertEqual(try adapter.documents(in: [SyncMessage.SubscribeRoot(id: la, recursive: false)]), [la])
        XCTAssertEqual(try adapter.documents(in: [SyncMessage.SubscribeRoot(id: roots[0].id, recursive: true)]), [la, lb].sorted())
        XCTAssertEqual(adapter.supportedTypes, LienzoSyncAdapter.supportedTypes)
        XCTAssertEqual(adapter.supportedTypes.count, 11)
        _ = try store.write(actor: Actor.user) { try $0.addNote(to: b.id, text: "x") }
        XCTAssertEqual(try adapter.changes(since: feed.generation).documents, [lb])
    }
}
