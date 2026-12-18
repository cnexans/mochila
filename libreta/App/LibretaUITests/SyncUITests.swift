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

    /// Carlos 2026-12-17: one proposer after pairing. The scanner waits, naming who chooses; the peer's proposal is
    /// shown read-only and «Aprobar» starts the sync without a second sheet.
    func test_waitForThePeerThenApproveItsProposalAsAWhole() throws {
        launchSync("awaitingProposal")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        XCTAssertTrue(element(SyncAccessibilityID.selectionAwaiting).waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(element(SyncAccessibilityID.statusChoose).exists, "«Elegir contenido» while the iPad chooses")
        shot("1-awaiting")
        app.terminate()
        launchSync("proposalFromPeer")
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

    /// Choosing a folder covers its subtree; «Revisar acceso» asks for confirmation, then «Al día con iPad».
    func test_selectApproveThenUpToDate() {
        launchSync("proposalEmpty")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.statusChoose)
        click(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000010"))
        XCTAssertTrue(waitUntil { (self.element(SyncAccessibilityID.selectionItem("00000000-0000-4000-8000-000000000012")).value as? String) == SyncAccessibilityID.checkedValue },
                      "the folder did not select its subtree")
        waitForText(SyncAccessibilityID.selectionCapacityLocal, containing: "A descargar 45 MB")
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

    // MARK: Review, Papelera, compatibility and connectivity (M29)

    private func uuid(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", n) }

    /// «Revisar versiones»: two previews with device and time, «Más tarde» keeps it pending, «Conservar ambas» applies.
    func test_reviewKeepBoth() {
        launchSync("reviewReady")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.reviewOpen(uuid(30)))
        waitForText(SyncAccessibilityID.title, containing: "Revisar versiones")
        XCTAssertTrue(axText(element(SyncAccessibilityID.reviewLocal)).contains("Mi Mac"))
        XCTAssertTrue(axText(element(SyncAccessibilityID.reviewRemote)).contains("iPad"))
        XCTAssertTrue(axText(element(SyncAccessibilityID.reviewRemote)).contains("Hoy,"))
        waitForText(SyncAccessibilityID.reviewOutcome, containing: "dos documentos independientes")
        shot("1-review")
        click(SyncAccessibilityID.reviewLater)
        waitForText(SyncAccessibilityID.notice, containing: "Revisión pendiente")
        click(SyncAccessibilityID.reviewRemote)
        waitForText(SyncAccessibilityID.reviewOutcome, containing: "quedará archivada")
        click(SyncAccessibilityID.reviewBoth)
        click(SyncAccessibilityID.reviewApply)
        waitForText(SyncAccessibilityID.notice, containing: "Se conservaron las dos versiones")
        shot("2-kept-both")
    }

    /// «Esperando la otra versión»: nothing can be applied until both versions are saved here.
    func test_reviewWaitsForTheOtherVersion() {
        launchSync("reviewWaiting")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        click(SyncAccessibilityID.reviewOpen(uuid(30)))
        XCTAssertTrue(element(SyncAccessibilityID.reviewWaiting).waitForExistence(timeout: uiTimeout))
        XCTAssertFalse(element(SyncAccessibilityID.reviewApply).isEnabled)
        shot("1-waiting")
    }

    /// The Papelera lists synchronized deletions with the days left and restores them.
    func test_papeleraRestoresASyncedDeletion() {
        launchSync("trash")
        click(AccessibilityID.sidebarTrash)
        waitForText(SyncAccessibilityID.trashRetention, containing: "30 días en cada dispositivo")
        waitForText(SyncAccessibilityID.trashItem(uuid(12)), containing: "Quedan 29 días")
        shot("1-trash")
        click(SyncAccessibilityID.trashRestore(uuid(12)))
        waitForText(SyncAccessibilityID.trashNotice, containing: "Álgebra se restauró")
        XCTAssertTrue(waitUntil { !self.element(SyncAccessibilityID.trashItem(self.uuid(12))).exists })
        shot("2-restored")
    }

    /// «Actualización necesaria» names only the blocked document; «Reintentar» runs a round.
    func test_updateNeededBlocksOneDocument() {
        launchSync("unsupportedType")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "Actualización necesaria")
        waitForText(SyncAccessibilityID.statusPendingDocument, containing: "Pendiente · imagen v2")
        waitForText(SyncAccessibilityID.statusUpdateNotice, containing: "Actualizá la app para sincronizar este documento")
        shot("1-update-needed")
        click(SyncAccessibilityID.statusRetry)
        waitForText(SyncAccessibilityID.statusTitle, containing: "Al día con iPad")
        shot("2-retried")
    }

    /// Offline: network isolation is explained (not the permission) and a direct QR connection is offered.
    func test_offlineExplainsIsolationAndOffersQR() {
        launchSync("unreachable")
        click(SyncAccessibilityID.sidebarDevice(ipad))
        waitForText(SyncAccessibilityID.statusTitle, containing: "iPad está sin conexión")
        waitForText(SyncAccessibilityID.statusOffline, containing: "punto de acceso")
        XCTAssertFalse(axText(element(SyncAccessibilityID.statusOffline)).contains("Ajustes"))
        shot("1-offline")
        click(SyncAccessibilityID.statusConnectQR)
        XCTAssertTrue(element(SyncAccessibilityID.pairQR).waitForExistence(timeout: uiTimeout))
        shot("2-qr")
    }

    /// A document that left the selection on the other device stays here, detached, with a notice.
    func test_scopeExitNotice() {
        launchSync("scopeExit")
        click(SyncAccessibilityID.sidebarThisDevice)
        waitForText(SyncAccessibilityID.detached(uuid(12)), containing: "salió de la selección en iPad")
        shot("1-scope-exit")
    }

    /// Moving a synchronized folder to the Papelera explains the subtree first; «Cancelar» keeps it.
    func test_subtreeExplainedBeforeTrashingASyncedFolder() throws {
        let folder = try library.store.createFolder(title: "Universidad")
        let nb = try library.makeNotebook("Física I")
        _ = try library.store.moveNotebook(nb.id, to: folder.id)
        launch(environment: ["MOCHILA_SYNC_FAKE": "upToDate", "MOCHILA_SYNC_FAKE_FOLDER": folder.id])
        let row = element(AccessibilityID.sidebarFolder(folder.id))
        XCTAssertTrue(row.waitForExistence(timeout: uiTimeout))
        row.rightClick()
        menuItem("Mover a la Papelera").click()
        XCTAssertTrue(element(SyncAccessibilityID.subtreeConfirm).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@",
                                                             "1 libreta y sus subcarpetas", "1 libreta y sus subcarpetas"))
            .firstMatch.exists, "no subtree explanation")
        shot("1-subtree")
        click(SyncAccessibilityID.subtreeCancel)
        XCTAssertNil(try library.store.folder(folder.id)?.deletedAt)
        row.rightClick()
        menuItem("Mover a la Papelera").click()
        click(SyncAccessibilityID.subtreeConfirm)
        XCTAssertTrue(waitUntil { (try? self.library.store.folder(folder.id))??.deletedAt != nil }, "not trashed")
    }
}
