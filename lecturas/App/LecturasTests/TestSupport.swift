import Foundation
import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore

/// The `lecturas/` folder (App/LecturasTests/TestSupport.swift → three levels up).
let lecturasRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// A Libreta launcher that records hand-offs (CA8, CA14 logic tests): `available` false = Libreta missing.
@MainActor
final class FakeLauncher: LibretaLauncher {
    var available = true
    /// iPad: the user picked another app in the open-in menu (its bundle id).
    var otherApp: String?
    var opened: [(url: URL, activate: Bool)] = []
    var activations = 0
    /// Copies of what was handed over (the outbox file may be replaced by the next send).
    var received: [Data] = []

    var isAvailable: Bool { available }

    func open(_ url: URL, activate: Bool) async throws -> Bool {
        guard available else { return false }
        if let otherApp { throw SentToOtherApp(application: otherApp) }
        opened.append((url, activate))
        received.append((try? Data(contentsOf: url)) ?? Data())
        return true
    }

    func activate() { activations += 1 }
}

/// File panels replaced by fixed answers.
@MainActor
final class FakeServices: PlatformServices {
    var books: [URL] = []
    var image: URL?
    var folder: URL?
    var saveDirectory: URL
    var saved: [URL] = []
    var copied: [String] = []

    init(saveDirectory: URL) { self.saveDirectory = saveDirectory }

    func chooseBooks() async -> [URL] { books }
    func chooseImage() async -> URL? { image }
    func chooseFolder(prompt: String) async -> URL? { folder }

    func saveFile(suggestedName: String, kind: FileKind, write: (URL) throws -> Void) async throws -> URL? {
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        let url = saveDirectory.appendingPathComponent(suggestedName)
        try write(url)
        saved.append(url)
        return url
    }

    func copyText(_ text: String) { copied.append(text) }
    func reveal(_ url: URL) {}
}

/// A whole app model on a temporary library (LECTURAS_HOME = a fresh temp dir) with fake panels and launcher.
@MainActor
final class TestApp {
    let root: URL
    let inputs: URL
    let library: Library
    let app: AppModel
    let launcher = FakeLauncher()
    let services: FakeServices

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lecturas-apptest-\(UUID().uuidString)")
        inputs = root.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        library = try Library(home: root.appendingPathComponent("home"))
        services = FakeServices(saveDirectory: root.appendingPathComponent("saved"))
        TestApp.resetDefaults()
        app = try AppModel(library: library, services: services, launcher: launcher)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Per-device settings the models remember, back to their defaults.
    static func resetDefaults() {
        let d = UserDefaults.standard
        for k in d.dictionaryRepresentation().keys where k.hasPrefix("reader.") || k.hasPrefix("library.") || k.hasPrefix("notes.")
            || k.hasPrefix("settings.") {
            d.removeObject(forKey: k)
        }
    }

    func write(_ name: String, _ data: Data) throws -> URL {
        let u = inputs.appendingPathComponent(name)
        try data.write(to: u)
        return u
    }

    /// Imports files through the core (the same pipeline the app's batch uses) and indexes them.
    @discardableResult
    func add(_ urls: [URL], index: Bool = true) throws -> [Book] {
        let r = Importer.run(library, paths: urls, options: ImportOptions(minimumFreeBytes: 0))
        if index { try Indexer(library: library, owner: "test").runAll() }
        app.libraryModel.reload()
        return r.compactMap(\.book)
    }

    /// A PDF of `pages` filler pages (extra lines per page) imported into the library.
    func addPDF(_ name: String, title: String, author: String, pages: Int, extra: [Int: String] = [:], index: Bool = true) throws -> Book {
        let url = try write(name, Fixtures.pdf(pages: Fixtures.textPages(pages, extra: extra), title: title, author: author))
        guard let b = try add([url], index: index).first else { throw LibretaError(.invalid, "no se cargó \(name)") }
        return b
    }

    func addEPUB(_ name: String, title: String, author: String, chapters: [String]) throws -> Book {
        let url = inputs.appendingPathComponent(name)
        try Fixtures.epub(at: url, title: title, author: author, chapters: chapters)
        guard let b = try add([url]).first else { throw LibretaError(.invalid, "no se cargó \(name)") }
        return b
    }

    /// Opens the reader on a book and returns its model.
    func open(_ book: Book, at locator: Locator? = nil, search: String? = nil) throws -> ReaderModel {
        app.openReader(book.id, at: locator, search: search)
        // EPUBs are prepared off the main thread first (AppModel.opening).
        let end = Date().addingTimeInterval(30)
        while app.opening != nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard let r = app.reader else { throw LibretaError(.invalid, app.alert?.message ?? "el lector no abrió") }
        return r
    }
}

extension XCTestCase {
    /// Spins the main run loop until `condition` holds (or fails after `timeout`).
    @MainActor
    func waitUntil(_ what: String, timeout: TimeInterval = 15, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)")
    }
}
