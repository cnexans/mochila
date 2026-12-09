import LienzoCore
import XCTest

/// The app goes idle when nothing happens: no animation of its own and a main run loop that sleeps
/// (a repeating animation or a per-frame `TimelineView` would make XCUITest wait 60 s before every
/// action, and drain the battery). Measured by the app's `IdleProbe` (`LIENZO_IDLE_PROBE_LOG`), read
/// while the runner leaves the app alone (accessibility queries would wake it up).
///
/// The probe file is attached to the result bundle when the test fails (`idle-probe.log`: one line per
/// second with the wake-ups per tenth of a second, plus the moments the agent toast and highlight
/// started and ended), and kept in `TEST_RUNNER_LIENZO_IDLE_PROBE_LOG=<dir>` when that is set.
final class AppIdleUITests: PadUITestCase {
    /// Main run loop wake-ups per second allowed at rest (measured: 1-7; the probe's own timer and the
    /// 2 s fallback check of external changes count). A per-frame redraw makes 30-120.
    static let maxWakeupsAtRest = 10
    /// What the app shows after an agent batch ends by itself: the card's outline and badge
    /// (`AgentEdit.highlightDuration`, removed by a 1 s purge timer, so up to 11 s) and the toast
    /// (`AgentToastState.lifetime`, 10 s, then a 0.2 s transition). The runner cannot import them.
    static let agentHighlightDuration: TimeInterval = 10
    static let agentToastLifetime: TimeInterval = 10
    /// How long after the toast and the highlight end the app may stay busy before it must be idle. The
    /// toast's departure makes a burst of wake-ups: 0.3-0.6 s of SwiftUI frames, sometimes followed by
    /// up to about 4 s of near-empty wake-ups at the display rate (~180/s) while iOS 26's UIKit update cycle
    /// keeps its frame driver running with nothing to draw (the main thread asleep > 99% of the time;
    /// docs/MOBILE_NOTES.md "Idle after an agent batch"; settled after 0.7-4.3 s in 10 runs). Twice the
    /// usual worst case; a redraw that never stops fails.
    static let maxSettleTime: TimeInterval = 8
    /// Length of the idle stretch required once the app has settled.
    static let idleStretch: TimeInterval = 5

    private var probeLog: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Kept after the test when the runner was given a directory for probe logs; otherwise inside the
        // test's temporary root (deleted in tearDown, after a failing test attached it).
        if let dir = ProcessInfo.processInfo.environment["LIENZO_IDLE_PROBE_LOG"], !dir.isEmpty {
            probeLog = (dir as NSString).appendingPathComponent(
                String(format: "AppIdleUITests-%.0f.log", Date().timeIntervalSince1970))
        } else {
            probeLog = root.appendingPathComponent("idle-probe.log").path
        }
        app.launchEnvironment["LIENZO_IDLE_PROBE_LOG"] = probeLog
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0, let probeLog,
           FileManager.default.fileExists(atPath: probeLog) {
            let attachment = XCTAttachment(contentsOfFile: URL(fileURLWithPath: probeLog), uniformTypeIdentifier: "public.plain-text")
            attachment.name = "idle-probe.log"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        try super.tearDownWithError()
    }

    /// Leaves the app alone until `end` and returns the probe samples whose whole second lies after
    /// `start` (a sample covers the second before its time).
    private func samplesAtRest(from start: TimeInterval, until end: TimeInterval) -> [IdleProbeSample] {
        RunLoop.current.run(until: Date(timeIntervalSince1970: end))
        return IdleProbeSample.read(probeLog).filter { $0.time - 1 >= start }
    }

    private func assertIdle(_ samples: [IdleProbeSample], _ moment: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(samples.count, 2, "\(moment): the idle probe wrote no samples (\(probeLog!))", file: file, line: line)
        for sample in samples {
            XCTAssertEqual(sample.otherAnimations, 0, "\(moment): animations keep running: \(sample.others)", file: file, line: line)
            XCTAssertLessThanOrEqual(sample.wakeups, Self.maxWakeupsAtRest,
                                     "\(moment): the main run loop woke up \(sample.wakeups) times in one second "
                                     + "(per tenth: \(sample.tenths); see the idle-probe.log attachment)", file: file, line: line)
        }
        let summary = samples.map { "\($0.wakeups)" }.joined(separator: " ")
        XCTContext.runActivity(named: "\(moment): wake-ups per second \(summary)") { _ in }
    }

