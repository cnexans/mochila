import Foundation
import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

/// Real Bonjour on this Mac: one instance advertises `_mochila._tcp`, another browses and resolves it.
final class BonjourDiscoveryTests: XCTestCase {
    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SyncDiscoveryEvent] = []
        func append(_ e: SyncDiscoveryEvent) { lock.withLock { items.append(e) } }
        var all: [SyncDiscoveryEvent] { lock.withLock { items } }
    }

    func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }

    func testAdvertiseAndBrowseFindThePeerWithOnlyVersionAndAppInTXT() throws {
        let alias = "mochila-" + SyncSystemRandom().hex(12)
        let advertiser = SyncBonjourDiscovery()
        let browser = SyncBonjourDiscovery()
        let otherApp = SyncBonjourDiscovery()
        let events = Events()
        let otherEvents = Events()
        try browser.browse(app: "libreta") { events.append($0) }
        try otherApp.browse(app: "lienzo") { otherEvents.append($0) }
        try advertiser.advertise(alias: alias, app: "libreta", port: 54_321)
        defer {
            advertiser.stopAdvertising()
            browser.stopBrowsing()
            otherApp.stopBrowsing()
        }

        func service() -> SyncDiscoveredService? {
            for case .found(let s) in events.all where s.alias == alias { return s }
            return nil
        }
        XCTAssertTrue(wait(15) { service() != nil }, "not found: \(events.all)")
        let found = try XCTUnwrap(service())
        XCTAssertEqual(found.v, 1)
        XCTAssertEqual(found.app, "libreta")
        XCTAssertEqual(found.endpoint.port, 54_321)
        XCTAssertFalse(found.endpoint.host.isEmpty)
        XCTAssertEqual(browser.observedTXT[alias], ["v": "1", "app": "libreta"], "TXT holds only v and app")
        XCTAssertEqual(SyncBonjourDiscovery.txtRecord(app: "libreta").keys.sorted(), ["app", "v"])

        advertiser.stopAdvertising()
        XCTAssertTrue(wait(15) { events.all.contains(.lost(alias: alias)) }, "not lost: \(events.all)")
        XCTAssertFalse(otherEvents.all.contains { if case .found(let s) = $0 { return s.alias == alias } else { return false } },
                       "another app's browser ignores the service")
    }

    func testStopBrowsingSilencesEvents() throws {
        let browser = SyncBonjourDiscovery()
        let events = Events()
        try browser.browse(app: "libreta") { events.append($0) }
        browser.stopBrowsing()
        let advertiser = SyncBonjourDiscovery()
        let alias = "mochila-" + SyncSystemRandom().hex(12)
        try advertiser.advertise(alias: alias, app: "libreta", port: 54_322)
        defer { advertiser.stopAdvertising() }
        _ = wait(2) { false }
        XCTAssertFalse(events.all.contains { if case .found(let s) = $0 { return s.alias == alias } else { return false } })
    }
}
