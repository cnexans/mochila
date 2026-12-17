import AppKit
import XCTest

/// «Mis dispositivos» on macOS against the in-process fake peer (`MOCHILA_SYNC_FAKE=<scenario>`, FakeSyncService in
/// MochilaSyncCore): pairing rejected and accepted, selection with capacity and approval, pause with a manual round,
/// and forgetting (docs/2026/12-15-sincronizacion-local/ui/README.md «Guion de revisión»). Each step leaves a PNG in
/// `$LIBRETA_E2E_ARTIFACTS/sync/` (`make e2e-ui` copies it to e2e-artifacts/ui/sync).
final class SyncUITests: LibretaUITestCase {
    private let ipad = String(repeating: "01", count: 32)

    private func launchSync(_ scenario: String) {
        launch(environment: ["MOCHILA_SYNC_FAKE": scenario])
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
        let base = ProcessInfo.processInfo.environment["LIBRETA_E2E_ARTIFACTS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "/private/tmp/libreta-e2e-artifacts"
        let dir = URL(fileURLWithPath: base).appendingPathComponent("sync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let test = name.components(separatedBy: " ").last?.trimmingCharacters(in: CharacterSet(charactersIn: "]")) ?? "test"
        try? image.pngRepresentation.write(to: dir.appendingPathComponent("mac-\(test)-\(step).png"))
    }

    /// Nothing happens on the network until the user turns sync on.
    func test_syncIsOffUntilEnabled() {
        launchSync("off")
        let footer = element(AccessibilityID.sidebarFooter)
        XCTAssertTrue(axText(footer).contains("Sincronización desactivada"), axText(footer))
        XCTAssertFalse(element(SyncAccessibilityID.sidebarPair).exists, "pairing offered before consent")
        click(SyncAccessibilityID.sidebarThisDevice)
        shot("1-off")
        click(SyncAccessibilityID.enable)
        XCTAssertTrue(element(SyncAccessibilityID.sidebarPair).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(element(SyncAccessibilityID.devicesPair).waitForExistence(timeout: uiTimeout))
        shot("2-on")
    }

    /// «No coinciden» shares nothing: no device appears and the reason is shown.
    func test_pairRejectedSharesNothing() {
        launchSync("noDevices")
        click(SyncAccessibilityID.sidebarPair)
        click(SyncAccessibilityID.pairCode)
        XCTAssertEqual(text(SyncAccessibilityID.pairCodeValue).filter(\.isNumber), "482913")
        shot("1-code")
        click(SyncAccessibilityID.pairReject)
        waitForText(SyncAccessibilityID.pairMessage, containing: "No se compartió ningún archivo")
        XCTAssertFalse(element(SyncAccessibilityID.sidebarDevice(ipad)).exists, "a rejected device was added")
        shot("2-rejected")
    }

    /// «Los códigos coinciden» opens «Qué sincronizar» with nothing selected; saving it grants no documents.
    func test_pairAcceptedThenEmptySelection() {
        launchSync("noDevices")
        click(SyncAccessibilityID.sidebarPair)
        click(SyncAccessibilityID.pairCode)
        click(SyncAccessibilityID.pairAccept)
        waitForText(SyncAccessibilityID.title, containing: "Qué sincronizar")
        XCTAssertTrue(element(SyncAccessibilityID.sidebarDevice(ipad)).waitForExistence(timeout: uiTimeout))
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Guardar sin sincronizar")
        shot("1-empty-selection")
        click(SyncAccessibilityID.selectionPrimary)
        waitForText(SyncAccessibilityID.notice, containing: "Sin acceso a documentos")
        waitForText(SyncAccessibilityID.statusTitle, containing: "iPad vinculado")
        shot("2-no-access")
    }

    /// Choosing a folder covers its subtree; «Revisar acceso» asks for confirmation, then «Al día con iPad».
    func test_selectApproveThenUpToDate() {
        launchSync("proposalEmpty")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.statusChoose)
        click(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000010"))
        XCTAssertTrue(waitUntil { (self.element(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000012")).value as? String) == "1" },
                      "the folder did not select its subtree")
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "Descarga 45 MB")
        waitForText(SyncAccessibilityID.selectionPrimary, containing: "Revisar acceso")
        shot("1-selection")
        click(SyncAccessibilityID.selectionPrimary)
        XCTAssertTrue(element(SyncAccessibilityID.confirmApprove).waitForExistence(timeout: uiTimeout))
        shot("2-confirm")
        click(SyncAccessibilityID.confirmApprove)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        shot("3-up-to-date")
    }

    /// The PRD storage case: 60 MB free, 50 MB download, 70 MB peak blocks the start; one document less allows it.
    func test_lowSpaceBlocksUntilTheSelectionShrinks() {
        launchSync("proposalNoSpace")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.statusChoose)
        waitForText(SyncAccessibilityID.selectionDeficit, containing: "Faltan 10 MB")
        let primary = element(SyncAccessibilityID.selectionPrimary)
        XCTAssertFalse(primary.isEnabled, "«Sin espacio» must be disabled")
        shot("1-no-space")
        click(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000012"))
        XCTAssertTrue(waitUntil { primary.isEnabled }, "reducing the selection did not enable the start")
        XCTAssertFalse(element(SyncAccessibilityID.selectionDeficit).exists)
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "Necesita 55 MB")
        shot("2-reduced")
    }

    /// «Pausar» keeps a manual «Sincronizar ahora» available; the round runs and pause stays on until «Reanudar».
    func test_pauseThenManualRound() {
        launchSync("paused")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En pausa")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Cambios pendientes")
        shot("1-paused-pending")
        click(SyncAccessibilityID.statusSyncNow)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Sincronización en pausa")
        waitForText(SyncAccessibilityID.notice, containing: "La pausa sigue activa")
        shot("2-manual-round")
        click(SyncAccessibilityID.statusPause)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        waitForText(SyncAccessibilityID.sidebarDevice(ipad), containing: "En la red local")
        shot("3-resumed")
    }

    /// «Olvidar dispositivo» asks first, removes the device and goes back to pairing.
    func test_forgetReturnsToPairing() {
        launchSync("upToDate")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        click(SyncAccessibilityID.statusForget)
        XCTAssertTrue(element(SyncAccessibilityID.forgetConfirm).waitForExistence(timeout: uiTimeout))
        shot("1-confirm")
        click(SyncAccessibilityID.forgetConfirm)
        XCTAssertTrue(element(SyncAccessibilityID.pairShowQR).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil { !self.element(SyncAccessibilityID.sidebarDevice(self.ipad)).exists })
        shot("2-pairing")
    }

    /// «Sincronizando…» shows progress; «Cancelar» leaves the changes pending.
    func test_cancelLeavesChangesPending() {
        launchSync("syncing")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Sincronizando")
        XCTAssertTrue(element(SyncAccessibilityID.statusProgress).exists)
        shot("1-syncing")
        click(SyncAccessibilityID.statusCancel)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Cambios pendientes")
        shot("2-cancelled")
    }
}
