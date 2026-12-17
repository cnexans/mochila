import XCTest

/// «Mis dispositivos» on macOS against the in-process fake peer (`MOCHILA_SYNC_FAKE=<scenario>`, FakeSyncService in
/// MochilaSyncCore): pairing rejected and accepted, a board subtree with capacity and approval, pause with a manual
/// round, forgetting, and «Fuera de la selección» on a child board card. Each step leaves a PNG in
/// `$LIENZO_E2E_ARTIFACTS/sync/` (`make e2e-ui` copies it into e2e-artifacts/).
final class SyncUITests: LienzoUITestCase {
    private let ipad = String(repeating: "01", count: 32)
    private let folder = "00000000-0000-4000-8000-000000000010"
    private let child = "00000000-0000-4000-8000-000000000012"

    private func launchSync(_ scenario: String, extra: [String: String] = [:]) throws {
        if (try? library.store.boards().isEmpty) ?? true { try library.makeBoard("Tesis") }
        app.launchEnvironment["MOCHILA_SYNC_FAKE"] = scenario
        for (k, v) in extra { app.launchEnvironment[k] = v }
        launchApp()
        XCTAssertTrue(element(SyncAccessibilityID.sidebarThisDevice).waitForExistence(timeout: uiTimeout),
                      "«Mis dispositivos» is missing from the sidebar")
    }

    private func click(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        clickWhenHittable(element(id), file: file, line: line)
    }

    private func waitForText(_ id: String, containing needle: String, file: StaticString = #filePath, line: UInt = #line) {
        let ok = waitUntil(timeout: uiTimeout) { self.element(id).exists && self.axText(self.element(id)).contains(needle) }
        XCTAssertTrue(ok, "\(id) does not say «\(needle)»: «\(axText(element(id)))»", file: file, line: line)
    }

    private func shot(_ step: String) {
        let image = app.windows.firstMatch.exists ? app.windows.firstMatch.screenshot() : XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = "sync-\(name)-\(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let base = ProcessInfo.processInfo.environment["LIENZO_E2E_ARTIFACTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/lienzo-e2e-artifacts"
        let dir = URL(fileURLWithPath: base).appendingPathComponent("sync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let test = name.components(separatedBy: " ").last?.trimmingCharacters(in: CharacterSet(charactersIn: "]")) ?? "test"
        try? image.pngRepresentation.write(to: dir.appendingPathComponent("mac-\(test)-\(step).png"))
    }

    /// Consent first: no pairing, no devices until «Activar sincronización local».
    func test_syncIsOffUntilEnabled() throws {
        try launchSync("off")
        XCTAssertFalse(element(SyncAccessibilityID.sidebarPair).exists, "pairing offered before consent")
        click(SyncAccessibilityID.sidebarThisDevice)
        shot("1-off")
        click(SyncAccessibilityID.enable)
        XCTAssertTrue(element(SyncAccessibilityID.sidebarPair).waitForExistence(timeout: uiTimeout))
        shot("2-on")
    }

    func test_pairRejectedThenAcceptedThenEmptySelection() throws {
        try launchSync("noDevices")
        click(SyncAccessibilityID.sidebarPair)
        click(SyncAccessibilityID.pairCode)
        shot("1-code")
        click(SyncAccessibilityID.pairReject)
        waitForText(SyncAccessibilityID.pairMessage, containing: "No se compartió ningún archivo")
        XCTAssertFalse(element(SyncAccessibilityID.sidebarDevice(ipad)).exists, "a rejected device was added")
        shot("2-rejected")
        click(SyncAccessibilityID.pairCode)
        click(SyncAccessibilityID.pairAccept)
        waitForText(SyncAccessibilityID.title, containing: "Qué sincronizar")
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Guardar sin sincronizar")
        click(SyncAccessibilityID.selectionPrimary)
        waitForText(SyncAccessibilityID.notice, containing: "Sin acceso a documentos")
        shot("3-no-access")
    }

