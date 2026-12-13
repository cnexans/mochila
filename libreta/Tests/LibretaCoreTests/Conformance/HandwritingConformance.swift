import XCTest
import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Conformance hook of «Escritura a texto» (`HandwritingLayout`): pure functions named `handwriting.*`, fixtures in
/// `conformance/handwriting/` (run by `ConformanceTests.testHandwritingCorpus`). Geometry outputs are rounded to
/// 0.01 pt and compared with the ink tolerance (0.02); strings, ids and booleans exactly.
///
/// Stroke inputs: `elements` (like the ink corpus: `{id, kind, data, points}`) and/or `phrases`
/// (`[{phrase, dx?, dy?, prefix?, tool?}]`: the Hershey handwriting of `handwriting/files/hershey.json`, one ballpoint
/// stroke per fixture stroke, ids `<prefix><NN>`), phrases first. Character boxes: `boxes`
/// (`[[start, end, x, y, w, h, isSpace]]`) or `grid` (`{advance, height, x?, y?}`: one box per UTF-16 unit of
/// `text`, a line break starts the next row and has no box, spaces are `isSpace`).
enum HandwritingConformance {
    static func run(_ fn: String, _ input: JSONValue, root: URL) throws -> JSONValue? {
        switch fn {
        case "handwriting.lines":
            return .array(HandwritingLayout.lines(try strokes(input, root: root)).map(lineJSON))
        case "handwriting.metrics":
            let m = HandwritingLayout.metrics(try StoragePure.points(input["points"]))
            return .object(["baseline": r2(m.baseline), "xHeight": r2(m.xHeight)])
        case "handwriting.placement":
            let lines = HandwritingLayout.lines(try strokes(input, root: root))
            let paper = try PaperSpec(json: input["paper"])
            if let b = input["inkBounds"] {
                return placementJSON(HandwritingLayout.placement(lines, paper: paper, inkBounds: try rect(b)))
            }
            return HandwritingLayout.placement(lines, paper: paper).map(placementJSON) ?? .null
        case "handwriting.fontSize":
            return .array((input["xHeights"]?.arrayValue ?? []).map { .number(HandwritingLayout.fontSize(xHeight: $0.doubleValue ?? 0)) })
        case "handwriting.snappedBaseline":
            let paper = try PaperSpec(json: input["paper"])
            return .array((input["baselines"]?.arrayValue ?? []).map { r2(HandwritingLayout.snappedBaseline($0.doubleValue ?? 0, paper: paper)) })
        case "handwriting.convertedText":
            let data = HandwritingLayout.convertedText(try StoragePure.str(input, "text"), placement: try placement(input["placement"]),
                                                       paper: try PaperSpec(json: input["paper"]))
            return InkConformance.rounded(data.json)
        case "handwriting.textFrame":
            let f = HandwritingLayout.textFrame(try placement(input["placement"]), inkBounds: try rect(input["inkBounds"]),
                                                paper: try PaperSpec(json: input["paper"]),
                                                textWidth: input["textWidth"]?.doubleValue ?? 0,
                                                firstBaselineOffset: input["firstBaselineOffset"]?.doubleValue ?? 0,
                                                keepInk: input["keepInk"]?.boolValue ?? false)
            return InkConformance.rectJSON(f)
        case "handwriting.startsNewRegion":
            let pending = try rect(input["pending"])
            let baseline = input["baseline"]?.doubleValue ?? 0, xHeight = input["xHeight"]?.doubleValue ?? 0
            return .array(try (input["points"]?.arrayValue ?? []).map {
                .bool(HandwritingLayout.startsNewRegion(pending: pending, baseline: baseline, xHeight: xHeight,
                                                        at: try InkConformance.point($0)))
            })
        case "handwriting.writePhrase":
            // Writing the strokes one by one: does each next stroke's first point start a new region, given the
            // pending ink so far (its bounds and its last line)? Handwriting must never do so inside a phrase.
            let els = try strokes(input, root: root)
            var out: [JSONValue] = []
            for k in 1..<max(1, els.count) {
                let pending = Array(els[0..<k])
                guard let last = HandwritingLayout.lines(pending).max(by: { $0.baseline < $1.baseline }),
                      let start = HandwritingLayout.inkPoints(els[k])?.first else { out.append(.null); continue }
                let b = pending.dropFirst().reduce(pending[0].bounds) { $0.union($1.bounds) }
                out.append(.bool(HandwritingLayout.startsNewRegion(pending: b, baseline: last.baseline, xHeight: last.xHeight,
                                                                   at: Point(start.x, start.y))))
            }
            return .array(out)
        case "handwriting.gesture":
            if input["points"] != nil { return gestureJSON(HandwritingLayout.gesture(try StoragePure.points(input["points"]))) }
            return .array(try strokes(input, root: root).map { gestureJSON(HandwritingLayout.gesture(HandwritingLayout.inkPoints($0) ?? [])) })
        case "handwriting.reversalSpans":
            return .array(HandwritingLayout.reversalSpans((input["values"]?.arrayValue ?? []).map { $0.doubleValue ?? 0 },
                                                          hysteresis: input["hysteresis"]?.doubleValue ?? 0).map(r2))
        case "handwriting.scratchingOut":
            let text = try StoragePure.str(input, "text")
            return HandwritingLayout.scratchingOut(try rect(input["scratch"]), text: text, boxes: try boxes(input, text: text))
                .map(JSONValue.string) ?? .null
        case "handwriting.splittingOrJoining":
            let text = try StoragePure.str(input, "text")
            return HandwritingLayout.splittingOrJoining(x: input["x"]?.doubleValue ?? 0, minY: input["minY"]?.doubleValue ?? 0,
                                                        maxY: input["maxY"]?.doubleValue ?? 0, text: text,
                                                        boxes: try boxes(input, text: text)).map(JSONValue.string) ?? .null
        case "handwriting.insertionIndex":
            let text = input["text"]?.stringValue ?? ""
            let bs = try boxes(input, text: text)
            return .array(try (input["points"]?.arrayValue ?? []).map {
                HandwritingLayout.insertionIndex(at: try InkConformance.point($0), boxes: bs).map(JSONValue.int) ?? .null
            })
        case "handwriting.inserting":
            guard let mode = TextMode(rawValue: input["mode"]?.stringValue ?? "plain") else { throw LibretaError(.invalid, "conformance: mode") }
            return .string(HandwritingLayout.inserting(try StoragePure.str(input, "text"), into: try StoragePure.str(input, "source"),
                                                       mode: mode, at: input["index"]?.intValue))
        case "handwriting.escapingMarkdown":
            return .string(HandwritingLayout.escapingMarkdown(try StoragePure.str(input, "text")))
        case "handwriting.characterAccuracy":
            return InkConformance.rounded(.number(HandwritingLayout.characterAccuracy(try StoragePure.str(input, "recognized"),
                                                                                       expected: try StoragePure.str(input, "expected"))))
        default:
            return nil
        }
    }

