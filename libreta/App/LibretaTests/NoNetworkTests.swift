import Foundation
import XCTest

/// docs/SPEC.md CA15 as amended by «Network policy for personal sync»: no internet requests and no web content
/// anywhere in the app; local-network APIs (Network.framework, Bonjour, the MochilaSync network layer) only in
/// App/Shared/Sync, behind consent; no network entitlement and no App Transport Security exception; the only
/// network keys in Info.plist are the local-network usage text and the `_mochila._tcp` Bonjour service.
final class NoNetworkTests: XCTestCase {
    private var appRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Forbidden in every app source, the sync directory included: internet clients, web views and URL opening.
    static let forbiddenEverywhere = ["URLSession", "URLRequest(", "NSURLConnection", "WKWebView", "SFSafariViewController",
                                      "openURL", "NSWorkspace.shared.open(", "UIApplication.shared.open("]
    /// Allowed only in Shared/Sync: local-network APIs.
    static let localNetworkOnlyInSync = ["NWConnection", "NWListener", "NWBrowser", "NWPathMonitor", "CFSocket", "NetService",
                                         "import Network", "import MochilaSyncNet", "getifaddrs"]

    static func offenders(appRoot: URL, dirs: [String]) throws -> [String] {
        var offenders: [String] = []
        for dir in dirs {
            let base = appRoot.appendingPathComponent(dir)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            XCTAssertFalse(files.isEmpty, "found the \(dir) sources")
            for f in files {
                let text = try String(contentsOf: f, encoding: .utf8)
                let inSync = f.path.contains("/Shared/Sync/")
                for word in forbiddenEverywhere where text.contains(word) { offenders.append("\(f.lastPathComponent): \(word)") }
                for word in localNetworkOnlyInSync where !inSync && text.contains(word) {
                    offenders.append("\(f.lastPathComponent): \(word)")
                }
            }
        }
        return offenders
    }

    func testNoNetworkingAPIsOutsideTheSyncDirectory() throws {
        XCTAssertEqual(try Self.offenders(appRoot: appRoot, dirs: ["Shared", "Libreta", "LibretaPad"]), [],
                       "networking APIs in the app")
    }

    /// The guard itself: a sync-only API outside Shared/Sync is caught.
    func testTheGuardCatchesLocalNetworkCodeOutsideSync() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nonetwork-\(UUID().uuidString)")
        let sync = dir.appendingPathComponent("Shared/Sync"), other = dir.appendingPathComponent("Shared/Views")
        try FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "import MochilaSyncNet\nlet c: NWConnection? = nil".write(to: sync.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try "import MochilaSyncNet".write(to: other.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        try "let s = URLSession.shared".write(to: sync.appendingPathComponent("C.swift"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Set(try Self.offenders(appRoot: dir, dirs: ["Shared"])),
                       ["B.swift: import MochilaSyncNet", "C.swift: URLSession"])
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

    /// Personal-device sync declares only the local network: its Spanish usage text and exactly the _mochila._tcp
    /// Bonjour service, on Libreta and LibretaPad (never on Lecturas, which does not link MochilaSync).
    func testSyncDeclaresOnlyTheLocalNetworkService() throws {
        for target in ["Libreta", "LibretaPad"] {
            let plist = try XCTUnwrap(NSDictionary(contentsOf: appRoot.appendingPathComponent("\(target)/Info.plist")))
            let usage = try XCTUnwrap(plist["NSLocalNetworkUsageDescription"] as? String, target)
            XCTAssertTrue(usage.contains("red local") && usage.contains("Nada sale de tu red"), target)
            XCTAssertEqual(plist["NSBonjourServices"] as? [String], ["_mochila._tcp"], target)
            XCTAssertNil(plist["NSAppTransportSecurity"], target)
        }
        let pad = try XCTUnwrap(NSDictionary(contentsOf: appRoot.appendingPathComponent("LibretaPad/Info.plist")))
        XCTAssertTrue((pad["NSCameraUsageDescription"] as? String)?.contains("código QR") == true)
        let lecturas = appRoot.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lecturas/App")
        if let yml = try? String(contentsOf: lecturas.appendingPathComponent("project.yml"), encoding: .utf8) {
            XCTAssertFalse(yml.contains("MochilaSync"), "Lecturas must not link the sync engine")
            XCTAssertFalse(yml.contains("LibretaSync"), "Lecturas must not link the Libreta sync adapter")
            XCTAssertFalse(yml.contains("NSLocalNetworkUsageDescription"))
            XCTAssertFalse(yml.contains("NSBonjourServices"))
            for target in ["Lecturas", "LecturasPad"] {
                let plist = NSDictionary(contentsOf: lecturas.appendingPathComponent("\(target)/Info.plist"))
                XCTAssertNil(plist?["NSLocalNetworkUsageDescription"], target)
                XCTAssertNil(plist?["NSBonjourServices"], target)
            }
        }
    }

    /// The e2e hooks are Debug-only: the whole file is inside `#if DEBUG`, and SyncReleaseGuard.swift redeclares the
    /// type in Release so a leak fails the Release build.
    func testE2EHooksAreDebugOnly() throws {
        let sync = appRoot.appendingPathComponent("Shared/Sync")
        let hooks = try String(contentsOf: sync.appendingPathComponent("SyncE2EHooks.swift"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(hooks.hasPrefix("#if DEBUG"))
        XCTAssertTrue(hooks.hasSuffix("#endif"))
        XCTAssertEqual(hooks.components(separatedBy: "#endif").count, 2, "a single DEBUG block")
        let guardFile = try String(contentsOf: sync.appendingPathComponent("SyncReleaseGuard.swift"), encoding: .utf8)
        XCTAssertTrue(guardFile.contains("#if !DEBUG") && guardFile.contains("enum SyncE2EHooks {}"))
        let host = try String(contentsOf: sync.appendingPathComponent("SyncAppHost.swift"), encoding: .utf8)
        XCTAssertTrue(host.contains("#if DEBUG\n        SyncE2EHooks.apply"))
        // FakeSyncService and the in-memory identity are test substitutes too: never reachable in Release.
        XCTAssertEqual(Self.testSwitchesOutsideDebug(host, switches: ["MOCHILA_SYNC_FAKE", "MOCHILA_SYNC_FAKE_FOLDER", "LIBRETA_UI_TESTING"]), [])
    }

    /// Lines naming a test switch must sit inside `#if DEBUG` (FakeSyncService, the in-memory identity).
    static func testSwitchesOutsideDebug(_ source: String, switches: [String]) -> [String] {
        var stack: [Bool] = []
        var leaks: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("#if") { stack.append(line == "#if DEBUG") }
            else if line.hasPrefix("#else"), stack.popLast() != nil { stack.append(false) }
            else if line.hasPrefix("#endif") { _ = stack.popLast() }
            else if switches.contains(where: { line.contains("\"\($0)\"") }), !stack.contains(true) { leaks.append(line) }
        }
        return leaks
    }
}
