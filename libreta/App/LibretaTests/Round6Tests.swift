import LibretaCore
import XCTest

/// Review round 6 (Mac and iPad, shared code): typed text on ruled paper, the Papelera's page rows, plurals, store
/// refusals of typed text, and search inside scanned (OCR) PDFs.
@MainActor
final class Round6Tests: XCTestCase {
    var lib: TempLibrary!

    override func setUp() async throws { lib = try TempLibrary() }
    override func tearDown() async throws { lib = nil }

    // MARK: Text on ruled paper

    private func rules(_ paper: PaperSpec) -> [Double] {
        PaperGeometry.layout(for: paper).lines.filter { $0.role == .rule }.map(\.from.y)
    }

    private func firstBaseline(_ data: TextData) -> Double { data.frame.y + CoreTextBoxDrawer.firstBaselineOffset(data) }

    /// Finding (low): a text box created on ruled paper did not sit on the ruling. Its first baseline now lands on the
    /// rule under the click (the first rule at or below it), also after it is stored.
    func testNewTextOnRuledPaperSitsOnTheRuleUnderTheTap() throws {
        let paper = PaperSpec.default
        XCTAssertEqual(paper.template, .ruledMedium)
        let m = try lib.editor(paper: paper)
        let page = m.pages[0].id
        let ys = rules(paper)
        let spacing = 7.1 * PaperGeometry.pointsPerMillimeter
        for tap in [ys[3] - spacing + 1, ys[3] - spacing / 2, ys[3] - 0.5, ys[3]] {
            m.beginNewText(pageId: page, at: Point(80, tap))
            let session = try XCTUnwrap(m.textSession)
            XCTAssertEqual(firstBaseline(session.data), ys[3], accuracy: 0.01, "tap at \(tap): on the rule under it")
            m.cancelText()
        }
        m.beginNewText(pageId: page, at: Point(80, ys[5] - 4))
        m.commitText("Renglón")
        let stored = try XCTUnwrap(try lib.store.elements(pageId: page).compactMap { e -> TextData? in
            if case .text(let d) = e.content { return d } else { return nil }
        }.first)
        XCTAssertEqual(firstBaseline(stored), ys[5], accuracy: 0.01, "the stored box keeps its baseline on the rule")
    }

    func testRuledSnappingCanBeTurnedOffAndLeavesOtherPapersAlone() throws {
        let tools = ToolState(defaults: nil)
        tools.snapTextToRules = false
        let m = try lib.editor(paper: .default, tools: tools)
        m.beginNewText(pageId: m.pages[0].id, at: Point(80, 133))
        XCTAssertEqual(m.textSession?.data.frame.y, 133, "«Ajustar a los renglones» off: the box starts at the click")
        m.cancelText()

        let blank = PaperSpec(template: .blank, color: .white, size: .a4, orientation: .portrait)
        let b = try lib.editor(paper: blank)
        b.beginNewText(pageId: b.pages[0].id, at: Point(80, 133))
        XCTAssertEqual(b.textSession?.data.frame.y, 133, "blank paper has no rules")
        b.cancelText()

        // Above the first rule (the header band, 25 mm) by more than a spacing: the box starts where clicked.
        let ruled = try lib.editor(paper: .default)
        ruled.beginNewText(pageId: ruled.pages[0].id, at: Point(80, 20))
        XCTAssertEqual(ruled.textSession?.data.frame.y, 20)
    }