    // MARK: Inputs

    /// The Hershey phrases: `[[points]]` per phrase.
    static func phrases(root: URL) throws -> [[[StrokePoint]]] {
        let json = try JSONValue.parse(Data(contentsOf: root.appendingPathComponent("handwriting/files/hershey.json")))
        return try (json["phrases"]?.arrayValue ?? []).map { p in
            try (p["strokes"]?.arrayValue ?? []).map { try StoragePure.points($0["points"]) }
        }
    }

    static func strokes(_ input: JSONValue, root: URL) throws -> [Element] {
        var out: [Element] = []
        if let specs = input["phrases"]?.arrayValue {
            let all = try phrases(root: root)
            for spec in specs {
                guard let i = spec["phrase"]?.intValue, all.indices.contains(i) else { throw LibretaError(.invalid, "conformance: phrase") }
                let dx = spec["dx"]?.doubleValue ?? 0, dy = spec["dy"]?.doubleValue ?? 0
                let prefix = spec["prefix"]?.stringValue ?? "p\(i)s"
                let tool = InkTool(rawValue: spec["tool"]?.stringValue ?? "ballpoint") ?? .ballpoint
                for (k, pts) in all[i].enumerated() {
                    let moved = pts.map { p -> StrokePoint in var q = p; q.x += dx; q.y += dy; return q }
                    let content = try ElementContent.stroke(StrokeStyle(tool: tool, color: "#1C1C1EFF", width: 1.4), points: moved)
                    let id = prefix + (k < 10 ? "0\(k)" : "\(k)")
                    out.append(Element(id: id, pageId: "pg", zKey: "a0", content: content, bounds: try content.bounds(),
                                       createdAt: 0, updatedAt: 0))
                }
            }
        }
        out += try InkConformance.elements(input["elements"])
        return out
    }

