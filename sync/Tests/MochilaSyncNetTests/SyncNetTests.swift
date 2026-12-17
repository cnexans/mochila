import MochilaSyncCore
@testable import MochilaSyncNet
import XCTest

final class SyncNetTests: XCTestCase {
    func testServiceTypeIsTheProvisionalMochilaService() {
        XCTAssertEqual(SyncBonjourDiscovery.serviceType, "_mochila._tcp")
    }
}
