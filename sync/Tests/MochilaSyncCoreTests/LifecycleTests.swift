import Foundation
import XCTest
@testable import MochilaSyncCore

/// The lifecycle engine against counting fakes (RFC «Consent and lifecycle», REVIEW P0-4). Kotlin twin: LifecycleTest.
final class LifecycleTests: XCTestCase {
    static let low = SHA256Hex(String(repeating: "1", count: 64))!
    static let peerA = SHA256Hex(String(repeating: "a", count: 64))!
    static let peerB = SHA256Hex(String(repeating: "b", count: 64))!
    static let stranger = SHA256Hex(String(repeating: "e", count: 64))!
    static let high = SHA256Hex(String(repeating: "f", count: 64))!

    final class Harness {
        let network = SyncMemoryDiscoveryNetwork()
        let discovery: SyncMemoryDiscovery
        let remote: SyncMemoryDiscovery
        let connector: FakeConnector
        let runner = FakeRunner()
        let clock = SyncManualScheduler()
        /// What the engine sees: the manual clock, with timers firing `early` seconds before their deadline.
        let scheduler: SyncScheduler
        let settings: SyncMemoryLifecycleSettings
        var lines: [String] = []
        let engine: SyncLifecycleEngine

        init(localPin: SHA256Hex = LifecycleTests.low, consent: Bool = false, paused: Bool = false,
             trusted: [SHA256Hex] = [LifecycleTests.peerA], debounce: TimeInterval = 2, early: TimeInterval = 0) throws {
            scheduler = early > 0 ? EarlyScheduler(clock, early: early) : clock
            discovery = SyncMemoryDiscovery(network: network)
            remote = SyncMemoryDiscovery(network: network)
            connector = FakeConnector(localPin: localPin)
            settings = SyncMemoryLifecycleSettings(consent: consent, paused: paused)
            let box = LineBox()
            engine = try SyncLifecycleEngine(
                configuration: SyncLifecycleConfiguration(app: "libreta", debounce: debounce,
                                                          backoff: SyncBackoff(base: 2, cap: 60, jitter: 0.5)),
                localPin: localPin, settings: settings, trustedPins: { trusted }, discovery: discovery,
                connector: connector, runner: runner, clock: scheduler, random: SyncSeededRandom(seed: 7),
                diagnostics: SyncDiagnostics(random: SyncSeededRandom(seed: 9), sink: { box.append($0) }))
            self.box = box
        }

        let box: LineBox

        /// A trusted peer appears on the LAN at an endpoint where it really is reachable.
        func peerAppears(_ pin: SHA256Hex, port: UInt16 = 7001) throws {
            connector.reachable[SyncEndpoint(host: network.host, port: port)] = pin
            try remote.advertise(alias: "remote-\(port)", app: "libreta", port: port)
        }

        var traffic: [Int] {
            [discovery.count("browse"), discovery.count("advertise"), connector.listenCalls, connector.connectCalls,
             runner.total]
        }
    }

    /// Fires timers slightly before their deadline, as a real timer may relative to the uptime clock.
    final class EarlyScheduler: SyncScheduler, @unchecked Sendable {
        let base: SyncManualScheduler, early: TimeInterval
        init(_ base: SyncManualScheduler, early: TimeInterval) { self.base = base; self.early = early }
        var now: TimeInterval { base.now }
        func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> SyncCancellable {
            base.schedule(after: max(0, seconds - early), work)
        }
    }

