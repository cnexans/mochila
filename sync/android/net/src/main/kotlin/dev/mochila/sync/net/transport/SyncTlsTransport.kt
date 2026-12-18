package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncConnector
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncFrame
import dev.mochila.sync.SyncFrameDecoder
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncRole
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTransportException
import java.io.ByteArrayInputStream
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.security.Principal
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager
import kotlin.concurrent.thread
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

// TLS 1.3 mutual authentication with SPKI pinning over JSSE (RFC «Connection lifecycle» 2, WIRE.md «Identity and
// TLS»). Twin of SyncNWTransport.swift. Every connection gets a fresh SSLContext on both sides, so no session cache or
// ticket key outlives it: resumption (and so early data) is never offered or accepted.

internal object SyncTls {
    const val ALIAS = "mochila-sync"

    /** In-memory key manager: the identity's key and certificate, no keystore file. */
    fun keyManager(identity: SyncLocalIdentity): X509ExtendedKeyManager {
        val certificate = CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(identity.certificateDer)) as X509Certificate
        return object : X509ExtendedKeyManager() {
            override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?) = if (keyType == "EC") arrayOf(ALIAS) else null
            override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?) =
                if (keyType?.contains("EC") == true) ALIAS else null
            override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?) = getClientAliases(keyType, issuers)
            override fun chooseServerAlias(keyType: String?, issuers: Array<out Principal>?, socket: Socket?) = if (keyType == "EC") ALIAS else null
            override fun chooseEngineClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, engine: SSLEngine?) =
                chooseClientAlias(keyType, issuers, null)
            override fun chooseEngineServerAlias(keyType: String?, issuers: Array<out Principal>?, engine: SSLEngine?) =
                chooseServerAlias(keyType, issuers, null)
            override fun getCertificateChain(alias: String?) = if (alias == ALIAS) arrayOf(certificate) else null
            override fun getPrivateKey(alias: String?): PrivateKey? = if (alias == ALIAS) identity.privateKey else null
        }
    }

    /** Decides from the presented key's pin alone; certificate fields, dates and chains are ignored. */
    class PinningTrustManager(private val decide: (Sha256Hex?) -> Boolean) : X509ExtendedTrustManager() {
        @Volatile var rejected = false
            private set

        private fun check(chain: Array<out X509Certificate>?) {
            val pin = chain?.firstOrNull()?.let { SyncCertificate.pin(it) }
            if (!decide(pin)) {
                rejected = true
                throw CertificateException("unpinned key")
            }
        }

        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check(chain)
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain)
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    fun context(identity: SyncLocalIdentity, trust: PinningTrustManager): SSLContext =
        SSLContext.getInstance("TLSv1.3").apply { init(arrayOf(keyManager(identity)), arrayOf(trust), SecureRandom()) }

    fun peerPin(socket: SSLSocket): Sha256Hex? {
        val session = socket.session ?: return null
        if (session.protocol != "TLSv1.3") return null
        return try {
            session.peerCertificates.firstOrNull()?.let { SyncCertificate.pin(it) }
        } catch (_: SSLException) {
            null
        }
    }

    /**
     * A TLS error alone is not a changed key: a listener that closes mid-handshake (an app shutting down, a busy port,
     * an adb forward with nothing behind it) also ends in an SSLException. Only a presented certificate whose pin this
     * side rejected is UntrustedPeer (review round 3).
     */
    fun map(e: IOException): SyncTransportException = when {
        refusedOurKey(e) -> SyncTransportException.UntrustedPeer()
        e is SSLException -> SyncTransportException.Failed("tls")
        e is SocketException -> SyncTransportException.Failed("connection reset")
        else -> SyncTransportException.Failed("io")
    }

    private val certificateAlerts = listOf("bad_certificate", "certificate_unknown", "unsupported_certificate",
        "unknown_ca", "access_denied", "certificate_required", "certificate_revoked", "certificate_expired")

    /** The peer answered with a certificate alert: it refused this device's key (it forgot or never paired it). */
    fun refusedOurKey(e: Throwable): Boolean {
        var t: Throwable? = e
        while (t != null) {
            val m = t.message.orEmpty()
            if (m.contains("fatal alert") && certificateAlerts.any { m.contains(it) }) return true
            t = t.cause
        }
        return false
    }
}

/** How a transport failure surfaces: a wrong, unknown or changed key is UNAUTHORIZED. */
val SyncTransportException.errorCode: SyncErrorCode
    get() = if (this is SyncTransportException.UntrustedPeer) SyncErrorCode.UNAUTHORIZED else SyncErrorCode.PROTOCOL

/**
 * One verified TLS connection carrying frames. [isAuthenticated] turns true only when the first application frame
 * arrives: a TLS 1.3 client reports a finished handshake before the server has checked its certificate.
 */
