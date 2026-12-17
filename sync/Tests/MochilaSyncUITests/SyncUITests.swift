import MochilaSyncCore
@testable import MochilaSyncUI
import SwiftUI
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
    }

    @MainActor
    func testCapacityTextMatchesThePRDStorageCase() {
        let p = FakeSyncService(scenario: .proposalNoSpace).state.proposals[0]
        var local = p.local!
        local.deviceName = "Mi iPad"
        XCTAssertEqual(SyncText.capacity(local), "Mi iPad · Descarga 50 MB · Necesita 70 MB · Libres 60 MB")
        XCTAssertEqual(SyncText.deficit(local), "Faltan 10 MB en Mi iPad. Reducí la selección o liberá espacio.")
        XCTAssertNil(SyncText.deficit(p.remote!))
        XCTAssertEqual(SyncText.freeSpace(bytes: 32_500_000_000), "32 GB disponibles")
        XCTAssertEqual(SyncText.freeSpace(bytes: 850_000_000), "850 MB disponibles")
    }

    func testPairingWindowCountsDownTwoMinutes() {
        XCTAssertEqual(SyncText.expiry(remaining: 120), "Vence en 2:00")
        XCTAssertEqual(SyncText.expiry(remaining: 58.2), "Vence en 0:59")
        XCTAssertTrue(SyncText.expiry(remaining: 0).hasPrefix("La vinculación venció"))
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
        XCTAssertEqual(SyncText.scope(all, all: false, folderDetail: "Carpeta y subcarpetas"),
                       "Primer cuatrimestre (carpeta y subcarpetas), Diario")
        XCTAssertTrue(SyncSelectionLogic.expands(all, from: [folder, a, b]))
        var narrowed = all
        narrowed[3].selected = false
        XCTAssertFalse(SyncSelectionLogic.expands(narrowed, from: Set(all.map(\.id))))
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
                let routes: [SyncRoute] = fake.state.devices.isEmpty ? [.devices, .pairing]
                    : [.devices, .pairing, .selection(pin), .status(pin)]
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
        }
    }
}
