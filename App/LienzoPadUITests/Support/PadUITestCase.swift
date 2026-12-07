import Foundation
import LienzoCore
import XCTest

/// Base class of the iPad XCUITest suite (simulator "iPad Pro 11-inch (M5)", `make e2e-ipad`).
///
/// Every test gets a fresh temporary library under `/private/tmp` (the simulator's processes run on
/// this Mac and share its file system), passed to the app with `LIENZO_HOME`: the runner seeds and
/// verifies it with LienzoCore while the app has it open, and the user's library is never touched.
/// Screenshots of failures are attached to the result bundle.
@MainActor
class PadUITestCase: XCTestCase {
    var root: URL!
    var home: URL!
    var store: LienzoStore!
    var app: XCUIApplication!

    let uiTimeout: TimeInterval = 15

    /// Each test normally takes under 45 s. If the app never reports idle (XCUITest then waits 60 s
    /// before every action) the test fails after this long instead of running for an hour.
    /// Enforced when test timeouts are on (`make e2e-ipad` passes `-test-timeouts-enabled YES`);
    /// XCTest rounds allowances up to whole minutes.
    static let executionAllowance: TimeInterval = 120
    /// The hardware-keyboard tests (`HardwareKeyboardUITests`) take about 15 s each: one stalled action
    /// (60 s) is enough to fail them.
    static let keyboardExecutionAllowance: TimeInterval = 60

    override func setUpWithError() throws {
        try super.setUpWithError()
        executionTimeAllowance = Self.executionAllowance
        continueAfterFailure = false
        root = try Self.makeTemporaryDirectory()
        home = root.appendingPathComponent("library", isDirectory: true)
        store = try LienzoStore(location: LibraryLocation(root: home))
        app = XCUIApplication()
        app.launchEnvironment["LIENZO_HOME"] = home.path
        app.launchEnvironment["LIENZO_NO_NETWORK"] = "1"
        app.launchEnvironment["LIENZO_NO_OPEN"] = "1"
        // Idleness diagnostics (`IdleProbe`): `TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir>` makes the app log,
        // once a second, its main run loop wake-ups and running animations to <dir>/<test>.log.
        if let dir = ProcessInfo.processInfo.environment["LIENZO_IDLE_PROBE_LOG"], !dir.isEmpty {
            let file = name.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            app.launchEnvironment["LIENZO_IDLE_PROBE_LOG"] = (dir as NSString).appendingPathComponent("\(file).log")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0 {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "failure-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app?.terminate()
        // Close the runner's connections before deleting the library (SQLite logs "vnode unlinked
        // while in use" for files removed under an open database).
        store = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private static func makeTemporaryDirectory() throws -> URL {
        var template = Array("/private/tmp/lienzo-pad-uitests.XXXXXX".utf8CString)
        let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let pointer = mkdtemp(buffer.baseAddress!) else { return nil }
            return String(cString: pointer)
        }
        guard let created else { throw LienzoError(.io, "cannot create a temporary library directory") }
        return URL(fileURLWithPath: created, isDirectory: true)
    }

    // MARK: Seeding and reading the library

    @discardableResult
    func seed<T>(_ intent: String = "seed", actor: String = Actor.user, _ body: (Writer) throws -> T) throws -> T {
        try store.write(actor: actor, intent: intent, body).value
    }

    @discardableResult
    func makeBoard(_ title: String, parent: String? = nil) throws -> Board {
        try seed { try $0.createBoard(title: title, parentId: parent) }.board
    }

    func items(_ boardId: String) -> [Item] { (try? store.items(in: boardId)) ?? [] }
    func connections(_ boardId: String) -> [Connection] { (try? store.connections(in: boardId)) ?? [] }

    // MARK: App

    func launch() {
        app.launch()
        XCTAssertTrue(canvas.waitForExistence(timeout: 30) || element(AccessibilityID.canvas).waitForExistence(timeout: 5))
    }

    /// Launches the app as with a hardware keyboard attached: the note editor never asks for the
    /// on-screen keyboard (`NoteTextEditor.hardwareKeyboardOnly`), as iPadOS does with a real keyboard.
    /// The simulator does not treat XCUITest's synthesized keys as an attached keyboard, and switching
    /// between its on-screen keyboard and those keys sometimes left the app receiving no events and
    /// never idle (CA13's keyboard test failed one run in two after 5 minutes).
    func launchWithHardwareKeyboard() {
        app.launchEnvironment["LIENZO_UITEST_HARDWARE_KEYBOARD"] = "1"
        launch()
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func card(_ id: String) -> XCUIElement { element(AccessibilityID.card(id)) }
    /// The canvas' interactive area (below the toolbar, beside the sidebar and the inspector).
    var canvas: XCUIElement { element(AccessibilityID.padCanvasInput) }
    var noteEditor: XCUIElement { app.textViews[AccessibilityID.noteEditor] }

    /// Toolbar buttons may be collapsed into the navigation bar's overflow menu on narrow widths.
    func tapToolbar(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = element(identifier)
        XCTAssertTrue(button.waitForExistence(timeout: uiTimeout), "toolbar button \(identifier) missing", file: file, line: line)
        button.tap()
    }

    /// Opens a board from the sidebar (shows the sidebar first when it is collapsed).
    func openBoard(_ board: Board, file: StaticString = #filePath, line: UInt = #line) {
        let row = element(AccessibilityID.sidebarBoard(board.id))
        if !row.waitForExistence(timeout: 3) {
            let toggle = app.navigationBars.buttons["ToggleSidebar"]
            if toggle.exists { toggle.tap() }
        }
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout), "sidebar row \(board.title) missing", file: file, line: line)
        row.tap()
        waitForCurrentBoard(board.id, file: file, line: line)
    }

    func waitForCurrentBoard(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        // The breadcrumb's accessibility value is the current board id.
        let breadcrumb = element(AccessibilityID.breadcrumb)
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { breadcrumb.exists && (breadcrumb.value as? String) == id },
                      "board \(id) did not open (current: \(String(describing: breadcrumb.value)))", file: file, line: line)
    }

