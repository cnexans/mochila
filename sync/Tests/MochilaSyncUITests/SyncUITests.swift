import MochilaSyncCore
@testable import MochilaSyncUI
import SwiftUI
import Observation
import XCTest

/// The strings and selection rules of the shared sync screens, plus a render of every fake scenario
/// (PNG files under $MOCHILA_SYNC_SNAPSHOT_DIR when set, for review; e2e-artifacts by `make ui-snapshots`).
final class SyncUITests: XCTestCase {
    let now = FakeSyncService.now

    func testSidebarDetailsSayWhereEachDeviceIs() {
        var d = SyncDeviceSummary(pin: FakeSyncService.ipad, name: "iPad", platform: .ipad, status: .upToDate,
                                  lastContact: now.addingTimeInterval(-3600), documents: 3)
        XCTAssertEqual(SyncText.sidebarDetail(d, paused: false, now: now), "En la red local")
        XCTAssertEqual(SyncText.sidebarDetail(d, paused: true, now: now), "En pausa")
        d.status = .unreachable
        XCTAssertEqual(SyncText.sidebarDetail(d, paused: true, now: now), "Sin conexión · hace 1 h")
        XCTAssertEqual(SyncText.lastContact(now.addingTimeInterval(-30), now: now), "Último encuentro · hace un momento")
        XCTAssertEqual(SyncText.lastContact(now.addingTimeInterval(-2 * 86_400), now: now), "Último encuentro · hace 2 días")
        XCTAssertEqual(SyncText.lastContact(nil, now: now), "Sin encuentros todavía")
    }

    func testStatusTitlesFollowThePrototype() {
        var d = SyncDeviceSummary(pin: FakeSyncService.ipad, name: "iPad", platform: .ipad, status: .upToDate,
                                  lastContact: now, documents: 3)
        XCTAssertEqual(SyncText.statusTitle(d, paused: false), "Al día con iPad")
        XCTAssertEqual(SyncText.statusTitle(d, paused: true), "Sincronización en pausa")
        d.status = .syncing(bytes: 12_000_000, of: 50_000_000)
        XCTAssertEqual(SyncText.statusTitle(d, paused: false), "Sincronizando…")
        d.status = .pending(documents: 2)
        XCTAssertEqual(SyncText.statusTitle(d, paused: true), "Cambios pendientes")
        XCTAssertEqual(SyncText.statusDetail(d, now: now), "2 documentos esperan el próximo encuentro.")
        d.status = .error(SyncUserError(code: .unsupportedType))
        XCTAssertEqual(SyncText.statusTitle(d, paused: false), "Actualización necesaria")
        XCTAssertEqual(SyncText.progress(bytes: 12_400_000, of: 50_000_000), "12 de 50 MB")
        // Fix round 3: a proposal of ours waits on the peer; a peer proposal we approved waits only for a round.
        d.status = .awaitingApproval
        XCTAssertEqual(SyncText.statusTitle(d, paused: false), "Confirmar en iPad")
        d.approvedHere = true
        XCTAssertEqual(SyncText.statusTitle(d, paused: false), "Aprobado · se aplica al próximo encuentro con iPad")
        XCTAssertEqual(SyncText.statusDetail(d, now: now), "Se aplica cuando ambas apps estén abiertas en la misma red.")
        // An open «Revisar versiones» is not «Al día».
        d.status = .upToDate
        d.synchronized = [SyncDocumentLine(id: .random(), title: "E2E Conflicto", pending: false, inReview: true)]
        XCTAssertEqual(SyncText.statusTitle(d, paused: false), "Revisar versiones con iPad")
    }

