import XCTest
import Foundation
@testable import LienzoCore

/// Runs the shared conformance corpus (`conformance/`, see conformance/README.md) against LienzoCore.
///
/// The same corpus is run by the Kotlin port (`android/core`, `./gradlew :core:test`), so every behavior
/// pinned here must stay identical on both platforms. Inputs are hand-written (`*.json`); expected outputs
/// live next to them (`*.expected.json`) and are regenerated from LienzoCore with
/// `LIENZO_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests` (review the diff before committing).
///
/// Outputs are normalized so they do not depend on random ids or the clock: timestamps are dropped and
/// every generated id is replaced by a stable name (`@label` from plan refs / step labels, else `@B1`,
/// `@I1`, `@C1`, `@W1` in change-log order). Seeded ids are kept verbatim.
final class ConformanceTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance", isDirectory: true)

    var recording: Bool { ProcessInfo.processInfo.environment["LIENZO_CONFORMANCE_RECORD"] == "1" }

    // MARK: - Tests

    func testPureFunctions() throws {
        let files = try fixtures(in: "pure")
        XCTAssertFalse(files.isEmpty, "no pure fixtures found in \(Self.root.path)")
        for file in files {
            let input = try load(file)
            guard let cases = input["cases"]?.arrayValue else { XCTFail("\(file.lastPathComponent): no cases"); continue }
            var outputs: [JSONValue] = []
            for (index, c) in cases.enumerated() {
                let fn = c["fn"]?.stringValue ?? ""
                let out: JSONValue
                do {
                    out = try PureFunctions.run(fn, c["in"])
                } catch let e as LienzoError {
                    out = errorJSON(e)
                } catch {
                    XCTFail("\(file.lastPathComponent) case #\(index) (\(fn)): unexpected error \(error)")
                    out = .null
                }
                outputs.append(.object(["fn": .string(fn), "out": out]))
            }
            try check(file: file, actual: .object(["results": .array(outputs)]))
        }
    }

    func testSchema() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        let actual = try ConformanceDump.schema(store)
        // Reopening must not migrate again.
        let reopened = try LienzoStore(home: home)
        XCTAssertEqual(try reopened.db.scalarInt("PRAGMA user_version"), LienzoVersion.schema)
        try check(file: Self.root.appendingPathComponent("schema.json"), actual: actual, expectedOnly: true)
    }

    func testScenarios() throws {
        let files = try fixtures(in: "scenarios")
        XCTAssertFalse(files.isEmpty, "no scenarios found")
        for file in files {
            let input = try load(file)
            let home = try tempHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let run = try ScenarioRun(home: home, root: Self.root)
            var outputs: [JSONValue] = []
            do {
                if let seed = input["seed"] { try run.seed(seed) }
                for (index, step) in (input["steps"]?.arrayValue ?? []).enumerated() {
                    let out = run.step(step)
                    outputs.append(.object(["step": .number(Double(index)), "do": step["do"] ?? .null, "out": out]))
                }
            } catch {
                XCTFail("\(file.lastPathComponent): \(error)")
                continue
            }
            try check(file: file, actual: .object(["steps": .array(outputs)]))
        }
    }

    // MARK: - Harness

    func fixtures(in dir: String) throws -> [URL] {
        let url = Self.root.appendingPathComponent(dir, isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".expected.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func load(_ url: URL) throws -> JSONValue {
        try LienzoJSON.decoder.decode(JSONValue.self, from: Data(contentsOf: url))
    }

    func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-conformance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Compares `actual` with `<file>.expected.json` (or `file` itself when `expectedOnly`), or writes it when recording.
    func check(file: URL, actual: JSONValue, expectedOnly: Bool = false) throws {
        let expectedURL = expectedOnly ? file
            : file.deletingPathExtension().appendingPathExtension("expected.json")
        if recording {
            var data = try LienzoJSON.prettyEncoder.encode(actual)
            data.append(0x0A)
            try data.write(to: expectedURL, options: .atomic)
            return
        }
        guard FileManager.default.fileExists(atPath: expectedURL.path) else {
            XCTFail("missing \(expectedURL.lastPathComponent): run LIENZO_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests")
            return
        }
        let expected = try load(expectedURL)
        var failures: [String] = []
        JSONDiff.compare(expected, actual, path: "$", into: &failures)
        for f in failures.prefix(20) { XCTFail("\(file.lastPathComponent): \(f)") }
    }
}

extension JSONValue {
    static func optString(_ v: String?) -> JSONValue { v.map { .string($0) } ?? .null }
}

/// Runs async work from the synchronous conformance runner.
final class BlockingBox<T>: @unchecked Sendable { var result: Result<T, Error>? }

func runBlocking<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let box = BlockingBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try box.result!.get()
}

func errorJSON(_ e: LienzoError) -> JSONValue {
    .object(["error": e.jsonObject["error"] ?? .null])
}

// MARK: - JSON comparison

enum JSONDiff {
    /// Numbers compare with a 1e-6 relative tolerance; everything else exactly.
    static func compare(_ e: JSONValue, _ a: JSONValue, path: String, into failures: inout [String]) {
        switch (e, a) {
        case (.number(let x), .number(let y)):
            if abs(x - y) > 1e-6 * max(1, abs(x), abs(y)) { failures.append("\(path): expected \(x), got \(y)") }
        case (.object(let x), .object(let y)):
            for k in Set(x.keys).union(y.keys).sorted() {
                guard let xv = x[k] else { failures.append("\(path).\(k): unexpected key (value \(y[k]!))"); continue }
                guard let yv = y[k] else { failures.append("\(path).\(k): missing (expected \(xv))"); continue }
                compare(xv, yv, path: "\(path).\(k)", into: &failures)
            }
        case (.array(let x), .array(let y)):
            if x.count != y.count { failures.append("\(path): expected \(x.count) elements, got \(y.count): \(a)") }
            for (i, (xv, yv)) in zip(x, y).enumerated() { compare(xv, yv, path: "\(path)[\(i)]", into: &failures) }
        default:
            if e != a { failures.append("\(path): expected \(e), got \(a)") }
        }
    }
}

// MARK: - Pure functions

