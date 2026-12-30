import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// A second (and third) library on this machine, with its adapter enabled.
final class Replica {
    let home: URL
    let store: LienzoStore
    let adapter: LienzoSyncAdapter

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-sync-replica-\(UUID().uuidString)")
        store = try LienzoStore(home: home)
        store.postsNotifications = false
        adapter = LienzoSyncAdapter(store: store)
        try adapter.enable()
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    /// Stages every record and asset of an export (as the engine would after a full transfer).
    func staged(_ r: SyncExportedRevision, from source: LienzoSyncAdapter, skipping: Set<SHA256Hex> = []) throws -> SyncStagedRevision {
        let staging = LienzoMemoryStaging(directory: home.appendingPathComponent(".staging/\(UUID().uuidString)"))
        for (hash, data) in r.records where !skipping.contains(hash) { _ = staging.add(data) }
        for a in r.manifest.records.flatMap(\.assets) where !skipping.contains(a.hash) {
            _ = staging.add(try source.readObject(a.hash, offset: 0, length: a.bytes))
        }
        return SyncStagedRevision(manifest: r.manifest, digest: r.digest, peer: SHA256Hex(String(repeating: "ab", count: 32))!, staging: staging)
    }

    @discardableResult
    func apply(_ r: SyncExportedRevision, from source: LienzoSyncAdapter) throws -> SyncApplyOutcome {
        try adapter.apply(try staged(r, from: source), expectedHead: nil)
    }

    func export(_ doc: WireUUID, rev: WireUUID, author: WireUUID, visible: Set<WireUUID>) throws -> SyncExportedRevision {
        try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible))
    }
}

/// M20: received boards apply atomically with preserved identity and validated structure.
final class ApplyTests: LienzoSyncTestCase {
    let rev = WireUUID("11111111-1111-4111-8111-111111111111")!
    let author = WireUUID("22222222-2222-4222-8222-222222222222")!

    func seededFixture() throws -> (doc: WireUUID, child: WireUUID, visible: Set<WireUUID>) {
        let fixture = try SyncFixtures.load("board.json")
        try SyncFixtures.seed(fixture, into: store, ids: adapter.ids)
        let e = fixture["export"]!
        let visible = Set((e["visible"]?.arrayValue ?? []).map { WireUUID($0.stringValue!)! })
        let doc = WireUUID(e["doc"]!.stringValue!)!
        return (doc, visible.first { $0 != doc }!, visible)
    }

