import LienzoCore
import XCTest

/// The app goes idle when nothing happens: no animation of its own and a main run loop that sleeps
/// (a repeating animation or a per-frame `TimelineView` would make XCUITest wait before every action,
/// and costs battery). Measured by the app's `IdleProbe` (`LIENZO_IDLE_PROBE_LOG`, a file under the
/// test library in /private/tmp), read while the runner leaves the app alone (accessibility queries
/// would wake it up). A failing test attaches the probe file (`idle-probe.log`) to the result bundle.
final class AppIdleUITests: LienzoUITestCase {
    /// Main run loop wake-ups per second allowed at rest (measured: 1-3; the probe's own timer and the
    /// 2 s fallback check of external changes count). A per-frame redraw makes 30-120.
    static let maxWakeupsAtRest = 10
    /// `AgentEdit.highlightDuration` (removed by a 1 s purge timer) and `AgentToastState.lifetime` of the
    /// app, which the runner does not compile.
    static let agentHighlightDuration: TimeInterval = 10
    static let agentToastLifetime: TimeInterval = 10
    /// How long after the toast and the highlight end the app may stay busy (the toast's 0.2 s departure).
    static let maxSettleTime: TimeInterval = 8

    private var probeLog: String { library.root.appendingPathComponent("idle-probe.log").path }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount + run.unexpectedExceptionCount > 0, library != nil,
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
        XCTAssertGreaterThanOrEqual(samples.count, 2, "\(moment): the idle probe wrote no samples (\(probeLog))", file: file, line: line)
        for sample in samples {
            XCTAssertEqual(sample.otherAnimations, 0, "\(moment): animations keep running: \(sample.others)", file: file, line: line)
            XCTAssertLessThanOrEqual(sample.wakeups, Self.maxWakeupsAtRest,
                                     "\(moment): the main run loop woke up \(sample.wakeups) times in one second "
                                     + "(per tenth: \(sample.tenths); see the idle-probe.log attachment)", file: file, line: line)
        }
        let summary = samples.map { "\($0.wakeups)" }.joined(separator: " ")
        XCTContext.runActivity(named: "\(moment): wake-ups per second \(summary)") { _ in }
    }

    /// Waits, reading only the probe file, until the app noted every event in `names` and then a quiet
    /// second; returns the start of that second. Fails if either does not come in time.
    private func waitUntilSettled(after names: Set<String>, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) -> TimeInterval? {
        let deadline = Date().addingTimeInterval(timeout)
        var ended: TimeInterval?
        repeat {
            let events = IdleProbeEvent.read(probeLog).filter { names.contains($0.name) }
            if ended == nil, Set(events.map(\.name)) == names { ended = events.map(\.time).max() }
            if let ended {
                let samples = IdleProbeSample.read(probeLog)
                if let quiet = IdleProbeSample.firstQuietSecond(in: samples, after: ended, maxWakeups: Self.maxWakeupsAtRest),
                   quiet <= ended + Self.maxSettleTime {
                    return quiet
                }
                if Date().timeIntervalSince1970 > ended + Self.maxSettleTime + 1.5 {
                    let busy = samples.filter { $0.time - 1 >= ended }.map { "\($0.wakeups)" }.joined(separator: " ")
                    XCTFail("the app was still busy \(Int(Self.maxSettleTime)) s after \(names.sorted()) (wake-ups per second: \(busy))",
                            file: file, line: line)
                    return nil
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        XCTFail("the app did not note \(names.sorted()) within \(Int(timeout)) s", file: file, line: line)
        return nil
    }

    func test_appIdlesOnTheCanvasAndAfterAnAgentHighlight() throws {
        let board = try library.makeBoard("Reposo")
        let note = try library.makeNote(board.id, "Quieta", at: (0, 0))
        app.launchEnvironment["LIENZO_IDLE_PROBE_LOG"] = probeLog
        launchApp()
        XCTAssertTrue(card(note.id).waitForExistence(timeout: uiTimeout))
        let rest = Date().timeIntervalSince1970
        assertIdle(samplesAtRest(from: rest + 1, until: rest + 6), "canvas at rest")

        // An agent's card is highlighted (purple outline, "Claude · hace N s" badge, toolbar pill) and the
        // toast announces the batch: the highlight is redrawn once a second for 10 s, the toast leaves after
        // 10 s, then the app is idle again (the pill only checks again when it expires, after 60 s). Timed
        // from what the app noted, not from when the runner saw the badge.
        let added = try agent.addNote(board: board.id, text: "Del agente", intent: "idea")
        XCTAssertTrue(element(AccessibilityID.cardAgentBadge(added.itemId)).waitForExistence(timeout: uiTimeout),
                      "the agent's card has no highlight")
        let lifetime = max(Self.agentHighlightDuration + 1, Self.agentToastLifetime)
        let settled = try XCTUnwrap(waitUntilSettled(after: ["agentToast.dismissed", "agentHighlight.ended"],
                                                     timeout: lifetime + Self.maxSettleTime + uiTimeout))
        assertIdle(samplesAtRest(from: settled, until: settled + 5.5), "after the agent highlight")
        XCTAssertFalse(element(AccessibilityID.cardAgentBadge(added.itemId)).exists, "the agent highlight did not end")
    }
}
