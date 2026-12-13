import XCTest
import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// «Escritura a texto» in the core (`HandwritingLayout` + the two `OperationLog` edits): behavior on the Hershey
/// handwriting fixtures (`conformance/handwriting/files/hershey.json`). Exact outputs are pinned by
/// `conformance/handwriting/` and `conformance/scenarios/handwriting.json`; these tests state the intent.
final class HandwritingTests: LibretaTestCase {
    struct Phrase {
        var text: String
        var xHeight: Double
        var baseline: Double
        var left: Double
        var strokes: [[StrokePoint]]
    }

    static func phrases() throws -> [Phrase] {
        let url = ConformanceTests.root.appendingPathComponent("handwriting/files/hershey.json")
        let json = try JSONValue.parse(Data(contentsOf: url))
        return try (json["phrases"]?.arrayValue ?? []).map { p in
            Phrase(text: p["text"]?.stringValue ?? "", xHeight: p["xHeight"]?.doubleValue ?? 0,
                   baseline: p["baseline"]?.doubleValue ?? 0, left: p["left"]?.doubleValue ?? 0,
                   strokes: try (p["strokes"]?.arrayValue ?? []).map { try StoragePure.points($0["points"]) })
        }
    }

    private var next = 0

    private func element(_ pts: [StrokePoint], tool: InkTool = .ballpoint) throws -> Element {
        next += 1
        let content = try ElementContent.stroke(StrokeStyle(tool: tool, color: "#1C1C1EFF", width: 1.4), points: pts)
        return Element(id: String(format: "s%03d", next), pageId: "p", zKey: "a0", content: content,
                       bounds: try content.bounds(), createdAt: 0, updatedAt: 0)
    }

    private func write(_ p: Phrase, dy: Double = 0) throws -> [Element] {
        try p.strokes.map { pts in try element(pts.map { var q = $0; q.y += dy; return q }) }
    }

    func testGroupingFindsLinesAndWordsInReadingOrder() throws {
        let phrases = try Self.phrases()
        // «ecuación…» first in time but lower on the page.
        let lines = HandwritingLayout.lines(try write(phrases[1], dy: 60) + write(phrases[0]))
        XCTAssertEqual(lines.count, 2)
        XCTAssertLessThan(lines[0].baseline, lines[1].baseline, "top to bottom")
        XCTAssertEqual(lines[0].words.count, 2, "hola · mundo")
        XCTAssertEqual(lines[1].words.count, 4, "ecuación · de · segundo · grado")
        XCTAssertEqual(lines[0].baseline, phrases[0].baseline, accuracy: 1.5)
        XCTAssertEqual(lines[0].xHeight, phrases[0].xHeight, accuracy: 1.5)
        XCTAssertEqual(lines[1].baseline, phrases[1].baseline + 60, accuracy: 1.5)
        // Each phrase alone: one line at its left edge, the size from its x-height.
        let paper = PaperSpec(template: .blank, color: .white, size: .a4)
        for p in phrases {
            let els = try write(p)
            let l = HandwritingLayout.lines(els)
            XCTAssertEqual(l.count, 1, p.text)
            let place = try XCTUnwrap(HandwritingLayout.placement(l, paper: paper))
            XCTAssertEqual(place.x, p.left, accuracy: 3, p.text)
            XCTAssertEqual(place.size, HandwritingLayout.fontSize(xHeight: p.xHeight), p.text)
            // Input order never matters.
            XCTAssertEqual(HandwritingLayout.lines(els.reversed()), l, p.text)
        }
        XCTAssertTrue(HandwritingLayout.lines([try element(phrases[0].strokes[0], tool: .highlighter)]).isEmpty)
    }

    func testRuledPaperSnapsTheBaseline() {
        let paper = PaperSpec(template: .ruledMedium, color: .white, size: .a4)
        let rules = PaperGeometry.layout(for: paper).lines.filter { $0.role == .rule }.map(\.from.y)
        XCTAssertEqual(HandwritingLayout.snappedBaseline(rules[5] + 3, paper: paper), rules[5])
        XCTAssertEqual(HandwritingLayout.snappedBaseline(rules[5] - 9, paper: paper), rules[5], "between two rules: the closer")
        XCTAssertEqual(HandwritingLayout.snappedBaseline(10, paper: paper), 10, "above the ruled area: unchanged")
        XCTAssertEqual(HandwritingLayout.snappedBaseline(rules[5] + 3, paper: PaperSpec(template: .blank, color: .white, size: .a4)),
                       rules[5] + 3)
    }

