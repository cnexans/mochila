import Foundation
import CoreGraphics
import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Conformance of the Render / Paper / Covers / Math / PDF parts of the core: pure functions named `paper.*`
/// (except `paper.normalize` / `paper.change`), `cover.*` (except `cover.normalize`), `render.*`, `math.*`, `pdf.*`.
/// Their fixtures live in `conformance/{paper,covers,render,math,pdf}/` (same `{"cases": [{fn, in}]}` format as
/// `pure/`), run by `ConformanceTests.testRenderParts`. See conformance/README.md for each function.
enum RenderConformance {
    static func run(_ fn: String, _ input: JSONValue, root: URL) throws -> JSONValue? {
        switch fn {
        // MARK: Paper
        case "paper.colors":
            let c = PaperPalette.colors(for: try enumValue(input, "color", PaperColor.self))
            return .object(["paper": .string(c.paper.hex), "lines": .string(c.lines.hex), "margin": .string(c.margin.hex),
                            "defaultInk": .string(c.defaultInk.hex)])
        case "paper.layout":
            return layoutJSON(PaperGeometry.layout(for: try PaperSpec(json: input["paper"]), visibleRect: try input["visibleRect"].map(rect)))
        case "paper.items":
            return DisplayListJSON.items(PaperGeometry.items(for: try PaperSpec(json: input["paper"]), visibleRect: try input["visibleRect"].map(rect)))
        case "paper.itemsHash":
            return paperHashes(try input["templates"]?.arrayValue.map { try $0.map { try enumValue(.object(["t": $0]), "t", PaperTemplate.self) } }
                               ?? PaperTemplate.firstGeneration)
        // MARK: Covers
        case "cover.variants":
            var o: [String: JSONValue] = [:]
            for d in CoverDesign.allCases {
                o[d.rawValue] = .array(CoverRenderer.variants(for: d).map { .object(["color": .string($0.color), "name": .string($0.name)]) })
            }
            return .object(o)
        case "cover.render":
            // A cover without "color" takes its design's default.
            var c = input["cover"] ?? .null
            if case .object(var o) = c, o["color"] == nil, let d = o["design"]?.stringValue.flatMap(CoverDesign.init(rawValue:)) {
                o["color"] = .string(CoverRenderer.defaultColor(for: d))
                c = .object(o)
            }
            let cover = try CoverSpec(json: c)
            let list = CoverRenderer.displayList(cover: cover, title: input["title"]?.stringValue ?? "", size: try size(input["size"]),
                                                 imageSize: try input["imageSize"].map(size))
            return DisplayListJSON.list(list)
        case "cover.renderHash":
            return coverHashes()
        case "cover.size":
            let s = CoverRenderer.coverSize(for: try PaperSpec(json: input["paper"]), width: input["width"]?.doubleValue ?? 190)
            return .object(["w": DisplayListJSON.num(s.width), "h": DisplayListJSON.num(s.height)])
        case "cover.aspectFillCrop":
            return DisplayListJSON.rect(CoverRenderer.aspectFillCrop(image: try size(input["image"]), target: try size(input["target"])))
        // MARK: Render
        case "render.page":
            return try renderPage(input)
        case "render.transform":
            let t = try transform(input["transform"])
            let page = try renderPage(input["page"] ?? .null, raw: true)
            guard case .raw(let list) = page else { return .null }
            return DisplayListJSON.list(DisplayListTransform.apply(t, to: list, size: try size(input["size"])))
        case "render.round2":
            return .array((input["values"]?.arrayValue ?? []).map { .number(DisplayListJSON.round2($0.doubleValue ?? .nan)) })
        // MARK: Math
        case "math.spans":
            return .array(MathTypesetter.spans(in: input["text"]?.stringValue ?? "").map {
                .object(["tex": .string($0.tex), "display": .bool($0.display), "range": .array([.int($0.range.lowerBound), .int($0.range.upperBound)])])
            })
        case "math.notice":
            return MathTypesetter.formulaNotice(markdown: input["text"]?.stringValue ?? "").map(JSONValue.string) ?? .null
        case "math.typeset":
            do {
                let m = try typesetter().typeset(tex: input["tex"]?.stringValue ?? "", display: input["display"]?.boolValue ?? false,
                                                 fontSize: input["size"]?.doubleValue ?? 14)
                return m.json
            } catch let e as MathError {
                return .object(["error": .string(e.message)])
            }
        case "math.items":
            let m = try typesetter().typeset(tex: input["tex"]?.stringValue ?? "", display: input["display"]?.boolValue ?? false,
                                             fontSize: input["size"]?.doubleValue ?? 14)
            let o = input["origin"]?.arrayValue ?? []
            let color = RGBAColor(hex: input["color"]?.stringValue ?? "#000000") ?? .black
            return DisplayListJSON.items(MathSVG.items(m, origin: Point(o.first?.doubleValue ?? 0, o.last?.doubleValue ?? 0), color: color))
        case "math.svgItems":
            let m = MathCache(tex: "", display: false, svg: input["svg"]?.stringValue ?? "", width: input["width"]?.doubleValue ?? 0,
                              height: input["height"]?.doubleValue ?? 0, depth: input["depth"]?.doubleValue ?? 0)
            return DisplayListJSON.items(MathSVG.items(m, origin: .zero, color: RGBAColor(hex: "#112233")!))
        case "math.metrics":
            guard let m = MathSVG.metrics(svg: input["svg"]?.stringValue ?? "", fontSize: input["size"]?.doubleValue ?? 14) else { return .null }
            return .object(["width": .number(m.width), "height": .number(m.height), "depth": .number(m.depth)])
        case "math.path":
            return .string(DisplayListJSON.pathData(SVGPathParser.parse(input["d"]?.stringValue ?? "")))
        case "math.transform":
            guard let t = SVGNumbers.transform(input["transform"]?.stringValue ?? "") else { return .null }
            return .array([t.a, t.b, t.c, t.d, t.tx, t.ty].map { .number(DisplayListJSON.round2($0 * 100) / 100) })
        case "math.color":
            return .string(MathSVG.color(input["value"]?.stringValue, current: RGBAColor(hex: "#010203")!).hex)
        case "math.refresh":
            var t = try TextData(json: input["text"])
            t = try typesetter().refresh(t)
            return .array(t.math.map { .object(["tex": .string($0.tex), "display": .bool($0.display), "width": .number($0.width),
                                                "height": .number($0.height), "depth": .number($0.depth)]) })
        // MARK: PDF
        case "pdf.inspect":
            return try PDFImporter.inspect(try pdfFile(input, root: root)).json
        case "pdf.pageTexts":
            return .array(try PDFTextExtractor.pageTexts(data: try pdfFile(input, root: root)).map(JSONValue.string))
        case "pdf.mutant":
            // Seeded mutation fuzz (review round 4): the same mutant bytes in both runners (`PDFMutator`), CoreGraphics'
            // verdict recorded here.
            let data = PDFMutator.mutate(try pdfFile(input, root: root), seed: UInt64(input["seed"]?.intValue ?? 0))
            func part(_ body: () throws -> JSONValue) -> JSONValue {
                do { return try body() } catch let e as LibretaError { return .string("error: \(e.message)") } catch { return .string("error") }
            }
            return .object(["inspect": part { try PDFImporter.inspect(data).json },
                            "pageTexts": part { .array(try PDFTextExtractor.pageTexts(data: data).map(JSONValue.string)) }])
        case "pdf.usableTitle":
            return PDFImporter.usableTitle(input["title"]?.stringValue).map(JSONValue.string) ?? .null
        case "pdf.notebookTitle":
            let info = PDFInfo(pageCount: 1, title: PDFImporter.usableTitle(input["title"]?.stringValue), pageSizes: [])
            return .string(PDFImporter.notebookTitle(info: info, fileName: input["fileName"]?.stringValue ?? ""))
        case "pdf.clean":
            return .string(PDFTextExtractor.clean(input["text"]?.stringValue ?? ""))
        case "pdf.glyphText":
            return .string(PDFTextExtractor.glyphText(input["name"]?.stringValue ?? ""))
        case "pdf.decodeSimple":
            let bytes = (input["bytes"]?.arrayValue ?? []).compactMap { $0.intValue }.map { UInt8(truncatingIfNeeded: $0) }
            var d = PDFTextExtractor.FontDecoder()
            d.base = PDFTextExtractor.SimpleEncoding(name: input["encoding"]?.stringValue ?? "")
            return .string(d.decode(bytes))
        case "pdf.parseCMap":
            var d = PDFTextExtractor.FontDecoder()
            let entries = d.parseCMap(input["cmap"]?.stringValue ?? "", composite: input["composite"]?.boolValue ?? false,
                                      maxEntries: input["maxEntries"]?.intValue ?? PDFBudget.maxCMapEntries)
            let codes = (input["decode"]?.arrayValue ?? []).compactMap { $0.intValue }.map { UInt8(truncatingIfNeeded: $0) }
            return .object(["entries": .int(entries), "codeBytes": .int(d.codeBytes), "cut": .bool(d.cut), "text": .string(d.decode(codes))])
        case "pdf.canRender":
            // Whether a renderer may draw the page (`PDFBudget.canRender`); false when the importer refuses the file or the
            // page does not exist.
            let data = try pdfFile(input, root: root)
            // Only files the importer opens get drawn (the Kotlin core's `canRender` opens them the same way).
            guard (try? PDFImporter.inspect(data)) != nil, let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider),
                  let index = input["page"]?.intValue, index >= 0, index < doc.numberOfPages,
                  let page = doc.page(at: index + 1) else { return .bool(false) }
            return .bool(PDFBudget.canRender(page))
        case "pdf.worstCase":
            let filters = (input["filters"]?.arrayValue ?? []).compactMap(\.stringValue)
            return PDFBudget.worstCase(length: input["length"]?.intValue, filters: filters).map { JSONValue.int($0) } ?? .null
        default:
            return try LecturasReaderConformance.run(fn, input, root: root)
        }
    }

    // MARK: Helpers

    static func enumValue<T: RawRepresentable>(_ v: JSONValue, _ key: String, _: T.Type) throws -> T where T.RawValue == String {
        guard let s = v[key]?.stringValue, let e = T(rawValue: s) else { throw LibretaError(.invalid, "conformance: bad \(key)") }
        return e
    }

    static func size(_ v: JSONValue?) throws -> Size {
        guard let w = v?["w"]?.doubleValue, let h = v?["h"]?.doubleValue else { throw LibretaError(.invalid, "conformance: bad size") }
        return Size(width: w, height: h)
    }

    static func rect(_ v: JSONValue?) throws -> Rect {
        guard let x = v?["x"]?.doubleValue, let y = v?["y"]?.doubleValue, let w = v?["w"]?.doubleValue, let h = v?["h"]?.doubleValue else {
            throw LibretaError(.invalid, "conformance: bad rect")
        }
        return Rect(x: x, y: y, w: w, h: h)
    }

    static func transform(_ v: JSONValue?) throws -> LibretaCore.AffineTransform {
        let n = (v?.arrayValue ?? []).compactMap(\.doubleValue)
        guard n.count == 6 else { throw LibretaError(.invalid, "conformance: bad transform") }
        return LibretaCore.AffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
    }

    static func layoutJSON(_ l: PaperLayout) -> JSONValue {
        let r = DisplayListJSON.num
        let dots = l.dots.map { JSONValue.array([r($0.center.x), r($0.center.y), r($0.radius)]) }
        return .object([
            "size": .object(["w": r(l.size.width), "h": r(l.size.height)]),
            "lines": .array(l.lines.map { .array([r($0.from.x), r($0.from.y), r($0.to.x), r($0.to.y), .string($0.role.rawValue)]) }),
            "dotCount": .int(dots.count),
            "dots": .array(Array(dots.prefix(6)) + (dots.count > 12 ? Array(dots.suffix(6)) : Array(dots.dropFirst(6)))),
            "dotsSha256": .string(DisplayListJSON.sha256(.array(dots))),
        ])
    }

    /// Every paper combination of the templates (the 10 first ones give 320: templates × 4 colors × 4 sizes × 2 orientations, no margin line): per
    /// combination `"<lines>/<dots>/<sha256 of its items, first 16 hex>"`, and the sha256 of all of them.
    static func paperHashes(_ templates: [PaperTemplate]) -> JSONValue {
        var combos: [String: JSONValue] = [:]
        var all: [JSONValue] = []
        for t in templates {
            for c in PaperColor.allCases {
                for s in PaperSize.standard {
                    for o in PaperOrientation.allCases {
                        let paper = PaperSpec(template: t, color: c, size: s, orientation: o)
                        let layout = PaperGeometry.layout(for: paper)
                        let items = DisplayListJSON.items(PaperGeometry.items(for: paper))
                        let key = "\(t.rawValue)/\(c.rawValue)/\(s.rawValue)/\(o.rawValue)"
                        combos[key] = .string("\(layout.lines.count)/\(layout.dots.count)/\(DisplayListJSON.sha256(items).prefix(16))")
                        all.append(items)
                    }
                }
            }
        }
        return .object(["count": .int(combos.count), "sha256": .string(DisplayListJSON.sha256(.array(all))), "combos": .object(combos)])
    }

    /// Every vector design × variant, with the title «Física II» and without, at 190 pt wide on A4: sha256 of each
    /// display list (first 16 hex) and of all of them.
    static func coverHashes() -> JSONValue {
        let size = CoverRenderer.coverSize(for: .default, width: 190)
        var combos: [String: JSONValue] = [:]
        var all: [JSONValue] = []
        for d in CoverDesign.vectorDesigns {
            for v in CoverRenderer.variants(for: d) {
                for show in [true, false] {
                    let list = DisplayListJSON.list(CoverRenderer.displayList(cover: CoverSpec(design: d, color: v.color, showTitle: show),
                                                                              title: "Física II", size: size))
                    combos["\(d.rawValue)/\(v.color)/\(show ? "title" : "plain")"] = .string(String(DisplayListJSON.sha256(list).prefix(16)))
                    all.append(list)
                }
            }
        }
        return .object(["count": .int(combos.count), "sha256": .string(DisplayListJSON.sha256(.array(all))), "combos": .object(combos)])
    }

    enum PageResult { case json(JSONValue), raw(DisplayList) }

    /// `render.page`: `{page: {paper, background}, elements: [{id, kind, data, points?}], options?}`. Stroke outlines are
    /// replaced by markers (a rectangle over the element's bounds, painted with the style's color; highlighters in
    /// the highlighter layer): the outlines themselves are pinned by the Ink fixtures.
    static func renderPage(_ input: JSONValue) throws -> JSONValue {
        guard case .json(let v) = try renderPage(input, raw: false) else { return .null }
        return v
    }

    static func renderPage(_ input: JSONValue, raw: Bool) throws -> PageResult {
        let paper = try PaperSpec(json: input["page"]?["paper"])
        let background = try PageBackground(json: input["page"]?["background"])
        let page = Page(id: "pgconformance222", notebookId: "nbconformance222", sortKey: "a0", paper: paper, background: background,
                        createdAt: 0, updatedAt: 0)
        var elements: [Element] = []
        for (i, e) in (input["elements"]?.arrayValue ?? []).enumerated() {
            let kind = ElementKind(rawValue: e["kind"]?.stringValue ?? "") ?? .text
            var content: ElementContent
            if kind == .stroke {
                content = try .stroke(try StrokeStyle(json: e["data"]), points: try StoragePure.points(e["points"]))
            } else {
                content = try ElementContent(kind: kind, data: e["data"], strokeBlob: nil)
            }
            elements.append(Element(id: e["id"]?.stringValue ?? "el\(i)", pageId: page.id, zKey: "a\(i)", content: content,
                                    bounds: try content.bounds(), createdAt: 0, updatedAt: 0))
        }
        let o = input["options"]
        let options = RenderOptions(includePaper: o?["includePaper"]?.boolValue ?? true,
                                    includeBackground: o?["includeBackground"]?.boolValue ?? true,
                                    excludedElementIds: Set((o?["exclude"]?.arrayValue ?? []).compactMap(\.stringValue)),
                                    visibleRect: try o?["visibleRect"].map(rect))
        let list = PageRenderer.displayList(page: page, elements: elements, options: options) { e in
            guard case .stroke(let style, _) = e.content else { return nil }
            return InkOutline(paths: [VectorPath.polygon([Point(e.bounds.minX, e.bounds.minY), Point(e.bounds.maxX, e.bounds.minY),
                                                          Point(e.bounds.maxX, e.bounds.maxY), Point(e.bounds.minX, e.bounds.maxY)])],
                              paint: Paint(color: style.rgba, blend: style.tool == .highlighter ? .multiply : .normal),
                              layer: style.tool == .highlighter ? .highlighter : .ink, bounds: e.bounds)
        }
        return raw ? .raw(list) : .json(DisplayListJSON.list(list))
    }

    static func pdfFile(_ input: JSONValue, root: URL) throws -> Data {
        let name = input["file"]?.stringValue ?? ""
        return try Data(contentsOf: root.appendingPathComponent(name))
    }

    private static let typesetterLock = NSLock()
    nonisolated(unsafe) private static var shared: MathTypesetter?

    static func typesetter() throws -> MathTypesetter {
        typesetterLock.lock()
        defer { typesetterLock.unlock() }
        if let s = shared { return s }
        let root = ConformanceTests.root.deletingLastPathComponent()
        let s = try MathTypesetter(bundleURL: root.appendingPathComponent("shared/mathjax/mathjax-tex-svg.js"))
        shared = s
        return s
    }
}