    @MainActor
    func testCapacityTextMatchesThePRDStorageCase() {
        let p = FakeSyncService(scenario: .proposalNoSpace).state.proposals[0]
        var local = p.local!
        local.deviceName = "Mi iPad"
        XCTAssertEqual(SyncText.capacity(local), "Mi iPad · A descargar 50 MB · Necesita 70 MB · Libres 60 MB")
        XCTAssertEqual(SyncText.deficit(local), "Faltan 10 MB en Mi iPad. Reducí la selección o liberá espacio.")
        XCTAssertNil(SyncText.deficit(p.remote!))
        // The read-only approval cannot reduce the proposer's selection: it asks the proposer.
        XCTAssertEqual(SyncText.deficit(local, proposer: "Mac"),
                       "Faltan 10 MB en Mi iPad. Liberá espacio o pedí a Mac que reduzca la selección.")
        var remote = local
        remote.deviceName = "Mac"
        XCTAssertEqual(SyncText.deficit(remote, proposer: "Mac"),
                       "Faltan 10 MB en Mac. Pedí a Mac que reduzca la selección o libere espacio.")
        XCTAssertEqual(SyncText.freeSpace(bytes: 32_500_000_000), "32 GB disponibles")
        XCTAssertEqual(SyncText.freeSpace(bytes: 850_000_000), "850 MB disponibles")
    }

    /// The e2e driver reads readiness from the capacity line's text: the iPad line with 60 MB free for 106 MB needed is
    /// short of space (the reader used to answer ready for it).
    func testCapacityLineReadinessIsReadFromItsText() {
        let short = SyncCapacitySummary(deviceName: "iPad", downloadMB: 51, peakMB: 106, freeMB: 60, ready: false)
        let fits = SyncCapacitySummary(deviceName: "Mac", downloadMB: 51, peakMB: 106, freeMB: 106, ready: true)
        let unknown = SyncCapacitySummary(deviceName: "Mac", downloadMB: 51, peakMB: 106, freeMB: nil, ready: true)
        XCTAssertEqual(SyncText.capacity(short), "iPad · A descargar 51 MB · Necesita 106 MB · Libres 60 MB")
        for c in [short, fits, unknown] {
            XCTAssertEqual(SyncAccessibilityID.capacityLineReady(SyncText.capacity(c)), c.ready, SyncText.capacity(c))
        }
    }

    func testPairingWindowCountsDownTwoMinutes() {
        XCTAssertEqual(SyncText.expiry(remaining: 120), "Vence en 2:00")
        XCTAssertEqual(SyncText.expiry(remaining: 58.2), "Vence en 0:59")
        XCTAssertTrue(SyncText.expiry(remaining: 0).hasPrefix("La vinculación venció"))
    }

    func testPermissionDeniedKeepsTheScreensAndCodePairingIsOffForRealControllers() {
        XCTAssertTrue(SyncRoute.listsDevices(.permissionDenied), "the sidebars keep paired devices without the permission")
        XCTAssertTrue(SyncRoute.listsDevices(.on))
        XCTAssertFalse(SyncRoute.listsDevices(.off))
        XCTAssertTrue(SyncRoute.status("x").showsConsentPage(.off))
        XCTAssertFalse(SyncRoute.devices.showsConsentPage(.off))
        for route in [SyncRoute.devices, .pairing, .status("x"), .selection("x")] {
            XCTAssertFalse(route.showsConsentPage(.permissionDenied), "\(route)")
            XCTAssertFalse(route.showsConsentPage(.on))
        }
        XCTAssertTrue(SyncUIConfig.libreta(thisDeviceName: "Mi Mac", canScan: false).codePairing,
                      "a Mac without a camera pairs by comparing a code (enabled 2026-12-17)")
        XCTAssertTrue(SyncUIConfig.lienzo(thisDeviceName: "Mi iPad", canScan: true).codePairing)
        // PRD «Phone hotspot»: say how to switch networks and that queued work is kept.
        XCTAssertTrue(SyncUserError.Code.networkIsolated.defaultMessage.contains("punto de acceso"))
        XCTAssertTrue(SyncUserError.Code.networkIsolated.defaultMessage.hasSuffix("los cambios pendientes se conservan."))
    }

    /// Fix round 2: «Guardar sin sincronizar» moves to the device page and says what it kept; the route change used to
    /// clear that notice in the same update.
    func testANoticeCarriedAcrossARouteChangeShowsAndAPlainOneClears() {
        var n = SyncNotices(shown: "Sincronización completada.")
        n.carried = SyncText.emptyScope
        n.routeChanged()
        XCTAssertEqual(n.shown, "Sin acceso a documentos. Las copias locales se conservan.")
        XCTAssertNil(n.carried)
        n.routeChanged()
        XCTAssertNil(n.shown, "a later route change clears it")
    }

