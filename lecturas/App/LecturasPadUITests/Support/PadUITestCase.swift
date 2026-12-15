import CoreGraphics
import Foundation
import LecturasCore
import XCTest

/// Base class of the iPad XCUITests (docs/APP_NOTES.md «iPad tests»), on the simulator 'iPad Pro 11-inch (M5)'.
///
/// Every test gets a fresh temporary library (`SharedLibrary`, /private/tmp, shared by the simulator and the host)
/// seeded by the runner through LecturasCore; the app opens it with `LECTURAS_HOME`. Remembered settings go to the
/// UI-test defaults domain (`LECTURAS_UI_TESTING=1`). Fingers annotate through D29 (`LECTURAS_UI_TEST_FINGER_ANNOTATES`)
/// and Pencil-type touches come from the app's Debug hook (`LECTURAS_UI_TEST_TOUCH_KIND=pencil`): the simulator cannot
/// synthesize an Apple Pencil. The simulator is put in `orientation` (landscape unless a class asks for portrait) before
/// the app launches, so the app never starts mid-rotation (review round 2: a rotation after launch got stuck).
@MainActor
class PadUITestCase: XCTestCase {
    /// The orientation of every test of the class.
    var orientation: UIDeviceOrientation { .landscapeLeft }
    var appearance: String { "light" }
    /// Launch environment every launch of the class adds (the narrow-window suites: `LECTURAS_UI_TEST_WIDTH`).
    var baseEnvironment: [String: String] { [:] }
    var shared: SharedLibrary!
    var app: XCUIApplication!
    let uiTimeout: TimeInterval = 15
    private var launches = 0
    private var environment: [String: String] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        executionTimeAllowance = 150
        shared = try SharedLibrary()
        app = XCUIApplication()
        XCUIDevice.shared.orientation = orientation
        XCTContext.runActivity(named: "Library \(shared.home.path)") { _ in }
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0, let app {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "failure-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
            if app.state == .runningForeground {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "accessibility-\(name)"
                tree.lifetime = .keepAlways
                add(tree)
            }
        }
        app?.terminate()
        shared?.remove()
        shared = nil
        app = nil
        try super.tearDownWithError()
    }

    // MARK: Launch

    /// Launches on the test library; `book` opens the reader right away (`<id>` or `<id>@<page>`).
    func launch(book: String? = nil, fingerAnnotates: Bool = false, pencilTouches: Bool = false, environment extra: [String: String] = [:],
                arguments: [String] = []) {
        var env: [String: String] = [
            "LECTURAS_HOME": shared.home.path,
            "LECTURAS_UI_TESTING": "1",
            "LECTURAS_UI_TEST_FRESH": launches == 0 ? "1" : "0",
            "LECTURAS_UI_TEST_SAVE_DIR": shared.exports.path,
            "LECTURAS_UI_TEST_BOOK": book ?? "",
            "LECTURAS_UI_TEST_FINGER_ANNOTATES": fingerAnnotates ? "1" : "0",
            "LECTURAS_UI_TEST_TOUCH_KIND": pencilTouches ? "pencil" : "",
            "LECTURAS_TEST_HANDOFF_LOG": shared.root.appendingPathComponent("handoffs.log").path,
        ]
        for (k, v) in baseEnvironment { env[k] = v }
        for (k, v) in extra { env[k] = v }
        environment = env
        app.launchEnvironment = env
        app.launchArguments = ["-AppleLanguages", "(es)", "-AppleLocale", "es_AR", "-LecturasAppearance", appearance] + arguments
        launches += 1
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: uiTimeout), "the app did not reach the foreground")
        let portrait = orientation.isPortrait
        let oriented = {
            self.waitUntil(timeout: 10) {
                let f = self.app.windows.firstMatch.frame
                return f.width > 0 && (portrait ? f.height > f.width : f.width > f.height)
            }
        }
        if !oriented() {
            // Nudge the simulator once (it sometimes ignores a rotation request), then give up with the marker
            // `make e2e-ipad` recognises (it reboots the simulator and runs those tests again).
            XCUIDevice.shared.orientation = portrait ? .landscapeLeft : .portrait
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(oriented(), "SIMULATOR-ORIENTATION-STUCK: the window is \(app.windows.firstMatch.frame), not "
                          + (portrait ? "portrait" : "landscape"))
        }
        if book != nil {
            XCTAssertTrue(element(AXID.reader).waitForExistence(timeout: 30), "the reader did not open")
        } else {
            XCTAssertTrue(element(AXID.header).waitForExistence(timeout: 30), "the library did not show")
        }
    }

    /// Quits and launches again (same environment, new options).
    func relaunch(book: String? = nil, fingerAnnotates: Bool = false, pencilTouches: Bool = false, environment extra: [String: String] = [:]) {
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: uiTimeout))
        app = XCUIApplication()
        launch(book: book, fingerAnnotates: fingerAnnotates, pencilTouches: pencilTouches, environment: extra)
    }

    // MARK: Queries

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func page(_ n: Int) -> XCUIElement { element(AXID.readerPage(n)) }

    func waitUntil(timeout: TimeInterval = 10, poll: TimeInterval = 0.15, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(poll))
        } while Date() < deadline
        return condition()
    }

    func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let e = element(identifier)
        XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(identifier) not found", file: file, line: line)
        XCTAssertTrue(waitUntil(timeout: 5) { e.isHittable }, "\(identifier) is not hittable", file: file, line: line)
        e.tap()
    }

    func tapButton(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[label].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: uiTimeout), "button «\(label)» not found", file: file, line: line)
        b.tap()
    }

    func axText(_ e: XCUIElement) -> String {
        let v = e.value as? String ?? ""
        return e.label.isEmpty ? v : (v.isEmpty ? e.label : e.label + " " + v)
    }

    /// A point of page `n` in page points (595 × 842 for the generated PDFs; top-left origin).
    func pagePoint(_ n: Int, _ x: Double, _ y: Double, pageSize: CGSize = CGSize(width: 595, height: 842),
                   file: StaticString = #filePath, line: UInt = #line) -> XCUICoordinate {
        let p = page(n)
        XCTAssertTrue(p.waitForExistence(timeout: uiTimeout), "page \(n) not on screen", file: file, line: line)
        let f = p.frame
        return p.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x * f.width / pageSize.width,
                                                                             dy: y * f.height / pageSize.height))
    }

    /// A one-finger drag on page `n` (page points).
    func drag(page n: Int, from a: (Double, Double), to b: (Double, Double), velocity: XCUIGestureVelocity = 500) {
        pagePoint(n, a.0, a.1).press(forDuration: 0.05, thenDragTo: pagePoint(n, b.0, b.1), withVelocity: velocity,
                                     thenHoldForDuration: 0.05)
    }

    /// Visible page numbers (the page elements on screen).
    func visiblePages(upTo count: Int) -> [Int] {
        (1...count).filter { page($0).exists && page($0).frame.width > 10 && app.windows.firstMatch.frame.intersects(page($0).frame) }
    }

    // MARK: Library checks

    func counts(_ bookId: String) throws -> (highlights: Int, markers: Int, stickies: Int, bookmarks: Int) {
        let l = shared.library
        return (try l.highlights(bookId: bookId).count, try l.markerStrokes(bookId: bookId).count,
                try l.stickyNotes(bookId: bookId).count, try l.bookmarks(bookId: bookId).count)
    }
}

extension PadUITestCase {
    /// Attaches a screenshot (and copies it to `LECTURAS_SCREENSHOT_DIR` when set, for `make e2e-ipad`'s look check).
    func saveScreenshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["LECTURAS_SCREENSHOT_DIR"], !dir.isEmpty {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
