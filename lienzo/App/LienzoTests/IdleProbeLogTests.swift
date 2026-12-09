import XCTest

/// The idle probe file the idle UI tests read (`IdleProbe` writes it, `IdleProbeSample` / `IdleProbeEvent`
/// parse it). Pinned here because a misparsed line would make `AppIdleUITests` pass or fail for the wrong
/// reason.
final class IdleProbeLogTests: XCTestCase {
    func test_sampleLineWithTenthsAndAnimations() throws {
        let line = "1796649926.071 wakeups=187 animations=22 glass=21 tenths=22,18,18,18,19,18,18,18,19,19 "
            + "CALayer/_UIView opacity d=0.20 r=0"
        let sample = try XCTUnwrap(IdleProbeSample(line: line))
        XCTAssertEqual(sample.time, 1796649926.071, accuracy: 0.0005)
        XCTAssertEqual(sample.wakeups, 187)
        XCTAssertEqual(sample.otherAnimations, 1)
        XCTAssertEqual(sample.tenths, [22, 18, 18, 18, 19, 18, 18, 18, 19, 19])
        XCTAssertEqual(sample.others, ["CALayer/_UIView opacity d=0.20 r=0"])
        XCTAssertFalse(sample.isQuiet(maxWakeups: 10))
    }

    func test_sampleLineWithoutTenths() throws {
        // Logs written before the probe counted tenths still parse.
        let sample = try XCTUnwrap(IdleProbeSample(line: "1796643918.1 wakeups=4 animations=21 glass=21"))
        XCTAssertEqual(sample.wakeups, 4)
        XCTAssertEqual(sample.tenths, [])
        XCTAssertEqual(sample.others, [])
        XCTAssertTrue(sample.isQuiet(maxWakeups: 10))
    }

    func test_eventLinesAreEventsNotSamples() throws {
        let line = "1796649924.447 event=agentToast.dismissed 6ADB906A-4026-49A4-BA2A-7C9B057FC04B"
        XCTAssertNil(IdleProbeSample(line: line))
        let event = try XCTUnwrap(IdleProbeEvent(line: line))
        XCTAssertEqual(event.name, "agentToast.dismissed")
        XCTAssertEqual(event.detail, "6ADB906A-4026-49A4-BA2A-7C9B057FC04B")
        XCTAssertEqual(event.time, 1796649924.447, accuracy: 0.0005)
        XCTAssertNil(IdleProbeEvent(line: "1796649925.069 wakeups=186 animations=21 glass=21 tenths=1,0,0,7,27,34,36,35,26,20"))
        XCTAssertEqual(IdleProbeEvent(line: "1.0 event=agentHighlight.ended")?.detail, "")
    }

    /// The failure of `e2e-artifacts/LienzoPadUITests-20261207-084441.xcresult`, reproduced with the probe:
    /// after the toast left, the iPad woke up ~180 times a second for 3.5 s. The test now waits for the
    /// first quiet second after the toast and highlight ended (and fails if none comes within 5 s).
    func test_firstQuietSecondAfterTheToastLeft() throws {
        let log = """
        1796649923.071 wakeups=12 animations=21 glass=21 tenths=0,0,0,7,0,0,0,0,4,1
        1796649923.926 event=agentHighlight.ended zqzeb5p7pc
        1796649924.071 wakeups=21 animations=21 glass=21 tenths=0,0,0,7,0,0,0,0,7,7
        1796649924.447 event=agentToast.dismissed 6ADB906A-4026-49A4-BA2A-7C9B057FC04B
        1796649925.069 wakeups=186 animations=21 glass=21 tenths=1,0,0,7,27,34,36,35,26,20
        1796649926.071 wakeups=187 animations=21 glass=21 tenths=22,18,18,18,19,18,18,18,19,19
        1796649927.071 wakeups=183 animations=21 glass=21 tenths=18,20,18,18,18,18,18,18,18,19
        1796649928.070 wakeups=114 animations=21 glass=21 tenths=20,18,18,18,18,18,2,0,1,1
        1796649929.071 wakeups=4 animations=21 glass=21 tenths=0,0,0,0,1,0,0,2,0,1
        1796649930.071 wakeups=3 animations=22 glass=21 tenths=0,0,0,0,0,0,0,2,0,1 CALayer/- position d=0.20 r=0
        1796649931.071 wakeups=3 animations=21 glass=21 tenths=0,0,0,0,0,0,0,2,0,1
        """
        let lines = log.split(separator: "\n").map(String.init)
        let samples = lines.compactMap(IdleProbeSample.init(line:))
        let events = lines.compactMap(IdleProbeEvent.init(line:))
        XCTAssertEqual(samples.count, 9)
        XCTAssertEqual(events.map(\.name), ["agentHighlight.ended", "agentToast.dismissed"])
        let ended = try XCTUnwrap(events.map(\.time).max())
        let quiet = try XCTUnwrap(IdleProbeSample.firstQuietSecond(in: samples, after: ended, maxWakeups: 10))
        XCTAssertEqual(quiet, 1796649928.071, accuracy: 0.0005, "the first wholly quiet second after the toast left")
        XCTAssertLessThan(quiet - ended, 5)
        // A second with an animation of the app's own is not quiet; nothing quiet after the last sample.
        XCTAssertEqual(try XCTUnwrap(IdleProbeSample.firstQuietSecond(in: samples, after: 1796649928.5, maxWakeups: 10)),
                       1796649930.071, accuracy: 0.0005)
        XCTAssertNil(IdleProbeSample.firstQuietSecond(in: samples, after: 1796649930.5, maxWakeups: 10))
    }
}