    final class LineBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func append(_ s: String) { lock.withLock { items.append(s) } }
        var all: [String] { lock.withLock { items } }
    }

    // MARK: State matrix

    func testZeroNetworkActivityBeforeConsent() async throws {
        let h = try Harness()
        try h.peerAppears(Self.peerA)
        h.engine.handle(.foreground)
        h.engine.handle(.networkPermission(granted: true))
        h.engine.handle(.durableWrite)
        h.engine.handle(.manualSync(peer: Self.peerA))
        h.engine.handle(.networkChanged(available: true))
        h.engine.setPairing(true)
        h.clock.advance(by: 600)
        await settle()
        XCTAssertEqual(h.traffic, [0, 0, 0, 0, 0])
        XCTAssertEqual(h.engine.activity, [])
        XCTAssertFalse(h.engine.state.consent, "consent defaults to off")
    }

    func testConsentInForegroundBrowsesListensAdvertisesAndSyncsADiscoveredPeer() async throws {
        let h = try Harness()
        try h.engine.setConsent(true)
        XCTAssertEqual(h.traffic, [0, 0, 0, 0, 0], "background until the host reports foreground")
        h.engine.handle(.foreground)
        await eventually { h.discovery.count("advertise") == 1 }
        XCTAssertEqual(h.discovery.count("browse"), 1)
        XCTAssertEqual(h.connector.listenCalls, 1)
        XCTAssertEqual(h.network.advertisedTXT.values.first, ["v": "1", "app": "libreta"], "TXT holds only v and app")
        XCTAssertTrue(h.engine.advertisedAlias?.hasPrefix("mochila-") ?? false)
        try h.peerAppears(Self.peerA)
        await eventually { h.runner.total == 1 }
        XCTAssertEqual(h.runner.triggers(Self.peerA), [.discovery])
        XCTAssertEqual(h.connector.connectCalls, 1)
        XCTAssertTrue(try h.settings.consent())
    }

    /// Back in the foreground the listener reopens on the port it had, so a QR shown before (its `ep` names that port)
    /// and the endpoints peers remembered stay valid; a port taken meanwhile falls back to any free one.
    func testTheListenerReopensOnItsPortAfterBackground() async throws {
        let h = try Harness(consent: true)
        h.engine.handle(.foreground)
        await eventually { h.engine.listeningPort != nil }
        let first = try XCTUnwrap(h.engine.listeningPort)
        h.engine.handle(.background)
        XCTAssertNil(h.engine.listeningPort)
        h.engine.handle(.foreground)
        await eventually { h.engine.listeningPort != nil }
        XCTAssertEqual(h.engine.listeningPort, first)
        XCTAssertEqual(h.connector.listenPorts, [0, first])

        h.engine.handle(.background)
        h.connector.busyPorts = [first]
        h.engine.handle(.foreground)
        await eventually { h.engine.listeningPort != nil }
        XCTAssertNotEqual(h.engine.listeningPort, first)
        XCTAssertEqual(h.connector.listenPorts, [0, first, first, 0])
    }

    func testPauseBackgroundAndPermissionLossStopEverythingAndStayQuiet() async throws {
        for stop in ["pause", "background", "permission", "consent"] {
            let h = try Harness(consent: true)
            h.engine.handle(.foreground)
            await eventually { h.discovery.count("advertise") == 1 }
            try h.peerAppears(Self.peerA)
            h.runner.hold = true
            await eventually { h.runner.started == 1 }

            switch stop {
            case "pause": try h.engine.setPaused(true)
            case "background": h.engine.handle(.background)
            case "permission": h.engine.handle(.networkPermission(granted: false))
            default: try h.engine.setConsent(false)
            }
            XCTAssertEqual(h.engine.activity, [], stop)
            XCTAssertFalse(h.discovery.isBrowsing, stop)
            XCTAssertFalse(h.discovery.isAdvertising, stop)
            XCTAssertEqual(h.connector.stopListeningCalls, 1, stop)
            XCTAssertTrue(h.connector.allClosed, "\(stop): connections closed")
            XCTAssertEqual(h.engine.connectedPeers, [], stop)
            h.runner.release()
            await eventually { h.runner.total == 1 }

            let before = h.traffic
            h.engine.handle(.durableWrite)
            h.engine.handle(.networkChanged(available: true))
            try h.remote.advertise(alias: "late", app: "libreta", port: 7002)
            h.connector.deliverIncoming(from: Self.peerA)
            // Foreground entry after a permission loss rechecks it (testPermissionDeniedByDiscoveryStopsAndForegroundRechecks).
            if stop == "pause" || stop == "consent" { h.engine.handle(.foreground) }
            if stop == "background" || stop == "permission" { h.engine.handle(.manualSync(peer: nil)) }
            h.clock.advance(by: 3600)
            await settle()
            XCTAssertEqual(h.traffic, before, stop)
            XCTAssertEqual(h.connector.acceptedIncoming, 0, stop)
            XCTAssertEqual(h.clock.pending, 0, "\(stop): retries and debounce cancelled")
        }
    }

    func testManualSyncWhilePausedRunsExactlyOneRoundWithTheNamedPeerAndStaysPaused() async throws {
        let h = try Harness(consent: true, paused: true, trusted: [Self.peerA, Self.peerB])
        h.engine.handle(.foreground)
        // B's service sorts first: finding the wrong device first must not use up the encounter.
        try h.peerAppears(Self.peerA, port: 7001)
        try h.peerAppears(Self.peerB, port: 7000)
        h.engine.handle(.durableWrite)
        h.clock.advance(by: 60)
        await settle()
        XCTAssertEqual(h.traffic, [0, 0, 0, 0, 0], "paused")

        h.engine.handle(.manualSync(peer: nil))
        h.engine.handle(.manualSync(peer: Self.stranger))
        await settle()
        XCTAssertEqual(h.traffic, [0, 0, 0, 0, 0], "a paused manual request names a trusted peer")

        h.engine.handle(.manualSync(peer: Self.peerA))
        XCTAssertEqual(h.engine.activity, [.browse, .listen, .exchange])
        await eventually { h.runner.total == 1 }
        await eventually { h.engine.activity == [] }
        XCTAssertEqual(h.runner.triggers(Self.peerA), [.manual])
        XCTAssertEqual(h.runner.triggers(Self.peerB), [])
        XCTAssertEqual(h.discovery.count("advertise"), 0, "no advertising while paused")
        XCTAssertEqual(h.discovery.count("browse"), 1)
        XCTAssertEqual(h.connector.listenCalls, 1)
        XCTAssertFalse(h.discovery.isBrowsing)
        XCTAssertTrue(h.engine.state.paused)
        XCTAssertFalse(h.engine.state.manualEncounter)
        XCTAssertTrue(try h.settings.paused())

        let before = h.traffic
        h.engine.handle(.durableWrite)
        try h.remote.advertise(alias: "again", app: "libreta", port: 7003)
        h.connector.deliverIncoming(from: Self.peerA)
        h.clock.advance(by: 3600)
        await settle()
        XCTAssertEqual(h.traffic, before, "exactly one round")
    }

    /// F-197: the peer kept its own outgoing dial (lower pin) and closed ours, then that dial failed against our closed
    /// listener. A failed manual round must not use up the encounter: the backoff retry redials as the manual round.
    func testAFailedManualRoundWhilePausedRetriesUntilItSucceeds() async throws {
        let h = try Harness(consent: true, paused: true)
        try h.peerAppears(Self.peerA)
        h.runner.fail = true
        h.engine.handle(.foreground)
        h.engine.handle(.manualSync(peer: Self.peerA))
        // A trigger that arrived while dialing (discovery) may redial at once; then only the backoff timer redials.
        await eventually { h.runner.total >= 1 && h.engine.connectedPeers.isEmpty }
        XCTAssertTrue(h.engine.state.manualEncounter, "a failed dial is not the encounter")
        let failed = h.runner.total
        h.runner.fail = false
        h.clock.advance(by: 20)
        await eventually { h.runner.total == failed + 1 }
        XCTAssertEqual(h.runner.triggers(Self.peerA), Array(repeating: .manual, count: failed + 1))
        await eventually { !h.engine.state.manualEncounter }
        XCTAssertTrue(h.engine.state.paused)
        h.clock.advance(by: 3600)
        await settle()
        XCTAssertEqual(h.runner.total, failed + 1, "one successful encounter, then nothing while paused")
    }

    func testManualEncounterWhilePausedAcceptsOnlyTheNamedPeerIncomingAndTimesOut() async throws {
        let h = try Harness(consent: true, paused: true, trusted: [Self.peerA, Self.peerB])
        h.engine.handle(.foreground)
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.connector.listening }
        h.connector.deliverIncoming(from: Self.peerB)
        h.connector.deliverIncoming(from: Self.stranger)
        await settle()
        XCTAssertEqual(h.runner.total, 0)
        h.clock.advance(by: 61)
        XCTAssertEqual(h.engine.activity, [])
        XCTAssertTrue(h.engine.state.paused)
    }

    func testPermissionDeniedByDiscoveryStopsAndForegroundRechecks() async throws {
        let h = try Harness(consent: true)
        h.engine.handle(.foreground)
        await eventually { h.discovery.count("advertise") == 1 }
        h.network.denyPermission()
        h.network.drain()  // discovery events arrive asynchronously, like Bonjour's
        XCTAssertEqual(h.engine.state.networkPermission, false)
        XCTAssertEqual(h.engine.activity, [])
        h.engine.handle(.background)
        h.engine.handle(.foreground)
        XCTAssertNil(h.engine.state.networkPermission)
        XCTAssertEqual(h.discovery.count("browse"), 2)
    }

    // MARK: Backoff

    func testBackoffBoundsAndJitter() {
        let b = SyncBackoff(base: 2, cap: 60, jitter: 0.5)
        XCTAssertEqual(b.ceiling(attempt: 0), 0)
        XCTAssertEqual((1...8).map { b.ceiling(attempt: $0) }, [2, 4, 8, 16, 32, 60, 60, 60])
        XCTAssertEqual(b.ceiling(attempt: 10_000), 60)
        XCTAssertEqual(b.delay(attempt: 3, unit: 0), 4)
        XCTAssertEqual(b.delay(attempt: 3, unit: 0.999_999), 8, accuracy: 0.001)
        let random = SyncSeededRandom(seed: 42)
        var seen = Set<Int>()
        for attempt in 1...12 {
            for _ in 0..<200 {
                let d = b.delay(attempt: attempt, unit: random.unit())
                XCTAssertGreaterThanOrEqual(d, b.ceiling(attempt: attempt) / 2)
                XCTAssertLessThanOrEqual(d, b.ceiling(attempt: attempt))
                seen.insert(Int(d * 1000))
            }
        }
        XCTAssertGreaterThan(seen.count, 1000, "jitter spreads retries")
    }

    /// SplitMix64 vectors shared with the Kotlin LifecycleTest.
    func testSeededRandomMatchesKotlin() {
        let r = SyncSeededRandom(seed: 0)
        XCTAssertEqual([r.next(), r.next(), r.next()], [0xE220_A839_7B1D_CDAF, 0x6E78_9E6A_A1B9_65F4, 0x06C4_5D18_8009_454F])
        XCTAssertEqual(SyncSeededRandom(seed: 0).hex(20), "e220a8397b1dcdaf6e78")
    }

    func testFailedRoundsBackOffAndManualSyncBypassesTheDelay() async throws {
        let h = try Harness(consent: true)
        h.runner.fail = true
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA)
        await eventually { h.engine.backoff(peer: Self.peerA).failures == 1 }
        var (failures, notBefore) = h.engine.backoff(peer: Self.peerA)
        XCTAssertEqual(failures, 1)
        XCTAssertTrue((1...2).contains(notBefore), "\(notBefore)")

        // A discovery or write inside the window waits for the retry timer.
        h.engine.handle(.durableWrite)
        h.clock.advance(by: 0.5)
        h.engine.handle(.networkChanged(available: true))
        await settle()
        XCTAssertEqual(h.runner.total, 1)

        h.clock.advance(by: 2)
        await eventually { h.engine.backoff(peer: Self.peerA).failures == 2 }
        (failures, notBefore) = h.engine.backoff(peer: Self.peerA)
        XCTAssertGreaterThanOrEqual(notBefore - h.clock.now, 2 - 0.001)
        XCTAssertLessThanOrEqual(notBefore - h.clock.now, 4 + 0.001)
        XCTAssertEqual(h.runner.triggers(Self.peerA).last, .retry)

        h.runner.fail = false
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.engine.backoff(peer: Self.peerA).failures == 0 }
        XCTAssertEqual(h.runner.triggers(Self.peerA).last, .manual)
        XCTAssertEqual(h.engine.backoff(peer: Self.peerA).notBefore, 0)
    }

    /// The retry timer is the backoff: a timer that fires a hair early still runs the round, and a write made while
    /// backing off runs at the retry instead of waiting for another trigger (SyncControllerTests flake).
    func testARetryTimerFiringEarlyStillRunsTheRoundAndAWriteDuringBackoffIsNotLost() async throws {
        let h = try Harness(consent: true, early: 0.01)
        h.runner.fail = true
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA)
        await eventually { h.engine.backoff(peer: Self.peerA).failures == 1 }
        h.runner.fail = false
        h.engine.handle(.durableWrite)
        let wait = h.engine.backoff(peer: Self.peerA).notBefore - h.clock.now
        h.clock.advance(by: wait - 0.005)
        await eventually { h.runner.total == 2 }
        await eventually { h.engine.backoff(peer: Self.peerA).failures == 0 }
        XCTAssertEqual(h.runner.triggers(Self.peerA).last, .retry)
    }

    // MARK: Tie-break, serialization, debounce

    func testDuplicateConnectionKeepsTheOneInitiatedByTheLowerPin() async throws {
        // Local pin lower: keep our outgoing, close the incoming.
        let low = try Harness(localPin: Self.low, consent: true)
        low.runner.hold = true
        low.engine.handle(.foreground)
        try low.peerAppears(Self.peerA)
        await eventually { low.runner.started == 1 }
        let incoming = low.connector.deliverIncoming(from: Self.peerA)
        XCTAssertTrue(incoming?.isClosedForTest ?? false)
        XCTAssertEqual(low.runner.started, 1)
        low.runner.release()

        // Local pin higher: drop our outgoing, run the incoming.
        let high = try Harness(localPin: Self.high, consent: true)
        high.runner.hold = true
        high.engine.handle(.foreground)
        try high.peerAppears(Self.peerA)
        await eventually { high.runner.started == 1 }
        let kept = high.connector.deliverIncoming(from: Self.peerA)
        XCTAssertFalse(kept?.isClosedForTest ?? true)
        XCTAssertTrue(high.connector.outgoing.first?.isClosedForTest ?? false, "outgoing closed")
        await settle()
        XCTAssertEqual(high.runner.started, 1, "the kept round waits for the superseded one to end")
        high.runner.release()
        await eventually { high.runner.started == 2 }
        await eventually { high.engine.connectedPeers.isEmpty }
        XCTAssertEqual(Set(high.runner.triggers(Self.peerA)), [.discovery, .incoming])
        XCTAssertEqual(high.engine.backoff(peer: Self.peerA).failures, 0, "the superseded round is not a failure")
        XCTAssertTrue(SyncLifecycleEngine.keepsOutgoing(localPin: Self.low, peerPin: Self.peerA))
        XCTAssertFalse(SyncLifecycleEngine.keepsOutgoing(localPin: Self.high, peerPin: Self.peerA))
    }

    /// A stale incoming connection (the peer already dropped its side) never blocks the peer's redial: the newer
    /// incoming connection replaces it, also during the single encounter allowed while paused (Kotlin twin).
    func testANewerIncomingConnectionReplacesAStaleOne() async throws {
        let h = try Harness(consent: true, trusted: [Self.peerA])
        h.runner.hold = true
        h.engine.handle(.foreground)
        await eventually { h.connector.listening }
        let first = h.connector.deliverIncoming(from: Self.peerA)
        await eventually { h.runner.started == 1 }
        let second = h.connector.deliverIncoming(from: Self.peerA)
        XCTAssertFalse(second?.isClosedForTest ?? true, "the newer connection runs")
        XCTAssertTrue(first?.isClosedForTest ?? false, "the stale one is closed")
        // F-030: the held runner ignores cancellation, like a round inside its synchronous validate or apply step. The
        // newer round (same per-peer staging) starts only after it ends: rounds are serialized per pair.
        await settle()
        XCTAssertEqual(h.runner.started, 1, "the newer round waits for the replaced one to end")
        h.runner.release()
        await eventually { h.runner.started == 2 }
        await eventually { h.engine.connectedPeers.isEmpty }
        XCTAssertEqual(h.engine.backoff(peer: Self.peerA).failures, 0, "the replaced round is not a failure")

        let paused = try Harness(consent: true, paused: true, trusted: [Self.peerA])
        paused.runner.hold = true
        paused.engine.handle(.foreground)
        paused.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { paused.connector.listening }
        let stale = paused.connector.deliverIncoming(from: Self.peerA)
        await eventually { paused.runner.started == 1 }
        let redial = paused.connector.deliverIncoming(from: Self.peerA)
        XCTAssertFalse(redial?.isClosedForTest ?? true)
        XCTAssertTrue(stale?.isClosedForTest ?? false)
        paused.runner.release()
        paused.runner.hold = true  // hold the newer round too (it starts only after the stale one ended)
        await eventually { paused.runner.started == 2 }
        XCTAssertTrue(paused.engine.state.manualEncounter, "the replaced connection does not use up the encounter")
        paused.runner.release()
        await eventually { !paused.engine.state.manualEncounter }
        XCTAssertTrue(paused.engine.state.paused)
    }

    func testRoundsAreSerializedPerPeerAndTriggersDuringARoundCoalesce() async throws {
        let h = try Harness(consent: true, debounce: 1)
        h.runner.hold = true
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA)
        await eventually { h.runner.started == 1 }
        for _ in 0..<3 {
            h.engine.handle(.durableWrite)
            h.clock.advance(by: 1)
        }
        h.engine.handle(.foreground)
        await settle()
        XCTAssertEqual(h.runner.started, 1, "one round at a time per peer")
        h.runner.release()
        await eventually { h.runner.total == 2 }
        await settle()
        XCTAssertEqual(h.runner.total, 2, "the queued triggers become exactly one follow-up round")
    }

    /// RFC «Never accept a changed key silently»: this peer's own endpoint presenting another key is surfaced (Kotlin twin).
    func testAKnownEndpointPresentingAnotherKeyIsReportedAsAKeyChange() async throws {
        let h = try Harness(consent: true, debounce: 2)
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA)
        await eventually { h.runner.total == 1 }
        try h.peerAppears(Self.peerB, port: 7000)
        await settle()
        XCTAssertFalse(h.engine.hasKeyChanged(peer: Self.peerA), "another device's service is not a key change")
        h.connector.reachable[SyncEndpoint(host: h.network.host, port: 7001)] = Self.stranger
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.engine.hasKeyChanged(peer: Self.peerA) }
        XCTAssertEqual(h.runner.total, 1)
        h.connector.reachable[SyncEndpoint(host: h.network.host, port: 7001)] = Self.peerA
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.runner.total == 2 }
        await eventually { !h.engine.hasKeyChanged(peer: Self.peerA) }
    }

    /// Lienzo ipad-android: NSD «found» repeats on a stable LAN; each started a full empty round (Kotlin twin).
    func testRepeatedDiscoveryOfARecentlyReachedPeerStartsNoNewRound() async throws {
        let h = try Harness(consent: true, debounce: 2)
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA)
        await eventually { h.runner.total == 1 }
        await settle()
        try h.peerAppears(Self.peerA, port: 7002)
        try h.peerAppears(Self.peerA, port: 7003)
        await settle()
        XCTAssertEqual(h.runner.total, 1, "discovery right after a successful round is quiet")
        h.engine.handle(.durableWrite)
        h.clock.advance(by: 2)
        await eventually { h.runner.total == 2 }
        h.clock.advance(by: 60)
        try h.peerAppears(Self.peerA, port: 7004)
        await eventually { h.runner.total == 3 }
    }

    func testDebounceCoalescesWritesIntoOneRound() async throws {
        let h = try Harness(consent: true, debounce: 2)
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA)
        await eventually { h.runner.total == 1 }
        for _ in 0..<5 {
            h.engine.handle(.durableWrite)
            h.clock.advance(by: 1)
        }
        await settle()
        XCTAssertEqual(h.runner.total, 1, "still inside the quiet period")
        h.clock.advance(by: 1)
        await eventually { h.runner.total == 2 }
        h.clock.advance(by: 10)
        await settle()
        XCTAssertEqual(h.runner.triggers(Self.peerA), [.discovery, .durableWrite])
    }

    func testPairingWindowRoutesUntrustedKeysAndOtherwiseClosesThem() async throws {
        let h = try Harness(consent: true, paused: true)
        var handed = 0
        h.engine.onUntrustedConnection = { t in handed += 1; t.close() }
        h.engine.handle(.foreground)
        h.engine.setPairing(true)
        XCTAssertEqual(h.engine.activity, [.browse, .advertise, .listen], "pairing advertises, browses and listens even while paused, never exchanges")
        await eventually { h.connector.listening }
        h.connector.deliverIncoming(from: Self.stranger)
        XCTAssertEqual(handed, 1)
        h.engine.setPairing(false)
        XCTAssertEqual(h.engine.activity, [])
        XCTAssertNil(h.connector.deliverIncoming(from: Self.stranger))
        XCTAssertEqual(handed, 1)
    }

    /// Opening pairing while paused advertises and listens for the new device only: trusted peers stay paused (no
    /// rounds out, incoming closed) until a manual sync names one.
    func testOpeningPairingWhilePausedNeverSyncsTrustedPeers() async throws {
        let h = try Harness(consent: true, paused: true)
        h.engine.handle(.foreground)
        h.engine.setPairing(true)
        await eventually { h.connector.listening }
        // Code pairing: the lower pin must find the other device's service to dial it, even while paused.
        XCTAssertTrue(h.discovery.isBrowsing)
        try h.peerAppears(Self.peerA)
        await eventually { !h.engine.discoveredServices.isEmpty }  // the code initiator sees the service
        h.engine.handle(.durableWrite)
        h.clock.advance(by: 10)
        await settle()
        XCTAssertEqual(h.runner.total, 0)
        XCTAssertTrue(h.connector.deliverIncoming(from: Self.peerA)?.isClosedForTest ?? true)
        await settle()
        XCTAssertEqual(h.runner.total, 0)
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.runner.total == 1 }
        XCTAssertEqual(h.runner.triggers(Self.peerA), [.manual])
    }

    /// Security review round 1: a pairing window while paused runs zero rounds with trusted peers, whether they are
    /// discovered, asked for by a durable write or connect in.
    func testPausedWithAPairingWindowRunsNoRoundWithTrustedPeers() async throws {
        let h = try Harness(consent: true, paused: true)
        h.engine.onUntrustedConnection = { $0.close() }
        h.engine.handle(.foreground)
        h.engine.setPairing(true)
        await eventually { h.connector.listening }
        try h.peerAppears(Self.peerA)
        h.engine.handle(.durableWrite)
        h.clock.advance(by: 10)
        h.connector.deliverIncoming(from: Self.peerA)
        await settle()
        XCTAssertEqual(h.runner.total, 0)
        h.engine.setPairing(false)
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.runner.total == 1 }
        XCTAssertEqual(h.runner.triggers(Self.peerA), [.manual], "only the named manual encounter runs")
    }

    func testThePolicyNeverAllowsExchangeForAPairingWindowWhilePaused() {
        var s = SyncLifecycleState(consent: true, paused: true, foreground: true, networkPermission: true, pairing: true,
                                   manualEncounter: false)
        XCTAssertEqual(SyncLifecyclePolicy.allowed(s), [.browse, .advertise, .listen])
        s.manualEncounter = true
        XCTAssertEqual(SyncLifecyclePolicy.allowed(s), [.browse, .advertise, .listen, .exchange])
        s.paused = false
        XCTAssertEqual(SyncLifecyclePolicy.allowed(s), .all)
    }

    // MARK: Diagnostics

    /// Regression (SyncControllerTests hang under load): a lifecycle engine advertises while holding its lock and takes
    /// it again for every discovery event. The in-memory LAN delivered events on the advertiser's stack, so two engines
    /// advertising at once deadlocked (A held, waited for B; B held, waited for A). Events now arrive off that stack.
    func testMemoryDiscoveryNeverDeliversOnTheCallersStack() throws {
        let network = SyncMemoryDiscoveryNetwork()
        let a = SyncMemoryDiscovery(network: network), b = SyncMemoryDiscovery(network: network)
        final class Record: @unchecked Sendable {
            let caller = UInt(bitPattern: pthread_self())
            let lock = NSLock()
            var onCaller: [Bool] = []
            func event(_: SyncDiscoveryEvent) { lock.withLock { onCaller.append(UInt(bitPattern: pthread_self()) == caller) } }
        }
        let record = Record()
        try b.browse(app: "libreta", events: record.event)
        try a.advertise(alias: "a", app: "libreta", port: 7001)
        a.stopAdvertising()
        try a.browse(app: "libreta", events: record.event)
        try b.advertise(alias: "b", app: "libreta", port: 7002)
        network.denyPermission()
        network.drain()
        XCTAssertEqual(record.lock.withLock { record.onCaller }, [false, false, false, false, false], "found, lost, found, denied ×2")
    }

    func testDiagnosticsNeverContainTitlesIDsPinsOrEndpoints() async throws {
        let h = try Harness(consent: true, trusted: [Self.peerA, Self.peerB])
        let doc = WireUUID("5b0e8a52-3c1f-4d2a-9e77-0a1b2c3d4e5f")!
        let title = "Física cuántica — apuntes de Carlos"
        h.engine.handle(.foreground)
        try h.peerAppears(Self.peerA, port: 7001)
        await eventually { h.runner.total == 1 }
        h.runner.fail = true
        h.engine.handle(.manualSync(peer: Self.peerA))
        await eventually { h.runner.total == 2 }
        h.engine.diagnostics.record("plan", [("doc", .id(doc)), ("peer", .peer(Self.peerA)), ("title", .code(title)),
                                             ("note", .code("192.0.2.20")), ("count", .count(3))])
        h.engine.diagnostics.record(title, [(title, .code(Self.peerB.string))])
        h.engine.handle(.background)
        await settle()

        let lines = h.box.all
        XCTAssertGreaterThan(lines.count, 8)
        XCTAssertEqual(lines, h.engine.diagnostics.recent)
        let forbidden = [Self.peerA.string, String(Self.peerA.string.prefix(8)), Self.peerB.string,
                         String(Self.peerB.string.prefix(12)), doc.string, String(doc.string.prefix(8)), title, "Física",
                         "Carlos", "192.0.2.20", "127.0.0.1", h.network.host, "remote-7001", "7001"]
        for line in lines {
            for f in forbidden { XCTAssertFalse(line.contains(f), "\(line) contains \(f)") }
        }
        let peerTag = h.engine.diagnostics.tag(peer: Self.peerA)
        XCTAssertTrue(lines.contains { $0.contains(peerTag) }, "peers appear as ephemeral tags")
        XCTAssertNotEqual(SyncDiagnostics().tag(peer: Self.peerA), peerTag == "peer-0000" ? "" : "peer-0000")
        XCTAssertEqual(SyncDiagnostics.redact("x \(Self.peerA.string) \(doc.string) 10.0.2.2 fe80::1:2 abcdef0123456789"),
                       "x <hex> <uuid> <ip> <ip> <hex>")
    }
}

