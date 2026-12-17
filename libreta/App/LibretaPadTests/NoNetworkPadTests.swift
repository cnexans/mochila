import Foundation
import XCTest

/// Stage 1 makes no network requests (docs/SPEC.md CA15) — iPad side: no networking API in the iPad and shared
/// sources, no App Transport Security keys, no network entitlements.
final class NoNetworkPadTests: XCTestCase {
    func testNoNetworkingAPIsInTheIPadSources() throws {
        let forbidden = ["URLSession", "NWConnection", "NWPathMonitor", "WKWebView", "CFSocket", "URLRequest(",
                         "NSURLConnection", "SFSafariViewController", "openURL", "UIApplication.shared.open("]
        var offenders: [String] = []
        for dir in ["Shared", "LibretaPad"] {
            let base = PadTestFiles.appRoot.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            XCTAssertFalse(files.isEmpty, "found the \(dir) sources")
            for f in files {
                let text = try String(contentsOf: f, encoding: .utf8)
                for word in forbidden where text.contains(word) { offenders.append("\(f.lastPathComponent): \(word)") }
            }
        }
        XCTAssertEqual(offenders, [], "networking APIs in the iPad app")
    }

    /// Personal-device sync (docs/2026/12-15-sincronizacion-local) adds only local-network keys: the usage text and
    /// the single _mochila._tcp Bonjour service. Still no App Transport Security keys and no entitlements.
    func testInfoPlistAndProjectDeclareNoNetworkAccess() throws {
        let plist = try String(contentsOf: PadTestFiles.appRoot.appendingPathComponent("LibretaPad/Info.plist"), encoding: .utf8)
        XCTAssertFalse(plist.contains("NSAppTransportSecurity"))
        XCTAssertTrue(plist.contains("NSLocalNetworkUsageDescription"))
        let bonjour = try XCTUnwrap(NSDictionary(contentsOf: PadTestFiles.appRoot.appendingPathComponent("LibretaPad/Info.plist"))?["NSBonjourServices"] as? [String])
        XCTAssertEqual(bonjour, ["_mochila._tcp"])
        let yml = try String(contentsOf: PadTestFiles.appRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertFalse(yml.contains("NSAppTransportSecurity"))
        XCTAssertFalse(yml.contains("network.client"))
        let entitlements = FileManager.default.enumerator(at: PadTestFiles.appRoot.appendingPathComponent("LibretaPad"),
                                                          includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "entitlements" } ?? []
        XCTAssertEqual(entitlements, [], "the iPad app has no entitlements")
    }
}
