package dev.mochila.sync

import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ClosedSendChannelException

/** A network endpoint on the local network or hotspot. Never an internet path. */
data class SyncEndpoint(val host: String, val port: Int) {
    override fun toString() = "$host:$port"
}

/** Which side opened the TLS connection. The initiator sends its inventory first. */
enum class SyncRole(override val wire: String) : WireEnum { INITIATOR("initiator"), RESPONDER("responder") }

/** Transport failures. [reason] is redacted (no addresses, names or keys). */
sealed class SyncTransportException(message: String) : Exception(message) {
    class UntrustedPeer : SyncTransportException("untrusted peer")
    class Closed : SyncTransportException("closed")
    class TimedOut : SyncTransportException("timed out")
    class Failed(val reason: String) : SyncTransportException(reason)
}

/**
 * A mutually authenticated, bidirectional, framed byte stream (implementations: track T4). TLS 1.3, pinning and framing
 * happen below this interface. Swift twin: `SyncTransport` in Contracts/SyncTransport.swift.
 */
interface SyncTransport {
    val role: SyncRole

    /** The SPKI SHA-256 the peer proved possession of during the handshake. */
    val peerPin: Sha256Hex

    suspend fun send(frame: SyncFrame)

    /** The next frame, or null at a clean end of stream. Malformed input throws [SyncFrameException]. */
    suspend fun receive(): SyncFrame?

    /** Closes both directions. Idempotent. */
    fun close()
}

/** Opens outgoing connections and accepts incoming ones (owner: T4; JSSE TLSv1.3 on the JVM). */
interface SyncConnector {
    suspend fun connect(endpoint: SyncEndpoint, pin: Sha256Hex): SyncTransport

    /** Starts a listener on [port] (0 picks one) and returns the bound port. */
    suspend fun listen(port: Int, isAcceptable: (Sha256Hex) -> Boolean, accept: (SyncTransport) -> Unit): Int
    fun stopListening()
}

/** An in-memory connected pair for engine tests and previews. */
class SyncMemoryTransport private constructor(
    override val role: SyncRole,
    override val peerPin: Sha256Hex,
) : SyncTransport {
    private val inbox = Channel<SyncFrame>(Channel.UNLIMITED)
    private var other: SyncMemoryTransport? = null

    override suspend fun send(frame: SyncFrame) {
        val target = other ?: throw SyncTransportException.Closed()
        try {
            target.inbox.send(frame)
        } catch (_: ClosedSendChannelException) {
            throw SyncTransportException.Closed()
        }
    }

    override suspend fun receive(): SyncFrame? = inbox.receiveCatching().getOrNull()

    @Synchronized
    override fun close() {
        val target = other
        other = null
        inbox.close()
        target?.inbox?.close()
    }

    companion object {
        /** Returns (initiator, responder). Each side's [peerPin] is the other side's pin. */
        fun pair(initiatorPin: Sha256Hex, responderPin: Sha256Hex): Pair<SyncMemoryTransport, SyncMemoryTransport> {
            val a = SyncMemoryTransport(SyncRole.INITIATOR, responderPin)
            val b = SyncMemoryTransport(SyncRole.RESPONDER, initiatorPin)
            a.other = b
            b.other = a
            return a to b
        }
    }
}
