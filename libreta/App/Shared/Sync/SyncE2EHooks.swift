#if DEBUG
import Foundation
import MochilaSyncCore
import MochilaSyncNet

/// Test-environment substitutes for the same-network simulator harness (sync/e2e), compiled only in Debug and active
/// only under `MOCHILA_SYNC_E2E=1`. They are never product behavior (docs/SPEC.md «Network policy for personal sync»):
/// - `MOCHILA_SYNC_ENDPOINT=<host:port>`: the endpoint the QR advertises (an emulator reaches the Mac at
///   10.0.2.2; an emulator listener is reached through `adb forward`);
/// - `MOCHILA_SYNC_PEER_ENDPOINT=<host:port>`: where the paired device listens when discovery cannot see it (an
///   emulator behind NAT), remembered for every trusted peer;
/// - `MOCHILA_SYNC_PORT=<n>`: a fixed listener port, so the harness can forward it;
/// - `MOCHILA_SYNC_FREE_MB=<n>`: the free space this device reports (the screens read the same variable);
/// - `MOCHILA_SYNC_DEVICE_NAME=<name>`: the name this device gives its peers instead of the computer name (the
///   harness uses «Mac de prueba», so peer screenshots and logs never carry the real Mac's name);
/// - `MOCHILA_SYNC_DIAGNOSTICS=<file>`: append the redacted diagnostics lines to this file;
/// - `MOCHILA_SYNC_KEY_DIR=<dir>`: keep the device identity in this folder instead of memory, so the app restarted by
///   the harness (the offline-conflict restart) keeps its pairing; without it a UI-test launch gets a new key and the
///   peer sees a changed key.
/// - otherwise the identity lives in the throwaway library (`sync-e2e-identity/<app>.p256`), not in the login keychain: an
///   ad-hoc signed Debug rebuild cannot read the item an earlier build stored without SecurityAgent's modal
///   «… quiere usar información confidencial…», which blocks the app's main thread in an unattended run.
/// These are the names sync/e2e sets (sync/e2e/README.md); the `MOCHILA_SYNC_E2E_*` spellings stay accepted as aliases.
/// Reading the displayed QR and injecting a scanned one are hooks of the shared screens (SyncAccessibilityID.pairQR
/// value and e2eQRInput).
enum SyncE2EHooks {
    static func enabled(_ env: [String: String]) -> Bool { env["MOCHILA_SYNC_E2E"] == "1" }

    /// `<library>/sync-e2e-identity`, next to the staging directory of the library.
    static func identityDirectory(_ deps: SyncControllerDependencies) -> URL {
        deps.stagingDirectory.deletingLastPathComponent().appendingPathComponent("sync-e2e-identity", isDirectory: true)
    }

    static func apply(_ env: [String: String], to deps: inout SyncControllerDependencies) {
        guard enabled(env) else { return }
        deps.identity = SyncKeyStorageIdentityProvider(storage: SyncFileKeyStorage(directory: identityDirectory(deps)))
        if let port = (env["MOCHILA_SYNC_PORT"] ?? env["MOCHILA_SYNC_E2E_PORT"]).flatMap(UInt16.init) { deps.lifecycle.listenPort = port }
        if let text = env["MOCHILA_SYNC_ENDPOINT"] ?? env["MOCHILA_SYNC_E2E_ENDPOINT"], let colon = text.lastIndex(of: ":"),
           let port = UInt16(text[text.index(after: colon)...]) {
            let host = String(text[..<colon])
            deps.qrEndpoint = { _ in SyncEndpoint(host: host, port: port) }
        }
        if let text = env["MOCHILA_SYNC_PEER_ENDPOINT"], let colon = text.lastIndex(of: ":"),
           let port = UInt16(text[text.index(after: colon)...]) {
            deps.peerEndpoint = SyncEndpoint(host: String(text[..<colon]), port: port)
        }
        if let name = env["MOCHILA_SYNC_DEVICE_NAME"], !name.isEmpty { deps.deviceName = name }
        if let mb = env["MOCHILA_SYNC_FREE_MB"].flatMap(Int.init) {
            deps.freeSpace = SyncFreeSpaceOverride(base: deps.freeSpace, override: mb * 1_000_000)
        }
        if let dir = env["MOCHILA_SYNC_KEY_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            deps.identity = SyncKeyStorageIdentityProvider(storage: SyncFileKeyStorage(directory: url))
        }
        if let path = env["MOCHILA_SYNC_DIAGNOSTICS"] ?? env["MOCHILA_SYNC_E2E_DIAGNOSTICS"] {
            let url = URL(fileURLWithPath: path)
            deps.diagnostics = SyncDiagnostics(sink: { line in
                guard let data = (line + "\n").data(using: .utf8) else { return }
                if let h = try? FileHandle(forWritingTo: url) {
                    h.seekToEndOfFile()
                    h.write(data)
                    try? h.close()
                } else {
                    try? data.write(to: url)
                }
            })
        }
    }
}
#endif
