package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncFrameDecoder
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncPairingDelegate
import dev.mochila.sync.SyncPairingException
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingPayload
import dev.mochila.sync.SyncPairingPayloadException
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncSasCode
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTransportException
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class Screen(val approves: Boolean = true, val confirms: Boolean = true) : SyncPairingDelegate {
    val codes = java.util.Collections.synchronizedList(ArrayList<SyncSasCode>())
    val prompts = java.util.concurrent.atomic.AtomicInteger()
    override suspend fun confirm(code: SyncSasCode, peerName: String): Boolean {
        codes.add(code)
        prompts.incrementAndGet()
        return confirms
    }

    override suspend fun approve(peerName: String, platform: SyncPlatform): Boolean {
        prompts.incrementAndGet()
        return approves
    }
}

/** SplitMix64, as in the Swift tests. */
class Seeded(seed: Long) {
    private var state = seed
    fun bytes(n: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        while (out.size() < n) {
            state += -0x61c8864680b583ebL
            var z = state
            z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
            z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
            z = z xor (z ushr 31)
            for (k in 7 downTo 0) out.write(((z ushr (8 * k)) and 0xFF).toInt())
        }
        return out.toByteArray().copyOf(n)
    }
}

class Side(val identity: SyncLocalIdentity = newIdentity(), val screen: Screen = Screen()) {
    val installation = WireUuid.random()
}

fun <T> outcome(body: () -> T): Result<T> = runCatching(body)

class PairingTest {
    private val clock = AtomicLong(System.currentTimeMillis())

    @Test
    fun uriVectors() {
        val doc = Corpus.json("pairing/uris.json")
        for (v in doc["valid"]!!.items) {
            val uri = v["uri"]!!.str
            val payload = SyncPairingUri.decode(uri, v["app"]!!.str)
            val endpoints = v["endpoints"]!!.items.map { SyncEndpoint(it.items[0].str, it.items[1].long.toInt()) }
            assertEquals(uri, endpoints, listOf(payload.endpoint) + payload.alternateEndpoints)
            assertEquals(v["pin"]!!.str, payload.pin.value)
            assertEquals(v["challenge"]!!.str, payload.challenge)
            assertEquals(v["expires"]!!.long * 1000, payload.expiresMillis)
            assertEquals(uri, SyncPairingUri.encode(payload))
        }
        for (v in doc["invalid"]!!.items) {
            val name = v["name"]!!.str
            try {
                SyncPairingUri.decode(v["uri"]!!.str, v["app"]!!.str)
                fail(name)
            } catch (e: SyncPairingPayloadException) {
                assertEquals(name, v["error"]!!.str, e.code.id)
            }
        }
    }

    @Test
    fun pairMessageVectors() {
        val doc = Corpus.json("pairing/messages.json")
        for (v in doc["valid"]!!.items) {
            val body = v.str.toByteArray()
            assertArrayEquals(body, SyncPairMessageCodec.encode(SyncPairMessageCodec.decode(body)))
        }
        for (v in doc["invalid"]!!.items) {
            val name = v["name"]!!.str
            try {
                SyncPairMessageCodec.decode(v["json"]!!.str.toByteArray())
                fail(name)
            } catch (e: SyncPairMessageException) {
                assertEquals(name, v["code"]!!.str, e.code)
                assertEquals(name, v["path"]!!.str, e.path)
            }
        }
    }

    @Test
    fun sasVectors() {
        for (v in Corpus.json("sas/vectors.json")["vectors"]!!.items) {
            val fpI = Sha256Hex(v["initiatorPin"]!!.str)
            val fpR = Sha256Hex(v["responderPin"]!!.str)
            val nA = hexBytes(v["initiatorNonce"]!!.str)
            val nB = hexBytes(v["responderNonce"]!!.str)
            val app = v["app"]!!.str
            assertEquals(v["commitment"]!!.str, SyncSas.commitment(nA, fpI).value)
            val frames = v["transcript"]!!.items.map { hexBytes(it.str) }
            for (f in frames) {
                val decoded = SyncFrameDecoder.decodeAll(f)
                assertArrayEquals(f, SyncPairMessageCodec.frame(SyncPairMessageCodec.decode(decoded[0].body)).encoded())
            }
            val th = SyncSas.transcriptHash(frames)
            assertEquals(v["transcriptHash"]!!.str, hexString(th))
            fun code(i: Sha256Hex, r: Sha256Hex, t: ByteArray) = SyncSas.code(app, i, r, nA, nB, t).digits
            assertEquals(v["code"]!!.str, code(fpI, fpR, th))
            assertEquals(v["tamperedCode"]!!.str, code(fpI, fpR, hexBytes(v["tamperedTranscriptHash"]!!.str)))
            assertEquals(v["swappedPinsCode"]!!.str, code(fpR, fpI, th))
            assertTrue("a transcript tamper changes the code", v["code"]!!.str != v["tamperedCode"]!!.str)
        }
    }