// MARK: Fakes

func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(nanoseconds: 20_000_000)
}

func eventually(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool, file: StaticString = #filePath,
                line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return XCTFail("condition not met in time", file: file, line: line) }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
}

final class FakeConnector: SyncConnector, @unchecked Sendable {
    let localPin: SHA256Hex
    private let lock = NSLock()
    var reachable: [SyncEndpoint: SHA256Hex] {
        get { lock.withLock { _reachable } }
        set { lock.withLock { _reachable = newValue } }
    }
    private var _reachable: [SyncEndpoint: SHA256Hex] = [:]
    private(set) var listenCalls = 0
    /// Ports asked for, in order; `busyPorts` refuse to bind (taken by another process).
    private(set) var listenPorts: [UInt16] = []
    var busyPorts: Set<UInt16> = []
    private var nextPort: UInt16 = 45_000
    private(set) var stopListeningCalls = 0
    private(set) var connectCalls = 0
    private(set) var acceptedIncoming = 0
    private(set) var outgoing: [TrackedTransport] = []
    private var all: [TrackedTransport] = []
    private var isAcceptable: (@Sendable (SHA256Hex) -> Bool)?
    private var accept: (@Sendable (SyncTransport) -> Void)?

    init(localPin: SHA256Hex) {
        self.localPin = localPin
    }

