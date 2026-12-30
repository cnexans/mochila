import LienzoCore
import SwiftUI
import XCTest

/// Elements in the app: creating, converting, resizing and drawing them.
@MainActor
final class ElementUITests: XCTestCase {
    private var harness: AppHarness!
    private var app: AppModel { harness.app }

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness(canvasSize: CGSize(width: 1400, height: 1000))
        harness.open(try harness.makeBoard())
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private func preset(_ id: String) throws -> ElementPreset { try ElementPreset.required(id) }

    func testNewSystemPieceStartsWithItsNameSelected() throws {
        app.createElement(try preset("database"))
        let editing = try XCTUnwrap(app.canvas.editing)
        XCTAssertEqual(editing.text, "Base de datos")
        XCTAssertTrue(editing.selectsAll)
        app.updateEditingText("Pedidos")
        app.commitEditing()
        let item = try XCTUnwrap(app.document.item(editing.itemId))
        XCTAssertEqual(item.element?.id, "database")
        XCTAssertEqual(item.content.text, "Pedidos")
    }

    /// An empty shape stays; an empty text, which cannot be seen, goes away.
    func testEmptyElements() throws {
        app.createElement(try preset("diamond"))
        app.commitEditing()
        XCTAssertEqual(app.document.items.count, 1)
        app.createElement(try preset("text"))
        app.commitEditing()
        XCTAssertEqual(app.document.items.map(\.look), [.diamond])
    }

    func testAnotherStickyBelowKeepsColorAndWidth() throws {
        app.createElement(try preset("sticky"))
        app.commitEditing()
        let first = try XCTUnwrap(app.document.items.first)
        app.setColor(.green, for: [first.id])
        app.createElement(try preset("sticky"), below: try XCTUnwrap(app.document.item(first.id)))
        app.commitEditing()
        let second = try XCTUnwrap(app.document.items.first { $0.id != first.id })
        XCTAssertEqual(second.color, .green)
        XCTAssertGreaterThanOrEqual(second.y, first.y + first.w)
    }

    func testConvertOnlyTouchesNotes() throws {
        let board = try XCTUnwrap(app.document.board)
        let note = try harness.addNote("A", on: board, at: .zero)
        app.createColumn()
        app.commitEditing()
        app.convert(app.document.items.map(\.id), to: try preset("queue"))
        XCTAssertEqual(app.document.item(note.id)?.look, .queue)
        app.convert([note.id], to: try preset("note"))
        XCTAssertNil(try XCTUnwrap(app.document.item(note.id)).look)
    }

    func testResizeChangesBothSides() throws {
        app.createElement(try preset("rectangle"))
        app.commitEditing()
        let item = try XCTUnwrap(app.document.items.first)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        app.resizeEnded(item.id, translation: CGSize(width: 40, height: 0))
        XCTAssertEqual(app.document.item(item.id)?.w, 200)
        XCTAssertNil(try XCTUnwrap(app.document.item(item.id)).h, "a sideways drag keeps the automatic height")
        app.resizeEnded(item.id, translation: CGSize(width: 0, height: 66))
        XCTAssertEqual(app.document.item(item.id)?.h, 150)
    }

    private static func sized(_ size: Double) -> ItemPatch {
        var patch = ItemPatch()
        patch.fontSize = .some(size)
        return patch
    }

    private func addText(_ text: String, at x: Double = 0) throws -> Item {
        let board = try XCTUnwrap(app.document.board)
        let item = try harness.store.write(actor: Actor.user) { w in
            try w.addItem(to: board.id, .element(try ElementPreset.required("text"), text: text, placement: .at(x: x, y: 0)))
        }.value
        app.reloadCurrentBoard()
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        return item
    }