enum PureFunctions {
    static func run(_ fn: String, _ input: JSONValue?) throws -> JSONValue {
        let v = input ?? .null
        func str() -> String? { v.isNull ? nil : v.stringValue }
        func s() -> String { v.stringValue ?? "" }
        switch fn {
        case "id.alphabet": return .string(String(IDGenerator.alphabet))
        case "id.length": return .number(Double(IDGenerator.length))
        case "id.generated":
            let n = Int(v.doubleValue ?? 100)
            let ids = (0..<n).map { _ in IDGenerator.make() }
            return .object(["allValid": .bool(ids.allSatisfy(IDGenerator.isID)), "distinct": .bool(Set(ids).count == n)])
        case "id.isID": return .bool(IDGenerator.isID(s()))
        case "id.isPrefix": return .bool(IDGenerator.isPrefix(s()))
        case "actor.normalize": return .string(Actor.normalize(str()))
        case "actor.isAgent": return .bool(Actor.isAgent(s()))
        case "actor.displayName": return .string(Actor.displayName(s()))
        case "version.schema": return .number(Double(LienzoVersion.schema))
        case "kind.all": return .array(ItemKind.allCases.map { .string($0.rawValue) })
        case "kind.defaultWidth": return .number(try kind(s()).defaultWidth)
        case "color.all": return .array(ItemColor.allCases.map { .string($0.rawValue) })
        case "color.parse":
            guard let parsed = ItemColor.parse(str()) else { return .object(["invalid": .bool(true)]) }
            return .object(["color": parsed.map { .string($0.rawValue) } ?? .null])
        case "permission.strictness":
            guard let p = BoardPermission(rawValue: s()) else { throw LienzoError(.invalid, "bad permission") }
            return .number(Double(p.strictness))
        case "error.exitCode":
            guard let c = LienzoErrorCode(rawValue: s()) else { throw LienzoError(.invalid, "bad code") }
            return .number(Double(c.exitCode))
        case "error.json":
            let candidates = try v["candidates"].map { try $0.decode([Candidate].self) }
            let e = LienzoError(LienzoErrorCode(rawValue: v["code"]?.stringValue ?? "") ?? .invalid, v["message"]?.stringValue ?? "",
                                hint: v["hint"]?.stringValue, candidates: candidates)
            return e.jsonObject
        case "url.normalize": return URLTools.normalize(s()).map(JSONValue.string) ?? .null
        case "url.looksLikeURL": return .bool(URLTools.looksLikeURL(s()))
        case "youtube.videoId": return YouTube.videoId(from: s()).map(JSONValue.string) ?? .null
        case "youtube.isValidId": return .bool(YouTube.isValidId(s()))
        case "youtube.urls":
            return .object(["watch": .string(YouTube.watchURL(s())), "embed": .string(YouTube.embedURL(s())),
                            "thumbnail": .string(YouTube.thumbnailURL(s()))])
        case "deeplink.parse":
            guard let p = DeepLink.parse(s()) else { return .null }
            return .object(["boardId": .string(p.boardId), "itemId": p.itemId.map(JSONValue.string) ?? .null])
        case "deeplink.format":
            let b = v["boardId"]?.stringValue ?? ""
            if let i = v["itemId"]?.stringValue { return .string(DeepLink.item(boardId: b, itemId: i)) }
            return .string(DeepLink.board(b))
        case "markdown.wikiLinks":
            let text = s()
            return .array(MarkdownText.wikiLinks(in: text).map { w in
                .object(["board": .string(w.board), "card": w.card.map(JSONValue.string) ?? .null,
                         "alias": w.alias.map(JSONValue.string) ?? .null,
                         "range": .array([.number(Double(w.range.lowerBound.utf16Offset(in: text))),
                                          .number(Double(w.range.upperBound.utf16Offset(in: text)))])])
            })
        case "markdown.deepLinks":
            return .array(MarkdownText.deepLinks(in: s()).map {
                .object(["boardId": .string($0.boardId), "itemId": $0.itemId.map(JSONValue.string) ?? .null])
            })
        case "markdown.firstLineTitle":
            let text = v["text"]?.stringValue ?? ""
            let r = v["maxLength"]?.doubleValue.map { MarkdownText.firstLineTitle(text, maxLength: Int($0)) }
                ?? MarkdownText.firstLineTitle(text)
            return r.map(JSONValue.string) ?? .null
        case "markdown.strip": return .string(MarkdownText.strip(s()))
        case "markdown.snippet":
            let text = v["text"]?.stringValue ?? ""
            if let m = v["maxLength"]?.doubleValue { return .string(MarkdownText.snippet(text, maxLength: Int(m))) }
            return .string(MarkdownText.snippet(text))
        case "item.intrinsicTitle": return try item(v).intrinsicTitle.map(JSONValue.string) ?? .null
        case "board.validateTitle": return .string(try Writer.validateTitle(s()))
        case "board.sanitizeTitle": return .string(Writer.sanitizeTitle(s()))
        case "search.ftsQuery": return LienzoStore.ftsQuery(s()).map(JSONValue.string) ?? .null
        case "archive.remapDeepLinks":
            let map = (v["map"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
            return .string(Writer.remapDeepLinks(in: v["text"]?.stringValue ?? "", map: map))
        case "geometry.estimatedHeight": return .number(try item(v).estimatedHeight)
        case "geometry.columnHeight":
            return .number(Geometry.columnHeight(try item(v["column"] ?? .null), children: try items(v["children"])))
        case "geometry.columnChildPositions":
            let positions = Geometry.columnChildPositions(column: try item(v["column"] ?? .null), children: try items(v["children"]))
            return .array(positions.map { .object(["id": .string($0.id), "x": .number($0.x), "y": .number($0.y)]) })
        case "geometry.frames":
            return .object(Geometry.frames(of: try items(v)).mapValues(rectJSON))
        case "geometry.findSlot":
            let occupied = try (v["occupied"]?.arrayValue ?? []).map(rect)
            let near = try v["near"].map(rect)
            let dir = PlacementDirection(rawValue: v["direction"]?.stringValue ?? "right") ?? .right
            let p = Geometry.findSlot(w: v["w"]?.doubleValue ?? 0, h: v["h"]?.doubleValue ?? 0, occupied: occupied, near: near, direction: dir)
            return .array([.number(p.x), .number(p.y)])
        case "geometry.validateCoordinate":
            try Geometry.validateCoordinate(v.doubleValue ?? .nan, "x")
            return .object(["ok": .bool(true)])
        case "geometry.validateSize":
            try Geometry.validateSize(v.doubleValue ?? .nan, "width")
            return .object(["ok": .bool(true)])
        case "element.catalog":
            return .object(["groups": .array(ElementPreset.groups.map { .array([.string($0.id), .string($0.title)]) }),
                            "elements": .array(ElementPreset.all.map { e in
                                .array([.string(e.id), .string(e.title), .string(e.group), e.look.map { .string($0.rawValue) } ?? .null,
                                        e.icon.map(JSONValue.string) ?? .null, .number(e.width)])
                            })])
        case "element.icon": 
            guard let path = ElementIcon.path(s()) else { return .null }
            return .object(["path": pathJSON(path), "tint": ElementIcon.tint(s()).map(pathJSON) ?? .null])
        case "element.search": return .array(ElementPreset.search(s()).map { .string($0.id) })
        case "element.paths":
            guard let look = ElementLook(rawValue: v["look"]?.stringValue ?? "") else { throw LienzoError(.invalid, "bad look") }
            let p = look.paths(width: v["w"]?.doubleValue ?? 0, height: v["h"]?.doubleValue ?? 0, scale: v["scale"]?.doubleValue ?? 1)
            return .object(["outline": pathJSON(p.outline), "detail": p.detail.map(pathJSON) ?? .null,
                            "minHeight": .number(look.minHeight(width: v["w"]?.doubleValue ?? 0)), "isShape": .bool(look.isShape),
                            "textArea": .array([.number(look.textArea.w), .number(look.textArea.h)])])
        case "text.constants":
            return .object(["defaultFontSize": .number(TextScale.defaultFontSize), "minFontSize": .number(TextScale.minFontSize),
                            "maxFontSize": .number(TextScale.maxFontSize), "minWidth": .number(TextScale.minWidth),
                            "maxWidth": .number(TextScale.maxWidth)])
        case "text.validated":
            return try TextScale.validated(v.doubleValue ?? .nan).map(JSONValue.number) ?? .null
        case "text.sanitized":
            return TextScale.sanitized(v["fontSize"]?.doubleValue, look: v["look"]?.stringValue).map(JSONValue.number) ?? .null
        case "text.width":
            return .number(TextScale.width(v["w"]?.doubleValue ?? 0, fontSize: v["fontSize"]?.doubleValue))
        case "text.scaled":
            let r = TextScale.scaled(width: v["w"]?.doubleValue ?? 0, height: v["h"]?.doubleValue ?? 0, fontSize: v["fontSize"]?.doubleValue,
                                     toWidth: v["toW"]?.doubleValue ?? 0, toHeight: v["toH"]?.doubleValue ?? 0)
            return .object(["w": .number(r.width), "fontSize": r.fontSize.map(JSONValue.number) ?? .null, "factor": .number(r.factor)])
        case "connection.route":
            return try connectionRoute(v).map(routeJSON) ?? .null
        case "connection.preset":
            guard let preset = ConnectionPreset(rawValue: v["preset"]?.stringValue ?? "") else { throw LienzoError(.invalid, "bad preset") }
            return bendJSON(preset.shape, ConnectionRoute.presetPoints(preset, from: try rect(v["from"] ?? .null), to: try rect(v["to"] ?? .null)))
        case "connection.drag":
            let kind: ConnectionRoute.Handle.Kind = v["handle"]?["kind"]?.stringValue == "vertex" ? .vertex : .stretch
            let at = try point(v["at"] ?? .null)
            let bend = try XCTUnwrap(try connectionRoute(v)).dragging(kind, Int(v["handle"]?["index"]?.doubleValue ?? 0), toX: at.x, y: at.y,
                                                                      snap: v["snap"]?.doubleValue ?? 0)
            return bendJSON(bend.shape, bend.points)
        case "connection.removeVertex":
            let bend = try XCTUnwrap(try connectionRoute(v)).removingVertex(Int(v["index"]?.doubleValue ?? 0))
            return bendJSON(bend.shape, bend.points)
        case "rect.ops":
            let rs = try (v.arrayValue ?? []).map(rect)
            return .object(["intersects": .bool(rs[0].intersects(rs[1])), "union": rectJSON(rs[0].union(rs[1])),
                            "inset": rectJSON(rs[0].inset(by: 5)), "boundingBox": Rect.boundingBox(rs).map(rectJSON) ?? .null,
                            "maxX": .number(rs[1].maxX), "maxY": .number(rs[1].maxY)])
        case "layout.grid":
            let ns = try nodes(v["nodes"])
            if let w = v["rowWidth"]?.doubleValue { return positionsJSON(LayoutEngine.grid(ns, rowWidth: w)) }
            return positionsJSON(LayoutEngine.grid(ns))
        case "layout.tree":
            let edges = (v["edges"]?.arrayValue ?? []).compactMap { e -> (String, String)? in
                guard let a = e.arrayValue, a.count == 2, let f = a[0].stringValue, let t = a[1].stringValue else { return nil }
                return (f, t)
            }
            return positionsJSON(LayoutEngine.tree(try nodes(v["nodes"]), edges: edges))
        case "layout.cluster": return positionsJSON(LayoutEngine.cluster(try nodes(v["nodes"])))
        case "outline.title": return MarkdownOutline.title(of: s()).map(JSONValue.string) ?? .null
        case "outline.parse": return .array(MarkdownOutline.parse(s()).map(outlineJSON))
        case "outline.sections": return .array(MarkdownOutline.sections(s()).map(JSONValue.string))
        case "asset.mimeType":
            let (data, name) = try assetInput(v)
            return .string(AssetInspector.mimeType(of: data, fileName: name))
        case "asset.imageSize":
            guard let size = AssetInspector.imageSize(of: try assetInput(v).data) else { return .null }
            return .object(["width": .number(Double(size.width)), "height": .number(Double(size.height))])
        case "metadata.parse":
            let m = LinkMetadata.parse(html: v["html"]?.stringValue ?? "", baseURL: v["baseURL"]?.stringValue.flatMap(URL.init(string:)))
            return .object(["url": .string(m.url), "title": m.title.map(JSONValue.string) ?? .null,
                            "summary": m.summary.map(JSONValue.string) ?? .null, "imageURL": m.imageURL.map(JSONValue.string) ?? .null,
                            "siteName": m.siteName.map(JSONValue.string) ?? .null])
        case "metadata.decodeEntities": return .string(LinkMetadata.decodeEntities(s()))
        case "html.metadata":
            let m = HTMLMetadata.parse(html: v["html"]?.stringValue ?? "", baseURL: v["baseURL"]?.stringValue)
            return .object(["title": .optString(m.title), "summary": .optString(m.summary), "siteName": .optString(m.siteName),
                            "imageURL": .optString(m.imageURL), "imageURLs": .array(m.imageURLs.map(JSONValue.string)),
                            "iconURLs": .array(m.iconURLs.map(JSONValue.string)),
                            "refreshURL": .optString(m.refreshURL), "declaredCharset": .optString(m.declaredCharset),
                            "citationTitle": .optString(m.citationTitle),
                            "citationAuthors": .array(m.citationAuthors.map(JSONValue.string)), "hasOpenGraph": .bool(m.hasOpenGraph)])
        case "html.collapse": return .string(HTMLText.collapse(s()))
        case "html.clean":
            return .optString(HTMLText.clean(v["text"]?.stringValue, max: Int(v["max"]?.doubleValue ?? 300)))
        case "html.charsetParameter": return .optString(HTMLCharset.charsetParameter(s()))
        case "html.canonicalCharset": return .optString(HTMLCharset.canonical(s()))
        case "html.detectCharset":
            let (data, _) = try assetInput(v)
            return .string(HTMLCharset.detect(data, headerCharset: v["headerCharset"]?.stringValue))
        case "html.decode":
            let (data, _) = try assetInput(v)
            let charset = v["charset"]?.stringValue ?? HTMLCharset.detect(data, headerCharset: v["headerCharset"]?.stringValue)
            return .string(HTMLCharset.decode(data, charset: charset))
        case "url.resolve": return .optString(URLTools.resolve(v["ref"]?.stringValue ?? "", against: v["base"]?.stringValue))
        case "url.origin": return .optString(URLTools.origin(of: s()))
        case "url.host": return .optString(URLTools.host(of: s()))
        case "url.readableTitle": return .string(URLTools.readableTitle(s()))
        case "url.fileTitle": return .optString(URLTools.fileTitle(s()))
        case "url.isPrivateHost": return .bool(NetworkAddress.isPrivateHost(s()))
        case "url.isPrivateURL": return .bool(NetworkAddress.isPrivateURL(s()))
        case "pdf.usableTitle": return .optString(PreviewImaging.usablePDFTitle(v.stringValue))
        case "pdf.usableTitleForURL": return .optString(PreviewImaging.usablePDFTitle(v["title"]?.stringValue, url: v["url"]?.stringValue))
        case "pdf.worstCase":
            return PDFBudget.worstCase(length: v["length"]?.doubleValue.map { Int($0) },
                                       filters: (v["filters"]?.arrayValue ?? []).compactMap(\.stringValue))
                .map { .number(Double($0)) } ?? .null
        case "pdf.text":
            guard let info = PreviewImaging.pdf(try assetInput(v).data) else { return .null }
            return .object(["title": .optString(info.title), "firstLine": .optString(info.firstLine),
                            "rendered": .bool(info.image != nil), "renderable": .bool(info.renderable),
                            "width": .number(Double(info.width)), "height": .number(Double(info.height))])
        case "youtube.previewURLs":
            return .object(["oEmbed": .string(YouTube.oEmbedURL(s())), "maxres": .string(YouTube.maxResThumbnailURL(s())),
                            "hq": .string(YouTube.thumbnailURL(s()))])
        case "arxiv.paperId": return .optString(ArXiv.paperId(from: s()))
        case "arxiv.isPDF": return .bool(ArXiv.isPDF(s()))
        case "arxiv.authorsSummary":
            return .optString(ArXiv.authorsSummary((v.arrayValue ?? []).compactMap(\.stringValue)))
        case "preview.fittedSize":
            guard let size = PreviewImaging.fittedSize(width: Int(v["width"]?.doubleValue ?? 0), height: Int(v["height"]?.doubleValue ?? 0))
            else { return .null }
            return .object(["width": .number(Double(size.width)), "height": .number(Double(size.height))])
        case "preview.constants":
            return .object([
                "userAgent.browser": .string(LinkPreviewer.browserUserAgent),
                "userAgent.default": .string(LinkPreviewer.userAgent.replacingOccurrences(of: LienzoVersion.current, with: "<version>")),
                "accept.html": .string(LinkPreviewer.acceptHTML), "accept.image": .string(LinkPreviewer.acceptImage),
                "accept.json": .string(LinkPreviewer.acceptJSON), "acceptLanguage": .string(LinkPreviewer.acceptLanguage),
                "maxPageBytes": .number(Double(LinkPreviewer.maxPageBytes)), "maxImageBytes": .number(Double(LinkPreviewer.maxImageBytes)),
                "maxJSONBytes": .number(Double(LinkPreviewer.maxJSONBytes)), "maxHTMLParseBytes": .number(Double(LinkPreviewer().maxBytes)),
                "maxRedirects": .number(Double(LinkPreviewer.maxRedirects)), "maxRefreshes": .number(Double(LinkPreviewer.maxRefreshes)),
                "maxIconAttempts": .number(Double(LinkPreviewer.maxIconAttempts)), "timeout": .number(LinkPreviewer().timeout),
                "maxImageAttempts": .number(Double(LinkPreviewer.maxImageAttempts)), "totalTimeout": .number(LinkPreviewer().totalTimeout),
                "maxPixelSize": .number(Double(PreviewImaging.maxPixelSize)), "jpegQuality": .number(PreviewImaging.jpegQuality),
                "maxTitle": .number(Double(HTMLMetadata.maxTitle)), "maxSummary": .number(Double(HTMLMetadata.maxSummary)),
                "botWallMarkers": .array(LinkPreviewer.botWallMarkers.map(JSONValue.string)),
                "pdf.maxToUnicodeBytes": .number(Double(PDFBudget.maxToUnicodeBytes)),
                "pdf.maxCMapTextBytes": .number(Double(PDFBudget.maxCMapTextBytes)),
                "pdf.maxCMapTotalBytes": .number(Double(PDFBudget.maxCMapTotalBytes)),
                "pdf.maxContentBytes": .number(Double(PDFBudget.maxContentBytes)),
                "pdf.maxFontBytes": .number(Double(PDFBudget.maxFontBytes)),
                "pdf.maxImagePixels": .number(Double(PDFBudget.maxImagePixels)),
                "pdf.maxResourceDepth": .number(Double(PDFBudget.maxResourceDepth)),
                "pdf.maxResourceVisits": .number(Double(PDFBudget.maxResourceVisits)),
                "pdf.maxCMapEntries": .number(Double(PDFBudget.maxCMapEntries)),
                "pdf.maxCMapTotalEntries": .number(Double(PDFBudget.maxCMapTotalEntries)),
                "pdf.maxRenderOperators": .number(Double(PDFBudget.maxRenderOperators)),
                "pdf.renderOperators": .array(PDFBudget.renderOperators.sorted().map(JSONValue.string)),
                "maxSourcePixels": .number(Double(PreviewImaging.maxSourcePixels)),
                "asset.maxImagePixels": .number(Double(AssetInspector.maxImagePixels)),
                "minPDFTime": .number(LinkPreviewer.minPDFTime),
                "youtube.derivedTitle": .string(YouTube.derivedTitle("<id>")),
            ])
        default:
            throw LienzoError(.invalid, "unknown conformance function '\(fn)'")
        }
    }

    /// Bytes of an asset input: `{"file": "assets/x.png"}` (under the corpus), `{"base64": …}` or
    /// `{"text": …}`, with an optional `name`.
    static func assetInput(_ v: JSONValue) throws -> (data: Data, name: String?) {
        let name = v["name"]?.stringValue
        if let file = v["file"]?.stringValue {
            let url = ConformanceTests.root.appendingPathComponent(file)
            return (try Data(contentsOf: url), name ?? url.lastPathComponent)
        }
        if let b64 = v["base64"]?.stringValue {
            guard let data = Data(base64Encoded: b64) else { throw LienzoError(.invalid, "bad base64") }
            return (data, name)
        }
        return (Data((v["text"]?.stringValue ?? "").utf8), name)
    }

    static func kind(_ raw: String) throws -> ItemKind {
        guard let k = ItemKind(rawValue: raw) else { throw LienzoError(.invalid, "bad kind \(raw)") }
        return k
    }

    /// Item from a partial JSON object (missing fields take the model defaults).
    static func item(_ v: JSONValue) throws -> Item {
        let k = try kind(v["kind"]?.stringValue ?? "note")
        let content = try (v["content"] ?? .object([:])).decode(ItemContent.self)
        return Item(id: v["id"]?.stringValue ?? "item222222", boardId: v["boardId"]?.stringValue ?? "board22222", kind: k,
                    x: v["x"]?.doubleValue ?? 0, y: v["y"]?.doubleValue ?? 0, w: v["w"]?.doubleValue, h: v["h"]?.doubleValue,
                    z: Int(v["z"]?.doubleValue ?? 0), color: v["color"]?.stringValue.flatMap(ItemColor.init(rawValue:)),
                    parentItemId: v["parentItemId"]?.stringValue, sortIndex: v["sortIndex"]?.doubleValue ?? 0, content: content)
    }

    static func items(_ v: JSONValue?) throws -> [Item] { try (v?.arrayValue ?? []).map(item) }

    static func rect(_ v: JSONValue) throws -> Rect {
        Rect(x: v["x"]?.doubleValue ?? 0, y: v["y"]?.doubleValue ?? 0, w: v["w"]?.doubleValue ?? 0, h: v["h"]?.doubleValue ?? 0)
    }

    static func point(_ v: JSONValue) throws -> ConnectionPoint {
        ConnectionPoint(x: v["x"]?.doubleValue ?? 0, y: v["y"]?.doubleValue ?? 0)
    }

    static func connectionRoute(_ v: JSONValue) throws -> ConnectionRoute? {
        guard let shape = ConnectionShape(rawValue: v["shape"]?.stringValue ?? "") else { throw LienzoError(.invalid, "bad shape") }
        return ConnectionRoute.between(try rect(v["from"] ?? .null), try rect(v["to"] ?? .null), shape: shape,
                                       points: try v["points"]?.arrayValue?.map(point), gap: v["gap"]?.doubleValue ?? ConnectionRoute.gap,
                                       scale: v["scale"]?.doubleValue ?? 1,
                                       fromLook: v["fromLook"]?.stringValue.flatMap(ElementLook.init(rawValue:)),
                                       toLook: v["toLook"]?.stringValue.flatMap(ElementLook.init(rawValue:)))
    }

    static func pathJSON(_ p: ElementPath) -> JSONValue {
        .array(p.commands.map { .array([.string(String($0.op))] + $0.values.map(JSONValue.number)) })
    }

    /// The route's bends, ends and measures, plus samples of the line (every 8th point) and its handles.
    static func routeJSON(_ r: ConnectionRoute) -> JSONValue {
        let samples = r.line.enumerated().filter { $0.offset % 8 == 0 }.map { pointJSON($0.element) }
        let handles = r.handles(minLength: 40, avoidsLabel: true).map { h -> JSONValue in
            .object(["kind": .string(h.kind == .vertex ? "vertex" : "stretch"), "index": .number(Double(h.index)), "position": pointJSON(h.position)])
        }
        return .object([
            "vertices": .array(r.vertices.map(pointJSON)), "start": pointJSON(r.start), "end": pointJSON(r.end),
            "midpoint": pointJSON(r.midpoint), "length": .number(r.length), "bounds": rectJSON(r.bounds),
            "count": .number(Double(r.line.count)), "samples": .array(samples), "trimmedEnd": pointJSON(r.trimmed(by: 8).last ?? r.end),
            "distanceToOrigin": .number(r.distance(toX: 0, y: 0)), "handles": .array(handles),
        ])
    }

    static func pointJSON(_ p: ConnectionPoint) -> JSONValue { .object(["x": .number(p.x), "y": .number(p.y)]) }

    static func bendJSON(_ shape: ConnectionShape, _ points: [ConnectionPoint]?) -> JSONValue {
        var o: [String: JSONValue] = ["shape": .string(shape.rawValue)]
        if let points { o["points"] = .array(points.map(pointJSON)) }
        return .object(o)
    }

    static func rectJSON(_ r: Rect) -> JSONValue {
        .object(["x": .number(r.x), "y": .number(r.y), "w": .number(r.w), "h": .number(r.h)])
    }

    static func nodes(_ v: JSONValue?) throws -> [LayoutEngine.Node] {
        (v?.arrayValue ?? []).map {
            LayoutEngine.Node(id: $0["id"]?.stringValue ?? "", w: $0["w"]?.doubleValue ?? 0, h: $0["h"]?.doubleValue ?? 0,
                              color: $0["color"]?.stringValue.flatMap(ItemColor.init(rawValue:)))
        }
    }

    static func positionsJSON(_ p: [String: (x: Double, y: Double)]) -> JSONValue {
        .object(p.mapValues { .array([.number($0.x), .number($0.y)]) })
    }

    static func outlineJSON(_ n: OutlineNode) -> JSONValue {
        .object(["text": .string(n.text), "body": .array(n.body.map(JSONValue.string)), "isHeading": .bool(n.isHeading),
                 "noteText": .string(n.noteText), "children": .array(n.children.map(outlineJSON))])
    }
}

// MARK: - Library dumps

enum ConformanceDump {
    static let timestampKeys: Set<String> = ["createdAt", "updatedAt", "at", "exportedAt"]

    /// Schema objects, columns and migrations of a fresh library.
    static func schema(_ store: LienzoStore) throws -> JSONValue {
        let db = store.db
        let objects = try db.query("SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY name").map { r -> JSONValue in
            .object(["type": .string(r.string("type") ?? ""), "name": .string(r.string("name") ?? ""),
                     "table": .string(r.string("tbl_name") ?? ""), "sql": r.string("sql").map(JSONValue.string) ?? .null])
        }
        var columns: [String: JSONValue] = [:]
        for table in ["boards", "items", "connections", "assets", "batches", "changes", "links", "folders"] {
            columns[table] = .array(try db.query("PRAGMA table_info(\(table))").map { r in
                .object(["name": .string(r.string("name") ?? ""), "type": .string(r.string("type") ?? ""),
                         "notnull": .number(Double(r.int("notnull") ?? 0)), "default": r.string("dflt_value").map(JSONValue.string) ?? .null,
                         "pk": .number(Double(r.int("pk") ?? 0))])
            })
        }
        return .object([
            "userVersion": .number(Double(try db.scalarInt("PRAGMA user_version"))),
            "schemaVersion": .number(Double(LienzoVersion.schema)),
            "journalMode": .string(try db.query("PRAGMA journal_mode").first?.string("journal_mode") ?? ""),
            "migrations": .array(Schema.migrations.map(JSONValue.string)),
            "objects": .array(objects),
            "columns": .object(columns),
        ])
    }

    /// Every table of the library (ids raw; the scenario normalizes them).
    static func library(_ store: LienzoStore) throws -> JSONValue {
        let db = store.db
        func strip(_ v: JSONValue) -> JSONValue {
            switch v {
            case .object(let o): return .object(o.filter { !timestampKeys.contains($0.key) }.mapValues(strip))
            case .array(let a): return .array(a.map(strip))
            default: return v
            }
        }
        let boards = try db.query("SELECT \(boardColumns) FROM boards ORDER BY rowid").map { try strip(JSONValue.from(Board(row: $0))) }
        let items = try db.query("SELECT \(itemColumns) FROM items ORDER BY rowid").map { try strip(JSONValue.from(Item(row: $0))) }
        let conns = try db.query("SELECT \(connectionColumns) FROM connections ORDER BY rowid").map { try strip(JSONValue.from(Connection(row: $0))) }
        let assets = try db.query("SELECT * FROM assets ORDER BY id").map { try strip(JSONValue.from(Asset(row: $0))) }
        let batches = try db.query("SELECT * FROM batches ORDER BY rowid").map { try strip(JSONValue.from(Batch(row: $0))) }
        let changes = try db.query("SELECT * FROM changes ORDER BY seq").map { try strip(JSONValue.from(Change(row: $0))) }
        let links = try db.query("SELECT * FROM links").map { try JSONValue.from(Link(row: $0)) }
        let itemsFts = try db.query("SELECT item_id, board_id, kind, title, body FROM items_fts").map { r -> JSONValue in
            .object(["itemId": .string(r.string("item_id") ?? ""), "boardId": .string(r.string("board_id") ?? ""),
                     "kind": .string(r.string("kind") ?? ""), "title": .string(r.string("title") ?? ""), "body": .string(r.string("body") ?? "")])
        }
        let boardsFts = try db.query("SELECT board_id, title FROM boards_fts").map { r -> JSONValue in
            .object(["boardId": .string(r.string("board_id") ?? ""), "title": .string(r.string("title") ?? "")])
        }
        var dump: [String: JSONValue] = ["boards": .array(boards), "items": .array(items), "connections": .array(conns), "assets": .array(assets),
                        "batches": .array(batches), "changes": .array(changes), "links": .array(links),
                        "itemsFts": .array(itemsFts), "boardsFts": .array(boardsFts)]
        // Only libraries that ever had a folder list them, so older goldens stay as they were.
        let folders = try db.query("SELECT \(folderColumns) FROM folders ORDER BY rowid").map { try strip(JSONValue.from(Folder(row: $0))) }
        if !folders.isEmpty { dump["folders"] = .array(folders) }
        return .object(dump)
    }
}

// MARK: - Scenarios

/// One scenario: a fresh library, optional seed with fixed ids, then steps (see conformance/README.md).
final class ScenarioRun {
    let store: LienzoStore
    let root: URL
    /// id -> stable name (`@label`, `@B1`, … or the id itself for seeded entities).
    var names: [String: String] = [:]
    /// label -> id (labels are written `@label` in step inputs).
    var labels: [String: String] = [:]
    var counters: [String: Int] = [:]
    var archives: [String: LienzoArchive] = [:]
    var lastSeq = 0
    var lastBatchRow = 0
    /// sha256 of re-encoded preview images (downscaled, rendered PDF pages) -> `@R1`, `@R2`…: their bytes differ
    /// between platforms, so outputs name them instead (see conformance/README.md "Link previews").
    var reencoded: [String: String] = [:]

    init(home: URL, root: URL) throws {
        store = try LienzoStore(home: home)
        store.postsNotifications = false
        self.root = root
    }

    // MARK: Seed

    func seed(_ seed: JSONValue) throws {
        let actor = seed["actor"]?.stringValue ?? Actor.user
        var seeded: [String] = []
        try store.write(actor: actor, intent: "seed") { w in
            for b in seed["boards"]?.arrayValue ?? [] {
                let board = Board(id: try fixedId(b), title: b["title"]?.stringValue ?? "",
                                  parentId: b["parentId"]?.stringValue,
                                  permission: BoardPermission(rawValue: b["permission"]?.stringValue ?? "free") ?? .free)
                try w.commit(board: board, before: nil)
                seeded.append(board.id)
            }
            for i in seed["items"]?.arrayValue ?? [] {
                _ = try fixedId(i)
                guard i["boardId"]?.stringValue != nil else { throw LienzoError(.invalid, "seed item needs boardId") }
                try w.commit(item: try PureFunctions.item(i), before: nil)
                seeded.append(i["id"]!.stringValue!)
            }
            for c in seed["connections"]?.arrayValue ?? [] {
                let conn = Connection(id: try fixedId(c), boardId: c["boardId"]?.stringValue ?? "", fromId: c["fromId"]?.stringValue ?? "",
                                      toId: c["toId"]?.stringValue ?? "", label: c["label"]?.stringValue,
                                      color: c["color"]?.stringValue.flatMap(ItemColor.init(rawValue:)),
                                      style: c["style"]?.stringValue.flatMap(ConnectionStyle.init(rawValue:)))
                try w.commit(connection: conn, before: nil)
                seeded.append(conn.id)
            }
        }
        for id in seeded { names[id] = id; labels[id] = id }
        try assignNames(stepLabels: [:], batchLabel: "seed")
    }

    func fixedId(_ v: JSONValue) throws -> String {
        guard let id = v["id"]?.stringValue, IDGenerator.isID(id) else {
            throw LienzoError(.invalid, "seed ids must be 10 chars of the id alphabet: \(v["id"] ?? .null)")
        }
        return id
    }

    // MARK: Steps

    func step(_ raw: JSONValue) -> JSONValue {
        let s = substitute(raw)
        var stepLabels: [String: String] = [:]
        let result: JSONValue
        do {
            result = try execute(s, labels: &stepLabels)
        } catch let e as LienzoError {
            result = errorJSON(e)
        } catch {
            result = .object(["error": .object(["code": .string("unexpected"), "message": .string("\(error)")])])
        }
        do { try assignNames(stepLabels: stepLabels, batchLabel: s["nameBatch"]?.stringValue) } catch {}
        let normalized = normalize(result)
        return s["do"]?.stringValue == "snapshot" ? Self.sortIndexes(normalized) : normalized
    }

    /// Index tables have no meaningful order: sort them by their (normalized) keys.
    static func sortIndexes(_ v: JSONValue) -> JSONValue {
        guard case .object(var o) = v else { return v }
        func key(_ e: JSONValue, _ fields: [String]) -> String {
            fields.map { e[$0]?.stringValue ?? "" }.joined(separator: "\u{1}")
        }
        func sorted(_ name: String, _ fields: [String]) {
            guard let a = o[name]?.arrayValue else { return }
            o[name] = .array(a.sorted { key($0, fields) < key($1, fields) })
        }
        sorted("links", ["sourceBoardId", "sourceItemId", "targetBoardId", "targetItemId", "kind"])
        sorted("itemsFts", ["itemId"])
        sorted("boardsFts", ["boardId"])
        return .object(o)
    }

    func actor(_ s: JSONValue) -> String { s["actor"]?.stringValue ?? Actor.user }

    /// A trash entry without its random id and timestamps.
    static func trashJSON(_ e: TrashEntry) -> JSONValue {
        .object(["entity": .string(e.entity.rawValue), "entityId": .string(e.entityId), "boardId": .string(e.boardId),
                 "parentId": .optString(e.parentId), "cardId": .optString(e.cardId), "title": .string(e.title),
                 "batchId": .string(e.batchId), "actor": .string(e.actor), "restored": .bool(e.restoredAt != nil)])
    }

    func str(_ s: JSONValue, _ key: String) -> String? {
        guard let v = s[key], !v.isNull else { return nil }
        return v.stringValue
    }

    func req(_ s: JSONValue, _ key: String) throws -> String {
        guard let v = str(s, key) else { throw LienzoError(.invalid, "step needs '\(key)'") }
        return v
    }

    func ids(_ s: JSONValue, _ key: String = "ids") throws -> [String] {
        try (s[key]?.arrayValue ?? []).map { v in
            guard let ref = v.stringValue else { throw LienzoError(.invalid, "bad id") }
            return try resolveId(ref)
        }
    }

    /// Item/connection id from a reference (`@label` already substituted, ids, `<board>#<card>`).
    func resolveId(_ ref: String) throws -> String {
        guard let id = try store.resolve(ref).id else { throw LienzoError(.invalid, "'/' is not an entity") }
        return id
    }

    func batchId(_ s: JSONValue) throws -> String {
        try store.resolveBatch(try req(s, "batch")).id
    }

    func execute(_ s: JSONValue, labels stepLabels: inout [String: String]) throws -> JSONValue {
        let op = s["do"]?.stringValue ?? ""
        let actor = self.actor(s)
        let intent = str(s, "intent")
        func write<T: Encodable>(_ body: (Writer) throws -> T) throws -> JSONValue {
            try JSONValue.from(try store.write(actor: actor, intent: intent, body).value)
        }
        switch op {
        // Writes
        case "apply":
            let plan = try Plan.parse(s["plan"] ?? .null)
            let r = try store.apply(plan, board: str(s, "board"), actor: actor, intent: intent)
            for (k, v) in r.refs { stepLabels[k.replacingOccurrences(of: ".", with: "_")] = v }
            return try JSONValue.from(r)
        case "createBoard":
            let parent = try store.resolveParent(str(s, "parent"))
            let folder = try str(s, "folder").map { try store.resolveFolder($0) }
            let permission = BoardPermission(rawValue: str(s, "permission") ?? "free") ?? .free
            let r = try store.write(actor: actor, intent: intent) {
                try $0.createBoard(title: try req(s, "title"), parentId: parent?.id, folderId: folder?.id, permission: permission)
            }.value
            if let label = str(s, "as") {
                stepLabels[label] = r.board.id
                if let card = r.card { stepLabels[label + "_card"] = card.id }
            }
            return try JSONValue.from(r)
        case "renameBoard":
            let b = try store.resolveBoard(try req(s, "board"))
            return try write { try $0.renameBoard(b.id, title: try req(s, "title")) }
        case "setPermission":
            let b = try store.resolveBoard(try req(s, "board"))
            guard let p = BoardPermission(rawValue: try req(s, "permission")) else { throw LienzoError(.invalid, "bad permission") }
            return try write { try $0.setPermission(b.id, p) }
        case "deleteBoard":
            let b = try store.resolveBoard(try req(s, "board"))
            return try write { try $0.deleteBoard(b.id) }
        case "moveBoard":
            let b = try store.resolveBoard(try req(s, "board"))
            // `folder` (a folder reference) or `root: true` use `moveBoard(_:to:)`; otherwise `parent` as before.
            if let f = str(s, "folder") {
                let folder = try store.resolveFolder(f)
                return try write { try $0.moveBoard(b.id, to: .folder(folder.id)) }
            }
            if s["root"]?.boolValue == true { return try write { try $0.moveBoard(b.id, to: .root) } }
            let parent = try store.resolveParent(str(s, "parent"))
            return try write { try $0.moveBoard(b.id, toParent: parent?.id) }
        case "createFolder":
            let parent = try store.resolveFolderParent(str(s, "parent"))
            let f = try store.write(actor: actor, intent: intent) { try $0.createFolder(title: try req(s, "title"), parentId: parent?.id) }.value
            if let label = str(s, "as") { stepLabels[label] = f.id }
            return try JSONValue.from(f)
        case "renameFolder":
            let f = try store.resolveFolder(try req(s, "folder"))
            return try write { try $0.renameFolder(f.id, title: try req(s, "title")) }
        case "moveFolder":
            let f = try store.resolveFolder(try req(s, "folder"))
            let parent = try store.resolveFolderParent(str(s, "parent"))
            return try write { try $0.moveFolder(f.id, toParent: parent?.id) }
        case "deleteFolder":
            let f = try store.resolveFolder(try req(s, "folder"))
            return try write { try $0.deleteFolder(f.id) }
        case "trashList":
            return .array(try store.trashList().map(Self.trashJSON))
        case "restoreTrash":
            let id = try req(s, "entity")
            guard let entry = try store.trashEntry(forEntity: id) else { throw LienzoError.notFound("trash entry", id) }
            return Self.trashJSON(try store.write(actor: actor, intent: intent) { try $0.restoreTrash(entry.id) }.value)
        case "edit":
            let id = try resolveId(try req(s, "item"))
            let patch = try itemPatch(s["patch"] ?? .object([:]))
            return try write { try $0.editItem(id, patch) }
        case "move":
            let items = try ids(s)
            let target = try moveTarget(s["target"] ?? .null)
            return try write { try $0.moveItems(items, to: target) }
        case "duplicate":
            let items = try ids(s)
            return try write { try $0.duplicateItems(items, dx: s["dx"]?.doubleValue ?? 30, dy: s["dy"]?.doubleValue ?? 30) }
        case "delete":
            let items = try ids(s)
            return try write { try $0.delete(items, withBoards: s["withBoards"]?.boolValue ?? false) }
        case "connect":
            let from = try resolveId(try req(s, "from")), to = try resolveId(try req(s, "to"))
            let color = try colorValue(s) ?? nil
            let style = try str(s, "style").map { v -> ConnectionStyle in
                guard let st = ConnectionStyle(rawValue: v) else { throw LienzoError(.invalid, "bad style") }
                return st
            }
            let shape = try str(s, "shape").map { v -> ConnectionShape in
                guard let sh = ConnectionShape(rawValue: v) else { throw LienzoError(.invalid, "bad shape") }
                return sh
            }
            return try write { try $0.connect(from: from, to: to, label: str(s, "label"), color: color, style: style, shape: shape) }
        case "updateConnection":
            let id = try resolveId(try req(s, "id"))
            var patch = ConnectionPatch()
            if let l = s["label"] { patch.label = .some(l.isNull ? nil : l.stringValue) }
            patch.color = try colorValue(s)
            if let st = s["style"] { patch.style = .some(st.isNull ? nil : st.stringValue.flatMap(ConnectionStyle.init(rawValue:))) }
            if let sh = s["shape"] { patch.shape = .some(sh.isNull ? nil : sh.stringValue.flatMap(ConnectionShape.init(rawValue:))) }
            if let p = s["points"] { patch.points = .some(p.isNull ? nil : try (p.arrayValue ?? []).map(PureFunctions.point)) }
            return try write { try $0.updateConnection(id, patch) }
        case "disconnect":
            if let id = str(s, "id") {
                let cid = try resolveId(id)
                return try write { try $0.disconnect(cid) }
            }
            let from = try resolveId(try req(s, "from")), to = try resolveId(try req(s, "to"))
            return try write { try $0.disconnect(from: from, to: to) }
        case "layout":
            let b = try store.resolveBoard(try req(s, "board"))
            guard let mode = LayoutMode(rawValue: try req(s, "mode")) else { throw LienzoError(.invalid, "bad mode") }
            let items = s["items"] == nil ? nil : try ids(s, "items")
            return try write { try $0.autoLayout(board: b.id, mode: mode, itemIds: items) }
        case "undo":
            let id = try batchId(s)
            return try write { try $0.undoBatch(id) }
        case "accept":
            let id = try batchId(s)
            return try write { try $0.acceptBatch(id) }
        case "discard":
            let id = try batchId(s)
            return try write { try $0.discardBatch(id) }
        case "importMarkdown":
            let board = try str(s, "board").map { try store.resolveBoard($0).id }
            let parent = try store.resolveParent(str(s, "parent"))
            guard let mode = MarkdownImportMode(rawValue: str(s, "mode") ?? "mindmap") else { throw LienzoError(.invalid, "bad mode") }
            let r = try store.write(actor: actor, intent: intent) {
                try $0.importMarkdown(try req(s, "markdown"), boardId: board, title: str(s, "title"), parentId: parent?.id, mode: mode)
            }.value
            if let label = str(s, "as") { stepLabels[label] = r.boardId }
            return try JSONValue.from(r)
        case "importAsset":
            let url = root.appendingPathComponent(try req(s, "file"))
            let data = try Data(contentsOf: url)
            return try JSONValue.from(try store.importAsset(data: data, originalName: str(s, "name") ?? url.lastPathComponent,
                                                            requireImage: s["requireImage"]?.boolValue ?? false))
        case "exportArchive":
            let b = try store.resolveBoard(try req(s, "board"))
            let a = try store.exportArchive(boardId: b.id, withChildren: s["withChildren"]?.boolValue ?? false,
                                            includeAssetData: s["includeAssetData"]?.boolValue ?? true)
            // Round trip through the file encoding, as a real export/import does.
            let decoded = try LienzoArchive.decode(try a.encoded())
            archives[try req(s, "as")] = decoded
            var out = try JSONValue.from(decoded)
            if s["dataSummary"]?.boolValue == true, case .object(var o) = out, let assets = o["assets"]?.arrayValue {
                // Asset bytes are pinned by `assets`; here only whether they travel.
                o["assets"] = .array(assets.map { a in
                    guard case .object(var ao) = a else { return a }
                    ao["hasData"] = .bool(ao["data"] != nil)
                    ao["data"] = nil
                    if self.reencoded[ao["id"]?.stringValue ?? ""] != nil { ao["size"] = nil }
                    return .object(ao)
                })
                out = .object(o)
            }
            return out
        case "importArchive":
            let archive: LienzoArchive
            if let label = str(s, "archive") {
                guard let a = archives[label] else { throw LienzoError(.invalid, "unknown archive \(label)") }
                archive = a
            } else {
                archive = try LienzoArchive.decode(try Data(contentsOf: root.appendingPathComponent(try req(s, "file"))))
            }
            let parent = try store.resolveParent(str(s, "parent"))
            let linkFrom = try str(s, "linkFrom").map { try store.resolveBoard($0).id }
            let r = try store.write(actor: actor, intent: intent) {
                try $0.importArchive(archive, parentId: parent?.id, linkFrom: linkFrom)
            }.value
            if let label = str(s, "as") { stepLabels[label] = r.rootBoardId }
            // Ids generated for entities the import skipped never reach the library: mark them.
            var out = try JSONValue.from(r)
            if case .object(var o) = out, let map = o["idMap"]?.objectValue {
                var m: [String: JSONValue] = [:]
                for (k, v) in map {
                    let id = v.stringValue ?? ""
                    let exists = try store.board(id, includeDeleted: true) != nil || store.item(id, includeDeleted: true) != nil
                        || store.connection(id, includeDeleted: true) != nil
                    m[k] = exists ? v : .string("(unused)")
                }
                o["idMap"] = .object(m)
                out = .object(o)
            }
            return out
        case "decodeArchive":
            let data: Data
            if let text = str(s, "text") { data = Data(text.utf8) } else { data = try Data(contentsOf: root.appendingPathComponent(try req(s, "file"))) }
            // The detail after "not a valid .lienzo file: " is JSONDecoder's own wording (the JSON library on
            // Kotlin): only the outcome is pinned.
            let a: LienzoArchive
            do { a = try LienzoArchive.decode(data) } catch let e as LienzoError where e.message.hasPrefix("not a valid .lienzo file: ") {
                throw LienzoError(e.code, "not a valid .lienzo file")
            }
            return .object(["root": .string(a.root), "boards": .number(Double(a.boards.count)), "items": .number(Double(a.items.count)),
                            "connections": .number(Double(a.connections.count)), "assets": .number(Double(a.assets.count))])

        // Link previews (recorded HTTP fixtures under conformance/http/<case>/)
        case "previewLink":
            let transport = try fixtures(s)
            let previewer = LinkPreviewer(transport: transport)
            let url = try req(s, "url")
            let preview = try runBlocking { await previewer.preview(url) }
            noteReencoded(preview)
            return .object(["preview": previewJSON(preview), "requests": requestsJSON(transport.requests)])
        case "addLink":
            let b = try store.resolveBoard(try req(s, "board"))
            var placement = Placement.auto
            if let x = s["x"]?.doubleValue, let y = s["y"]?.doubleValue { placement = .at(x: x, y: y) }
            if let near = str(s, "near") {
                placement = .near(itemId: try resolveId(near), direction: PlacementDirection(rawValue: str(s, "dir") ?? "right") ?? .right)
            }
            let created = try store.write(actor: actor, intent: intent) {
                try $0.addLink(to: b.id, url: try self.req(s, "url"), title: self.str(s, "title"), placement: placement)
            }
            if let label = str(s, "as") { stepLabels[label] = created.value.id }
            var out: [String: JSONValue] = ["placeholder": try JSONValue.from(created.value)]
            if str(s, "http") != nil {
                let outcome = try fill(s, itemId: created.value.id, actor: actor, continuing: created.batch?.id, intent: nil, mode: .fill)
                out.merge(outcome) { $1 }
                out["sameBatch"] = .bool(outcome["batchId"]?.stringValue == created.batch?.id)
            }
            out["batchId"] = .optString(created.batch?.id)
            return .object(out)
        case "fillLink", "refreshLink":
            let id = try resolveId(try req(s, "item"))
            let continuing = try str(s, "continuing").map { try store.resolveBatch($0).id }
            return .object(try fill(s, itemId: id, actor: actor, continuing: continuing, intent: intent,
                                    mode: op == "refreshLink" ? .refresh : .fill))
        case "fillLinks", "refreshLinks":
            // Ids verbatim (cards may be deleted: they do not resolve), other references resolved.
            let items = try (s["items"]?.arrayValue ?? []).map { v -> String in
                let ref = v.stringValue ?? ""
                return IDGenerator.isID(ref) ? ref : try resolveId(ref)
            }
            let continuing = try str(s, "continuing").map { try self.store.resolveBatch($0).id }
            let transport = try fixtures(s)
            let previewer = LinkPreviewer(transport: transport)
            let store = self.store
            let mode: LinkPreviewMode = op == "refreshLinks" ? .refresh : .fill
            // One preview at a time: the order of the writes (and of the change log) is then fixed.
            let outcomes = try runBlocking {
                try await store.fillLinkPreviews(itemIds: items, actor: actor, continuing: continuing, intent: intent, mode: mode,
                                                 using: previewer, maxConcurrent: 1)
            }
            for o in outcomes { noteReencoded(o.preview) }
            return .object(["outcomes": .array(try outcomes.map { o in
                .object(["item": try o.item.map { try JSONValue.from($0) } ?? .null, "changes": .number(Double(o.changeCount)),
                         "skipped": .optString(o.skipped), "batchId": .optString(o.batch?.id),
                         "batchStatus": .optString(o.batch?.status.rawValue), "source": .optString(o.preview?.source.rawValue)])
            }), "requests": requestsJSON(transport.requests)])
        case "assets":
            return .array(try store.assets().sorted { ($0.originalName ?? "", $0.id) < ($1.originalName ?? "", $1.id) }.map(assetJSON))

        // Reads
        case "resolve":
            let context = try str(s, "context").map { try store.resolveBoard($0).id }
            return resolvedJSON(try store.resolve(try req(s, "ref"), contextBoardId: context))
        case "resolveBoard":
            let b = try store.resolveBoard(try req(s, "ref"))
            return .object(["id": .string(b.id), "title": .string(b.title)])
        case "resolveParent":
            let b = try store.resolveParent(str(s, "ref"))
            return b.map { .object(["id": .string($0.id), "title": .string($0.title)]) } ?? .null
        case "resolveItem":
            let context = try str(s, "context").map { try store.resolveBoard($0).id }
            let i = try store.resolveItem(try req(s, "ref"), contextBoardId: context)
            return .object(["id": .string(i.id), "title": .string(try store.displayTitle(of: i))])
        case "findCard":
            let b = try store.resolveBoard(try req(s, "board"))
            let i = try store.findCard(try req(s, "ref"), in: b.id)
            return .object(["id": .string(i.id), "title": .string(try store.displayTitle(of: i))])
        case "displayTitle":
            return .string(try store.displayTitle(of: try store.requireItem(try resolveId(try req(s, "item")))))
        case "resolveWikiTarget":
            let from = try str(s, "from").map { try store.resolveBoard($0).id }
            switch try store.resolveWikiTarget(try req(s, "target"), fromBoardId: from) {
            case .resolved(let boardId, let itemId):
                return .object(["resolved": .object(["boardId": .string(boardId), "itemId": itemId.map(JSONValue.string) ?? .null])])
            case .unresolved: return .object(["unresolved": .bool(true)])
            case .ambiguous(let candidates): return .object(["ambiguous": try JSONValue.from(candidates)])
            }
        case "wikiLinkIssues":
            if let item = str(s, "item") {
                return try JSONValue.from(try store.wikiLinkIssues(of: try store.requireItem(try resolveId(item))))
            }
            return try JSONValue.from(try store.wikiLinkIssues(inBoard: try store.resolveBoard(try req(s, "board")).id))
        case "previewItems":
            let b = try store.resolveBoard(try req(s, "board"))
            return try JSONValue.from(try store.previewItems(in: b.id, limit: Int(s["limit"]?.doubleValue ?? 10)))
        case "children":
            return .array(try store.children(of: try store.resolveBoard(try req(s, "board")).id).map {
                .object(["id": .string($0.id), "title": .string($0.title)])
            })
        case "folderList":
            return try JSONValue.from(store.folderList())
        case "resolveFolder":
            return try JSONValue.from(store.resolveFolder(try req(s, "ref")))
        case "rootBoards":
            return .array(try store.rootBoards().map { .object(["id": .string($0.id), "title": .string($0.title)]) })
        case "snapshot":
            return try ConformanceDump.library(store)
        case "boardSnapshot":
            return try JSONValue.from(try store.snapshot(of: try store.resolveBoard(try req(s, "board")).id))
        case "markdown":
            let b = try store.resolveBoard(try req(s, "board"))
            return .string(try store.renderMarkdown(boardId: b.id, depth: Int(s["depth"]?.doubleValue ?? 0)))
        case "search":
            let board = try str(s, "board").map { try store.resolveBoard($0).id }
            let kind = try str(s, "kind").map { try PureFunctions.kind($0) }
            let hits = try store.search(try req(s, "query"), boardId: board, kind: kind, limit: Int(s["limit"]?.doubleValue ?? 50))
            return .array(try hits.map { h in
                guard case .object(var o) = try JSONValue.from(h) else { return .null }
                o["rank"] = nil
                return .object(o)
            })
        case "tree":
            let board = try str(s, "board").map { try store.resolveBoard($0).id }
            return try JSONValue.from(try store.tree(from: board, depth: s["depth"]?.doubleValue.map { Int($0) }))
        case "boardList":
            return try JSONValue.from(try store.boardList())
        case "list":
            return try JSONValue.from(try store.list(board: try store.resolveBoard(try req(s, "board")).id))
        case "detail":
            return try JSONValue.from(try store.detail(of: try resolveId(try req(s, "item"))))
        case "neighbors":
            let ref = try store.resolve(try req(s, "ref"))
            let dir = TraversalDirection(rawValue: str(s, "dir") ?? "both") ?? .both
            return try JSONValue.from(try store.neighbors(of: ref, depth: Int(s["depth"]?.doubleValue ?? 1), direction: dir))
        case "backlinks":
            return try JSONValue.from(try store.backlinks(to: try store.resolve(try req(s, "ref"))))
        case "path":
            let from = try store.resolve(try req(s, "from")), to = try store.resolve(try req(s, "to"))
            return try JSONValue.from(try store.shortestPath(from: from, to: to, directed: s["directed"]?.boolValue ?? false))
        case "boardInfo":
            return try JSONValue.from(try store.boardInfo(try store.resolveBoard(try req(s, "board")).id))
        case "batches":
            let status = str(s, "status").flatMap(BatchStatus.init(rawValue:))
            let board = try str(s, "board").map { try store.resolveBoard($0).id }
            return try JSONValue.from(try store.batches(status: status, actor: str(s, "actorFilter"), boardId: board))
        case "activity":
            let board = try str(s, "board").map { try store.resolveBoard($0).id }
            return try JSONValue.from(try store.activity(boardId: board, since: Int(s["since"]?.doubleValue ?? 0),
                                                         limit: Int(s["limit"]?.doubleValue ?? 20)))
        case "changes":
            let board = try str(s, "board").map { try store.resolveBoard($0).id }
            return try JSONValue.from(try store.changes(since: Int(s["since"]?.doubleValue ?? 0), boardId: board))
        default:
            throw LienzoError(.invalid, "unknown step '\(op)'")
        }
    }

    // MARK: Link previews

    func fixtures(_ s: JSONValue) throws -> FixtureTransport {
        try FixtureTransport(directory: root.appendingPathComponent("http", isDirectory: true)
            .appendingPathComponent(try req(s, "http"), isDirectory: true))
    }

    /// `fillLinkPreview` with the step's fixtures: the card, the outcome and the requests made.
    func fill(_ s: JSONValue, itemId: String, actor: String, continuing: String?, intent: String?,
              mode: LinkPreviewMode) throws -> [String: JSONValue] {
        let transport = try fixtures(s)
        let previewer = LinkPreviewer(transport: transport)
        let store = self.store
        let outcome = try runBlocking {
            try await store.fillLinkPreview(itemId: itemId, actor: actor, continuing: continuing, intent: intent, mode: mode,
                                            using: previewer)
        }
        noteReencoded(outcome.preview)
        var assets: [String: JSONValue] = [:]
        for (key, id) in [("image", outcome.item?.content.imageAssetId), ("icon", outcome.item?.content.iconAssetId)] {
            if let id, let a = try store.asset(id) { assets[key] = assetJSON(a) }
        }
        return ["item": try outcome.item.map { try JSONValue.from($0) } ?? .null, "changes": .number(Double(outcome.changeCount)),
                "skipped": .optString(outcome.skipped), "batchId": .optString(outcome.batch?.id),
                "batchStatus": .optString(outcome.batch?.status.rawValue),
                "source": .optString(outcome.preview?.source.rawValue), "finalURL": .optString(outcome.preview?.finalURL),
                "assets": .object(assets), "requests": requestsJSON(transport.requests)]
    }

    func noteReencoded(_ p: LinkPreview?) {
        for image in [p?.image, p?.icon].compactMap({ $0 }) where image.reencoded {
            let sha = AssetInspector.sha256(image.data)
            if reencoded[sha] == nil { reencoded[sha] = "@R\(reencoded.count + 1)" }
        }
    }

    func requestsJSON(_ requests: [HTTPRequest]) -> JSONValue {
        .array(requests.map { .string("GET \($0.url)" + ($0.userAgent == .browser ? " (browser)" : "")) })
    }

    /// Preview image: mime, pixel size, source; the sha256 and byte count only for bytes kept as downloaded.
    func imageJSON(_ i: PreviewImage?) -> JSONValue {
        guard let i else { return .null }
        var o: [String: JSONValue] = ["mime": .string(i.mime), "width": .number(Double(i.width)), "height": .number(Double(i.height)),
                                      "sourceURL": .string(i.sourceURL), "originalName": .optString(i.originalName),
                                      "reencoded": .bool(i.reencoded)]
        if !i.reencoded { o["sha256"] = .string(AssetInspector.sha256(i.data)); o["bytes"] = .number(Double(i.data.count)) }
        return .object(o)
    }

    func previewJSON(_ p: LinkPreview?) -> JSONValue {
        guard let p else { return .null }
        return .object(["url": .string(p.url), "finalURL": .optString(p.finalURL), "kind": .string(p.kind.rawValue),
                        "source": .string(p.source.rawValue), "title": .optString(p.title), "summary": .optString(p.summary),
                        "siteName": .optString(p.siteName), "imageURL": .optString(p.imageURL),
                        "declaredImageURL": .optString(p.declaredImageURL), "contentType": .optString(p.contentType),
                        "channel": .optString(p.channel), "videoId": .optString(p.videoId), "image": imageJSON(p.image),
                        "icon": imageJSON(p.icon)])
    }

    /// Asset row; re-encoded assets drop `size` (platform-specific bytes) and are named `@R…` by `normalize`.
    func assetJSON(_ a: Asset) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(a.id), "mime": .string(a.mime), "originalName": .optString(a.originalName),
                                      "width": a.width.map { .number(Double($0)) } ?? .null,
                                      "height": a.height.map { .number(Double($0)) } ?? .null]
        if reencoded[a.id] == nil { o["size"] = .number(Double(a.size)) }
        return .object(o)
    }

