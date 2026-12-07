package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.UnknownHostException
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger

/**
 * Finding (low, Android round 2): `UrlConnectionTransport` checked the addresses a host resolved to, then let
 * `HttpURLConnection` resolve it again on connect, so a DNS-rebinding host (public on the first answer, private on the
 * next) passed the SSRF guard on Android but not on Mac / iPad. [OkHttpTransport] connects only to the addresses it
 * checked. The resolver is injected; the "private" server is a real one on 127.0.0.1.
 */
class TransportRebindingTest {
    /** HTTP server on 127.0.0.1 answering every request with a 200 "secreto". */
    private class LocalServer : AutoCloseable {
        val socket = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        val port get() = socket.localPort
        val connections = AtomicInteger(0)
        private val clients = Collections.synchronizedList(ArrayList<Socket>())

        init {
            Thread {
                while (true) {
                    val client = runCatching { socket.accept() }.getOrNull() ?: return@Thread
                    connections.incrementAndGet()
                    clients.add(client)
                    Thread {
                        runCatching {
                            val input = client.getInputStream()
                            val seen = StringBuilder()
                            while (!seen.endsWith("\r\n\r\n")) {
                                val b = input.read()
                                if (b < 0) return@runCatching
                                seen.append(b.toChar())
                            }
                            val body = "secreto".toByteArray()
                            client.getOutputStream().apply {
                                write("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: text/plain\r\nContent-Length: ${body.size}\r\n\r\n".toByteArray())
                                write(body)
                                flush()
                            }
                            client.shutdownOutput()
                        }
                    }.apply { isDaemon = true }.start()
                }
            }.apply { isDaemon = true }.start()
        }

        override fun close() {
            runCatching { socket.close() }
            synchronized(clients) { clients.forEach { runCatching { it.close() } } }
        }
    }

    private val servers = ArrayList<LocalServer>()

    @After
    fun stop() = servers.forEach { it.close() }

    private fun serve() = LocalServer().also { servers.add(it) }

    private fun request(url: String, allowPrivate: Boolean, timeout: Double = 5.0) =
        HttpRequest(url, UserAgentKind.DEFAULT, "*/*", 1_000_000, timeout, allowPrivate)

    private fun kindOf(body: () -> Unit): HttpErrorKind? = try {
        body(); null
    } catch (e: HttpTransportException) {
        e.kind
    }

    /** Answers each name with its next scripted answer (the last one repeats) and counts the lookups per name. */
    private class ScriptedResolver(private val answers: Map<String, List<List<String>>>) : (String) -> List<InetAddress> {
        val lookups = Collections.synchronizedList(ArrayList<String>())

        override fun invoke(host: String): List<InetAddress> {
            val n = synchronized(lookups) { lookups.add(host); lookups.count { it == host } }
            val script = answers[host] ?: throw UnknownHostException(host)
            return script[minOf(n, script.size) - 1].map { InetAddress.getByAddress(host, addressBytes(it)!!) }
        }
    }

    @Test
    fun rebindingHostIsConnectedOnlyAtTheCheckedAddress() {
        val server = serve()
        // TTL-0 rebinding: a public (unroutable TEST-NET-1) address first, then the private server.
        val resolver = ScriptedResolver(mapOf("rebind.test" to listOf(listOf("192.0.2.1"), listOf("127.0.0.1"))))
        val kind = kindOf { OkHttpTransport(resolver).send(request("http://rebind.test:${server.port}/", allowPrivate = false, timeout = 1.0)) }
        assertEquals("the checked public address does not answer", HttpErrorKind.UNREACHABLE, kind)
        assertEquals("the private server was never reached", 0, server.connections.get())
        assertEquals("the host is resolved once: the connection uses the checked answer", listOf("rebind.test"), resolver.lookups.toList())
    }

    @Test
    fun hostWithAnyPrivateAddressIsBlockedWithoutConnecting() {
        val server = serve()
        val resolver = ScriptedResolver(mapOf("mixto.test" to listOf(listOf("93.184.216.34", "127.0.0.1"))))
        assertEquals(HttpErrorKind.BLOCKED, kindOf { OkHttpTransport(resolver).send(request("http://mixto.test:${server.port}/", allowPrivate = false)) })
        assertEquals(0, server.connections.get())
    }

    @Test
    fun privateNetworkHopsUseTheResolverToo() {
        val server = serve()
        val resolver = ScriptedResolver(mapOf("nas.test" to listOf(listOf("127.0.0.1"))))
        val transport = OkHttpTransport(resolver)
        val r = transport.send(request("http://nas.test:${server.port}/", allowPrivate = true))
        assertEquals(200, r.status)
        assertEquals("secreto", String(r.body))
        assertEquals("text/plain", r.mimeType)
        assertEquals(listOf(byteArrayOf(127, 0, 0, 1).toList()), transport.resolveHost("nas.test", 1.0)?.map { it.toList() })
    }

    @Test
    fun unknownHostIsUnreachableWithOrWithoutTheGuard() {
        val resolver = ScriptedResolver(emptyMap())
        for (allow in listOf(false, true)) {
            assertEquals(HttpErrorKind.UNREACHABLE, kindOf { OkHttpTransport(resolver).send(request("http://nadie.test/", allowPrivate = allow)) })
        }
        assertEquals(null, OkHttpTransport(resolver).resolveHost("nadie.test", 1.0))
    }

    @Test
    fun privateLiteralsAreBlockedBeforeResolving() {
        val resolver = ScriptedResolver(emptyMap())
        for (url in listOf("http://[::1]:9/", "http://127.0.0.1:9/", "http://0x7f.1:9/", "http://localhost:9/", "http://nas.local/")) {
            assertEquals(url, HttpErrorKind.BLOCKED, kindOf { OkHttpTransport(resolver).send(request(url, allowPrivate = false)) })
        }
        assertTrue(resolver.lookups.isEmpty())
        assertEquals(HttpErrorKind.OTHER, kindOf { OkHttpTransport(resolver).send(request("ftp://ex.test/", allowPrivate = false)) })
    }
}