    var listening: Bool { lock.withLock { accept != nil } }
    var allClosed: Bool { lock.withLock { all.allSatisfy(\.isClosedForTest) } }

    func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport {
        try lock.withLock {
            connectCalls += 1
            guard _reachable[endpoint] == pin else { throw SyncTransportError.untrustedPeer }
            let mine = TrackedTransport(SyncMemoryTransport.pair(initiatorPin: localPin, responderPin: pin).0)
            outgoing.append(mine)
            all.append(mine)
            return mine
        }
    }

    func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16 {
        try lock.withLock {
            listenCalls += 1
            listenPorts.append(port)
            if busyPorts.contains(port) { throw SyncTransportError.failed(reason: "address in use") }
            self.isAcceptable = isAcceptable
            self.accept = accept
            if port != 0 { return port }
            defer { nextPort += 1 }
            return nextPort
        }
    }

    func stopListening() {
        lock.withLock {
            stopListeningCalls += 1
            accept = nil
            isAcceptable = nil
        }
    }

    /// A peer connects to our listener; returns our side, or nil when nothing listens or the key is refused.
    @discardableResult
    func deliverIncoming(from pin: SHA256Hex) -> TrackedTransport? {
        let (ok, accept) = lock.withLock { (isAcceptable, self.accept) }
        guard let ok, let accept, ok(pin) else { return nil }
        let mine = TrackedTransport(SyncMemoryTransport.pair(initiatorPin: pin, responderPin: localPin).1)
        lock.withLock {
            acceptedIncoming += 1
            all.append(mine)
        }
        accept(mine)
        return mine
    }
}

