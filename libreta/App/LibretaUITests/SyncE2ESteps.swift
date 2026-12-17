import XCTest

/// Device side of the same-network simulator harness (`make -C sync e2e APP=libreta`, sync/e2e/README.md): one long session
/// that executes the orchestrator's steps (enable, showQR, injectQR, startCode, confirm, offer, accept, syncNow,
/// waitUpToDate, revoke, screenshot, quit) on a throwaway library, through the shared `SyncE2ESession`
/// (sync/e2e/apple/SyncE2ESession.swift). Outside the harness (no `MOCHILA_E2E_DIR`) it does nothing and passes.
@MainActor
final class SyncE2ESteps: XCTestCase {
    func test_session() throws {
        guard let session = SyncE2ESession(
            test: self, homeKey: "LIBRETA_HOME",
            environment: ["LIBRETA_UI_TESTING": "1"],
            arguments: ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES", "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]) else { return }
        continueAfterFailure = true
        executionTimeAllowance = 7200
        session.run()
    }
}
