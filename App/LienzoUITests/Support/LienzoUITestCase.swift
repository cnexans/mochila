import AppKit
import LienzoCore
import XCTest

/// Base class of the XCUITest suite.
///
/// Every test gets a fresh temporary library (`SharedLibrary`), passed to the app with
/// `launchEnvironment["LIENZO_HOME"]`, so the user's real library is never touched. On failure a
/// screenshot is attached (lifetime `.keepAlways`) and the screenshot plus a copy of the database are
/// written to `$LIENZO_E2E_ARTIFACTS/<Class>/<test>/` (default `/private/tmp/lienzo-e2e-artifacts`;
/// `make e2e-ui` copies them into `e2e-artifacts/`).
///
/// These tests take control of the mouse and keyboard: only run them on purpose (`make e2e-ui`).
@MainActor
class LienzoUITestCase: XCTestCase {
    var library: SharedLibrary!
    var agent: AgentSimulator!
    var app: XCUIApplication!

    /// Default timeout for UI elements to appear.
    let uiTimeout: TimeInterval = 10

    /// Longest a test may run before XCTest fails it (`make e2e-ui` enables test timeouts; the Makefile caps
    /// any allowance at 5 minutes). A hung app fails one test instead of stalling the suite.
    class var executionAllowance: TimeInterval { 120 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        executionTimeAllowance = Self.executionAllowance
        library = try SharedLibrary()
        agent = try AgentSimulator(library: library)
        app = XCUIApplication()
        XCTContext.runActivity(named: "Library \(library.home.path) · agent backend: \(agent.backend)") { _ in }
    }

    override func tearDownWithError() throws {
        // `hasSucceeded` is false until the run stops, which happens after tearDown: count the failures instead,
        // so a passing test leaves no "failure" artifacts.
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0 {
            captureFailureArtifacts()
        }
        if let app, app.state != .notRunning { app.terminate() }
        library?.remove()
        library = nil
        agent = nil
        app = nil
        try super.tearDownWithError()
    }

    // MARK: - Launch

