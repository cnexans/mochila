import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Streaming `.libreta` reading/writing (`ArchiveStream.swift`) and the carried-image rules.
final class ArchiveStreamTests: LibretaTestCase {
    private func streamParse(_ data: Data, maxAssetText: Int = 1 << 30) throws -> (JSONValue, [Int: CarriedAssetData]) {
        let temp = try store.location.makeTemporaryDirectory(prefix: "test")
        let parser = try ArchiveJSONParser(input: ArchiveInput(stream: InputStream(data: data), maxBytes: 1 << 30),
                                           tempDirectory: temp, maxAssetTextLength: maxAssetText)
        return (try parser.parseDocument(), parser.carried)
    }

    /// The streaming parser accepts exactly what `JSONParser` accepts, with the same values (asset data aside).
    func test_streamingParserMatchesStrictParser() throws {
        var rng = SplitMix64(seed: 0x5EED)
        let pieces: [String] = ["{", "}", "[", "]", ",", ":", "\"", "\\", "\\u", "D800", "\\uDC00", "é", "1", "-", "0", ".", "e",
                                "+", "true", "null", "fals", " ", "\n", "\"a\"", "\"assets\"", "\"data\"", "1e400", "\u{01}"]
        func randomValue(_ depth: Int) -> JSONValue {
            switch rng.next() % (depth > 3 ? 4 : 6) {
            case 0: return .number(Double(Int(rng.next() % 2001)) / 8 - 100)
            case 1: return .string(["", "hola", "a\"b\\c", "ñ\u{1F600}", "\u{0}\u{1F}", "aG9sYQ=="][Int(rng.next() % 6)])
            case 2: return [.null, .bool(true), .bool(false)][Int(rng.next() % 3)]
            case 3: return .string(String(repeating: "x", count: Int(rng.next() % 70_000)))
            case 4: return .array((0..<Int(rng.next() % 4)).map { _ in randomValue(depth + 1) })
            default:
                var o: [String: JSONValue] = [:]
                for _ in 0..<Int(rng.next() % 4) { o[["a", "data", "assets", "id", "é"][Int(rng.next() % 5)]] = randomValue(depth + 1) }
                return .object(o)
            }
        }
        var agreements = 0
        for i in 0..<1500 {
            var bytes = Array(CanonicalJSON.data(randomValue(0)))
            if i % 3 != 0 {
                for _ in 0..<Int(rng.next() % 3) + 1 {
                    let at = bytes.isEmpty ? 0 : Int(rng.next() % UInt64(bytes.count + 1))
                    switch rng.next() % 3 {
                    case 0: bytes.insert(contentsOf: Array(pieces[Int(rng.next() % UInt64(pieces.count))].utf8), at: at)
                    case 1: if at < bytes.count { bytes.remove(at: at) }
                    default: if at < bytes.count { bytes[at] = UInt8(truncatingIfNeeded: rng.next()) }
                    }
                }
            }
            let data = Data(bytes)
            let strict = try? JSONParser.parse(data)
            let streamed: JSONValue?
            do { streamed = try streamParse(data).0 } catch is ArchiveJSONError { streamed = nil }
            XCTAssertEqual(strict, streamed, "document \(i): \(String(decoding: data.prefix(200), as: UTF8.self))")
            if strict == streamed { agreements += 1 }
        }
        XCTAssertEqual(agreements, 1500)
    }

    func test_assetDataIsDecodedIntoFilesWhileReading() throws {
        let blob = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let b64 = blob.base64EncodedString()
        // `\/` and `\u0041` are ordinary JSON escapes inside the base64 text.
        let text = "{\"assets\":[{\"data\":\"\(b64.replacingOccurrences(of: "/", with: "\\/"))\",\"id\":\"x\"},{\"data\":\"\\u0041AAA\"}],\"x\":{\"data\":\"aG9sYQ==\"}}"
        let (root, carried) = try streamParse(Data(text.utf8))
        XCTAssertEqual(carried.count, 2, "only the root assets' data is streamed")
        let first = try XCTUnwrap(carried[0])
        XCTAssertTrue(first.canonical)
        XCTAssertEqual(first.byteCount, blob.count)
        XCTAssertEqual(first.sha256, AssetInspector.sha256(blob))
        XCTAssertEqual(try Data(contentsOf: first.file), blob)
        XCTAssertEqual(carried[1]?.byteCount, 3)
        XCTAssertEqual(root["x"]?["data"]?.stringValue, "aG9sYQ==")
        // Invalid UTF-8 inside an asset's text is a JSON error, as in the strict parser.
        var bad = Data("{\"assets\":[{\"data\":\"aG9s".utf8)
        bad.append(contentsOf: [0xC3, 0x28])
        bad.append(Data("YQ==\"}]}".utf8))
        XCTAssertThrowsError(try streamParse(bad)) { XCTAssertTrue($0 is ArchiveJSONError) }
        // Past the per-asset cap the text is consumed but not decoded.
        let (_, capped) = try streamParse(Data("{\"assets\":[{\"data\":\"aG9sYSBtdW5kbw==\"}]}".utf8), maxAssetText: 8)
        XCTAssertEqual(capped[0]?.tooLarge, true)
        XCTAssertEqual(capped[0]?.textLength, 16)
    }