    /// Fix round 2: same figures as Android. Document sizes round up (1.5 MB is «2 MB» on both) and free space above
    /// 9999 MB reads in GB with one decimal; UI tests still read whether the line fits.
    func testSizesRoundUpAndLargeFreeSpaceReadsInGigabytes() {
        XCTAssertEqual(SyncText.documentMegabytes(1_500_000), "2 MB")
        XCTAssertEqual(SyncText.documentMegabytes(1), "1 MB")
        XCTAssertEqual(SyncText.documentMegabytes(0), "0 MB")
        XCTAssertEqual(SyncText.freeFigure(9_999), "9999 MB")
        XCTAssertEqual(SyncText.freeFigure(20_587), "20,5 GB")
        let roomy = SyncCapacitySummary(deviceName: "iPad", downloadMB: 1, peakMB: 2, freeMB: 25_207, ready: true)
        XCTAssertEqual(SyncText.capacity(roomy), "iPad · A descargar 1 MB · Necesita 2 MB · Libres 25,2 GB")
        XCTAssertTrue(SyncAccessibilityID.capacityLineReady(SyncText.capacity(roomy)))
        XCTAssertFalse(SyncAccessibilityID.capacityLineReady("iPad · A descargar 1 MB · Necesita 30000 MB · Libres 25,2 GB"))
    }

    func testFolderCoversItsSubtreeAndNarrowingAChildUnchecksTheFolder() {
        let items = FakeSyncService.items(app: "libreta", selected: false)
        let folder = FakeSyncService.uuid(10), a = FakeSyncService.uuid(11), b = FakeSyncService.uuid(12)
        let top = FakeSyncService.uuid(13)
        XCTAssertEqual(SyncSelectionLogic.ordered(items).map(\.depth), [0, 1, 1, 0])
        XCTAssertEqual(SyncSelectionLogic.toggles(for: folder, in: items), [folder, a, b])
        let all = FakeSyncService.items(app: "libreta", selected: true)
        XCTAssertEqual(SyncSelectionLogic.toggles(for: b, in: all), [b, folder])
        XCTAssertEqual(SyncSelectionLogic.togglesForAll(items), [folder, a, b, top])
        XCTAssertEqual(SyncSelectionLogic.togglesForAll(all), [folder, a, b, top])
        XCTAssertEqual(SyncSelectionLogic.roots(all).map(\.id), [folder, top])
        XCTAssertEqual(SyncText.scope(all, folderDetail: "Carpeta y subcarpetas"),
                       "Primer cuatrimestre (carpeta y subcarpetas), Diario",
                       "ticking every current item is not a library grant")
        let library = SyncSelectionItem(id: .random(), kind: .library, title: "Biblioteca", parent: nil, bytes: 0, selected: true)
        let underLibrary = [library] + all.map { var i = $0; if i.parent == nil { i.parent = library.id }; return i }
        XCTAssertEqual(SyncText.scope(underLibrary, folderDetail: "Carpeta y subcarpetas"),
                       "Toda la biblioteca, incluido el contenido futuro")
        XCTAssertEqual(SyncText.capacity(SyncCapacitySummary(deviceName: "iPad", downloadMB: 0, peakMB: 0, freeMB: nil, ready: true)),
                       "iPad · A descargar 0 MB · Necesita 0 MB · Libres: se comprueba al conectar")
        XCTAssertTrue(SyncSelectionLogic.expands(all, from: [folder, a, b]))
        var narrowed = all
        narrowed[3].selected = false
        XCTAssertFalse(SyncSelectionLogic.expands(narrowed, from: Set(all.map(\.id))))
        // The baseline is the active grant's roots: a granted folder covers its documents.
        XCTAssertFalse(SyncSelectionLogic.expands(narrowed, from: [folder, top]))
        XCTAssertTrue(SyncSelectionLogic.expands(all, from: [folder]), "Diario is beyond the grant")
    }

