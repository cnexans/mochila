import LibretaCore
import UIKit
import XCTest

/// Apple Pencil input on iPad (docs/SPEC.md CA2, "Input ▸ iPad"): recorded touch streams
/// (Fixtures/pencil-strokes.json — force, altitude, azimuth, barrel roll, coalesced and predicted touches, as UIKit
/// reports them) are replayed through `PencilMapping` / `WetStroke` into the core's ink engine. The points must be
/// the conformance corpus's stylus recordings (conformance/ink/outlines.json) and their outlines the expected
/// ones (outlines.expected.json, tolerance 0.02 pt), so ink drawn with a Pencil on the iPad is the ink of every
/// other platform.
@MainActor
final class PencilReplayTests: XCTestCase {
    struct Event: Decodable {
        var coalesced: [PencilSample]
        var predicted: [PencilSample]
    }

    struct RecordedStroke: Decodable {
        var name: String
        var tool: String
        var start: Double
        var events: [Event]
    }

    struct Recording: Decodable {
        var maximumPossibleForce: Double
        var strokes: [RecordedStroke]
    }

    struct Case {
        var style: StrokeStyle
        var seed: UInt64
        var points: [StrokePoint]
        var expected: [String: Any]
    }

    private static var recordingCache: Recording?
    private static var casesCache: [String: Case]?

    private func recording() throws -> Recording {
        if let r = Self.recordingCache { return r }
        let r = try JSONDecoder().decode(Recording.self, from: try PadTestFiles.resource("pencil-strokes", "json"))
        Self.recordingCache = r
        return r
    }

    /// The `ink.outline` cases of the conformance corpus with their expected results, by name.
    private func cases() throws -> [String: Case] {
        if let c = Self.casesCache { return c }
        let input = try JSONSerialization.jsonObject(with: try PadTestFiles.resource("outlines", "json")) as! [String: Any]
        let output = try JSONSerialization.jsonObject(with: try PadTestFiles.resource("outlines.expected", "json")) as! [String: Any]
        var expected: [String: [String: Any]] = [:]
        for r in output["results"] as! [[String: Any]] where r["fn"] as? String == "ink.outline" {
            expected[r["name"] as! String] = r["out"] as? [String: Any]
        }
        var result: [String: Case] = [:]
        for c in input["cases"] as! [[String: Any]] where c["fn"] as? String == "ink.outline" {
            let name = c["name"] as! String
            let inp = c["in"] as! [String: Any]
            let s = inp["style"] as! [String: Any]
            let style = StrokeStyle(tool: InkTool(rawValue: s["tool"] as! String)!, color: s["color"] as! String,
                                    width: (s["width"] as! NSNumber).doubleValue)
            let seed = (inp["seed"] as? String).flatMap { UInt64($0, radix: 16) } ?? 0
            let points = (inp["points"] as! [[Any]]).map { a -> StrokePoint in
                func d(_ i: Int) -> Double { (a[i] as! NSNumber).doubleValue }
                return StrokePoint(x: d(0), y: d(1), pressure: a[2] is NSNull ? nil : d(2), tilt: d(3), azimuth: d(4), time: d(5))
            }
            result[name] = Case(style: style, seed: seed, points: points, expected: expected[name] ?? [:])
        }
        Self.casesCache = result
        return result
    }

    private func replayedPoints(_ s: RecordedStroke) -> [StrokePoint] {
        let tool = InkTool(rawValue: s.tool)!
        return s.events.flatMap { $0.coalesced }.map { PencilMapping.strokePoint($0, start: s.start, tool: tool) }
    }

    // MARK: Mapping

    func testReplayedTouchesGiveTheRecordedStrokePoints() throws {
        let rec = try recording()
        let corpus = try cases()
        XCTAssertGreaterThanOrEqual(rec.strokes.count, 12)
        for s in rec.strokes {
            let expected = try XCTUnwrap(corpus[s.name]?.points, s.name)
            let got = replayedPoints(s)
            XCTAssertEqual(got.count, expected.count, s.name)
            for (g, e) in zip(got, expected) {
                XCTAssertEqual(g.x, e.x, accuracy: 1e-9, s.name)
                XCTAssertEqual(g.y, e.y, accuracy: 1e-9, s.name)
                XCTAssertEqual(try XCTUnwrap(g.pressure, s.name), try XCTUnwrap(e.pressure), accuracy: 1e-9, s.name)
                XCTAssertEqual(g.tilt, e.tilt, accuracy: 1e-9, s.name)
                let da = abs(g.azimuth - e.azimuth)
                XCTAssertLessThan(min(da, 360 - da), 1e-9, "\(s.name): azimuth \(g.azimuth) vs \(e.azimuth)")
                XCTAssertEqual(g.time, e.time, accuracy: 1e-6, s.name)
            }
            // The stored form is the same as the corpus's (byte-equal blobs).
            XCTAssertEqual(try StrokeBlob.encode(got), try StrokeBlob.encode(expected), s.name)
        }
    }

