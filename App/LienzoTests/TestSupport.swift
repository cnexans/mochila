import AppKit
import Foundation
import LienzoCore
import XCTest

/// An `AppModel` over a fresh temporary library (never the user's library).
@MainActor
final class AppHarness {
    let home: URL
    let store: LienzoStore
    let app: AppModel

    init(canvasSize: CGSize = CGSize(width: 1200, height: 800)) throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("lienzo-app-tests-\(UUID().uuidString)", isDirectory: true)
        store = try LienzoStore(home: home)
        app = AppModel(library: LibraryModel(store: store))
        app.canvas.canvasSize = canvasSize
    }

    func start() { app.start() }

    func tearDown() {
        app.library.stop()
        try? FileManager.default.removeItem(at: home)
    }

    /// Creates a root board as the user and opens it.
    @discardableResult
    func makeBoard(_ title: String = "Tablero", parent: String? = nil) throws -> Board {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: title, parentId: parent) }.value.board
        app.library.refreshBoardList()
        return board
    }

    func open(_ board: Board) {
        app.open(boardId: board.id, recordHistory: true)
    }

    @discardableResult
    func addNote(_ text: String, on board: Board, at point: CGPoint, actor: String = Actor.user) throws -> Item {
        let item = try store.write(actor: actor) {
            try $0.addNote(to: board.id, text: text, placement: .at(x: Double(point.x), y: Double(point.y)))
        }.value
        app.reloadCurrentBoard()
        return item
    }

    /// Screen point of a world point with the current viewport.
    func screen(_ world: CGPoint) -> CGPoint { app.canvas.viewport.toScreen(world) }

    /// Runs the main run loop until `condition` holds or `timeout` elapses.
    func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return true
    }
}