    /// Review round 2: the baseline is the active grant, not the draft. A peer's proposal always asks for the scope
    /// sheet, whose copy asks for no second approval on the device that proposed it.
    func testAPeerProposalAndADraftBeyondTheGrantAreReviewed() {
        let all = FakeSyncService.items(app: "libreta", selected: true)
        let folder = FakeSyncService.uuid(10), top = FakeSyncService.uuid(13)
        var p = SyncProposalState(peer: FakeSyncService.ipad, peerName: "iPad", outgoing: [], incoming: all, local: nil,
                                  remote: nil, approvedLocally: false, approvedRemotely: true)
        XCTAssertTrue(SyncSelectionLogic.needsReview(p, granted: [folder, top]), "a peer's proposal is always reviewed")
        XCTAssertFalse(SyncText.confirmMessage(p, folderDetail: "Carpeta y subcarpetas").contains("aprobá también"))
        p.approvedRemotely = false
        XCTAssertFalse(SyncSelectionLogic.needsReview(p, granted: [folder, top]), "re-opening an unchanged draft")
        XCTAssertTrue(SyncSelectionLogic.needsReview(p, granted: [folder]), "ticks beyond the grant, kept in a draft")
        XCTAssertTrue(SyncText.confirmMessage(p, folderDetail: "Carpeta y subcarpetas").contains("Después, aprobá también en iPad."))
    }

    /// Carlos 2026-12-17: one proposer after pairing. The scanner waits with a named reason and can still choose
    /// itself; the peer's proposal is shown read-only with «Aprobar» / «Rechazar».
    @MainActor
    func testTheWaitingSideNamesWhoChoosesAndCanChooseItself() async {
        XCTAssertEqual(SyncText.awaitingTitle("iPad"), "Esperando a que iPad elija qué sincronizar")
        XCTAssertEqual(SyncText.approvalTitle("iPad"), "iPad propone sincronizar")
        let fake = FakeSyncService(scenario: .awaitingProposal)
        XCTAssertEqual(fake.state.awaitingProposal, [FakeSyncService.ipad])
        XCTAssertEqual(fake.state.proposals, [])
        await fake.perform(.editSelection(peer: FakeSyncService.ipad))
        XCTAssertEqual(fake.state.awaitingProposal, [], "«Elegir desde este dispositivo» ends the wait")
        XCTAssertEqual(fake.state.proposals.count, 1)
        let offer = FakeSyncService(scenario: .proposalFromPeer).state.proposals[0]
        XCTAssertTrue(offer.approvedRemotely && !offer.approvedLocally)
    }

    /// PRD «Existing libraries»: look-alikes are named before approving and stay separate until linked.
    @MainActor
    func testPossibleDuplicatesAreNamedAndLinkedOnlyWhenChosen() async {
        let c = SyncDuplicateCandidate(local: .random(), remote: .random(), kind: .document, localTitle: "Física I",
                                       remoteTitle: "física i")
        XCTAssertEqual(SyncText.duplicate(c, peerName: "iPad"), "Física I: en este dispositivo y en iPad")
        XCTAssertEqual(SyncText.duplicateOutcome(linked: false), "Quedarán dos documentos independientes.")
        let fake = FakeSyncService(scenario: .proposalReady)
        let peer = fake.state.proposals[0].peer
        await fake.perform(.setDuplicateLink(peer: peer, remote: c.remote, link: true))
        XCTAssertEqual(fake.state.proposals[0].linked, [c.remote])
        await fake.perform(.setDuplicateLink(peer: peer, remote: c.remote, link: false))
        XCTAssertEqual(fake.state.proposals[0].linked, [])
    }

