import LienzoCore
import XCTest

/// CA16 (docs/SPEC-MOBILE.md): a `.lienzo` exported by the macOS CLI imports identically on iPad,
/// images included, and an iPad export imports identically with the CLI.
///
/// `make e2e-ipad` drives the round trip (paths through `TEST_RUNNER_LIENZO_CA16_DIR`):
/// 1. `ca16-fixture.sh` builds a board with the Mac `lienzo` CLI → `<dir>/mac.lienzo`.
/// 2. `test_CA16_macExportImportsIdenticallyOnPad` imports it through the app's import path,
///    compares the result with the archive (id-independent, `ArchiveCanonical`) and exports it with
///    the iPad's share-sheet export → `<dir>/pad.lienzo`.
/// 3. The CLI imports `pad.lienzo` into a fresh library and exports it → `<dir>/pad-cli.lienzo`.
/// 4. `test_CA16_padExportImportsIdenticallyWithCLI` (second run, `LIENZO_CA16_PHASE=2`) compares
///    `pad-cli.lienzo` with `pad.lienzo` and with the original `mac.lienzo`.
///
/// Agent authorship is part of "identically": the agent's note of `mac.lienzo` is still
/// `agent:claude-code` in `pad.lienzo`, so the Mac shows it as Claude's when the file comes back
/// (`ImportProvenance`). The CLI import stamps its own actor on everything (core rule), so the
/// comparisons with `pad-cli.lienzo` leave authorship out.
@MainActor
final class CA16ArchiveTests: XCTestCase {
    private var directory: URL {
        get throws {
            guard let path = ProcessInfo.processInfo.environment["LIENZO_CA16_DIR"], !path.isEmpty else {
                throw XCTSkip("LIENZO_CA16_DIR is not set: run `make e2e-ipad` (it builds the archive with the Mac CLI)")
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    private var isPhaseTwo: Bool { ProcessInfo.processInfo.environment["LIENZO_CA16_PHASE"] == "2" }

    func test_CA16_macExportImportsIdenticallyOnPad() async throws {
        try XCTSkipIf(isPhaseTwo, "phase 1 test")
        let dir = try directory
        let macFile = dir.appendingPathComponent("mac.lienzo")
        let macArchive = try LienzoArchive.decode(Data(contentsOf: macFile))
        XCTAssertFalse(macArchive.assets.isEmpty, "the Mac fixture must contain an image")
        XCTAssertTrue(macArchive.assets.allSatisfy { $0.data != nil }, "a .lienzo carries the image bytes")

        let h = try PadHarness()
        defer { h.tearDown() }
        h.app.start()
        // Same path as Files / AirDrop / "Abrir en Lienzo" (`importPickedFiles`, `PadBootstrap`):
        // a temporary copy of the file, then the shared archive import.
        let copy = try XCTUnwrap(AppModel.temporaryCopy(of: macFile))
        defer { AppModel.removeTemporaryCopy(copy) }
        await h.app.importArchives([copy])
        XCTAssertEqual(h.app.currentBoard?.title, "CA16 Mac", "the imported board opens: \(String(describing: h.app.statusMessage))")
        let rootId = try XCTUnwrap(h.app.navigation.currentBoardId)

        // Identical: same boards, cards (kind, position, size, color, content, columns), connections
        // and image bytes, ids aside.
        let imported = try ImportProvenance.exportArchive(boardId: rootId, withChildren: true, includeAssetData: true,
                                                          store: h.store)
        let expected = ArchiveCanonical.lines(macArchive), actual = ArchiveCanonical.lines(imported)
        XCTAssertEqual(expected, actual, "differences (- Mac, + iPad):\n" + ArchiveCanonical.diff(expected, actual))
        // The image is readable from the library.
        for asset in imported.assets {
            let data = try Data(contentsOf: h.store.assetURL(asset.id))
            XCTAssertEqual(data.base64EncodedString(), macArchive.assets.first { $0.id == asset.id }?.data)
            XCTAssertNotNil(PlatformImage(data: data), "asset \(asset.id) decodes as an image on iPad")
        }
        // Agent authorship survives as provenance (the note written with --actor agent:claude-code).
        XCTAssertEqual(h.app.agentToast?.displayName, "Claude")
        XCTAssertEqual(h.app.library.agentEdits.count, 1)
        XCTAssertEqual(h.app.library.agentEdits.values.first?.imported, true)
        XCTAssertTrue(expected.contains { $0.contains("by=agent:claude-code") }, "the Mac fixture has an agent card")

        // iPad export, exactly as the share sheet gets it.
        await h.app.shareExport(boardId: rootId, format: .lienzo, withChildren: true)
        let padFile = try XCTUnwrap(h.app.pad.share?.url)
        let target = dir.appendingPathComponent("pad.lienzo")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: padFile, to: target)
        let padArchive = try LienzoArchive.decode(Data(contentsOf: target))
        let padLines = ArchiveCanonical.lines(padArchive)
        XCTAssertEqual(padLines, expected, "differences (- Mac, + iPad export):\n" + ArchiveCanonical.diff(expected, padLines))
        let agentNote = try XCTUnwrap(padArchive.items.first { $0.content.text == "Resumen del agente" })
        XCTAssertEqual(agentNote.updatedBy, "agent:claude-code", "the iPad export keeps the agent's authorship")
    }

    func test_CA16_padExportImportsIdenticallyWithCLI() throws {
        try XCTSkipUnless(isPhaseTwo, "runs after the CLI imported pad.lienzo (make e2e-ipad, phase 2)")
        let dir = try directory
        let pad = try LienzoArchive.decode(Data(contentsOf: dir.appendingPathComponent("pad.lienzo")))
        let cli = try LienzoArchive.decode(Data(contentsOf: dir.appendingPathComponent("pad-cli.lienzo")))
        let mac = try LienzoArchive.decode(Data(contentsOf: dir.appendingPathComponent("mac.lienzo")))
        let padLines = ArchiveCanonical.lines(pad, authorship: false), cliLines = ArchiveCanonical.lines(cli, authorship: false)
        XCTAssertEqual(padLines, cliLines, "differences (- iPad export, + CLI import):\n" + ArchiveCanonical.diff(padLines, cliLines))
        XCTAssertEqual(ArchiveCanonical.lines(mac, authorship: false), cliLines, "Mac → iPad → Mac changed the board")
        XCTAssertFalse(cli.assets.isEmpty)

        // Back on the Mac, the iPad's file still says which cards Claude wrote (purple highlight,
        // "importado de Claude" in Actividad).
        let macLines = ArchiveCanonical.lines(mac), padAuthorship = ArchiveCanonical.lines(pad)
        XCTAssertEqual(macLines, padAuthorship, "authorship (- Mac, + iPad):\n" + ArchiveCanonical.diff(macLines, padAuthorship))
        let macProvenance = try XCTUnwrap(ImportProvenance.scan(mac))
        let padProvenance = try XCTUnwrap(ImportProvenance.scan(pad), "the iPad export lost the agent's authorship")
        XCTAssertEqual(padProvenance.actor, "agent:claude-code")
        XCTAssertEqual(padProvenance.itemIds.count, macProvenance.itemIds.count)
        XCTAssertEqual(padProvenance.connectionIds.count, macProvenance.connectionIds.count)
    }
}
