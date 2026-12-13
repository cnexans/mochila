import CoreGraphics
import Foundation
import ImageIO
import LibretaCore
import UniformTypeIdentifiers
import XCTest

/// Base class of the iPad XCUITest suite (simulator "iPad Pro 11-inch (M5)", `make e2e-ipad`; docs/APP_NOTES.md
/// "iPad tests").
///
/// Every test gets a fresh temporary library under /private/tmp (the simulator's processes run on this Mac and
/// share its file system) passed to the app with `LIBRETA_HOME`: the runner seeds and checks it with LibretaCore
/// while the app has it open; the user's library is never touched. The simulator has no Pencil, so the app runs in
/// «Dibujar con el dedo» mode (`LIBRETA_UI_TEST_FINGER_DRAWING=1`) unless a test asks for the Pencil-only mode.
/// File pickers are replaced by `LIBRETA_UI_TEST_OPEN` / `LIBRETA_UI_TEST_SAVE_DIR` (also the share sheet).
/// Failures attach a screenshot and the accessibility tree.
@MainActor
class PadUITestCase: XCTestCase {
    var root: URL!
    var home: URL!
    var files: URL!
    var exports: URL!
    var store: LibretaStore!
    var app: XCUIApplication!
    let uiTimeout: TimeInterval = 15
    /// The notebook the editor shows (page sizes for `pagePoint`).
    var openNotebookId: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        executionTimeAllowance = 150
        root = try Self.makeTemporaryDirectory()
        home = root.appendingPathComponent("library", isDirectory: true)
        files = root.appendingPathComponent("files", isDirectory: true)
        exports = root.appendingPathComponent("exports", isDirectory: true)
        for dir in [home!, files!, exports!] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        store = try LibretaStore(location: LibraryLocation(root: home))
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .landscapeLeft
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
        store = nil
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private static func makeTemporaryDirectory() throws -> URL {
        var template = Array("/private/tmp/libreta-pad-uitests.XXXXXX".utf8CString)
        let created = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let pointer = mkdtemp(buffer.baseAddress!) else { return nil }
            return String(cString: pointer)
        }
        guard let created else { throw LibretaError(.io, "cannot create a temporary library directory") }
        return URL(fileURLWithPath: created, isDirectory: true)
    }

    // MARK: Launch

    /// Launches on the test library; `notebook` opens it right away (else the library shows).
    /// `contentSize`: a `UIContentSizeCategory` raw value (e.g. `UICTContentSizeCategoryAccessibilityXL`) to run at
    /// that text size.
    /// `waitFor`: an accessibility identifier to wait for instead (a launch that opens something else).
    func launch(notebook: String? = nil, open: [URL] = [], fingerDrawing: Bool = true, pencilSeen: Bool = false,
                contentSize: String? = nil, waitFor: String? = nil) {
        openNotebookId = notebook ?? openNotebookId
        app.launchEnvironment["LIBRETA_HOME"] = home.path
        app.launchEnvironment["LIBRETA_UI_TESTING"] = "1"
        app.launchEnvironment["LIBRETA_UI_TEST_SAVE_DIR"] = exports.path
        app.launchEnvironment["LIBRETA_UI_TEST_OPEN"] = open.map(\.path).joined(separator: ":")
        app.launchEnvironment["LIBRETA_UI_TEST_NOTEBOOK"] = notebook ?? ""
        app.launchEnvironment["LIBRETA_UI_TEST_FINGER_DRAWING"] = fingerDrawing ? "1" : "0"
        app.launchEnvironment["LIBRETA_UI_TEST_PENCIL_SEEN"] = pencilSeen ? "1" : "0"
        // The input hint fades after a few seconds in the app; tests that read it need it to stay.
        if app.launchEnvironment["LIBRETA_UI_TEST_HINT_SECONDS"] == nil { app.launchEnvironment["LIBRETA_UI_TEST_HINT_SECONDS"] = "600" }
        app.launchArguments = ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize] }
        app.launch()
        // The simulator rotates asynchronously: wait for the window to take the requested orientation, so a test
        // never starts in the previous test's (in portrait the library's sidebar is collapsed).
        let landscape = XCUIDevice.shared.orientation.isLandscape
        _ = waitUntil(timeout: 10) {
            let f = self.app.windows.firstMatch.frame
            return f.width > 0 && (f.width > f.height) == landscape
        }
        if let waitFor {
            XCTAssertTrue(element(waitFor).waitForExistence(timeout: 30), "\(waitFor) did not show")
        } else if notebook != nil {
            XCTAssertTrue(page(1).waitForExistence(timeout: 30), "the notebook did not open")
        } else {
            XCTAssertTrue(element(AccessibilityID.libraryNew).waitForExistence(timeout: 30), "the library did not show")
        }
    }

    /// Marker of a simulator whose interface does not follow `XCUIDevice.orientation` (seen in review round 5: the
    /// whole UI, status bar included, stayed in landscape until the simulator was rebooted). `make e2e-ipad` reboots
    /// the simulator and, when every failure of the run carries it, runs all the failed tests again
    /// (mk/ipad.mk, App/Scripts/orientation-stuck-tests.sh).
    static let orientationStuckMarker = "SIMULATOR-ORIENTATION-STUCK"

    /// Rotates the running app's window to `orientation` and waits until it has rotated. A request equal to the
    /// device's own stale state can be ignored by the simulator, so it first turns the other way; then it tries once
    /// more. Fails with `orientationStuckMarker` and the window's size when the UI never rotates.
    func rotate(to orientation: UIDeviceOrientation, file: StaticString = #filePath, line: UInt = #line) {
        let landscape = orientation.isLandscape
        func rotated() -> Bool {
            let f = app.windows.firstMatch.frame
            return f.width > 0 && (f.width > f.height) == landscape
        }
        for attempt in 1...2 {
            XCUIDevice.shared.orientation = landscape ? .portrait : .landscapeLeft
            _ = waitUntil(timeout: attempt == 1 ? 3 : 6) { !rotated() }
            XCUIDevice.shared.orientation = orientation
            if waitUntil(timeout: attempt == 1 ? 6 : 12, rotated) { return }
        }
        XCTFail("\(Self.orientationStuckMarker): the window stayed \(app.windows.firstMatch.frame.size) after rotating to "
                + "\(landscape ? "landscape" : "portrait") twice; the simulator ignores rotation (App/Scripts/ipad-simulator.sh reboot)",
                file: file, line: line)
    }

    func relaunch(notebook: String? = nil) {
        let env = app.launchEnvironment
        app.terminate()
        app = XCUIApplication()
        app.launchEnvironment = env
        launch(notebook: notebook, fingerDrawing: env["LIBRETA_UI_TEST_FINGER_DRAWING"] == "1",
               pencilSeen: env["LIBRETA_UI_TEST_PENCIL_SEEN"] == "1")
    }

    // MARK: Queries

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func page(_ number: Int) -> XCUIElement { element(AccessibilityID.page(number)) }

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

    /// A button by its label (menus: SwiftUI menu items keep their titles as labels).
    func tapButton(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[label].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: uiTimeout), "button «\(label)» not found", file: file, line: line)
        b.tap()
    }

    /// Opens the «Más» menu and picks `item`.
    func moreMenu(_ item: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(AccessibilityID.editorMore, file: file, line: line)
        tapButton(item, file: file, line: line)
    }

    func axText(_ e: XCUIElement) -> String { e.label.isEmpty ? (e.value as? String ?? "") : e.label }

    func selectTool(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(AccessibilityID.tool(name), file: file, line: line)
    }

    // MARK: Canvas

    /// Size in points of page `number` of the open notebook.
    func pageSize(_ number: Int) -> CGSize {
        if let id = openNotebookId, let pages = try? store.pages(notebookId: id), pages.indices.contains(number - 1) {
            return CGSize(width: pages[number - 1].paper.width, height: pages[number - 1].paper.height)
        }
        return CGSize(width: 595.28, height: 841.89)
    }

    /// A point of page `number` given in page points (the page element's frame is the page on screen).
    func pagePoint(_ number: Int, _ x: Double, _ y: Double, file: StaticString = #filePath, line: UInt = #line) -> XCUICoordinate {
        let p = page(number)
        XCTAssertTrue(p.waitForExistence(timeout: uiTimeout), "page \(number) not on screen", file: file, line: line)
        let size = pageSize(number)
        let frame = p.frame
        let dx = x * frame.width / size.width, dy = y * frame.height / size.height
        // Never touch outside the canvas: a touch near the screen's bottom edge opens the app switcher.
        let canvas = element(PadAccessibilityID.canvasInput).frame
        let screen = CGPoint(x: frame.minX + dx, y: frame.minY + dy)
        XCTAssertTrue(canvas.insetBy(dx: 8, dy: 8).contains(screen),
                      "page \(number) point (\(x), \(y)) is off the canvas (\(screen) not in \(canvas))", file: file, line: line)
        return p.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: dx, dy: dy))
    }

    /// A point of the canvas at a fraction of its size.
    func canvasPoint(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        element(PadAccessibilityID.canvasInput).coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// Más ▸ «Ajustar a la página»: the whole page on screen (tests address any point of it).
    func fitPage() {
        moreMenu("Ajustar a la página")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    /// Ends typing in a text box («Listo» of the keyboard bar).
    func finishTyping(file: StaticString = #filePath, line: UInt = #line) {
        tap(AccessibilityID.textDone, file: file, line: line)
        XCTAssertTrue(waitUntil { !self.app.textViews[AccessibilityID.textEditor].exists }, "still typing", file: file, line: line)
    }

    /// A one-finger drag on page `number` (page points): touch down, move, lift.
    func drag(page number: Int = 1, from a: (Double, Double), to b: (Double, Double), hold: TimeInterval = 0.05) {
        let start = pagePoint(number, a.0, a.1)
        let end = pagePoint(number, b.0, b.1)
        start.press(forDuration: hold, thenDragTo: end, withVelocity: 600, thenHoldForDuration: 0)
    }

    // MARK: Library

    @discardableResult
    func makeNotebook(_ title: String, pages: Int = 1, paper: PaperSpec = .default) throws -> Notebook {
        let nb = try store.createNotebook(title: title, cover: .default, paper: paper)
        if pages > 1 {
            let log = try OperationLog(store: store, notebookId: nb.id, sessionId: "seed")
            for _ in 1..<pages { _ = try log.addPage(at: .end, paper: nil) }
        }
        return nb
    }

    func elements(_ notebookId: String, page: Int = 1) -> [Element] {
        guard let pages = try? store.pages(notebookId: notebookId), pages.indices.contains(page - 1) else { return [] }
        return (try? store.elements(pageId: pages[page - 1].id)) ?? []
    }

    /// Waits until page `page` of the notebook has `count` elements in the database.
    @discardableResult
    func waitForElements(_ notebookId: String, page: Int = 1, count: Int, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) -> [Element] {
        var last: [Element] = []
        let ok = waitUntil(timeout: timeout) {
            last = self.elements(notebookId, page: page)
            return last.count == count
        }
        XCTAssertTrue(ok, "page \(page) has \(last.count) elements, expected \(count)", file: file, line: line)
        return last
    }

    @discardableResult
    func addStroke(_ notebookId: String, page: Int = 1, from a: (Double, Double), to b: (Double, Double),
                   tool: InkTool = .ballpoint, width: Double = 3) throws -> Element {
        let points = (0...24).map { i -> StrokePoint in
            let t = Double(i) / 24
            return StrokePoint(x: a.0 + (b.0 - a.0) * t, y: a.1 + (b.1 - a.1) * t, pressure: 0.5, time: Double(i) * 8)
        }
        let pageId = try store.pages(notebookId: notebookId)[page - 1].id
        return try store.addElements([.stroke(StrokeStyle(tool: tool, color: "#1C1C1EFF", width: width), points: points)],
                                     pageId: pageId)[0]
    }

    @discardableResult
    func addText(_ notebookId: String, page: Int = 1, _ markdown: String, at p: (Double, Double) = (72, 72)) throws -> Element {
        let pageId = try store.pages(notebookId: notebookId)[page - 1].id
        return try store.addElements([.text(TextData(frame: Rect(x: p.0, y: p.1, w: 300, h: 40), markdown: markdown))],
                                     pageId: pageId)[0]
    }

    func strokeBlobs(_ notebookId: String, page: Int = 1) -> [Data] {
        elements(notebookId, page: page).compactMap { e in
            if case .stroke(_, let blob) = e.content { return blob } else { return nil }
        }
    }

    /// A solid PNG in `files/`.
    func writePNG(_ name: String, width: Int, height: Int) throws -> URL {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.25, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let url = files.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        guard CGImageDestinationFinalize(dest) else { throw LibretaError(.io, "cannot write \(name)") }
        return url
    }
}