    /// The overview names the scope as the prototype does and says when a round completed.
    func testStatusNamesTheScopeAndTheCompletion() {
        let all = FakeSyncService.items(app: "libreta", selected: true)
        let library = SyncSelectionItem(id: .random(), kind: .library, title: "Biblioteca", parent: nil, bytes: 0, selected: true)
        XCTAssertEqual(SyncText.scopeName([]), "Sin acceso a documentos")
        XCTAssertEqual(SyncText.scopeName([library]), "Toda la biblioteca")
        XCTAssertEqual(SyncText.scopeName([all[0]]), "Primer cuatrimestre")
        XCTAssertEqual(SyncText.scopeName([all[0], all[3]]), "Selección individual")
        XCTAssertEqual(SyncText.completion(from: .syncing(bytes: 1, of: 2), to: .upToDate), "Sincronización completada.")
        XCTAssertNil(SyncText.completion(from: .pending(documents: 1), to: .upToDate))
        let d = SyncDeviceSummary(pin: FakeSyncService.ipad, name: "iPad", platform: .ipad, status: .pending(documents: 1),
                                  lastContact: nil, documents: 1)
        XCTAssertEqual(SyncText.statusDetail(d, now: now, noun: ("libreta", "libretas")), "1 libreta espera el próximo encuentro.")
    }

    @MainActor
    func testTheFolderToggleThenTheChildToggleReachesTheFakeAsInThePrototype() async {
        let fake = FakeSyncService(scenario: .proposalEmpty)
        let ipad = FakeSyncService.ipad
        for id in SyncSelectionLogic.toggles(for: FakeSyncService.uuid(10), in: fake.state.proposals[0].incoming) {
            await fake.perform(.toggleSelection(peer: ipad, item: id, incoming: true))
        }
        XCTAssertEqual(fake.state.proposals[0].local?.downloadMB, 45)
        for id in SyncSelectionLogic.toggles(for: FakeSyncService.uuid(12), in: fake.state.proposals[0].incoming) {
            await fake.perform(.toggleSelection(peer: ipad, item: id, incoming: true))
        }
        XCTAssertEqual(fake.state.proposals[0].incoming.filter(\.selected).map(\.id), [FakeSyncService.uuid(11)])
        XCTAssertEqual(fake.state.proposals[0].local?.downloadMB, 30)
    }

    func testFooterNamesTheConsentState() {
        XCTAssertTrue(SyncFooter.text(consent: .off, devices: 0, exportExtension: ".libreta").contains("Sincronización desactivada"))
        XCTAssertTrue(SyncFooter.text(consent: .on, devices: 1, exportExtension: ".libreta").contains("red local"))
        XCTAssertTrue(SyncFooter.text(consent: nil, devices: 0, exportExtension: ".lienzo").contains(".lienzo"))
    }

    /// Every scenario on every route renders without crashing; PNGs go to $MOCHILA_SYNC_SNAPSHOT_DIR when set.
    @MainActor
    func testEveryScenarioRenders() throws {
        let dir = ProcessInfo.processInfo.environment["MOCHILA_SYNC_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let pin = FakeSyncService.ipad.string
        for app in ["libreta", "lienzo"] {
            var config = app == "libreta" ? SyncUIConfig.libreta(thisDeviceName: "Mi Mac", canScan: false)
                : SyncUIConfig.lienzo(thisDeviceName: "Mi Mac", canScan: false)
            config.now = { FakeSyncService.now }
            for scenario in SyncFakeScenario.allCases {
                let fake = FakeSyncService(scenario: scenario, app: app)
                let routes: [SyncRoute] = (fake.state.devices.isEmpty ? [.devices, .pairing]
                    : [.devices, .pairing, .selection(pin), .status(pin)])
                    + fake.state.reviews.map { .review($0.id.string) }
                for route in routes {
                    var screen = SyncScreen(service: fake, config: config, route: .constant(route))
                    screen.scrolls = false
                    let view = screen
                        .frame(width: 720, height: 760)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 1
                    let image = try XCTUnwrap(renderer.cgImage, "\(app) \(scenario) \(route)")
                    XCTAssertEqual(image.width, 720)
                    if let dir {
                        let name = "\(app)-\(scenario.rawValue)-\(Self.name(route)).png"
                        let rep = NSBitmapImageRep(cgImage: image)
                        try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
                    }
                }
            }
        }
    }

    private static func name(_ route: SyncRoute) -> String {
        switch route {
        case .devices: "devices"
        case .pairing: "pairing"
        case .selection: "selection"
        case .status: "status"
        case .review: "review"
        }
    }

    // MARK: Review, Papelera, compatibility and connectivity (M29/M30)

    func testReviewTextFollowsThePrototype() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(SyncStateText.editedAt(now.addingTimeInterval(-1680), now: now, calendar: utc), "Hoy, 11:32")
        XCTAssertEqual(SyncStateText.editedAt(now.addingTimeInterval(-86_400), now: now, calendar: utc), "Ayer, 12:00")
        XCTAssertEqual(SyncStateText.editedAt(now.addingTimeInterval(-3 * 86_400), now: now, calendar: utc), "12 dic, 12:00")
        XCTAssertEqual(SyncStateText.editedAt(nil, now: now), "Hora desconocida")
        XCTAssertEqual(SyncStateText.outcome(.keepBoth), "Se guardarán dos documentos independientes.")
        XCTAssertEqual(SyncStateText.outcome(.keepRemote), "La otra versión quedará archivada.")
        XCTAssertEqual(SyncStateText.resolved(.keepBoth, thisDevice: "Mi Mac", peerName: "iPad"), "Se conservaron las dos versiones.")
        XCTAssertEqual(SyncStateText.resolved(.keepLocal, thisDevice: "Mi Mac", peerName: "iPad"),
                       "Se aplicó la versión de Mi Mac. La otra quedó archivada.")
        XCTAssertEqual(SyncStateText.deferred, "Revisión pendiente. Los demás documentos siguen al día.")
    }

