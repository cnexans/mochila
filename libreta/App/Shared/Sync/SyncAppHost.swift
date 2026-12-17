import Foundation
import MochilaSyncCore
import MochilaSyncUI

/// The sync facade the library screens use (docs/2026/12-15-sincronizacion-local, PRD «First use»).
///
/// Wave 1 ships the screens against `FakeSyncService`; the app's SyncController (Keychain identity, Bonjour,
/// lifecycle) replaces it behind the same `SyncService` in wave 2. Until then:
/// - `MOCHILA_SYNC_FAKE=<scenario>` (UI tests, `SyncFakeScenario` raw values) starts the fake in that scenario;
/// - Debug builds otherwise start the fake with sync off (nothing is discovered, advertised or sent: the fake opens
///   no sockets);
/// - Release builds have no service yet, so «Mis dispositivos» is hidden.
@MainActor
final class SyncAppHost {
    let service: any SyncService
    let config: SyncUIConfig

    init(service: any SyncService, config: SyncUIConfig) {
        self.service = service
        self.config = config
    }

    static func make(environment: [String: String] = ProcessInfo.processInfo.environment) -> SyncAppHost? {
        #if os(macOS)
        var config = SyncUIConfig.libreta(thisDeviceName: "Mi Mac", canScan: false)
        #else
        var config = SyncUIConfig.libreta(thisDeviceName: "Mi iPad", canScan: true)
        #endif
        if let raw = environment["MOCHILA_SYNC_FAKE"], let scenario = SyncFakeScenario(rawValue: raw) {
            config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
            return SyncAppHost(service: FakeSyncService(scenario: scenario, app: "libreta"), config: config)
        }
        #if DEBUG
        config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
        return SyncAppHost(service: FakeSyncService(scenario: .off, app: "libreta"), config: config)
        #else
        return nil
        #endif
    }
}
