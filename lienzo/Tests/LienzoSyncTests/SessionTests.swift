import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// One Lienzo installation running the real engine: its own library, `LienzoSyncService` and pin.
final class SyncDevice {
    let name: String
    let home: URL
    let store: LienzoStore
    let service: LienzoSyncService
    let pin: SHA256Hex
    var adapter: SyncAdapter
    var hooks = LienzoSyncAutoHooks(approve: true)

    init(_ name: String) throws {
        self.name = name
        home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-sync-\(name)-\(UUID().uuidString)")
        store = try LienzoStore(home: home)
        store.postsNotifications = false
        service = LienzoSyncService(store: store)
        try service.enable()
        adapter = service.adapter
        pin = SHA256Hex.digest(of: Data("peer:\(name)".utf8))
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func trust(_ other: SyncDevice) throws { try service.trust(pin: other.pin, name: other.name, platform: .mac) }

    func session() -> SyncSession {
        let s = service.session(localPin: pin, hooks: hooks, freeSpace: SyncFixedFreeSpace(bytes: 1 << 40))
        guard adapter !== service.adapter else { return s }
        var ctx = s.context
        ctx.adapter = adapter
        return SyncSession(context: ctx)
    }

    func local(_ doc: WireUUID) throws -> String? { try service.adapter.ids.local(.board, doc) }

    func summary(_ doc: WireUUID) throws -> JSONValue {
        SyncFixtures.summary(try service.adapter.export(doc: doc, rev: SessionTests.rev, parents: [], author: SessionTests.author,
                                                        visibility: SyncVisibility(documents: [doc])))
    }

    func digest(_ doc: WireUUID) throws -> SHA256Hex {
        try service.adapter.export(doc: doc, rev: SessionTests.rev, parents: [], author: SessionTests.author,
                                   visibility: SyncVisibility(documents: [doc])).digest
    }
}

/// Engine wrapper that advertises a future card type: the sender exports image cards as `lienzo.image.v2`; a receiver
/// that learned it maps it back (the «capability upgrade»).
final class FutureTypeAdapter: SyncAdapter {
    static let future = "lienzo.image.v2"
    let base: LienzoSyncAdapter
    init(_ base: LienzoSyncAdapter) { self.base = base }

    var app: String { base.app }
    var adapterVersion: Int { base.adapterVersion }
    var supportedTypes: [String] { (base.supportedTypes + [Self.future]).sorted(by: SyncWire.precedes) }
    func roots() throws -> [SyncRoot] { try base.roots() }
    func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] { try base.documents(in: roots) }
    func title(doc: WireUUID) throws -> String? { try base.title(doc: doc) }
    func generation() throws -> Int64 { try base.generation() }
    func changes(since generation: Int64) throws -> SyncChangeFeed { try base.changes(since: generation) }

    func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID, visibility: SyncVisibility) throws
        -> SyncExportedRevision {
        var r = try base.export(doc: doc, rev: rev, parents: parents, author: author, visibility: visibility)
        r.manifest.records = r.manifest.records.map { var d = $0; if d.type == "lienzo.image.v1" { d.type = Self.future }; return d }
        r.manifestBytes = try SyncManifestCodec.encode(r.manifest)
        return r
    }

    func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data { try base.readObject(hash, offset: offset, length: length) }
    func holds(_ hash: SHA256Hex) throws -> Bool { try base.holds(hash) }
    func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost { try base.estimateApply(manifest) }

    func current(_ r: SyncStagedRevision) -> SyncStagedRevision {
        var out = r
        out.manifest.records = r.manifest.records.map { var d = $0; if d.type == Self.future { d.type = "lienzo.image.v1" }; return d }
        return out
    }

    func validate(_ revision: SyncStagedRevision) throws { try base.validate(current(revision)) }
    func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome {
        try base.apply(current(revision), expectedHead: expectedHead)
    }

    func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        try base.storeReviewInput(current(revision), review: review)
    }

    func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview { try base.reviewPreview(review) }
    func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        try base.resolve(review, choice: choice, fork: fork)
    }

    func restore(doc: WireUUID) throws { try base.restore(doc: doc) }
    func purge(doc: WireUUID) throws { try base.purge(doc: doc) }
}

/// M20 vertical slice on the real engine (memory transport): the Lienzo adapter behind `LienzoSyncService`, two and
/// three libraries, the fixture board (column, connection, child board, ref to a hidden board, image).
final class SessionTests: XCTestCase {
    static let rev = WireUUID("11111111-1111-4111-8111-111111111111")!
    static let author = WireUUID("22222222-2222-4222-8222-222222222222")!

