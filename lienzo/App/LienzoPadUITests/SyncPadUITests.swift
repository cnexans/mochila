import XCTest

/// «Mis dispositivos» on the iPad simulator against the in-process fake peer (`MOCHILA_SYNC_FAKE=<scenario>`): twin
/// of LienzoUITests/SyncUITests. The simulator has no camera, so pairing uses the verification code. PNGs per step go
/// to `$LIENZO_SYNC_SHOTS` (default /private/tmp/lienzo-e2e-artifacts/sync-ipad).
final class SyncPadUITests: PadUITestCase {
    private let ipad = String(repeating: "01", count: 32)
    private let folder = "00000000-0000-4000-8000-000000000010"
    private let child = "00000000-0000-4000-8000-000000000012"

    private func launchSync(_ scenario: String, extra: [String: String] = [:]) throws {
        if (try? store.boards().isEmpty) ?? true { _ = try makeBoard("Tesis") }
        app.launchEnvironment["MOCHILA_SYNC_FAKE"] = scenario
        for (k, v) in extra { app.launchEnvironment[k] = v }
        launch()
        XCTAssertTrue(element(SyncAccessibilityID.sidebarThisDevice).waitForExistence(timeout: uiTimeout),
                      "«Mis dispositivos» is missing from the sidebar")
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let e = element(id)
        XCTAssertTrue(e.waitForExistence(timeout: uiTimeout), "\(id) not found", file: file, line: line)
        e.tap()
    }

    private func waitForText(_ id: String, containing needle: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(uiTimeout)
        var text = ""
        repeat {
            let e = element(id)
            text = e.exists ? (e.label.isEmpty ? (e.value as? String ?? "") : e.label) : ""
            if text.contains(needle) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        } while Date() < deadline
        XCTFail("\(id) does not say «\(needle)»: «\(text)»", file: file, line: line)
    }

