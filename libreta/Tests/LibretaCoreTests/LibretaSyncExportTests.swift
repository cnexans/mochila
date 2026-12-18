import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
import LibretaSync
import MochilaSyncCore

/// Builds `conformance/sync/<name>.json` with the scenario DSL (plus `setBackground`) and exports its documents with the
/// sequence allocator. Shared by the export and apply tests; Kotlin twin `SyncFixture` in dev.libreta:sync tests.
final class LibretaSyncFixture {
    let run: ScenarioRun
    let spec: JSONValue
    var store: LibretaStore { run.store }

    init(home: URL, name: String = "library") throws {
        spec = try JSONValue.parse(Data(contentsOf: ConformanceTests.root.appendingPathComponent("sync/\(name).json")))
        run = try ScenarioRun(home: home, root: ConformanceTests.root)
        for step in spec["steps"]?.arrayValue ?? [] {
            if step["do"]?.stringValue == "setBackground" {
                run.clock.advance(ms: 1000)
                let page = try run.ref(step["page"])
                let bg: PageBackground
                if let pdf = step["pdf"] {
                    bg = .pdf(assetId: try run.ref(pdf), pageIndex: step["pageIndex"]?.intValue ?? 0)
                } else {
                    bg = .image(assetId: try run.ref(step["image"]))
                }
                try store.setBackground(bg, pageId: page)
                continue
            }
            let out = run.step(step)
            if let e = out["error"] { throw LibretaError(.invalid, "fixture step \(step["do"]?.stringValue ?? "?"): \(CanonicalJSON.string(e))") }
        }
    }

    var exportLabels: [String] { (spec["export"]?.arrayValue ?? []).compactMap(\.stringValue) }

    static let author = LibretaSyncIDAllocator.derived("author:fixture")
    static func rev(_ label: String) -> WireUUID { LibretaSyncIDAllocator.derived("rev:" + label) }

    /// Exports every listed document in order: (label, revision).
    func exportAll(_ exporter: LibretaSyncExporter) throws -> [(String, SyncExportedRevision)] {
        try exportLabels.map { label in
            let local = try run.ref(.string("@" + label))
            let kind: SyncDocumentKind = try store.folder(local) != nil ? .folder : .notebook
            let doc = try exporter.logical(document: kind, local)
            return (label, try exporter.export(doc: doc, rev: Self.rev(label), parents: [], author: Self.author, visibility: nil))
        }
    }

    /// The shared expected form: manifest and every payload parsed, per document.
    static func summary(_ exported: [(String, SyncExportedRevision)]) throws -> JSONValue {
        .object(["documents": .array(try exported.map { label, r in
            .object([
                "label": .string(label), "digest": .string(r.digest.string),
                "manifest": try JSONValue.parse(r.manifestBytes),
                "records": .array(try r.manifest.records.map { d in
                    .object(["id": .string(d.id.string), "type": .string(d.type),
                             "payload": try JSONValue.parse(r.records[d.hash] ?? Data())])
                }),
            ])
        })])
    }
}

final class LibretaSyncExportTests: XCTestCase {
    var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    /// Both cores export the fixture library to the same bytes: `sync/library.expected.json` is shared with Kotlin.
    func testFixtureExportMatchesSharedExpectation() throws {
        let fx = try LibretaSyncFixture(home: home)
        let exporter = LibretaSyncExporter(store: fx.store, ids: LibretaMemoryIDMap(), allocator: .sequence())
        let exported = try fx.exportAll(exporter)
        let actual = try LibretaSyncFixture.summary(exported)
        let url = ConformanceTests.root.appendingPathComponent("sync/library.expected.json")
        if ConformanceTests.recording {
            try (PrettyJSON.string(actual) + "\n").write(to: url, atomically: true, encoding: .utf8)
            return
        }
        let expected = try JSONValue.parse(Data(contentsOf: url))
        XCTAssertEqual(CanonicalJSON.string(actual), CanonicalJSON.string(expected))
        for (_, r) in exported {
            XCTAssertEqual(try SyncManifestCodec.decode(r.manifestBytes, expecting: SyncProtocolID(app: "libreta")), r.manifest)
            for d in r.manifest.records {
                XCTAssertEqual(SHA256Hex.digest(of: r.records[d.hash] ?? Data()), d.hash)
                XCTAssertNotNil(SyncStructure.fromSyncTypeID(d.type) ?? ElementKind.fromSyncTypeID(d.type).map { _ in .page })
            }
        }
    }