    func resolvedJSON(_ r: ResolvedRef) -> JSONValue {
        let kind: String
        switch r {
        case .root: kind = "root"
        case .board: kind = "board"
        case .item: kind = "item"
        case .connection: kind = "connection"
        }
        return .object(["kind": .string(kind), "id": r.id.map(JSONValue.string) ?? .null,
                        "boardId": r.boardId.map(JSONValue.string) ?? .null])
    }

    func colorValue(_ s: JSONValue) throws -> ItemColor?? {
        guard let v = s["color"] else { return nil }
        guard let c = ItemColor.parse(v.isNull ? nil : v.stringValue) else { throw LienzoError(.invalid, "bad color") }
        return .some(c)
    }

    func itemPatch(_ p: JSONValue) throws -> ItemPatch {
        var patch = ItemPatch()
        patch.text = str(p, "text"); patch.title = str(p, "title"); patch.url = str(p, "url")
        patch.summary = str(p, "summary"); patch.imageURL = str(p, "imageURL"); patch.siteName = str(p, "siteName")
        patch.color = try colorValue(p)
        patch.x = p["x"]?.doubleValue; patch.y = p["y"]?.doubleValue; patch.w = p["w"]?.doubleValue
        if let h = p["h"] { patch.h = .some(h.isNull ? nil : h.doubleValue) }
        patch.z = p["z"]?.doubleValue.map { Int($0) }
        if let b = str(p, "linkedBoardId") { patch.linkedBoardId = try store.resolveBoard(b).id }
        if let i = p["linkedItemId"] { patch.linkedItemId = .some(try i.stringValue.map { try resolveId($0) }) }
        return patch
    }

