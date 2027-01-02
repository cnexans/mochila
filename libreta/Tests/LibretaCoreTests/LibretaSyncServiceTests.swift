import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
import LibretaSync
import MochilaSyncCore

/// A PDF of about `bytes` bytes: one drawable page plus an unreferenced, incompressible stream object (PDF readers
/// skip it), so size tests do not pay for text extraction. Same construction as the Kotlin `SyncInteropTest`.
enum LargePDF {
    static func make(bytes: Int) -> Data {
        var out = Data("%PDF-1.4\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        var offsets: [Int] = []
        func object(_ body: Data) {
            offsets.append(out.count)
            out.append(Data("\(offsets.count) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        let content = Data("0 0 m 200 200 l S".utf8)
        object(Data("<< /Type /Catalog /Pages 2 0 R >>".utf8))
        object(Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8))
        object(Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R >>".utf8))
        object(Data("<< /Length \(content.count) >>\nstream\n".utf8) + content + Data("\nendstream".utf8))
        let padding = max(0, bytes - 600)
        var bytes = [UInt8](repeating: 0, count: padding)
        var x: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<padding {
            x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[i] = UInt8(truncatingIfNeeded: x >> 33)
        }
        let filler = Data(bytes)
        object(Data("<< /Length \(padding) >>\nstream\n".utf8) + filler + Data("\nendstream".utf8))
        let xref = out.count
        var table = "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for o in offsets { table += String(format: "%010d 00000 n \n", o) }
        table += "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(Data(table.utf8))
        return out
    }
}

/// One library with sync enabled and a fixed test pin (the TLS layer is not involved: memory transport).
final class SyncLibrary {
    let name: String
    let home: URL
    let store: LibretaStore
    let service: LibretaSyncService
    let pin: SHA256Hex

    init(_ name: String, root: URL, clock: LibretaClock = .system) throws {
        self.name = name
        home = root.appendingPathComponent(name, isDirectory: true)
        store = try LibretaStore(home: home, clock: clock)
        service = LibretaSyncService(store: store)
        service.freeSpace = SyncFixedFreeSpace(bytes: 1 << 40)
        try service.enable()
        pin = SHA256Hex.digest(of: Data(("peer:" + name).utf8))
    }

    var peer: SyncPeer {
        SyncPeer(pin: pin, installation: try! service.installation(), name: name, platform: .mac, pairedAt: Date(timeIntervalSince1970: 0))
    }

    func notebooks(titled title: String) throws -> [Notebook] {
        try store.syncLiveDocuments().notebooks.filter { $0.title == title }
    }

    func elementCount(_ n: Notebook) throws -> Int {
        try store.pages(notebookId: n.id).reduce(0) { $0 + (try store.elements(pageId: $1.id).count) }
    }

    func addStroke(_ n: Notebook, page: Int = 0, x: Double = 10) throws {
        let p = try store.pages(notebookId: n.id)[page]
        let points = (0..<8).map { i in StrokePoint(x: x + Double(i) * 5, y: 20 + Double(i) * 3, pressure: 0.5, tilt: 10, azimuth: 45, time: Double(i) * 8) }
        try store.addElement(try .stroke(StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 1.4), points: points), pageId: p.id)
    }

    func grant(_ g: SyncPeer) throws -> SyncGrant? { try service.engine.grants(peer: g.pin).last }
}

final class LibretaSyncServiceTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-sync-service-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func pair(_ a: SyncLibrary, _ b: SyncLibrary) throws {
        try a.service.trust(b.peer)
        try b.service.trust(a.peer)
    }

    struct Round {
        var a: SyncSessionSummary
        var b: SyncSessionSummary
        var bytes: Int { a.bytesIn + a.bytesOut }
    }

    /// One session, `a` as TLS initiator.
    func run(_ a: SyncLibrary, _ b: SyncLibrary, faultsA: SyncFaultTransport.Faults = .init()) async -> Round {
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        let fa = SyncFaultTransport(ta, faults: faultsA)
        async let ra = a.service.round(over: fa, localPin: a.pin)
        async let rb = b.service.round(over: tb, localPin: b.pin)
        let (x, y) = await (ra, rb)
        return Round(a: x, b: y)
    }

    func share(_ n: Notebook, from a: SyncLibrary, to b: SyncLibrary) async throws -> Round {
        try a.service.propose(peer: b.pin, roots: [try a.service.root(notebook: n.id)])
        try b.service.approve(peer: a.pin)
        let r = await run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(try a.grant(b.peer)?.state, .active)
        XCTAssertEqual(try b.grant(a.peer)?.state, .active)
        return r
    }

    /// RFC «Mandatory type allowlist» with the real Libreta adapter: a receiver whose build lacks one element type
    /// (modelled by narrowing its HELLO types) refuses only the notebook that has such a record, with UNSUPPORTED_TYPE,
    /// no partial write and no COMMITTED; after the upgrade the next round brings it (fix round 2).
    func testUnsupportedElementTypeBlocksOnlyThatNotebookUntilUpgrade() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let plain = try a.store.createNotebook(title: "Simple")
        try a.addStroke(plain)
        let mixed = try a.store.createNotebook(title: "Mixta")
        try a.addStroke(mixed)
        let page = try a.store.pages(notebookId: mixed.id)[0]
        try a.store.addElement(.text(TextData(frame: Rect(x: 10, y: 80, w: 120, h: 30), markdown: "nuevo")), pageId: page.id)
        let mixedDoc = try a.service.adapter.exporter.logical(document: .notebook, mixed.id)
        b.service.adapter.supportedTypes.removeAll { $0 == ElementKind.text.syncTypeID }

        try a.service.propose(peer: b.pin, roots: [try a.service.root(notebook: plain.id), try a.service.root(notebook: mixed.id)])
        try b.service.approve(peer: a.pin)
        let old = await run(a, b)
        XCTAssertEqual(old.a.end, .done)
        XCTAssertEqual(old.a.sent.values.filter { $0 == .committed }.count, 1)
        XCTAssertEqual(old.a.sent.count, 2)
        XCTAssertTrue(old.a.sent.values.contains { "\($0)".contains("unsupportedType") }, "\(old.a.sent)")
        XCTAssertEqual(try b.notebooks(titled: "Simple").first.map(b.elementCount), 1)
        XCTAssertTrue(try b.notebooks(titled: "Mixta").isEmpty, "no partial write")
        XCTAssertNil(try b.service.adapter.exporter.native(doc: mixedDoc).flatMap { try b.store.notebook($0.1) })
        XCTAssertNil(try a.service.engine.acknowledgedHead(peer: b.pin, doc: mixedDoc), "no COMMITTED")

        b.service.adapter.supportedTypes = LibretaSyncAdapter.supportedTypes
        let upgraded = await run(a, b)
        XCTAssertEqual(upgraded.a.end, .done)
        XCTAssertEqual(Array(upgraded.a.sent.values), [.committed])
        let mixedB = try XCTUnwrap(b.notebooks(titled: "Mixta").first)
        XCTAssertEqual(try b.elementCount(mixedB), 2)
        let again = await run(a, b)
        XCTAssertEqual(again.bytes, 0)
    }

    /// A notebook with a second-generation paper needs `libreta.page.v2`: an earlier build refuses only that notebook and
    /// asks for an update; after it, the paper arrives as it is.
    func testNewPaperBlocksOnlyThatNotebookUntilUpgrade() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let plain = try a.store.createNotebook(title: "Simple")
        let paper = PaperSpec(template: .guitarTab, color: .yellow, size: .letter)
        let tab = try a.store.createNotebook(title: "Guitarra", paper: paper)
        b.service.adapter.supportedTypes.removeAll { $0.hasPrefix("libreta.") && $0.hasSuffix(".v2") }
        try a.service.propose(peer: b.pin, roots: [try a.service.root(notebook: plain.id), try a.service.root(notebook: tab.id)])
        try b.service.approve(peer: a.pin)
        let old = await run(a, b)
        XCTAssertEqual(old.a.sent.values.filter { $0 == .committed }.count, 1)
        XCTAssertTrue(old.a.sent.values.contains { "\($0)".contains("unsupportedType") }, "\(old.a.sent)")
        XCTAssertEqual(try b.notebooks(titled: "Simple").count, 1)
        XCTAssertTrue(try b.notebooks(titled: "Guitarra").isEmpty)

        b.service.adapter.supportedTypes = LibretaSyncAdapter.supportedTypes
        _ = await run(a, b)
        let received = try XCTUnwrap(b.notebooks(titled: "Guitarra").first)
        XCTAssertEqual(received.defaultPaper, paper)
        XCTAssertEqual(try b.store.pages(notebookId: received.id).map(\.paper), [paper])
        let again = await run(a, b)
        XCTAssertEqual(again.bytes, 0)
    }

