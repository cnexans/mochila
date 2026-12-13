import XCTest
import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Conformance hook of the Ink part of the core (owned by it): pure functions named `ink.*`, `eraser.*`, `lasso.*`,
/// `shape.*`. Their fixtures live in `conformance/ink/` (run by `ConformanceTests.testInkCorpus`); outputs are
/// rounded by the functions (geometry to 0.01 pt, pressure/opacity/alpha to 0.0001) and compared with a tolerance
/// of 0.02 on every number (docs/SPEC.md "Ink"). Return nil for names it does not handle.
enum InkConformance {
    static let tolerance = 0.02

    static func run(_ fn: String, _ input: JSONValue, root: URL) throws -> JSONValue? {
        switch fn {
        case "ink.outline":
            let style = try StrokeStyle(json: input["style"])
            let pts = try StoragePure.points(input["points"])
            let outline = InkGeometry.outline(points: pts, style: style, seed: try seed(input["seed"]))
            guard let probes = input["probes"]?.arrayValue else { return outlineJSON(outline) }
            // Grain alpha (pencil: with the local pressure) at page points.
            guard case .object(var o) = outlineJSON(outline) else { return .null }
            let texture = outline.paint.grain ?? GrainTexture(seed: 0, scale: 1, strength: 0)
            o["alpha"] = .array(try probes.map { .number(round4(InkGeometry.grainAlpha(x: try point($0).x, y: try point($0).y, texture: texture))) })
            return .object(o)
        case "ink.budget":
            // The render budget (review round 4): the whole stroke's cost and the step it is drawn with.
            let style = try StrokeStyle(json: input["style"])
            let pts = try StoragePure.points(input["points"])
            let tapered = InkGeometry.taperedPressures(pts, style: style)
            let whole = InkGeometry.outline(points: pts, style: style)
            let (_, builder, step) = InkGeometry.budgetedOutline(tapered, style: style)
            var full = OutlineBuilder(samples: InkGeometry.outlineSamples(InkGeometry.densify(tapered, roll: style.tool == .highlighter), style: style),
                                      chisel: style.tool == .highlighter)
            full.build()
            return .object(["step": .int(step), "wholeCommands": .int(full.commands.count),
                            "commands": .int(builder.commands.count),
                            "cost": .number(InkGeometry.outlineCost(full.commands, bounds: full.bounds.rect).rounded()),
                            "budgetedCost": .number(InkGeometry.outlineCost(builder.commands, bounds: builder.bounds.rect).rounded()),
                            "outlineCommands": .int(whole.paths.map(\.commands.count).reduce(0, +))])
        case "ink.profile":
            let tool = try tool(input)
            let p = InkGeometry.profile(for: tool)
            return .object(["thinning": .number(p.thinning), "smoothing": .number(p.smoothing),
                            "streamline": .number(p.streamline), "taperStart": .number(p.taperStart),
                            "taperEnd": .number(p.taperEnd), "roundCaps": .bool(p.roundCaps),
                            "minWidthFactor": .number(p.minWidthFactor), "maxWidthFactor": .number(p.maxWidthFactor),
                            "widthPresets": .array(InkGeometry.widthPresets(for: tool).map(JSONValue.number)),
                            "smoothingPasses": .int(InkSmoothing.passes(for: tool))])
        case "ink.storedColor":
            guard let c = RGBAColor(hex: try StoragePure.str(input, "color")) else { throw LibretaError(.invalid, "color") }
            return .string(InkGeometry.storedColor(c, for: try tool(input)))
        case "ink.smooth":
            return pointsJSON(InkSmoothing.smooth(try StoragePure.points(input["points"]), tool: try tool(input)))
        case "ink.straightLine":
            return pointsJSON(InkSmoothing.straightLine(try StoragePure.points(input["points"])))
        case "ink.stabilize":
            var st = InkStabilizer(tool: try tool(input), strength: input["strength"]?.doubleValue ?? 0.5)
            var changed: [JSONValue] = []
            var live: [JSONValue] = []
            for p in try StoragePure.points(input["points"]) {
                changed.append(.int(st.add(p)))
                live.append(.int(st.points.count))
            }
            let wet = st.points
            let final = st.finish()
            return .object(["changed": .array(changed), "counts": .array(live), "wet": pointsJSON(wet), "final": pointsJSON(final)])
        case "ink.grain":
            let t = input["texture"] ?? .null
            let texture = GrainTexture(seed: try seed(t["seed"]), scale: t["scale"]?.doubleValue ?? 1,
                                       strength: t["strength"]?.doubleValue ?? 0)
            return .array(try (input["samples"]?.arrayValue ?? []).map { s in
                guard let a = s.arrayValue, a.count == 2, let x = a[0].doubleValue, let y = a[1].doubleValue else {
                    throw LibretaError(.invalid, "conformance: bad sample")
                }
                return .number(round4(InkGeometry.grainAlpha(x: x, y: y, texture: texture)))
            })
        case "ink.hitTest":
            let e = try element(input["element"])
            return .array(try (input["points"]?.arrayValue ?? []).map { p in
                .bool(try InkGeometry.hitTest(e, point: try point(p), tolerance: input["tolerance"]?.doubleValue ?? 0))
            })
        case "ink.seed":
            return .string(hex(InkGeometry.seed(forElementId: try StoragePure.str(input, "id"))))
        case "ink.grainSeed":
            return .string(hex(InkGeometry.grainSeed(of: try element(input["element"]))))
        case "eraser.erase":
            let mode = EraserMode(rawValue: try StoragePure.str(input, "mode"))
            guard let mode else { throw LibretaError(.invalid, "conformance: mode") }
            let r = try Eraser.erase(path: try pointList(input["path"]), radius: input["radius"]?.doubleValue ?? 0, mode: mode,
                                     elements: try elements(input["elements"]))
            return .object(["removedIds": .array(r.removedIds.map(JSONValue.string)),
                            "splits": .array(try r.splits.map { s in
                                .object(["id": .string(s.id), "pieces": .array(try s.pieces.map { try pointsJSON($0.strokePoints() ?? []) })])
                            }),
                            "pieceCount": .int(r.pieces.count),
                            "pieceGrains": .array(r.pieces.map { p -> JSONValue in
                                if case .stroke(let st, _) = p, let g = st.grain { return .string(hex(g)) }
                                return .null
                            })])
        case "eraser.split":
            let pieces = Eraser.split(points: try StoragePure.points(input["points"]), style: try StrokeStyle(json: input["style"]),
                                      path: try pointList(input["path"]), radius: input["radius"]?.doubleValue ?? 0)
            return .array(pieces.map(pointsJSON))
        case "eraser.pieceAlpha":
            // Drawn alpha (paint opacity × grain alpha, seed 0) at each probe, for the whole stroke and for the piece
            // whose samples come nearest the probe after a precise erase: the pieces must draw what the stroke drew.
            let style = try StrokeStyle(json: input["style"])
            let pts = try StoragePure.points(input["points"])
            let pieces = Eraser.split(points: pts, style: style, path: try pointList(input["path"]), radius: input["radius"]?.doubleValue ?? 0)
            func alpha(_ o: InkOutline, _ p: Point) -> Double {
                o.paint.opacity * (o.paint.grain.map { InkGeometry.grainAlpha(x: p.x, y: p.y, texture: $0) } ?? 1)
            }
            let whole = InkGeometry.outline(points: pts, style: style, seed: 0)
            let outlines = pieces.map { InkGeometry.outline(points: $0, style: style, seed: 0) }
            return .array(try (input["probes"]?.arrayValue ?? []).map { v in
                let p = try point(v)
                var best = -1, bestD = Double.infinity
                for (i, piece) in pieces.enumerated() {
                    for q in piece {
                        let d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
                        if d < bestD { bestD = d; best = i }
                    }
                }
                return .object(["whole": .number(round4(alpha(whole, p))), "piece": .int(best),
                                "pieceAlpha": best >= 0 ? .number(round4(alpha(outlines[best], p))) : .null])
            })
        case "lasso.select":
            let filter = input["filter"]?.arrayValue.map { LassoFilter(names: $0.compactMap(\.stringValue)) } ?? .all
            return .array(try Lasso.select(polygon: try pointList(input["polygon"]), elements: try elements(input["elements"]),
                                           filter: filter).map(JSONValue.string))
        case "lasso.tap":
            let id = try Lasso.tapTarget(point: try point(input["point"] ?? .null), elements: try elements(input["elements"]),
                                         tolerance: input["tolerance"]?.doubleValue ?? 0,
                                         includeStrokes: input["includeStrokes"]?.boolValue ?? false)
            return id.map(JSONValue.string) ?? .null
        case "lasso.selectionBounds":
            return Lasso.selectionBounds(try elements(input["elements"])).map(rectJSON) ?? .null
        case "lasso.transform":
            let t: LibretaCore.AffineTransform
            if let g = input["gesture"] {
                t = Lasso.gestureTransform(pivot: try point(g["pivot"] ?? .null), sx: g["sx"]?.doubleValue ?? 1,
                                           sy: g["sy"]?.doubleValue ?? 1, degrees: g["degrees"]?.doubleValue ?? 0,
                                           dx: g["dx"]?.doubleValue ?? 0, dy: g["dy"]?.doubleValue ?? 0)
            } else {
                t = try transform(input["transform"])
            }
            return .array(try Lasso.transform(try elements(input["elements"]), by: t,
                                              scaleWidths: input["scaleWidths"]?.boolValue ?? true).map(elementJSON))
        case "lasso.recolor":
            return .array(try Lasso.recolor(try elements(input["elements"]), color: try StoragePure.str(input, "color")).map(elementJSON))
        case "lasso.rewidth":
            return .array(try Lasso.rewidth(try elements(input["elements"]), width: input["width"]?.doubleValue ?? 1).map(elementJSON))
        case "lasso.duplicate":
            return .array(try Lasso.duplicate(try elements(input["elements"]), dx: input["dx"]?.doubleValue ?? 0,
                                              dy: input["dy"]?.doubleValue ?? 0).map(contentJSON))
        case "lasso.pasteboard":
            if let text = input["text"]?.stringValue {
                return .array(try Lasso.contents(fromPasteboard: Data(text.utf8)).map(contentJSON))
            }
            let data = Lasso.pasteboardData(try elements(input["elements"]))
            let back = try Lasso.contents(fromPasteboard: data)
            return .object(["text": .string(String(decoding: data, as: UTF8.self)), "roundTrip": .array(try back.map(contentJSON))])
        case "shape.fit":
            var th = ShapeThresholds.default
            if let t = input["thresholds"] {
                th = ShapeThresholds(holdMs: t["holdMs"]?.doubleValue ?? th.holdMs,
                                     maxRelativeError: t["maxRelativeError"]?.doubleValue ?? th.maxRelativeError,
                                     closeGap: t["closeGap"]?.doubleValue ?? th.closeGap,
                                     holdRadius: t["holdRadius"]?.doubleValue ?? th.holdRadius,
                                     minSize: t["minSize"]?.doubleValue ?? th.minSize)
            }
            guard let fit = ShapeFitter.fit(try StoragePure.points(input["points"]), thresholds: th) else { return .null }
            return .object(["kind": .string(fit.kind.rawValue), "params": rounded(fit.params), "points": pointsJSON(fit.points)])
        case "shape.points":
            guard let kind = ShapeKind(rawValue: try StoragePure.str(input, "kind")) else { throw LibretaError(.invalid, "kind") }
            return pointsJSON(ShapeFitter.points(for: kind, params: input["params"] ?? .null))
        case "shape.hold":
            return .bool(ShapeFitter.holdDetected(try StoragePure.points(input["points"]), now: input["now"]?.doubleValue ?? 0))
        case "shape.transform":
            let shape = StrokeShape(kind: try StoragePure.str(input, "kind"), params: input["params"] ?? .null)
            guard let out = ShapeFitter.transformed(shape, by: try transform(input["transform"])) else { return .null }
            return .object(["kind": .string(out.kind), "params": rounded(out.params)])
        default:
            return nil
        }
    }

