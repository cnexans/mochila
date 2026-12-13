import AppKit
@_spi(Lecturas) import LibretaCore
import LecturasCore
import XCTest

/// Notes and Libreta hand-offs on the Mac (docs/SPEC.md CA7, CA8, CA14).
final class NotesUITests: LecturasUITestCase {
    private func drawOnSheet(_ dy: Double = 0) {
        let canvas = element(AXID.notesCanvas)
        XCTAssertTrue(canvas.waitForExistence(timeout: uiTimeout), "no notes canvas")
        let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.25 + dy))
        let b = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.3 + dy))
        a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .default, thenHoldForDuration: 0.05)
    }

    /// CA7: a sheet started on page 47 carries «p. 47»; its chip brings the reader back to page 47.
    func test_CA7_sheetOnPage47ReturnsThere() throws {
        let b = try shared.addPDF("Notas en la 47", pages: 60, index: false)
        launch(book: "\(b.id)@47")
        XCTAssertTrue(page(47).waitForExistence(timeout: 15))
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(element(AXID.notesPanel).waitForExistence(timeout: uiTimeout), "⇧⌘N did not open the notes")
        drawOnSheet()
        XCTAssertTrue(waitUntil { (try? self.shared.library.sheets(bookId: b.id).count) == 1 }, "the first stroke did not create the sheet")
        XCTAssertEqual(try shared.library.sheets(bookId: b.id).first?.refLabel, "p. 47")
        let chip = element(AXID.notesRefChip)
        XCTAssertTrue(axText(chip).contains("47"), axText(chip))
        // Go to the last page (End), then back with the chip.
        app.typeKey(.end, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.page(47).exists }, "End did not move the reader")
        // In Panel mode the sheet stays while reading on (D35); its chip goes back.
        XCTAssertTrue(axText(element(AXID.notesRefChip)).contains("47"), axText(element(AXID.notesRefChip)))
        click(AXID.notesRefChip)
        XCTAssertTrue(page(47).waitForExistence(timeout: uiTimeout), "the chip did not go back to page 47")
        saveScreenshot("ca7-sheet-p47")
    }

    /// The calco's header shows «Panel» as a button (review round 1: it was inside «···»), and it goes back.
    func test_calcoHeaderGoesBackToThePanel() throws {
        let b = try shared.addPDF("Calco y panel", pages: 8, index: false)
        launch(book: "\(b.id)@3")
        XCTAssertTrue(page(3).waitForExistence(timeout: 15))
        app.typeKey("n", modifierFlags: [.command, .shift])
        XCTAssertTrue(element(AXID.notesPanel).waitForExistence(timeout: uiTimeout), "⇧⌘N did not open the notes")
        click(AXID.notesModeCalco)
        let panel = element(AXID.calcoPanel)
        XCTAssertTrue(panel.waitForExistence(timeout: uiTimeout), "no «Panel» on the calco header")
        XCTAssertTrue(panel.isHittable)
        XCTAssertTrue(axText(element(AXID.calcoChip)).contains("Calco · p."), axText(element(AXID.calcoChip)))
        panel.click()
        XCTAssertTrue(element(AXID.notesPanel).waitForExistence(timeout: uiTimeout), "«Panel» did not bring the panel back")
        XCTAssertFalse(element(AXID.calcoPanel).exists)
    }

    /// CA14: without Libreta «Enviar notas» explains it and offers «Guardar paquete .libreta…» and «Exportar PDF…».
    func test_CA14_sendWithoutLibretaOffersThePackage() throws {
        let b = try shared.addPDF("Sin Libreta", pages: 10, index: false)
        _ = try NotesNotebook.createSheet(shared.library, bookId: b.id, reference: .pdf(page: 2, pageLabels: nil), text: "Idea")
        launch(book: "\(b.id)@2", environment: ["LECTURAS_TEST_NO_LIBRETA": "1"])
        app.typeKey("n", modifierFlags: [.command, .shift])
        click(AXID.notesSendMenu)
        app.menuItems["Enviar notas a Libreta"].firstMatch.click()
        let save = button("Guardar paquete .libreta…")
        XCTAssertTrue(save.waitForExistence(timeout: uiTimeout), "no «Guardar paquete .libreta…»")
        XCTAssertTrue(button("Exportar PDF…").exists, "no «Exportar PDF…»")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'necesitás tener Libreta'")).firstMatch.exists
                      || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'necesitás tener Libreta' OR value CONTAINS 'necesitás tener Libreta'")).firstMatch.exists,
                      "the dialog does not explain why")
        save.click()
        let expected = shared.exports.appendingPathComponent("Notas — Sin Libreta.libreta")
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: expected.path) }, "the package was not saved")
        XCTAssertTrue(try LibretaPackage.sends(shared.library, bookId: b.id).isEmpty, "nothing recorded without a hand-off")
    }

    /// CA8: sending twice to a Debug Libreta.app (a new instance on a temporary LIBRETA_HOME) creates one notebook and
    /// then only adds the new sheet. Skipped when the build is not staged or Libreta is already running.
    func test_CA8_sendTwiceToLibreta() throws {
        let staged = ProcessInfo.processInfo.environment["LECTURAS_LIBRETA_APP"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lecturas-e2e-libreta/Libreta.app"
        guard FileManager.default.fileExists(atPath: staged) else { throw XCTSkip("no Debug Libreta.app staged at \(staged)") }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "dev.libreta.Libreta").isEmpty else {
            throw XCTSkip("Libreta is already running: the test never touches the user's instance")
        }
        let b = try shared.addPDF("Fisica de prueba", pages: 30, index: false)
        _ = try NotesNotebook.createSheet(shared.library, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil), text: "uno")
        _ = try NotesNotebook.createSheet(shared.library, bookId: b.id, reference: .pdf(page: 9, pageLabels: nil), text: "dos")
        launch(book: "\(b.id)@20", environment: ["LECTURAS_LIBRETA_APP": staged])
        defer {
            // Only the instance this test started (none ran before); `make e2e-ui` also stops the staged copy.
            let libreta = XCUIApplication(bundleIdentifier: "dev.libreta.Libreta")
            if libreta.state != .notRunning { libreta.terminate() }
        }
        app.typeKey("n", modifierFlags: [.command, .shift])
        click(AXID.notesSendMenu)
        app.menuItems["Enviar notas a Libreta"].firstMatch.click()
        // Libreta creates its library on the first receive; the runner only reads it afterwards.
        let home = shared.libretaHome
        func received() -> (notebooks: Int, pages: Int) {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: home.path), !items.isEmpty,
                  let store = try? LibretaStore(home: home), let list = try? store.notebooks(.all) else { return (0, 0) }
            let pages = list.first.flatMap { try? store.pages(notebookId: $0.notebook.id).count } ?? 0
            return (list.count, pages)
        }
        XCTAssertTrue(waitUntil(timeout: 30) { received() == (1, 2) }, "Libreta did not receive the two sheets: \(received())")
        // A new sheet, then send again: only it is added.
        app.activate()
        click(AXID.notesNewSheet)
        drawOnSheet()
        XCTAssertTrue(waitUntil { (try? self.shared.library.sheets(bookId: b.id).count) == 3 })
        app.activate()
        click(AXID.notesSendMenu)
        app.menuItems["Enviar notas a Libreta"].firstMatch.click()
        XCTAssertTrue(waitUntil(timeout: 30) { received() == (1, 3) }, "the second send did not add exactly the new sheet: \(received())")
    }
}