    /// Live page keys of a notebook, in display order.
    func liveKeys(_ lib: SyncLibrary, _ n: Notebook) throws -> [String] { try lib.store.pages(notebookId: n.id).map(\.sortKey) }

    /// A page key can be reused once a trashed page is purged on one device (appended pages go after the greatest key,
    /// Papelera included, and that page is gone), while the peer still holds it in its own Papelera. Restoring it there
    /// re-keys it right after the live page that took its key, and a notebook that already has two live pages with the
    /// same key (an older build) is still accepted: order ties break by (sort key, id), and edits keep syncing.
    func testRestoredPageWhoseKeyWasReusedKeepsSyncing() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let n = try a.store.createNotebook(title: "Claves")
        let p = try a.store.addPage(notebookId: n.id)
        _ = try await share(n, from: a, to: b)
        let nb = try XCTUnwrap(b.notebooks(titled: "Claves").first)

        try a.store.deletePages([p.id])
        _ = await run(a, b)
        let pb = try XCTUnwrap(b.store.trash().pages.first { $0.sortKey == p.sortKey })
        try a.store.deletePagesForever([p.id])
        let q = try a.store.addPage(notebookId: n.id)
        XCTAssertEqual(q.sortKey, p.sortKey, "the purged page's key is reused")
        _ = await run(a, b)
        try b.store.restorePages([pb.id])
        let keysB = try liveKeys(b, nb)
        XCTAssertEqual(keysB.count, 3)
        XCTAssertEqual(Set(keysB).count, 3, "the restored page is re-keyed after the one that took its key")
        let r = await run(b, a)
        XCTAssertEqual(Array(r.a.sent.values) + Array(r.b.sent.values), [.committed])
        XCTAssertEqual(try liveKeys(a, n), keysB)