    private fun window() = SyncPairingWindow("libreta", nowMillis = { clock.get() })

    private fun qr(b: Side, window: SyncPairingWindow, challenge: String = window.challenge) = SyncPairingMethod.ScannedQr(
        SyncPairingPayload(app = "libreta", endpoint = SyncEndpoint("127.0.0.1", 1), pin = b.identity.pin, challenge = challenge, expiresMillis = window.expiresMillis),
    )

    private suspend fun run(a: Side, b: Side, method: SyncPairingMethod, window: SyncPairingWindow?): Pair<Result<SyncPeer>, Result<SyncPeer>> =
        coroutineScope {
            val (ti, tr) = SyncMemoryTransport.pair(a.identity.pin, b.identity.pin)
            val left = async {
                runCatching { SyncPairingSession("libreta", a.installation, nowMillis = { clock.get() }).pair(ti, method, a.identity, "iPad", SyncPlatform.IPAD, a.screen) }
            }
            val right = async {
                runCatching { SyncPairingSession("libreta", b.installation, window, nowMillis = { clock.get() }).pair(tr, SyncPairingMethod.ShowQr, b.identity, "Mac", SyncPlatform.MAC, b.screen) }
            }
            left.await() to right.await()
        }

    private fun Result<*>.pairingCode() = (exceptionOrNull() as? SyncPairingException)?.code

    @Test
    fun qrPairingNeedsBothApprovalsAndRecordsBothAliases() = runBlocking {
        val a = Side()
        val b = Side()
        val window = window()
        val (left, right) = run(a, b, qr(b, window), window)
        val mac = left.getOrThrow()
        val iPad = right.getOrThrow()
        assertEquals(b.identity.pin, mac.pin)
        assertEquals("Mac", mac.name)
        assertEquals(SyncPlatform.MAC, mac.platform)
        assertEquals(b.installation, mac.installation)
        assertEquals(a.identity.pin, iPad.pin)
        assertEquals("iPad", iPad.name)
        assertEquals(1, a.screen.prompts.get())
        assertEquals(1, b.screen.prompts.get())
        assertEquals(SyncPairingWindow.Closure.PAIRED, window.closed)
    }

    @Test
    fun rejectingOnEitherScreenPairsNobody() = runBlocking {
        for ((x, y) in listOf(false to true, true to false)) {
            val a = Side(screen = Screen(approves = x))
            val b = Side(screen = Screen(approves = y))
            val window = window()
            val (left, right) = run(a, b, qr(b, window), window)
            assertEquals(SyncPairingException.Code.REJECTED, left.pairingCode())
            assertEquals(SyncPairingException.Code.REJECTED, right.pairingCode())
            assertNull(window.closed)
        }
    }

    @Test
    fun reusedChallengeIsRefused() = runBlocking {
        val b = Side()
        val window = window()
        run(Side(screen = Screen(approves = false)), b, qr(b, window), window)
        val c = Side()
        val (left, right) = run(c, b, qr(b, window), window)
        assertEquals(SyncPairingException.Code.CHALLENGE_MISMATCH, left.pairingCode())
        assertEquals(SyncPairingException.Code.CHALLENGE_MISMATCH, right.pairingCode())
        assertEquals(0, c.screen.prompts.get())
    }

