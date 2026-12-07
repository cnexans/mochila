package dev.lienzo.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lienzo.core.HttpErrorKind
import dev.lienzo.core.HttpRequest
import dev.lienzo.core.HttpTransportException
import dev.lienzo.core.OkHttpTransport
import dev.lienzo.core.UserAgentKind
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.UnknownHostException
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.GZIPOutputStream

/**
 * The link-preview network transport on Android's own TLS / cleartext stack (OkHttp's Android platform, the app's
 * `usesCleartextTraffic`), against a server inside the emulator on 127.0.0.1. No outside network: names resolve
 * through an injected resolver. Pins the DNS-rebinding guard (round 2): a host whose first answer is public and the
 * next one private is connected only at the address that was checked, as on Mac / iPad.
 */
@RunWith(AndroidJUnit4::class)
class NetworkTransportTest {
    private class LocalServer(private val response: ByteArray) : AutoCloseable {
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
                            client.getOutputStream().apply { write(response); flush() }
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

    private fun serve(headers: String, body: ByteArray): LocalServer {
        val out = ByteArrayOutputStream()
        out.write("HTTP/1.1 200 OK\r\nConnection: close\r\n${headers}Content-Length: ${body.size}\r\n\r\n".toByteArray())
        out.write(body)
        return LocalServer(out.toByteArray()).also { servers.add(it) }
    }

    /** Each name gets its next scripted answer (the last one repeats); every lookup is logged. */
    private class ScriptedResolver(private val answers: Map<String, List<String>>) : (String) -> List<InetAddress> {
        val lookups = Collections.synchronizedList(ArrayList<String>())

        override fun invoke(host: String): List<InetAddress> {
            val n = synchronized(lookups) { lookups.add(host); lookups.count { it == host } }
            val script = answers[host] ?: throw UnknownHostException(host)
            return listOf(InetAddress.getByName(script[minOf(n, script.size) - 1]))
        }
    }

    private fun request(url: String, allowPrivate: Boolean, timeout: Double = 5.0) =
        HttpRequest(url, UserAgentKind.DEFAULT, "*/*", 1_000_000, timeout, allowPrivate)

    private fun kindOf(body: () -> Unit): HttpErrorKind? = try {
        body(); null
    } catch (e: HttpTransportException) {
        e.kind
    }

    @Test
    fun plainHttpOnThePrivateNetworkIsReadAndInflated() {
        val html = "<title>NAS</title>".repeat(30).toByteArray()
        val gzipped = ByteArrayOutputStream().also { o -> GZIPOutputStream(o).use { it.write(html) } }.toByteArray()
        val server = serve("Content-Type: text/html; charset=utf-8\r\nContent-Encoding: gzip\r\n", gzipped)
        val r = OkHttpTransport(ScriptedResolver(mapOf("nas.test" to listOf("127.0.0.1"))))
            .send(request("http://nas.test:${server.port}/", allowPrivate = true))
        assertEquals(200, r.status)
        assertEquals("text/html", r.mimeType)
        assertArrayEquals(html, r.body)
    }

    @Test
    fun rebindingHostNeverReachesThePrivateServer() {
        val server = serve("Content-Type: text/plain\r\n", "secreto".toByteArray())
        // Public (unroutable TEST-NET-1) on the first answer, the private server on the next.
        val resolver = ScriptedResolver(mapOf("rebind.test" to listOf("192.0.2.1", "127.0.0.1")))
        val kind = kindOf { OkHttpTransport(resolver).send(request("http://rebind.test:${server.port}/", allowPrivate = false, timeout = 1.0)) }
        assertEquals(HttpErrorKind.UNREACHABLE, kind)
        assertEquals(0, server.connections.get())
        assertEquals(listOf("rebind.test"), resolver.lookups.toList())
    }

    @Test
    fun privateAnswerIsBlockedWithoutConnecting() {
        val server = serve("Content-Type: text/plain\r\n", "secreto".toByteArray())
        val resolver = ScriptedResolver(mapOf("intranet.test" to listOf("127.0.0.1")))
        assertEquals(HttpErrorKind.BLOCKED, kindOf { OkHttpTransport(resolver).send(request("http://intranet.test:${server.port}/", allowPrivate = false)) })
        assertEquals(HttpErrorKind.BLOCKED, kindOf { OkHttpTransport(resolver).send(request("http://127.0.0.1:${server.port}/", allowPrivate = false)) })
        assertEquals(0, server.connections.get())
    }
}
