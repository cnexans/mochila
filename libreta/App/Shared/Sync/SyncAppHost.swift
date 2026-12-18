import Foundation
import LibretaCore
#if os(macOS)
import SystemConfiguration
#endif
import LibretaSync
import MochilaSyncCore
import MochilaSyncNet
import MochilaSyncUI

/// The sync facade the library screens use (docs/2026/12-15-sincronizacion-local, PRD «First use»; docs/SPEC.md
/// «Network policy for personal sync»).
///
/// - `MOCHILA_SYNC_FAKE=<scenario>` (UI tests, `SyncFakeScenario` raw values) starts `FakeSyncService` in that
///   scenario: it opens no sockets. `MOCHILA_SYNC_FAKE_FOLDER=<folder id>` maps that local folder to the fake's
///   item 10 (synchronized in `upToDate`).
/// - Otherwise the real `SyncController` runs over the library: off until the user allows «sincronización en la red
///   local»; then Bonjour `_mochila._tcp`, the TLS listener and rounds only while the app is active and not paused.
///   The identity is a P-256 key in the Keychain (in memory under `LIBRETA_UI_TESTING=1`, so UI tests never touch
///   the login keychain).
/// - Debug builds under `MOCHILA_SYNC_E2E=1` accept the test-environment substitutes of `SyncE2EHooks`.
///
/// Network APIs live only in this directory (LibretaTests/NoNetworkTests).
@MainActor
final class SyncAppHost {
    let service: any SyncService
    let config: SyncUIConfig
    /// The real controller (nil with the fake).
    let controller: SyncController?
    /// Unsaved editor state the adapter must not write under (RFC «defer if unsaved edits exist»).
    let probe: SyncEditorProbe
    /// Local folder or notebook id → wire document ID (the adapter's mapping).
    private let wireID: (String) -> WireUUID?

    init(service: any SyncService, config: SyncUIConfig, controller: SyncController? = nil,
         probe: SyncEditorProbe = SyncEditorProbe(), wireID: @escaping (String) -> WireUUID? = { WireUUID($0) }) {
        self.service = service
        self.config = config
        self.controller = controller
        self.probe = probe
        self.wireID = wireID
    }

    /// Whether the folder is inside some pair's approved selection: moving it to the Papelera first explains that
    /// the deletion reaches its subtree on every device that syncs it (PRD «Deletion and recovery»).
    func isSynced(folderId: String) -> Bool {
        guard service.state.consent == .on, let id = wireID(folderId) else { return false }
        return service.state.synced.contains(id)
    }

    /// The trashed notebooks and folders of `listing` whose deletion the sync section of the Papelera lists (a restorable
    /// marker): the Papelera shows each of them once, there, and «Vaciar Papelera» keeps them until the sync retention
    /// ends (review fix 3).
    func syncTrashed(in listing: TrashListing) -> Set<String> {
        guard service.state.consent == .on, !service.state.trash.isEmpty else { return [] }
        let docs = Set(service.state.trash.map(\.doc))
        return Set((listing.notebooks.map(\.id) + listing.folders.map(\.id)).filter { wireID($0).map(docs.contains) ?? false })
    }

