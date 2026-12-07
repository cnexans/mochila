import AppKit
import LienzoCore
import SwiftUI
import XCTest

/// Renders the canvas layers offscreen with `ImageRenderer` (no window, no app launch) to catch
/// layout crashes, and writes PNGs for visual review when `LIENZO_SNAPSHOT_DIR` is set (pass it to
/// xcodebuild as `TEST_RUNNER_LIENZO_SNAPSHOT_DIR=<dir>`).
///
/// Only pure-SwiftUI layers are rendered: AppKit-backed controls (toolbar buttons, text fields,
/// the event monitor) need a window server connection that test runners may not have.
private struct CanvasSnapshot: View {
    let app: AppModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            DotGridBackground(viewport: app.canvas.viewport)
            CanvasContentLayers()
            MarqueeOverlay()
            EmptyBoardHint()
        }
        .coordinateSpace(name: CanvasSpace.name)
        .background(Theme.canvasBackground)
        .environment(app)
    }
}

@MainActor
final class SnapshotTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness(canvasSize: CGSize(width: 1280, height: 820))
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    /// A board with every card kind, a column, connections and a selection.
    private func makeSampleBoard() throws -> Board {
        let store = harness.store
        let root = try harness.makeBoard("Investigación")
        try store.write(actor: Actor.user) { w in
            let idea = try w.addNote(to: root.id, text: "# Lanzamiento Q1\nObjetivos del **trimestre** y [[Roadmap]]",
                                     color: .yellow, placement: .at(x: 40, y: 40))
            let tasks = try w.addNote(to: root.id, text: "Tareas\n- [x] Entrevistas\n- [ ] Prototipo\n- [ ] Precio",
                                      placement: .at(x: 340, y: 40))
            try w.connect(from: idea.id, to: tasks.id, label: "incluye")
            let column = try w.addColumn(to: root.id, title: "Riesgos", placement: .at(x: 660, y: 40))
            try w.addNote(to: root.id, text: "Competencia agresiva", color: .red, columnId: column.id)
            try w.addNote(to: root.id, text: "Retraso del proveedor\n> confirmar fecha", columnId: column.id)
            let child = try w.createBoard(title: "Roadmap", parentId: root.id, placement: .at(x: 40, y: 300))
            try w.addNote(to: child.board.id, text: "Hito 1", color: .green)
            try w.addNote(to: child.board.id, text: "Hito 2", color: .purple)
            try w.addNote(to: child.board.id, text: "Hito 3")
            let other = try w.createBoard(title: "Clientes")
            let target = try w.addNote(to: other.board.id, text: "Entrevista con Ana")
            try w.addRef(to: root.id, targetBoardId: other.board.id, targetItemId: target.id, placement: .at(x: 340, y: 300))
            try w.addLink(to: root.id, url: "https://example.com/articulo", title: "Cómo lanzar un producto",
                          placement: .at(x: 980, y: 40))
            try w.addLink(to: root.id, url: "https://youtu.be/dQw4w9WgXcQ", title: "Charla de producto",
                          placement: .at(x: 980, y: 260))
            try w.addNote(to: root.id, text: "Decisión: lanzar en marzo", color: .green, placement: .at(x: 340, y: 480))
        }
        harness.app.library.refreshBoardList()
        return root
    }

    private func render<V: View>(_ view: V, size: CGSize, name: String) throws -> NSImage {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage, "rendering \(name) failed")
        if let dir = ProcessInfo.processInfo.environment["LIENZO_SNAPSHOT_DIR"], !dir.isEmpty,
           let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: url)
        }
        return image
    }

    func testRenderCanvas() throws {
        let board = try makeSampleBoard()
        let app = harness.app
        harness.open(board)
        app.canvas.viewport = Viewport(offset: CGPoint(x: 20, y: 20), scale: 1)
        // Let measured heights settle, as they would after the first frames.
        _ = try render(CanvasSnapshot(app: app), size: app.canvas.canvasSize, name: "canvas-warmup")
        _ = harness.waitUntil(timeout: 0.3) { false }
        let ids = app.document.items.filter { $0.parentItemId == nil }.prefix(2).map(\.id)
        app.canvas.setSelection(ids)
        let image = try render(CanvasSnapshot(app: app), size: app.canvas.canvasSize, name: "canvas")
        XCTAssertGreaterThan(image.size.width, 0)

        app.canvas.viewport = Viewport(offset: CGPoint(x: 200, y: 200), scale: 0.3)
        _ = try render(CanvasSnapshot(app: app), size: app.canvas.canvasSize, name: "canvas-zoomed-out")

        // Mid-drag of a card over the column (drop indicator) and a connection being created.
        app.canvas.viewport = Viewport(offset: CGPoint(x: 20, y: 20), scale: 1)
        let note = try XCTUnwrap(app.document.items.first { $0.kind == .note && $0.parentItemId == nil && $0.color == .green })
        app.canvas.select(note.id)
        app.cardDragChanged(note.id, translation: CGSize(width: 380, height: -300), location: CGPoint(x: 720, y: 160))
        let tasks = try XCTUnwrap(app.document.items.first { $0.content.text?.hasPrefix("Tareas") == true })
        app.connectDragChanged(from: tasks.id, location: CGPoint(x: 1100, y: 320))
        _ = try render(CanvasSnapshot(app: app), size: app.canvas.canvasSize, name: "canvas-interacting")
        XCTAssertNotNil(app.canvas.drag?.dropTarget)
    }

    func testRender500Cards() throws {
        let board = try harness.makeBoard("Grande")
        try harness.store.write(actor: Actor.user) { w in
            for i in 0..<500 {
                try w.addNote(to: board.id, text: "Nota \(i)\n- [ ] tarea", color: ItemColor.allCases[i % 6],
                              placement: .at(x: Double(i % 25) * 260, y: Double(i / 25) * 140))
            }
        }
        let app = harness.app
        harness.open(board)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        let visible = app.document.layout.visibleIds(in: app.canvas.viewport.visibleWorldRect(in: app.canvas.canvasSize))
        XCTAssertLessThan(visible.count, 80, "culling must keep the rendered set small")
        measure {
            _ = try? render(CanvasSnapshot(app: app), size: app.canvas.canvasSize, name: "canvas-500")
        }
    }
}
