package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.atomic.AtomicInteger
import java.util.zip.DeflaterOutputStream
import java.util.zip.GZIPOutputStream

/**
 * Review round 5 (Kotlin core): link-preview transport safety (compressed bodies, private networks, timeouts) and the
 * whole-preview deadline. Mirrors Swift `ReviewRound5CoreTests`; the shared behavior is pinned by
 * `conformance/scenarios/s16_review_round5.json`.
 */
class ReviewRound5Test {
    /** One-route HTTP server on 127.0.0.1: every connection gets [response], or nothing when [stall]. */
    private class LocalServer(private val response: ByteArray, private val stall: Boolean = false) : AutoCloseable {
        val socket = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        val port get() = socket.localPort
        val connections = AtomicInteger(0)
        private val clients = ArrayList<Socket>()

        init {
            Thread {
                while (true) {
                    val client = runCatching { socket.accept() }.getOrNull() ?: return@Thread
                    connections.incrementAndGet()
                    synchronized(clients) { clients.add(client) }
                    Thread { handle(client) }.apply { isDaemon = true }.start()
                }
            }.apply { isDaemon = true }.start()
        }

        private fun handle(client: Socket) = runCatching {
            val input = client.getInputStream()
            val seen = StringBuilder()
            while (!seen.endsWith("\r\n\r\n")) {
                val b = input.read()
                if (b < 0) return@runCatching
                seen.append(b.toChar())
            }
            if (stall) return@runCatching
            client.getOutputStream().apply { write(response); flush() }
            client.shutdownOutput()
        }

        override fun close() {
            runCatching { socket.close() }
            synchronized(clients) { clients.forEach { runCatching { it.close() } } }
        }

        companion object {
            fun response(headers: Map<String, String>, body: ByteArray, chunked: Boolean = false): ByteArray {
                val out = ByteArrayOutputStream()
                val head = StringBuilder("HTTP/1.1 200 OK\r\nConnection: close\r\n")
                for ((k, v) in headers) head.append("$k: $v\r\n")
                if (chunked) {
                    head.append("Transfer-Encoding: chunked\r\n\r\n")
                    out.write(head.toString().toByteArray())
                    var offset = 0
                    while (offset < body.size) {
                        val n = minOf(16_384, body.size - offset)
                        out.write("${n.toString(16)}\r\n".toByteArray())
                        out.write(body, offset, n)
                        out.write("\r\n".toByteArray())
                        offset += n
                    }
                    out.write("0\r\n\r\n".toByteArray())
                } else {
                    head.append("Content-Length: ${body.size}\r\n\r\n")
                    out.write(head.toString().toByteArray())
                    out.write(body)
                }
                return out.toByteArray()
            }
        }
    }

    private val servers = ArrayList<LocalServer>()

    @After
    fun stop() = servers.forEach { it.close() }

    private fun serve(response: ByteArray, stall: Boolean = false) = LocalServer(response, stall).also { servers.add(it) }

    private fun request(url: String, timeout: Double = 5.0, allowPrivate: Boolean = true) =
        HttpRequest(url, UserAgentKind.DEFAULT, "*/*", 1_000_000, timeout, allowPrivate)

    private fun kindOf(body: () -> Unit): HttpErrorKind? = try {
        body(); null
    } catch (e: HttpTransportException) {
        e.kind
    }

    private fun deflate(data: ByteArray): ByteArray = ByteArrayOutputStream().also { o -> DeflaterOutputStream(o).use { it.write(data) } }.toByteArray()
    private fun gzip(data: ByteArray): ByteArray = ByteArrayOutputStream().also { o -> GZIPOutputStream(o).use { it.write(data) } }.toByteArray()

    /** Finding: a gzip bomb was inflated whole. A compressed body that could inflate past `maxBytes` is refused. */
    @Test
    fun compressedBodyThatCouldInflatePastTheCapIsRefused() {
        val bomb = deflate(ByteArray(64 * 1024 * 1024))
        assertTrue(bomb.size > 1_000_000 / 1032)
        val server = serve(LocalServer.response(mapOf("Content-Type" to "text/html", "Content-Encoding" to "deflate"), bomb))
        try {
            OkHttpTransport().send(request("http://127.0.0.1:${server.port}/bomba"))
            fail("a compressed body larger than maxBytes / 1032 must be refused")
        } catch (e: HttpTransportException) {
            assertTrue(e.message, e.message!!.contains("compressed response refused"))
        }
        val chunked = serve(LocalServer.response(mapOf("Content-Encoding" to "gzip"), gzip(ByteArray(40_000) { 1 }), chunked = true))
        assertEquals(HttpErrorKind.OTHER, kindOf { OkHttpTransport().send(request("http://127.0.0.1:${chunked.port}/x")) })
    }