    func testSnapSettingIsPersistedAndDefaultsToOn() throws {
        let suite = "libreta.tests.snap.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ToolState(defaults: defaults).snapTextToRules)
        let t = ToolState(defaults: defaults)
        t.snapTextToRules = false
        XCTAssertFalse(ToolState(defaults: defaults).snapTextToRules)
        // Settings saved before the option existed decode with it on.
        t.tool = .pencil
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(defaults.data(forKey: ToolState.defaultsKey))) as? [String: Any])
        XCTAssertNotNil(stored.removeValue(forKey: "snapTextToRules"))
        defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: ToolState.defaultsKey)
        let loaded = ToolState(defaults: defaults)
        XCTAssertEqual(loaded.tool, .pencil, "the old settings still load")
        XCTAssertTrue(loaded.snapTextToRules)
    }

    // MARK: Papelera and plurals

    /// Leftover of round 5: Mac and iPad rows said «Página de «…»»; Android shows the page's former position.
    func testTrashedPagesShowTheNumberTheyHad() throws {
        let m = try lib.editor(pages: 5)
        let ids = m.pages.map(\.id)
        try lib.store.deletePages([ids[1]])
        try lib.store.deletePages([ids[3]])
        let library = LibraryModel(store: lib.store)
        library.section = .trash
        XCTAssertEqual(Set(library.trash.pages.map(\.id)), [ids[1], ids[3]])
        let second = try XCTUnwrap(library.trash.pages.first { $0.id == ids[1] })
        let fourth = try XCTUnwrap(library.trash.pages.first { $0.id == ids[3] })
        XCTAssertEqual(library.trash.pageName(second), "Página 2 de «Prueba»")
        XCTAssertEqual(library.trash.pageName(fourth), "Página 4 de «Prueba»")
    }

    func testPurgeDaysAsAndroid() {
        let day: Int64 = 86_400_000
        let now: Int64 = 1_796_000_000_000
        XCTAssertEqual(LibraryFormat.purge(deletedAt: now, now: now), "Se elimina en 30 días")
        XCTAssertEqual(LibraryFormat.purge(deletedAt: now - day / 2, now: now), "Se elimina en 30 días", "rounded up")
        XCTAssertEqual(LibraryFormat.purge(deletedAt: now - 28 * day - 1, now: now), "Se elimina en 2 días")
        XCTAssertEqual(LibraryFormat.purge(deletedAt: now - 29 * day, now: now), "Se elimina mañana")
        XCTAssertEqual(LibraryFormat.purge(deletedAt: now - 30 * day, now: now), "Se elimina hoy")
        XCTAssertEqual(LibraryFormat.purge(deletedAt: now - 40 * day, now: now), "Se elimina hoy")
        XCTAssertNil(LibraryFormat.purge(deletedAt: nil, now: now))
    }

    /// Leftover of round 5: folder labels said «1 elementos» on Mac and iPad.
    func testOneItemIsSingular() {
        XCTAssertEqual(LibraryFormat.items(1), "1 elemento")
        XCTAssertEqual(LibraryFormat.items(0), "0 elementos")
        XCTAssertEqual(LibraryFormat.items(7), "7 elementos")
        XCTAssertTrue(TrashConfirmation.emptyTrash(count: 1).message.hasSuffix("(1 elemento)."))
    }

    // MARK: Store refusals of typed text

    /// Leftover of round 5: when the store refuses the text being typed (another window trashed its page), the
    /// refusal is shown with the core's words, in the editor and — when the editor closes with it — in the app.
    func testRefusedTextIsReported() throws {
        let m = try lib.editor(pages: 2)
        let page = m.pages[1].id
        m.beginNewText(pageId: page, at: Point(80, 200))
        try lib.store.deletePages([page])   // another session
        m.commitText("Hola")
        let message = try XCTUnwrap(m.message)
        XCTAssertEqual(message.kind, .error)
        XCTAssertTrue(message.text.hasPrefix("No se pudo guardar el texto: "), message.text)
        XCTAssertTrue(message.text.contains("Papelera"), message.text)
    }

    func testClosingTheEditorKeepsARefusalInTheAppBanner() throws {
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "tests", persistTools: false)
        let store = try XCTUnwrap(app.store)
        let nb = try store.createNotebook(title: "Cierre", paper: .default)
        app.openNotebook(nb.id)
        let editor = try XCTUnwrap(app.editor)
        _ = editor.addPage(after: editor.pages[0].id)
        let page = editor.pages[1].id
        editor.beginNewText(pageId: page, at: Point(80, 200))
        editor.textSession?.data.markdown = "Escrito antes de volver"
        try store.deletePages([page])
        XCTAssertNil(app.message)
        app.closeEditor()
        let message = try XCTUnwrap(app.message, "the refusal outlives the editor")
        XCTAssertTrue(message.text.contains("Papelera"), message.text)

        // A normal close says nothing.
        app.message = nil
        app.openNotebook(nb.id)
        let again = try XCTUnwrap(app.editor)
        again.beginNewText(pageId: again.pages[0].id, at: Point(80, 200))
        again.textSession?.data.markdown = "Bien"
        app.closeEditor()
        XCTAssertNil(app.message)
    }

    // MARK: Search inside scanned PDFs

    /// The user's scanned book (Acrobat Paper Capture): its OCR text is invisible Identity-H text inside a Form
    /// XObject. Imported through the apps' path, its words are found by the library search.
    func testOCRTextInsideFormXObjectsIsSearchable() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("conformance/pdf/files/forms-ocr.pdf")
        let library = LibraryModel(store: lib.store)
        let nb = try XCTUnwrap(library.importFile(file), library.message?.text ?? "")
        for query in ["Cauchy-Riemann", "analítica", "analitica"] {
            library.searchText = query
            XCTAssertEqual(library.searchResults.map(\.hit.notebookId), [nb.id], query)
            XCTAssertEqual(library.searchResults.first?.hit.kind, .pdf, query)
        }
    }
}
