import LienzoCore
import MochilaSyncCore
import MochilaSyncUI
import XCTest

/// «Mis dispositivos» wiring of the Lienzo apps: the fake facade, consent and LIENZO_NO_NETWORK, sidebar routing,
/// «Fuera de la selección» (never fetched silently) and the Info.plist keys. The screens are tested in
/// sync/Tests/MochilaSyncUITests and by LienzoUITests/SyncUITests.
@MainActor
final class SyncHostTests: XCTestCase {
    private var appRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }

    func testDefaultIsOffAndNoNetworkKeepsTheControllerOff() throws {
        let host = try XCTUnwrap(SyncAppHost.make(environment: [:]))
        XCTAssertEqual(host.service.state.consent, .off, "sync is silent until consent")
        XCTAssertTrue(host.networkAllowed)
        XCTAssertFalse(try XCTUnwrap(SyncAppHost.make(environment: ["LIENZO_NO_NETWORK": "1"])).networkAllowed)
        XCTAssertTrue(try XCTUnwrap(SyncAppHost.make(environment: ["LIENZO_NO_NETWORK": "1", "MOCHILA_SYNC_E2E": "1"]))
            .networkAllowed)
        let fake = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "proposalNoSpace"]))
        XCTAssertEqual(fake.config.app, "lienzo")
        XCTAssertEqual(fake.config.folderDetail, "Tablero y subtableros")
        XCTAssertEqual(fake.service.state.proposals.first?.local?.peakMB, 70)
    }

    func testDestinationTagsRoundTripAndNeverCollideWithBoardIds() {
        let all: [SyncDestination] = [.trash, .sync(.devices), .sync(.pairing), .sync(.status("ab")), .sync(.selection("ab")),
                                    .sync(.review(FakeSyncService.uuid(30).string))]
        for d in all { XCTAssertEqual(SyncDestination(tag: d.tag), d) }
        XCTAssertNil(SyncDestination(tag: IDGenerator.make()))
    }

    func testSidebarSelectionSwitchesBetweenBoardsAndSyncScreens() throws {
        let h = try AppHarness()
        defer { h.tearDown() }
        let board = try h.makeBoard("Tesis")
        h.start()
        h.app.sidebarSelection = SyncDestination.sync(.devices).tag
        XCTAssertEqual(h.app.syncDestination, .sync(.devices))
        XCTAssertEqual(h.app.sidebarSelection, "sync:devices")
        // Selecting the board that is already current goes back to its canvas.
        h.app.sidebarSelection = board.id
        XCTAssertNil(h.app.syncDestination)
        XCTAssertEqual(h.app.navigation.currentBoardId, board.id)
        h.app.syncDestination = .trash
        h.open(board)
        XCTAssertNil(h.app.syncDestination, "opening a board leaves the sync screens")
    }

    /// Deleting a synchronized board first explains that the deletion reaches its subtree on every device and stays
    /// 30 days in each Papelera; an unsynchronized board keeps the plain summary.
    func testDeletingASyncedBoardExplainsTheSubtree() throws {
        let h = try AppHarness()
        defer { h.tearDown() }
        let parent = try h.makeBoard("Tesis")
        _ = try h.makeBoard("Bibliografía", parent: parent.id)
        let other = try h.makeBoard("Ideas")
        let fake = FakeSyncService(scenario: .upToDate, app: "lienzo")
        h.app.sync = SyncAppHost(service: fake, config: .lienzo(thisDeviceName: "Mi Mac", canScan: false),
                                 wireID: { $0 == parent.id ? FakeSyncService.uuid(10) : nil })
        XCTAssertTrue(h.app.sync!.isSynced(boardId: parent.id))
        XCTAssertFalse(h.app.sync!.isSynced(boardId: other.id))
        let synced = h.app.deletionSummary(for: parent)
        XCTAssertTrue(synced.hasPrefix("Se eliminarán 1 sub-tablero"))
        XCTAssertTrue(synced.hasSuffix(SyncStateText.subtreeSyncNote(app: "lienzo")))
        XCTAssertFalse(h.app.deletionSummary(for: other).contains("Papelera"))
    }

    /// A child board outside the selection is reported, never fetched: rendering asks the facade nothing, and
    /// «Ampliar selección» only opens the pair's draft.
    func testOutOfSelectionIsShownAndExtendingOnlyOpensTheDraft() async throws {
        let h = try AppHarness()
        defer { h.tearDown() }
        let parent = try h.makeBoard("Tesis")
        let child = try h.makeBoard("Bibliografía", parent: parent.id)
        let fake = FakeSyncService(scenario: .outOfSelection, app: "lienzo")
        let host = SyncAppHost(service: fake, config: .lienzo(thisDeviceName: "Mi Mac", canScan: false),
                               wireID: { $0 == child.id ? FakeSyncService.uuid(12) : nil })
        h.app.sync = host
        XCTAssertEqual(host.outOfSelectionPeer(boardId: child.id), FakeSyncService.ipad)
        XCTAssertNil(host.outOfSelectionPeer(boardId: parent.id))
        XCTAssertEqual(fake.actions, [], "showing the badge must not reach the network")
        h.app.extendSelection(boardId: child.id)
        XCTAssertEqual(h.app.syncDestination, .sync(.selection(FakeSyncService.ipad.string)))
        for _ in 0..<200 where fake.actions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(fake.actions, [.editSelection(peer: FakeSyncService.ipad)])
        XCTAssertFalse(fake.state.proposals.first?.incoming.first { $0.id == FakeSyncService.uuid(12) }?.selected ?? true,
                       "the child is not selected until the user chooses it")
    }

    /// Only the local network: the usage text and the _mochila._tcp Bonjour service on Lienzo and LienzoPad (camera
    /// for the QR on iPad); the Share Extension declares none of it.
    func testInfoPlistsDeclareOnlyTheLocalSyncService() throws {
        for path in ["Lienzo/Info.plist", "LienzoPad/Info.plist"] {
            let plist = try XCTUnwrap(NSDictionary(contentsOf: appRoot.appendingPathComponent(path)), path)
            XCTAssertNotNil(plist["NSLocalNetworkUsageDescription"] as? String, path)
            XCTAssertEqual(plist["NSBonjourServices"] as? [String], ["_mochila._tcp"], path)
        }
        let pad = try XCTUnwrap(NSDictionary(contentsOf: appRoot.appendingPathComponent("LienzoPad/Info.plist")))
        XCTAssertNotNil(pad["NSCameraUsageDescription"] as? String)
        let share = try XCTUnwrap(NSDictionary(contentsOf: appRoot.appendingPathComponent("LienzoShare/Info.plist")))
        XCTAssertNil(share["NSLocalNetworkUsageDescription"])
        XCTAssertNil(share["NSBonjourServices"])
    }
}