    /// Waits, reading only the probe file (never querying the app), until the app noted every event in
    /// `names`; returns the time of the last one.
    private func waitForProbeEvents(_ names: Set<String>, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) -> TimeInterval? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let events = IdleProbeEvent.read(probeLog).filter { names.contains($0.name) }
            if Set(events.map(\.name)) == names { return events.map(\.time).max() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        let seen = IdleProbeEvent.read(probeLog).map { "\($0.name)@\($0.time)" }
        XCTFail("the app did not note \(names.sorted()) within \(Int(timeout)) s (events: \(seen))", file: file, line: line)
        return nil
    }

    /// Waits (reading only the probe file) for the first idle second after `ended` and returns its start;
    /// fails when the app is still busy `maxSettleTime` after `ended`.
    private func waitUntilSettled(after ended: TimeInterval, file: StaticString = #filePath, line: UInt = #line) -> TimeInterval? {
        let deadline = ended + Self.maxSettleTime
        while true {
            let samples = IdleProbeSample.read(probeLog).filter { $0.time - 1 >= ended }
            if let quiet = IdleProbeSample.firstQuietSecond(in: samples, after: ended, maxWakeups: Self.maxWakeupsAtRest),
               quiet <= deadline {
                let busy = samples.filter { $0.time - 1 < quiet }.map { "\($0.wakeups)" }.joined(separator: " ")
                XCTContext.runActivity(named: String(format: "settled %.1f s after the toast and highlight ended", quiet - ended)
                                       + " (wake-ups per second before: \(busy.isEmpty ? "none" : busy))") { _ in }
                return quiet
            }
            if Date().timeIntervalSince1970 > deadline + 1.5 {
                let busy = samples.map { "\($0.wakeups)" }.joined(separator: " ")
                XCTFail("the app was still busy \(Int(Self.maxSettleTime)) s after the agent toast and highlight ended "
                        + "(wake-ups per second: \(busy); see the idle-probe.log attachment)", file: file, line: line)
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
    }

    func test_appIdlesOnTheCanvasAndAfterAnAgentHighlight() throws {
        let board = try makeBoard("Reposo")
        let note = try seed { try $0.addNote(to: board.id, text: "Quieta", placement: .at(x: 40, y: 40)) }
        launch()
        waitForCurrentBoard(board.id)
        XCTAssertTrue(card(note.id).waitForExistence(timeout: uiTimeout))
        let rest = Date().timeIntervalSince1970
        assertIdle(samplesAtRest(from: rest + 1, until: rest + 6), "canvas at rest")

        // An agent's card is highlighted (purple outline, "Claude · hace N s" badge, toolbar pill) and the
        // toast announces the batch: the highlight is redrawn once a second for 10 s, the toast leaves
        // after 10 s, then the app is idle again (the pill only checks again when it expires, after 60 s).
        let agentCard = try seed("idea", actor: "agent:claude") {
            try $0.addNote(to: board.id, text: "Del agente", placement: .at(x: 360, y: 40))
        }
        XCTAssertTrue(element(AccessibilityID.cardAgentBadge(agentCard.id)).waitForExistence(timeout: uiTimeout),
                      "the agent's card has no highlight")
        // Timed from what the app noted (its own clock), not from when the runner happened to see the
        // badge: the toast and the highlight both ended. Then the app must settle within maxSettleTime and
        // stay idle for idleStretch.
        let lifetime = max(Self.agentHighlightDuration + 1, Self.agentToastLifetime)
        let ended = try XCTUnwrap(waitForProbeEvents(["agentToast.dismissed", "agentHighlight.ended"],
                                                     timeout: lifetime + uiTimeout))
        let settled = try XCTUnwrap(waitUntilSettled(after: ended))
        assertIdle(samplesAtRest(from: settled, until: settled + Self.idleStretch + 0.5), "after the agent highlight")
        XCTAssertFalse(element(AccessibilityID.cardAgentBadge(agentCard.id)).exists, "the agent highlight did not end")
    }
}