extension ConformanceTests {
    /// Directories of the Render / Paper / Covers / Math / PDF fixtures.
    static let renderDirectories = ["paper", "covers", "render", "math", "pdf"]

    func testRenderParts() throws {
        if Self.recording { try PDFFixtures.generateIfMissing(root: Self.root) }
        for dir in Self.renderDirectories {
            let files = try fixtures(in: dir)
            XCTAssertFalse(files.isEmpty, "no fixtures in conformance/\(dir)")
            for file in files {
                let input = try load(file)
                guard let cases = input["cases"]?.arrayValue else { XCTFail("\(file.lastPathComponent): no cases"); continue }
                var outputs: [JSONValue] = []
                for (index, c) in cases.enumerated() {
                    let fn = c["fn"]?.stringValue ?? ""
                    let out: JSONValue
                    do {
                        out = try Self.runPure(fn, c["in"] ?? .null)
                    } catch let e as LibretaError {
                        out = Self.errorJSON(e)
                    } catch {
                        XCTFail("\(dir)/\(file.lastPathComponent) case #\(index) (\(fn)): \(error)")
                        out = .null
                    }
                    outputs.append(.object(["fn": .string(fn), "out": out]))
                }
                try check(file: file, actual: .object(["results": .array(outputs)]))
            }
        }
    }
}