    /// ROOTS sizes read asset IDs from the JSON columns (review fix 3): the same bytes as decoding every element, but a
    /// stroke row is never decoded (a large handwritten library made the selection screen read every stroke).
    func testNotebookSizeMatchesTheDecodedSumWithoutDecodingStrokes() throws {
        let fx = try LibretaSyncFixture(home: home)
        let s = fx.store
        let notebooks = try s.syncLiveDocuments().notebooks
        func decoded(_ id: String) throws -> Int {
            let rows = try s.db.queryOne("""
                SELECT IFNULL(SUM(length(e.data_json) + IFNULL(length(e.stroke_blob), 0)), 0) AS n
                FROM elements e JOIN pages p ON p.id = e.page_id WHERE p.notebook_id = ? AND p.deleted_at IS NULL
                """, [id])?.int("n") ?? 0
            var assets = Set<String>()
            if let a = try s.notebook(id)?.cover.imageAssetId { assets.insert(a) }
            for p in try s.pages(notebookId: id) {
                if let a = p.background.assetId { assets.insert(a) }
                for e in try s.elements(pageId: p.id) { if let a = e.content.assetId { assets.insert(a) } }
            }
            return try assets.reduce(rows) { $0 + (try s.asset($1)?.byteSize ?? 0) }
        }
        XCTAssertFalse(notebooks.isEmpty)
        for n in notebooks { XCTAssertEqual(try s.syncNotebookBytes(n.id), try decoded(n.id), n.title) }
        XCTAssertTrue(try notebooks.contains { try s.syncNotebookBytes($0.id) > 1000 }, "the fixture's PDF and image count")
        let before = try notebooks.map { try s.syncNotebookBytes($0.id) }
        // Same length, no longer decodable: the size must not depend on decoding stroke rows.
        try s.db.run("UPDATE elements SET data_json = '!' || substr(data_json, 2) WHERE kind = 'stroke'")
        XCTAssertEqual(try notebooks.map { try s.syncNotebookBytes($0.id) }, before)
    }