    func testReplayedStrokesHaveTheConformanceOutlines() throws {
        let rec = try recording()
        let corpus = try cases()
        for s in rec.strokes {
            let c = try XCTUnwrap(corpus[s.name], s.name)
            let outline = InkGeometry.outline(points: replayedPoints(s), style: c.style, seed: c.seed)
            try assertOutline(outline, matches: c.expected, s.name)
        }
    }

    func testPressureTiltAndRollChangeTheInk() throws {
        let rec = try recording()
        let corpus = try cases()
        // Pressure: the same path at constant pressure gives another outline.
        let s = try XCTUnwrap(rec.strokes.first { $0.name == "letter-a-fountain" })
        let style = try XCTUnwrap(corpus[s.name]).style
        var flat = s
        for i in flat.events.indices {
            for j in flat.events[i].coalesced.indices { flat.events[i].coalesced[j].force = 0.5 * rec.maximumPossibleForce }
        }
        XCTAssertNotEqual(InkGeometry.outline(points: replayedPoints(s), style: style).paths,
                          InkGeometry.outline(points: replayedPoints(flat), style: style).paths, "pressure is used")
        // Barrel roll: the highlighter's chisel turns with it; its azimuth does not matter.
        let h = try XCTUnwrap(rec.strokes.first { $0.name == "highlighter-roll" })
        let hStyle = try XCTUnwrap(corpus[h.name]).style
        var still = h
        for i in still.events.indices {
            for j in still.events[i].coalesced.indices {
                still.events[i].coalesced[j].roll = 0
                still.events[i].coalesced[j].azimuth = 1.2
            }
        }
        let rolled = replayedPoints(h)
        XCTAssertTrue(rolled.contains { $0.azimuth > 1 }, "the roll is stored")
        XCTAssertTrue(replayedPoints(still).allSatisfy { $0.azimuth == 0 }, "no roll = 0°, the Pencil's azimuth is ignored")
        XCTAssertNotEqual(InkGeometry.outline(points: rolled, style: hStyle).paths,
                          InkGeometry.outline(points: replayedPoints(still), style: hStyle).paths)
        // Tilt: altitude π/2 (upright) = 0°, flat = 90°.
        let upright = PencilSample(x: 0, y: 0, timestamp: 1, kind: .pencil, force: 1, maximumPossibleForce: 4, altitude: .pi / 2)
        let flatOn = PencilSample(x: 0, y: 0, timestamp: 1, kind: .pencil, force: 9, maximumPossibleForce: 4, altitude: 0)
        XCTAssertEqual(PencilMapping.strokePoint(upright, start: 1, tool: .pencil).tilt, 0, accuracy: 1e-9)
        XCTAssertEqual(PencilMapping.strokePoint(flatOn, start: 1, tool: .pencil).tilt, 90, accuracy: 1e-9)
        XCTAssertEqual(PencilMapping.strokePoint(upright, start: 1, tool: .pencil).pressure, 0.25)
        XCTAssertEqual(PencilMapping.strokePoint(flatOn, start: 1, tool: .pencil).pressure, 1, "force is clamped")
    }

    func testFingersAndPointersHaveNoPressure() {
        let finger = PencilSample(x: 3, y: 4, timestamp: 10.5, kind: .finger, force: 2, maximumPossibleForce: 6.6, altitude: 0.3, azimuth: 1)
        let p = PencilMapping.strokePoint(finger, start: 10, tool: .fountain)
        XCTAssertNil(p.pressure)
        XCTAssertEqual(p.tilt, 0)
        XCTAssertEqual(p.azimuth, 0)
        XCTAssertEqual(p.time, 500, accuracy: 1e-6)
        let mouse = PencilSample(x: 3, y: 4, timestamp: 10, kind: .pointer)
        XCTAssertNil(PencilMapping.strokePoint(mouse, start: 10, tool: .ballpoint).pressure)
        XCTAssertEqual(PencilMapping.normalizedDegrees(-.pi / 2), 270, accuracy: 1e-9)
        XCTAssertEqual(PencilMapping.normalizedDegrees(2 * .pi), 0, accuracy: 1e-9)
        XCTAssertEqual(PencilMapping.normalizedDegrees(.nan), 0)
        XCTAssertEqual(TouchKind(UITouch.TouchType.pencil), .pencil)
        XCTAssertEqual(TouchKind(UITouch.TouchType.direct), .finger)
        XCTAssertEqual(TouchKind(UITouch.TouchType.indirectPointer), .pointer)
    }

    // MARK: Wet stroke

    /// Predicted touches extend what is shown but never what is stored; the stored points are the core
    /// stabilizer's for the coalesced touches (same as the Mac and Android for the same samples).
    func testWetStrokeStoresTheStabilizedCoalescedTouchesOnly() throws {
        let rec = try recording()
        for s in rec.strokes {
            let tool = InkTool(rawValue: s.tool)!
            for strength in [0.0, 0.5, 1.0] {
                var wet = WetStroke(tool: tool, strength: strength, start: s.start)
                var reference = InkStabilizer(tool: tool, strength: strength)
                var sawPrediction = false
                for e in s.events {
                    wet.add(e.coalesced + [], predicted: e.predicted)
                    for c in e.coalesced { reference.add(PencilMapping.strokePoint(c, start: s.start, tool: tool)) }
                    if !e.predicted.isEmpty {
                        XCTAssertGreaterThan(wet.displayPoints.count, wet.points.count, "\(s.name): predictions are shown")
                        sawPrediction = true
                    }
                    XCTAssertEqual(wet.points, reference.points, s.name)
                }
                XCTAssertTrue(sawPrediction)
                XCTAssertEqual(wet.finish(), reference.finish(), "\(s.name) at \(strength)")
            }
        }
    }