/// Deterministic PDF mutations for `pdf.mutant` (identical in the Kotlin runner's `PdfMutator`): SplitMix64 from the seed;
/// 1–3 edits, each one of: a byte replaced (by a digit or delimiter half the time, else any byte), a span of 1–16 bytes
/// deleted, a span of 1–40 bytes copied elsewhere, the file cut 1–300 bytes before its end.
enum PDFMutator {
    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
    }

    static let syntax = Array("0123456789 /<>[]()R\n".utf8)

    static func mutate(_ data: Data, seed: UInt64) -> Data {
        var b = [UInt8](data)
        var rng = Rng(state: seed)
        let edits = 1 + rng.below(3)
        for _ in 0..<edits where b.count > 2 {
            switch rng.below(4) {
            case 0:
                let at = rng.below(b.count)
                b[at] = rng.below(2) == 0 ? syntax[rng.below(syntax.count)] : UInt8(rng.below(256))
            case 1:
                let at = rng.below(b.count)
                let n = min(1 + rng.below(16), b.count - at)
                b.removeSubrange(at..<(at + n))
            case 2:
                let from = rng.below(b.count)
                let n = min(1 + rng.below(40), b.count - from)
                let to = rng.below(b.count)
                b.insert(contentsOf: Array(b[from..<(from + n)]), at: to)
            default:
                let cut = 1 + rng.below(min(300, b.count - 1))
                b.removeLast(cut)
            }
        }
        return Data(b)
    }
}
