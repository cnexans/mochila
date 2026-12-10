import LibretaCore
import XCTest

/// CA10 on iPad: a `.libreta` exported on another platform imports identically, and the iPad's export imports
/// identically elsewhere (assets included).
///
/// `make e2e-ipad` runs the CLI phase: the Mac CLI builds a notebook and exports `$LIBRETA_CA10_DIR/mac.libreta`
/// (Scripts/ca10-fixture.sh); `testMacArchiveImportsIdentically` opens it the way the app does
/// (`AppModel.open(urls:)`, Files / AirDrop / «Abrir en…»), compares it id-independently and exports
/// `pad.libreta` through the editor; the CLI then imports `pad.libreta` and exports `pad-cli.libreta`, which
/// phase 2 (`LIBRETA_CA10_PHASE=2`) compares. Without the directory the tests make their own notebook.
@MainActor
final class ArchiveExchangeTests: XCTestCase {
    private var ca10Dir: URL? {
        ProcessInfo.processInfo.environment["LIBRETA_CA10_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    private var phase2: Bool { ProcessInfo.processInfo.environment["LIBRETA_CA10_PHASE"] == "2" }

    func testMacArchiveImportsIdentically() throws {
        guard let dir = ca10Dir, !phase2 else {
            throw XCTSkip("needs LIBRETA_CA10_DIR (make e2e-ipad)")
        }
        let mac = try Data(contentsOf: dir.appendingPathComponent("mac.libreta"))
        let exported = try importThroughApp(dir.appendingPathComponent("mac.libreta"))
        XCTAssertNil(try ArchiveCanonical.difference(mac, exported))
        try exported.write(to: dir.appendingPathComponent("pad.libreta"), options: .atomic)
    }

    func testPadExportImportsIdenticallyWithCLI() throws {
        guard let dir = ca10Dir, phase2 else { throw XCTSkip("phase 2 of make e2e-ipad") }
        let mac = try Data(contentsOf: dir.appendingPathComponent("mac.libreta"))
        let pad = try Data(contentsOf: dir.appendingPathComponent("pad.libreta"))
        let back = try Data(contentsOf: dir.appendingPathComponent("pad-cli.libreta"))
        XCTAssertNil(try ArchiveCanonical.difference(pad, back), "the CLI's import of the iPad export")
        XCTAssertNil(try ArchiveCanonical.difference(mac, back), "Mac → iPad → Mac")
    }

    /// Always runs: an iPad notebook with every kind of content survives export → import → export.
    func testRoundTripOfAnIPadNotebook() throws {
        let lib = try PadTempLibrary()
        let model = try lib.editor(title: "Ida y vuelta")
        let page = model.pages[0].id
        _ = model.addStroke(pageId: page, points: (0..<30).map {
            StrokePoint(x: 50 + Double($0) * 4, y: 80 + sin(Double($0) / 3) * 10, pressure: 0.3 + Double($0) / 100,
                        tilt: 30, azimuth: 120, time: Double($0) * 8)
        }, style: StrokeStyle(tool: .fountain, color: "#2B59C3FF", width: 2))
        model.beginNewText(pageId: page, at: Point(60, 200), markdown: "**Hola** $x^2$")
        model.commitText()
        XCTAssertNotNil(model.insertImage(data: PadTestFiles.png(width: 120, height: 90), pageId: page, center: Point(300, 400)))
        _ = model.addPage()
        let first = try model.exportLibretaData()

        let file = lib.root.appendingPathComponent("ida.libreta")
        try first.write(to: file)
        let second = try importThroughApp(file)
        XCTAssertNil(try ArchiveCanonical.difference(first, second))
        let summary = ArchiveCanonical.summary(second)
        XCTAssertTrue(summary.contains("2 pages") && summary.contains("3 elements") && summary.contains("1 assets"), summary)
    }

    func testCanonicalFormIgnoresIdsAndImportTimeOnly() throws {
        let lib = try PadTempLibrary()
        let model = try lib.editor(title: "A")
        _ = model.addStroke(pageId: model.pages[0].id, points: [StrokePoint(x: 1, y: 1), StrokePoint(x: 9, y: 9, time: 8)],
                            style: StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 1.4))
        let a = try model.exportLibretaData()
        model.rename("B")
        let b = try model.exportLibretaData()
        XCTAssertNotNil(try ArchiveCanonical.difference(a, b), "a different title is a difference")
        XCTAssertNil(try ArchiveCanonical.difference(a, a))
    }

    // MARK: Helpers

    /// Imports `file` like the app does (Files, AirDrop, «Abrir en…») into a fresh library, opens it and exports
    /// it from the editor.
    private func importThroughApp(_ file: URL) throws -> Data {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-pad-ca10-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let app = AppModel(location: LibraryLocation(root: home), sessionId: "ipad-tests", persistTools: false)
        XCTAssertNil(app.loadError)
        app.open(urls: [file])
        XCTAssertNil(app.message, "import message: \(String(describing: app.message?.text))")
        let editor = try XCTUnwrap(app.editor, "the imported notebook opens")
        let data = try editor.exportLibretaData()
        app.closeEditor()
        return data
    }
}
