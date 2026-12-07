import Foundation
import LienzoCore
import XCTest

/// CLI half of acceptance criterion 1 ("with the app open, `lienzo add note` appears on the canvas in
/// < 1 s, purple-highlighted"): the CLI process commits, posts the `dev.lienzo.changed` distributed
/// notification for its library, and the change (with the agent actor the app highlights in purple) is
/// readable from another connection — within the 1 s budget. The app half is
/// `AgentLiveReloadUITests.test_CA1_…` in the XCUITest suite.
final class LiveReloadTests: CLITestCase {
    static let budget: TimeInterval = 1.0

    func test_CA1_addNotePostsChangeNotificationAndAgentChangeWithinOneSecond() throws {
        makeBoard("Lanzamiento")
        let observerStore = try LienzoStore(home: home)   // plays the app: its own connection
        observerStore.postsNotifications = false
        let since = try observerStore.latestSeq()
        let libraryPath = canonical(observerStore.location.path)

        var notifications: [(object: String?, at: Date)] = []
        let token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(ChangeNotifier.distributedName), object: nil, queue: nil) { note in
            notifications.append((note.object as? String, Date()))
        }
        defer { DistributedNotificationCenter.default().removeObserver(token) }

        let result = run(["add", "note", "Lanzamiento", "Riesgo: proveedor sin confirmar",
                          "--actor", "agent:claude-code", "--intent", "añadir riesgo"])
        let acknowledged = Date()
        XCTAssertEqual(result.status, 0, result.stderr)
        let noteId = try XCTUnwrap(result.json()["item"]?["id"]?.stringValue)

        // Distributed notifications are delivered by the main run loop.
        let deadline = acknowledged.addingTimeInterval(Self.budget)
        while Date() < deadline, !notifications.contains(where: { $0.object.map(canonical) == libraryPath }) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let ours = notifications.first { $0.object.map(canonical) == libraryPath }
        XCTAssertNotNil(ours, "no dev.lienzo.changed notification for \(libraryPath) within \(Self.budget) s "
                        + "(received: \(notifications.map { $0.object ?? "nil" }))")

        // What the app reads on that notification: the new changes since its last seq.
        let changes = try observerStore.changes(since: since)
        let create = changes.first { $0.entity == .item && $0.entityId == noteId && $0.op == .create }
        XCTAssertNotNil(create, "the agent's note is not in the change log")
        XCTAssertEqual(create?.actor, "agent:claude-code")
        XCTAssertTrue(Actor.isAgent(create?.actor ?? ""), "agent changes are the ones highlighted in purple")
        XCTAssertEqual(try observerStore.item(noteId)?.content.text, "Riesgo: proveedor sin confirmar")
        XCTAssertLessThan(Date().timeIntervalSince(acknowledged), Self.budget, "notification + read exceeded the budget")
    }

    private func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
