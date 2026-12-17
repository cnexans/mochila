import XCTest

/// «Mis dispositivos» on the iPad simulator against the in-process fake peer (`MOCHILA_SYNC_FAKE=<scenario>`, FakeSyncService in
/// MochilaSyncCore): pairing rejected and accepted, selection with capacity and approval, pause with a manual round,
/// and forgetting (docs/2026/12-15-sincronizacion-local/ui/README.md «Guion de revisión»). Twin of the macOS
/// LibretaUITests/SyncUITests. Each step leaves a PNG in `$LIBRETA_SYNC_SHOTS` (`make e2e-ipad`:
/// e2e-artifacts/sync-ipad). The camera scanner is not available in the simulator: pairing uses the code.
final class SyncPadUITests: PadUITestCase {
    private let ipad = String(repeating: "01", count: 32)

    private func launchSync(_ scenario: String) {
        app.launchEnvironment["MOCHILA_SYNC_FAKE"] = scenario
        launch()
        XCTAssertTrue(element(SyncAccessibilityID.sidebarThisDevice).waitForExistence(timeout: uiTimeout),
                      "«Mis dispositivos» is missing from the sidebar")
    }

    private func text(_ id: String) -> String {
        let e = element(id)
        _ = e.waitForExistence(timeout: uiTimeout)
        return axText(e)
    }

    private func waitForText(_ id: String, containing needle: String, file: StaticString = #filePath, line: UInt = #line) {
        let ok = waitUntil(timeout: uiTimeout) { self.element(id).exists && self.axText(self.element(id)).contains(needle) }
        XCTAssertTrue(ok, "\(id) does not say «\(needle)»: «\(axText(element(id)))»", file: file, line: line)
    }

