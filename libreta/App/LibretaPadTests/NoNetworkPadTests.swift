import Foundation
import XCTest

/// docs/SPEC.md CA15 as amended by «Network policy for personal sync» — iPad side: no internet API anywhere, local
/// network APIs only in Shared/Sync, no App Transport Security keys, no network entitlements, and only the
/// local-network usage text and the single `_mochila._tcp` Bonjour service in Info.plist.
final class NoNetworkPadTests: XCTestCase {
    static let forbiddenEverywhere = ["URLSession", "URLRequest(", "NSURLConnection", "WKWebView", "SFSafariViewController",
                                      "openURL", "UIApplication.shared.open("]
    static let localNetworkOnlyInSync = ["NWConnection", "NWListener", "NWBrowser", "NWPathMonitor", "CFSocket", "NetService",
                                         "import Network", "import MochilaSyncNet", "getifaddrs"]

    func testNoNetworkingAPIsOutsideTheSyncDirectory() throws {
        var offenders: [String] = []
        for dir in ["Shared", "LibretaPad"] {
            let base = PadTestFiles.appRoot.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            XCTAssertFalse(files.isEmpty, "found the \(dir) sources")
            for f in files {
                let text = try String(contentsOf: f, encoding: .utf8)
                let inSync = f.path.contains("/Shared/Sync/")
                for word in Self.forbiddenEverywhere where text.contains(word) { offenders.append("\(f.lastPathComponent): \(word)") }
                for word in Self.localNetworkOnlyInSync where !inSync && text.contains(word) {
                    offenders.append("\(f.lastPathComponent): \(word)")
                }
            }
        }
        XCTAssertEqual(offenders, [], "networking APIs in the iPad app")
    }

    func testInfoPlistAndProjectDeclareOnlyTheLocalNetwork() throws {
        let url = PadTestFiles.appRoot.appendingPathComponent("LibretaPad/Info.plist")
        let plist = try XCTUnwrap(NSDictionary(contentsOf: url))
        XCTAssertNil(plist["NSAppTransportSecurity"])
        XCTAssertTrue((plist["NSLocalNetworkUsageDescription"] as? String)?.contains("red local") == true)
        XCTAssertEqual(plist["NSBonjourServices"] as? [String], ["_mochila._tcp"])
        XCTAssertTrue((plist["NSCameraUsageDescription"] as? String)?.contains("código QR") == true)
        let yml = try String(contentsOf: PadTestFiles.appRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertFalse(yml.contains("NSAppTransportSecurity"))
        XCTAssertFalse(yml.contains("network.client"))
        let entitlements = FileManager.default.enumerator(at: PadTestFiles.appRoot.appendingPathComponent("LibretaPad"),
                                                          includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "entitlements" } ?? []
        XCTAssertEqual(entitlements, [], "the iPad app has no entitlements")
    }
}
