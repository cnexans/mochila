import Foundation
import XCTest

/// Stage 1 makes no network requests (docs/SPEC.md CA15): no networking API in the app sources, no network
/// entitlement and no App Transport Security exception in the app's Info.plist.
final class NoNetworkTests: XCTestCase {
    private var appRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    func testNoNetworkingAPIsInTheAppSources() throws {
        let forbidden = ["URLSession", "NWConnection", "NWPathMonitor", "WKWebView", "CFSocket", "URLRequest(",
                         "NSURLConnection", "SFSafariViewController", "openURL", "NSWorkspace.shared.open("]
        var offenders: [String] = []
        for dir in ["Shared", "Libreta", "LibretaPad"] {
            let base = appRoot.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            XCTAssertFalse(files.isEmpty, "found the \(dir) sources")
            for f in files {
                let text = try String(contentsOf: f, encoding: .utf8)
                for word in forbidden where text.contains(word) {
                    offenders.append("\(f.lastPathComponent): \(word)")
                }
            }
        }
        XCTAssertEqual(offenders, [], "networking APIs in the app")
    }

    func testProjectDeclaresNoNetworkAccess() throws {
        let yml = try String(contentsOf: appRoot.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertFalse(yml.contains("NSAppTransportSecurity"))
        XCTAssertFalse(yml.contains("network.client"))
        XCTAssertFalse(yml.contains("network.server"))
        let entitlements = FileManager.default.enumerator(at: appRoot.appendingPathComponent("Libreta"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "entitlements" } ?? []
        XCTAssertEqual(entitlements, [], "the macOS app has no entitlements at all")
    }
}
