import LecturasCore
import XCTest

/// A visual tour over a library built by `make seed-wst` (docs/APP_NOTES.md «Looking at the app»). Runs only when
/// `LECTURAS_TOUR_HOME` names such a library under /private/tmp (`make e2e-ui UI_TESTS=LecturasUITests/
/// ScreenshotTourUITests TOUR_HOME=…`); screenshots go to the artifacts directory. It asserts nothing about the
/// data: it is for looking at the app with real covers and books.
final class ScreenshotTourUITests: LecturasUITestCase {
    override class var executionAllowance: TimeInterval { 400 }

    func test_tour() throws {
        guard let home = ProcessInfo.processInfo.environment["LECTURAS_TOUR_HOME"], !home.isEmpty,
              home.hasPrefix("/private/tmp/") else { throw XCTSkip("no LECTURAS_TOUR_HOME") }
        let tour = try Library(home: URL(fileURLWithPath: home))
        let books = try tour.books()
        let pdf = books.first { $0.format == .pdf && $0.pageCount > 20 }
        let epub = books.first { $0.format == .epub }

        func start(_ appearance: String, book: String? = nil) {
            if app.state != .notRunning { app.terminate() }
            app = XCUIApplication()
            app.launchEnvironment["LECTURAS_HOME"] = home
            app.launchEnvironment["LECTURAS_UI_TESTING"] = "1"
            app.launchEnvironment["LECTURAS_UI_TEST_BOOK"] = book ?? ""
            app.launchEnvironment["LECTURAS_UI_TEST_SAVE_DIR"] = shared.exports.path
            if let g = Self.netguardPath { app.launchEnvironment["DYLD_INSERT_LIBRARIES"] = g }
            app.launchArguments = ["-AppleLanguages", "(es)", "-AppleLocale", "es_AR", "-LecturasAppearance", appearance,
                                   "-ApplePersistenceIgnoreState", "YES"]
            app.launch()
            XCTAssertTrue(element(book == nil ? AXID.header : AXID.reader).waitForExistence(timeout: 30))
            RunLoop.current.run(until: Date().addingTimeInterval(2))
        }

        for appearance in ["light", "dark"] {
            start(appearance)
            saveScreenshot("\(appearance)-01-focus")
            app.typeKey(.rightArrow, modifierFlags: [])
            app.typeKey(.rightArrow, modifierFlags: [])
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            saveScreenshot("\(appearance)-02-focus-moved")
            click(AXID.viewToggle)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            saveScreenshot("\(appearance)-03-grid")
            app.typeKey("f", modifierFlags: .command)
            element(AXID.searchField).typeText("historia")
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            saveScreenshot("\(appearance)-04-search")
            app.typeKey(.escape, modifierFlags: [])
            click(AXID.viewToggle)
            click(AXID.viewToggle)
            click(AXID.viewToggle)
            click(AXID.focusFicha)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            saveScreenshot("\(appearance)-05-ficha")
            app.typeKey(.escape, modifierFlags: [])
            click(AXID.settingsButton)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            saveScreenshot("\(appearance)-06-settings")
            app.typeKey(.escape, modifierFlags: [])

            if let pdf {
                start(appearance, book: "\(pdf.id)@\(min(5, pdf.pageCount))")
                saveScreenshot("\(appearance)-10-reader-pdf")
                click(AXID.readerTOC)
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                saveScreenshot("\(appearance)-11-reader-panel")
                click(AXID.readerTOC)
                app.typeKey("n", modifierFlags: [.command, .shift])
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                saveScreenshot("\(appearance)-12-notes-panel")
                if element(AXID.notesModeCalco).exists { element(AXID.notesModeCalco).click() }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                saveScreenshot("\(appearance)-13-calco")
                if element(AXID.notesModePanel).exists { element(AXID.notesModePanel).click() }
                app.typeKey("n", modifierFlags: [.command, .shift])
                click(AXID.tool("marker"))
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                saveScreenshot("\(appearance)-14-marker-tool")
                click(AXID.tool("hand"))
            }
            if let epub {
                start(appearance, book: epub.id)
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                saveScreenshot("\(appearance)-20-reader-epub")
            }
        }
    }
}
