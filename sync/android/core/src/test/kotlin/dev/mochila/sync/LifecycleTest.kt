package dev.mochila.sync

import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The lifecycle engine against counting fakes (REVIEW P0-4). Swift twin: LifecycleTests. */
class LifecycleTest {
    companion object {
        val LOW = Sha256Hex("1".repeat(64))
        val PEER_A = Sha256Hex("a".repeat(64))
        val PEER_B = Sha256Hex("b".repeat(64))
        val STRANGER = Sha256Hex("e".repeat(64))
        val HIGH = Sha256Hex("f".repeat(64))

        fun eventually(timeoutMillis: Long = 3_000, condition: () -> Boolean) {
            val deadline = System.currentTimeMillis() + timeoutMillis
            while (!condition()) {
                if (System.currentTimeMillis() > deadline) fail("condition not met in time")
                Thread.sleep(2)
            }
        }

        fun settle() = Thread.sleep(30)
    }

    class Harness(
        localPin: Sha256Hex = LOW,
        consent: Boolean = false,
        paused: Boolean = false,
        trusted: List<Sha256Hex> = listOf(PEER_A),
        debounceMillis: Long = 2_000,
        earlyMillis: Long = 0,
    ) {
        val network = SyncMemoryDiscoveryNetwork()
        val discovery = SyncMemoryDiscovery(network)
        val remote = SyncMemoryDiscovery(network)
        val connector = FakeConnector(localPin)
        val runner = FakeRunner()
        val clock = SyncManualScheduler()
        /** What the engine sees: timers firing [earlyMillis] before their deadline. */
        private val scheduler: SyncScheduler = if (earlyMillis == 0L) clock else object : SyncScheduler {
            override val nowMillis get() = clock.nowMillis
            override fun schedule(delayMillis: Long, work: () -> Unit) = clock.schedule(maxOf(0, delayMillis - earlyMillis), work)
        }
        val settings = SyncMemoryLifecycleSettings(consent, paused)
        val lines = java.util.Collections.synchronizedList(mutableListOf<String>())
        val engine = SyncLifecycleEngine(
            SyncLifecycleConfiguration("libreta", debounceMillis, SyncBackoff(2_000, 60_000, 0.5)),
            localPin, settings, { trusted }, discovery, connector, runner, scheduler, SyncSeededRandom(7),
            SyncDiagnostics(SyncSeededRandom(9)) { lines += it },
        )

        fun peerAppears(pin: Sha256Hex, port: Int = 7001) {
            connector.reachable[SyncEndpoint(network.host, port)] = pin
            remote.advertise("remote-$port", "libreta", port)
        }

        val traffic: List<Int>
            get() = listOf(discovery.count("browse"), discovery.count("advertise"), connector.listenCalls, connector.connectCalls, runner.total)
    }