    var a: SyncDevice!
    var b: SyncDevice!
    var doc: WireUUID!
    var child: WireUUID!

    override func setUpWithError() throws {
        a = try SyncDevice("a")
        b = try SyncDevice("b")
        let fixture = try SyncFixtures.load("board.json")
        try SyncFixtures.seed(fixture, into: a.store, ids: a.service.adapter.ids)
        let e = fixture["export"]!
        doc = WireUUID(e["doc"]!.stringValue!)!
        child = (e["visible"]?.arrayValue ?? []).map { WireUUID($0.stringValue!)! }.first { $0 != doc }!
    }

    override func tearDown() {
        a = nil
        b = nil
    }

    /// Pairs both ways and has `from` offer Proyecto (recursive: Hijo comes along) to `to`.
    func offer(_ from: SyncDevice, _ to: SyncDevice) throws {
        try from.trust(to)
        try to.trust(from)
        try from.service.propose(peer: to.pin, roots: [SyncMessage.SubscribeRoot(id: doc, recursive: true)])
    }

    func run(_ x: SyncDevice, _ y: SyncDevice, faults: SyncFaultTransport.Faults = .init()) async -> (SyncSessionSummary, SyncSessionSummary) {
        let (tx, ty) = SyncMemoryTransport.pair(initiatorPin: x.pin, responderPin: y.pin)
        x.hooks.reset()
        y.hooks.reset()
        let sx = x.session(), sy = y.session()
        async let rx = sx.run(over: SyncFaultTransport(tx, faults: faults))
        async let ry = sy.run(over: ty)
        return await (rx, ry)
    }

    func note(_ d: SyncDevice, _ text: String) throws {
        let board = try XCTUnwrap(d.local(doc))
        _ = try d.store.write(actor: Actor.user) { try $0.addNote(to: board, text: text) }
    }

    func texts(_ d: SyncDevice) throws -> Set<String> {
        guard let board = try d.local(doc) else { return [] }
        return Set(try d.store.items(in: board).compactMap(\.content.text))
    }

    func testBoardWithColumnConnectionAndChildArrivesWithEqualRecordsThenRepeatIsFree() async throws {
        try offer(a, b)
        let (sa, sb) = await run(a, b)
        XCTAssertEqual(sa.end, .done)
        XCTAssertEqual(sb.end, .done)
        XCTAssertEqual(b.hooks.outcomes(.incoming)[doc], .committed)
        XCTAssertEqual(b.hooks.outcomes(.incoming)[child], .committed)
        XCTAssertEqual(try b.digest(doc), try a.digest(doc))
        XCTAssertEqual(try b.digest(child), try a.digest(child))
        // Identity and structure: the child board hangs under Proyecto through its card, the column keeps its cards.
        let main = try XCTUnwrap(b.local(doc)), hijo = try XCTUnwrap(b.local(child))
        XCTAssertEqual(try b.store.board(hijo)?.parentId, main)
        let items = try b.store.items(in: main)
        XCTAssertEqual(items.filter { $0.parentItemId != nil }.count, 2)
        XCTAssertEqual(try b.store.connections(in: main).count, 1)
        // Original asset bytes.
        let image = try XCTUnwrap(items.first { $0.kind == .image }?.content.assetIds.first)
        XCTAssertEqual(SHA256Hex.digest(of: try b.store.assetData(image)).string, image)
        // A ref to a board outside the selection is an unavailable reference; nothing hidden arrived.
        let ref = try XCTUnwrap(items.first { $0.kind == .ref })
        XCTAssertEqual(ref.content.linkedBoardId, LienzoSyncCodec.unavailable.string)
        XCTAssertFalse(try b.store.boards().contains { $0.title == "Secreto" || $0.title == "Privado" })
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
        // Repeat: zero bytes either way.
        let (ra, rb) = await run(a, b)
        XCTAssertEqual(ra.end, .done)
        XCTAssertEqual(rb.end, .done)
        XCTAssertEqual([ra.bytesIn, ra.bytesOut, rb.bytesIn, rb.bytesOut], [0, 0, 0, 0])
    }

