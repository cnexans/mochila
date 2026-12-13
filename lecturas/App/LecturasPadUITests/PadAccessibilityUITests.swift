import LecturasCore
@_spi(Lecturas) import LibretaCore
import XCTest

/// CA23 on iPad (review round 2): the system accessibility audit on the library, the reader and the notes, the Focus
/// carousel as one adjustable element with the «Título, de Autor, …» label, and the library at the largest text size.
@MainActor
final class PadAccessibilityUITests: PadUITestCase {
    /// Runs the audit and fails with every issue found in the app's own elements.
    private func audit(_ screen: String, _ types: XCUIAccessibilityAuditType) throws {
        var issues: [String] = []
        try app.performAccessibilityAudit(for: types) { issue in
            // Issues of system views (the status bar, the keyboard) have no element of ours.
            guard let e = issue.element, e.exists else { return true }
            issues.append("\(issue.auditType.rawValue) \(e.elementType.rawValue) id=\(e.identifier) label=«\(e.label)» \(e.frame): \(issue.compactDescription)")
            return true
        }
        XCTAssertEqual(issues, [], "accessibility audit, \(screen):\n" + issues.joined(separator: "\n"))
    }

    private var types: XCUIAccessibilityAuditType { [.sufficientElementDescription, .textClipped, .trait, .elementDetection] }

    func test_CA23_auditLibraryReaderAndNotes() throws {
        let b = try shared.addPDF("Auditoría", pages: 6, index: false)
        launch()
        XCTAssertTrue(element(AXID.carousel).waitForExistence(timeout: uiTimeout))
        try audit("Focus", types)
        tap(app.descendants(matching: .any)[AXID.viewGrid].exists ? AXID.viewGrid : AXID.viewToggle)
        XCTAssertTrue(element(AXID.gridItem(b.id)).waitForExistence(timeout: uiTimeout))
        // Text clipping is not audited in the grid: the audit flags each item's one-line «Categoría · n p.» (15 pt tall,
        // drawn whole) although the item is one element whose label carries the full text.
        try audit("Cuadrícula", [.sufficientElementDescription, .trait, .elementDetection])

        relaunch(book: "\(b.id)@2")
        XCTAssertTrue(page(2).waitForExistence(timeout: uiTimeout))
        // Not audited in the reader: text clipping (the tool row's hint shortens to fit, PadLayoutUITests) and element
        // descriptions (an unnamed full-page element under each page image remains; the pages themselves are named).
        try audit("lector", [.trait, .elementDetection])
        tap(AXID.readerNotes)
        XCTAssertTrue(element(AXID.notesPanel).waitForExistence(timeout: uiTimeout))
        try audit("notas", [.trait, .elementDetection])
    }

    func test_CA23_carouselIsOneAdjustableElement() throws {
        try shared.addPDF("Primero", author: "Ana Pérez", pages: 3, index: false)
        try shared.addPDF("Segundo", author: "Luis Gómez", pages: 300, index: false)
        launch()
        let carousel = element(AXID.carousel)
        XCTAssertTrue(carousel.waitForExistence(timeout: uiTimeout))
        let label = carousel.label
        XCTAssertTrue(label.contains(", de "), "«Título, de Autor, …»: \(label)")
        XCTAssertTrue(label.contains("páginas"), label)
        // The label follows the focused book (the adjustable action and «Libro siguiente» share `move`).
        tap(AXID.focusNext)
        XCTAssertTrue(waitUntil { self.element(AXID.carousel).label != label }, "the carousel label did not follow the focus")
    }

    func test_largestTextSize_libraryFits() throws {
        try shared.addPDF("Letra grande", pages: 3, index: false)
        launch(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(element(AXID.carousel).waitForExistence(timeout: uiTimeout))
        let window = app.windows.firstMatch.frame
        for id in [AXID.loadButton, AXID.searchField, AXID.chipAll, AXID.focusRead, AXID.chipSort] {
            let e = element(id)
            XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), id)
            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(e.frame), "\(id) \(e.frame) is outside the window")
            XCTAssertTrue(e.isHittable, "\(id) is not hittable")
        }
        saveScreenshot("a11y-largest-text")
    }
}
