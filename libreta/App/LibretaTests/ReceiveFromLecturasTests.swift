import LibretaCore
import XCTest

/// LR7 (docs/SPEC.md «Receiving notes from Lecturas»), shared by the Mac and iPad logic tests: a package another app
/// sends reaches `AppModel.open(urls:)` (Mac: «Abrir con → Libreta», `NSWorkspace.open(_:withApplicationAt:)`,
/// double click; iPad: `onOpenURL` from «Abrir en Libreta» / «Copiar en Libreta», Files, AirDrop), which receives it
/// through `openArchive`, opens the notebook at the first appended page and shows the confirmation banner.
/// The packages are written the way Lecturas writes them: LibretaCore's sender API (`exportPages(append:)`).
@MainActor
final class ReceiveFromLecturasTests: XCTestCase {
    private var lib: ReceiveTestLibrary!
    private var sender: LecturasSender!

    override func setUp() async throws {
        lib = try ReceiveTestLibrary()
        sender = try LecturasSender(title: "Física universitaria")
    }

    override func tearDown() async throws {
        lib = nil
        sender = nil
    }

    func testFirstPackageCreatesTheNotebookAndOpensItsFirstPage() throws {
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "tests", persistTools: false)
        app.open(urls: [try sender.package(sheets: 2)])
        let editor = try XCTUnwrap(app.editor)
        XCTAssertEqual(editor.notebook.title, "Notas — Física universitaria")
        XCTAssertEqual(editor.pages.count, 2)
        XCTAssertEqual(editor.currentPageIndex, 0)
        XCTAssertEqual(app.message?.kind, .notice)
        XCTAssertEqual(app.message?.text, "Se creó «Notas — Física universitaria» con 2 páginas de Lecturas")
        XCTAssertEqual(try lib.store.notebookLinks().map(\.notebookId), [editor.notebook.id])
    }

    /// With the notebook open (and a page the user added), a later package appends after it: the editor reloads and
    /// shows the first new page; the same package again opens the last page and says nothing new arrived.
    func testLaterPackagesAppendAndTheOpenEditorReloads() throws {
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "tests", persistTools: false)
        app.open(urls: [try sender.package(sheets: 2)])
        let first = try XCTUnwrap(app.editor)
        _ = first.addPage(after: first.pages.last?.id)
        XCTAssertEqual(first.pages.count, 3)

        let later = try sender.package(sheets: 3)
        app.open(urls: [later])
        let editor = try XCTUnwrap(app.editor)
        XCTAssertEqual(editor.notebook.id, first.notebook.id)
        XCTAssertEqual(editor.pages.count, 4, "2 received + the user's page + 1 new")
        XCTAssertEqual(editor.currentPageIndex, 3, "opens at the first appended page")
        XCTAssertEqual(app.message?.text, "Se agregó 1 página de Lecturas a «Notas — Física universitaria»")

        app.message = nil
        app.open(urls: [later])
        let again = try XCTUnwrap(app.editor)
        XCTAssertEqual(again.pages.count, 4)
        XCTAssertEqual(again.currentPageIndex, 3, "nothing new: the last page")
        XCTAssertEqual(app.message?.text, "Ya estaban en «Notas — Física universitaria»: 3 páginas de Lecturas")
        XCTAssertEqual(try lib.store.notebooks(.all).count, 1)
    }

    /// Plain `.libreta` files still import as new notebooks; a malformed package is refused with the Spanish error
    /// and changes nothing; the library's «Importar .libreta…» receives too (banner in the library).
    func testPlainFilesMalformedPackagesAndLibraryImport() throws {
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "tests", persistTools: false)
        let plain = try sender.package(sheets: 1, append: false)
        app.open(urls: [plain])
        XCTAssertEqual(app.editor?.notebook.title, "Notas — Física universitaria")
        XCTAssertNotEqual(app.message?.kind, .error)
        XCTAssertEqual(try lib.store.notebookLinks(), [])
        app.closeEditor()

        let bad = try sender.package(sheets: 1, notebookKey: "clave con espacios")
        app.open(urls: [bad])
        XCTAssertNil(app.editor)
        XCTAssertEqual(app.message?.kind, .error)
        XCTAssertEqual(app.message?.text, "No se pudo importar la libreta: El archivo .libreta no es válido: append.notebookKey no es válido")
        XCTAssertEqual(try lib.store.notebooks(.all).count, 1)

        let library = try XCTUnwrap(app.library)
        XCTAssertNotNil(library.importFile(try sender.package(sheets: 2)))
        XCTAssertEqual(library.message?.text, "Se creó «Notas — Física universitaria» con 2 páginas de Lecturas")
        XCTAssertEqual(library.lastReceive?.appendedPageIds.count, 2)
    }

    /// LibretaPad (`LSSupportsOpeningDocumentsInPlace = false`): iOS copies every received package into
    /// Documents/Inbox and the app deletes the copy once it is in the library; a file it could not import stays
    /// for the launch sweep; files outside the Inbox (the Mac, a file picked in place) are never touched.
    func testInboxCopiesAreDeletedOnceImported() throws {
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "tests", persistTools: false)
        let library = try XCTUnwrap(app.library)
        let inbox = lib.root.appendingPathComponent("Documents/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        library.inboxDirectory = inbox

        // Lecturas' «Enviar notas» as iOS delivers it: a copy inside Inbox, opened through `onOpenURL`.
        let received = inbox.appendingPathComponent("Notas — Física universitaria.libreta")
        try FileManager.default.copyItem(at: try sender.package(sheets: 2), to: received)
        app.open(urls: [received])
        XCTAssertEqual(app.editor?.pages.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: received.path), "the Inbox copy was left behind")

        // A refused package stays (the next launch sweeps it).
        let bad = inbox.appendingPathComponent("Notas — mal.libreta")
        try FileManager.default.copyItem(at: try sender.package(sheets: 1, notebookKey: "clave con espacios"), to: bad)
        app.open(urls: [bad])
        XCTAssertEqual(app.message?.kind, .error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bad.path))

        // Outside the Inbox nothing is deleted.
        let outside = try sender.package(sheets: 3)
        app.open(urls: [outside])
        XCTAssertEqual(app.editor?.pages.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))

        // The Mac never sets an Inbox.
        library.inboxDirectory = nil
        let notInbox = inbox.appendingPathComponent("otra.libreta")
        try FileManager.default.copyItem(at: try sender.package(sheets: 3), to: notInbox)
        app.open(urls: [notInbox])
        XCTAssertTrue(FileManager.default.fileExists(atPath: notInbox.path))
    }

    /// The launch sweep deletes what an earlier run left in the Inbox, but keeps a file that just arrived (the one this
    /// launch is about to receive through `onOpenURL`).
    func testInboxSweepKeepsFilesThatJustArrived() throws {
        let inbox = lib.root.appendingPathComponent("Documents/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let a = inbox.appendingPathComponent("Notas — A.libreta"), b = inbox.appendingPathComponent("Libro.pdf")
        try Data("x".utf8).write(to: a)
        try Data("%PDF-1.4".utf8).write(to: b)
        XCTAssertEqual(LibraryModel.sweepInbox(inbox), [], "just arrived: kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
        let removed = LibraryModel.sweepInbox(inbox, now: Date().addingTimeInterval(11 * 60))
        XCTAssertEqual(Set(removed.map(\.lastPathComponent)), ["Notas — A.libreta", "Libro.pdf"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inbox.path), [])
        XCTAssertEqual(LibraryModel.sweepInbox(lib.root.appendingPathComponent("no-existe")), [])

        XCTAssertTrue(LibraryModel.isInside(URL(fileURLWithPath: "/var/mobile/Documents/Inbox/x.libreta"),
                                            directory: URL(fileURLWithPath: "/var/mobile/Documents/Inbox")))
        XCTAssertFalse(LibraryModel.isInside(URL(fileURLWithPath: "/var/mobile/Documents/Inbox2/x.libreta"),
                                             directory: URL(fileURLWithPath: "/var/mobile/Documents/Inbox")))
        XCTAssertFalse(LibraryModel.isInside(URL(fileURLWithPath: "/var/mobile/Documents/Inbox"),
                                             directory: URL(fileURLWithPath: "/var/mobile/Documents/Inbox")))
    }
}

/// A throwaway library (never the user's).
final class ReceiveTestLibrary {
    let root: URL
    let store: LibretaStore

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-receive-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try LibretaStore(location: LibraryLocation(root: root))
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}

/// Writes packages the way Lecturas does: a notes notebook in its own library, exported with `append`
/// (`notebookKey` of the book, one `sheet:<id>:<hash>` key per page).
@MainActor
final class LecturasSender {
    let root: URL
    let store: LibretaStore
    let notebook: Notebook
    let title: String

    init(title: String) throws {
        self.title = title
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lecturas-sender-\(UUID().uuidString)")
        store = try LibretaStore(location: LibraryLocation(root: root.appendingPathComponent("library")))
        notebook = try store.createNotebook(title: "Notas — \(title)")
        try write(sheet: 1, on: try store.pages(notebookId: notebook.id)[0].id)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func write(sheet n: Int, on pageId: String) throws {
        _ = try store.addElements([.text(TextData(frame: Rect(x: 36, y: 36, w: 500, h: 60), markdown: "Hoja \(n)"))], pageId: pageId)
    }

    /// A package with the first `sheets` sheets (created on demand, each with a text).
    func package(sheets: Int, append: Bool = true, notebookKey: String = "lecturas-book:0123456789abcdef") throws -> URL {
        var pages = try store.pages(notebookId: notebook.id)
        while pages.count < sheets {
            try write(sheet: pages.count + 1, on: try store.addPage(notebookId: notebook.id, at: .end).id)
            pages = try store.pages(notebookId: notebook.id)
        }
        let chosen = Array(pages.prefix(sheets))
        let items = chosen.map { ArchiveAppend.Item(pageId: $0.id, key: "sheet:\($0.id):0000aaaa1111bbbb") }
        let a = append ? ArchiveAppend(notebookKey: notebookKey, title: "Notas — \(title)", source: "Lecturas", items: items) : nil
        let url = root.appendingPathComponent("Notas — \(title) \(UUID().uuidString.prefix(6)).libreta")
        if let a, !ArchiveAppend.isValidKey(a.notebookKey, max: ArchiveAppend.maxNotebookKey) {
            // The sender API refuses invalid keys: write the malformed package by hand.
            let valid = ArchiveAppend(notebookKey: "lecturas-book:x", title: a.title, source: a.source, items: items)
            var root = try JSONValue.parse(try store.exportPages(notebookId: notebook.id, pageIds: chosen.map(\.id), append: valid)).objectValue!
            var o = root["append"]!.objectValue!
            o["notebookKey"] = .string(notebookKey)
            root["append"] = .object(o)
            try CanonicalJSON.data(.object(root)).write(to: url)
        } else {
            try store.exportPages(notebookId: notebook.id, pageIds: chosen.map(\.id), append: a, to: url)
        }
        return url
    }
}