    /** RFC «Never accept a changed key silently»: this peer's own endpoint presenting another key is surfaced. */
    @Test
    fun aKnownEndpointPresentingAnotherKeyIsReportedAsAKeyChange() {
        val h = Harness()
        h.engine.setConsent(true)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.discovery.count("advertise") == 1 }
        h.peerAppears(PEER_A)
        eventually { h.runner.total == 1 }
        h.peerAppears(PEER_B, 7000)
        settle()
        assertFalse("another device's service is not a key change", h.engine.hasKeyChanged(PEER_A))
        h.connector.reachable[SyncEndpoint(h.network.host, 7001)] = STRANGER
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.engine.hasKeyChanged(PEER_A) }
        assertEquals(1, h.runner.total)
        assertTrue(h.lines.any { it.contains("key") })
        h.connector.reachable[SyncEndpoint(h.network.host, 7001)] = PEER_A
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.runner.total == 2 }
        eventually { !h.engine.hasKeyChanged(PEER_A) }
    }

    /** Lienzo ipad-android: NSD «found» repeats on a stable LAN; each started a full empty round. */
    @Test
    fun repeatedDiscoveryOfARecentlyReachedPeerStartsNoNewRound() {
        val h = Harness()
        h.engine.setConsent(true)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.discovery.count("advertise") == 1 }
        h.peerAppears(PEER_A)
        eventually { h.runner.total == 1 }
        settle()
        h.peerAppears(PEER_A, 7002)
        h.peerAppears(PEER_A, 7003)
        settle()
        assertEquals("discovery right after a successful round is quiet", 1, h.runner.total)
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.clock.advance(2_000)
        eventually { h.runner.total == 2 }
        h.clock.advance(60_000)
        h.peerAppears(PEER_A, 7004)
        eventually { h.runner.total == 3 }
    }

    @Test
    fun zeroNetworkActivityBeforeConsent() {
        val h = Harness()
        h.peerAppears(PEER_A)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.engine.handle(SyncLifecycleEvent.NetworkPermission(true))
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        h.engine.handle(SyncLifecycleEvent.NetworkChanged(true))
        h.engine.setPairing(true)
        h.clock.advance(600_000)
        settle()
        assertEquals(listOf(0, 0, 0, 0, 0), h.traffic)
        assertEquals(emptySet<SyncActivity>(), h.engine.activity)
        assertFalse("consent defaults to off", h.engine.state.consent)
    }

    @Test
    fun consentInForegroundBrowsesListensAdvertisesAndSyncsADiscoveredPeer() {
        val h = Harness()
        h.engine.setConsent(true)
        assertEquals(listOf(0, 0, 0, 0, 0), h.traffic)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.discovery.count("advertise") == 1 }
        assertEquals(1, h.discovery.count("browse"))
        assertEquals(1, h.connector.listenCalls)
        assertEquals(mapOf("v" to "1", "app" to "libreta"), h.network.advertisedTxt.values.first())
        assertTrue(h.engine.advertisedAlias!!.startsWith("mochila-"))
        h.peerAppears(PEER_A)
        eventually { h.runner.total == 1 }
        assertEquals(listOf(SyncRoundTrigger.DISCOVERY), h.runner.triggers(PEER_A))
        assertEquals(1, h.connector.connectCalls)
        assertTrue(h.settings.consent())
    }

    /**
     * Back in the foreground the listener reopens on the port it had, so a QR shown before (its `ep` names that port)
     * and the endpoints peers remembered stay valid; a port taken meanwhile falls back to any free one (Swift twin).
     */
    @Test
    fun theListenerReopensOnItsPortAfterBackground() {
        val h = Harness(consent = true)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.engine.listeningPort != null }
        val first = h.engine.listeningPort!!
        h.engine.handle(SyncLifecycleEvent.Background)
        assertEquals(null, h.engine.listeningPort)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.engine.listeningPort != null }
        assertEquals(first, h.engine.listeningPort)
        assertEquals(listOf(0, first), synchronized(h.connector) { h.connector.listenPorts.toList() })

        h.engine.handle(SyncLifecycleEvent.Background)
        h.connector.busyPorts = setOf(first)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.engine.listeningPort != null }
        assertTrue(h.engine.listeningPort != first)
        assertEquals(listOf(0, first, first, 0), synchronized(h.connector) { h.connector.listenPorts.toList() })
    }

    @Test
    fun pauseBackgroundAndPermissionLossStopEverythingAndStayQuiet() {
        for (stop in listOf("pause", "background", "permission", "consent")) {
            val h = Harness(consent = true)
            h.engine.handle(SyncLifecycleEvent.Foreground)
            eventually { h.discovery.count("advertise") == 1 }
            h.peerAppears(PEER_A)
            h.runner.hold = true
            eventually { h.runner.started == 1 }
            when (stop) {
                "pause" -> h.engine.setPaused(true)
                "background" -> h.engine.handle(SyncLifecycleEvent.Background)
                "permission" -> h.engine.handle(SyncLifecycleEvent.NetworkPermission(false))
                else -> h.engine.setConsent(false)
            }
            assertEquals(stop, emptySet<SyncActivity>(), h.engine.activity)
            assertFalse(stop, h.discovery.isBrowsing)
            assertFalse(stop, h.discovery.isAdvertising)
            assertEquals(stop, 1, h.connector.stopListeningCalls)
            assertTrue("$stop: connections closed", h.connector.allClosed)
            assertEquals(stop, emptyList<Sha256Hex>(), h.engine.connectedPeers)
            // The held round's coroutine was cancelled with its connection, so it never reports.
            h.runner.release()
            settle()

            val before = h.traffic
            h.engine.handle(SyncLifecycleEvent.DurableWrite)
            h.engine.handle(SyncLifecycleEvent.NetworkChanged(true))
            h.remote.advertise("late", "libreta", 7002)
            h.connector.deliverIncoming(PEER_A)
            if (stop == "pause" || stop == "consent") h.engine.handle(SyncLifecycleEvent.Foreground)
            if (stop == "background" || stop == "permission") h.engine.handle(SyncLifecycleEvent.ManualSync(null))
            h.clock.advance(3_600_000)
            settle()
            assertEquals(stop, before, h.traffic)
            assertEquals(stop, 0, h.connector.acceptedIncoming)
            assertEquals("$stop: retries and debounce cancelled", 0, h.clock.pending)
        }
    }

    @Test
    fun manualSyncWhilePausedRunsExactlyOneRoundWithTheNamedPeerAndStaysPaused() {
        val h = Harness(consent = true, paused = true, trusted = listOf(PEER_A, PEER_B))
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.peerAppears(PEER_A, 7001)
        h.peerAppears(PEER_B, 7000)
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.clock.advance(60_000)
        settle()
        assertEquals("paused", listOf(0, 0, 0, 0, 0), h.traffic)

        h.engine.handle(SyncLifecycleEvent.ManualSync(null))
        h.engine.handle(SyncLifecycleEvent.ManualSync(STRANGER))
        settle()
        assertEquals(listOf(0, 0, 0, 0, 0), h.traffic)

        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        assertEquals(setOf(SyncActivity.BROWSE, SyncActivity.LISTEN, SyncActivity.EXCHANGE), h.engine.activity)
        eventually { h.runner.total == 1 }
        eventually { h.engine.activity.isEmpty() }
        assertEquals(listOf(SyncRoundTrigger.MANUAL), h.runner.triggers(PEER_A))
        assertEquals(emptyList<SyncRoundTrigger>(), h.runner.triggers(PEER_B))
        assertEquals(0, h.discovery.count("advertise"))
        assertEquals(1, h.discovery.count("browse"))
        assertEquals(1, h.connector.listenCalls)
        assertFalse(h.discovery.isBrowsing)
        assertTrue(h.engine.state.paused)
        assertFalse(h.engine.state.manualEncounter)
        assertTrue(h.settings.paused())

        val before = h.traffic
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.remote.advertise("again", "libreta", 7003)
        h.connector.deliverIncoming(PEER_A)
        h.clock.advance(3_600_000)
        settle()
        assertEquals("exactly one round", before, h.traffic)
    }

    /** F-197: a failed manual round while paused does not use up the encounter; the backoff retry redials as manual. */
    @Test
    fun aFailedManualRoundWhilePausedRetriesUntilItSucceeds() {
        val h = Harness(consent = true, paused = true)
        h.peerAppears(PEER_A)
        h.runner.fail = true
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        // A trigger that arrived while dialing (discovery) may redial at once; then only the backoff timer redials.
        eventually { h.runner.total >= 1 && h.engine.connectedPeers.isEmpty() }
        assertTrue("a failed dial is not the encounter", h.engine.state.manualEncounter)
        val failed = h.runner.total
        h.runner.fail = false
        h.clock.advance(20_000)
        eventually { h.runner.total == failed + 1 }
        assertEquals(List(failed + 1) { SyncRoundTrigger.MANUAL }, h.runner.triggers(PEER_A))
        eventually { !h.engine.state.manualEncounter }
        assertTrue(h.engine.state.paused)
        h.clock.advance(3_600_000)
        settle()
        assertEquals("one successful encounter, then nothing while paused", failed + 1, h.runner.total)
    }

    @Test
    fun manualEncounterWhilePausedAcceptsOnlyTheNamedPeerAndTimesOut() {
        val h = Harness(consent = true, paused = true, trusted = listOf(PEER_A, PEER_B))
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.connector.listening }
        h.connector.deliverIncoming(PEER_B)
        h.connector.deliverIncoming(STRANGER)
        settle()
        assertEquals(0, h.runner.total)
        h.clock.advance(61_000)
        assertEquals(emptySet<SyncActivity>(), h.engine.activity)
        assertTrue(h.engine.state.paused)
    }

    @Test
    fun permissionDeniedByDiscoveryStopsAndForegroundRechecks() {
        val h = Harness(consent = true)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.discovery.count("advertise") == 1 }
        h.network.denyPermission()
        assertEquals(false, h.engine.state.networkPermission)
        assertEquals(emptySet<SyncActivity>(), h.engine.activity)
        h.engine.handle(SyncLifecycleEvent.Background)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        assertNull(h.engine.state.networkPermission)
        assertEquals(2, h.discovery.count("browse"))
    }

    @Test
    fun backoffBoundsAndJitter() {
        val b = SyncBackoff(2_000, 60_000, 0.5)
        assertEquals(0L, b.ceilingMillis(0))
        assertEquals(listOf(2_000L, 4_000, 8_000, 16_000, 32_000, 60_000, 60_000, 60_000), (1..8).map { b.ceilingMillis(it) })
        assertEquals(60_000L, b.ceilingMillis(10_000))
        assertEquals(4_000L, b.delayMillis(3, 0.0))
        assertEquals(7_999L, b.delayMillis(3, 0.999_999))
        val random = SyncSeededRandom(42)
        val seen = HashSet<Long>()
        for (attempt in 1..12) repeat(200) {
            val d = b.delayMillis(attempt, random.unit())
            assertTrue(d >= b.ceilingMillis(attempt) / 2)
            assertTrue(d <= b.ceilingMillis(attempt))
            seen += d
        }
        assertTrue("jitter spreads retries", seen.size > 1000)
    }

    /** SplitMix64 vectors shared with the Swift LifecycleTests. */
    @Test
    fun seededRandomMatchesSwift() {
        val r = SyncSeededRandom(0)
        assertEquals(listOf("e220a8397b1dcdaf", "6e789e6aa1b965f4", "06c45d188009454f"),
            List(3) { java.lang.Long.toHexString(r.next()).padStart(16, '0') })
        assertEquals("e220a8397b1dcdaf6e78", SyncSeededRandom(0).hex(20))
    }

    @Test
    fun aRetryTimerFiringEarlyStillRunsTheRoundAndAWriteDuringBackoffIsNotLost() {
        val h = Harness(consent = true, earlyMillis = 10)
        h.runner.fail = true
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.peerAppears(PEER_A)
        eventually { h.engine.backoff(PEER_A).first == 1 }
        h.runner.fail = false
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        val wait = h.engine.backoff(PEER_A).second - h.clock.nowMillis
        h.clock.advance(wait - 5)
        eventually { h.runner.total == 2 }
        eventually { h.engine.backoff(PEER_A).first == 0 }
        assertEquals(SyncRoundTrigger.RETRY, h.runner.triggers(PEER_A).last())
    }

    @Test
    fun failedRoundsBackOffAndManualSyncBypassesTheDelay() {
        val h = Harness(consent = true)
        h.runner.fail = true
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.peerAppears(PEER_A)
        eventually { h.engine.backoff(PEER_A).first == 1 }
        var (failures, notBefore) = h.engine.backoff(PEER_A)
        assertEquals(1, failures)
        assertTrue("$notBefore", notBefore in 1_000..2_000)

        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.clock.advance(500)
        h.engine.handle(SyncLifecycleEvent.NetworkChanged(true))
        settle()
        assertEquals(1, h.runner.total)

        h.clock.advance(2_000)
        eventually { h.engine.backoff(PEER_A).first == 2 }
        notBefore = h.engine.backoff(PEER_A).second
        assertTrue(notBefore - h.clock.nowMillis in 2_000..4_000)
        assertEquals(SyncRoundTrigger.RETRY, h.runner.triggers(PEER_A).last())

        h.runner.fail = false
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.engine.backoff(PEER_A).first == 0 }
        assertEquals(SyncRoundTrigger.MANUAL, h.runner.triggers(PEER_A).last())
        assertEquals(0L, h.engine.backoff(PEER_A).second)
        failures = h.engine.backoff(PEER_A).first
        assertEquals(0, failures)
    }

    /**
     * F-030: a replaced round that does not stop at once (inside its synchronous validate or apply step, sharing the
     * per-peer staging directory) delays the newer round until it ends: rounds are serialized per pair.
     */
    @Test
    fun aReplacingRoundWaitsForTheReplacedOneToEnd() {
        val h = Harness(consent = true, trusted = listOf(PEER_A))
        h.runner.hold = true
        h.runner.uncancellable = true
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.connector.listening }
        val first = h.connector.deliverIncoming(PEER_A)
        eventually { h.runner.started == 1 }
        val second = h.connector.deliverIncoming(PEER_A)
        assertFalse("the newer connection is kept", second!!.closed)
        assertTrue("the stale one is closed", first!!.closed)
        settle()
        assertEquals("the newer round waits for the replaced one to end", 1, h.runner.started)
        h.runner.release()
        eventually { h.runner.started == 2 }
        eventually { h.engine.connectedPeers.isEmpty() }
        assertEquals(0, h.engine.backoff(PEER_A).first)
    }

    /** Swift twin `testANewerIncomingConnectionReplacesAStaleOne`. */
    @Test
    fun aNewerIncomingConnectionReplacesAStaleOne() {
        val h = Harness(consent = true, trusted = listOf(PEER_A))
        h.runner.hold = true
        h.engine.handle(SyncLifecycleEvent.Foreground)
        eventually { h.connector.listening }
        val first = h.connector.deliverIncoming(PEER_A)
        eventually { h.runner.started == 1 }
        val second = h.connector.deliverIncoming(PEER_A)
        assertFalse("the newer connection runs", second!!.closed)
        eventually { h.runner.started == 2 }
        assertTrue("the stale one is closed", first!!.closed)
        h.runner.release()
        eventually { h.engine.connectedPeers.isEmpty() }
        assertEquals("the replaced round is not a failure", 0, h.engine.backoff(PEER_A).first)

        val paused = Harness(consent = true, paused = true, trusted = listOf(PEER_A))
        paused.runner.hold = true
        paused.engine.handle(SyncLifecycleEvent.Foreground)
        paused.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { paused.connector.listening }
        val stale = paused.connector.deliverIncoming(PEER_A)
        eventually { paused.runner.started == 1 }
        val redial = paused.connector.deliverIncoming(PEER_A)
        assertFalse(redial!!.closed)
        eventually { paused.runner.started == 2 }
        assertTrue(stale!!.closed)
        assertTrue("the replaced connection does not use up the encounter", paused.engine.state.manualEncounter)
        paused.runner.release()
        eventually { !paused.engine.state.manualEncounter }
        assertTrue(paused.engine.state.paused)
    }

    @Test
    fun duplicateConnectionKeepsTheOneInitiatedByTheLowerPin() {
        val low = Harness(localPin = LOW, consent = true)
        low.runner.hold = true
        low.engine.handle(SyncLifecycleEvent.Foreground)
        low.peerAppears(PEER_A)
        eventually { low.runner.started == 1 }
        val incoming = low.connector.deliverIncoming(PEER_A)
        assertTrue(incoming!!.closed)
        assertEquals(1, low.runner.started)
        low.runner.release()

        val high = Harness(localPin = HIGH, consent = true)
        high.runner.hold = true
        high.engine.handle(SyncLifecycleEvent.Foreground)
        high.peerAppears(PEER_A)
        eventually { high.runner.started == 1 }
        val kept = high.connector.deliverIncoming(PEER_A)
        assertFalse(kept!!.closed)
        eventually { high.runner.started == 2 }
        assertTrue("outgoing closed", high.connector.outgoing.first().closed)
        high.runner.release()
        eventually { high.engine.connectedPeers.isEmpty() }
        eventually { high.runner.total == 1 }
        // The superseded outgoing round was cancelled with its coroutine; only the incoming one reports.
        assertEquals(listOf(SyncRoundTrigger.INCOMING), high.runner.triggers(PEER_A))
        assertEquals("the superseded round is not a failure", 0, high.engine.backoff(PEER_A).first)
        assertTrue(SyncLifecycleEngine.keepsOutgoing(LOW, PEER_A))
        assertFalse(SyncLifecycleEngine.keepsOutgoing(HIGH, PEER_A))
    }

    @Test
    fun roundsAreSerializedPerPeerAndTriggersDuringARoundCoalesce() {
        val h = Harness(consent = true, debounceMillis = 1_000)
        h.runner.hold = true
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.peerAppears(PEER_A)
        eventually { h.runner.started == 1 }
        repeat(3) {
            h.engine.handle(SyncLifecycleEvent.DurableWrite)
            h.clock.advance(1_000)
        }
        h.engine.handle(SyncLifecycleEvent.Foreground)
        settle()
        assertEquals("one round at a time per peer", 1, h.runner.started)
        h.runner.release()
        eventually { h.runner.total == 2 }
        settle()
        assertEquals("the queued triggers become exactly one follow-up round", 2, h.runner.total)
    }

    @Test
    fun debounceCoalescesWritesIntoOneRound() {
        val h = Harness(consent = true, debounceMillis = 2_000)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.peerAppears(PEER_A)
        eventually { h.runner.total == 1 }
        repeat(5) {
            h.engine.handle(SyncLifecycleEvent.DurableWrite)
            h.clock.advance(1_000)
        }
        settle()
        assertEquals("still inside the quiet period", 1, h.runner.total)
        h.clock.advance(1_000)
        eventually { h.runner.total == 2 }
        h.clock.advance(10_000)
        settle()
        assertEquals(listOf(SyncRoundTrigger.DISCOVERY, SyncRoundTrigger.DURABLE_WRITE), h.runner.triggers(PEER_A))
    }

    @Test
    fun openingPairingWhilePausedNeverSyncsTrustedPeers() {
        val h = Harness(consent = true, paused = true)
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.engine.setPairing(true)
        eventually { h.connector.listening }
        // Code pairing: the lower pin must find the other device's service to dial it, even while paused.
        assertTrue(h.discovery.isBrowsing)
        h.peerAppears(PEER_A)
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.clock.advance(10_000)
        settle()
        assertEquals(0, h.runner.total)
        assertTrue(h.connector.deliverIncoming(PEER_A)?.closed ?: true)
        settle()
        assertEquals(0, h.runner.total)
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.runner.total == 1 }
        assertEquals(listOf(SyncRoundTrigger.MANUAL), h.runner.triggers(PEER_A))
    }

    @Test
    fun pairingWindowRoutesUntrustedKeysAndOtherwiseClosesThem() {
        val h = Harness(consent = true, paused = true)
        var handed = 0
        h.engine.onUntrustedConnection = {
            handed += 1
            it.close()
        }
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.engine.setPairing(true)
        assertEquals("pairing advertises, browses and listens even while paused, never exchanges", setOf(SyncActivity.BROWSE, SyncActivity.ADVERTISE, SyncActivity.LISTEN), h.engine.activity)
        eventually { h.connector.listening }
        h.connector.deliverIncoming(STRANGER)
        assertEquals(1, handed)
        h.engine.setPairing(false)
        assertEquals(emptySet<SyncActivity>(), h.engine.activity)
        assertNull(h.connector.deliverIncoming(STRANGER))
        assertEquals(1, handed)
    }

    /** Security review round 1: a pairing window while paused runs zero rounds with trusted peers. */
    @Test
    fun pausedWithAPairingWindowRunsNoRoundWithTrustedPeers() {
        val h = Harness(consent = true, paused = true)
        h.engine.onUntrustedConnection = { it.close() }
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.engine.setPairing(true)
        eventually { h.connector.listening }
        h.peerAppears(PEER_A, 7001)
        h.engine.handle(SyncLifecycleEvent.DurableWrite)
        h.clock.advance(10_000)
        h.connector.deliverIncoming(PEER_A)
        settle()
        assertEquals(0, h.runner.total)
        h.engine.setPairing(false)
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.runner.total == 1 }
        assertEquals("only the named manual encounter runs", listOf(SyncRoundTrigger.MANUAL), h.runner.triggers(PEER_A))
    }

    @Test
    fun diagnosticsNeverContainTitlesIdsPinsOrEndpoints() {
        val h = Harness(consent = true, trusted = listOf(PEER_A, PEER_B))
        val doc = WireUuid("5b0e8a52-3c1f-4d2a-9e77-0a1b2c3d4e5f")
        val title = "Física cuántica — apuntes de Carlos"
        h.engine.handle(SyncLifecycleEvent.Foreground)
        h.peerAppears(PEER_A, 7001)
        eventually { h.runner.total == 1 }
        h.runner.fail = true
        h.engine.handle(SyncLifecycleEvent.ManualSync(PEER_A))
        eventually { h.runner.total == 2 }
        h.engine.diagnostics.record(
            "plan", "doc" to SyncDiagnosticValue.Id(doc), "peer" to SyncDiagnosticValue.Peer(PEER_A),
            "title" to SyncDiagnosticValue.Code(title), "note" to SyncDiagnosticValue.Code("192.0.2.20"), "count" to SyncDiagnosticValue.Count(3),
        )
        h.engine.diagnostics.record(title, title to SyncDiagnosticValue.Code(PEER_B.value))
        h.engine.handle(SyncLifecycleEvent.Background)
        settle()

        val lines = h.lines.toList()
        assertTrue(lines.size > 8)
        assertEquals(lines, h.engine.diagnostics.recent)
        val forbidden = listOf(
            PEER_A.value, PEER_A.value.take(8), PEER_B.value, PEER_B.value.take(12), doc.value, doc.value.take(8), title, "Física",
            "Carlos", "192.0.2.20", "127.0.0.1", h.network.host, "remote-7001", "7001",
        )
        for (line in lines) for (f in forbidden) assertFalse("$line contains $f", line.contains(f))
        val peerTag = h.engine.diagnostics.tag(PEER_A)
        assertTrue("peers appear as ephemeral tags", lines.any { it.contains(peerTag) })
        assertEquals(
            "x <hex> <uuid> <ip> <ip> <hex>",
            SyncDiagnostics.redact("x ${PEER_A.value} ${doc.value} 10.0.2.2 fe80::1:2 abcdef0123456789"),
        )
    }
}