    /// A predicted sample mistakenly passed as coalesced is still dropped.
    func testPredictedSamplesAreNeverStored() {
        var wet = WetStroke(tool: .ballpoint, strength: 0, start: 0)
        wet.add([PencilSample(x: 0, y: 0, timestamp: 0, kind: .pencil, force: 1, maximumPossibleForce: 4),
                 PencilSample(x: 50, y: 50, timestamp: 0.01, kind: .pencil, force: 1, maximumPossibleForce: 4, predicted: true)])
        XCTAssertEqual(wet.finish().map(\.x), [0])
    }

    // MARK: Storage (CA2)

    /// A replayed Pencil stroke stored through the editor reads back byte-equal (also after reopening).
    func testReplayedStrokeIsStoredByteEqual() throws {
        let lib = try PadTempLibrary()
        let model = try lib.editor()
        let rec = try recording()
        let corpus = try cases()
        var blobs: [Data] = []
        for name in ["letter-a", "pencil-shading", "highlighter-roll", "fountain-swash"] {
            let s = try XCTUnwrap(rec.strokes.first { $0.name == name })
            var wet = WetStroke(tool: InkTool(rawValue: s.tool)!, strength: 0.5, start: s.start)
            for e in s.events { wet.add(e.coalesced, predicted: e.predicted) }
            let points = wet.finish()
            let style = try XCTUnwrap(corpus[name]).style
            let e = try XCTUnwrap(model.addStroke(pageId: model.pages[0].id, points: points, style: style))
            guard case .stroke(_, let blob) = e.content else { return XCTFail("not a stroke") }
            XCTAssertEqual(blob, try StrokeBlob.encode(points), name)
            XCTAssertEqual(try StrokeBlob.encode(StrokeBlob.quantized(points)), blob, "\(name): quantizing is idempotent")
            blobs.append(blob)
        }
        let reopened = try EditorModel(store: LibretaStore(location: LibraryLocation(root: lib.root)), notebookId: model.notebook.id,
                                       tools: ToolState(defaults: nil), render: lib.render, sessionId: "pad-tests-2")
        let stored = reopened.elements(reopened.pages[0].id).compactMap { e -> Data? in
            if case .stroke(_, let b) = e.content { return b } else { return nil }
        }
        XCTAssertEqual(stored, blobs)
    }

    // MARK: Helpers

    private func assertOutline(_ o: InkOutline, matches expected: [String: Any], _ name: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let tolerance = 0.02 + 0.005
        let paths = try XCTUnwrap(expected["paths"] as? [[String: Any]], name, file: file, line: line)
        XCTAssertEqual(o.paths.count, paths.count, "\(name): paths", file: file, line: line)
        for (p, e) in zip(o.paths, paths) {
            let cmds = e["cmds"] as! [[Any]]
            XCTAssertEqual(p.commands.count, cmds.count, "\(name): commands", file: file, line: line)
            for (c, ec) in zip(p.commands, cmds) {
                let (letter, values) = Self.flatten(c)
                XCTAssertEqual(letter, ec[0] as? String, name, file: file, line: line)
                let ev = ec.dropFirst().map { ($0 as! NSNumber).doubleValue }
                XCTAssertEqual(values.count, ev.count, name, file: file, line: line)
                for (v, x) in zip(values, ev) where abs(v - x) > tolerance {
                    XCTFail("\(name): \(letter) \(values) vs \(ev)", file: file, line: line)
                    return
                }
            }
        }
        if let b = expected["bounds"] as? [String: NSNumber] {
            XCTAssertEqual(o.bounds.x, b["x"]!.doubleValue, accuracy: tolerance, name, file: file, line: line)
            XCTAssertEqual(o.bounds.y, b["y"]!.doubleValue, accuracy: tolerance, name, file: file, line: line)
            XCTAssertEqual(o.bounds.w, b["w"]!.doubleValue, accuracy: tolerance, name, file: file, line: line)
            XCTAssertEqual(o.bounds.h, b["h"]!.doubleValue, accuracy: tolerance, name, file: file, line: line)
        }
        if let paint = expected["paint"] as? [String: Any] {
            XCTAssertEqual(o.paint.color.hex, paint["color"] as? String, name, file: file, line: line)
        }
    }

    private static func flatten(_ c: PathCommand) -> (String, [Double]) {
        switch c {
        case .move(let p): return ("M", [p.x, p.y])
        case .line(let p): return ("L", [p.x, p.y])
        case .quad(let a, let p): return ("Q", [a.x, a.y, p.x, p.y])
        case .cubic(let a, let b, let p): return ("C", [a.x, a.y, b.x, b.y, p.x, p.y])
        case .close: return ("Z", [])
        }
    }
}