    func testRoundTripPreservesLogicalRecordsAndAssets() throws {
        let (doc, child, visible) = try seededFixture()
        let b = try Replica()
        let childExport = try adapter.export(doc: child, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible))
        let mainExport = try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible))
        XCTAssertEqual(try b.apply(childExport, from: adapter), .applied)
        XCTAssertEqual(try b.apply(mainExport, from: adapter), .applied)
        let again = try b.export(doc, rev: rev, author: author, visible: visible)
        XCTAssertEqual(SyncFixtures.summary(again), SyncFixtures.summary(mainExport))
        XCTAssertEqual(again.digest, mainExport.digest)
        // Original asset bytes, and every object is now held: a repeat transfers nothing.
        for d in mainExport.manifest.records {
            XCTAssertTrue(try b.adapter.holds(d.hash))
            for a in d.assets {
                XCTAssertTrue(try b.adapter.holds(a.hash))
                XCTAssertEqual(SHA256Hex.digest(of: try b.adapter.readObject(a.hash, offset: 0, length: a.bytes)), a.hash)
            }
        }
        // The child is attached under the main board through its card; column children were laid out.
        let childLocal = try XCTUnwrap(b.adapter.ids.local(.board, child))
        let mainLocal = try XCTUnwrap(b.adapter.ids.local(.board, doc))
        XCTAssertEqual(try b.store.board(childLocal)?.parentId, mainLocal)
        // Link and video cards (RFC «Mandatory type allowlist») arrive with their preview image and poster.
        for (kind, title) in [(ItemKind.link, "Artículo de ejemplo"), (.video, "Video de ejemplo")] {
            let card = try XCTUnwrap(try b.store.items(in: mainLocal).first { $0.kind == kind }, "\(kind)")
            XCTAssertEqual(card.content.title, title)
            let asset = try XCTUnwrap(card.content.imageAssetId)
            XCTAssertEqual(SHA256Hex.digest(of: try Data(contentsOf: b.store.assetURL(asset))).string, asset)
        }
        XCTAssertEqual(try b.store.items(in: mainLocal).first { $0.kind == .video }?.content.videoId, "dQw4w9WgXcQ")
        // Repeat: nothing changes, no generation is spent.
        let g = try b.store.syncGeneration()
        XCTAssertEqual(try b.apply(mainExport, from: adapter), .applied)
        XCTAssertEqual(try b.store.syncGeneration(), g)
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    /// Security review round 2: a received image card whose asset is an image bomb (12000 × 12000 one-bit pixels) is
    /// rejected with INVALID_OBJECT before the asset is stored, as Lienzo's own image imports are.
    func testAReceivedImageBombIsRejectedBeforeItIsStored() throws {
        let bomb = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../conformance/http/round7/bomba.png").standardizedFileURL)
        // The hostile sender stored it without the image checks.
        let asset = try store.importAsset(data: bomb, originalName: "bomba.png")
        let board = try store.write(actor: Actor.user) { w -> String in
            let b = try w.createBoard(title: "Fotos").board
            _ = try w.addImage(to: b.id, assetId: asset.id)
            return b.id
        }
        let doc = try adapter.ids.logicalOrCreate(.board, board.value)
        let export = try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: [doc]))
        let b = try Replica()
        XCTAssertThrowsError(try b.apply(export, from: adapter)) { XCTAssertEqual(($0 as? SyncAdapterError)?.code, .invalidObject) }
        XCTAssertNil(try b.store.asset(asset.id))
        XCTAssertNil(try b.adapter.ids.local(.board, doc).flatMap { try b.store.board($0) })
    }

    func testUnselectedRefTargetIsUnavailableOnTheReceiver() throws {
        let (doc, _, visible) = try seededFixture()
        let b = try Replica()
        try b.apply(try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible)), from: adapter)
        let mainLocal = try XCTUnwrap(b.adapter.ids.local(.board, doc))
        let ref = try XCTUnwrap(b.store.items(in: mainLocal).first { $0.kind == .ref })
        XCTAssertEqual(ref.content.linkedBoardId, LienzoSyncCodec.unavailable.string)
        XCTAssertNil(ref.content.linkedItemId)
        XCTAssertNil(try b.store.board(ref.content.linkedBoardId!))
        // No hidden title reached the receiver.
        XCTAssertFalse(try b.store.boards().contains { $0.title == "Secreto" || $0.title == "Privado" })
    }

    func testInterruptedTransferWritesNothingThenResumes() throws {
        let (doc, _, visible) = try seededFixture()
        let r = try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible))
        let b = try Replica()
        let missing = r.manifest.records[3].hash
        XCTAssertThrowsError(try b.adapter.apply(try b.staged(r, from: adapter, skipping: [missing]), expectedHead: nil)) { e in
            XCTAssertEqual((e as? SyncAdapterError)?.code, .invalidObject)
        }
        XCTAssertNil(try b.adapter.ids.local(.board, doc).flatMap { try b.store.board($0) })
        XCTAssertEqual(try b.apply(r, from: adapter), .applied)
    }

    /// Builds a manifest around hand-written payloads (records sorted, refs and assets as given).
    func crafted(doc: WireUUID, _ records: [(id: WireUUID, type: String, payload: String, refs: [WireUUID])]) throws -> SyncExportedRevision {
        var descriptors: [SyncRecordDescriptor] = []
        var payloads: [SHA256Hex: Data] = [:]
        for r in records {
            let data = Data(r.payload.utf8)
            let hash = SHA256Hex.digest(of: data)
            payloads[hash] = data
            descriptors.append(SyncRecordDescriptor(id: r.id, type: r.type, hash: hash, bytes: data.count, refs: r.refs.sorted(), assets: []))
        }
        descriptors.sort { $0.id < $1.id }
        let m = SyncManifest(app: "lienzo", doc: doc, rev: rev, author: author, parents: [], kind: .update, root: doc,
                             records: descriptors, affected: [], group: nil)
        return SyncExportedRevision(manifest: m, manifestBytes: try SyncManifestCodec.encode(m), records: payloads)
    }

    func ids(_ n: Int) -> [WireUUID] { (1...n).map { WireUUID(String(format: "aaaaaaaa-0000-4000-8000-%012d", $0))! } }

    func root(_ id: WireUUID) -> String {
        #"{"createdAt":"41da4cf0d0100000","id":"\#(id.string)","parentId":null,"title":"Recibido"}"#
    }

    func note(_ id: WireUUID, parent: WireUUID? = nil, type: String = "lienzo.note.v1") -> String {
        let p = parent.map { "\"\($0.string)\"" } ?? "null"
        let xy = parent == nil ? #""x":"4044000000000000","y":"4044000000000000""# : #""x":null,"y":null"#
        return #"{"color":null,"content":{"text":"hola"},"createdAt":"41da4cf0d0100000","h":null,"id":"\#(id.string)","parentItemId":\#(p),"sortIndex":"0000000000000000","w":"406b800000000000",\#(xy),"z":1}"#
    }

    /// Twin of bentConnectionsTravelAndMalformedShapesAreRejected (WIRE.md: `shape` and `points` only when set).
    func testBentConnectionsTravelAndMalformedShapesAreRejected() throws {
        let (doc, child, visible) = try seededFixture()
        let scope = SyncVisibility(documents: visible)
        let plain = try XCTUnwrap(try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: scope)
            .manifest.records.first { $0.type == "lienzo.connection.v1" })
        let local = try XCTUnwrap(try adapter.ids.local(.connection, plain.id))
        XCTAssertFalse(String(decoding: try adapter.readObject(plain.hash, offset: 0, length: plain.bytes), as: UTF8.self).contains("shape"))
        let points = [ConnectionPoint(x: 10.5, y: -20), ConnectionPoint(x: 0, y: 40)]
        try store.write(actor: Actor.user) { _ = try $0.updateConnection(local, ConnectionPatch(shape: .some(.curved), points: .some(points))) }
        let b = try Replica()
        XCTAssertEqual(try b.apply(try adapter.export(doc: child, rev: rev, parents: [], author: author, visibility: scope), from: adapter), .applied)
        let main = try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: scope)
        XCTAssertEqual(try b.apply(main, from: adapter), .applied)
        let received = try XCTUnwrap(try b.store.connection(try XCTUnwrap(try b.adapter.ids.local(.connection, plain.id))))
        XCTAssertEqual(received.shape, .curved)
        XCTAssertEqual(received.points, points)
        XCTAssertEqual(try b.export(doc, rev: rev, author: author, visible: visible).digest, main.digest)

        let u = ids(4)
        let one = "\"3ff0000000000000\""
        func payload(points: String = "", shape: String = "") -> String {
            #"{"color":null,"createdAt":"41da4cf0d0100000","fromId":"\#(u[1].string)","id":"\#(u[2].string)","label":null,\#(points)\#(shape)"style":null,"toId":"\#(u[3].string)"}"#
        }
        func decode(_ json: String) throws -> LienzoSyncCodec.ConnectionRecord? {
            guard case .connection(let c) = try LienzoSyncCodec.decode(Data(json.utf8), type: "lienzo.connection.v1", path: "r") else { return nil }
            return c
        }
        XCTAssertEqual(try decode(payload(points: "\"points\":[\(one),\(one)],"))?.points, [ConnectionPoint(x: 1, y: 1)])
        XCTAssertEqual(try decode(payload(shape: "\"shape\":\"elbow\","))?.shape, .elbow)
        let tooMany = Array(repeating: one, count: 66).joined(separator: ",")
        let bad = [
            payload(points: "\"points\":[],"), payload(points: "\"points\":[\(one)],"), payload(points: "\"points\":null,"),
            payload(points: "\"points\":[1,2],"), payload(points: "\"points\":[\(tooMany)],"),
            payload(points: "\"points\":[\"7fe0000000000000\",\(one)],"), payload(shape: "\"shape\":null,"), payload(shape: "\"shape\":\"wavy\","),
        ]
        for json in bad {
            XCTAssertThrowsError(try decode(json), json) { XCTAssertEqual(($0 as? SyncAdapterError)?.code, .invalidObject) }
        }
    }

    /// Text elements with their own size travel as `lienzo.note.v3` (the fixture's heading round-trips in
    /// testRoundTripPreservesLogicalRecordsAndAssets); a size anywhere else, or a v3 note without one, is refused.
    func testFontSizeOnlyTravelsAsNoteV3() throws {
        let id = ids(1)[0]
        func payload(_ content: String) -> String {
            #"{"color":null,"content":{\#(content)},"createdAt":"41da4cf0d0100000","h":null,"id":"\#(id.string)","parentItemId":null,"sortIndex":"0000000000000000","w":"406b800000000000","x":"4044000000000000","y":"4044000000000000","z":1}"#
        }
        func decode(_ json: String, _ type: String) throws -> [String: SyncJSON]? {
            guard case .item(let r) = try LienzoSyncCodec.decode(Data(json.utf8), type: type, path: "r") else { return nil }
            return r.content
        }
        let size = "\"fontSize\":\"4048000000000000\""
        XCTAssertEqual(try decode(payload(#"\#(size),"look":"text","text":"T""#), "lienzo.note.v3")?["fontSize"], .string("4048000000000000"))
        let bad: [(String, String)] = [
            (payload(#"\#(size),"look":"text","text":"T""#), "lienzo.note.v2"),
            (payload(#"\#(size),"text":"T""#), "lienzo.note.v1"),
            (payload(#""look":"text","text":"T""#), "lienzo.note.v3"),
            (payload(#"\#(size),"text":"T""#), "lienzo.note.v3"),
            (payload(#""fontSize":48,"look":"text","text":"T""#), "lienzo.note.v3"),
            (payload(#""fontSize":"0000000000000000","look":"text","text":"T""#), "lienzo.note.v3"),
            (payload(#""fontSize":"bff0000000000000","look":"text","text":"T""#), "lienzo.note.v3"),
        ]
        for (json, type) in bad {
            XCTAssertThrowsError(try decode(json, type), "\(type) \(json)") { XCTAssertEqual(($0 as? SyncAdapterError)?.code, .invalidObject) }
        }
    }

    func testInvalidConnectionEndpointOrColumnParentPublishesNothing() throws {
        let u = ids(4)
        let doc = u[0]
        // A connection whose endpoint is not a card of the manifest: refs must name manifest records, so the
        // endpoint is a connection-shaped lie (the root).
        let badConnection = try crafted(doc: doc, [
            (doc, "lienzo.root.v1", root(doc), []),
            (u[1], "lienzo.note.v1", note(u[1]), []),
            (u[2], "lienzo.connection.v1",
             #"{"color":null,"createdAt":"41da4cf0d0100000","fromId":"\#(u[1].string)","id":"\#(u[2].string)","label":null,"style":null,"toId":"\#(doc.string)"}"#,
             [u[1], doc]),
        ])
        XCTAssertThrowsError(try adapter.apply(try Replica().staged(badConnection, from: adapter), expectedHead: nil))
        // A card whose column parent is a note.
        let badColumn = try crafted(doc: doc, [
            (doc, "lienzo.root.v1", root(doc), []),
            (u[1], "lienzo.note.v1", note(u[1]), []),
            (u[3], "lienzo.note.v1", note(u[3], parent: u[1]), [u[1]]),
        ])
        XCTAssertThrowsError(try adapter.apply(try Replica().staged(badColumn, from: adapter), expectedHead: nil)) { e in
            XCTAssertEqual((e as? SyncAdapterError)?.code, .invalidObject)
        }
        XCTAssertNil(try adapter.ids.local(.board, doc).flatMap { try store.board($0, includeDeleted: true) })
        XCTAssertEqual(try store.boards().count, 0)
    }

    func testUnsupportedTypeBlocksOnlyThatBoardAndSucceedsAfterUpgrade() throws {
        let u = ids(3)
        let future = try crafted(doc: u[0], [
            (u[0], "lienzo.root.v1", root(u[0]), []),
            (u[1], "lienzo.image.v2", note(u[1]), []),
        ])
        XCTAssertThrowsError(try adapter.apply(try Replica().staged(future, from: adapter), expectedHead: nil)) { e in
            XCTAssertEqual((e as? SyncAdapterError)?.code, .unsupportedType)
        }
        XCTAssertEqual(try store.boards().count, 0)
        // An independent board still applies.
        let other = WireUUID("bbbbbbbb-0000-4000-8000-000000000001")!
        XCTAssertEqual(try adapter.apply(try Replica().staged(try crafted(doc: other, [(other, "lienzo.root.v1", root(other), [])]), from: adapter),
                                         expectedHead: nil), .applied)
        // After the sender downgrades to (or the receiver gains) a supported type, the same board applies.
        let supported = try crafted(doc: u[0], [
            (u[0], "lienzo.root.v1", root(u[0]), []),
            (u[1], "lienzo.note.v1", note(u[1]), []),
        ])
        XCTAssertEqual(try adapter.apply(try Replica().staged(supported, from: adapter), expectedHead: nil), .applied)
        XCTAssertEqual(try store.boards().count, 2)
    }

    func testChainABCThenCBackToAConverges() throws {
        let (doc, child, visible) = try seededFixture()
        let b = try Replica(), c = try Replica()
        for d in [child, doc] {
            try b.apply(try adapter.export(doc: d, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible)), from: adapter)
            try c.apply(try b.export(d, rev: rev, author: author, visible: visible), from: b.adapter)
        }
        // C edits the board; A receives it through C directly.
        let mainOnC = try XCTUnwrap(c.adapter.ids.local(.board, doc))
        _ = try c.store.write(actor: Actor.user) { try $0.addNote(to: mainOnC, text: "desde C") }
        let rev2 = WireUUID("33333333-3333-4333-8333-333333333333")!
        let fromC = try c.export(doc, rev: rev2, author: author, visible: visible)
        XCTAssertEqual(try adapter.apply(try c.staged(fromC, from: c.adapter), expectedHead: nil), .applied)
        let onA = try adapter.export(doc: doc, rev: rev2, parents: [], author: author, visibility: SyncVisibility(documents: visible))
        XCTAssertEqual(onA.digest, fromC.digest)
    }

    /// Synced edits are the user's own work from another device: a board whose agent permission is «confirm» or
    /// «readonly» still takes them, applied (not pending), and they never count as agent presence.
    func testSyncedEditsAreNotAgentWritesOnRestrictedBoards() throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Restringido") }.value.board
        _ = try store.write(actor: Actor.user) { try $0.addNote(to: board.id, text: "base") }
        let doc = try adapter.ids.logicalOrCreate(.board, board.id)
        let b = try Replica()
        XCTAssertEqual(try b.apply(try adapter.export(doc: doc, rev: rev, parents: [], author: author,
                                                      visibility: SyncVisibility(documents: [doc])), from: adapter), .applied)
        let local = try XCTUnwrap(b.adapter.ids.local(.board, doc))
        for (k, permission) in [BoardPermission.confirm, .readonly].enumerated() {
            try b.store.write(actor: Actor.user) { _ = try $0.setPermission(local, permission) }
            _ = try store.write(actor: Actor.user) { try $0.addNote(to: board.id, text: "desde el otro dispositivo \(k)") }
            let next = try adapter.export(doc: doc, rev: WireUUID.random(), parents: [rev], author: author,
                                          visibility: SyncVisibility(documents: [doc]))
            XCTAssertEqual(try b.apply(next, from: adapter), .applied, "\(permission)")
            let batch = try XCTUnwrap(b.store.batches(boardId: local, limit: 1).first)
            XCTAssertEqual(batch.status, .applied, "\(permission): a synced edit is never a pending agent batch")
            XCTAssertFalse(Actor.isAgent(batch.actor))
            XCTAssertTrue(try b.store.items(in: local).contains { ($0.content.text ?? "").contains("desde el otro dispositivo \(k)") })
        }
    }

    func testDeferredWhileEditingAndDeleteGoesThroughTheBoard() throws {
        let (doc, _, visible) = try seededFixture()
        let b = try Replica()
        let r = try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible))
        try b.apply(r, from: adapter)
        let local = try XCTUnwrap(b.adapter.ids.local(.board, doc))
        b.adapter.isEditing = { $0 == local }
        XCTAssertEqual(try b.apply(r, from: adapter), .deferred)
        b.adapter.isEditing = { _ in false }
        try store.write(actor: Actor.user) { _ = try $0.deleteBoard(try XCTUnwrap(self.adapter.ids.local(.board, doc))) }
        let deletion = try adapter.export(doc: doc, rev: WireUUID.random(), parents: [rev], author: author, visibility: SyncVisibility(documents: visible))
        XCTAssertEqual(deletion.manifest.kind, .delete)
        XCTAssertEqual(try b.apply(deletion, from: adapter), .applied)
        XCTAssertNil(try b.store.board(local))
        XCTAssertNotNil(try b.store.board(local, includeDeleted: true), "soft-deleted, recoverable")
        // M28: the synced deletion is in B's trash; the adapter restores it with the same content.
        XCTAssertEqual(try b.store.trashList().map(\.entityId), [local])
        try b.adapter.restore(doc: doc)
        XCTAssertNotNil(try b.store.board(local))
        XCTAssertEqual(SyncFixtures.summary(try b.export(doc, rev: rev, author: author, visible: visible)), SyncFixtures.summary(r))
        try b.adapter.restore(doc: doc)  // idempotent
        try b.store.write(actor: Actor.user) { _ = try $0.deleteBoard(local) }
        try b.adapter.purge(doc: doc)
        XCTAssertEqual(try b.store.trashList(), [])
        XCTAssertThrowsError(try b.adapter.restore(doc: doc))
    }

    func testPendingAgentBatchOnTheReceiverDefersTheApplyAndSurvivesAcceptance() throws {
        let (doc, _, visible) = try seededFixture()
        let b = try Replica()
        try b.apply(try adapter.export(doc: doc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible)), from: adapter)
        let local = try XCTUnwrap(b.adapter.ids.local(.board, doc))
        // An agent works on B's copy (permission confirm): a pending batch with a new card and an edited one.
        try b.store.write(actor: Actor.user) { _ = try $0.setPermission(local, .confirm) }
        let edited = try XCTUnwrap(b.store.items(in: local).first { $0.kind == .note })
        let pending = try b.store.write(actor: "agent:test") { w -> Item in
            var patch = ItemPatch()
            patch.text = "editado por el agente"
            _ = try w.editItem(edited.id, patch)
            return try w.addNote(to: local, text: "propuesta del agente")
        }
        XCTAssertEqual(pending.batch?.status, .pending)
        // A remote edit of the same board arrives: deferred, nothing of the batch is touched.
        _ = try store.write(actor: Actor.user) { try $0.addNote(to: try XCTUnwrap(self.adapter.ids.local(.board, doc)), text: "remota") }
        let update = try adapter.export(doc: doc, rev: WireUUID.random(), parents: [rev], author: author, visibility: SyncVisibility(documents: visible))
        XCTAssertEqual(try b.apply(update, from: adapter), .deferred)
        func texts() throws -> Set<String> { Set(try b.store.items(in: local).compactMap(\.content.text)) }
        XCTAssertTrue(try texts().isSuperset(of: ["propuesta del agente", "editado por el agente"]))
        XCTAssertFalse(try texts().contains("remota"))
        // Remote deletion defers too.
        let deletion = SyncManifest(app: LienzoSyncAdapter.appID, doc: doc, rev: WireUUID.random(), author: author, parents: [rev],
                                    kind: .delete, root: nil, records: [], affected: [doc], group: nil)
        XCTAssertEqual(try b.apply(SyncExportedRevision(manifest: deletion, manifestBytes: try SyncManifestCodec.encode(deletion), records: [:]),
                                   from: adapter), .deferred)
        XCTAssertNotNil(try b.store.board(local))
        // Accepted: its cards are all there; the board applies again afterwards (the engine decides on divergence).
        try b.store.write(actor: Actor.user) { _ = try $0.acceptBatch(pending.batch!.id) }
        XCTAssertTrue(try texts().isSuperset(of: ["propuesta del agente", "editado por el agente"]))
        XCTAssertEqual(try b.store.syncPendingBoards(), [])
        XCTAssertEqual(try b.apply(update, from: adapter), .applied)
    }

    /// RFC «Lienzo moves across grants», source only: Capítulo moves under a board B may not see. B receives only the
    /// old parent's update without the ownership card: the child is detached to B's root (kept, never left under a
    /// parent without its card), and B's own export of it no longer declares the old parent.
    func testRemovedOwnershipCardDetachesTheChild() throws {
        let (tesis, capitulo, archivo) = try store.write(actor: Actor.user) { w -> (String, String, String) in
            let t = try w.createBoard(title: "Tesis").board.id
            let c = try w.createBoard(title: "Capítulo", parentId: t).board.id
            return (t, c, try w.createBoard(title: "Archivo").board.id)
        }.value
        let tDoc = try adapter.ids.logicalOrCreate(.board, tesis), cDoc = try adapter.ids.logicalOrCreate(.board, capitulo)
        let visible: Set<WireUUID> = [tDoc, cDoc]
        let b = try Replica()
        // Child first: it waits detached with its declared parent, then the parent's card adopts it.
        try b.apply(try adapter.export(doc: cDoc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible)), from: adapter)
        try b.apply(try adapter.export(doc: tDoc, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: visible)), from: adapter)
        let bt = try XCTUnwrap(b.adapter.ids.local(.board, tDoc)), bc = try XCTUnwrap(b.adapter.ids.local(.board, cDoc))
        XCTAssertEqual(try b.store.board(bc)?.parentId, bt)
        try store.write(actor: Actor.user) { _ = try $0.moveBoard(capitulo, toParent: archivo) }
        let update = try adapter.export(doc: tDoc, rev: WireUUID.random(), parents: [rev], author: author, visibility: SyncVisibility(documents: visible))
        XCTAssertEqual(try b.apply(update, from: adapter), .applied)
        XCTAssertNotNil(try b.store.board(bc), "the child stays")
        XCTAssertNil(try b.store.board(bc)?.parentId, "detached to the root")
        XCTAssertEqual(try b.store.items(in: bt).filter { $0.kind == .board }, [])
        let echo = try b.export(cDoc, rev: WireUUID.random(), author: author, visible: visible)
        let root = try XCTUnwrap(echo.manifest.records.first { $0.id == cDoc })
        XCTAssertTrue(String(decoding: try XCTUnwrap(echo.records[root.hash]), as: UTF8.self).contains("\"parentId\":null"))
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }
}