    /// Review round 2: a library whose store generation is still 0 (boards created before sync was enabled) reported
    /// every board as changed after the first capture, so the device stayed «Cambios pendientes» forever.
    func testALibraryAtGenerationZeroHasNoPendingChangesAfterItsFirstCapture() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-gen0-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        _ = try store.write(actor: Actor.user) { try $0.createBoard(title: "Antes") }
        let service = LienzoSyncService(store: store)
        try service.enable()
        // `enable` now raises generation 0 to 1 (fix-lienzo); reset it to cover a library enabled by an older build.
        _ = try store.syncExecute("UPDATE sync_generation SET generation = 0 WHERE id = 1")
        XCTAssertEqual(try store.syncGeneration(), 0)
        let first = try service.adapter.changes(since: 0)
        XCTAssertEqual(first.documents.count, 1, "cursor 0 captures every board")
        XCTAssertEqual(try service.adapter.changes(since: first.generation).documents, [], "nothing pending after capture")
        _ = try store.write(actor: Actor.user) { try $0.createBoard(title: "Después") }
        XCTAssertEqual(try service.adapter.changes(since: first.generation).documents.count, 1, "a later edit is pending")
    }

    /// Review round 2: COMMITTED/STORED are acknowledged after COMMIT, so the connection must be synchronous=FULL.
    func testTheSyncConnectionIsDurableBeforeAcknowledging() throws {
        let rows = try a.store.syncQuery("PRAGMA synchronous")
        guard case .int(let level)? = rows.first?.values.first else { return XCTFail("\(rows)") }
        XCTAssertEqual(level, 2, "synchronous=FULL")
    }

    /// Security review round 2: a proposed grant discloses nothing to exports (link targets stay redacted for other
    /// peers); the round that activates it re-exports the board under the new scope, so the child link arrives.
    func testOnlyActiveGrantsWidenExportVisibility() async throws {
        try offer(a, b)
        XCTAssertEqual(try a.service.adapter.grantScope(), [], "a proposed grant discloses nothing")
        let (ra, rb) = await run(a, b)
        XCTAssertEqual(ra.end, .done)
        XCTAssertEqual(rb.end, .done)
        XCTAssertTrue(try a.service.adapter.grantScope().isSuperset(of: [doc, child]))
        XCTAssertNotNil(try b.local(child), "the child board arrived with its parent in the activation round")
    }

    func testInterruptedTransferPublishesNothingThenResumes() async throws {
        try offer(a, b)
        let asset = try XCTUnwrap(a.service.adapter.export(doc: doc, rev: Self.rev, parents: [], author: Self.author,
                                                           visibility: SyncVisibility(documents: [doc]))
            .manifest.records.flatMap(\.assets).first)
        let (sa, sb) = await run(a, b, faults: .init(closeWhen: { $0.kind == .binary && $0.body.count == asset.bytes }))
        XCTAssertNotEqual(sa.end, .done)
        XCTAssertNotEqual(sb.end, .done)
        XCTAssertNil(b.hooks.outcomes(.incoming)[doc])
        XCTAssertNil(try b.local(doc).flatMap { try b.store.board($0) })
        let (ra, rb) = await run(a, b)
        XCTAssertEqual(ra.end, .done)
        XCTAssertEqual(b.hooks.outcomes(.incoming)[doc], .committed)
        XCTAssertEqual(try b.digest(doc), try a.digest(doc))
    }

    func testCorruptObjectIsRejectedWithoutPartialPublication() async throws {
        try offer(a, b)
        let (_, sb) = await run(a, b, faults: .init(corruptBinary: 0))
        XCTAssertNotEqual(b.hooks.outcomes(.incoming).values.filter { $0 == .committed }.count, 2)
        // Whatever failed left no board behind; a clean round completes both.
        for d in [doc!, child!] where b.hooks.outcomes(.incoming)[d] != .committed {
            XCTAssertNil(try b.local(d).flatMap { try b.store.board($0) })
        }
        let (_, rb) = await run(a, b)
        XCTAssertEqual(rb.end, .done)
        XCTAssertEqual(try b.summary(doc), try a.summary(doc))
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    func testUnsupportedCardTypeBlocksOnlyThatBoardUntilTheUpgrade() async throws {
        a.adapter = FutureTypeAdapter(a.service.adapter)
        try offer(a, b)
        let (_, sb) = await run(a, b)
        XCTAssertEqual(b.hooks.outcomes(.incoming)[child], .committed)
        XCTAssertNotEqual(b.hooks.outcomes(.incoming)[doc], .committed)
        XCTAssertTrue((a.hooks.planErrors + b.hooks.planErrors).contains(.unsupportedType))
        XCTAssertNil(try b.local(doc).flatMap { try b.store.board($0) })
        // B learns the type: the same board now applies.
        b.adapter = FutureTypeAdapter(b.service.adapter)
        let (_, rb) = await run(a, b)
        XCTAssertEqual(rb.end, .done)
        XCTAssertEqual(try b.digest(doc), try a.digest(doc))
    }

    func testChainABCThenCBackToAConverges() async throws {
        let c = try SyncDevice("c")
        try offer(a, b)
        _ = await run(a, b)
        try offer(b, c)
        let (_, sc) = await run(b, c)
        XCTAssertEqual(c.hooks.outcomes(.incoming)[doc], .committed)
        try note(c, "desde C")
        try c.trust(a)
        try a.trust(c)
        try c.service.propose(peer: a.pin, roots: [SyncMessage.SubscribeRoot(id: doc, recursive: true)])
        let (sca, sac) = await run(c, a)
        XCTAssertEqual(sca.end, .done)
        XCTAssertEqual(a.hooks.outcomes(.incoming)[doc], .committed)
        XCTAssertTrue(try texts(a).contains("desde C"))
        XCTAssertEqual(try a.digest(doc), try c.digest(doc))
        _ = await run(a, b)
        XCTAssertEqual(try b.digest(doc), try c.digest(doc))
        XCTAssertEqual(try b.digest(child), try c.digest(child))
    }

    func testRevokeLeavesFurtherEditsLocal() async throws {
        try offer(a, b)
        _ = await run(a, b)
        try a.service.revoke(peer: b.pin)
        try note(a, "solo aquí")
        let (sa, sb) = await run(a, b)
        XCTAssertTrue(sa.received.isEmpty && sb.received.isEmpty && b.hooks.outcomes(.incoming).isEmpty)
        XCTAssertFalse(try texts(b).contains("solo aquí"))
        XCTAssertFalse(try b.service.engine.grants(peer: a.pin).contains { $0.state == .active })
        XCTAssertTrue(try texts(a).contains("solo aquí"))
    }

    /// SyncController.pendingDocuments: documents changed since the engine's cursor, or whose head the peer has not
    /// acknowledged.
    func pending(_ d: SyncDevice, peer: SHA256Hex, docs: [WireUUID]) throws -> Int {
        let engine = d.service.engine
        var waiting = Set(try d.service.adapter.changes(since: try engine.generationCursor()).documents).intersection(docs)
        for doc in docs where !waiting.contains(doc) {
            guard let head = try engine.heads(doc: doc).first?.rev else { continue }
            if try engine.acknowledgedHead(peer: peer, doc: doc) != head { waiting.insert(doc) }
        }
        return waiting.count
    }

    /// A library whose boards predate sync (no tracked write since enabling) reaches «Al día» after one clean round,
    /// on both sides, without any further edit.
    func testFirstSyncWithoutEditsIsUpToDate() async throws {
        XCTAssertEqual(try pending(a, peer: b.pin, docs: [doc, child]), 2)
        try offer(a, b)
        let (sa, sb) = await run(a, b)
        XCTAssertEqual(sa.end, .done); XCTAssertEqual(sb.end, .done)
        XCTAssertEqual(try pending(a, peer: b.pin, docs: [doc, child]), 0)
        XCTAssertEqual(try pending(b, peer: a.pin, docs: [doc, child]), 0)
        XCTAssertGreaterThan(try a.service.engine.generationCursor(), 0)
    }

    /// A card whose asset file is missing on the sender (a transient local condition) never travels without its image:
    /// the board waits, the peer keeps its copy, and the edit travels once the file is back.
    func testBoardWithAMissingAssetFileWaitsInsteadOfDroppingTheImage() async throws {
        try offer(a, b)
        _ = await run(a, b)
        func image(_ d: SyncDevice) throws -> Item? { try d.store.items(in: try XCTUnwrap(d.local(doc))).first { $0.kind == .image } }
        let asset = try XCTUnwrap(try image(a)?.content.assetId)
        let url = a.store.assetURL(asset), aside = url.appendingPathExtension("aside")
        try FileManager.default.moveItem(at: url, to: aside)
        try note(a, "sin archivo")
        XCTAssertThrowsError(try a.service.adapter.export(doc: doc, rev: Self.rev, parents: [], author: Self.author,
                                                          visibility: SyncVisibility(documents: [doc])))
        let (sa, sb) = await run(a, b)
        XCTAssertEqual(sa.end, .done); XCTAssertEqual(sb.end, .done)
        XCTAssertFalse(try texts(b).contains("sin archivo"))
        XCTAssertEqual(try image(b)?.content.assetId, asset)
        XCTAssertFalse(try a.service.adapter.changes(since: try a.service.engine.generationCursor()).documents.contains(doc))
        try FileManager.default.moveItem(at: aside, to: url)
        let (ra, rb) = await run(a, b)
        XCTAssertEqual(ra.end, .done); XCTAssertEqual(rb.end, .done)
        XCTAssertTrue(try texts(b).contains("sin archivo"))
        XCTAssertEqual(try image(b)?.content.assetId, asset)
        XCTAssertEqual(try b.digest(doc), try a.digest(doc))
        XCTAssertEqual(try pending(a, peer: b.pin, docs: [doc, child]), 0)
    }
}