class SyncTlsTransport internal constructor(
    private val socket: SSLSocket,
    override val role: SyncRole,
    override val peerPin: Sha256Hex,
) : SyncTransport {
    private val input = socket.inputStream
    private val output = socket.outputStream
    private val decoder = SyncFrameDecoder()
    private val queue = ArrayDeque<SyncFrame>()
    private val buffer = ByteArray(65_536)

    @Volatile private var closed = false

    @Volatile var isAuthenticated = false
        private set
    internal var onClose: (() -> Unit)? = null

    override suspend fun send(frame: SyncFrame) = withContext(Dispatchers.IO) {
        if (closed) throw SyncTransportException.Closed()
        try {
            synchronized(output) {
                output.write(frame.encoded())
                output.flush()
            }
        } catch (e: IOException) {
            throw when {
                closed -> SyncTransportException.Closed()
                !isAuthenticated -> SyncTransportException.UntrustedPeer() // refused before its first frame
                else -> SyncTls.map(e)
            }
        }
    }

    override suspend fun receive(): SyncFrame? = withContext(Dispatchers.IO) { receiveBlocking() }

    private fun receiveBlocking(): SyncFrame? {
        synchronized(decoder) {
            while (true) {
                queue.removeFirstOrNull()?.let {
                    isAuthenticated = true
                    return it
                }
                if (closed) return null
                val n = try {
                    input.read(buffer)
                } catch (e: IOException) {
                    if (closed) return null
                    // Before the peer's first frame, a failed read means the peer refused this connection, almost
                    // always because it does not trust our key (TLS 1.3 clients learn that only after "ready").
                    throw if (!isAuthenticated) SyncTransportException.UntrustedPeer() else SyncTls.map(e)
                }
                if (n < 0) {
                    decoder.finish()
                    return null
                }
                queue.addAll(decoder.feed(buffer, 0, n))
            }
        }
    }

    override fun close() {
        synchronized(this) {
            if (closed) return
            closed = true
        }
        try {
            socket.close()
        } catch (_: IOException) {
        }
        onClose?.invoke()
    }
}

/** JSSE TLSv1.3 connector with SPKI pinning. [listenHost] binds the listener to one address (127.0.0.1 in interop). */
class SyncTlsConnector(val identity: SyncLocalIdentity, val listenHost: String? = null) : SyncConnector {
    companion object {
        /** TLS handshakes (listener and dialer) must finish within this many milliseconds. */
        const val HANDSHAKE_TIMEOUT_MILLIS = 10_000
        /** Unauthenticated sockets the listener handshakes at once. */
        const val MAX_PENDING_HANDSHAKES = 8
    }

    /** Handshakes in progress on the listener (tests). */
    internal val handshaking: Int get() = pendingHandshakes.get()

    /** Overridable only so tests can prove TLS 1.2 is refused. */
    internal var protocols = arrayOf("TLSv1.3")
    /** A handshake that has not finished by then is dropped (a LAN host cannot park sockets and threads). */
    internal var handshakeTimeoutMillis = HANDSHAKE_TIMEOUT_MILLIS
    private val pendingHandshakes = java.util.concurrent.atomic.AtomicInteger()
    private var server: ServerSocket? = null
    private val live = ConcurrentHashMap.newKeySet<SyncTlsTransport>()

    override suspend fun connect(endpoint: SyncEndpoint, pin: Sha256Hex): SyncTransport = open(endpoint, pin)

    /** Code (SAS) pairing only: accepts any listener key and reports it as peerPin; the SAS binds both pins. */
    suspend fun connectForCodePairing(endpoint: SyncEndpoint): SyncTlsTransport = open(endpoint, null)

    private suspend fun open(endpoint: SyncEndpoint, expected: Sha256Hex?): SyncTlsTransport = withContext(Dispatchers.IO) {
        val trust = SyncTls.PinningTrustManager { it != null && (expected == null || it == expected) }
        val socket = SyncTls.context(identity, trust).socketFactory.createSocket() as SSLSocket
        try {
            socket.enabledProtocols = protocols
            socket.connect(InetSocketAddress(endpoint.host, endpoint.port), 10_000)
        } catch (e: IOException) {
            socket.close()
            throw SyncTransportException.Failed("unreachable")
        }
        // RFC «Connection lifecycle» 5: never an internet path, even to a remembered endpoint.
        if (!SyncLocalPath.admits(socket.inetAddress?.address, socket.localAddress?.address)) {
            socket.close()
            throw SyncTransportException.Failed("not local")
        }
        try {
            socket.soTimeout = handshakeTimeoutMillis
            socket.startHandshake()
            socket.soTimeout = 0
        } catch (e: IOException) {
            // Only our own pin check failing means the listener presented another key (a changed identity). A listener
            // that closed or reset mid-handshake is an ordinary failure, retried with backoff (review round 3).
            socket.close()
            throw if (trust.rejected || SyncTls.refusedOurKey(e)) SyncTransportException.UntrustedPeer()
            else SyncTransportException.Failed("tls handshake")
        }
        val pin = SyncTls.peerPin(socket)
        if (pin == null) {
            socket.close()
            throw SyncTransportException.Failed("tls")
        }
        if (expected != null && pin != expected) {
            socket.close()
            throw SyncTransportException.UntrustedPeer()
        }
        register(SyncTlsTransport(socket, SyncRole.INITIATOR, pin))
    }