    @Test
    fun rateLimitAfterThreeFailures() = runBlocking {
        val b = Side()
        val window = window()
        for (k in 0 until 3) {
            val (left, _) = run(Side(), b, qr(b, window, k.toString().repeat(64)), window)
            assertEquals(SyncPairingException.Code.CHALLENGE_MISMATCH, left.pairingCode())
        }
        assertEquals(SyncPairingWindow.Closure.RATE_LIMITED, window.closed)
        val (left, _) = run(Side(), b, qr(b, window), window)
        assertEquals(SyncPairingException.Code.RATE_LIMITED, left.pairingCode())
    }

    @Test
    fun windowExpiresAtTwoMinutesOnTheInjectedClock() = runBlocking {
        val a = Side()
        val b = Side()
        val window = window()
        clock.addAndGet(119_000)
        assertTrue(window.isOpen)
        assertTrue(SyncPairingWindow.admits(a.identity.pin, { false }, window))
        clock.addAndGet(1_000)
        assertEquals(SyncPairingWindow.Closure.EXPIRED, window.closed)
        assertFalse(SyncPairingWindow.admits(a.identity.pin, { false }, window))
        assertTrue(SyncPairingWindow.admits(a.identity.pin, { it == a.identity.pin }, window))
        val (left, _) = run(a, b, qr(b, window), window)
        assertEquals(SyncPairingException.Code.EXPIRED, left.pairingCode())
        val stale = window()
        val late = SyncPairingMethod.ScannedQr(SyncPairingPayload(app = "libreta", endpoint = SyncEndpoint("h", 1), pin = b.identity.pin, challenge = stale.challenge))
        clock.addAndGet(121_000)
        val (l2, r2) = run(a, b, late, stale)
        assertEquals(SyncPairingException.Code.EXPIRED, l2.pairingCode())
        assertEquals(SyncPairingException.Code.EXPIRED, r2.pairingCode())
    }

    /** Review round 3: a QR side that stalls after the scanner's HELLO fails the attempt quickly instead of hanging. */
    @Test
    fun aStalledExchangeFailsTheAttemptAfterTheStepTimeout() = runBlocking {
        val a = Side()
        val b = Side()
        val window = window()
        val (ti, tr) = SyncMemoryTransport.pair(a.identity.pin, b.identity.pin)
        val started = System.nanoTime()
        try {
            SyncPairingSession("libreta", a.installation, stepTimeoutMillis = 300)
                .pair(ti, qr(b, window), a.identity, "iPad", SyncPlatform.IPAD, a.screen)
            fail("paired with a peer that never answered")
        } catch (e: SyncTransportException) {
            assertTrue("$e", e is SyncTransportException.TimedOut)
        }
        assertTrue("bounded by the step timeout", System.nanoTime() - started < 5_000_000_000L)
        assertTrue("the HELLO left; the peer just never answered", tr.receive() != null)
    }

    @Test
    fun scannerSendsNoChallengeToAKeyThatIsNotTheQrFingerprint() = runBlocking {
        val a = Side()
        val b = Side()
        val attacker = Side()
        val window = window()
        val (ti, tr) = SyncMemoryTransport.pair(a.identity.pin, attacker.identity.pin)
        try {
            SyncPairingSession("libreta", a.installation).pair(ti, qr(b, window), a.identity, "iPad", SyncPlatform.IPAD, a.screen)
            fail("paired with the wrong key")
        } catch (e: SyncTransportException) {
            assertTrue(e is SyncTransportException.UntrustedPeer)
        }
        assertNull("nothing reached the attacker", tr.receive())
    }

    @Test
    fun honestCodePairingShowsEqualCodes() = runBlocking {
        val a = Side()
        val b = Side()
        val window = window()
        val (left, right) = run(a, b, SyncPairingMethod.Code, window)
        assertEquals(b.identity.pin, left.getOrThrow().pin)
        assertEquals(a.identity.pin, right.getOrThrow().pin)
        assertEquals(1, a.screen.codes.size)
        assertEquals(a.screen.codes.toList(), b.screen.codes.toList())
        assertEquals(SyncPairingWindow.Closure.PAIRED, window.closed)
    }