    /// A parent board covers its sub-boards; the capacity box follows; approval leads to «Al día».
    /// Carlos 2026-12-17: one proposer after pairing. The scanner waits, naming who chooses; the peer's proposal is
    /// shown read-only and «Aprobar» starts the sync without a second sheet.
    func test_waitForThePeerThenApproveItsProposalAsAWhole() throws {
        try launchSync("awaitingProposal")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        XCTAssertTrue(element(SyncAccessibilityID.selectionAwaiting).waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(element(SyncAccessibilityID.statusChoose).exists, "«Elegir contenido» while the iPad chooses")
        shot("1-awaiting")
        app.terminate()
        try launchSync("proposalFromPeer")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.statusProposal)
        waitForText(SyncAccessibilityID.title, containing: "iPad propone sincronizar")
        XCTAssertTrue(element(SyncAccessibilityID.selectionApproval).waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(element(SyncAccessibilityID.selectionAll).exists, "a peer's proposal has no toggles")
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Aprobar")
        waitForText(SyncAccessibilityID.selectionCancel, containing: "Rechazar")
        shot("2-approval")
        click(SyncAccessibilityID.selectionPrimary)
        XCTAssertFalse(element(SyncAccessibilityID.confirmApprove).waitForExistence(timeout: 2), "no second confirmation")
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        shot("3-up-to-date")
    }

    func test_selectBoardSubtreeWithCapacityThenApprove() throws {
        try launchSync("proposalEmpty")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.statusChoose)
        click(SyncAccessibilityID.selectionItem(folder))
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { (self.element(SyncAccessibilityID.selectionItem(self.child)).value as? String) == SyncAccessibilityID.checkedValue })
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "A descargar 45 MB")
        shot("1-subtree")
        click(SyncAccessibilityID.selectionPrimary)
        click(SyncAccessibilityID.confirmApprove)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        shot("2-up-to-date")
    }

    func test_lowSpaceBlocksUntilTheSelectionShrinks() throws {
        try launchSync("proposalNoSpace")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.statusChoose)
        waitForText(SyncAccessibilityID.selectionDeficit, containing: "Faltan 10 MB")
        let primary = element(SyncAccessibilityID.selectionPrimary)
        XCTAssertFalse(primary.isEnabled)
        click(SyncAccessibilityID.selectionItem(child))
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { primary.isEnabled })
        shot("1-reduced")
    }

    func test_pauseManualRoundAndForget() throws {
        try launchSync("paused")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En pausa")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Cambios pendientes")
        click(SyncAccessibilityID.statusSyncNow)
        waitForText(SyncAccessibilityID.notice, containing: "La pausa sigue activa")
        shot("1-manual-round")
        click(SyncAccessibilityID.statusPause)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        click(SyncAccessibilityID.statusForget)
        click(SyncAccessibilityID.forgetConfirm)
        XCTAssertTrue(element(SyncAccessibilityID.pairShowQR).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { !self.element(SyncAccessibilityID.sidebarDevice(self.ipad)).exists })
        shot("2-forgotten")
    }

    /// A child board outside the selection is marked on its card and only «Ampliar selección» goes further:
    /// it opens «Qué sincronizar» for the pair (nothing is fetched silently).
    func test_outOfSelectionChildCardOffersToExtend() throws {
        let parent = try library.makeBoard("Tesis")
        let sub = try library.makeBoard("Bibliografía", parent: parent.id)
        try launchSync("outOfSelection", extra: ["MOCHILA_SYNC_FAKE_BOARD": sub.id])
        openBoardFromSidebar(parent.id)
        XCTAssertTrue(element(SyncAccessibilityID.outOfSelection(sub.id)).waitForExistence(timeout: uiTimeout),
                      "the child board card does not say «Fuera de la selección»")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En la red local")
        shot("1-card")
        click(SyncAccessibilityID.extendSelection(sub.id))
        waitForText(SyncAccessibilityID.title, containing: "Qué sincronizar")
        XCTAssertEqual(element(SyncAccessibilityID.selectionItem(child)).value as? String, SyncAccessibilityID.uncheckedValue,
                       "the child must not be selected without the user")
        shot("2-selection")
    }

    // MARK: Review, Papelera, compatibility and connectivity (M30)

    private func uuid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    /// «Revisar versiones» with both previews; «Conservar ambas» applies.
    func test_reviewKeepBoth() throws {
        try launchSync("reviewReady")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.reviewOpen(uuid(30)))
        waitForText(SyncAccessibilityID.title, containing: "Revisar versiones")
        XCTAssertTrue(axText(element(SyncAccessibilityID.reviewRemote)).contains("iPad"))
        waitForText(SyncAccessibilityID.reviewOutcome, containing: "dos documentos independientes")
        shot("1-review")
        click(SyncAccessibilityID.reviewLater)
        waitForText(SyncAccessibilityID.notice, containing: "Revisión pendiente")
        click(SyncAccessibilityID.reviewApply)
        waitForText(SyncAccessibilityID.notice, containing: "Se conservaron las dos versiones")
        shot("2-kept-both")
    }

    /// The new Papelera lists synchronized deletions with the days left and restores them.
    func test_papeleraRestoresABoard() throws {
        try launchSync("trash")
        click(AccessibilityID.sidebarSyncTrash)
        waitForText(SyncAccessibilityID.trashRetention, containing: "30 días en cada dispositivo")
        waitForText(SyncAccessibilityID.trashItem(uuid(12)), containing: "Quedan 29 días")
        shot("1-trash")
        click(SyncAccessibilityID.trashRestore(uuid(12)))
        waitForText(SyncAccessibilityID.trashNotice, containing: "Bibliografía se restauró")
        shot("2-restored")
    }

    /// «Actualización necesaria» names the blocked board and «Pendiente · imagen v2»; offline explains isolation.
    func test_updateNeededThenOffline() throws {
        try launchSync("unsupportedType")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Actualización necesaria")
        waitForText(SyncAccessibilityID.statusPendingDocument, containing: "Pendiente · imagen v2")
        XCTAssertTrue(element(SyncAccessibilityID.statusRetry).exists)
        shot("1-update-needed")
        app.terminate()
        try launchSync("unreachable")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusOffline, containing: "punto de acceso")
        XCTAssertTrue(element(SyncAccessibilityID.statusConnectQR).exists)
        shot("2-offline")
    }

    /// A board moved out of the selection on the other device stays here, detached, with a notice.
    func test_scopeExitNotice() throws {
        try launchSync("scopeExit")
        click(SyncAccessibilityID.sidebarThisDevice)
        waitForText(SyncAccessibilityID.detached(uuid(12)), containing: "salió de la selección en iPad")
        shot("1-scope-exit")
    }
}