    func testExportIsStableAndCarriesNoNativeState() throws {
        let fx = try LibretaSyncFixture(home: home)
        let exporter = LibretaSyncExporter(store: fx.store, ids: LibretaMemoryIDMap(), allocator: .sequence())
        let first = try fx.exportAll(exporter)
        let second = try fx.exportAll(exporter)
        XCTAssertEqual(first.map(\.1.digest), second.map(\.1.digest), "same generation, same digests")

        // Native IDs, paths and local-only fields never appear.
        var natives: [String] = []
        for f in try fx.store.allFolders() { natives.append(f.id) }
        for n in try fx.store.syncLiveDocuments().notebooks {
            natives.append(n.id)
            for p in try fx.store.pages(notebookId: n.id, includeDeleted: true) {
                natives.append(p.id)
                natives += try fx.store.elements(pageId: p.id).map(\.id)
            }
        }
        for (_, r) in first {
            let blobs = [r.manifestBytes] + Array(r.records.values)
            for b in blobs {
                let s = String(decoding: b, as: UTF8.self)
                for id in natives { XCTAssertFalse(s.contains(id), "native id leaked") }
                for key in ["openedAt", "lastPageId", "deletedAt", "favorite", fx.store.location.root.path] {
                    XCTAssertFalse(s.contains(key), "\(key) leaked")
                }
            }
        }

        // Strokes keep their LBS1 bytes; assets are referenced by their SHA-256 (= Libreta asset id).
        let nbLocal = try fx.run.ref(.string("@nb"))
        let nb = first.first { $0.0 == "nb" }!.1
        let strokes = try fx.store.pages(notebookId: nbLocal).flatMap { try fx.store.elements(pageId: $0.id) }
            .compactMap { $0.content.strokeBlob?.base64EncodedString() }
        let exportedStrokes = try nb.records.values.compactMap { try JSONValue.parse($0)["stroke"]?.stringValue }
        XCTAssertEqual(Set(strokes), Set(exportedStrokes))
        XCTAssertEqual(strokes.count, 4)
        // A pencil stroke without its own grain is exported with its native id's seed made explicit.
        let page = try fx.store.pages(notebookId: nbLocal)[0]
        let bare = try fx.store.addElement(try .stroke(StrokeStyle(tool: .pencil, color: "#1C1C1EFF", width: 1),
                                                       points: [StrokePoint(x: 1, y: 1, pressure: 0.5, tilt: 0, azimuth: 0, time: 0),
                                                                StrokePoint(x: 9, y: 9, pressure: 0.5, tilt: 0, azimuth: 0, time: 8)]),
                                           pageId: page.id)
        if case .stroke(let st, _) = bare.content { XCTAssertNil(st.grain) } else { XCTFail("not a stroke") }
        let again = try exporter.export(doc: nb.manifest.doc, rev: LibretaSyncFixture.rev("nb2"), parents: [], author: LibretaSyncFixture.author,
                                        visibility: nil)
        let bareID = try exporter.logical(LibretaSyncKind.element, bare.id)
        let barePayload = try JSONValue.parse(again.records[again.manifest.records.first { $0.id == bareID }!.hash]!)
        XCTAssertEqual(barePayload["data"]?["grain"]?.stringValue, StrokeStyle.grainHex(InkGeometry.seed(forElementId: bare.id)))
        let assetHashes = Set(nb.manifest.records.flatMap(\.assets).map(\.hash.string))
        XCTAssertEqual(assetHashes, Set([try fx.run.ref(.string("@pdf")), try fx.run.ref(.string("@img"))]))
        for d in nb.manifest.records.flatMap(\.assets) {
            XCTAssertEqual(SHA256Hex.digest(of: try fx.store.assetData(d.hash.string)), d.hash)
        }
        // The pencil stroke without grain carries its seed explicitly; the trashed page is not exported.
        let types = nb.manifest.records.map(\.type)
        XCTAssertEqual(types.filter { $0 == "libreta.page.v1" }.count, 3)
        XCTAssertEqual(types.filter { $0 == "libreta.pdf.v1" }.count, 1)
        XCTAssertEqual(nb.manifest.requiredTypes, ["libreta.image.v1", "libreta.notebook.v1", "libreta.page.v1", "libreta.pdf.v1",
                                                   "libreta.stroke.v1", "libreta.text.v1"])
    }

    func testDeletedDocumentsExportDelete() throws {
        let fx = try LibretaSyncFixture(home: home)
        let exporter = LibretaSyncExporter(store: fx.store, ids: LibretaMemoryIDMap(), allocator: .sequence())
        let loose = try fx.run.ref(.string("@loose"))
        let doc = try exporter.logical(document: .notebook, loose)
        try fx.store.trashNotebook(loose)
        let r = try exporter.export(doc: doc, rev: LibretaSyncFixture.rev("x"), parents: [LibretaSyncFixture.rev("loose")],
                                    author: LibretaSyncFixture.author, visibility: nil)
        XCTAssertEqual(r.manifest.kind, .delete)
        XCTAssertEqual(r.manifest.affected, [doc])
        XCTAssertNil(r.manifest.root)
        XCTAssertEqual(try SyncManifestCodec.decode(r.manifestBytes, expecting: nil), r.manifest)
    }