    func moveTarget(_ t: JSONValue) throws -> MoveTarget {
        if let to = t["to"]?.arrayValue, to.count == 2 { return .to(x: to[0].doubleValue ?? 0, y: to[1].doubleValue ?? 0) }
        if let by = t["by"]?.arrayValue, by.count == 2 { return .by(dx: by[0].doubleValue ?? 0, dy: by[1].doubleValue ?? 0) }
        if let near = str(t, "near") {
            return .near(itemId: try resolveId(near), direction: PlacementDirection(rawValue: str(t, "dir") ?? "right") ?? .right)
        }
        if let col = str(t, "column") { return .intoColumn(columnId: try resolveId(col), index: t["index"]?.doubleValue.map { Int($0) }) }
        if t["out"]?.boolValue == true { return .outOfColumn }
        if let b = str(t, "board") { return .board(boardId: try store.resolveBoard(b).id, placement: .auto) }
        throw LienzoError(.invalid, "bad move target")
    }

    // MARK: Names

    /// Names new ids: step labels first (sorted), then everything else in change-log / batch order.
    func assignNames(stepLabels: [String: String], batchLabel: String?) throws {
        for (label, id) in stepLabels.sorted(by: { $0.key < $1.key }) {
            labels[label] = id
            if names[id] == nil { names[id] = "@" + label }
        }
        for row in try store.db.query("SELECT seq, entity, entity_id FROM changes WHERE seq > ? ORDER BY seq", [lastSeq]) {
            lastSeq = max(lastSeq, row.int("seq") ?? 0)
            guard let id = row.string("entity_id"), names[id] == nil else { continue }
            let prefix = ["board": "B", "item": "I", "connection": "C", "folder": "F"][row.string("entity") ?? ""] ?? "X"
            name(id, prefix: prefix)
        }
        for row in try store.db.query("SELECT rowid AS r, id FROM batches WHERE rowid > ? ORDER BY rowid", [lastBatchRow]) {
            lastBatchRow = max(lastBatchRow, row.int("r") ?? 0)
            guard let id = row.string("id"), names[id] == nil else { continue }
            if let batchLabel, labels[batchLabel] == nil {
                names[id] = "@" + batchLabel
                labels[batchLabel] = id
            } else {
                name(id, prefix: "W")
            }
        }
    }