    /** Security round 1: before both PAIR_CONFIRM(true) neither side discloses its device name or installation UUID. */
    @Test
    fun codePairingDisclosesNamesAndInstallationsOnlyAfterBothConfirmations() = runBlocking {
        for (confirms in listOf(true, false)) {
            val a = Side()
            val b = Side(screen = Screen(confirms = confirms))
            val window = window()
            val (ti, tr) = SyncMemoryTransport.pair(a.identity.pin, b.identity.pin)
            val li = dev.mochila.sync.SyncFaultTransport(ti)
            val lr = dev.mochila.sync.SyncFaultTransport(tr)
            val (l, r) = coroutineScope {
                val left = async { runCatching { SyncPairingSession("libreta", a.installation).pair(li, SyncPairingMethod.Code, a.identity, "iPad de Ana", SyncPlatform.IPAD, a.screen) } }
                val right = async { runCatching { SyncPairingSession("libreta", b.installation, window).pair(lr, SyncPairingMethod.ShowQr, b.identity, "Mac de Ana", SyncPlatform.MAC, b.screen) } }
                left.await() to right.await()
            }
            for ((log, name, installation) in listOf(Triple(li.log, "iPad de Ana", a.installation), Triple(lr.log, "Mac de Ana", b.installation))) {
                val messages = log.map { SyncPairMessageCodec.decode(it.body) }
                val confirmed = messages.indexOfFirst { it is SyncPairMessage.Confirm }.let { if (it < 0) messages.size else it }
                for (m in messages.subList(0, confirmed).filterIsInstance<SyncPairMessage.Peer>()) {
                    assertFalse(m.installation == installation)
                    assertFalse(m.name == name)
                }
                val late = messages.subList(confirmed, messages.size).any { it is SyncPairMessage.Peer }
                assertEquals("the real PAIR_PEER only after both confirmations", confirms, late)
            }
            assertEquals(a.screen.codes.toList(), b.screen.codes.toList())
            if (confirms) {
                assertEquals("Mac de Ana", l.getOrThrow().name)
                assertEquals(b.installation, l.getOrThrow().installation)
                assertEquals("iPad de Ana", r.getOrThrow().name)
                assertEquals(a.installation, r.getOrThrow().installation)
            } else {
                assertTrue(l.isFailure)
            }
        }
    }

    /** Security round 1: a connection closed before PAIR_HELLO does not use up a failure; garbage still does. */
    @Test
    fun aConnectionClosedBeforeHelloDoesNotCountAsAFailure() = runBlocking {
        val b = Side()
        val window = window()
        suspend fun probe(window: SyncPairingWindow, side: Side, frames: List<dev.mochila.sync.SyncFrame>) = coroutineScope {
            val (ti, tr) = SyncMemoryTransport.pair(newIdentity().pin, side.identity.pin)
            val responder = async { runCatching { SyncPairingSession("libreta", side.installation, window).pair(tr, SyncPairingMethod.ShowQr, side.identity, "Mac", SyncPlatform.MAC, side.screen) } }
            for (f in frames) runCatching { ti.send(f) }
            ti.close()
            responder.await()
        }
        repeat(5) { probe(window, b, emptyList()) }
        assertTrue("five silent probes leave the window open", window.isOpen)
        val (left, right) = run(Side(), b, SyncPairingMethod.Code, window)
        assertTrue(left.isSuccess && right.isSuccess)

        val other = window()
        val c = Side()
        repeat(3) { probe(other, c, listOf(SyncPairMessageCodec.frame(SyncPairMessage.Commit(Sha256Hex.digest(ByteArray(0)))))) }
        assertEquals("messages out of order still count", SyncPairingWindow.Closure.RATE_LIMITED, other.closed)
    }

    @Test
    fun aWindowWithoutCodePairingRefusesIt() = runBlocking {
        val window = SyncPairingWindow("libreta", allowsCode = false)
        val (left, right) = run(Side(), Side(), SyncPairingMethod.Code, window)
        assertEquals(SyncPairingException.Code.INCOMPATIBLE, left.pairingCode())
        assertEquals(SyncPairingException.Code.INCOMPATIBLE, right.pairingCode())
        assertEquals("pair.sas.v1", SyncPairingWindow.CODE_FEATURE)
    }