/** Records close() so tests can assert that connections were closed. */
class TrackedTransport(private val inner: SyncTransport) : SyncTransport by inner {
    @Volatile var closed = false
        private set

    override fun close() {
        closed = true
        inner.close()
    }
}

class FakeConnector(private val localPin: Sha256Hex) : SyncConnector {
    val reachable = java.util.concurrent.ConcurrentHashMap<SyncEndpoint, Sha256Hex>()
    @Volatile var listenCalls = 0
    @Volatile var stopListeningCalls = 0
    @Volatile var connectCalls = 0
    @Volatile var acceptedIncoming = 0
    val outgoing = java.util.Collections.synchronizedList(mutableListOf<TrackedTransport>())
    private val all = java.util.Collections.synchronizedList(mutableListOf<TrackedTransport>())
    @Volatile private var isAcceptable: ((Sha256Hex) -> Boolean)? = null
    @Volatile private var accept: ((SyncTransport) -> Unit)? = null

    val listening get() = accept != null
    val allClosed get() = synchronized(all) { all.all { it.closed } }

    override suspend fun connect(endpoint: SyncEndpoint, pin: Sha256Hex): SyncTransport = synchronized(this) {
        connectCalls += 1
        if (reachable[endpoint] != pin) throw SyncTransportException.UntrustedPeer()
        val mine = TrackedTransport(SyncMemoryTransport.pair(localPin, pin).first)
        outgoing += mine
        all += mine
        mine
    }

