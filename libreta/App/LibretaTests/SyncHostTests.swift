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
}
