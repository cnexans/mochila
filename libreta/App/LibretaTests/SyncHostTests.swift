import MochilaSyncCore
import MochilaSyncUI
import XCTest

/// «Mis dispositivos» wiring of the app (the screens themselves are tested in sync/Tests/MochilaSyncUITests and by
/// LibretaUITests/SyncUITests).
@MainActor
final class SyncHostTests: XCTestCase {
    func testFakeScenarioFromTheEnvironment() throws {
        let host = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "proposalNoSpace"]))
        XCTAssertEqual(host.config.app, "libreta")
        XCTAssertEqual(host.config.thisDeviceName, "Mi Mac")
        XCTAssertFalse(host.config.canScan)
        XCTAssertEqual(host.service.state.proposals.first?.local?.freeMB, 60)
    }

    /// Debug builds start with sync off: consent comes first (PRD «First use» 1).
    func testDefaultIsOff() throws {
        let host = try XCTUnwrap(SyncAppHost.make(environment: [:]))
        XCTAssertEqual(host.service.state.consent, .off)
        XCTAssertTrue(host.service.state.devices.isEmpty)
    }

    func testSyncSectionsLoadNoNotebooks() throws {
        XCTAssertEqual(LibrarySection.sync(.devices).title, "Mis dispositivos")
        XCTAssertNotEqual(LibrarySection.sync(.status("a")), LibrarySection.sync(.selection("a")))
    }

    func testReviewRouteIsASyncSection() {
        XCTAssertEqual(LibrarySection.sync(.review("r")).title, "Mis dispositivos")
        XCTAssertNil(SyncRoute.review("r").pin)
    }

    /// A folder inside an approved selection is synced; others are not, and nothing is synced while sync is off.
    func testSyncedFoldersFromTheFakeMapping() throws {
        let folder = "f-universidad"
        let host = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "upToDate",
                                                                "MOCHILA_SYNC_FAKE_FOLDER": folder]))
        XCTAssertTrue(host.isSynced(folderId: folder))
        XCTAssertFalse(host.isSynced(folderId: "otra"))
        let off = try XCTUnwrap(SyncAppHost.make(environment: ["MOCHILA_SYNC_FAKE": "off",
                                                               "MOCHILA_SYNC_FAKE_FOLDER": folder]))
        XCTAssertFalse(off.isSynced(folderId: folder))
    }
}