    private func shot(_ step: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = "sync-\(name)-\(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let base = ProcessInfo.processInfo.environment["LIENZO_SYNC_SHOTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lienzo-e2e-artifacts/sync-ipad"
        try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        let test = name.components(separatedBy: " ").last?.trimmingCharacters(in: CharacterSet(charactersIn: "]")) ?? "test"
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: base).appendingPathComponent("ipad-\(test)-\(step).png"))
    }

    func test_pairRejectedThenAcceptedThenEmptySelection() throws {
        try launchSync("noDevices")
        tap(SyncAccessibilityID.sidebarPair)
        tap(SyncAccessibilityID.pairCode)
        tap(SyncAccessibilityID.pairReject)
        waitForText(SyncAccessibilityID.pairMessage, containing: "No se compartió ningún archivo")
        XCTAssertFalse(element(SyncAccessibilityID.sidebarDevice(ipad)).exists)
        shot("1-rejected")
        tap(SyncAccessibilityID.pairCode)
        tap(SyncAccessibilityID.pairAccept)
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Guardar sin sincronizar")
        tap(SyncAccessibilityID.selectionPrimary)
        waitForText(SyncAccessibilityID.notice, containing: "Sin acceso a documentos")
        shot("2-no-access")
    }

    func test_selectBoardSubtreeWithCapacityThenApprove() throws {
        try launchSync("proposalEmpty")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.statusChoose)
        tap(SyncAccessibilityID.selectionItem(folder))
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "A descargar 45 MB")
        tap(SyncAccessibilityID.selectionPrimary)
        tap(SyncAccessibilityID.confirmApprove)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        shot("1-up-to-date")
    }

    func test_lowSpaceBlocksUntilTheSelectionShrinks() throws {
        try launchSync("proposalNoSpace")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.statusChoose)
        waitForText(SyncAccessibilityID.selectionDeficit, containing: "Faltan 10 MB")
        XCTAssertFalse(element(SyncAccessibilityID.selectionPrimary).isEnabled)
        tap(SyncAccessibilityID.selectionItem(child))
        XCTAssertTrue(element(SyncAccessibilityID.selectionPrimary).waitForExistence(timeout: uiTimeout))
        let deadline = Date().addingTimeInterval(uiTimeout)
        while !element(SyncAccessibilityID.selectionPrimary).isEnabled && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTAssertTrue(element(SyncAccessibilityID.selectionPrimary).isEnabled)
        shot("1-reduced")
    }

    func test_pauseManualRoundAndForget() throws {
        try launchSync("paused")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En pausa")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.statusSyncNow)
        waitForText(SyncAccessibilityID.notice, containing: "La pausa sigue activa")
        tap(SyncAccessibilityID.statusPause)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        tap(SyncAccessibilityID.statusForget)
        tap(SyncAccessibilityID.forgetConfirm)
        XCTAssertTrue(element(SyncAccessibilityID.pairShowQR).waitForExistence(timeout: uiTimeout))
        shot("1-forgotten")
    }

    func test_outOfSelectionChildCardOffersToExtend() throws {
        let parent = try makeBoard("Tesis")
        let sub = try makeBoard("Bibliografía", parent: parent.id)
        try launchSync("outOfSelection", extra: ["MOCHILA_SYNC_FAKE_BOARD": sub.id])
        openBoard(parent)
        XCTAssertTrue(element(SyncAccessibilityID.outOfSelection(sub.id)).waitForExistence(timeout: uiTimeout))
        shot("1-card")
        tap(SyncAccessibilityID.extendSelection(sub.id))
        waitForText(SyncAccessibilityID.title, containing: "Qué sincronizar")
        shot("2-selection")
    }

    // MARK: Review, Papelera, compatibility and connectivity (M30)

    private func uuid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    /// «Revisar versiones» with both previews; «Conservar ambas» applies.
    func test_reviewKeepBoth() throws {
        try launchSync("reviewReady")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.reviewOpen(uuid(30)))
        waitForText(SyncAccessibilityID.title, containing: "Revisar versiones")
        waitForText(SyncAccessibilityID.reviewRemote, containing: "iPad")
        waitForText(SyncAccessibilityID.reviewOutcome, containing: "dos documentos independientes")
        shot("1-review")
        tap(SyncAccessibilityID.reviewLater)
        waitForText(SyncAccessibilityID.notice, containing: "Revisión pendiente")
        tap(SyncAccessibilityID.reviewApply)
        waitForText(SyncAccessibilityID.notice, containing: "Se conservaron las dos versiones")
        shot("2-kept-both")
    }

    /// The new Papelera lists synchronized deletions with the days left and restores them.
    func test_papeleraRestoresABoard() throws {
        try launchSync("trash")
        tap(AccessibilityID.sidebarSyncTrash)
        waitForText(SyncAccessibilityID.trashRetention, containing: "30 días en cada dispositivo")
        waitForText(SyncAccessibilityID.trashItem(uuid(12)), containing: "Quedan 29 días")
        shot("1-trash")
        tap(SyncAccessibilityID.trashRestore(uuid(12)))
        waitForText(SyncAccessibilityID.trashNotice, containing: "Bibliografía se restauró")
        shot("2-restored")
    }

    /// «Actualización necesaria» names the blocked board and «Pendiente · imagen v2»; offline explains isolation.
    func test_updateNeededThenOffline() throws {
        try launchSync("unsupportedType")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Actualización necesaria")
        waitForText(SyncAccessibilityID.statusPendingDocument, containing: "Pendiente · imagen v2")
        XCTAssertTrue(element(SyncAccessibilityID.statusRetry).exists)
        shot("1-update-needed")
        app.terminate()
        try launchSync("unreachable")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusOffline, containing: "punto de acceso")
        XCTAssertTrue(element(SyncAccessibilityID.statusConnectQR).exists)
        shot("2-offline")
    }

    /// A board moved out of the selection on the other device stays here, detached, with a notice.
    func test_scopeExitNotice() throws {
        try launchSync("scopeExit")
        tap(SyncAccessibilityID.sidebarThisDevice)
        waitForText(SyncAccessibilityID.detached(uuid(12)), containing: "salió de la selección en iPad")
        shot("1-scope-exit")
    }
}