    override suspend fun listen(port: Int, isAcceptable: (Sha256Hex) -> Boolean, accept: (SyncTransport) -> Unit): Int =
        withContext(Dispatchers.IO) {
            stopListening()
            val listener = ServerSocket()
            listener.reuseAddress = true
            listener.bind(InetSocketAddress(listenHost?.let { InetAddress.getByName(it) }, port))
            synchronized(this@SyncTlsConnector) { server = listener }
            thread(isDaemon = true, name = "mochila-sync-listener") {
                while (!listener.isClosed) {
                    val plain = try {
                        listener.accept()
                    } catch (_: IOException) {
                        break
                    }
                    // RFC «Connection lifecycle» 5: only peers on the local network, before any TLS byte (a cellular or
                    // otherwise routable source never reaches the pairing window).
                    if (!SyncLocalPath.admits(plain.inetAddress?.address, plain.localAddress?.address)) {
                        runCatching { plain.close() }
                        continue
                    }
                    // At most MAX_PENDING_HANDSHAKES unauthenticated sockets at a time; the excess is closed at once.
                    if (pendingHandshakes.incrementAndGet() > MAX_PENDING_HANDSHAKES) {
                        pendingHandshakes.decrementAndGet()
                        runCatching { plain.close() }
                        continue
                    }
                    thread(isDaemon = true, name = "mochila-sync-handshake") {
                        try {
                            handshake(plain, isAcceptable, accept)
                        } finally {
                            pendingHandshakes.decrementAndGet()
                        }
                    }
                }
            }
            listener.localPort
        }

    private fun handshake(plain: Socket, isAcceptable: (Sha256Hex) -> Boolean, accept: (SyncTransport) -> Unit) {
        val trust = SyncTls.PinningTrustManager { it != null && isAcceptable(it) }
        val socket = try {
            plain.soTimeout = handshakeTimeoutMillis
            SyncTls.context(identity, trust).socketFactory.createSocket(plain, null, plain.port, true) as SSLSocket
        } catch (_: IOException) {
            plain.close()
            return
        }
        try {
            socket.useClientMode = false
            socket.needClientAuth = true
            socket.enabledProtocols = protocols
            socket.soTimeout = handshakeTimeoutMillis
            socket.startHandshake()
            socket.soTimeout = 0
        } catch (_: IOException) {
            socket.close()
            return
        }
        // The trust manager already ran; check again on the finished handshake.
        val pin = SyncTls.peerPin(socket)
        if (pin == null || !isAcceptable(pin)) {
            socket.close()
            return
        }
        accept(register(SyncTlsTransport(socket, SyncRole.RESPONDER, pin)))
    }

    override fun stopListening() {
        val current = synchronized(this) { server.also { server = null } }
        try {
            current?.close()
        } catch (_: IOException) {
        }
    }

    /** Closes every open connection with this peer («Olvidar dispositivo» closes sessions before dropping the pin). */
    fun disconnect(pin: Sha256Hex) {
        live.filter { it.peerPin == pin }.forEach { it.close() }
    }

    private fun register(transport: SyncTlsTransport): SyncTlsTransport {
        live.add(transport)
        transport.onClose = { live.remove(transport) }
        return transport
    }
}

/**
 * Whether a connection between [remote] and [local] (raw 4- or 16-byte addresses) stays on the local network (RFC
 * «Connection lifecycle» 5). Private, loopback and link-local IPv4 (an IPv4-mapped IPv6 address counts as its IPv4);
 * loopback, link-local and unique-local IPv6; a global IPv6 peer only when it shares this end's /64 prefix (the same
 * link: SLAAC hosts of one LAN share it, an internet host over cellular never does). Swift twin: `SyncLocalPath`.
 */
object SyncLocalPath {
    fun admits(remote: ByteArray?, local: ByteArray?): Boolean {
        val r = remote?.let(::unmapped) ?: return false
        if (r.size == 4) return isLocalV4(r)
        if (r.size != 16) return false
        val b0 = r[0].toInt() and 0xFF
        val b1 = r[1].toInt() and 0xFF
        val loopback = r.copyOfRange(0, 15).all { it == 0.toByte() } && r[15] == 1.toByte()
        if (loopback || (b0 == 0xFE && (b1 and 0xC0) == 0x80) || (b0 and 0xFE) == 0xFC) return true
        val l = local?.let(::unmapped) ?: return false
        return l.size == 16 && r.copyOfRange(0, 8).contentEquals(l.copyOfRange(0, 8))
    }

    private fun isLocalV4(o: ByteArray): Boolean {
        val a = o[0].toInt() and 0xFF
        val b = o[1].toInt() and 0xFF
        return a == 10 || a == 127 || (a == 172 && b in 16..31) || (a == 192 && b == 168) || (a == 169 && b == 254)
    }

    private fun unmapped(a: ByteArray): ByteArray =
        if (a.size == 16 && a.copyOfRange(0, 10).all { it == 0.toByte() } && a[10] == 0xFF.toByte() && a[11] == 0xFF.toByte()) {
            a.copyOfRange(12, 16)
        } else {
            a
        }
}
