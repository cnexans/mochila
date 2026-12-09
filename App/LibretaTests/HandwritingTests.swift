import Foundation
import LibretaCore
import XCTest
#if os(iOS)
import UIKit
#endif

/// «Escritura a texto» (docs/SPEC.md "Escritura a texto", CA7) on Mac and iPad: this file is compiled into both
/// LibretaTests (macOS) and LibretaPadTests (iPad simulator). The fixtures are Spanish phrases written with the
/// Hershey Script single-stroke font plus natural jitter (Fixtures/handwriting-hershey.json,
/// Scripts/make-handwriting-fixture.py); Vision runs on device, as in the apps.
@MainActor
final class HandwritingTests: XCTestCase {
    struct Phrase {
        var text: String
        var xHeight: Double
        var baseline: Double
        var left: Double
        var strokes: [[StrokePoint]]
    }

    private var root: URL!
    private var store: LibretaStore!

    #if os(iOS)
    /// Hostless iPad tests: UIKit's first view must exist before Vision first runs in the process (a first UIView
    /// made after it waits forever on the simulator; in the app UIKit is up long before).
    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated { _ = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10)) }
    }
    #endif

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-handwriting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try LibretaStore(location: LibraryLocation(root: root))
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func editor(paper: PaperSpec = PaperSpec(template: .blank, color: .white, size: .a4)) throws -> EditorModel {
        let nb = try store.createNotebook(title: "Escritura", paper: paper)
        return try EditorModel(store: store, notebookId: nb.id, tools: ToolState(defaults: nil), render: RenderService(store: store),
                               sessionId: "handwriting-tests")
    }

    static func phrases() throws -> [Phrase] {
        final class Marker {}
        let url = try XCTUnwrap(Bundle(for: Marker.self).url(forResource: "handwriting-hershey", withExtension: "json"),
                                "missing Fixtures/handwriting-hershey.json in the test bundle")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return (json["phrases"] as! [[String: Any]]).map { p in
            Phrase(text: p["text"] as! String, xHeight: p["xHeight"] as! Double, baseline: p["baseline"] as! Double,
                   left: p["left"] as! Double,
                   strokes: (p["strokes"] as! [[String: Any]]).map { s in
                       (s["points"] as! [[Double]]).map { v in
                           StrokePoint(x: v[0], y: v[1], pressure: v[2], tilt: v[3], azimuth: v[4], time: v[5])
                       }
                   })
        }
    }

    /// Stores a phrase as ballpoint strokes (what the mode draws) and returns their ids.
    @discardableResult
    private func write(_ phrase: Phrase, on m: EditorModel, pageId: String, dy: Double = 0) -> [String] {
        phrase.strokes.compactMap { pts in
            let moved = pts.map { var p = $0; p.y += dy; return p }
            return m.addStroke(pageId: pageId, points: moved, style: StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 1.4))?.id
        }
    }

    private func waitUntil(_ timeout: TimeInterval = 30, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    // MARK: CA7: Vision reads the fixtures (≥ 90 % character accuracy)

    func testVisionReadsEveryFixturePhrase() throws {
        let m = try editor()
        for phrase in try Self.phrases() {
            let index = try XCTUnwrap(m.addPage(after: m.pages.last?.id))
            let page = m.pages[index]
            write(phrase, on: m, pageId: page.id)
            let result = try XCTUnwrap(HandwritingRecognizer.recognizeNow(m.elements(page.id)), "nothing recognized for «\(phrase.text)»")
            let accuracy = HandwritingRecognizer.characterAccuracy(result.text, expected: phrase.text)
            XCTAssertGreaterThanOrEqual(accuracy, 0.9, "«\(phrase.text)» read as «\(result.text)»")
            XCTAssertEqual(result.lines.count, 1, "one handwritten line")
        }
    }

    func testCharacterAccuracyIgnoresCaseAccentsAndSpaces() {
        XCTAssertEqual(HandwritingRecognizer.characterAccuracy("Ecuacion  de", expected: "ecuación de"), 1)
        XCTAssertEqual(HandwritingRecognizer.characterAccuracy("hola mundx", expected: "hola mundo"), 0.9, accuracy: 1e-9)
        XCTAssertEqual(HandwritingRecognizer.characterAccuracy("", expected: "hola"), 0)
    }

    // MARK: The mode: placement where written, one undo step back to the ink

    func testModeReplacesInkWithTextOnItsBaseline() throws {
        let m = try editor()
        let page = m.pages[0]
        let phrase = try Self.phrases()[0] // hola mundo
        let session = HandwritingSession(model: m)
        var shimmer: [Rect?] = []
        session.onRecognizing = { _, r in shimmer.append(r) }
        session.penDown(pageId: page.id, at: Point(phrase.left, phrase.baseline))
        for id in write(phrase, on: m, pageId: page.id) { session.strokeAdded(id, pageId: page.id) }
        session.flush()
        XCTAssertNotNil(shimmer.first ?? nil, "the ink shimmers while it is recognized")
        waitUntil { m.elements(page.id).contains { if case .text = $0.content { return true } else { return false } } }
        XCTAssertGreaterThanOrEqual(shimmer.count, 2)
        XCTAssertNil(shimmer.last ?? nil, "the shimmer ends with the recognition")
        let els = m.elements(page.id)
        XCTAssertEqual(els.count, 1, "the ink is replaced by one text box")
        guard case .text(let data) = try XCTUnwrap(els.first).content else { return XCTFail("not a text box") }
        XCTAssertGreaterThanOrEqual(HandwritingRecognizer.characterAccuracy(data.markdown, expected: phrase.text), 0.9, data.markdown)
        XCTAssertEqual(data.mode, .plain, "recognized text shows as written (no Markdown)")
        XCTAssertEqual(data.size, HandwritingLayout.fontSize(xHeight: phrase.xHeight))
        XCTAssertEqual(data.frame.x, phrase.left, accuracy: 3, "starts where the writing starts")
        let baseline = data.frame.y + CoreTextBoxDrawer.firstBaselineOffset(data)
        XCTAssertEqual(baseline, phrase.baseline, accuracy: 2, "the text sits on the handwriting's baseline")
        m.undo()
        XCTAssertEqual(m.elements(page.id).count, phrase.strokes.count, "one undo step restores the ink")
        XCTAssertFalse(m.elements(page.id).contains { if case .text = $0.content { return true } else { return false } })
    }

    func testLassoConvertToTextReadsTheSelection() throws {
        let m = try editor()
        let page = m.pages[0]
        let phrase = try Self.phrases()[2] // mañana a las 10
        let ids = write(phrase, on: m, pageId: page.id)
        m.setSelection(pageId: page.id, ids: ids)
        XCTAssertTrue(m.selectionHasHandwriting)
        m.convertSelectionToText()
        waitUntil { m.conversion?.recognizing == false || m.conversion == nil }
        let conversion = try XCTUnwrap(m.conversion)
        XCTAssertGreaterThanOrEqual(HandwritingRecognizer.characterAccuracy(conversion.text, expected: phrase.text), 0.9, conversion.text)
        // «Aceptar» with «Reemplazar tinta».
        let id = try XCTUnwrap(m.replaceInkWithText(pageId: page.id, strokeIds: conversion.strokeIds, text: conversion.text, keepInk: false))
        guard case .text(let data) = try XCTUnwrap(m.element(id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(data.frame.x, phrase.left, accuracy: 3)
        XCTAssertEqual(m.elements(page.id).count, 1)
        m.undo()
        XCTAssertEqual(m.elements(page.id).count, ids.count)
    }

    func testKeepInkPutsTheTextUnderIt() throws {
        let m = try editor()
        let page = m.pages[0]
        let phrase = try Self.phrases()[0]
        let ids = write(phrase, on: m, pageId: page.id)
        let inkBottom = m.elements(page.id).map(\.bounds.maxY).max()!
        let id = try XCTUnwrap(m.replaceInkWithText(pageId: page.id, strokeIds: ids, text: "hola mundo", keepInk: true))
        guard case .text(let data) = try XCTUnwrap(m.element(id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertGreaterThan(data.frame.y, inkBottom)
        XCTAssertEqual(m.elements(page.id).count, ids.count + 1, "the ink stays")
    }

    func testRecognizedMarkdownCharactersStayLiteral() throws {
        let m = try editor()
        let page = m.pages[0]
        let ids = write(try Self.phrases()[0], on: m, pageId: page.id)
        let id = try XCTUnwrap(m.replaceInkWithText(pageId: page.id, strokeIds: ids, text: "# 1. *a* $x$", keepInk: false))
        guard case .text(let data) = try XCTUnwrap(m.element(id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(data.markdown, "# 1. *a* $x$")
        XCTAssertEqual(data.mode, .plain)
        XCTAssertTrue(data.math.isEmpty, "nothing typeset")
        // Into a Markdown box the text is escaped instead.
        XCTAssertEqual(HandwritingLayout.escapingMarkdown("# 1. *a* $x$"), "\\# 1. \\*a\\* \\$x\\$")
        XCTAssertEqual(HandwritingLayout.escapingMarkdown("1. uno\n- dos"), "1\\. uno\n\\- dos")
        XCTAssertEqual(MarkdownPlain.plainText(HandwritingLayout.escapingMarkdown("*a* 2 > 1")), "*a* 2 > 1")
    }

    // MARK: Grouping, ruled paper, new line trigger

    func testGroupingFindsLinesAndWordsInReadingOrder() throws {
        let m = try editor()
        let page = m.pages[0]
        let phrases = try Self.phrases()
        // «ecuación…» first in time but lower on the page.
        write(phrases[1], on: m, pageId: page.id, dy: 60)
        write(phrases[0], on: m, pageId: page.id)
        let lines = HandwritingLayout.lines(m.elements(page.id))
        XCTAssertEqual(lines.count, 2)
        XCTAssertLessThan(lines[0].baseline, lines[1].baseline, "top to bottom")
        XCTAssertEqual(lines[0].words.count, 2, "hola · mundo")
        XCTAssertEqual(lines[1].words.count, 4, "ecuación · de · segundo · grado")
        XCTAssertEqual(lines[0].baseline, phrases[0].baseline, accuracy: 1.5)
        XCTAssertEqual(lines[0].xHeight, phrases[0].xHeight, accuracy: 1.5)
        XCTAssertEqual(lines[1].baseline, phrases[1].baseline + 60, accuracy: 1.5)
    }

    func testRuledPaperSnapsTheBaselineToARule() throws {
        let paper = PaperSpec(template: .ruledMedium, color: .white, size: .a4)
        let rules = PaperGeometry.layout(for: paper).lines.filter { $0.role == .rule }.map(\.from.y)
        let near = rules[5] + 3
        XCTAssertEqual(HandwritingLayout.snappedBaseline(near, paper: paper), rules[5])
        XCTAssertEqual(HandwritingLayout.snappedBaseline(rules[5] - 9, paper: paper), rules[5], "between two rules: the closer")
        XCTAssertEqual(HandwritingLayout.snappedBaseline(10, paper: paper), 10, "above the ruled area: unchanged")
        XCTAssertEqual(HandwritingLayout.snappedBaseline(near, paper: PaperSpec(template: .blank, color: .white, size: .a4)), near)
        // Through the whole mode.
        let m = try editor(paper: paper)
        let page = m.pages[0]
        let phrase = try Self.phrases()[0]
        let ids = write(phrase, on: m, pageId: page.id)
        let id = try XCTUnwrap(m.replaceInkWithText(pageId: page.id, strokeIds: ids, text: "hola mundo", keepInk: false))
        guard case .text(let data) = try XCTUnwrap(m.element(id, pageId: page.id)).content else { return XCTFail() }
        let rule = try XCTUnwrap(rules.min { abs($0 - phrase.baseline) < abs($1 - phrase.baseline) })
        XCTAssertEqual(data.frame.y + CoreTextBoxDrawer.firstBaselineOffset(data), rule, accuracy: 0.5)
    }

    func testANewLineRecognizesThePendingInkAtOnce() throws {
        let m = try editor()
        let page = m.pages[0]
        let phrase = try Self.phrases()[0]
        let session = HandwritingSession(model: m)
        session.delay = 60 // the pause never ends during the test
        var calls: [[String]] = []
        session.recognizer = { strokes, done in calls.append(strokes.map(\.id)); done(nil) }
        let ids = write(phrase, on: m, pageId: page.id)
        for id in ids { session.strokeAdded(id, pageId: page.id) }
        // The pen continues on the same line: still pending.
        session.penDown(pageId: page.id, at: Point(phrase.left + 120, phrase.baseline - 3))
        XCTAssertTrue(calls.isEmpty)
        // The pen goes to the next line: what was written is recognized now.
        session.penDown(pageId: page.id, at: Point(phrase.left, phrase.baseline + 24))
        XCTAssertEqual(calls, [ids])
        XCTAssertFalse(session.hasPending)
        XCTAssertTrue(HandwritingLayout.startsNewRegion(pending: Rect(x: 0, y: 0, w: 100, h: 20), baseline: 16, xHeight: 8,
                                                        at: Point(400, 10)), "far to the right: another region")
        XCTAssertNotNil(m.message, "nothing recognized: the ink stays and a notice says so")
        XCTAssertEqual(m.elements(page.id).count, ids.count)
    }

    // MARK: Writing into a text box, scratch-out, split / join

    func testWritingIntoATextBoxAppendsThere() throws {
        let m = try editor()
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(60, 100))
        m.commitText("Hola")
        let box = try XCTUnwrap(m.elements(page.id).first)
        guard case .text(let before) = box.content else { return XCTFail() }
        let session = HandwritingSession(model: m)
        session.recognizer = { _, done in done(HandwritingRecognizer.Recognition(text: "mundo *ok*", lines: [])) }
        // The pen starts inside the box, after the word.
        session.penDown(pageId: page.id, at: Point(before.frame.maxX - 2, before.frame.y + before.frame.h / 2))
        let ink = write(try Self.phrases()[0], on: m, pageId: page.id)
        for id in ink { session.strokeAdded(id, pageId: page.id) }
        session.flush()
        guard case .text(let after) = try XCTUnwrap(m.element(box.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(after.markdown, "Hola mundo \\*ok\\*", "appended at the end, escaped in a Markdown box")
        XCTAssertEqual(m.elements(page.id).count, 1, "the ink is gone")
        m.undo()
        XCTAssertEqual(m.elements(page.id).count, 1 + ink.count)
        guard case .text(let restored) = try XCTUnwrap(m.element(box.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(restored.markdown, "Hola")
    }

    private func plainBox(_ m: EditorModel, pageId: String, _ text: String) throws -> (id: String, data: TextData) {
        let ids = write(try Self.phrases()[0], on: m, pageId: pageId)
        let id = try XCTUnwrap(m.replaceInkWithText(pageId: pageId, strokeIds: ids, text: text, keepInk: false))
        guard case .text(let data) = try XCTUnwrap(m.element(id, pageId: pageId)).content else { throw CocoaError(.featureUnsupported) }
        return (id, data)
    }

    private func zigzag(over r: Rect) -> [StrokePoint] {
        var pts: [StrokePoint] = []
        for k in 0...6 {
            let x = k % 2 == 0 ? r.minX : r.maxX
            let y = r.minY + r.h * Double(k) / 6
            pts.append(StrokePoint(x: x, y: y, pressure: 0.5, time: Double(k) * 40))
        }
        // Dense samples along the zigzag.
        var dense: [StrokePoint] = []
        for (a, b) in zip(pts, pts.dropFirst()) {
            for i in 0..<10 {
                let t = Double(i) / 10
                dense.append(StrokePoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, pressure: 0.5, time: a.time + (b.time - a.time) * t))
            }
        }
        return dense + [pts.last!]
    }

    func testScratchOutDeletesTheTypedWordsUnderIt() throws {
        let m = try editor()
        let page = m.pages[0]
        let box = try plainBox(m, pageId: page.id, "uno dos tres")
        let boxes = try XCTUnwrap(CoreTextBoxDrawer.characterBoxes(box.data))
        let dos = boxes.filter { (4..<7).contains($0.range.location) }
        let wordRect = dos.dropFirst().reduce(dos[0].rect) { $0.union($1.rect) }
        let session = HandwritingSession(model: m)
        XCTAssertTrue(session.gesture(pageId: page.id, points: zigzag(over: wordRect.insetBy(1))))
        guard case .text(let after) = try XCTUnwrap(m.element(box.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(after.markdown, "uno tres")
        m.undo()
        guard case .text(let undone) = try XCTUnwrap(m.element(box.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(undone.markdown, "uno dos tres", "one undo step brings the words back")
    }

    func testVerticalBarSplitsAndJoinsWords() throws {
        let m = try editor()
        let page = m.pages[0]
        let box = try plainBox(m, pageId: page.id, "holamundo")
        let boxes = try XCTUnwrap(CoreTextBoxDrawer.characterBoxes(box.data))
        let x = (boxes[3].rect.maxX + boxes[4].rect.minX) / 2
        let top = boxes[3].rect.minY - 2, bottom = boxes[3].rect.maxY + 2
        let bar = (0...12).map { StrokePoint(x: x, y: top + (bottom - top) * Double($0) / 12, pressure: 0.5, time: Double($0) * 10) }
        let session = HandwritingSession(model: m)
        XCTAssertTrue(session.gesture(pageId: page.id, points: bar))
        guard case .text(let split) = try XCTUnwrap(m.element(box.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(split.markdown, "hola mundo")
        // The same bar over the space joins them again.
        let space = try XCTUnwrap(CoreTextBoxDrawer.characterBoxes(split)?.first { $0.isSpace })
        let bar2 = bar.map { var p = $0; p.x = space.rect.midX; return p }
        XCTAssertTrue(session.gesture(pageId: page.id, points: bar2))
        guard case .text(let joined) = try XCTUnwrap(m.element(box.id, pageId: page.id)).content else { return XCTFail() }
        XCTAssertEqual(joined.markdown, "holamundo")
    }

    func testHandwritingIsNeverTakenForAGesture() throws {
        for phrase in try Self.phrases() {
            for stroke in phrase.strokes {
                if case .scratchOut = HandwritingLayout.gesture(stroke) {
                    XCTFail("a stroke of «\(phrase.text)» was taken for a scratch-out")
                }
            }
        }
        XCTAssertNil(HandwritingLayout.gesture(Fixtures2.line(0, 80, y: 10)), "a straight line is not a gesture")
    }

    // MARK: Shimmer

    func testShimmerLayerShowsWhileRecognizing() {
        let layer = ShimmerLayer()
        XCTAssertFalse(layer.isShimmering)
        layer.show(Rect(x: 10, y: 20, w: 100, h: 30))
        XCTAssertTrue(layer.isShimmering)
        XCTAssertEqual(layer.frame.minX, 6, accuracy: 0.01)
        layer.show(nil)
        XCTAssertFalse(layer.isShimmering)
    }
}

/// A straight stroke (local helper so this file also builds in the iPad tests).
enum Fixtures2 {
    static func line(_ x0: Double, _ x1: Double, y: Double, steps: Int = 20) -> [StrokePoint] {
        (0...steps).map { i in StrokePoint(x: x0 + (x1 - x0) * Double(i) / Double(steps), y: y, time: Double(i) * 8) }
    }
}