    func test_exportToFile_matchesBytesAndRoundTrips() throws {
        let n = try makeNotebook("Con imagen")
        let png = TestImages.make(width: 300, height: 200, alpha: true)
        let a = try store.importImage(data: png)
        try store.addElements([.image(ImageData(frame: Rect(x: 10, y: 10, w: 100, h: 60), assetId: a.id))], pageId: try firstPage(n).id)
        let url = home.appendingPathComponent("out.libreta")
        try store.exportNotebook(n.id, to: url)
        XCTAssertEqual(try Data(contentsOf: url), try store.exportNotebook(n.id))
        try store.exportNotebook(n.id, to: url)  // replaces
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).filter { $0.hasSuffix(".tmp") }, [])
        let imported = try store.importNotebook(fileURL: url)
        XCTAssertEqual(imported.assetCount, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.location.temporaryURL.path), [],
                       "scratch directory removed")
        // A damaged asset file fails the export and leaves no partial file behind.
        try Data("dañado".utf8).write(to: store.assetURL(a.id))
        let damaged = home.appendingPathComponent("damaged.libreta")
        XCTAssertThrowsError(try store.exportNotebook(n.id, to: damaged)) {
            XCTAssertEqual(($0 as? LibretaError)?.message, "El recurso \(a.id.prefix(12)) está dañado en la biblioteca")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: damaged.path))
    }

    /// Carried images follow the stored-image rules (conformance `exchange_assets` pins the portable cases).
    func test_carriedImagesMustBeNormalized() throws {
        func archive(_ blob: Data) -> Data {
            let id = AssetInspector.sha256(blob)
            let json: JSONValue = .object([
                "format": .string("libreta"), "version": .int(1),
                "notebook": .object(["id": .string("nbimg222222222aa"), "title": .string("x"),
                                     "cover": .object(["design": .string("none"), "color": .string("#000000")]),
                                     "defaultPaper": PaperSpec.default.json, "createdAt": .int(0), "updatedAt": .int(0)]),
                "pages": .array([.object(["id": .string("pgimg222222222aa"), "sortKey": .string("a0"), "paper": PaperSpec.default.json,
                                          "background": .null, "bookmarked": .bool(false), "createdAt": .int(0), "updatedAt": .int(0)])]),
                "elements": .array([]),
                "assets": .array([.object(["id": .string(id), "mime": .string("image/jpeg"), "data": .string(blob.base64EncodedString())])]),
            ])
            return CanonicalJSON.data(json)
        }
        let rotated = TestImages.make(width: 60, height: 20, type: "public.jpeg", orientation: 6)
        XCTAssertThrowsError(try store.importNotebook(archive(rotated))) {
            XCTAssertEqual(($0 as? LibretaError)?.message, LibretaArchive.notNormalized.message)
        }
        // Over 50 MB (a sparse file: the size is checked before anything is read).
        let huge = home.appendingPathComponent("huge.png")
        try TestImages.make(width: 10, height: 10).write(to: huge)
        let h = try FileHandle(forWritingTo: huge)
        try h.truncate(atOffset: UInt64(ImageImport.maxInputBytes + 1))
        try h.close()
        XCTAssertThrowsError(try LibretaArchive.checkCarriedImage(file: huge, mime: "image/png")) {
            XCTAssertEqual(($0 as? LibretaError)?.message, "Una imagen del archivo .libreta es demasiado grande")
        }
        XCTAssertNoThrow(try store.importNotebook(archive(TestImages.make(width: 60, height: 20, type: "public.jpeg"))))
    }
}

struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