    /// A picture of the window per step, for review (not compared).
    private func shot(_ step: String) {
        let image = app.windows.firstMatch.exists ? app.windows.firstMatch.screenshot() : XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = "sync-\(name)-\(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let base = ProcessInfo.processInfo.environment["LIBRETA_SYNC_SHOTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/libreta-e2e-artifacts/sync-ipad"
        let dir = URL(fileURLWithPath: base, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let test = name.components(separatedBy: " ").last?.trimmingCharacters(in: CharacterSet(charactersIn: "]")) ?? "test"
        try? image.pngRepresentation.write(to: dir.appendingPathComponent("ipad-\(test)-\(step).png"))
    }

    /// Nothing happens on the network until the user turns sync on.
    func test_syncIsOffUntilEnabled() {
        launchSync("off")
        XCTAssertFalse(element(SyncAccessibilityID.sidebarPair).exists, "pairing offered before consent")
        tap(SyncAccessibilityID.sidebarThisDevice)
        shot("1-off")
        tap(SyncAccessibilityID.enable)
        XCTAssertTrue(element(SyncAccessibilityID.sidebarPair).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(element(SyncAccessibilityID.devicesPair).waitForExistence(timeout: uiTimeout))
        shot("2-on")
    }

    /// «No coinciden» shares nothing: no device appears and the reason is shown.
    func test_pairRejectedSharesNothing() {
        launchSync("noDevices")
        tap(SyncAccessibilityID.sidebarPair)
        tap(SyncAccessibilityID.pairCode)
        XCTAssertEqual(text(SyncAccessibilityID.pairCodeValue).filter(\.isNumber), "482913")
        shot("1-code")
        tap(SyncAccessibilityID.pairReject)
        waitForText(SyncAccessibilityID.pairMessage, containing: "No se compartió ningún archivo")
        XCTAssertFalse(element(SyncAccessibilityID.sidebarDevice(ipad)).exists, "a rejected device was added")
        shot("2-rejected")
    }

    /// «Los códigos coinciden» opens «Qué sincronizar» with nothing selected; saving it grants no documents.
    func test_pairAcceptedThenEmptySelection() {
        launchSync("noDevices")
        tap(SyncAccessibilityID.sidebarPair)
        tap(SyncAccessibilityID.pairCode)
        tap(SyncAccessibilityID.pairAccept)
        waitForText(SyncAccessibilityID.title, containing: "Qué sincronizar")
        XCTAssertTrue(element(SyncAccessibilityID.sidebarDevice(ipad)).waitForExistence(timeout: uiTimeout))
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Guardar sin sincronizar")
        shot("1-empty-selection")
        tap(SyncAccessibilityID.selectionPrimary)
        waitForText(SyncAccessibilityID.notice, containing: "Sin acceso a documentos")
        waitForText(SyncAccessibilityID.statusTitle, containing: "iPad vinculado")
        shot("2-no-access")
    }

    /// Choosing a folder covers its subtree; «Revisar acceso» asks for confirmation, then «Al día con iPad».
    func test_selectApproveThenUpToDate() {
        launchSync("proposalEmpty")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.statusChoose)
        tap(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000010"))
        XCTAssertTrue(waitUntil { (self.element(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000012")).value as? String) == SyncAccessibilityID.checkedValue },
                      "the folder did not select its subtree")
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "A descargar 45 MB")
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Revisar acceso")
        shot("1-selection")
        tap(SyncAccessibilityID.selectionPrimary)
        XCTAssertTrue(element(SyncAccessibilityID.confirmApprove).waitForExistence(timeout: uiTimeout))
        shot("2-confirm")
        tap(SyncAccessibilityID.confirmApprove)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        shot("3-up-to-date")
    }

    /// The PRD storage case: 60 MB free, 50 MB download, 70 MB peak blocks the start; one document less allows it.
    func test_lowSpaceBlocksUntilTheSelectionShrinks() {
        launchSync("proposalNoSpace")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.statusChoose)
        waitForText(SyncAccessibilityID.selectionDeficit, containing: "Faltan 10 MB")
        let primary = element(SyncAccessibilityID.selectionPrimary)
        XCTAssertFalse(primary.isEnabled, "«Sin espacio» must be disabled")
        shot("1-no-space")
        tap(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000012"))
        XCTAssertTrue(waitUntil { primary.isEnabled }, "reducing the selection did not enable the start")
        XCTAssertFalse(element(SyncAccessibilityID.selectionDeficit).exists)
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "Necesita 55 MB")
        shot("2-reduced")
    }

    /// «Pausar» keeps a manual «Sincronizar ahora» available; the round runs and pause stays on until «Reanudar».
    func test_pauseThenManualRound() {
        launchSync("paused")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En pausa")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Cambios pendientes")
        shot("1-paused-pending")
        tap(SyncAccessibilityID.statusSyncNow)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Sincronización en pausa")
        waitForText(SyncAccessibilityID.notice, containing: "La pausa sigue activa")
        shot("2-manual-round")
        tap(SyncAccessibilityID.statusPause)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En la red local")
        shot("3-resumed")
    }

    /// «Olvidar dispositivo» asks first, removes the device and goes back to pairing.
    func test_forgetReturnsToPairing() {
        launchSync("upToDate")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        tap(SyncAccessibilityID.statusForget)
        XCTAssertTrue(element(SyncAccessibilityID.forgetConfirm).waitForExistence(timeout: uiTimeout))
        shot("1-confirm")
        tap(SyncAccessibilityID.forgetConfirm)
        XCTAssertTrue(element(SyncAccessibilityID.pairShowQR).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil { !self.element(SyncAccessibilityID.sidebarDevice(self.ipad)).exists })
        shot("2-pairing")
    }

    /// «Sincronizando…» shows progress; «Cancelar» leaves the changes pending.
    func test_cancelLeavesChangesPending() {
        launchSync("syncing")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Sincronizando")
        XCTAssertTrue(element(SyncAccessibilityID.statusProgress).exists)
        shot("1-syncing")
        tap(SyncAccessibilityID.statusCancel)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Cambios pendientes")
        shot("2-cancelled")
    }

    // MARK: Review, Papelera, compatibility and connectivity (M29)

    private func uuid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    func test_reviewKeepBoth() {
        launchSync("reviewReady")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        tap(SyncAccessibilityID.reviewOpen(uuid(30)))
        waitForText(SyncAccessibilityID.title, containing: "Revisar versiones")
        XCTAssertTrue(axText(element(SyncAccessibilityID.reviewRemote)).contains("Hoy,"))
        shot("1-review")
        tap(SyncAccessibilityID.reviewLater)
        waitForText(SyncAccessibilityID.notice, containing: "Revisión pendiente")
        tap(SyncAccessibilityID.reviewApply)
        waitForText(SyncAccessibilityID.notice, containing: "Se conservaron las dos versiones")
        shot("2-kept-both")
    }

    func test_papeleraRestoresASyncedDeletion() {
        launchSync("trash")
        tap(AccessibilityID.sidebarTrash)
        waitForText(SyncAccessibilityID.trashItem(uuid(12)), containing: "Quedan 29 días")
        shot("1-trash")
        tap(SyncAccessibilityID.trashRestore(uuid(12)))
        waitForText(SyncAccessibilityID.trashNotice, containing: "Álgebra se restauró")
        shot("2-restored")
    }

    func test_updateNeededAndOffline() {
        launchSync("unsupportedType")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusPendingDocument, containing: "Pendiente · imagen v2")
        shot("1-update-needed")
        app.terminate()
        launchSync("unreachable")
        tap(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusOffline, containing: "punto de acceso")
        XCTAssertTrue(element(SyncAccessibilityID.statusConnectQR).exists)
        shot("2-offline")
    }

    func test_scopeExitNotice() {
        launchSync("scopeExit")
        tap(SyncAccessibilityID.sidebarThisDevice)
        waitForText(SyncAccessibilityID.detached(uuid(12)), containing: "salió de la selección en iPad")
        shot("1-scope-exit")
    }
}
