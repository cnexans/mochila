package dev.lienzo.core

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Call
import okhttp3.Connection
import okhttp3.CookieJar
import okhttp3.Dns
import okhttp3.EventListener
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

// MARK: - Requests and responses (port of HTTPTransport.swift)

/**
 * Which User-Agent a request sends ([LinkPreviewer]): the honest default, or a desktop browser's for the one retry
 * after a bot-blocked or failed page load. Recorded fixtures match on it.
 */
enum class UserAgentKind(override val raw: String) : RawEnum {
    DEFAULT("default"), BROWSER("browser");

    /** `User-Agent` header value. */
    val header: String get() = if (this == DEFAULT) LinkPreviewer.USER_AGENT else LinkPreviewer.BROWSER_USER_AGENT

    companion object {
        fun from(raw: String?): UserAgentKind? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * One GET request made by the link previewer. Transports never follow redirects: the previewer does (so every hop is
 * visible to fixtures and identical on every platform).
 */
data class HttpRequest(
    /** Absolute http(s) URL, exactly as requested (fixtures match it verbatim). */
    val url: String,
    val userAgent: UserAgentKind = UserAgentKind.DEFAULT,
    /** `Accept` header value. */
    val accept: String = LinkPreviewer.ACCEPT_HTML,
    /** Body bytes kept at most; longer bodies are cut and flagged `truncated`. */
    val maxBytes: Int,
    /** Whole-request timeout in seconds. */
    val timeout: Double,
    /**
     * False when the host must not resolve to a private network address ([NetworkAddress.isPrivate]): network transports
     * check the addresses the host resolves to and fail with `BLOCKED` (the previewer sets it to false unless the user's
     * own URL is on a private network).
     */
    val allowPrivateNetwork: Boolean = true,
) {
    /** Request headers (besides `Host`): User-Agent, Accept, Accept-Language. */
    val headers: Map<String, String>
        get() = mapOf("User-Agent" to userAgent.header, "Accept" to accept, "Accept-Language" to LinkPreviewer.ACCEPT_LANGUAGE)
}

/** Response of one hop (no redirect following). Header names are lowercased. */
class HttpResponse(
    val status: Int,
    headers: Map<String, String> = emptyMap(),
    /** Body, at most `maxBytes` of the request. */
    val body: ByteArray = ByteArray(0),
    /** True when the body was longer than `maxBytes` (and was cut). */
    val truncated: Boolean = false,
) {
    val headers: Map<String, String> = LinkedHashMap<String, String>().also { m ->
        for ((k, v) in headers) m.putIfAbsent(k.lowercase(), v)
    }

    fun header(name: String): String? = headers[name.lowercase()]

    /** Mime type of `Content-Type` (lowercased, parameters dropped), null when absent. */
    val mimeType: String?
        get() {
            val ct = header("content-type") ?: return null
            val mime = swiftLowercase((swiftSplit(ct, maxSplits = 1) { it == ';' }.firstOrNull() ?: "").trimSwiftWhitespace())
            return mime.ifEmpty { null }
        }

    /** `charset` parameter of `Content-Type` (lowercased, quotes removed). */
    val charset: String? get() = header("content-type")?.let { HtmlCharset.charsetParameter(it) }
}

/** What went wrong in a transport ([HttpTransportException.kind]); same values as Swift `HTTPTransportError.Kind`. */
enum class HttpErrorKind(override val raw: String) : RawEnum {
    /** Anything else (TLS, a reset connection, a missing fixture…). */
    OTHER("other"),
    /**
     * No connection could be made: DNS failure, connection refused, no route, connect timeout. The previewer asks that
     * origin nothing more (no browser retry, no favicon).
     */
    UNREACHABLE("unreachable"),
    /** Connected, but no complete answer in time (or the preview's deadline passed). */
    TIMEOUT("timeout"),
    /** A private network address the request was not allowed to reach ([HttpRequest.allowPrivateNetwork]). */
    BLOCKED("blocked");

    companion object {
        fun from(raw: String?): HttpErrorKind? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * Error of a transport (network failure, timeout, missing fixture). The previewer treats every error as a failed hop;
 * [kind] tells it which ones are not worth a retry.
 */
class HttpTransportException(message: String, val kind: HttpErrorKind = HttpErrorKind.OTHER) : IOException(message)

/**
 * Performs one HTTP GET without following redirects (blocking; the previewer calls it off the main thread). Injected
 * into [LinkPreviewer] so tests replay recorded responses ([FixtureTransport]) instead of reaching the network.
 */
fun interface HttpTransport {
    @Throws(HttpTransportException::class)
    fun send(request: HttpRequest): HttpResponse

    /**
     * Addresses (4 or 16 bytes) [host] resolves to, within `timeout` seconds; null when unknown. The previewer asks it
     * once per preview, for the host of the user's own URL: when one of its addresses is private (an intranet or
     * Tailscale name), the whole preview may reach the private network. Port of Swift `HTTPTransport.resolveHost`.
     */
    fun resolveHost(host: String, timeout: Double): List<ByteArray>? = null
}

/** Bytes of a dotted-quad IPv4 (`192.168.1.10`, decimal parts only) or an IPv6 literal; null otherwise. */
internal fun addressBytes(text: String): ByteArray? {
    var t = text
    if (t.startsWith("[") && t.endsWith("]")) t = t.substring(1, t.length - 1)
    t.indexOf('%').takeIf { it >= 0 }?.let { t = t.substring(0, it) }
    if (t.contains(':')) return NetworkAddress.parseIPv6(t)
    val parts = t.split('.').filter { it.isNotEmpty() }
    if (parts.size != 4) return null
    val bytes = parts.map { p -> if (p.length in 1..3 && p.all { it in '0'..'9' }) p.toInt().takeIf { it <= 255 } else null }
    if (bytes.any { it == null }) return null
    return ByteArray(4) { bytes[it]!!.toByte() }
}

// MARK: - Network

/**
 * The real network (Android and the JVM): one OkHttp call per hop, redirects returned (not followed), no cookies, no
 * cache, no retries, body cut at `maxBytes`.
 *
 * The whole hop is bounded by `timeout`: OkHttp's call timeout spans it from the DNS lookup to the last body byte, and
 * the connect timeout is what is left of it. Failures before a connection is made (unknown host, refused, no route,
 * connect or TLS-handshake timeout) are `UNREACHABLE`; running out of time after it is `TIMEOUT`.
 *
 * With `allowPrivateNetwork == false` private literals are refused, the host is resolved first (any private address →
 * `BLOCKED`, none → `UNREACHABLE`), and the call may connect only to the addresses that were checked: its [Dns]
 * answers the host with that list instead of resolving it again, so a DNS answer that changes in between (rebinding:
 * public first, private next) never reaches a private server. Swift `URLSessionTransport` gives the same guarantee by
 * checking the address it connected to.
 *
 * [resolver] answers DNS for every hop and for [resolveHost] (`InetAddress.getAllByName` by default; it throws
 * `UnknownHostException` for a name that does not resolve); tests inject one.
 */
class OkHttpTransport(
    private val resolver: (String) -> List<InetAddress> = { host -> InetAddress.getAllByName(host).toList() },
) : HttpTransport {
    /** Resolver of hops that may reach the private network: one instance, so OkHttp may reuse their connections. */
    private val dns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> = resolver(hostname)
    }

    /** [resolver] on a daemon thread, given up after `timeout` (the lookup finishes in the background). */
    override fun resolveHost(host: String, timeout: Double): List<ByteArray>? {
        val result = CompletableFuture<List<ByteArray>?>()
        val t = Thread({
            result.complete(runCatching { resolver(host).map { it.address } }.getOrNull())
        }, "lienzo-resolve")
        t.isDaemon = true
        t.start()
        return try {
            result.get(maxOf(1L, (timeout * 1000).toLong()), TimeUnit.MILLISECONDS)
        } catch (e: Exception) {
            null
        }
    }

    override fun send(request: HttpRequest): HttpResponse {
        val url = request.url.toHttpUrlOrNull() ?: throw HttpTransportException("unsupported URL: ${request.url}")
        val timeoutMs = (maxOf(0.1, request.timeout) * 1000).toLong()
        val deadline = System.nanoTime() + timeoutMs * 1_000_000
        fun remainingMs(): Long = (deadline - System.nanoTime()) / 1_000_000
        val vetted = if (request.allowPrivateNetwork) null else checkResolvedAddresses(url.host)
        if (remainingMs() <= 0) throw HttpTransportException("timed out after ${request.timeout.toInt()} s", HttpErrorKind.UNREACHABLE)
        val connected = AtomicBoolean(false)
        val left = maxOf(1L, remainingMs())
        val client = BASE.newBuilder()
            .dns(if (vetted == null) dns else PinnedDns(url.host, vetted, dns))
            .callTimeout(left, TimeUnit.MILLISECONDS)
            .connectTimeout(left, TimeUnit.MILLISECONDS)
            .readTimeout(left, TimeUnit.MILLISECONDS)
            .writeTimeout(left, TimeUnit.MILLISECONDS)
            .eventListener(object : EventListener() {
                override fun connectionAcquired(call: Call, connection: Connection) = connected.set(true)
            })
            .build()
        val builder = Request.Builder().url(url).get()
        for ((k, v) in request.headers) builder.header(k, v)
        // No transparent decompression (OkHttp asks for gzip when no Accept-Encoding is set): a small body can inflate
        // into gigabytes. Servers that compress anyway are handled below, like URLSessionTransport.
        builder.header("Accept-Encoding", "identity")
        try {
            client.newCall(builder.build()).execute().use { r ->
                val status = r.code
                val headers = LinkedHashMap<String, String>()
                // The last value of a repeated header wins (as `HttpURLConnection.getHeaderField`).
                for ((k, v) in r.headers) headers[k.lowercase()] = v
                var body = ByteArray(0)
                var truncated = false
                // Redirect bodies are not needed.
                if (status !in 300..399) {
                    val encoding = swiftLowercase((r.header("Content-Encoding") ?: "").trimSwiftWhitespace())
                    if (!isSafeEncoding(encoding, r.header("Content-Length"), request.maxBytes)) {
                        throw HttpTransportException("compressed response refused (${r.header("Content-Encoding")})")
                    }
                    val raw: InputStream? = r.body?.byteStream()
                    val stream = when (encoding) {
                        "gzip", "x-gzip" -> raw?.let { java.util.zip.GZIPInputStream(it) }
                        "deflate" -> raw?.let { inflating(it) }
                        else -> raw
                    }
                    if (stream != null) {
                        stream.use { input ->
                            val out = ByteArrayOutputStream()
                            val buf = ByteArray(65_536)
                            while (true) {
                                if (System.nanoTime() > deadline) throw HttpTransportException("timed out after ${request.timeout.toInt()} s", HttpErrorKind.TIMEOUT)
                                val n = input.read(buf)
                                if (n < 0) break
                                val room = request.maxBytes - out.size()
                                if (n > room) {
                                    out.write(buf, 0, maxOf(0, room))
                                    truncated = true
                                    break
                                }
                                out.write(buf, 0, n)
                            }
                            body = out.toByteArray()
                        }
                    }
                }
                return HttpResponse(status, headers, body, truncated)
            }
        } catch (e: HttpTransportException) {
            throw e
        } catch (e: Exception) {
            throw failure(e, connected.get(), deadline, url.host, request.timeout)
        }
    }

    /**
     * Answers [host] with the addresses [checkResolvedAddresses] vetted, never resolving it again; any other name (a
     * proxy's) goes to [fallback]. A new instance per call, so OkHttp never shares its connections with other calls.
     */
    private class PinnedDns(private val host: String, private val addresses: List<InetAddress>, private val fallback: Dns) : Dns {
        override fun lookup(hostname: String): List<InetAddress> =
            if (hostname.equals(host, ignoreCase = true)) addresses else fallback.lookup(hostname)
    }

    /**
     * Resolves [host] (a canonical URL host: IPv6 literals without brackets) and returns its addresses; throws
     * `BLOCKED` when one is private, `UNREACHABLE` when it does not resolve.
     */
    internal fun checkResolvedAddresses(host: String): List<InetAddress> {
        if (NetworkAddress.isPrivateHost(if (host.contains(':')) "[$host]" else host)) {
            throw HttpTransportException("private network address refused: $host", HttpErrorKind.BLOCKED)
        }
        val addresses = try {
            resolver(host)
        } catch (e: java.net.UnknownHostException) {
            throw HttpTransportException("cannot resolve $host", HttpErrorKind.UNREACHABLE)
        }
        if (addresses.isEmpty()) throw HttpTransportException("cannot resolve $host", HttpErrorKind.UNREACHABLE)
        if (addresses.any { NetworkAddress.isPrivate(it.address) }) {
            throw HttpTransportException("$host resolves to a private network address", HttpErrorKind.BLOCKED)
        }
        return addresses
    }

    companion object {
        /** Shared settings (and connection pool, dispatcher) of every call: nothing followed, cached, stored or retried. */
        private val BASE: OkHttpClient = OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .retryOnConnectionFailure(false)
            .cache(null)
            .cookieJar(CookieJar.NO_COOKIES)
            .build()

        /** [HttpTransportException] for a failed call: what failed before a connection was made is `UNREACHABLE`. */
        private fun failure(e: Exception, connected: Boolean, deadline: Long, host: String, timeout: Double): HttpTransportException {
            val late = System.nanoTime() >= deadline
            val timedOut = "timed out after ${timeout.toInt()} s"
            if (!connected) return when (e) {
                is java.net.UnknownHostException -> HttpTransportException("cannot resolve $host", HttpErrorKind.UNREACHABLE)
                is java.net.ConnectException -> HttpTransportException(e.message ?: "connection refused", HttpErrorKind.UNREACHABLE)
                is java.net.NoRouteToHostException -> HttpTransportException(e.message ?: "no route to host", HttpErrorKind.UNREACHABLE)
                // The connect timeout, or the call's deadline before any connection.
                is java.io.InterruptedIOException -> HttpTransportException(timedOut, HttpErrorKind.UNREACHABLE)
                else -> if (late) HttpTransportException(timedOut, HttpErrorKind.UNREACHABLE) else HttpTransportException(e.message ?: e.javaClass.simpleName)
            }
            if (e is java.io.InterruptedIOException || late) return HttpTransportException(timedOut, HttpErrorKind.TIMEOUT)
            return HttpTransportException(e.message ?: e.javaClass.simpleName)
        }

        /**
         * A body with this `Content-Encoding` may be read: none / `identity`, or `gzip` / `x-gzip` / `deflate` with a
         * `Content-Length` of at most `maxBytes / 1032` (the most DEFLATE can expand is about 1032:1, so it never
         * inflates past `maxBytes`). Same rule as Swift `URLSessionTransport.isSafeEncoding`.
         */
        fun isSafeEncoding(encoding: String, contentLength: String?, maxBytes: Int): Boolean {
            if (encoding.isEmpty() || encoding == "identity") return true
            if (encoding !in setOf("gzip", "x-gzip", "deflate")) return false
            val length = contentLength?.trimSwiftWhitespace()?.toLongOrNull() ?: return false
            return length <= maxBytes / 1032
        }

        /** HTTP `deflate`: zlib-wrapped as the RFC says, or raw DEFLATE as some servers send it. */
        private fun inflating(input: InputStream): InputStream {
            val buffered = java.io.BufferedInputStream(input)
            buffered.mark(2)
            val b0 = buffered.read()
            val b1 = buffered.read()
            buffered.reset()
            val zlib = b0 >= 0 && b1 >= 0 && (b0 and 0x0F) == 8 && ((b0 shl 8) or b1) % 31 == 0
            return java.util.zip.InflaterInputStream(buffered, java.util.zip.Inflater(!zlib))
        }
    }
}

// MARK: - Fixtures

/**
 * Replays recorded HTTP exchanges from a directory (`conformance/http/<case>/`):
 *
 * ```
 * exchanges.json   {"description", "exchanges": [{"url", "ua"?, "status", "headers"?, "body"?, "error"?, "errorKind"?}]}
 * <body files>     raw response bodies named by "body"
 * ```
 * A request matches the first exchange with the same `url` (verbatim) whose `ua` is absent or equal to the request's
 * [UserAgentKind]. An exchange with `error` fails like a network error; a request with no matching exchange fails too
 * ("no fixture"). Bodies are cut at `maxBytes` exactly as the network transport cuts them. Every request is logged
 * ([requests]) so tests can pin the order of hops.
 */
class FixtureTransport(val directory: File) : HttpTransport {
    data class Exchange(
        val url: String,
        val ua: UserAgentKind?,
        val status: Int?,
        val headers: Map<String, String>?,
        val body: String?,
        val error: String?,
        /** [HttpErrorKind] of [error] (default `OTHER`). */
        val errorKind: HttpErrorKind? = null,
    )

    val exchanges: List<Exchange>
    /** What host names resolve to (`"hosts": {"nas.example.com": ["192.168.1.10"]}`, names lowercased). */
    val hosts: Map<String, List<String>>
    private val log = ArrayList<HttpRequest>()

    init {
        val file = File(directory, "exchanges.json")
        val bytes = try {
            file.readBytes()
        } catch (e: IOException) {
            throw LienzoException(LienzoErrorCode.NOT_FOUND, "no HTTP fixtures at ${file.path}")
        }
        val doc = try {
            Json.parse(bytes)
        } catch (e: Exception) {
            throw LienzoException(LienzoErrorCode.INVALID, "bad HTTP fixture file ${file.path}: ${e.message}")
        }
        hosts = ((doc["hosts"] as? JsonValue.Obj)?.fields ?: emptyMap()).entries.associate { (k, v) ->
            k.lowercase() to (v.arrayValue ?: emptyList()).mapNotNull { it.stringValue }
        }
        exchanges = try {
            (doc["exchanges"]?.arrayValue ?: throw IllegalArgumentException("no exchanges")).map { e ->
                Exchange(
                    url = e["url"]?.stringValue ?: throw IllegalArgumentException("exchange without url"),
                    ua = e["ua"]?.stringValue?.let { UserAgentKind.from(it) ?: throw IllegalArgumentException("bad ua $it") },
                    status = e["status"]?.let { (it as? JsonValue.Number)?.value?.toInt() },
                    headers = (e["headers"] as? JsonValue.Obj)?.fields?.mapValues { (_, v) -> v.stringValue ?: "" },
                    body = e["body"]?.stringValue,
                    error = e["error"]?.stringValue,
                    errorKind = e["errorKind"]?.stringValue?.let { HttpErrorKind.from(it) ?: throw IllegalArgumentException("bad errorKind $it") },
                )
            }
        } catch (e: LienzoException) {
            throw e
        } catch (e: Exception) {
            throw LienzoException(LienzoErrorCode.INVALID, "bad HTTP fixture file ${file.path}: ${e.message}")
        }
    }

    /** Requests sent so far, in order. */
    val requests: List<HttpRequest> get() = synchronized(log) { log.toList() }

    /** The addresses [hosts] lists for [host]; null when it lists none (an unknown name is not private). */
    override fun resolveHost(host: String, timeout: Double): List<ByteArray>? =
        hosts[host.lowercase()]?.mapNotNull { addressBytes(it) }

    override fun send(request: HttpRequest): HttpResponse {
        synchronized(log) { log.add(request) }
        val ex = exchanges.firstOrNull { it.url == request.url && (it.ua == null || it.ua == request.userAgent) }
            ?: throw HttpTransportException("no fixture for ${request.url} (${request.userAgent.raw} user agent)")
        ex.error?.let { throw HttpTransportException(it, ex.errorKind ?: HttpErrorKind.OTHER) }
        var body = ByteArray(0)
        ex.body?.let { name ->
            body = try {
                File(directory, name).readBytes()
            } catch (e: IOException) {
                throw HttpTransportException("missing fixture body $name")
            }
        }
        val truncated = body.size > request.maxBytes
        return HttpResponse(ex.status ?: 200, ex.headers ?: emptyMap(), if (truncated) body.copyOf(request.maxBytes) else body, truncated)
    }
}

/**
 * Records every exchange of a wrapped transport into a fixture directory in [FixtureTransport]'s format (used
 * manually, with live network, to capture new conformance cases: `LIENZO_HTTP_RECORD=<dir>`). Bodies are saved
 * untrimmed; trim HTML to what the previewer reads before committing them.
 */
class RecordingTransport(val base: HttpTransport = OkHttpTransport(), val directory: File) : HttpTransport {
    private val lock = Any()

    override fun resolveHost(host: String, timeout: Double): List<ByteArray>? = base.resolveHost(host, timeout)

    override fun send(request: HttpRequest): HttpResponse {
        try {
            val response = base.send(request)
            save(request, response, null)
            return response
        } catch (e: HttpTransportException) {
            runCatching { save(request, null, e.message ?: "error", e.kind) }
            throw e
        }
    }

    private fun save(request: HttpRequest, response: HttpResponse?, error: String?, kind: HttpErrorKind? = null) = synchronized(lock) {
        directory.mkdirs()
        val file = File(directory, "exchanges.json")
        val existing = ArrayList<JsonValue>()
        var description: JsonValue = JsonValue.Null
        if (file.exists()) runCatching {
            val doc = Json.parse(file.readBytes())
            description = doc["description"] ?: JsonValue.Null
            existing.addAll(doc["exchanges"]?.arrayValue ?: emptyList())
        }
        // A second request for the same URL and user agent replays the first recording: keep only that one.
        if (existing.any { it["url"]?.stringValue == request.url && it["ua"]?.stringValue == request.userAgent.raw }) return
        val ex = LinkedHashMap<String, JsonValue>()
        ex["url"] = JsonValue.Str(request.url)
        ex["ua"] = JsonValue.Str(request.userAgent.raw)
        error?.let { ex["error"] = JsonValue.Str(it) }
        if (error != null && kind != null && kind != HttpErrorKind.OTHER) ex["errorKind"] = JsonValue.Str(kind.raw)
        if (response != null) {
            ex["status"] = JsonValue.Number(response.status.toDouble())
            val headers = LinkedHashMap<String, JsonValue>()
            for (key in listOf("content-type", "location")) response.header(key)?.let { headers[key] = JsonValue.Str(it) }
            ex["headers"] = JsonValue.Obj(headers)
            if (response.body.isNotEmpty()) {
                val name = String.format("%03d", existing.size + 1) + "." + fileExtension(response.mimeType)
                File(directory, name).writeBytes(response.body)
                ex["body"] = JsonValue.Str(name)
            }
        }
        existing.add(JsonValue.Obj(ex))
        val doc = LinkedHashMap<String, JsonValue>()
        if (description != JsonValue.Null) doc["description"] = description
        doc["exchanges"] = JsonValue.Arr(existing)
        file.writeText(Json.encode(JsonValue.Obj(doc), pretty = true))
    }

    companion object {
        fun fileExtension(mime: String?): String = when (mime ?: "") {
            "text/html", "application/xhtml+xml" -> "html"
            "application/json" -> "json"
            "application/pdf" -> "pdf"
            "image/jpeg" -> "jpg"
            "image/png" -> "png"
            "image/gif" -> "gif"
            "image/webp" -> "webp"
            "image/x-icon", "image/vnd.microsoft.icon" -> "ico"
            "image/svg+xml" -> "svg"
            else -> "bin"
        }
    }
}
