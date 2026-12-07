import Foundation
import LienzoCore
import UIKit
import XCTest

/// An `AppModel` over a fresh temporary library (never the user's library), as the iPad app
/// builds it (`PadBootstrap`), with the touch-mode interceptor installed.
@MainActor
final class PadHarness {
    let home: URL
    /// Released by `tearDown()` (closing the SQLite connections) before the library is deleted.
    private(set) var store: LienzoStore!
    private(set) var app: AppModel!

    init(canvasSize: CGSize = CGSize(width: 1194, height: 790)) throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("lienzo-pad-tests-\(UUID().uuidString)", isDirectory: true)
        store = try LienzoStore(location: PadLibrary.appLocation(environment: ["LIENZO_HOME": home.path]))
        app = AppModel(library: LibraryModel(store: store))
        app.cardTapInterceptor = { [weak app] id in app?.handleTouchModeTap(id) ?? false }
        app.canvas.canvasSize = canvasSize
    }

    /// Stops the model, releases the store and deletes the library. The connections must be closed
    /// first: SQLite logs "vnode unlinked while in use" for database files deleted while open.
    /// Tasks the model started (imports, toasts) may hold it for a moment: wait for the store to go.
    func tearDown() {
        app?.library.stop()
        weak var released = store
        app = nil
        store = nil
        _ = waitUntil(timeout: 2) { released == nil }
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    func makeBoard(_ title: String = "Tablero", parent: String? = nil, open: Bool = true) throws -> Board {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: title, parentId: parent) }.value.board
        app.library.refreshBoardList()
        if open { app.open(boardId: board.id, recordHistory: true) }
        return board
    }

    @discardableResult
    func addNote(_ text: String, on board: Board, at point: CGPoint, actor: String = Actor.user) throws -> Item {
        let item = try store.write(actor: actor) {
            try $0.addNote(to: board.id, text: text, placement: .at(x: Double(point.x), y: Double(point.y)))
        }.value
        app.reloadCurrentBoard()
        return item
    }

    func items(on boardId: String) throws -> [Item] {
        try store.items(in: boardId)
    }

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

/// A small PNG (`width`×`height`, solid color) for image tests.
func makePNG(width: Int = 40, height: Int = 30, color: UIColor = .systemTeal) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
        color.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
}