    static func make(environment: [String: String] = ProcessInfo.processInfo.environment,
                     store: LibretaStore?) -> SyncAppHost? {
        #if os(macOS)
        var config = SyncUIConfig.libreta(thisDeviceName: "Mi Mac", canScan: false)
        let platform = SyncPlatform.mac
        // The computer name from the local configuration store (no lookup on the network).
        let deviceName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        #else
        var config = SyncUIConfig.libreta(thisDeviceName: "Mi iPad", canScan: true)
        let platform = SyncPlatform.ipad
        let deviceName = "iPad"
        #endif
        // Test substitute (UI tests and previews): Debug builds only, like SyncE2EHooks.
        #if DEBUG
        if let raw = environment["MOCHILA_SYNC_FAKE"], let scenario = SyncFakeScenario(rawValue: raw) {
            config.now = SyncUIConfig.clock(startingAt: FakeSyncService.now)
            let folder = environment["MOCHILA_SYNC_FAKE_FOLDER"]
            return SyncAppHost(service: FakeSyncService(scenario: scenario, app: "libreta"), config: config,
                               wireID: { $0 == folder ? FakeSyncService.uuid(10) : WireUUID($0) })
        }
        #endif
        guard let store else { return nil }
        let probe = SyncEditorProbe()
        let controller = SyncController(dependencies: dependencies(environment: environment, store: store, probe: probe,
                                                                   deviceName: deviceName, platform: platform))
        let ids = SyncStoreIDMap(store: SQLSyncStore(sql: LibretaSyncSQL(store: store)))
        return SyncAppHost(service: controller, config: config, controller: controller, probe: probe, wireID: { local in
            (try? ids.logicalID(kind: LibretaSyncKind.folder, local: local))
                ?? (try? ids.logicalID(kind: LibretaSyncKind.notebook, local: local)) ?? nil
        })
    }

    /// Everything the controller needs over this library. Tests replace `discovery` and `makeConnector`.
    static func dependencies(environment: [String: String], store: LibretaStore, probe: SyncEditorProbe,
                             deviceName: String, platform: SyncPlatform) -> SyncControllerDependencies {
        let sql = LibretaSyncSQL(store: store)
        let root = store.location.root
        // UI tests keep the identity in memory instead of the Keychain: Debug builds only.
        #if DEBUG
        let uiTesting = environment["LIBRETA_UI_TESTING"] == "1"
        #else
        let uiTesting = false
        #endif
        var deps = SyncControllerDependencies(
            app: "libreta", deviceName: deviceName, platform: platform,
            openStore: { SQLSyncStore(sql: sql) },
            makeAdapter: { syncStore in try SyncAppHost.makeAdapter(store: store, sync: syncStore, probe: probe) },
            identity: SyncKeyStorageIdentityProvider(storage: uiTesting ? SyncMemoryKeyStorage() : SyncKeychainKeyStorage()),
            discovery: SyncBonjourDiscovery(),
            makeConnector: { SyncNWConnector(identity: $0) },
            freeSpace: SyncVolumeFreeSpace(url: root),
            stagingDirectory: root.appendingPathComponent("sync-staging", isDirectory: true))
        #if DEBUG
        SyncE2EHooks.apply(environment, to: &deps)
        #endif
        return deps
    }

    /// The Libreta `SyncAdapter` over the library (LibretaSync: export, apply with the dirty-editor probe, reviews and
    /// trash, mapping in the engine store). Runs once consent is given: creates the adapter tables and turns change
    /// capture on.
    static func makeAdapter(store: LibretaStore, sync: SyncStore, probe: LibretaDirtyEditorProbe) throws -> SyncAdapter {
        let adapter = LibretaSyncAdapter(store: store, sql: LibretaSyncSQL(store: store), ids: SyncStoreIDMap(store: sync),
                                         probe: probe)
        try adapter.enable()
        return adapter
    }

    /// macOS `applicationDidBecomeActive` / `applicationWillResignActive`, iPad `scenePhase`.
    func setActive(_ active: Bool) { controller?.setActive(active) }
}

/// Thread-safe answer to «does an editor hold unsaved state for this notebook?», updated on the main actor by the
/// editor (`textSession` or an active gesture) and read by the adapter from the session's thread without blocking on
/// the main thread.
final class SyncEditorProbe: LibretaDirtyEditorProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var dirty: String?

    func set(notebookId: String?, dirty isDirty: Bool) {
        lock.withLock { dirty = isDirty ? notebookId : nil }
    }

    func hasUnsavedEdits(notebookId: String) -> Bool {
        lock.withLock { dirty == notebookId }
    }
}