    // MARK: Input helpers

    static func tool(_ input: JSONValue) throws -> InkTool {
        guard let t = InkTool(rawValue: try StoragePure.str(input, "tool")) else { throw LibretaError(.invalid, "conformance: tool") }
        return t
    }

    /// Seeds are written as 16 hex digits (they do not fit a JSON number exactly); numbers are accepted for small ones.
    static func seed(_ v: JSONValue?) throws -> UInt64 {
        if let s = v?.stringValue {
            guard let n = UInt64(s, radix: 16) else { throw LibretaError(.invalid, "conformance: seed") }
            return n
        }
        return UInt64(v?.intValue ?? 0)
    }

    static func hex(_ v: UInt64) -> String {
        let s = String(v, radix: 16)
        return String(repeating: "0", count: max(0, 16 - s.count)) + s
    }

    static func point(_ v: JSONValue) throws -> Point {
        guard let a = v.arrayValue, a.count >= 2, let x = a[0].doubleValue, let y = a[1].doubleValue else {
            throw LibretaError(.invalid, "conformance: bad point")
        }
        return Point(x, y)
    }

    static func pointList(_ v: JSONValue?) throws -> [Point] { try (v?.arrayValue ?? []).map(point) }

    static func transform(_ v: JSONValue?) throws -> LibretaCore.AffineTransform {
        guard let v else { throw LibretaError(.invalid, "conformance: transform") }
        func n(_ k: String, _ d: Double) -> Double { v[k]?.doubleValue ?? d }
        return LibretaCore.AffineTransform(a: n("a", 1), b: n("b", 0), c: n("c", 0), d: n("d", 1), tx: n("tx", 0), ty: n("ty", 0))
    }

