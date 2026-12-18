import LibretaCore
import MochilaSyncCore
import MochilaSyncNet
import MochilaSyncUI
import XCTest

/// «Mis dispositivos» wiring of the app (the screens themselves are tested in sync/Tests/MochilaSyncUITests and by
/// LibretaUITests/SyncUITests; consent and lifecycle in SyncConsentTests).
@MainActor
final class SyncHostTests: XCTestCase {
    func testFakeScenarioFromTheEnvironment() throws {
        let host = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "proposalNoSpace"], store: nil))
        XCTAssertEqual(host.config.app, "libreta")
        XCTAssertEqual(host.config.thisDeviceName, "Mi Mac")
        XCTAssertFalse(host.config.canScan)
        XCTAssertNil(host.controller)
        XCTAssertEqual(host.service.state.proposals.first?.local?.freeMB, 60)
    }

    /// Every build runs the real controller over the library, off until consent (PRD «First use» 1).
    func testDefaultIsTheRealControllerAndOff() throws {
        let library = try TempLibrary()
        let host = try XCTUnwrap(SyncAppHost.make(environment: ["LIBRETA_UI_TESTING": "1"], store: library.store))
        XCTAssertNotNil(host.controller)
        XCTAssertEqual(host.service.state.consent, .off)
        XCTAssertTrue(host.service.state.devices.isEmpty)
        XCTAssertEqual(host.controller?.activity, [])
        XCTAssertNil(SyncAppHost.make(environment: [:], store: nil))
    }

    func testSyncSectionsLoadNoNotebooks() throws {
        XCTAssertEqual(LibrarySection.sync(.devices).title, "Mis dispositivos")
        XCTAssertNotEqual(LibrarySection.sync(.status("a")), LibrarySection.sync(.selection("a")))
    }

    /// The adapter defers applying under unsaved editor state: the editor reports its text session and gestures.
    func testEditorReportsUnsavedStateToTheProbe() throws {
        let library = try TempLibrary()
        let editor = try library.editor()
        let probe = SyncEditorProbe()
        let id = editor.notebook.id
        editor.onUnsavedStateChange = { [weak editor] dirty in probe.set(notebookId: editor?.notebook.id, dirty: dirty) }
        XCTAssertFalse(probe.hasUnsavedEdits(notebookId: id))
        editor.gestureActive = true
        XCTAssertTrue(probe.hasUnsavedEdits(notebookId: id))
        XCTAssertFalse(probe.hasUnsavedEdits(notebookId: "other"))
        editor.gestureActive = false
        XCTAssertFalse(probe.hasUnsavedEdits(notebookId: id))
    }

    #if DEBUG
    func testE2EHooksOnlyUnderTheFlag() throws {
        let library = try TempLibrary()
        let env = ["MOCHILA_SYNC_PORT": "5599", "MOCHILA_SYNC_ENDPOINT": "10.0.2.2:6000", "MOCHILA_SYNC_FREE_MB": "60",
                   "MOCHILA_SYNC_PEER_ENDPOINT": "127.0.0.1:6001", "MOCHILA_SYNC_DEVICE_NAME": "Mac de prueba"]
        let off = SyncAppHost.dependencies(environment: env, store: library.store, probe: SyncEditorProbe(),
                                           deviceName: "Mac", platform: .mac)
        XCTAssertEqual(off.lifecycle.listenPort, 0)
        XCTAssertNotEqual(off.qrEndpoint(1)?.host, "10.0.2.2")
        var on = env
        on["MOCHILA_SYNC_E2E"] = "1"
        let deps = SyncAppHost.dependencies(environment: on, store: library.store, probe: SyncEditorProbe(),
                                            deviceName: "Mac", platform: .mac)
        XCTAssertEqual(deps.lifecycle.listenPort, 5599)
        XCTAssertEqual(deps.qrEndpoint(1), SyncEndpoint(host: "10.0.2.2", port: 6000))
        XCTAssertEqual(deps.peerEndpoint, SyncEndpoint(host: "127.0.0.1", port: 6001))
        XCTAssertEqual(try deps.freeSpace.freeBytes(), 60_000_000)
        XCTAssertEqual(deps.deviceName, "Mac de prueba", "the harness never shows peers the real computer name")
        XCTAssertEqual(off.deviceName, "Mac")
        // The identity is a file of the library, not the login keychain (no SecurityAgent prompt after a rebuild).
        XCTAssertTrue((off.identity as? SyncKeyStorageIdentityProvider)?.storage is SyncKeychainKeyStorage)
        let file = try XCTUnwrap((deps.identity as? SyncKeyStorageIdentityProvider)?.storage as? SyncFileKeyStorage)
        XCTAssertEqual(file.directory.standardizedFileURL.path,
                       deps.stagingDirectory.deletingLastPathComponent().appendingPathComponent("sync-e2e-identity").standardizedFileURL.path)
        let first = try deps.identity.loadOrCreate(app: "libreta")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.directory.appendingPathComponent("libreta.p256").path))
        XCTAssertEqual(try deps.identity.loadOrCreate(app: "libreta").pin, first.pin)
    }
    #endif

    func testReviewRouteIsASyncSection() {
        XCTAssertEqual(LibrarySection.sync(.review("r")).title, "Mis dispositivos")
        XCTAssertNil(SyncRoute.review("r").pin)
    }

    /// A folder inside an approved selection is synced; others are not, and nothing is synced while sync is off.
    func testSyncedFoldersFromTheFakeMapping() throws {
        let folder = "f-universidad"
        let host = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "upToDate",
                                                                "MOCHILA_SYNC_FAKE_FOLDER": folder], store: nil))
        XCTAssertTrue(host.isSynced(folderId: folder))
        XCTAssertFalse(host.isSynced(folderId: "otra"))
        let off = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "off",
                                                               "MOCHILA_SYNC_FAKE_FOLDER": folder], store: nil))
        XCTAssertFalse(off.isSynced(folderId: folder))
    }
}