    /// Fix round 3: the approval names the platform only when the name does not say it; a QR for a Mac has a way out;
    /// leaving the pairing screen ends only a pairing in progress.
    func testPairingWordsNameThePlatformOnceAndExplainTheMacCase() {
        XCTAssertEqual(SyncText.pairingRequest("iPad", platform: .ipad),
                       "iPad quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante.")
        XCTAssertEqual(SyncText.pairingRequest("Pixel 8", platform: .android),
                       "Pixel 8 (Android) quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante.")
        XCTAssertEqual(SyncText.qrForMac,
                       "Si el otro dispositivo es una Mac, mostrá el código en la Mac o usá «Comparar código de verificación».")
        XCTAssertTrue(SyncText.pairingInProgress(.approvingPeer(peerName: "iPad", platform: .ipad)))
        XCTAssertTrue(SyncText.pairingInProgress(.showingQR(qrText: "x", expiresAt: now)))
        XCTAssertFalse(SyncText.pairingInProgress(.idle))
        XCTAssertFalse(SyncText.pairingInProgress(.failed(SyncUserError(code: .pairingExpired))))
    }

    /// Fix round 3: saving nothing for a new pair says the other device can choose instead (Kotlin twin).
    func testAnEmptyFirstSelectionPointsToTheOtherDevice() {
        XCTAssertEqual(SyncText.emptyScopeNewPair("iPad"),
                       "No se sincroniza nada con iPad. Si preferís elegir desde iPad, tocá «Elegir desde este dispositivo» allí.")
    }

    /// Fix round 3: a device page does not repeat as a card the error its status already shows.
    func testADevicePageShowsItsStatusErrorOnce() {
        let pin = FakeSyncService.ipad
        let e = SyncUserError(code: .noSpace, peer: pin), other = SyncUserError(code: .transferFailed)
        var state = SyncServiceState()
        state.devices = [SyncDeviceSummary(pin: pin, name: "iPad", platform: .ipad, status: .error(e), lastContact: nil,
                                           documents: 1)]
        state.errors = [e, other]
        XCTAssertEqual(SyncScreen.pageErrors(state, route: .status(pin.string)).map(\.id), [other.id])
        XCTAssertEqual(SyncScreen.pageErrors(state, route: .devices).map(\.id), [e.id, other.id])
    }