    /** Ports asked for, in order; [busyPorts] refuse to bind (taken by another process). */
    val listenPorts = mutableListOf<Int>()
    @Volatile var busyPorts: Set<Int> = emptySet()
    private var nextPort = 45_000

    override suspend fun listen(port: Int, isAcceptable: (Sha256Hex) -> Boolean, accept: (SyncTransport) -> Unit): Int {
        synchronized(this) {
            listenCalls += 1
            listenPorts += port
            if (port in busyPorts) throw SyncTransportException.Failed("address in use")
            this.isAcceptable = isAcceptable
            this.accept = accept
            return if (port != 0) port else nextPort++
        }
    }

    @Synchronized
    override fun stopListening() {
        stopListeningCalls += 1
        accept = null
        isAcceptable = null
    }

    fun deliverIncoming(pin: Sha256Hex): TrackedTransport? {
        val ok = isAcceptable ?: return null
        val accept = accept ?: return null
        if (!ok(pin)) return null
        val mine = TrackedTransport(SyncMemoryTransport.pair(pin, localPin).second)
        synchronized(this) { acceptedIncoming += 1 }
        all += mine
        accept(mine)
        return mine
    }
}

class FakeRunner : SyncRoundRunner {
    private val log = mutableListOf<Pair<Sha256Hex, SyncRoundTrigger>>()
    private val waiting = mutableListOf<CompletableDeferred<Unit>>()
    @Volatile var hold = false
    @Volatile var fail = false
    /** A held round ignores cancellation, like a round inside its synchronous validate or apply step. */
    @Volatile var uncancellable = false
    @Volatile var started = 0
        private set
    val total: Int get() = synchronized(this) { log.size }

    fun triggers(pin: Sha256Hex) = synchronized(this) { log.filter { it.first == pin }.map { it.second } }

    fun release() {
        val w = synchronized(this) {
            hold = false
            waiting.toList().also { waiting.clear() }
        }
        w.forEach { it.complete(Unit) }
    }

    override suspend fun runRound(peer: Sha256Hex, transport: SyncTransport, trigger: SyncRoundTrigger) {
        val gate = synchronized(this) {
            started += 1
            if (hold) CompletableDeferred<Unit>().also { waiting += it } else null
        }
        if (gate != null) {
            if (uncancellable) kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) { gate.await() } else gate.await()
        }
        val failing = synchronized(this) {
            log += peer to trigger
            fail
        }
        if (failing) throw SyncTransportException.Failed("test")
    }
}
