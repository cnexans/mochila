import Foundation
import MochilaSyncCore
import MochilaSyncUI

/// The sync facade the library screens use (docs/2026/12-15-sincronizacion-local, PRD «First use»).
///
/// Wave 1 ships the screens against `FakeSyncService`; the app's SyncController (Keychain identity, Bonjour,
/// lifecycle) replaces it behind the same `SyncService` in wave 2. Until then:
/// - `MOCHILA_SYNC_FAKE=<scenario>` (UI tests, `SyncFakeScenario` raw values) starts the fake in that scenario, and
///   `MOCHILA_SYNC_FAKE_FOLDER=<folder id>` maps that local folder to the fake's item 10 (synchronized in `upToDate`);
/// - Debug builds otherwise start the fake with sync off (nothing is discovered, advertised or sent: the fake opens
///   no sockets);
/// - Release builds have no service yet, so «Mis dispositivos» is hidden.
@MainActor
final class SyncAppHost {
    let service: any SyncService
    let config: SyncUIConfig
    /// Local folder or notebook id → wire document ID (the adapter's mapping once the SyncController lands).
    private let wireID: (String) -> WireUUID?

    init(service: any SyncService, config: SyncUIConfig, wireID: @escaping (String) -> WireUUID? = { WireUUID($0) }) {
        self.service = service
        self.config = config
        self.wireID = wireID
    }

    /// Whether the folder is inside some pair's approved selection: moving it to the Papelera first explains that
    /// the deletion reaches its subtree on every device that syncs it (PRD «Deletion and recovery»).
    func isSynced(folderId: String) -> Bool {
        guard service.state.consent == .on, let id = wireID(folderId) else { return false }
        return service.state.synced.contains(id)
    }

    static func make(environment: [String: String] = ProcessInfo.processInfo.environment) -> SyncAppHost? {
        #if os(macOS)
        var config = SyncUIConfig.libreta(thisDeviceName: "Mi Mac", canScan: false)
        #else
        var config = SyncUIConfig.libreta(thisDeviceName: "Mi iPad", canScan: true)
        #endif
        if let raw = environment["MOCHILA_SYNC_FAKE"], let scenario = SyncFakeScenario(rawValue: raw) {
            config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
            let folder = environment["MOCHILA_SYNC_FAKE_FOLDER"]
            return SyncAppHost(service: FakeSyncService(scenario: scenario, app: "libreta"), config: config,
                               wireID: { $0 == folder ? FakeSyncService.uuid(10) : WireUUID($0) })
        }
        #if DEBUG
        config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
        return SyncAppHost(service: FakeSyncService(scenario: .off, app: "libreta"), config: config)
        #else
        return nil
        #endif
    }
}