    @Test
    fun mismatchedCodesLockTheWindowAfterThreeAttempts() = runBlocking {
        val b = Side(screen = Screen(confirms = false))
        val window = window()
        repeat(3) {
            val (left, right) = run(Side(), b, SyncPairingMethod.Code, window)
            assertEquals(SyncPairingException.Code.CODE_MISMATCH, left.pairingCode())
            assertEquals(SyncPairingException.Code.CODE_MISMATCH, right.pairingCode())
        }
        assertEquals(SyncPairingWindow.Closure.RATE_LIMITED, window.closed)
        val (left, _) = run(Side(), Side(), SyncPairingMethod.Code, window)
        assertEquals(SyncPairingException.Code.RATE_LIMITED, left.pairingCode())
    }

    private val keys = newIdentity() to newIdentity()

    /** A relay with its own key, committing to its own nonce towards the responder before it learns the initiator's. */
    private suspend fun intercept(seed: Long, cheatReveal: Boolean = false): Triple<SyncSasCode?, SyncSasCode?, Throwable?> = coroutineScope {
        val a = Side(keys.first)
        val b = Side(keys.second)
        val relayKey = Sha256Hex.digest("relay:$seed".toByteArray())
        val rng = Seeded(seed)
        val window = SyncPairingWindow("libreta")
        val (ia, ir) = SyncMemoryTransport.pair(a.identity.pin, relayKey)
        val (ra, rr) = SyncMemoryTransport.pair(relayKey, b.identity.pin)
        suspend fun pass(from: SyncTransport, to: SyncTransport) = to.send(from.receive()!!)
        suspend fun put(to: SyncTransport, m: SyncPairMessage) = to.send(SyncPairMessageCodec.frame(m))
        val initiator = async { runCatching { SyncPairingSession("libreta", a.installation, random = rng::bytes).pair(ia, SyncPairingMethod.Code, a.identity, "iPad", SyncPlatform.IPAD, a.screen) } }
        val responder = async { runCatching { SyncPairingSession("libreta", b.installation, window, random = rng::bytes).pair(rr, SyncPairingMethod.ShowQr, b.identity, "Mac", SyncPlatform.MAC, b.screen) } }
        runCatching {
            pass(ir, ra)
            pass(ra, ir)
            pass(ir, ra)
            ir.receive()
            val fakeA = rng.bytes(32)
            put(ra, SyncPairMessage.Commit(SyncSas.commitment(fakeA, relayKey)))
            ra.receive()
            put(ir, SyncPairMessage.Nonce(hex(rng.bytes(32))))
            ir.receive()
            put(ra, SyncPairMessage.Reveal(hex(if (cheatReveal) rng.bytes(32) else fakeA)))
            // Each side sends exactly one PAIR_CONFIRM (or an error and closes).
            // When both confirm, each then sends its real PAIR_PEER: forward at most two frames each way.
            val up = async { runCatching { repeat(2) { ra.send(ir.receive()!!) } }.onFailure { ra.close() } }
            val down = async { runCatching { repeat(2) { ir.send(ra.receive()!!) } }.onFailure { ir.close() } }
            up.await()
            down.await()
        }
        val l = initiator.await()
        val r = responder.await()
        listOf(ia, ir, ra, rr).forEach { it.close() }
        Triple(a.screen.codes.firstOrNull(), b.screen.codes.firstOrNull(), r.exceptionOrNull() ?: l.exceptionOrNull())
    }

    @Test
    fun relayWithItsOwnKeyYieldsMismatchingCodes() = runBlocking {
        val runs = 10_000
        var matches = 0
        var compared = 0
        for (seed in 0 until runs) {
            val (codeA, codeB, _) = intercept(seed.toLong())
            if (codeA == null || codeB == null) continue
            compared++
            if (codeA == codeB) matches++
        }
        assertEquals(runs, compared)
        // Expected matches: runs / 10^6 = 0.01.
        assertTrue("matches $matches", matches <= 1)
    }

    @Test
    fun aRevealThatDoesNotMatchTheCommitmentAborts() = runBlocking {
        val (_, codeB, error) = intercept(7, cheatReveal = true)
        assertNull(codeB)
        assertEquals(SyncPairingException.Code.CODE_MISMATCH, (error as? SyncPairingException)?.code)
    }