        // Two live pages with the same key (written by an older build): the revision is accepted and edits keep coming.
        let pages = try b.store.pages(notebookId: nb.id)
        try b.store.db.run("UPDATE pages SET sort_key = ? WHERE id = ?", [pages[2].sortKey, pages[1].id])
        try b.addStroke(nb, page: 0)
        let dup = await run(b, a)
        XCTAssertEqual(Array(dup.a.sent.values), [.committed], "B is the initiator: \(dup.a.sent)")
        XCTAssertEqual(try a.elementCount(n), 1)
        try b.addStroke(nb, page: 0, x: 60)
        let again = await run(b, a)
        XCTAssertEqual(Array(again.a.sent.values), [.committed])
        XCTAssertEqual(try a.elementCount(n), 2)
    }

    /// The record payloads of the head manifest of `doc` on `lib`.
    func headRecords(_ lib: SyncLibrary, _ doc: WireUUID) throws -> Set<SHA256Hex> {
        let rows = try LibretaSyncSQL(store: lib.store).query("""
            SELECT m.bytes AS bytes FROM mochila_sync_heads h JOIN mochila_sync_revisions r ON r.doc = h.doc AND r.rev = h.rev
            JOIN mochila_sync_manifests m ON m.digest = r.digest WHERE h.doc = ?
            """, [.text(doc.string)])
        let bytes = try XCTUnwrap(rows.first?.blob("bytes"))
        return Set(try SyncManifestCodec.decode(bytes, expecting: nil).records.map(\.hash))
    }

    /// Purging a trashed notebook after the retention also deletes its record payloads (text, strokes) from
    /// `libreta_sync_objects`; payloads of live documents stay (fix round 2).
    func testPurgeCollectsTheDocumentsRecordPayloads() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let gone = try a.store.createNotebook(title: "Se va")
        try a.addStroke(gone)
        let kept = try a.store.createNotebook(title: "Se queda")
        try a.addStroke(kept, x: 40)
        try a.service.propose(peer: b.pin, roots: [try a.service.root(notebook: gone.id), try a.service.root(notebook: kept.id)])
        try b.service.approve(peer: a.pin)
        let first = await run(a, b)
        XCTAssertEqual(first.b.end, .done)
        let goneDoc = try a.service.adapter.exporter.logical(document: .notebook, gone.id)
        let keptDoc = try a.service.adapter.exporter.logical(document: .notebook, kept.id)
        let goneRecords = try headRecords(b, goneDoc), keptRecords = try headRecords(b, keptDoc)
        let only = goneRecords.subtracting(keptRecords)
        XCTAssertFalse(only.isEmpty)
        for h in goneRecords.union(keptRecords) { XCTAssertTrue(try b.service.adapter.holds(h)) }

        try a.store.trashNotebook(gone.id)
        let deleted = await run(a, b)
        XCTAssertEqual(deleted.b.end, .done)
        let local = try XCTUnwrap(b.service.adapter.exporter.native(doc: goneDoc)).1
        XCTAssertNotNil(try b.store.notebook(local)?.deletedAt)
        try b.service.adapter.purge(doc: goneDoc)
        XCTAssertNil(try b.store.notebook(local))
        for h in only { XCTAssertFalse(try b.service.adapter.holds(h), "purged content does not survive in libreta_sync_objects") }
        for h in keptRecords { XCTAssertTrue(try b.service.adapter.holds(h), "a live document keeps its payloads") }
        // Nothing echoes and the kept notebook still syncs unchanged.
        let again = await run(a, b)
        XCTAssertEqual(again.bytes, 0)
    }

    /// PRD «Different libraries», both revocation ends: approve one notebook, edit it on the other side, see it come
    /// back, revoke, and further edits stay local. Same-title notebooks stay independent; unrelated items are kept.
    /// The service's adapter delegates trash and duplicate links to LibretaSyncReviews (integration of M26–M28).
    func testAdapterDelegatesTrashToReviews() throws {
        let a = try SyncLibrary("a", root: root)
        let nb = try a.store.createNotebook(title: "Papelera")
        let doc = try a.service.adapter.exporter.logical(document: .notebook, nb.id)
        try a.service.adapter.purge(doc: doc)
        XCTAssertNotNil(try a.store.notebook(nb.id), "purge of a live notebook is a no-op")
        try a.store.trashNotebook(nb.id)
        try a.service.adapter.restore(doc: doc)
        XCTAssertNil(try a.store.notebook(nb.id)?.deletedAt)
        try a.store.trashNotebook(nb.id)
        try a.service.adapter.purge(doc: doc)
        XCTAssertNil(try a.store.notebook(nb.id), "purge after the retention deletes it for good")
        XCTAssertThrowsError(try a.service.adapter.relink(doc: WireUUID.random(), to: WireUUID.random()))
    }

    func testDifferentLibrariesRevokedFromEitherEnd() async throws {
        for revokeOnOwner in [true, false] {
            let a = try SyncLibrary("a-\(revokeOnOwner)", root: root), b = try SyncLibrary("b-\(revokeOnOwner)", root: root)
            try pair(a, b)
            let folderA = try a.store.createFolder(title: "Clases")
            let x = try a.store.createNotebook(title: "Apuntes", folderId: folderA.id)
            try a.addStroke(x)
            let unrelatedA = try a.store.createNotebook(title: "Privada")
            let sameTitleB = try b.store.createNotebook(title: "Apuntes")
            try b.addStroke(sameTitleB, x: 200)
            let folderB = try b.store.createFolder(title: "Mías")
            _ = try b.store.createNotebook(title: "Diario", folderId: folderB.id)

            let first = try await share(x, from: a, to: b)
            XCTAssertGreaterThan(first.bytes, 0)
            let copies = try b.notebooks(titled: "Apuntes")
            XCTAssertEqual(copies.count, 2, "the same-title notebook stays independent")
            let copy = try XCTUnwrap(copies.first { $0.id != sameTitleB.id })
            XCTAssertEqual(try b.elementCount(copy), 1)
            XCTAssertEqual(try b.elementCount(sameTitleB), 1)
            XCTAssertTrue(try b.notebooks(titled: "Privada").isEmpty, "outside the grant")
            XCTAssertEqual(try b.notebooks(titled: "Diario").first?.folderId, folderB.id)

            // Edit on B, see it on A (B initiates this time).
            try b.addStroke(copy, x: 60)
            let back = await run(b, a)
            XCTAssertEqual(back.a.end, .done)
            XCTAssertEqual(try a.elementCount(x), 2)
            XCTAssertEqual(try a.notebooks(titled: "Apuntes").count, 1, "no duplicate on the owner")
            XCTAssertEqual(try a.store.notebook(x.id)?.folderId, folderA.id, "a redacted parent keeps the local folder")
            XCTAssertNil(copy.folderId)
            XCTAssertNotNil(try a.store.notebook(unrelatedA.id))

            // Repeat round: zero document bytes either way.
            let repeatRound = await run(a, b)
            XCTAssertEqual(repeatRound.a.end, .done)
            XCTAssertEqual(repeatRound.bytes, 0)
            XCTAssertTrue(repeatRound.a.sent.isEmpty && repeatRound.a.received.isEmpty)

            // Revoke from one end; the other learns it in the next session.
            try (revokeOnOwner ? a : b).service.revoke(peer: (revokeOnOwner ? b : a).pin)
            let revoked = await run(a, b)
            XCTAssertEqual(revoked.bytes, 0)
            XCTAssertEqual(try a.grant(b.peer)?.state, .revoked)
            XCTAssertEqual(try b.grant(a.peer)?.state, .revoked)

            // Further edits stay local, in both directions.
            try b.addStroke(copy, x: 120)
            try a.addStroke(x, x: 160)
            let after = await run(b, a)
            XCTAssertEqual(after.bytes, 0)
            XCTAssertEqual(try a.elementCount(x), 3)
            XCTAssertEqual(try b.elementCount(copy), 3)
            XCTAssertEqual(try a.store.integrityCheck(), "ok")
            XCTAssertEqual(try b.store.integrityCheck(), "ok")
        }
    }

    /// Kill mid-DATA, then resume from the verified prefix: the second session fetches only the rest, and the notebook
    /// arrives once.
    func testInterruptedTransferResumesWithoutDuplicates() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let pdf = LargePDF.make(bytes: 3_000_000)
        let n = try a.store.importPDF(pdf, fileName: "clase.pdf").notebook
        try a.service.propose(peer: b.pin, roots: [try a.service.root(notebook: n.id)])
        try b.service.approve(peer: a.pin)
        let cut = await run(a, b, faultsA: SyncFaultTransport.Faults(closeBeforeBinary: 6))
        XCTAssertNotEqual(cut.b.end, .done)
        let pending = try b.service.engine.allPendingTransfers()
        XCTAssertFalse(pending.isEmpty, "the verified prefix is recorded")
        let prefix = pending.map(\.received).reduce(0, +)
        XCTAssertGreaterThan(prefix, 0)
        XCTAssertTrue(try b.notebooks(titled: n.title).isEmpty, "nothing applied before the whole closure verified")

        let resumed = await run(a, b)
        XCTAssertEqual(resumed.a.end, .done)
        XCTAssertEqual(resumed.b.end, .done)
        XCTAssertLessThan(resumed.b.bytesIn, pdf.count, "resumed from the prefix, not from zero")
        XCTAssertLessThanOrEqual(cut.b.bytesIn + resumed.b.bytesIn, pdf.count + 64 * 1024)
        XCTAssertEqual(try b.notebooks(titled: n.title).count, 1)
        XCTAssertTrue(try b.service.engine.allPendingTransfers().isEmpty)
        let copy = try XCTUnwrap(b.notebooks(titled: n.title).first)
        let page = try b.store.pages(notebookId: copy.id)[0]
        guard case .pdf(let asset, _) = page.background else { return XCTFail("pdf background") }
        XCTAssertEqual(try b.store.assetData(asset), pdf)
    }

    /// PRD «One pen stroke on a 200 MB PDF» at 20 MB: after the first sync, one stroke moves only the element and page
    /// records plus the manifest.
    func testPenStrokeOnLargePDFTransfersOnlyRecords() async throws {
        let size = Int(ProcessInfo.processInfo.environment["LIBRETA_SYNC_PDF_BYTES"] ?? "") ?? 20_000_000
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let n = try a.store.importPDF(LargePDF.make(bytes: size), fileName: "libro.pdf").notebook
        let first = try await share(n, from: a, to: b)
        XCTAssertGreaterThanOrEqual(first.b.bytesIn, size - 1024)
        try a.addStroke(n)
        let stroke = await run(a, b)
        XCTAssertEqual(stroke.b.end, .done)
        XCTAssertEqual(stroke.a.sent.values.first, .committed)
        XCTAssertGreaterThan(stroke.b.bytesIn, 0)
        XCTAssertLessThan(stroke.b.bytesIn, 64 * 1024, "only the manifest, page and element records")
        let copy = try XCTUnwrap(b.notebooks(titled: n.title).first)
        XCTAssertEqual(try b.elementCount(copy), 1)
        print("sync-perf pdf_bytes=\(size) first_bytes=\(first.b.bytesIn) stroke_bytes=\(stroke.b.bytesIn)")
    }

    /// PRD «A → B → C»: A shares with B, B with C, then C with A. Everything converges with no repeated imports and no
    /// loop: once converged, every pair moves zero bytes.
    func testMultiHopConvergesWithoutLoops() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root), c = try SyncLibrary("c", root: root)
        try pair(a, b)
        try pair(b, c)
        try pair(c, a)
        let x = try a.store.createNotebook(title: "Viaje")
        try a.addStroke(x)
        _ = try await share(x, from: a, to: b)
        let onB = try XCTUnwrap(b.notebooks(titled: "Viaje").first)
        _ = try await share(onB, from: b, to: c)
        let onC = try XCTUnwrap(c.notebooks(titled: "Viaje").first)
        let closing = try await share(onC, from: c, to: a)
        XCTAssertEqual(closing.bytes, 0, "A already holds the same revision")
        XCTAssertEqual(try a.notebooks(titled: "Viaje").count, 1)

        try c.addStroke(onC, x: 80)
        let ca = await run(c, a)
        XCTAssertEqual(ca.a.sent.count, 1)
        XCTAssertEqual(try a.elementCount(x), 2)
        _ = await run(a, b)
        XCTAssertEqual(try b.elementCount(onB), 2)
        let bc = await run(b, c)
        XCTAssertEqual(bc.bytes, 0, "C made that revision")
        for (p, q) in [(a, b), (b, c), (c, a), (b, a)] {
            let r = await run(p, q)
            XCTAssertEqual(r.a.end, .done)
            XCTAssertEqual(r.bytes, 0, "\(p.name) ↔ \(q.name) converged")
        }
        for lib in [a, b, c] {
            XCTAssertEqual(try lib.notebooks(titled: "Viaje").count, 1, lib.name)
            XCTAssertEqual(try lib.notebooks(titled: "Viaje").first.map(lib.elementCount), 2, lib.name)
        }
    }

    /// Reopen offline: synced content is plain library content, editable with no peer, and the change is captured.
    func testReopenOfflineStaysEditable() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let x = try a.store.createNotebook(title: "Offline")
        _ = try await share(x, from: a, to: b)
        let generation = try b.store.syncGeneration()
        let reopened = try LibretaStore(home: b.home)
        let copy = try XCTUnwrap(reopened.syncLiveDocuments().notebooks.first { $0.title == "Offline" })
        let page = try reopened.pages(notebookId: copy.id)[0]
        try reopened.addElement(.text(TextData(frame: Rect(x: 10, y: 10, w: 100, h: 40), markdown: "sin red")), pageId: page.id)
        XCTAssertEqual(try reopened.elements(pageId: page.id).count, 1)
        XCTAssertGreaterThan(try reopened.syncGeneration(), generation)
        let service = LibretaSyncService(store: reopened)
        XCTAssertTrue(service.isEnabled)
        XCTAssertEqual(try service.status().peers.count, 1)
    }

    /// Security review round 2: export discloses only active scopes. A folder merely proposed to peer C stays hidden
    /// from peer B (B receives the notebook inside it at its root, with no placeholder folder); once the folder grant
    /// with C is active, its ID becomes visible to every export (accepted exception in REVIEW.md: one revision serves
    /// all peers, so B would see C's folder by ID).
    func testAFolderProposedToAnotherPeerIsNotDisclosed() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root), c = try SyncLibrary("c", root: root)
        try pair(a, b)
        try pair(a, c)
        let folder = try a.store.createFolder(title: "Solo C")
        let nb = try a.store.createNotebook(title: "Compartido", folderId: folder.id)
        let folderID = try a.service.adapter.exporter.logical(document: .folder, folder.id)
        _ = try a.service.propose(peer: c.pin, roots: [try a.service.root(folder: folder.id)])
        XCTAssertFalse(try a.service.scopeDocuments().contains(folderID), "a proposed grant discloses nothing")
        _ = try await share(nb, from: a, to: b)
        XCTAssertEqual(try b.notebooks(titled: "Compartido").count, 1)
        XCTAssertEqual(try b.store.syncLiveDocuments().folders.count, 0, "B never learns the folder proposed to C")
        try c.service.approve(peer: a.pin)
        let r = await run(a, c)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(try a.grant(c.peer)?.state, .active)
        XCTAssertTrue(try a.service.scopeDocuments().contains(folderID), "pinned: an active grant's IDs are visible to all exports")
        XCTAssertEqual(try c.store.syncLiveDocuments().folders.map(\.title), ["Solo C"])
        XCTAssertEqual(try c.notebooks(titled: "Compartido").count, 1, "the activation round re-exports under the new scope")
    }

    func testStatusAndForget() throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        try a.service.approve(peer: b.pin)
        var s = try a.service.status()
        XCTAssertTrue(s.enabled)
        XCTAssertEqual(s.peers.map(\.peer.pin), [b.pin])
        XCTAssertTrue(s.peers[0].approvalPending)
        try a.service.forget(peer: b.pin)
        s = try a.service.status()
        XCTAssertTrue(s.peers.isEmpty)
        XCTAssertThrowsError(try a.service.propose(peer: b.pin, roots: []))
        // A library that never enabled sync has no engine tables.
        let plain = try LibretaStore(home: root.appendingPathComponent("plain"))
        XCTAssertFalse(LibretaSyncService(store: plain).isEnabled)
        XCTAssertTrue(try plain.db.query("SELECT name FROM sqlite_master WHERE name LIKE 'mochila_sync_%'").isEmpty)
    }
}