    func testWritingAPhraseNeverStartsANewRegion() throws {
        for p in try Self.phrases() {
            let els = try write(p)
            for k in 1..<els.count {
                let pending = Array(els[0..<k])
                let last = try XCTUnwrap(HandwritingLayout.lines(pending).max { $0.baseline < $1.baseline })
                let b = pending.dropFirst().reduce(pending[0].bounds) { $0.union($1.bounds) }
                let start = p.strokes[k][0]
                XCTAssertFalse(HandwritingLayout.startsNewRegion(pending: b, baseline: last.baseline, xHeight: last.xHeight,
                                                                 at: Point(start.x, start.y)), "«\(p.text)» stroke \(k)")
            }
            let l = HandwritingLayout.lines(els)[0]
            XCTAssertTrue(HandwritingLayout.startsNewRegion(pending: l.bounds, baseline: l.baseline, xHeight: l.xHeight,
                                                            at: Point(p.left, p.baseline + 3 * p.xHeight)), "next line")
        }
    }

    func testHandwritingIsNeverAGestureButAScribbleIs() throws {
        for p in try Self.phrases() {
            for s in p.strokes {
                if case .scratchOut = HandwritingLayout.gesture(s) { XCTFail("a stroke of «\(p.text)» taken for a scratch-out") }
            }
        }
        var zigzag: [StrokePoint] = []
        for k in 0...60 { zigzag.append(StrokePoint(x: (k / 10) % 2 == 0 ? 10 + Double(k % 10) * 4 : 50 - Double(k % 10) * 4, y: 10 + Double(k) / 5)) }
        guard case .scratchOut = HandwritingLayout.gesture(zigzag) else { return XCTFail("zigzag") }
        guard case .verticalBar = HandwritingLayout.gesture((0...20).map { StrokePoint(x: 50, y: 10 + Double($0)) }) else {
            return XCTFail("bar")
        }
    }

    /// Hostile ink (huge coordinates, long paths) is resampled and binned within fixed caps: no runaway memory.
    func testMetricsStayBoundedOnHugeInk() {
        let pts = (0..<2000).map { StrokePoint(x: $0 % 2 == 0 ? 0 : 900_000, y: Double($0) * 450) }
        let start = Date()
        let m = HandwritingLayout.metrics(pts)
        XCTAssertTrue(m.baseline.isFinite && m.xHeight >= 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testReplaceInkIsOneUndoStepAndKeepsTheZOrder() throws {
        let nb = try store.createNotebook(title: "Escritura", paper: PaperSpec(template: .ruledMedium, color: .black, size: .a4))
        let page = try XCTUnwrap(try store.pages(notebookId: nb.id).first)
        let phrase = try Self.phrases()[0]
        let log = try OperationLog(store: store, notebookId: nb.id, sessionId: "t")
        let below = try log.addElements([.text(TextData(frame: Rect(x: 0, y: 0, w: 50, h: 20), markdown: "abajo"))], pageId: page.id)
        let ink = try log.addElements(try phrase.strokes.map { try .stroke(StrokeStyle(tool: .ballpoint, color: "#F5F5F5FF", width: 1.4), points: $0) },
                                      pageId: page.id)
        let above = try log.addElements([.text(TextData(frame: Rect(x: 0, y: 30, w: 50, h: 20), markdown: "arriba"))], pageId: page.id)
        let before = try store.elements(pageId: page.id)

        let lines = HandwritingLayout.lines(ink)
        let inkBounds = ink.dropFirst().reduce(ink[0].bounds) { $0.union($1.bounds) }
        let place = HandwritingLayout.placement(lines, paper: page.paper, inkBounds: inkBounds)
        var data = HandwritingLayout.convertedText("hola mundo", placement: place, paper: page.paper)
        XCTAssertEqual(data.color, "#F5F5F5FF", "black paper: white text")
        XCTAssertEqual(data.mode, .plain)
        data.frame = HandwritingLayout.textFrame(place, inkBounds: inkBounds, paper: page.paper, textWidth: 80,
                                                 firstBaselineOffset: place.size * 0.9, keepInk: false)
        let text = try log.replaceInkWithText(ink.map(\.id), text: data, pageId: page.id)
        let after = try store.elements(pageId: page.id)
        XCTAssertEqual(after.map(\.id), [below[0].id, text.id, above[0].id], "the text takes the ink's place")

        try log.undo()
        XCTAssertEqual(try store.elements(pageId: page.id), before, "one undo restores the ink exactly")
        try log.redo()
        XCTAssertEqual(try store.elements(pageId: page.id).map(\.id), after.map(\.id))
    }
}
