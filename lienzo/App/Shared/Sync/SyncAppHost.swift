import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import MochilaSyncNet
import MochilaSyncUI
#if os(macOS)
import SystemConfiguration
#endif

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
/// - `MOCHILA_SYNC_FAKE=<scenario>` (UI tests, `SyncFakeScenario` raw values) starts `FakeSyncService` in that
///   scenario, and `MOCHILA_SYNC_FAKE_BOARD=<board id>` maps that local board to the fake's item 12 (the scenario
///   `outOfSelection` keeps it outside the selection). The fake opens no sockets.
/// - Otherwise the real `SyncController` runs over the library: off until the user allows «sincronización en la red
///   local»; then Bonjour `_mochila._tcp`, the TLS listener and rounds only while the app is active and not paused.
///   The identity is a P-256 key in the Keychain (in memory under `LIENZO_UI_TESTING=1`).
/// - `LIENZO_NO_NETWORK=1` forces the controller off unless `MOCHILA_SYNC_E2E=1` (the simulator harness needs the
///   local network while link previews stay offline): see `networkAllowed`.
/// - Debug builds under `MOCHILA_SYNC_E2E=1` accept the test-environment substitutes of `SyncE2EHooks`.
@MainActor
final class SyncAppHost {
    let service: any SyncService
    let config: SyncUIConfig
    /// The real controller (nil with the fake).
    let controller: SyncController?
    /// False under LIENZO_NO_NETWORK=1 without MOCHILA_SYNC_E2E=1: the SyncController never browses, advertises or
    /// listens (the fake never does).
    let networkAllowed: Bool
    /// The board being edited (text field, drag, resize…): the adapter defers applying to it.
    let probe: SyncBoardProbe
    /// Local board id → wire document ID (the adapter's mapping).
    private let wireID: (String) -> WireUUID?
    /// Whether the app is in the foreground (macOS active / iPad scenePhase).
    private(set) var isActive = false

    init(service: any SyncService, config: SyncUIConfig, controller: SyncController? = nil, networkAllowed: Bool = true,
         probe: SyncBoardProbe = SyncBoardProbe(), wireID: @escaping (String) -> WireUUID? = { WireUUID($0) }) {
        self.service = service
        self.config = config
        self.controller = controller
        self.networkAllowed = networkAllowed
        self.probe = probe
        self.wireID = wireID
    }

    static func networkAllowed(_ env: [String: String]) -> Bool {
        env["LIENZO_NO_NETWORK"] != "1" || env["MOCHILA_SYNC_E2E"] == "1"
    }

    static func make(environment env: [String: String] = ProcessInfo.processInfo.environment,
                     store: LienzoStore?) -> SyncAppHost? {
        #if os(macOS)
        var config = SyncUIConfig.lienzo(thisDeviceName: "Mi Mac", canScan: false)
        let platform = SyncPlatform.mac
        // The computer name from the local configuration store (no lookup on the network).
        let deviceName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        #else
        var config = SyncUIConfig.lienzo(thisDeviceName: "Mi iPad", canScan: true)
        let platform = SyncPlatform.ipad
        let deviceName = "iPad"
        #endif
        let networkAllowed = networkAllowed(env)
        // Test substitute (UI tests and previews): Debug builds only, like SyncE2EHooks.
        #if DEBUG
        if let raw = env["MOCHILA_SYNC_FAKE"], let scenario = SyncFakeScenario(rawValue: raw) {
            config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
            config.codePairing = true  // the fake implements code pairing; the real controller gates it
            let board = env["MOCHILA_SYNC_FAKE_BOARD"]
            return SyncAppHost(service: FakeSyncService(scenario: scenario, app: "lienzo"), config: config,
                               networkAllowed: networkAllowed,
                               wireID: { $0 == board ? FakeSyncService.uuid(12) : WireUUID($0) })
        }
        #endif
        guard let store else { return nil }
        let probe = SyncBoardProbe()
        let controller = SyncController(dependencies: dependencies(environment: env, store: store, probe: probe,
                                                                   deviceName: deviceName, platform: platform))
        let ids = LienzoSyncIDs(store: store)
        return SyncAppHost(service: controller, config: config, controller: controller, networkAllowed: networkAllowed,
                           probe: probe, wireID: { try? ids.logical(.board, $0) })
    }

    /// Everything the controller needs over this library. Tests replace `discovery` and `makeConnector`.
    static func dependencies(environment env: [String: String], store: LienzoStore, probe: SyncBoardProbe,
                             deviceName: String, platform: SyncPlatform) -> SyncControllerDependencies {
        let sql = LienzoSyncSQL(store: store)
        let root = store.location.root
        // UI tests keep the identity in memory instead of the Keychain: Debug builds only.
        #if DEBUG
        let uiTesting = env["LIENZO_UI_TESTING"] == "1"
        #else
        let uiTesting = false
        #endif
        var deps = SyncControllerDependencies(
            app: "lienzo", deviceName: deviceName, platform: platform,
            openStore: { SQLSyncStore(sql: sql) },
            makeAdapter: { _ in
                // Runs once consent is given: creates the adapter tables and turns change capture on.
                let adapter = LienzoSyncAdapter(store: store)
                adapter.isEditing = { probe.isEditing(boardId: $0) }
                try adapter.enable()
                return adapter
            },
            identity: SyncKeyStorageIdentityProvider(storage: uiTesting ? SyncMemoryKeyStorage() : SyncKeychainKeyStorage()),
            discovery: SyncBonjourDiscovery(),
            makeConnector: { SyncNWConnector(identity: $0) },
            freeSpace: SyncVolumeFreeSpace(url: root),
            stagingDirectory: root.appendingPathComponent("sync-staging", isDirectory: true),
            networkAllowed: networkAllowed(env))
        #if DEBUG
        SyncE2EHooks.apply(env, to: &deps)
        #endif
        return deps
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

    /// Lifecycle hooks (macOS AppDelegate active / resign, iPad scenePhase). The controller browses, advertises,
    /// listens and exchanges only while active (RFC «Consent and lifecycle»).
    func appDidBecomeActive() {
        isActive = true
        controller?.setActive(true)
    }

    func appWillResignActive() {
        isActive = false
        controller?.setActive(false)
    }
}

/// Thread-safe «is this board being edited?», updated on the main actor from the canvas interaction state and read by
/// the adapter on the session's thread without blocking on the main thread.
final class SyncBoardProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var board: String?

    func set(editingBoard: String?) { lock.withLock { board = editingBoard } }
    func isEditing(boardId: String) -> Bool { lock.withLock { board == boardId } }
}