    static func rect(_ v: JSONValue?) throws -> Rect {
        guard let v, let x = v["x"]?.doubleValue, let y = v["y"]?.doubleValue, let w = v["w"]?.doubleValue,
              let h = v["h"]?.doubleValue else { throw LibretaError(.invalid, "conformance: rect") }
        return Rect(x: x, y: y, w: w, h: h)
    }

    static func placement(_ v: JSONValue?) throws -> HandwritingLayout.Placement {
        guard let v, let x = v["x"]?.doubleValue, let b = v["baseline"]?.doubleValue, let s = v["size"]?.doubleValue else {
            throw LibretaError(.invalid, "conformance: placement")
        }
        return HandwritingLayout.Placement(x: x, baseline: b, size: s)
    }

    static func boxes(_ input: JSONValue, text: String) throws -> [HandwritingLayout.CharBox] {
        if let g = input["grid"] {
            let advance = g["advance"]?.doubleValue ?? 6, height = g["height"]?.doubleValue ?? 12
            let x0 = g["x"]?.doubleValue ?? 0, y0 = g["y"]?.doubleValue ?? 0
            var out: [HandwritingLayout.CharBox] = []
            var row = 0, col = 0
            for (i, u) in text.utf16.enumerated() {
                if u == 0x0A { row += 1; col = 0; continue }
                out.append(.init(range: NSRange(location: i, length: 1),
                                 rect: Rect(x: x0 + Double(col) * advance, y: y0 + Double(row) * height, w: advance, h: height),
                                 isSpace: u == 0x20))
                col += 1
            }
            return out
        }
        return try (input["boxes"]?.arrayValue ?? []).map { b in
            guard let a = b.arrayValue, a.count == 7, let s = a[0].intValue, let e = a[1].intValue, let x = a[2].doubleValue,
                  let y = a[3].doubleValue, let w = a[4].doubleValue, let h = a[5].doubleValue, let sp = a[6].boolValue else {
                throw LibretaError(.invalid, "conformance: box")
            }
            return .init(range: NSRange(location: s, length: e - s), rect: Rect(x: x, y: y, w: w, h: h), isSpace: sp)
        }
    }

    // MARK: Outputs

    static func r2(_ v: Double) -> JSONValue { InkConformance.r2(v) }

    static func lineJSON(_ l: HandwritingLayout.Line) -> JSONValue {
        .object(["strokeIds": .array(l.strokeIds.map(JSONValue.string)),
                 "words": .array(l.words.map { .array($0.map(JSONValue.string)) }),
                 "bounds": InkConformance.rectJSON(l.bounds), "baseline": r2(l.baseline), "xHeight": r2(l.xHeight)])
    }

    static func placementJSON(_ p: HandwritingLayout.Placement) -> JSONValue {
        .object(["x": r2(p.x), "baseline": r2(p.baseline), "size": r2(p.size)])
    }

    static func gestureJSON(_ g: HandwritingLayout.Gesture?) -> JSONValue {
        switch g {
        case .none: return .null
        case .scratchOut(let r): return .object(["kind": .string("scratchOut"), "rect": InkConformance.rectJSON(r)])
        case .verticalBar(let x, let minY, let maxY):
            return .object(["kind": .string("verticalBar"), "x": r2(x), "minY": r2(minY), "maxY": r2(maxY)])
        }
    }
}

extension ConformanceTests {
    /// «Escritura a texto»: `conformance/handwriting/*.json`, numbers compared with the ink tolerance.
    @objc func testHandwritingCorpus() throws {
        let files = try fixtures(in: "handwriting")
        XCTAssertFalse(files.isEmpty, "no handwriting fixtures")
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
                    XCTFail("\(file.lastPathComponent) case #\(index) (\(fn)): \(error)")
                    out = .null
                }
                var o: [String: JSONValue] = ["fn": .string(fn), "out": out]
                if let name = c["name"] { o["name"] = name }
                outputs.append(.object(o))
            }
            let actual: JSONValue = .object(["results": .array(outputs)])
            let expectedURL = file.deletingPathExtension().appendingPathExtension("expected.json")
            if Self.recording {
                try (PrettyJSON.string(actual) + "\n").write(to: expectedURL, atomically: true, encoding: .utf8)
                continue
            }
            guard FileManager.default.fileExists(atPath: expectedURL.path) else {
                XCTFail("missing \(expectedURL.lastPathComponent): run LIBRETA_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests")
                continue
            }
            var failures: [String] = []
            InkConformance.compare(try load(expectedURL), actual, path: "$", into: &failures)
            for f in failures.prefix(20) { XCTFail("\(file.lastPathComponent): \(f)") }
        }
    }
}
