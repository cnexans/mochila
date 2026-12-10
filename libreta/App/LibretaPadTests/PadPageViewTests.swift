import LibretaCore
import UIKit
import XCTest

/// Layers of the iPad page view (docs/APP_NOTES.md "iPad ▸ Canvas").
@MainActor
final class PadPageViewTests: XCTestCase {
    private var lib: PadTempLibrary!

    override func setUp() async throws { lib = try PadTempLibrary() }
    override func tearDown() async throws { lib = nil }

    private static var tile: CGImage {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// Finding: the detail tile (above the base render at high zoom) kept showing excluded / erased elements.
    func testExclusionsAndEraserPreviewDropTheStaleDetailTile() throws {
        let m = try lib.editor()
        let view = PadPageView(page: m.pages[0], index: 0)
        view.detailLayer.contents = Self.tile
        XCTAssertTrue(view.hasDetail)
        view.setExcluded(["dragged"])
        XCTAssertFalse(view.hasDetail, "the lasso drag must not leave a ghost of the selection")
        view.detailLayer.contents = Self.tile
        view.setEraserPreview([])
        XCTAssertFalse(view.hasDetail, "the eraser preview must be visible at high zoom")
        view.detailLayer.contents = Self.tile
        view.setExcluded([])
        XCTAssertFalse(view.hasDetail, "the box being typed in is not drawn twice")
    }

    func testPencilInkCarriesTheGrainAndThePageHasAnEdge() throws {
        let m = try lib.editor()
        let view = PadPageView(page: m.pages[0], index: 0)
        let pts = (0...30).map { StrokePoint(x: 40 + Double($0) * 4, y: 80, pressure: 0.6, tilt: 50, time: Double($0) * 8) }
        let outline = InkGeometry.outline(points: pts, style: StrokeStyle(tool: .pencil, color: "#3A3A3CFF", width: 2), seed: 3)
        let path = CGDisplayListRenderer.cgPath(outline.paths[0])
        view.setWet(path: path, paint: outline.paint)
        XCTAssertTrue(view.wetLayer.mask === view.wetGrain)
        view.setWet(path: nil, paint: nil)
        XCTAssertNil(view.wetLayer.mask)
        view.addPending(path: path, paint: outline.paint)
        XCTAssertNotNil(view.pendingLayer.sublayers?.last?.mask)
        XCTAssertGreaterThan(view.layer.borderWidth, 0, "a hairline border around the page")
        XCTAssertGreaterThan(view.layer.shadowOpacity, 0)
        view.setRecognizing(Rect(x: 10, y: 10, w: 50, h: 20))
        XCTAssertTrue(view.shimmerLayer.isShimmering)
        view.setRecognizing(nil)
        XCTAssertFalse(view.shimmerLayer.isShimmering)
    }

    // MARK: Text boxes (round 3)

    private func boxEditor(_ markdown: String) -> PadTextBoxEditor {
        let data = TextData(frame: Rect(x: 100, y: 680, w: 320, h: 22), markdown: markdown)
        let editor = PadTextBoxEditor(session: TextEditSession(elementId: nil, pageId: "p", data: data, caret: nil),
                                      onChange: { _ in }, onFinish: {})
        editor.layout(pageOrigin: .zero, zoom: 0.74)
        return editor
    }

    /// Finding: a box typed near the bottom sat under the «Listo» bar with its TeX error hidden. The box grows
    /// with the error note (and tells the canvas), and the canvas scrolls it whole above the keyboard bar.
    func testTypedBoxWithItsTeXErrorIsKeptAboveTheKeyboard() throws {
        var grew = 0
        let editor = boxEditor("# Hola **mundo** $\\frac{a}{b}$ y $\\frac{1}{$ mal")
        editor.onGrow = { grew += 1 }
        let withError = editor.frame
        let note = try XCTUnwrap(editor.subviews.first { $0.accessibilityIdentifier == "text.mathError" })
        XCTAssertFalse(note.isHidden, "the TeX error shows while typing")
        XCTAssertLessThanOrEqual(note.frame.maxY, withError.height, "the note is inside the box's frame (what the canvas keeps visible)")
        editor.textView.text = "sin error"
        editor.textViewDidChange(editor.textView)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertLessThan(editor.frame.height, withError.height)
        XCTAssertGreaterThan(grew, 0, "the canvas hears about the new height")

        // The canvas's arithmetic: landscape canvas 800 pt tall, keyboard + bar covering its bottom 400 pt.
        let visible = CGRect(x: 0, y: 1000, width: 1000, height: 800)
        let insets = UIEdgeInsets(top: 0, left: 0, bottom: 400, right: 0)
        let box = CGRect(x: 100, y: 1350, width: 300, height: 60)
        let y = PadCanvasView.offsetKeeping(box, visible: visible, insets: insets, contentHeight: 5000, margin: 16)
        XCTAssertEqual(y, 1026, "the box's bottom (and its note) 16 pt above the keyboard bar")
        let tall = CGRect(x: 100, y: 1100, width: 300, height: 500)
        XCTAssertEqual(PadCanvasView.offsetKeeping(tall, visible: visible, insets: insets, contentHeight: 5000, margin: 16), 1084,
                       "a box taller than the room keeps its first line visible")
        XCTAssertEqual(PadCanvasView.offsetKeeping(CGRect(x: 0, y: 1200, width: 10, height: 10), visible: visible, insets: insets,
                                                   contentHeight: 5000, margin: 16), 1000, "already visible: no scroll")
        XCTAssertEqual(PadCanvasView.keyboardOverlap(keyboard: CGRect(x: 0, y: 450, width: 1000, height: 350),
                                                     view: CGRect(x: 0, y: 0, width: 1000, height: 800)), 350)
        XCTAssertEqual(PadCanvasView.keyboardOverlap(keyboard: CGRect(x: 300, y: 200, width: 400, height: 300),
                                                     view: CGRect(x: 0, y: 0, width: 1000, height: 800)), 0, "floating keyboard")
    }

    /// CA7 (Scribble inside text boxes) has no automated Pencil in the simulator: at least nothing may switch
    /// UITextView's built-in Scribble off — no Scribble interaction (whose delegate could refuse) on the box or in
    /// the iPad sources, and the box stays editable (the canvas leaves touches that start on it alone:
    /// `PadCanvasView.gestureRecognizer(_:shouldReceive:)`).
    func testTextBoxKeepsScribble() throws {
        let editor = boxEditor("Hola")
        XCTAssertTrue(editor.textView.isEditable)
        for view in [editor, editor.textView] as [UIView] {
            XCTAssertFalse(view.interactions.contains { $0 is UIScribbleInteraction || String(describing: type(of: $0)).contains("Scribble") },
                           "a Scribble interaction on \(type(of: view))")
        }
        var offenders: [String] = []
        for dir in ["Shared", "LibretaPad"] {
            let files = FileManager.default.enumerator(at: PadTestFiles.appRoot.appendingPathComponent(dir), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            for f in files where try String(contentsOf: f, encoding: .utf8).contains("ScribbleInteraction") {
                offenders.append(f.lastPathComponent)
            }
        }
        XCTAssertEqual(offenders, [], "Scribble is UITextView's own; nothing configures (or refuses) it")
        let input = try String(contentsOf: PadTestFiles.appRoot.appendingPathComponent("LibretaPad/Canvas/PadCanvasInput.swift"), encoding: .utf8)
        XCTAssertTrue(input.contains("if let editor = textEditor, let v = touch.view, v.isDescendant(of: editor) { return false }"),
                      "the canvas's recognizers leave touches on the text box to it (Scribble)")
    }
}
