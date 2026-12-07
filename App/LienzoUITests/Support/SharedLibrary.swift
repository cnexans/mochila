import Foundation
import ImageIO
import LienzoCore
import UniformTypeIdentifiers
import XCTest

/// A temporary Lienzo library shared by the UI test runner and the app under test.
///
/// Layout of `root` (a fresh `mkdtemp` directory):
/// - `library/` — the `LIENZO_HOME` passed to the app (and to the CLI when it acts as the agent);
/// - `files/`   — images, archives and exports used by the test.
///
/// The UI test runner is sandboxed by Xcode. `LienzoUITests.entitlements` grants it read-write access
/// to `/private/tmp`, so the directory is created there: both the runner (seeding, agent writes,
/// verification) and the non-sandboxed app can use it, without the "access data from other apps"
/// prompt a runner container path would trigger.
final class SharedLibrary {
    /// Actor used for seeding (cards that exist before the app starts).
    static let seedActor = Actor.user

    let root: URL
    let home: URL
    let files: URL
    /// The runner's own connection to the library (reads and seeding; the app has its own). Closed by
    /// `remove()`: deleting the files of a database that is still open makes SQLite log "vnode unlinked
    /// while in use".
    var store: LienzoStore {
        guard let openStore else { preconditionFailure("the test library was already removed") }
        return openStore
    }
    private var openStore: LienzoStore?

    init() throws {
        root = try Self.makeTemporaryDirectory()
        home = root.appendingPathComponent("library", isDirectory: true)
        files = root.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        openStore = try LienzoStore(home: home)
    }

    /// `mkdtemp` under `/private/tmp` (shared with the app). Falls back to the runner's temporary
    /// directory when the sandbox exception is missing.
    private static func makeTemporaryDirectory() throws -> URL {
        for base in ["/private/tmp", NSTemporaryDirectory()] {
            var template = Array((base as NSString).appendingPathComponent("lienzo-uitests.XXXXXX").utf8CString)
            let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
                guard let pointer = mkdtemp(buffer.baseAddress!) else { return nil }
                return String(cString: pointer)
            }
            if let created { return URL(fileURLWithPath: created, isDirectory: true) }
        }
        throw LienzoError(.io, "cannot create a temporary library directory")
    }

    /// Closes the runner's connection, then removes the directory (call after the app terminated).
    func remove() {
        openStore = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Seeding (actor `user`, before the app is launched)

    @discardableResult
    func seed<T>(_ intent: String = "seed", _ body: (Writer) throws -> T) throws -> T {
        try store.write(actor: Self.seedActor, intent: intent, body).value
    }

    /// Creates a root board (or a child board when `parent` is given) and returns it.
    @discardableResult
    func makeBoard(_ title: String, parent: String? = nil) throws -> Board {
        try seed { try $0.createBoard(title: title, parentId: parent).board }
    }

    @discardableResult
    func makeNote(_ board: String, _ text: String, at point: (Double, Double)? = nil, color: ItemColor? = nil) throws -> Item {
        try seed { w in
            try w.addNote(to: board, text: text, color: color,
                          placement: point.map { Placement.at(x: $0.0, y: $0.1) } ?? .auto)
        }
    }

    /// Writes a PNG of `width`×`height` pixels filled with `rgb` into `files/` and returns its URL.
    func makePNG(named name: String, width: Int, height: Int, rgb: (CGFloat, CGFloat, CGFloat)) throws -> URL {
        let url = files.appendingPathComponent(name)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw LienzoError(.io, "cannot create a bitmap context")
        }
        context.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A white diagonal band, so every image has distinct content (and a distinct sha256).
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.8)
        context.setLineWidth(CGFloat(max(4, width / 20)))
        context.strokeLineSegments(between: [CGPoint(x: 0, y: 0), CGPoint(x: width, y: height)])
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LienzoError(.io, "cannot encode \(name)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw LienzoError(.io, "cannot write \(name)") }
        return url
    }

    // MARK: - Reads

    func items(on boardId: String) -> [Item] {
        (try? store.items(in: boardId)) ?? []
    }

    func item(_ id: String) -> Item? {
        try? store.item(id)
    }

    func board(_ id: String) -> Board? {
        try? store.board(id)
    }

    /// Polls the database (the app writes from another process) until `condition` returns a value.
    func wait<T>(timeout: TimeInterval, poll: TimeInterval = 0.1, _ condition: () throws -> T?) -> T? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let value = try? condition() { return value }
            RunLoop.current.run(until: Date().addingTimeInterval(poll))
        } while Date() < deadline
        return try? condition()
    }

    /// Waits until `board` has at least `count` live cards of `kind` that were not in `excluding`.
    func waitForNewItems(on board: String, kind: ItemKind? = nil, count: Int, excluding: Set<String>,
                         timeout: TimeInterval = 10) -> [Item]? {
        wait(timeout: timeout) { () -> [Item]? in
            let found = items(on: board).filter { !excluding.contains($0.id) && (kind == nil || $0.kind == kind) }
            return found.count >= count ? found : nil
        }
    }

    // MARK: - Failure artifacts

    /// Copies the SQLite files (+ WAL/SHM) to `directory`.
    func copyDatabase(to directory: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = store.location.databaseURL
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: database.path + suffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            let target = directory.appendingPathComponent(source.lastPathComponent)
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: source, to: target)
        }
    }
}
