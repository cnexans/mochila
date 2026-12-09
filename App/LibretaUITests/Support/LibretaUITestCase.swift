import AppKit
import LibretaCore
import XCTest

/// Base class of the XCUITest suite (docs/APP_NOTES.md "UI tests").
///
/// Every test gets a fresh temporary library (`SharedLibrary`) passed with `LIBRETA_HOME`; the user's library is
/// never touched. `LIBRETA_UI_TESTING=1` keeps tool preferences out of the user's defaults; file panels are replaced
/// by `LIBRETA_UI_TEST_OPEN` / `LIBRETA_UI_TEST_SAVE_DIR`. On failure a screenshot, the accessibility tree and a
/// copy of the database go to `$LIBRETA_E2E_ARTIFACTS/<test>/` (`make e2e-ui` copies them to e2e-artifacts/ui).
///
/// These tests take control of the mouse and keyboard: run them on purpose (`make e2e-ui`, inside the GUI lock).
@MainActor
class LibretaUITestCase: XCTestCase {
    var library: SharedLibrary!
    var app: XCUIApplication!
    let uiTimeout: TimeInterval = 10

    class var executionAllowance: TimeInterval { 170 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        executionTimeAllowance = Self.executionAllowance
        library = try SharedLibrary()
        app = XCUIApplication()
        XCTContext.runActivity(named: "Library \(library.home.path)") { _ in }
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0 { captureFailureArtifacts() }
        if let app, app.state != .notRunning { app.terminate() }
        library?.remove()
        library = nil
        app = nil
        try super.tearDownWithError()
    }

    // MARK: Launch

    /// Launches on the test library; `notebook` opens it right away (else the library shows).
    func launch(notebook: String? = nil, open files: [URL] = [], environment: [String: String] = [:]) {
        app.launchEnvironment["LIBRETA_HOME"] = library.home.path
        app.launchEnvironment["LIBRETA_UI_TESTING"] = "1"
        app.launchEnvironment["LIBRETA_UI_TEST_SAVE_DIR"] = library.exports.path
        app.launchEnvironment["LIBRETA_UI_TEST_OPEN"] = files.map(\.path).joined(separator: ":")
        app.launchEnvironment["LIBRETA_UI_TEST_NOTEBOOK"] = notebook ?? ""
        for (k, v) in environment { app.launchEnvironment[k] = v }
        app.launchArguments = ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES",
                               "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: uiTimeout), "the app did not reach the foreground")
        if notebook != nil {
            XCTAssertTrue(page(1).waitForExistence(timeout: 20), "the notebook did not open")
        } else {
            XCTAssertTrue(element(AccessibilityID.libraryTitle).waitForExistence(timeout: 20), "the library did not show")
        }
    }

    func relaunch(notebook: String? = nil) {
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: uiTimeout))
        app = XCUIApplication()
        launch(notebook: notebook)
    }

    // MARK: Queries

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func page(_ number: Int) -> XCUIElement { element(AccessibilityID.page(number)) }

    /// The menu item `title` of the menu on screen (context or pop-up menu): menu bar items with the same title
    /// (Edición ▸ Duplicar, Eliminar…) exist too but are not hittable while their menu is closed.
    func menuItem(_ title: String, timeout: TimeInterval = 5) -> XCUIElement {
        let query = app.menuItems.matching(NSPredicate(format: "title == %@", title))
        var found: XCUIElement?
        _ = waitUntil(timeout: timeout) {
            found = query.allElementsBoundByIndex.first { $0.isHittable }
            return found != nil
        }
        return found ?? query.firstMatch
    }

    func waitUntil(timeout: TimeInterval = 10, poll: TimeInterval = 0.1, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(poll))
        } while Date() < deadline
        return condition()
    }

    func click(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let e = element(identifier)
        XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(identifier) not found", file: file, line: line)
        XCTAssertTrue(waitUntil(timeout: 5) { e.isHittable }, "\(identifier) is not hittable", file: file, line: line)
        e.click()
    }

    func axText(_ e: XCUIElement) -> String { e.label.isEmpty ? (e.value as? String ?? "") : e.label }

    // MARK: Canvas

    /// A point of page `number` given in page points (the page element's frame is the page on screen).
    func pagePoint(_ number: Int, _ x: Double, _ y: Double, file: StaticString = #filePath, line: UInt = #line) -> XCUICoordinate {
        let p = page(number)
        XCTAssertTrue(p.waitForExistence(timeout: uiTimeout), "page \(number) not on screen", file: file, line: line)
        let size = pageSize(number)
        let frame = p.frame
        let sx = frame.width / size.width, sy = frame.height / size.height
        return p.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x * sx, dy: y * sy))
    }

    /// Size in points of page `number` of the open notebook (from the library: the page element only knows its
    /// frame on screen).
    var openNotebookId: String?
    func pageSize(_ number: Int) -> CGSize {
        if let id = openNotebookId, let pages = try? library.pages(id), pages.indices.contains(number - 1) {
            return CGSize(width: pages[number - 1].paper.width, height: pages[number - 1].paper.height)
        }
        return CGSize(width: 595.28, height: 841.89)
    }

    /// A mouse drag on page `number` (page points), as a pen stroke: press, move, release.
    func drag(page number: Int = 1, from a: (Double, Double), to b: (Double, Double), hold: TimeInterval = 0.05) {
        let start = pagePoint(number, a.0, a.1)
        let end = pagePoint(number, b.0, b.1)
        start.press(forDuration: hold, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
    }

    /// Waits until the open notebook's page has `count` elements in the database.
    @discardableResult
    func waitForElements(_ notebook: String, page: Int = 1, count: Int, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) -> [Element] {
        var last: [Element] = []
        let ok = waitUntil(timeout: timeout) {
            last = (try? self.library.elements(notebook, page: page)) ?? []
            return last.count == count
        }
        XCTAssertTrue(ok, "page \(page) has \(last.count) elements, expected \(count)", file: file, line: line)
        return last
    }

    func selectTool(_ name: String) {
        click(AccessibilityID.tool(name))
    }

    // MARK: Failure artifacts

    private var artifactsDirectory: URL {
        let base = ProcessInfo.processInfo.environment["LIBRETA_E2E_ARTIFACTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/libreta-e2e-artifacts"
        let parts = name.components(separatedBy: CharacterSet(charactersIn: "-[] ")).filter { !$0.isEmpty }
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(parts.joined(separator: "/"), isDirectory: true)
    }

    private func captureFailureArtifacts() {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "failure-screenshot"
        attachment.lifetime = .keepAlways
        add(attachment)
        let dir = artifactsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: dir.appendingPathComponent("screenshot.png"))
        library?.copyDatabase(to: dir)
        if let app, app.state != .notRunning {
            let tree = app.debugDescription
            try? tree.write(to: dir.appendingPathComponent("accessibility.txt"), atomically: true, encoding: .utf8)
            let a = XCTAttachment(string: tree)
            a.name = "accessibility-tree"
            a.lifetime = .keepAlways
            add(a)
        }
    }
}