    @Test
    fun replayedOrReorderedMessagesAbort() = runBlocking {
        val b = Side()
        for (script in listOf(
            listOf(SyncPairMessage.Hello(1, "libreta", SyncPairMessage.Method.CODE, null), SyncPairMessage.Hello(1, "libreta", SyncPairMessage.Method.CODE, null)),
            listOf(SyncPairMessage.Hello(1, "libreta", SyncPairMessage.Method.CODE, null), SyncPairMessage.Commit(Sha256Hex.digest(ByteArray(0)))),
            listOf(SyncPairMessage.Peer(WireUuid.random(), "x", SyncPlatform.MAC)),
        )) {
            val window = window()
            val (ti, tr) = SyncMemoryTransport.pair(newIdentity().pin, b.identity.pin)
            coroutineScope {
                val responder = async { runCatching { SyncPairingSession("libreta", b.installation, window).pair(tr, SyncPairingMethod.ShowQr, b.identity, "Mac", SyncPlatform.MAC, b.screen) } }
                script.forEach { ti.send(SyncPairMessageCodec.frame(it)) }
                val got = ArrayList<SyncPairMessage>()
                while (true) got.add(SyncPairMessageCodec.decode((ti.receive() ?: break).body))
                assertTrue(responder.await().exceptionOrNull() is SyncPairingViolation)
                assertEquals(SyncPairMessage.Error(SyncPairMessage.Code.PROTOCOL), got.last())
            }
        }
        assertEquals(0, b.screen.prompts.get())
    }

    @Test
    fun pairOverTlsThenSessionWithoutPromptsAndForgetRequiresNewPairing() = runBlocking {
        val a = Side()
        val b = Side()
        val trustA = SyncTrustFile()
        val trustB = SyncTrustFile()
        val window = window()
        val open = java.util.concurrent.atomic.AtomicReference<SyncPairingWindow?>(window)
        val server = SyncTlsConnector(b.identity, "127.0.0.1")
        val inbox = Inbox()
        try {
            val port = server.listen(0, { SyncPairingWindow.admits(it, trustB::isTrusted, open.get()) }, { inbox.all.add(it) })
            val uri = SyncPairingUri.encode(SyncPairingPayload(app = "libreta", endpoint = SyncEndpoint("127.0.0.1", port), pin = b.identity.pin, challenge = window.challenge, expiresMillis = window.expiresMillis))
            val scanned = SyncPairingUri.decode(uri, "libreta")
            val client = SyncTlsConnector(a.identity).connect(scanned.endpoint, scanned.pin)
            coroutineScope {
                val left = async { SyncPairingSession("libreta", a.installation, nowMillis = { clock.get() }).pair(client, SyncPairingMethod.ScannedQr(scanned), a.identity, "iPad", SyncPlatform.IPAD, a.screen) }
                val right = SyncPairingSession("libreta", b.installation, window, nowMillis = { clock.get() }).pair(inbox.first(), SyncPairingMethod.ShowQr, b.identity, "Mac", SyncPlatform.MAC, b.screen)
                trustA.trust(left.await())
                trustB.trust(right)
            }
            client.close()
            inbox.all[0].close()
            open.set(null)
            assertEquals(2, a.screen.prompts.get() + b.screen.prompts.get())

            val again = SyncTlsConnector(a.identity).connect(scanned.endpoint, trustA.peers()[0].pin)
            again.send(binary("HELLO"))
            while (inbox.all.size < 2) delay(10)
            assertArrayEquals("HELLO".toByteArray(), inbox.all[1].receive()!!.body)
            assertEquals(2, a.screen.prompts.get() + b.screen.prompts.get())

            server.disconnect(a.identity.pin)
            trustB.forget(a.identity.pin)
            assertNull(runCatching { again.receive() }.getOrNull())
            // After forget the listener refuses the client. Its refusal (an alert during the TLS 1.3 handshake) may
            // overtake the client's own handshake, so connect() either throws UntrustedPeer or returns a transport
            // whose first read fails: both are a refusal.
            runCatching { SyncTlsConnector(a.identity).connect(scanned.endpoint, b.identity.pin) as SyncTlsTransport }.fold(
                { refused ->
                    runCatching { refused.send(binary("HELLO")) }
                    assertNull(runCatching { refused.receive() }.getOrNull())
                    assertFalse(refused.isAuthenticated)
                },
                { e -> assertTrue("refused with $e", e is SyncTransportException.UntrustedPeer) },
            )
            assertEquals(2, inbox.all.size)
        } finally {
            server.stopListening()
        }
    }
}
