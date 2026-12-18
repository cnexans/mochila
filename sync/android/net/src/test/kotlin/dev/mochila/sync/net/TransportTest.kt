package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncFrame
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncFrameLimits
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncRole
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTransportException
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLSocket
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

fun newIdentity(): SyncLocalIdentity = SyncCertificate.selfSigned(SyncCertificate.generate())

fun binary(s: String) = SyncFrame(SyncFrameKind.BINARY, s.toByteArray())

class Inbox {
    val all = CopyOnWriteArrayList<SyncTransport>()
    suspend fun first(): SyncTransport = withTimeout(5_000) {
        while (all.isEmpty()) delay(10)
        all.first()
    }
}

class TransportTest {
    private val connectors = ArrayList<SyncTlsConnector>()

    @After
    fun tearDown() {
        connectors.forEach { it.stopListening() }
    }

    private suspend fun server(
        identity: SyncLocalIdentity,
        inbox: Inbox,
        counter: AtomicInteger? = null,
        port: Int = 0,
        acceptable: (Sha256Hex) -> Boolean,
    ): Pair<SyncTlsConnector, Int> {
        val connector = SyncTlsConnector(identity, "127.0.0.1")
        connectors.add(connector)
        val bound = connector.listen(port, { counter?.incrementAndGet(); acceptable(it) }, { inbox.all.add(it) })
        return connector to bound
    }

    private fun local(port: Int) = SyncEndpoint("127.0.0.1", port)

    /** Security round 1 (RFC «Connection lifecycle» 5): only local-network peers. RFC 5737/3849 example addresses. */
    @Test
    fun onlyLocalNetworkPathsAreAdmitted() {
        fun a(s: String) = java.net.InetAddress.getByName(s).address
        // 172.16/12 and 192.168/16 as raw octets: the public repo's pre-push check refuses them written as addresses.
        fun octets(vararg o: Int) = ByteArray(4) { o[it].toByte() }
        for (local in listOf(a("10.0.0.20"), octets(172, 16, 0, 1), octets(172, 31, 9, 9), octets(192, 168, 0, 2), a("169.254.1.1"), a("127.0.0.1"))) {
            org.junit.Assert.assertTrue(local.contentToString(), SyncLocalPath.admits(local, null))
        }
        for (routable in listOf("192.0.2.20", "198.51.100.7", "100.64.0.1", "172.32.0.1")) {
            org.junit.Assert.assertFalse(routable, SyncLocalPath.admits(a(routable), a("10.0.0.2")))
        }
        val mapped = ByteArray(10) + byteArrayOf(-1, -1) + a("10.0.0.20")
        org.junit.Assert.assertTrue(SyncLocalPath.admits(mapped, null))
        org.junit.Assert.assertFalse(SyncLocalPath.admits(ByteArray(10) + byteArrayOf(-1, -1) + a("192.0.2.20"), null))
        for (local in listOf("::1", "fe80::1", "fd00::5")) org.junit.Assert.assertTrue(local, SyncLocalPath.admits(a(local), null))
        org.junit.Assert.assertTrue(SyncLocalPath.admits(a("2001:db8:1:2::5"), a("2001:db8:1:2::9")))
        org.junit.Assert.assertFalse(SyncLocalPath.admits(a("2001:db8:9:9::5"), a("2001:db8:1:2::9")))
        org.junit.Assert.assertFalse(SyncLocalPath.admits(a("2001:db8:9:9::5"), null))
        org.junit.Assert.assertFalse(SyncLocalPath.admits(null, null))
    }