    /// Point of the canvas at a fraction of its size.
    func canvasPoint(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// Single tap on empty canvas near the top-right corner (above an on-screen keyboard and away
    /// from seeded cards, which tests place near the origin): ends editing, clears the selection.
    func tapEmptyCanvas() {
        canvasPoint(0.97, 0.03).tap()
    }

    /// Makes the canvas the key target and the synthesized hardware keyboard ready. The simulator
    /// attaches that keyboard on the first key event, which is lost (a lone ⇧ absorbs it), and the
    /// next shortcuts can still be dropped while it settles: a fixed wait is not enough. So this
    /// proves that shortcuts reach the app with one whose effect shows and that leaves the board as
    /// it was: ⌥⌘1 ("Este tablero") must open the inspector, then ⌥⌘1 must close it again. Each is
    /// resent until its effect shows.
    func attachHardwareKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        tapEmptyCanvas()
        app.typeKey(XCUIKeyboardKey.shift.rawValue, modifierFlags: [])
        let inspector = element(AccessibilityID.inspector)
        let wasShown = inspector.exists
        XCTAssertTrue(typeShortcut("1", [.command, .option]) { inspector.exists != wasShown },
                      "⌥⌘1 never reached the app (inspector shown: \(wasShown))", file: file, line: line)
        XCTAssertTrue(typeShortcut("1", [.command, .option]) { inspector.exists == wasShown },
                      "the second ⌥⌘1 never reached the app", file: file, line: line)
        // The inspector's slide animation must end before the canvas is used again.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    /// Sends a hardware-keyboard shortcut and waits up to `timeout` for `effect`; sends it again
    /// (up to `attempts` times) while the effect does not show. Only for shortcuts whose effect
    /// tells whether the key arrived, so a resend never doubles it.
    @discardableResult
    func typeShortcut(_ key: String, _ modifiers: XCUIElement.KeyModifierFlags, attempts: Int = 4,
                      timeout: TimeInterval = 3, until effect: () -> Bool) -> Bool {
        for _ in 0..<attempts {
            app.typeKey(key, modifierFlags: modifiers)
            if waitUntil(timeout: timeout, effect) { return true }
        }
        return false
    }

    /// Types into the note editor once it has the keyboard focus. The editor focuses itself on the next
    /// run loop after it appears; typing earlier makes XCUITest tap it to focus it, and that tap can
    /// move the caret after the first characters ("estino …D"). When the simulator does not bring up the
    /// on-screen keyboard, `typeText` sends US key codes that the simulator's layout maps (Spanish: `[` is
    /// a dead accent key, " ver [[Deta" arrived as "Notasver [ Deta"): type letters, digits and spaces only.
    func typeInNoteEditor(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(noteEditor.waitForExistence(timeout: uiTimeout), "no note editor", file: file, line: line)
        _ = waitUntil(timeout: 5) { (self.noteEditor.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        noteEditor.typeText(text)
    }

    /// Types `text` key by key on the synthesized hardware keyboard into the note editor (key presses,
    /// not `typeText`: they are what a hardware keyboard sends; capitals are sent with ⇧). The app
    /// must run with `launchWithHardwareKeyboard()`: the on-screen keyboard must never come up, and
    /// the test fails at once (with the reason) if it does.
    func typeOnHardwareKeyboard(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(noteEditor.waitForExistence(timeout: uiTimeout), "no note editor", file: file, line: line)
        // The editor focuses itself on the next run loop after it appears. (Without an on-screen
        // keyboard the accessibility "keyboard focus" attribute is not reported: the typed text is
        // what the tests check.)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        assertNoSoftwareKeyboard(file: file, line: line)
        for character in text {
            app.typeKey(String(character), modifierFlags: [])
        }
        assertNoSoftwareKeyboard(file: file, line: line)
    }

    /// Keyboards taller than this are the on-screen keyboard. With a hardware keyboard attached,
    /// iPadOS shows at most the shortcuts bar at the bottom (about 55 pt).
    static let softwareKeyboardMinHeight: CGFloat = 150

    /// True while iPadOS shows the on-screen keyboard.
    var softwareKeyboardShown: Bool {
        app.keyboards.allElementsBoundByIndex.contains { $0.exists && $0.frame.height > Self.softwareKeyboardMinHeight }
    }

    /// With a hardware keyboard the on-screen keyboard never shows. If it does, typing would go
    /// through it instead of the hardware keyboard CA13 is about (and, on the simulator, the switch
    /// between both could leave the app without events): fail at once with the reason.
    func assertNoSoftwareKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        guard softwareKeyboardShown else { return }
        let heights = app.keyboards.allElementsBoundByIndex.map { "\(Int($0.frame.height))" }.joined(separator: ", ")
        XCTFail("iPadOS shows the on-screen keyboard (heights: \(heights)): launch the app with "
                + "launchWithHardwareKeyboard() so the note editor behaves as with a hardware keyboard.", file: file, line: line)
    }

    /// Polls `condition` (UI or library) until it holds.
    func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return condition()
    }
}