    @Test
    fun smallCompressedBodiesAreInflated() {
        val html = "<p>hola</p>".repeat(40).toByteArray()
        for ((encoding, body) in listOf("gzip" to gzip(html), "deflate" to deflate(html))) {
            assertTrue(body.size <= 1_000_000 / 1032)
            val server = serve(LocalServer.response(mapOf("Content-Type" to "text/html", "Content-Encoding" to encoding), body))
            val r = OkHttpTransport().send(request("http://127.0.0.1:${server.port}/pequeno"))
            assertEquals(200, r.status)
            assertArrayEquals(encoding, html, r.body)
        }
        assertFalse(OkHttpTransport.isSafeEncoding("br", "5", 1_000_000))
        assertTrue(OkHttpTransport.isSafeEncoding("", null, 10))
    }

    /** Finding: no SSRF guard. A private address the request may not reach is refused without connecting. */
    @Test
    fun privateAddressIsBlockedWithoutConnecting() {
        val server = serve(LocalServer.response(emptyMap(), "secreto".toByteArray()))
        assertEquals(HttpErrorKind.BLOCKED, kindOf { OkHttpTransport().send(request("http://127.0.0.1:${server.port}/", allowPrivate = false)) })
        assertEquals(HttpErrorKind.BLOCKED, kindOf { OkHttpTransport().send(request("http://localhost:${server.port}/", allowPrivate = false)) })
        assertEquals(0, server.connections.get())
        val r = OkHttpTransport().send(request("http://127.0.0.1:${server.port}/"))
        assertEquals("secreto", String(r.body))
    }

    @Test
    fun previewOfPublicPageNeverRequestsPrivateAddresses() {
        val log = ArrayList<HttpRequest>()
        val pages = mapOf(
            "https://pub.test/" to HttpResponse(200, mapOf("content-type" to "text/html"), """
                <html><head><meta property="og:title" content="Pública"><meta property="og:image" content="http://192.168.1.1/admin.png">
                <link rel="icon" href="http://localhost:631/icon.png"></head></html>
            """.trimIndent().toByteArray(), false),
            "https://pub.test/salto" to HttpResponse(302, mapOf("location" to "http://10.0.0.2/interno"), ByteArray(0), false),
        )
        val previewer = LinkPreviewer(transport = { r ->
            synchronized(log) { log.add(r) }
            pages[r.url] ?: HttpResponse(404, emptyMap(), ByteArray(0), false)
        })
        assertEquals("Pública", previewer.previewBlocking("https://pub.test/")?.title)
        previewer.previewBlocking("https://pub.test/salto")
        val hosts = log.mapNotNull { URLTools.host(it.url) }
        assertFalse(hosts.toString(), hosts.any { NetworkAddress.isPrivateHost(it) })
        assertTrue(log.none { it.allowPrivateNetwork })
    }

    /** Finding: an unreachable host took 24 s. Connection failures are `UNREACHABLE` and the origin is not asked again. */
    @Test
    fun refusedConnectionIsUnreachableAndNotRetried() {
        val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        assertEquals(HttpErrorKind.UNREACHABLE, kindOf { OkHttpTransport().send(request("http://127.0.0.1:$port/")) })
        val count = AtomicInteger(0)
        val p = LinkPreviewer(transport = { count.incrementAndGet(); throw HttpTransportException("cannot connect", HttpErrorKind.UNREACHABLE) })
            .previewBlocking("https://caido.test/notas/plan-anual")
        assertEquals(LinkPreviewSource.DERIVED, p?.source)
        assertEquals("Plan anual · caido.test", p?.title)
        assertEquals(1, count.get())
    }

    @Test
    fun stalledResponseIsTimeout() {
        val server = serve(ByteArray(0), stall = true)
        val started = System.nanoTime()
        assertEquals(HttpErrorKind.TIMEOUT, kindOf { OkHttpTransport().send(request("http://127.0.0.1:${server.port}/", timeout = 1.0)) })
        assertTrue((System.nanoTime() - started) / 1e9 < 3)
    }

    /** The whole preview has a budget: no request starts past it, and the last ones only get what is left. */
    @Test
    fun previewDeadlineBoundsEveryRequest() {
        val timeouts = ArrayList<Double>()
        val transport = HttpTransport { r ->
            synchronized(timeouts) { timeouts.add(r.timeout) }
            Thread.sleep((minOf(r.timeout, 0.4) * 1000).toLong())
            if (r.url == "https://lento.test/") {
                HttpResponse(200, mapOf("content-type" to "text/html"), """
                    <html><head><meta property="og:title" content="Lento"><meta property="og:image" content="https://lento.test/1.png">
                    <meta name="twitter:image" content="https://lento.test/2.png"><link rel="image_src" href="https://lento.test/3.png">
                    <link rel="icon" href="https://lento.test/a.png"><link rel="apple-touch-icon" href="https://lento.test/b.png"></head></html>
                """.trimIndent().toByteArray(), false)
            } else {
                throw HttpTransportException("timed out", HttpErrorKind.TIMEOUT)
            }
        }
        val started = System.nanoTime()
        val p = LinkPreviewer(transport = transport, totalTimeout = 1.0).previewBlocking("https://lento.test/")
        assertEquals("Lento", p?.title)
        assertTrue((System.nanoTime() - started) / 1e9 < 1.6)
        assertTrue(timeouts.size < 5)
        assertTrue(timeouts.all { it <= 1.0 + 1e-9 })
    }
}