    /// Launches the app on the test library and waits for the canvas (or the empty-library view).
    /// `network: false` disables link metadata fetching (`LIENZO_NO_NETWORK`), which keeps paste
    /// tests deterministic; the inline YouTube player is not affected.
    func launchApp(network: Bool = false, waitForCanvas: Bool = true) {
        configure(app, network: network)
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: uiTimeout), "the app did not reach the foreground")
        if waitForCanvas {
            XCTAssertTrue(element(AccessibilityID.canvas).waitForExistence(timeout: 20), "the canvas did not appear")
        }
    }

    func configure(_ application: XCUIApplication, network: Bool = false) {
        application.launchEnvironment["LIENZO_HOME"] = library.home.path
        application.launchEnvironment["LIENZO_NO_OPEN"] = "1"
        // Agent-changed cards expose when they appeared on the canvas (CA1 latency, AgentShownAtProbe).
        application.launchEnvironment["LIENZO_EXPOSE_TIMINGS"] = "1"
        if !network { application.launchEnvironment["LIENZO_NO_NETWORK"] = "1" }
        // Idleness diagnostics (`IdleProbe`): `TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir under /private/tmp>` makes
        // the app log, once a second, its main run loop wake-ups and running animations to <dir>/<test>.log.
        if application.launchEnvironment["LIENZO_IDLE_PROBE_LOG"] == nil,
           let dir = ProcessInfo.processInfo.environment["LIENZO_IDLE_PROBE_LOG"], !dir.isEmpty {
            let file = name.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            application.launchEnvironment["LIENZO_IDLE_PROBE_LOG"] = (dir as NSString).appendingPathComponent("\(file).log")
        }
        application.launchArguments += [
            // Spanish UI regardless of the machine's language (menu titles are matched by name).
            "-AppleLanguages", "(es)", "-AppleLocale", "es_ES",
            // No window restoration from earlier runs.
            "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO",
            // Persisted UI preferences pinned to their defaults (argument domain beats stored values).
            "-activity.scope.board", "YES",
        ]
    }

    // MARK: - Element queries

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func card(_ id: String) -> XCUIElement { element(AccessibilityID.card(id)) }

    var canvas: XCUIElement { element(AccessibilityID.canvas) }

    /// Card containers on screen (`card.<10-char id>`, not their sub-elements).
    var visibleCards: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier MATCHES %@", "card\\.[a-z0-9]{10}"))
    }

    /// Waits until `element` no longer exists.
    @discardableResult
    func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        element.waitForNonExistence(timeout: timeout)
    }

    /// Waits until the board `id` is the current board (its breadcrumb segment is the last one).
    func waitForCurrentBoard(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let segment = element(AccessibilityID.breadcrumbSegment(id))
        XCTAssertTrue(segment.waitForExistence(timeout: uiTimeout), "board \(id) is not open", file: file, line: line)
        let isLast = waitUntil(timeout: uiTimeout) {
            let segments = self.app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "breadcrumb.segment."))
                .allElementsBoundByIndex
            let last = segments.max { $0.frame.minX < $1.frame.minX }
            return last?.identifier == AccessibilityID.breadcrumbSegment(id)
        }
        XCTAssertTrue(isLast, "board \(id) is in the breadcrumb but is not the current board", file: file, line: line)
    }

    /// Opens a board from the sidebar (no-op when it is already the current board).
    func openBoardFromSidebar(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = element(AccessibilityID.sidebarBoard(id))
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout), "sidebar row of \(id) missing", file: file, line: line)
        row.click()
        waitForCurrentBoard(id, file: file, line: line)
    }

    /// Polls `condition` (UI or database) until it holds.
    func waitUntil(timeout: TimeInterval, poll: TimeInterval = 0.1, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(poll))
        } while Date() < deadline
        return condition()
    }

    /// Opens the Actividad inspector with its keyboard shortcut (⌥⌘2), which does not depend on the toolbar
    /// button being hittable: macOS notification banners appear over the top-right corner of the screen,
    /// where the toolbar of a full-width window is, and swallow clicks there. Falls back to the button once
    /// it is hittable. Does nothing if the panel is already open (the shortcut toggles it).
    func openActivityPanel(file: StaticString = #filePath, line: UInt = #line) {
        let panel = element(AccessibilityID.activityPanel)
        if panel.exists { return }
        app.typeKey("2", modifierFlags: [.command, .option])
        if panel.waitForExistence(timeout: 3) { return }
        let button = element(AccessibilityID.toolbarActivity)
        if waitUntil(timeout: 10, { button.exists && button.isHittable }), !panel.exists { button.click() }
        XCTAssertTrue(panel.waitForExistence(timeout: uiTimeout), "the Actividad panel did not open", file: file, line: line)
    }

    /// Clicks `element` once it is hittable: a notification banner covering it goes away by itself after a
    /// few seconds, and a click while it is there would land on the banner.
    func clickWhenHittable(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(waitUntil(timeout: timeout) { element.exists && element.isHittable },
                      "\(element) is not hittable (covered by a notification banner?)", file: file, line: line)
        element.click()
    }

    /// Text an element shows: its label, else its value. SwiftUI on macOS 26 exposes a `Text` with an
    /// accessibility label as a static text whose *value* carries the string (the label is empty).
    func axText(_ element: XCUIElement) -> String {
        element.label.isEmpty ? (element.value as? String ?? "") : element.label
    }

    /// Checks the kind of a card from what it renders. The accessibility value of a SwiftUI container
    /// (`card.<id>`, value = kind) is not exposed to XCUITest on macOS 26, so the kind-specific parts are
    /// used instead: "↗ REFERENCIA" (ref), "Sub-tablero · N tarjetas" (board), the play button (video)
    /// and the image (image). Notes, columns and links are identified by their title (label).
    func assertCardShowsKind(_ id: String, _ kind: ItemKind, file: StaticString = #filePath, line: UInt = #line) {
        let container = card(id)
        func text(beginningWith prefix: String) -> XCUIElement {
            container.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@ OR label BEGINSWITH %@", prefix, prefix)).firstMatch
        }
        switch kind {
        case .ref:
            XCTAssertTrue(text(beginningWith: "↗").waitForExistence(timeout: 5), "card \(id) does not show «↗ REFERENCIA»", file: file, line: line)
        case .board:
            XCTAssertTrue(text(beginningWith: "Sub-tablero").waitForExistence(timeout: 5), "card \(id) does not show «Sub-tablero»", file: file, line: line)
        case .video:
            XCTAssertTrue(element(AccessibilityID.cardPlay(id)).waitForExistence(timeout: 5), "card \(id) has no play button", file: file, line: line)
        case .image:
            XCTAssertTrue(element(AccessibilityID.cardImage(id)).waitForExistence(timeout: 5), "card \(id) shows no image", file: file, line: line)
        case .note, .column, .link:
            XCTAssertTrue(container.exists, "card \(id) is not on the canvas", file: file, line: line)
        }
    }

    /// Waits until every card of `ids` is on screen (one accessibility query per poll: checking the
    /// cards one by one costs about a second each).
    @discardableResult
    func waitForCards(_ ids: [String], timeout: TimeInterval = 10) -> Bool {
        let query = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ids.map(AccessibilityID.card)))
        return waitUntil(timeout: timeout, poll: 0.2) { query.count == ids.count }
    }

    /// Waits until none of the cards of `ids` is on screen.
    @discardableResult
    func waitForCardsToDisappear(_ ids: [String], timeout: TimeInterval = 10) -> Bool {
        let query = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ids.map(AccessibilityID.card)))
        return waitUntil(timeout: timeout, poll: 0.2) { query.count == 0 }
    }

    // MARK: - Canvas gestures

    /// The part of the canvas the user sees. On macOS 26 the canvas element extends under the floating
    /// sidebar and the toolbar (its background fills the window), so both are cut off.
    var visibleCanvasFrame: CGRect {
        var frame = canvas.frame
        let sidebar = app.descendants(matching: .any).matching(identifier: AccessibilityID.sidebar).allElementsBoundByIndex
            .map(\.frame).filter { !$0.isEmpty }
        if let right = sidebar.map(\.maxX).max(), right > frame.minX, right < frame.maxX {
            frame = CGRect(x: right, y: frame.minY, width: frame.maxX - right, height: frame.height)
        }
        let breadcrumb = element(AccessibilityID.breadcrumb)
        if breadcrumb.exists {
            let top = breadcrumb.frame.maxY + 8
            if top > frame.minY, top < frame.maxY { frame = CGRect(x: frame.minX, y: top, width: frame.width, height: frame.maxY - top) }
        }
        return frame
    }

    /// A point of the canvas not covered by any card (nor the minimap / zoom control at the bottom).
    func emptyCanvasPoint(file: StaticString = #filePath, line: UInt = #line) -> XCUICoordinate {
        let frame = visibleCanvasFrame
        let origin = canvas.frame.origin
        let cards = visibleCards.allElementsBoundByIndex.map { $0.frame.insetBy(dx: -24, dy: -24) }
        let columns = 8, rows = 6
        for row in 0..<rows {
            for column in 0..<columns {
                let point = CGPoint(x: frame.minX + frame.width * (CGFloat(column) + 0.5) / CGFloat(columns),
                                    y: frame.minY + frame.height * 0.08 + frame.height * 0.7 * (CGFloat(row) + 0.5) / CGFloat(rows))
                if !cards.contains(where: { $0.contains(point) }) {
                    return canvas.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: point.x - origin.x, dy: point.y - origin.y))
                }
            }
        }
        XCTFail("no empty area on the canvas", file: file, line: line)
        return canvas.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - origin.x, dy: frame.minY + frame.height * 0.1 - origin.y))
    }

    /// Clicks an empty area of the canvas: deselects and makes sure no text input has the focus, so
    /// ⌘V reaches the canvas.
    func focusCanvas() {
        emptyCanvasPoint().click()
    }

    /// Puts `strings` / `fileURLs` on the general pasteboard (as Finder does when copying files).
    func setPasteboard(strings: [String] = [], fileURLs: [URL] = []) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !fileURLs.isEmpty {
            XCTAssertTrue(pasteboard.writeObjects(fileURLs.map { $0 as NSURL }), "cannot write file URLs to the pasteboard")
        } else {
            XCTAssertTrue(pasteboard.setString(strings.joined(separator: "\n"), forType: .string),
                          "cannot write to the pasteboard")
        }
    }

    /// ⌘V on the canvas (the pointer is over an empty area, which becomes the insertion point).
    func pasteOnCanvas() {
        let point = emptyCanvasPoint()
        point.click()
        point.hover()
        app.typeKey("v", modifierFlags: .command)
    }

    // MARK: - Geometry assertions

    /// True when two on-screen frames overlap by more than one point in both directions.
    static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 1 && i.height > 1
    }

    // MARK: - Failure artifacts

    private var artifactsDirectory: URL {
        let base = ProcessInfo.processInfo.environment["LIENZO_E2E_ARTIFACTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lienzo-e2e-artifacts"
        let testName = name.components(separatedBy: CharacterSet(charactersIn: "-[] ")).filter { !$0.isEmpty }
        return URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent(testName.joined(separator: "/"), isDirectory: true)
    }

    private func captureFailureArtifacts() {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "failure-screenshot"
        attachment.lifetime = .keepAlways
        add(attachment)

        guard let library else { return }
        let directory = artifactsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: directory.appendingPathComponent("screenshot.png"))
        library.copyDatabase(to: directory)
        let databaseCopy = directory.appendingPathComponent(library.store.location.databaseURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: databaseCopy.path) {
            let database = XCTAttachment(contentsOfFile: databaseCopy)
            database.name = "lienzo.sqlite"
            database.lifetime = .keepAlways
            add(database)
        }
        if let app, app.state != .notRunning {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "accessibility-tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
        XCTContext.runActivity(named: "Failure artifacts: \(directory.path)") { _ in }
    }
}