/// Records `close()` so tests can assert that connections were closed.
final class TrackedTransport: SyncTransport, @unchecked Sendable {
    private let inner: SyncMemoryTransport
    private let lock = NSLock()
    private var closed = false

    init(_ inner: SyncMemoryTransport) {
        self.inner = inner
    }

    var role: SyncRole { inner.role }
    var peerPin: SHA256Hex { inner.peerPin }
    var isClosedForTest: Bool { lock.withLock { closed } }
    func send(_ frame: SyncFrame) async throws { try await inner.send(frame) }
    func receive() async throws -> SyncFrame? { try await inner.receive() }
    func close() {
        lock.withLock { closed = true }
        inner.close()
    }
}

final class FakeRunner: SyncRoundRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(SHA256Hex, SyncRoundTrigger)] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var _hold = false
    private var _fail = false
    private var _started = 0

    var hold: Bool {
        get { lock.withLock { _hold } }
        set { lock.withLock { _hold = newValue } }
    }
    var fail: Bool {
        get { lock.withLock { _fail } }
        set { lock.withLock { _fail = newValue } }
    }
    var started: Int { lock.withLock { _started } }
    /// Rounds that finished.
    var total: Int { lock.withLock { log.count } }

    func triggers(_ pin: SHA256Hex) -> [SyncRoundTrigger] { lock.withLock { log.filter { $0.0 == pin }.map(\.1) } }

    /// Lets held rounds finish and stops holding new ones.
    func release() {
        let w = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            _hold = false
            defer { waiting.removeAll() }
            return waiting
        }
        w.forEach { $0.resume() }
    }

    func runRound(peer: SHA256Hex, transport: SyncTransport, trigger: SyncRoundTrigger) async throws {
        let held = lock.withLock { () -> Bool in
            _started += 1
            return _hold
        }
        if held {
            await withCheckedContinuation { c in
                let now = lock.withLock { () -> Bool in
                    if !_hold { return true }
                    waiting.append(c)
                    return false
                }
                if now { c.resume() }
            }
        }
        let failing = lock.withLock { () -> Bool in
            log.append((peer, trigger))
            return _fail
        }
        if failing { throw SyncTransportError.failed(reason: "test") }
    }
}