    /// Fix round 3: «Aplicar decisión» confirms only a decision that took effect; a failed one leaves the review and
    /// shows no success notice (the controller's error says what happened).
    @MainActor
    func testApplyingADecisionConfirmsOnlyWhenItTookEffect() async {
        let ready = FakeSyncService(scenario: .reviewReady)
        let review = ready.state.reviews[0]
        let ok = await ReviewView.resolve(ready, review: review, choice: .keepBoth, thisDevice: "Mi Mac")
        XCTAssertEqual(ok, "Se conservaron las dos versiones.")
        let stuck = StuckService(state: FakeSyncService(scenario: .reviewReady).state)
        let failed = await ReviewView.resolve(stuck, review: review, choice: .keepLocal, thisDevice: "Mi Mac")
        XCTAssertNil(failed)
        XCTAssertEqual(stuck.performed, 1)
    }

    @MainActor
    func testKeepBothAndLaterReachTheFake() async {
        let ready = FakeSyncService(scenario: .reviewReady)
        XCTAssertEqual(SyncStateText.reviewIntro(ready.state.reviews[0]),
                       "Física I · Ambas versiones están guardadas en este dispositivo. Podés decidir sin conexión.")
        await ready.perform(.resolveReview(id: FakeSyncService.uuid(30), .keepBoth))
        XCTAssertTrue(ready.state.reviews.isEmpty)
        XCTAssertEqual(ready.actions, [.resolveReview(id: FakeSyncService.uuid(30), .keepBoth)])
        // «Esperando la otra versión»: nothing is resolved until both versions are durable.
        let waiting = FakeSyncService(scenario: .reviewWaiting)
        await waiting.perform(.resolveReview(id: FakeSyncService.uuid(30), .keepBoth))
        XCTAssertEqual(waiting.state.reviews.count, 1)
    }

    @MainActor
    func testPapeleraCountsDaysFromLocalReceipt() async {
        let fake = FakeSyncService(scenario: .trash)
        let t = fake.state.trash[0]
        XCTAssertEqual(SyncStateText.trashRetention, "Las eliminaciones se conservan durante 30 días en cada dispositivo.")
        XCTAssertEqual(SyncStateText.trashDetail(t, now: now), "Eliminado en iPad · Quedan 29 días")
        XCTAssertEqual(SyncStateText.remaining(now.addingTimeInterval(3600), now: now), "Queda 1 día")
        XCTAssertEqual(SyncStateText.remaining(now.addingTimeInterval(-1), now: now), "Se elimina hoy")
        XCTAssertEqual(SyncStateText.remaining(now.addingTimeInterval(25.5 * 86_400), now: now), "Quedan 26 días")
        XCTAssertEqual(SyncStateText.restored(t.title), "Álgebra se restauró en la biblioteca.")
        await fake.perform(.restore(doc: t.doc))
        XCTAssertTrue(fake.state.trash.isEmpty)
    }

    @MainActor
    func testUpdateNeededNamesTheBlockedDocumentOnly() {
        let state = FakeSyncService(scenario: .unsupportedType, app: "lienzo").state
        guard case .error(let e) = state.devices[0].status else { return XCTFail("error status") }
        XCTAssertEqual(SyncText.statusTitle(state.devices[0], paused: false), "Actualización necesaria")
        XCTAssertEqual(SyncStateText.pending(e), "Pendiente · imagen v2")
        XCTAssertEqual(e.message, "Actualizá la app para sincronizar este documento. Ambas versiones siguen intactas.")
        XCTAssertEqual(SyncStateText.updateIntro(peerName: "iPad", appName: "Lienzo"),
                       "iPad todavía no reconoce un tipo de elemento de Lienzo.")
        XCTAssertEqual(SyncStateText.pending(SyncUserError(code: .unsupportedType)), "Pendiente")
        XCTAssertEqual(SyncStateText.stillNeedsUpdate(peerName: "iPad"), "iPad aún requiere una actualización.")
    }

