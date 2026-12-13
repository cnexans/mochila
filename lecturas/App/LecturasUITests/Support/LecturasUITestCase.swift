import AppKit
import LecturasCore
import XCTest

/// Base class of the XCUITest suite (docs/APP_NOTES.md «UI tests»).
///
/// Every test gets a fresh temporary library (`SharedLibrary`) passed with `LECTURAS_HOME`; the user's library and
/// settings are never touched (`LECTURAS_UI_TESTING=1` keeps the remembered settings in a separate defaults domain).
/// File panels are replaced by `LECTURAS_UI_TEST_OPEN` / `LECTURAS_UI_TEST_SAVE_DIR`; Libreta is never resolved by
/// bundle id (D42 test mode). On failure a screenshot, the accessibility tree and a copy of the database go to
/// `$LECTURAS_E2E_ARTIFACTS/<test>/` (`make e2e-ui` copies them to e2e-artifacts/ui).
///
/// These tests take control of the mouse and keyboard: run them on purpose (`make e2e-ui`, inside the GUI lock).
@MainActor
class LecturasUITestCase: XCTestCase {
    var shared: SharedLibrary!
    var app: XCUIApplication!
    let uiTimeout: TimeInterval = 10
    private var launches = 0

    class var executionAllowance: TimeInterval { 200 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        executionTimeAllowance = Self.executionAllowance
        shared = try SharedLibrary()
        app = XCUIApplication()
        XCTContext.runActivity(named: "Library \(shared.home.path)") { _ in }
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0 { captureFailureArtifacts() }
        if let app, app.state != .notRunning { app.terminate() }
        shared?.remove()
        shared = nil
        app = nil
        try super.tearDownWithError()
    }

    // MARK: Launch

    /// Launches on the test library; `book` opens the reader right away (`<id>` or `<id>@<page>`).
    func launch(book: String? = nil, open files: [URL] = [], environment: [String: String] = [:]) {
        app.launchEnvironment["LECTURAS_HOME"] = shared.home.path
        app.launchEnvironment["LECTURAS_UI_TESTING"] = "1"
        app.launchEnvironment["LECTURAS_UI_TEST_FRESH"] = launches == 0 ? "1" : "0"
        app.launchEnvironment["LECTURAS_UI_TEST_SAVE_DIR"] = shared.exports.path
        app.launchEnvironment["LECTURAS_UI_TEST_OPEN"] = files.map(\.path).joined(separator: ":")
        app.launchEnvironment["LECTURAS_UI_TEST_BOOK"] = book ?? ""
        app.launchEnvironment["LECTURAS_TEST_LIBRETA_HOME"] = shared.libretaHome.path
        // CA9: the network guard (scripts/netguard, staged by `make ui-cli`) aborts the app on any non-AF_UNIX socket,
        // connect or name lookup; its marker proves it was loaded.
        let marker = shared.root.appendingPathComponent("netguard-\(launches)")
        let guardPath = Self.netguardPath
        if let guardPath {
            app.launchEnvironment["DYLD_INSERT_LIBRARIES"] = guardPath
            app.launchEnvironment["NETGUARD_MARKER"] = marker.path
        }
        for (k, v) in environment { app.launchEnvironment[k] = v }
        app.launchArguments = ["-AppleLanguages", "(es)", "-AppleLocale", "es_AR", "-LecturasAppearance", "light",
                               "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        launches += 1
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: uiTimeout), "the app did not reach the foreground")
        if book != nil {
            XCTAssertTrue(element(AXID.reader).waitForExistence(timeout: 20), "the reader did not open")
        } else {
            XCTAssertTrue(element(AXID.header).waitForExistence(timeout: 20), "the library did not show")
        }
        if guardPath != nil {
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "the network guard was not loaded into the app")
        }
    }

    /// The staged guard dylib (`make ui-cli`); nil outside `make e2e-ui` / `make perf-ui` (then the run is unguarded).
    static var netguardPath: String? {
        let path = ProcessInfo.processInfo.environment["LECTURAS_NETGUARD"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lecturas-e2e-cli/netguard.dylib"
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    func relaunch(book: String? = nil) {
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: uiTimeout))
        app = XCUIApplication()
        launch(book: book)
    }

    // MARK: Queries

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func page(_ n: Int) -> XCUIElement { element(AXID.readerPage(n)) }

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

    func axText(_ e: XCUIElement) -> String {
        let v = e.value as? String ?? ""
        return e.label.isEmpty ? v : (v.isEmpty ? e.label : e.label + " " + v)
    }

    /// A visible button with this label (dialogs, menus).
    func button(_ label: String) -> XCUIElement {
        // In the window (the Touch Bar mirrors dialog buttons, and those cannot be clicked).
        app.windows.firstMatch.descendants(matching: .button)
            .matching(NSPredicate(format: "label == %@ OR title == %@", label, label)).firstMatch
    }

    /// A point of the page element `n` in page points (595 × 842 for the generated PDFs; top-left origin).
    func pagePoint(_ n: Int, _ x: Double, _ y: Double, pageSize: CGSize = CGSize(width: 595, height: 842)) -> XCUICoordinate {
        let p = page(n)
        XCTAssertTrue(p.waitForExistence(timeout: uiTimeout), "page \(n) not on screen")
        let f = p.frame
        return p.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x * f.width / pageSize.width,
                                                                             dy: y * f.height / pageSize.height))
    }

    /// A mouse drag on page `n` (page points).
    func drag(page n: Int, from a: (Double, Double), to b: (Double, Double)) {
        pagePoint(n, a.0, a.1).press(forDuration: 0.05, thenDragTo: pagePoint(n, b.0, b.1), withVelocity: .default,
                                     thenHoldForDuration: 0.05)
    }

    // MARK: Failure artifacts

    private var artifactsDirectory: URL {
        let base = ProcessInfo.processInfo.environment["LECTURAS_E2E_ARTIFACTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lecturas-e2e-artifacts"
        let parts = name.components(separatedBy: CharacterSet(charactersIn: "-[] ")).filter { !$0.isEmpty }
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(parts.joined(separator: "/"), isDirectory: true)
    }

    func saveScreenshot(_ name: String) {
        let shot = app.windows.firstMatch.exists ? app.windows.firstMatch.screenshot() : XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        let dir = artifactsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }

    private func captureFailureArtifacts() {
        saveScreenshot("failure-screenshot")
        let dir = artifactsDirectory
        shared?.copyDatabase(to: dir)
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