    /// An element `{id, kind, data, points?}` (strokes from points, encoded to LBS1), on page `pg`.
    static func element(_ v: JSONValue?) throws -> Element {
        guard let v, let id = v["id"]?.stringValue, let kindName = v["kind"]?.stringValue,
              let kind = ElementKind(rawValue: kindName) else { throw LibretaError(.invalid, "conformance: element") }
        var blob: Data?
        if kind == .stroke { blob = try StrokeBlob.encode(try StoragePure.points(v["points"])) }
        let content = try ElementContent(kind: kind, data: v["data"], strokeBlob: blob)
        return Element(id: id, pageId: "pg", zKey: "a0", content: content, bounds: try content.bounds(), createdAt: 0, updatedAt: 0)
    }

    static func elements(_ v: JSONValue?) throws -> [Element] { try (v?.arrayValue ?? []).map { try element($0) } }

    // MARK: Output helpers (rounded)

    static func round4(_ v: Double) -> Double {
        guard v.isFinite else { return v }
        let r = (abs(v) * 10000 + 0.5).rounded(.down) / 10000
        return v < 0 ? -r : r
    }

    static func r2(_ v: Double) -> JSONValue { .number(InkMath.round2(v)) }

    static func rectJSON(_ r: Rect) -> JSONValue {
        .object(["x": r2(r.x), "y": r2(r.y), "w": r2(r.w), "h": r2(r.h)])
    }