    private func name(_ id: String, prefix: String) {
        let n = (counters[prefix] ?? 0) + 1
        counters[prefix] = n
        names[id] = "@\(prefix)\(n)"
        labels["\(prefix)\(n)"] = id
    }

    // MARK: Substitution / normalization

    static let labelRegex = try! NSRegularExpression(pattern: "@([A-Za-z_][A-Za-z0-9_]*)")
    static let idRegex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9])[a-km-np-z2-9]{10}(?![A-Za-z0-9])")

    /// Replaces `@label` tokens of known labels with their ids in every string of a step.
    func substitute(_ v: JSONValue) -> JSONValue {
        switch v {
        case .string(let s): return .string(replaceLabels(s))
        case .array(let a): return .array(a.map(substitute))
        case .object(let o): return .object(o.mapValues(substitute))
        default: return v
        }
    }

    func replaceLabels(_ s: String) -> String {
        guard s.contains("@") else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in Self.labelRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let label = ns.substring(with: m.range(at: 1))
            guard let id = labels[label] else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + id
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// Drops timestamps and replaces known ids (in keys and inside strings) with their names.
    func normalize(_ v: JSONValue) -> JSONValue {
        switch v {
        case .string(let s): return .string(replaceIds(s))
        case .array(let a): return .array(a.map(normalize))
        case .object(let o):
            var r: [String: JSONValue] = [:]
            for (k, value) in o where !ConformanceDump.timestampKeys.contains(k) { r[replaceIds(k)] = normalize(value) }
            // Sets serialized as arrays sorted by raw id: compare them sorted by name.
            if let ids = r["boardIds"]?.arrayValue {
                r["boardIds"] = .array(ids.sorted { ($0.stringValue ?? "") < ($1.stringValue ?? "") })
            }
            return .object(r)
        default: return v
        }
    }

    func replaceIds(_ s: String) -> String {
        if s.count == 64, let name = reencoded[s] { return name }
        guard s.count >= 10 else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in Self.idRegex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let id = ns.substring(with: m.range)
            guard let name = names[id] else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + name
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}
