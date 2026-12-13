import Foundation
@_spi(Lecturas) import LibretaCore
import LecturasCore

/// A temporary Lecturas library shared by the UI test runner and the app under test (never the user's library).
///
/// Layout of `root` (a fresh `mkdtemp` directory under /private/tmp, which the sandboxed runner may use thanks to
/// LecturasUITests.entitlements and the unsandboxed Debug app can read):
/// - `home/`    — `LECTURAS_HOME` of the app (and of the runner's own connection);
/// - `libreta/` — `LIBRETA_HOME` of a test Libreta (CA8);
/// - `files/`   — books the app «opens» (`LECTURAS_UI_TEST_OPEN`);
/// - `exports/` — where the app «saves» (`LECTURAS_UI_TEST_SAVE_DIR`);
/// - `perf/`    — `LECTURAS_PERF_LOG`.
final class SharedLibrary {
    let root: URL
    let home: URL
    let libretaHome: URL
    let files: URL
    let exports: URL
    let perf: URL
    private var openLibrary: Library?

    /// The runner's own connection (seeding and checks; the app has its own).
    var library: Library {
        guard let openLibrary else { preconditionFailure("the test library was already removed") }
        return openLibrary
    }

    init() throws {
        root = try Self.makeTemporaryDirectory()
        home = root.appendingPathComponent("home", isDirectory: true)
        libretaHome = root.appendingPathComponent("libreta", isDirectory: true)
        files = root.appendingPathComponent("files", isDirectory: true)
        exports = root.appendingPathComponent("exports", isDirectory: true)
        perf = root.appendingPathComponent("perf", isDirectory: true)
        for dir in [home, libretaHome, files, exports, perf] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        openLibrary = try Library(home: home)
    }

    private static func makeTemporaryDirectory() throws -> URL {
        var template = Array("/private/tmp/lecturas-uitests.XXXXXX".utf8CString)
        let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let pointer = mkdtemp(buffer.baseAddress!) else { return nil }
            return String(cString: pointer)
        }
        guard let created else { throw LibretaError(.io, "cannot create a temporary library directory") }
        return URL(fileURLWithPath: created, isDirectory: true)
    }

    func remove() {
        openLibrary = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// Copies the database into `directory` (failure artifacts).
    func copyDatabase(to directory: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.pathExtension.hasPrefix("db") || item.lastPathComponent.contains(".db") {
            try? FileManager.default.copyItem(at: item, to: directory.appendingPathComponent(item.lastPathComponent))
        }
    }

    // MARK: Seeding

    /// Writes `data` into `files/`.
    @discardableResult
    func write(_ name: String, _ data: Data) throws -> URL {
        let url = files.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// Imports files into the library (as `lecturas add` would), optionally indexing their text.
    @discardableResult
    func add(_ urls: [URL], index: Bool = true) throws -> [Book] {
        let r = Importer.run(library, paths: urls, options: ImportOptions(minimumFreeBytes: 0))
        if index { try Indexer(library: library, owner: "uitest").runAll() }
        return r.compactMap(\.book)
    }

    /// A PDF of `pages` filler pages («Pagina k» on top, 20 lines of text), imported.
    @discardableResult
    func addPDF(_ title: String, author: String = "Ana Pérez", pages: Int, extra: [Int: String] = [:], index: Bool = true,
                category: String? = nil, tags: [String] = []) throws -> Book {
        let name = title.replacingOccurrences(of: " ", with: "-") + ".pdf"
        let url = try write(name, Fixtures.pdf(pages: Fixtures.textPages(pages, extra: extra), title: title, author: author))
        guard var b = try add([url], index: index).first else { throw LibretaError(.invalid, "no se cargó \(name)") }
        if category != nil || !tags.isEmpty {
            b = try library.edit(b.id, BookEdit(category: category, addTags: tags)).book
        }
        return b
    }

    /// A staged fixture (`make ui-cli` copies them to /private/tmp/lecturas-e2e-corpus), imported.
    @discardableResult
    func addFixture(_ name: String) throws -> Book {
        let corpus = ProcessInfo.processInfo.environment["LECTURAS_CORPUS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lecturas-e2e-corpus"
        let src = URL(fileURLWithPath: corpus).appendingPathComponent(name)
        let dst = files.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.copyItem(at: src, to: dst)
        guard let b = try add([dst]).first else { throw LibretaError(.invalid, "no se cargó \(name)") }
        return b
    }

    func book(_ id: String) throws -> Book? { try library.book(id: id) }
}