    static func pointsJSON(_ pts: [StrokePoint]) -> JSONValue {
        .array(pts.map { p in
            .array([r2(p.x), r2(p.y), p.pressure.map { .number(round4($0)) } ?? .null, r2(p.tilt), r2(p.azimuth), r2(p.time)])
        })
    }

    /// Every number of a JSON value rounded to 0.01.
    static func rounded(_ v: JSONValue) -> JSONValue {
        switch v {
        case .number(let n): return r2(n)
        case .array(let a): return .array(a.map(rounded))
        case .object(let o): return .object(o.mapValues(rounded))
        default: return v
        }
    }

    static func outlineJSON(_ o: InkOutline) -> JSONValue {
        var paint: [String: JSONValue] = ["color": .string(o.paint.color.hex), "opacity": .number(round4(o.paint.opacity)),
                                          "blend": .string(o.paint.blend.rawValue)]
        if let g = o.paint.grain {
            var grain: [String: JSONValue] = ["seed": .string(hex(g.seed)), "scale": .number(round4(g.scale)),
                                              "strength": .number(round4(g.strength))]
            if let p = g.pressure { grain["pressureSamples"] = .int(p.xs.count) }
            paint["grain"] = .object(grain)
        }
        return .object(["layer": .string(o.layer.rawValue), "paint": .object(paint), "bounds": rectJSON(o.bounds),
                        "paths": .array(o.paths.map(pathJSON))])
    }

