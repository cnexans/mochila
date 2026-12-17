import Foundation
import MochilaSyncCore
import MochilaSyncUI

/// Where the main area is when it does not show a board: the sync screens or the synchronized «Papelera».
enum SyncDestination: Hashable {
    case sync(SyncRoute)
    /// The synchronized deletions (M28 recoverable trash, through `SyncService.state.trash`).
    case trash

    /// The sidebar selection tag (board ids never contain «:»).
    var tag: String {
        switch self {
        case .trash: return "sync:trash"
        case .sync(.devices): return "sync:devices"
        case .sync(.pairing): return "sync:pairing"
        case .sync(.status(let pin)): return "sync:status:\(pin)"
        case .sync(.selection(let pin)): return "sync:selection:\(pin)"
        case .sync(.review(let id)): return "sync:review:\(id)"
        }
    }

    init?(tag: String) {
        let parts = tag.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.first == "sync", parts.count >= 2 else { return nil }
        switch (parts[1], parts.count == 3 ? parts[2] : nil) {
        case ("trash", nil): self = .trash
        case ("devices", nil): self = .sync(.devices)
        case ("pairing", nil): self = .sync(.pairing)
        case ("status", let pin?): self = .sync(.status(pin))
        case ("selection", let pin?): self = .sync(.selection(pin))
        case ("review", let id?): self = .sync(.review(id))
        default: return nil
        }
    }
}

/// The sync facade of the Lienzo apps (docs/2026/12-15-sincronizacion-local, PRD «First use»).
///
/// Wave 1 ships the screens against `FakeSyncService`; the app's SyncController (Keychain identity, Bonjour,
/// lifecycle) replaces it behind the same `SyncService` in wave 2. Until then:
/// - `MOCHILA_SYNC_FAKE=<scenario>` (UI tests, `SyncFakeScenario` raw values) starts the fake in that scenario, and
///   `MOCHILA_SYNC_FAKE_BOARD=<board id>` maps that local board to the fake's item 12 (the scenario
///   `outOfSelection` keeps it outside the selection);
/// - Debug builds otherwise start the fake with sync off (the fake opens no sockets);
/// - Release builds have no service yet, so «Mis dispositivos» is hidden.
/// `LIENZO_NO_NETWORK=1` forces the real controller off unless `MOCHILA_SYNC_E2E=1` (the simulator harness needs
/// the network while link previews stay offline): see `networkAllowed`.
@MainActor
final class SyncAppHost {
    let service: any SyncService
    let config: SyncUIConfig
    /// False under LIENZO_NO_NETWORK=1 without MOCHILA_SYNC_E2E=1: the SyncController must not browse, advertise
    /// or listen (the fake never does).
    let networkAllowed: Bool
    /// Local board id → wire document ID (the adapter's mapping in wave 2).
    private let wireID: (String) -> WireUUID?
    /// Whether the app is in the foreground (macOS active / iPad scenePhase), for the SyncController.
    private(set) var isActive = false

    init(service: any SyncService, config: SyncUIConfig, networkAllowed: Bool = true,
         wireID: @escaping (String) -> WireUUID? = { WireUUID($0) }) {
        self.service = service
        self.config = config
        self.networkAllowed = networkAllowed
        self.wireID = wireID
    }

    static func make(environment env: [String: String] = ProcessInfo.processInfo.environment) -> SyncAppHost? {
        #if os(macOS)
        var config = SyncUIConfig.lienzo(thisDeviceName: "Mi Mac", canScan: false)
        #else
        var config = SyncUIConfig.lienzo(thisDeviceName: "Mi iPad", canScan: true)
        #endif
        let networkAllowed = env["LIENZO_NO_NETWORK"] != "1" || env["MOCHILA_SYNC_E2E"] == "1"
        if let raw = env["MOCHILA_SYNC_FAKE"], let scenario = SyncFakeScenario(rawValue: raw) {
            config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
            let board = env["MOCHILA_SYNC_FAKE_BOARD"]
            return SyncAppHost(service: FakeSyncService(scenario: scenario, app: "lienzo"), config: config,
                               networkAllowed: networkAllowed,
                               wireID: { $0 == board ? FakeSyncService.uuid(12) : WireUUID($0) })
        }
        #if DEBUG
        config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
        return SyncAppHost(service: FakeSyncService(scenario: .off, app: "lienzo"), config: config,
                           networkAllowed: networkAllowed)
        #else
        return nil
        #endif
    }

    /// The paired device that offers `boardId` when this device keeps it outside its selection.
    func outOfSelectionPeer(boardId: String) -> SHA256Hex? {
        guard let id = wireID(boardId) else { return nil }
        return service.state.outOfSelection[id]
    }

    /// Whether `boardId` is inside some pair's approved selection: deleting it first explains that the deletion
    /// reaches its subtree on every device that syncs it (PRD «Deletion and recovery»).
    func isSynced(boardId: String) -> Bool {
        guard service.state.consent == .on, let id = wireID(boardId) else { return false }
        return service.state.synced.contains(id)
    }

    /// Lifecycle hooks (macOS AppDelegate active / resign, iPad scenePhase). The SyncController stops browsing,
    /// advertising and listening in the background (RFC «Consent and lifecycle»).
    func appDidBecomeActive() { isActive = true }
    func appWillResignActive() { isActive = false }
}