    @MainActor
    func testPermissionDenialAndNetworkIsolationAreExplainedSeparately() {
        let ipad = FakeSyncService.ipad
        let isolated = FakeSyncService(scenario: .unreachable).state
        XCTAssertEqual(SyncStateText.offlineReason(isolated, peer: ipad), .networkIsolated)
        var denied = isolated
        denied.consent = .permissionDenied
        XCTAssertEqual(SyncStateText.offlineReason(denied, peer: ipad), .permissionDenied)
        var notFound = isolated
        notFound.errors = []
        XCTAssertEqual(SyncStateText.offlineReason(notFound, peer: ipad), .notFound)
        let texts = [SyncStateText.Offline.permissionDenied, .networkIsolated, .notFound]
            .map { SyncStateText.offlineExplanation($0, appName: "Libreta") }
        XCTAssertEqual(Set(texts).count, 3)
        XCTAssertTrue(texts[0].contains("Ajustes"))
        XCTAssertTrue(texts[1].contains("punto de acceso"))
        XCTAssertFalse(texts[1].contains("Ajustes"))
        XCTAssertEqual(SyncStateText.stillUnreachable(peerName: "iPad"),
                       "No se encontró iPad. Revisá si la red permite conexiones entre dispositivos. Los cambios pendientes se conservan.")
        // PRD «Phone hotspot»: a paired device that cannot be reached is always .notFound; queued work is kept.
        XCTAssertTrue(texts[2].hasSuffix("Los cambios pendientes se conservan."))
    }

    @MainActor
    func testScopeExitAndSubtreeTextNeverNameADestination() {
        let item = FakeSyncService(scenario: .scopeExit).state.detached[0]
        XCTAssertEqual(SyncStateText.scopeExit(item),
                       "Álgebra salió de la selección en iPad. La copia de este dispositivo se conserva y ya no se sincroniza con iPad.")
        let folder = SyncStateText.subtreeDeletion(app: "libreta", title: "Universidad", documents: 3)
        XCTAssertEqual(folder.title, "¿Mover la carpeta «Universidad» a la Papelera?")
        XCTAssertTrue(folder.message.contains("3 libretas y sus subcarpetas"))
        XCTAssertTrue(folder.message.contains("30 días"))
        let board = SyncStateText.subtreeDeletion(app: "lienzo", title: "Tesis", documents: 1)
        XCTAssertEqual(board.title, "¿Mover el tablero «Tesis» a la Papelera?")
        XCTAssertTrue(board.message.contains("sus tarjetas y 1 subtablero"))
        // Agreement with the container, and no subfolders invented for an empty folder.
        XCTAssertTrue(folder.message.contains("que la incluye en su selección. Cada uno la conserva"))
        XCTAssertTrue(board.message.contains("que lo incluye en su selección. Cada uno lo conserva"))
        let empty = SyncStateText.subtreeDeletion(app: "libreta", title: "Vacía", documents: 0).message
        XCTAssertTrue(empty.contains("también se mueve lo que contiene"))
        XCTAssertFalse(empty.contains("subcarpetas"))
        XCTAssertEqual(SyncStateText.subtreeSyncNote(app: "libreta"),
                       "Esta carpeta se sincroniza: la eliminación llega a cada dispositivo que la incluye en su selección. Cada uno la conserva 30 días en la Papelera y se puede restaurar.")
        XCTAssertTrue(SyncStateText.subtreeSyncNote(app: "lienzo").contains("que los incluye en su selección. Cada uno los conserva"))
    }

    /// The Papelera section renders with and without items.
    @MainActor
    func testTrashSectionRenders() throws {
        var config = SyncUIConfig.lienzo(thisDeviceName: "Mi Mac", canScan: false)
        config.now = { FakeSyncService.now }
        for scenario in [SyncFakeScenario.trash, .upToDate] {
            let view = SyncTrashSection(service: FakeSyncService(scenario: scenario, app: "lienzo"), config: config,
                                        showsEmpty: true).frame(width: 600, height: 300)
            XCTAssertNotNil(ImageRenderer(content: view).cgImage)
        }
    }
}

/// A service whose actions change nothing (a resolve that failed).
@Observable
final class StuckService: SyncService {
    var state: SyncServiceState
    var performed = 0
    init(state: SyncServiceState) { self.state = state }
    func perform(_ action: SyncServiceAction) async { performed += 1 }
}