    static func pathJSON(_ p: VectorPath) -> JSONValue {
        .object(["fill": .string(p.fillRule.rawValue), "cmds": .array(p.commands.map { c -> JSONValue in
            switch c {
            case .move(let q): return .array([.string("M"), r2(q.x), r2(q.y)])
            case .line(let q): return .array([.string("L"), r2(q.x), r2(q.y)])
            case .quad(let c1, let q): return .array([.string("Q"), r2(c1.x), r2(c1.y), r2(q.x), r2(q.y)])
            case .cubic(let c1, let c2, let q):
                return .array([.string("C"), r2(c1.x), r2(c1.y), r2(c2.x), r2(c2.y), r2(q.x), r2(q.y)])
            case .close: return .array([.string("Z")])
            }
        })])
    }

    static func contentJSON(_ c: ElementContent) throws -> JSONValue {
        var o: [String: JSONValue] = ["kind": .string(c.kind.rawValue), "data": rounded(c.dataJSON)]
        if let pts = try c.strokePoints() { o["points"] = pointsJSON(pts) }
        o["bounds"] = rectJSON(try c.bounds())
        return .object(o)
    }

    static func elementJSON(_ e: Element) throws -> JSONValue {
        guard case .object(var o) = try contentJSON(e.content) else { return .null }
        o["id"] = .string(e.id)
        o["bounds"] = rectJSON(e.bounds)
        return .object(o)
    }

    // MARK: Comparison with tolerance

    /// Structural comparison; numbers may differ by `tolerance` (strings, bools, nulls and shapes must match).
    static func compare(_ e: JSONValue, _ a: JSONValue, path: String, into out: inout [String]) {
        switch (e, a) {
        case (.object(let eo), .object(let ao)):
            for k in Set(eo.keys).union(ao.keys).sorted() {
                guard let ev = eo[k] else { out.append("\(path).\(k): unexpected key"); continue }
                guard let av = ao[k] else { out.append("\(path).\(k): missing"); continue }
                compare(ev, av, path: "\(path).\(k)", into: &out)
            }
        case (.array(let ea), .array(let aa)):
            if ea.count != aa.count { out.append("\(path): \(ea.count) items expected, got \(aa.count)") }
            for i in 0..<min(ea.count, aa.count) { compare(ea[i], aa[i], path: "\(path)[\(i)]", into: &out) }
        case (.number(let en), .number(let an)):
            if !(abs(en - an) <= tolerance + 1e-9) { out.append("\(path): expected \(en), got \(an)") }
        default:
            if e != a { out.append("\(path): expected \(e), got \(a)") }
        }
    }
}

extension ConformanceTests {
    /// The Ink corpus: `conformance/ink/*.json` (cases like `pure/`), numbers compared with a 0.02 tolerance.
    /// Recording (`LIBRETA_CONFORMANCE_RECORD=1`) also writes the synthesized stroke inputs when they are missing.
    @objc func testInkCorpus() throws {
        let dir = Self.root.appendingPathComponent("ink", isDirectory: true)
        if Self.recording { try InkFixtureSynth.generateIfMissing(dir: dir) }
        let files = try fixtures(in: "ink")
        XCTAssertFalse(files.isEmpty, "no ink fixtures in \(dir.path)")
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