    /// Free text: the corner scales its letters with its width (Excalidraw), in one undoable step.
    func testCornerScalesFreeText() throws {
        let item = try addText("Título")
        let w = item.w
        app.resizeEnded(item.id, translation: CGSize(width: w, height: 0))
        var scaled = try XCTUnwrap(app.document.item(item.id))
        XCTAssertEqual(scaled.w, w * 2)
        XCTAssertEqual(scaled.content.fontSize, 36)
        XCTAssertNil(scaled.h, "the height stays automatic")
        // A drag mostly downward scales too, by the height.
        let frame = try XCTUnwrap(app.document.layout.frame(of: item.id))
        app.resizeEnded(item.id, translation: CGSize(width: 2, height: -frame.height / 2))
        scaled = try XCTUnwrap(app.document.item(item.id))
        XCTAssertEqual(scaled.w, w, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(scaled.content.fontSize ?? 18), 18, accuracy: 0.2)
        // Down to the smallest size, never below.
        app.resizeEnded(item.id, translation: CGSize(width: -10_000, height: 0))
        scaled = try XCTUnwrap(app.document.item(item.id))
        XCTAssertEqual(scaled.content.fontSize ?? 18, TextScale.minFontSize, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(scaled.w, TextScale.minWidth)
        app.undo()
        XCTAssertEqual(try XCTUnwrap(app.document.item(item.id)).w, w, accuracy: 1)
    }

    /// Its left-edge handle changes only the wrap width, keeping the right edge; the size stays.
    func testLeftEdgeChangesOnlyTheWrapWidth() throws {
        let item = try addText("Un texto que ocupa varias líneas", at: 300)
        try harness.store.write(actor: Actor.user) { try $0.editItem(item.id, Self.sized(36)) }
        app.reloadCurrentBoard()
        let before = try XCTUnwrap(app.document.item(item.id))
        app.resizeChanged(item.id, translation: CGSize(width: -100, height: 30), wrap: true)
        XCTAssertEqual(app.displayFrame(item.id)?.minX, CGFloat(before.x - 100))
        app.resizeEnded(item.id, translation: CGSize(width: -100, height: 30), wrap: true)
        let after = try XCTUnwrap(app.document.item(item.id))
        XCTAssertEqual(after.w, before.w + 100)
        XCTAssertEqual(after.x, before.x - 100)
        XCTAssertEqual(after.x + after.w, before.x + before.w)
        XCTAssertEqual(after.content.fontSize, 36)
        // Other elements have no wrap mode: their corner keeps resizing them.
        app.createElement(try preset("rectangle"))
        app.commitEditing()
        let rect = try XCTUnwrap(app.document.items.first { $0.look == .rectangle })
        app.resizeEnded(rect.id, translation: CGSize(width: 40, height: 0))
        XCTAssertNil(try XCTUnwrap(app.document.item(rect.id)).content.fontSize)
    }

    /// Sized text is drawn bigger: its card grows with the letters.
    func testSizedTextIsDrawnBigger() throws {
        let small = try addText("Hola mundo")
        let big = try addText("Hola mundo", at: 400)
        try harness.store.write(actor: Actor.user) { try $0.editItem(big.id, Self.sized(54)) }
        app.reloadCurrentBoard()
        app.canvas.canvasSize = CGSize(width: 1400, height: 400)
        let view = ZStack(alignment: .topLeading) { CanvasContentLayers() }
            .coordinateSpace(name: CanvasSpace.name).frame(width: 1400, height: 400).environment(app)
        for _ in 0..<2 {
            _ = ImageRenderer(content: view).nsImage
            _ = harness.waitUntil(timeout: 0.3) { false }
        }
        let a = try XCTUnwrap(app.displayFrame(small.id)), b = try XCTUnwrap(app.displayFrame(big.id))
        XCTAssertEqual(b.width, a.width * 3, accuracy: 1)
        XCTAssertGreaterThan(b.height, a.height * 2.5)
    }

    func testPaletteOffersElements() {
        app.openPalette(.quick)
        app.updatePaletteQuery("kafka")
        XCTAssertTrue(app.palette?.results.contains { $0.action == .command(.newElement("topic")) } ?? false)
        app.closePalette()
    }

    /// Every element is drawn, in light and dark (PNG with `LIENZO_SNAPSHOT_DIR`), and grows with its text.
    func testRenderEveryElement() throws {
        let board = try XCTUnwrap(app.document.board)
        let long = "Un texto bastante más largo que ocupa varias líneas dentro del elemento"
        var last: [String] = []
        try harness.store.write(actor: Actor.user) { w in
            for (i, preset) in ElementPreset.all.enumerated() {
                let colors: [ItemColor?] = [nil, nil, .blue, .green, .yellow, .red, .purple]
                let at = Placement.at(x: Double(i % 7) * 210, y: Double(i / 7) * 215)
                last.append(try w.addItem(to: board.id, .element(preset, text: preset.title, color: colors[i % 7], placement: at)).id)
            }
            for (i, look) in ["diamond", "cylinder", "cloud", "sticky"].enumerated() {
                let at = Placement.at(x: 420 + Double(i) * 230, y: 1080)
                last.append(try w.addItem(to: board.id, .element(try ElementPreset.required(look), text: long, placement: at)).id)
            }
            for (a, b) in zip(last[3...], last[4...9]) { try w.connect(from: a, to: b) }
        }
        app.reloadCurrentBoard()
        app.canvas.canvasSize = CGSize(width: 1560, height: 1420)
        app.canvas.viewport = Viewport(offset: CGPoint(x: 30, y: 30), scale: 1)
        for scheme in [ColorScheme.light, .dark] {
            for warmup in [true, false] {
                let view = ZStack(alignment: .topLeading) { CanvasContentLayers() }
                    .coordinateSpace(name: CanvasSpace.name).background(Theme.canvasBackground)
                    .frame(width: 1560, height: 1420).environment(app).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1.5
                let image = try XCTUnwrap(renderer.nsImage)
                _ = harness.waitUntil(timeout: 0.3) { false }
                if warmup { app.canvas.setSelection([last[6], last[8], last[1]]); continue }
                if let dir = ProcessInfo.processInfo.environment["LIENZO_SNAPSHOT_DIR"], !dir.isEmpty, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("elements-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
        let diamond = try XCTUnwrap(app.displayFrame(last[last.count - 4]))
        XCTAssertGreaterThan(diamond.height, 150)
    }
}
