import LienzoCore
import SwiftUI
import XCTest

/// ⌘F search, ⌘K / ⌘O palettes, board map graph, minimap geometry, export.
@MainActor
final class PaletteAndPanelsTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
        harness.app.linkPreviewer = LinkPreviewer(isEnabled: false)
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    // MARK: Search (⌘F)

    func testSearchAcrossBoardsJumpsToResult() throws {
        let home = try harness.makeBoard("Inicio")
        let launch = try harness.makeBoard("Lanzamiento", parent: home.id)
        let target = try harness.addNote("Plan de precios para marzo", on: launch, at: CGPoint(x: 900, y: 900))
        try harness.addNote("Otra cosa", on: home, at: .zero)
        harness.open(home)

        app.openPalette(.search)
        XCTAssertEqual(app.palette?.mode, .search)
        XCTAssertTrue(app.palette?.results.isEmpty ?? false)
        app.updatePaletteQuery("precio")
        let results = try XCTUnwrap(app.palette?.results)
        XCTAssertEqual(results.first?.action, .openItem(boardId: launch.id, itemId: target.id))
        XCTAssertEqual(results.first?.subtitle, "/Inicio/Lanzamiento")
        XCTAssertTrue(results.first?.snippet?.contains(SearchHit.matchStart) ?? false)

        // Scope "Este tablero" finds nothing on the home board.
        app.setPaletteScope(.board)
        XCTAssertTrue(app.palette?.results.isEmpty ?? false)
        app.setPaletteScope(.library)

        app.activatePaletteEntry()
        XCTAssertNil(app.palette)
        XCTAssertEqual(app.navigation.currentBoardId, launch.id)
        XCTAssertEqual(app.canvas.selectionOrder, [target.id])
        XCTAssertEqual(app.canvas.flash?.itemId, target.id)

        // Board titles are searchable too; reopening ⌘F keeps the last query.
        app.openPalette(.search)
        XCTAssertEqual(app.palette?.query, "precio")
        app.updatePaletteQuery("lanzam")
        XCTAssertTrue(app.palette?.results.contains { $0.action == .openBoard(launch.id) } ?? false)
    }

    func testGoToBoardAndQuickPalette() throws {
        let roadmap = try harness.makeBoard("Roadmap")
        let home = try harness.makeBoard("Inicio")
        harness.open(home)

        app.openPalette(.goToBoard)
        app.updatePaletteQuery("road")
        XCTAssertEqual(app.palette?.results.map(\.action), [.openBoard(roadmap.id)])
        app.movePaletteSelection(by: 1)
        XCTAssertEqual(app.palette?.selectedIndex, 0, "selection wraps around a single result")
        app.activatePaletteEntry()
        XCTAssertEqual(app.navigation.currentBoardId, roadmap.id)

        // ⌘K with free text: create a note with that text.
        app.openPalette(.quick)
        app.updatePaletteQuery("Idea nueva")
        let results = try XCTUnwrap(app.palette?.results)
        let noteIndex = try XCTUnwrap(results.firstIndex { $0.action == .command(.newNote(text: "Idea nueva")) })
        XCTAssertTrue(results.contains { $0.action == .command(.newChildBoard(title: "Idea nueva")) })
        XCTAssertEqual(results.last?.action, .command(.search("Idea nueva")))
        app.activatePaletteEntry(at: noteIndex)
        XCTAssertNil(app.palette)
        let note = try XCTUnwrap(app.document.items.first)
        XCTAssertEqual(note.content.text, "Idea nueva")
        XCTAssertEqual(app.canvas.selectionOrder, [note.id])

        // ⌘K: "Nuevo sub-tablero «…»" and "Buscar «…»" (switches to search mode).
        app.openPalette(.quick)
        app.updatePaletteQuery("Detalles")
        let boardIndex = try XCTUnwrap(app.palette?.results.firstIndex { $0.action == .command(.newChildBoard(title: "Detalles")) })
        app.activatePaletteEntry(at: boardIndex)
        XCTAssertTrue(app.library.boardList.contains { $0.board.title == "Detalles" && $0.board.parentId == roadmap.id })
        app.openPalette(.quick)
        app.updatePaletteQuery("idea")
        let searchIndex = try XCTUnwrap(app.palette?.results.firstIndex { $0.action == .command(.search("idea")) })
        app.activatePaletteEntry(at: searchIndex)
        XCTAssertEqual(app.palette?.mode, .search)
        XCTAssertEqual(app.palette?.results.first?.action, .openItem(boardId: roadmap.id, itemId: note.id))
        app.closePalette()
        XCTAssertNil(app.palette)

        // Commands are filtered by the query.
        app.openPalette(.quick)
        app.updatePaletteQuery("exportar")
        XCTAssertEqual(app.palette?.results.filter { if case .command(.export) = $0.action { return true } else { return false } }.count, 3)
    }

    func testSnippetFormatter() {
        let attributed = SnippetFormatter.attributed("plan de ⟦precios⟧ en ⟦marzo⟧ ver [[Roadmap]]")
        XCTAssertEqual(String(attributed.characters), "plan de precios en marzo ver [[Roadmap]]")
        let bold = attributed.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
            .map { String(attributed[$0.range].characters) }
        XCTAssertEqual(bold, ["precios", "marzo"])
    }

    // MARK: Inspector

    func testBoardInfoAndInspectorToggle() throws {
        let home = try harness.makeBoard("Inicio")
        let child = try harness.makeBoard("Hijo", parent: home.id)
        let other = try harness.makeBoard("Otro")
        try store.write(actor: Actor.user) { w in
            try w.addNote(to: other.id, text: "Ver [[Inicio]] pronto", placement: .at(x: 0, y: 0))
            try w.addRef(to: home.id, targetBoardId: other.id, placement: .at(x: 400, y: 0))
        }
        let info = try store.boardInfo(home.id)
        XCTAssertEqual(info.children.map(\.id), [child.id])
        XCTAssertTrue(info.backlinks.contains { $0.kind == .wiki && $0.snippet?.contains("[[Inicio]]") == true })
        XCTAssertTrue(info.linksTo.contains { $0.id == other.id })

        harness.open(home)
        app.toggleInspector(.info)
        XCTAssertEqual(app.inspector, .info)
        app.toggleInspector(.activity)
        XCTAssertEqual(app.inspector, .activity)
        app.toggleInspector(.activity)
        XCTAssertNil(app.inspector)
    }

    // MARK: Board map

    func testBoardGraphLayoutAndReferences() throws {
        let root = try harness.makeBoard("Raíz")
        let a = try harness.makeBoard("A", parent: root.id)
        let b = try harness.makeBoard("B", parent: root.id)
        let solo = try harness.makeBoard("Suelto")
        try store.write(actor: Actor.user) { w in
            try w.addRef(to: a.id, targetBoardId: b.id)
            try w.addRef(to: solo.id, targetBoardId: root.id)
            try w.addRef(to: root.id, targetBoardId: a.id) // along a child edge: not duplicated
            try w.addNote(to: b.id, text: "[[Suelto]]")
        }
        let graph = try BoardGraph.load(from: store)
        XCTAssertEqual(graph.nodes.count, 4)
        let rootNode = try XCTUnwrap(graph.node(root.id))
        let aNode = try XCTUnwrap(graph.node(a.id)), bNode = try XCTUnwrap(graph.node(b.id))
        XCTAssertEqual(rootNode.depth, 0)
        XCTAssertEqual(aNode.position.y, 1)
        XCTAssertEqual(rootNode.position.x, (aNode.position.x + bNode.position.x) / 2, "parents are centered over children")
        let edges = Set(graph.edges)
        XCTAssertTrue(edges.contains(.init(from: root.id, to: a.id, kind: .child)))
        XCTAssertTrue(edges.contains(.init(from: a.id, to: b.id, kind: .ref)))
        XCTAssertTrue(edges.contains(.init(from: solo.id, to: root.id, kind: .ref)))
        XCTAssertTrue(edges.contains(.init(from: b.id, to: solo.id, kind: .ref)), "wiki links count as references")
        XCTAssertFalse(edges.contains(.init(from: root.id, to: a.id, kind: .ref)))

        let placement = BoardMapPlacement(graph: graph, size: CGSize(width: 220, height: 150))
        for node in graph.nodes {
            let p = placement.point(for: node)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 220, height: 150).contains(p), "\(node.title) at \(p)")
        }
    }

    // MARK: Minimap

    func testMinimapGeometry() {
        let content = CGRect(x: -100, y: 0, width: 2000, height: 500)
        let visible = CGRect(x: 0, y: 0, width: 800, height: 600)
        let geometry = MinimapGeometry(content: content, visible: visible, size: CGSize(width: 190, height: 124))
        XCTAssertEqual(geometry.world.width / geometry.world.height, 190.0 / 124.0, accuracy: 0.001)
        XCTAssertTrue(geometry.world.contains(content))
        XCTAssertTrue(geometry.world.contains(visible))
        let mapped = geometry.toMinimap(content)
        XCTAssertGreaterThanOrEqual(mapped.minX, 0)
        XCTAssertLessThanOrEqual(mapped.maxX, 190.001)
        let back = geometry.toWorld(CGPoint(x: mapped.midX, y: mapped.midY))
        XCTAssertEqual(back.x, content.midX, accuracy: 0.01)
        XCTAssertEqual(back.y, content.midY, accuracy: 0.01)
    }

    func testMinimapClickCentersViewport() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        app.centerViewport(on: CGPoint(x: 1000, y: 500))
        let center = app.canvas.visibleCenter
        XCTAssertEqual(center.x, 1000, accuracy: 0.01)
        XCTAssertEqual(center.y, 500, accuracy: 0.01)
    }

    // MARK: Export

    func testExportFileNamesAndData() async throws {
        XCTAssertEqual(AppModel.exportFileName(title: "Plan: Q1/Q2", format: .md), "Plan- Q1-Q2.md")
        XCTAssertEqual(AppModel.exportFileName(title: "  ", format: .lienzo), "Tablero.lienzo")
        XCTAssertEqual(AppModel.exportFileName(title: "Mapa", format: .json), "Mapa.json")
        let long = AppModel.exportFileName(title: String(repeating: "Investigación ", count: 20), format: .md)
        XCTAssertTrue(long.hasSuffix("….md"), long)
        XCTAssertLessThanOrEqual(long.decomposedStringWithCanonicalMapping.utf8.count, 255)

        let board = try harness.makeBoard("Exportable")
        try harness.makeBoard("Sub", parent: board.id)
        try harness.addNote("Contenido exportado", on: board, at: .zero)
        let md = String(decoding: try app.exportData(boardId: board.id, format: .md, withChildren: false), as: UTF8.self)
        XCTAssertTrue(md.hasPrefix("# Exportable"))
        XCTAssertTrue(md.contains("Contenido exportado"))
        let archive = try LienzoArchive.decode(try app.exportData(boardId: board.id, format: .lienzo, withChildren: true))
        XCTAssertEqual(archive.boards.count, 2)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-export-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        await app.writeExport(boardId: board.id, format: .json, withChildren: false, to: url)
        XCTAssertEqual(app.statusMessage?.text, "Exportado a \(url.lastPathComponent)")
        XCTAssertEqual(try LienzoArchive.decode(Data(contentsOf: url)).root, board.id)
    }
}