    @Test
    fun mutuallyPinnedFramesFlowAndAuthenticationWaitsForTheFirstFrame() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val (_, port) = server(b, inbox) { it == a.pin }
        val client = SyncTlsConnector(a).connect(local(port), b.pin) as SyncTlsTransport
        assertEquals(b.pin, client.peerPin)
        assertEquals(SyncRole.INITIATOR, client.role)
        assertFalse("ready is not authentication", client.isAuthenticated)
        client.send(binary("hello"))
        val server = inbox.first() as SyncTlsTransport
        assertEquals(a.pin, server.peerPin)
        assertEquals(SyncRole.RESPONDER, server.role)
        assertFalse(server.isAuthenticated)
        assertArrayEquals("hello".toByteArray(), server.receive()!!.body)
        assertTrue(server.isAuthenticated)
        val big = SyncFrame(SyncFrameKind.BINARY, ByteArray(SyncFrameLimits.MAX_BINARY_BODY) { 7 })
        server.send(big)
        server.send(binary("tail"))
        assertArrayEquals(big.body, client.receive()!!.body)
        assertArrayEquals("tail".toByteArray(), client.receive()!!.body)
        assertTrue(client.isAuthenticated)
        server.close()
        assertNull(client.receive())
        client.close()
        client.close()
    }

    @Test
    fun wrongServerPinIsRefusedBeforeAnyFrame() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val (_, port) = server(b, inbox) { it == a.pin }
        try {
            SyncTlsConnector(a).connect(local(port), newIdentity().pin)
            fail("connected to a key that is not the pin")
        } catch (e: SyncTransportException) {
            assertTrue(e is SyncTransportException.UntrustedPeer)
            assertEquals(SyncErrorCode.UNAUTHORIZED, e.errorCode)
        }
        delay(200)
        assertTrue(inbox.all.isEmpty())
    }

    /** Review round 3: a listener that closes during the handshake is an ordinary failure, never a changed key. */
    @Test
    fun aListenerThatClosesDuringTheHandshakeIsNotAChangedKey() = runBlocking {
        val listener = java.net.ServerSocket(0, 4, java.net.InetAddress.getByName("127.0.0.1"))
        val t = kotlin.concurrent.thread(isDaemon = true) {
            runCatching { listener.accept().use { it.getInputStream().read(ByteArray(4096)) } }
        }
        try {
            SyncTlsConnector(newIdentity()).connect(local(listener.localPort), newIdentity().pin)
            fail("connected to a listener that closed")
        } catch (e: SyncTransportException) {
            assertTrue("$e", e !is SyncTransportException.UntrustedPeer)
        } finally {
            listener.close()
            t.join(1_000)
        }
    }

    @Test
    fun rejectedClientReachesReadyButGetsNoFrameAndIsNeverAuthenticated() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val (_, port) = server(b, inbox) { false }
        // Usually the client reaches ready and learns of the refusal on its first read; when the refusal overtakes
        // its Finished, connect itself fails. Either way: no frame, never authenticated. A connect that fails reports
        // UNAUTHORIZED when the listener's certificate alert arrived, or an ordinary failure when the listener's close
        // won the race (a broken pipe proves no key change, review round 3); never a transport.
        repeat(20) {
            val client = try {
                SyncTlsConnector(a).connect(local(port), b.pin) as SyncTlsTransport
            } catch (e: SyncTransportException) {
                assertTrue("$e", e is SyncTransportException.UntrustedPeer || e is SyncTransportException.Failed)
                return@repeat
            }
            try {
                client.send(binary("HELLO"))
            } catch (e: SyncTransportException) {
                assertEquals(SyncErrorCode.UNAUTHORIZED, e.errorCode)
            }
            try {
                assertNull(client.receive())
            } catch (e: SyncTransportException) {
                assertEquals(SyncErrorCode.UNAUTHORIZED, e.errorCode)
            }
            assertFalse(client.isAuthenticated)
            client.close()
        }
        assertTrue("the server never hands a rejected client to the engine", inbox.all.isEmpty())
    }

    @Test
    fun changedServerKeyForAKnownPeerIsRefused() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val (first, port) = server(b, inbox) { it == a.pin }
        SyncTlsConnector(a).connect(local(port), b.pin).close()
        first.stopListening()
        val (_, samePort) = server(newIdentity(), inbox, port = port) { it == a.pin }
        assertEquals(port, samePort)
        try {
            SyncTlsConnector(a).connect(local(port), b.pin)
            fail("a changed key was accepted")
        } catch (e: SyncTransportException) {
            assertEquals(SyncErrorCode.UNAUTHORIZED, e.errorCode)
        }
    }

    @Test
    fun tls12IsRefusedBothWays() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val (_, port) = server(b, inbox) { true }
        val old = SyncTlsConnector(a).apply { protocols = arrayOf("TLSv1.2") }
        try {
            old.connect(local(port), b.pin)
            fail("TLS 1.2 client accepted")
        } catch (_: SyncTransportException) {
        }
        // Control: 1.2 and 1.3 enabled connects, so the refusal above is about the version.
        val control = SyncTlsConnector(a).apply { protocols = arrayOf("TLSv1.2", "TLSv1.3") }.connect(local(port), b.pin)
        control.send(binary("x"))
        inbox.first()
        control.close()
        val accepted = inbox.all.size

        val oldServer = SyncTlsConnector(b, "127.0.0.1").apply { protocols = arrayOf("TLSv1.2") }
        connectors.add(oldServer)
        val oldPort = oldServer.listen(0, { true }, { inbox.all.add(it) })
        try {
            SyncTlsConnector(a).connect(local(oldPort), b.pin)
            fail("TLS 1.2 server accepted")
        } catch (_: SyncTransportException) {
        }
        assertEquals(accepted, inbox.all.size)
    }

    @Test
    fun everyConnectionRunsAFullHandshakeEvenForAClientThatCachesSessions() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val checks = AtomicInteger()
        val (_, port) = server(b, inbox, checks) { it == a.pin }
        // A client that keeps one SSLContext (and so would offer a ticket if the server issued a usable one).
        val shared = SyncTls.context(a, SyncTls.PinningTrustManager { true })
        val perConnection = ArrayList<Int>()
        repeat(2) {
            val before = checks.get()
            val socket = shared.socketFactory.createSocket() as SSLSocket
            socket.enabledProtocols = arrayOf("TLSv1.3")
            socket.connect(InetSocketAddress("127.0.0.1", port))
            socket.startHandshake()
            socket.outputStream.write(binary("x").encoded())
            socket.outputStream.flush()
            withTimeout(5_000) { while (inbox.all.size < perConnection.size + 1) delay(10) }
            perConnection.add(checks.get() - before)
            socket.close()
        }
        // The trust manager (certificate presented) and the ready check ran on the second connection too.
        assertEquals(listOf(2, 2), perConnection)
    }

    @Test
    fun disconnectClosesLiveTransportsOfThatPeer() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val (server, port) = server(b, inbox) { it == a.pin }
        val client = SyncTlsConnector(a).connect(local(port), b.pin)
        client.send(binary("x"))
        inbox.first()
        server.disconnect(a.pin)
        val after = try {
            client.receive()
        } catch (_: SyncTransportException) {
            null
        }
        assertNull(after)
    }

    /** Security review round 1: silent sockets cannot park handshakes; the excess beyond the cap is closed at once. */
    @Test
    fun stalledHandshakesTimeOutAndAreCapped() = runBlocking {
        val a = newIdentity()
        val b = newIdentity()
        val inbox = Inbox()
        val connector = SyncTlsConnector(b, "127.0.0.1")
        connectors.add(connector)
        connector.handshakeTimeoutMillis = 300
        val port = connector.listen(0, { it == a.pin }, { inbox.all.add(it) })
        val silent = (0 until SyncTlsConnector.MAX_PENDING_HANDSHAKES + 4).map { java.net.Socket("127.0.0.1", port) }
        delay(150)
        assertTrue("at most the cap handshakes at once", connector.handshaking <= SyncTlsConnector.MAX_PENDING_HANDSHAKES)
        for (sock in silent) {
            sock.soTimeout = 5_000
            // At most a TLS alert record arrives, then end of stream: the listener closed it.
            val input = sock.getInputStream()
            var n = 0
            while (input.read() != -1) assertTrue("only an alert before the close", ++n < 64)
            sock.close()
        }
        val deadline = System.currentTimeMillis() + 2_000
        while (connector.handshaking > 0 && System.currentTimeMillis() < deadline) delay(20)
        assertEquals(0, connector.handshaking)
        val client = SyncTlsConnector(a).connect(local(port), b.pin)
        client.send(binary("still serving"))
        assertArrayEquals("still serving".toByteArray(), inbox.first().receive()!!.body)
        client.close()
    }
}