    func testVisibilityRedactsOutOfScopeFolders() throws {
        let fx = try LibretaSyncFixture(home: home)
        let exporter = LibretaSyncExporter(store: fx.store, ids: LibretaMemoryIDMap(), allocator: .sequence())
        let nb = try exporter.logical(document: .notebook, try fx.run.ref(.string("@nb")))
        let r = try exporter.export(doc: nb, rev: LibretaSyncFixture.rev("nb"), parents: [], author: LibretaSyncFixture.author,
                                    visibility: SyncVisibility(documents: [nb]))
        let root = try JSONValue.parse(r.records[r.manifest.records.first { $0.id == nb }!.hash]!)
        XCTAssertTrue(root["folderId"]?.isNull ?? false)
    }

    func testFolderExpansionCoversNewDescendantsAndChangeFeed() throws {
        let fx = try LibretaSyncFixture(home: home)
        let exporter = LibretaSyncExporter(store: fx.store, ids: LibretaMemoryIDMap(), allocator: .sequence())
        let fac = try exporter.logical(document: .folder, try fx.run.ref(.string("@fac")))
        let before = try exporter.documents(in: [.init(id: fac, recursive: true)])
        XCTAssertEqual(before.count, 4, "fac, alg, empty and nb")
        XCTAssertEqual(try exporter.documents(in: [.init(id: fac, recursive: false)]), [fac])
        try fx.store.enableSyncTracking()
        let g = try exporter.changes(since: 0).generation
        let n = try fx.store.createNotebook(title: "Nueva", folderId: try fx.run.ref(.string("@empty")))
        let after = try exporter.documents(in: [.init(id: fac, recursive: true)])
        let newDoc = try exporter.logical(document: .notebook, n.id)
        XCTAssertEqual(Set(after), Set(before).union([newDoc]))
        XCTAssertEqual(try exporter.changes(since: g).documents, [newDoc])
        let library = try exporter.roots()[0]
        XCTAssertEqual(library.kind, .library)
        XCTAssertEqual(try exporter.documents(in: [.init(id: library.id, recursive: true)]).count, 6)
    }
    /// Fix round 3: a round and «Qué sincronizar» both met a new folder; the one whose insert lost failed with
    /// `mappingConflict` («Editar» opened nothing on Android). The loser now takes the winner's mapping.
    func testLogicalTakesAConcurrentMapping() throws {
        let fx = try LibretaSyncFixture(home: home)
        let racing = RacingIDMap()
        let exporter = LibretaSyncExporter(store: fx.store, ids: racing, allocator: .sequence())
        let loose = try fx.run.ref(.string("@loose"))
        let winner = LibretaSyncIDAllocator.derived("winner")
        racing.raceOnce = (LibretaSyncKind.notebook, loose, winner)
        XCTAssertEqual(try exporter.logical(document: .notebook, loose), winner)
        XCTAssertEqual(try exporter.logical(document: .notebook, loose), winner)
    }
}

/// Maps `raceOnce` itself right before the first insert, as another thread would between the lookup and the insert.
private final class RacingIDMap: LibretaSyncIDMap {
    let inner = LibretaMemoryIDMap()
    var raceOnce: (String, String, WireUUID)?
    func logicalID(kind: String, local: String) throws -> WireUUID? { try inner.logicalID(kind: kind, local: local) }
    func localID(kind: String, logical: WireUUID) throws -> String? { try inner.localID(kind: kind, logical: logical) }
    func map(kind: String, local: String, logical: WireUUID) throws {
        if let (k, l, w) = raceOnce {
            raceOnce = nil
            try inner.map(kind: k, local: l, logical: w)
        }
        if let existing = try inner.logicalID(kind: kind, local: local), existing != logical {
            throw SyncStoreError(.mappingConflict, "mochila_sync_mappings")
        }
        try inner.map(kind: kind, local: local, logical: logical)
    }
}
