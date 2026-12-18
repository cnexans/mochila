package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncPairing
import dev.mochila.sync.SyncPairingDelegate
import dev.mochila.sync.SyncPairingException
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingPayload
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncRole
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTransportException
import dev.mochila.sync.WireUuid
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** A PAIR_* message out of order, replayed, malformed, or a connection closed mid-pairing. Always aborts. */
class SyncPairingViolation(val reason: String) : Exception("pairing protocol violation: $reason")

/**
 * Runs PAIR_* over a connected transport (WIRE.md «Pairing»). The TLS client is the initiator (scanned QR or code); the
 * listener is the responder, needs an open [SyncPairingWindow] and accepts either method. Twin of
 * SyncPairingSession.swift.
 */
class SyncPairingSession(
    val app: String,
    val installation: WireUuid,
    val window: SyncPairingWindow? = null,
    private val nowMillis: () -> Long = System::currentTimeMillis,
    private val random: (Int) -> ByteArray = SyncPairingRandom::bytes,
    /**
     * Bound on each PAIR_* read that waits on the other device rather than its user (review round 3): a peer that
     * stalls mid-exchange fails the attempt with [SyncTransportException.TimedOut] instead of leaving the screen on
     * «Conectando…» until the window expires. A PAIR_CONFIRM read waits on the other user and is bounded by the window.
     */
    private val stepTimeoutMillis: Long = STEP_TIMEOUT_MILLIS,
) : SyncPairing {
    override suspend fun pair(
        transport: SyncTransport,
        method: SyncPairingMethod,
        local: SyncLocalIdentity,
        deviceName: String,
        platform: SyncPlatform,
        delegate: SyncPairingDelegate,
    ): SyncPeer = try {
        // Code pairing admits any key until both users confirm the code: until then this device introduces itself with a
        // throwaway installation UUID and its platform's generic name (security round 1). The real PAIR_PEER follows
        // both PAIR_CONFIRM(true) on the now authenticated channel.
        run(transport, method, local, SyncPairMessage.Peer(installation, deviceName, platform),
            SyncPairMessage.Peer(WireUuid.random(), genericName(platform), platform), delegate)
    } catch (e: Exception) {
        transport.close()
        throw e
    }

    private suspend fun run(
        transport: SyncTransport,
        method: SyncPairingMethod,
        local: SyncLocalIdentity,
        me: SyncPairMessage.Peer,
        anonymous: SyncPairMessage.Peer,
        delegate: SyncPairingDelegate,
    ): SyncPeer {
        val x = Exchange(transport, stepTimeoutMillis)
        // A device never pairs with its own key (a QR scanned on the device that shows it, or a loop back to itself).
        if (transport.peerPin == local.pin) throw SyncPairingException(SyncPairingException.Code.REJECTED)
        if (transport.role == SyncRole.RESPONDER) {
            val window = window ?: throw SyncPairingException(SyncPairingException.Code.EXPIRED)
            try {
                return respond(x, window, me, anonymous, local, delegate)
            } catch (e: Exception) {
                // Every failed attempt counts toward the window's three-failure limit (a wrong challenge counts in admit).
                // A connection that closes before sending anything presented nothing and does not count: the higher
                // pin's code probe, or a second resolved endpoint of the same device (security round 1).
                if (x.received > 0 && (e !is SyncPairingException || e.code == SyncPairingException.Code.REJECTED ||
                    e.code == SyncPairingException.Code.INCOMPATIBLE)) window.recordFailure()
                throw e
            }
        }
        return when (method) {
            is SyncPairingMethod.ScannedQr -> scan(x, method.payload, me, delegate)
            SyncPairingMethod.Code -> compare(x, me, anonymous, local, delegate)
            SyncPairingMethod.ShowQr -> throw SyncPairingException(SyncPairingException.Code.INCOMPATIBLE)
        }
    }

    private suspend fun scan(x: Exchange, payload: SyncPairingPayload, me: SyncPairMessage.Peer, delegate: SyncPairingDelegate): SyncPeer {
        if (payload.app != app || payload.v != 1L) throw SyncPairingException(SyncPairingException.Code.INCOMPATIBLE)
        payload.expiresMillis?.let { if (nowMillis() >= it) throw SyncPairingException(SyncPairingException.Code.EXPIRED) }
        // Refuse anything but the QR's own key before the challenge leaves this device.
        if (x.transport.peerPin != payload.pin) throw SyncTransportException.UntrustedPeer()
        x.send(SyncPairMessage.Hello(1, app, SyncPairMessage.Method.QR, payload.challenge))
        val peer = x.expect<SyncPairMessage.Peer>()
        x.send(me)
        finish(x, delegate.approve(peer.name, peer.platform), SyncPairingException.Code.REJECTED)
        return trusted(peer, x.transport.peerPin)
    }

    private suspend fun compare(
        x: Exchange,
        me: SyncPairMessage.Peer,
        anonymous: SyncPairMessage.Peer,
        local: SyncLocalIdentity,
        delegate: SyncPairingDelegate,
    ): SyncPeer {
        x.send(SyncPairMessage.Hello(1, app, SyncPairMessage.Method.CODE, null))
        val peer = x.expect<SyncPairMessage.Peer>()
        x.send(anonymous)
        val nonceA = random(32)
        x.send(SyncPairMessage.Commit(SyncSas.commitment(nonceA, local.pin)))
        val nonceB = unhex(x.expect<SyncPairMessage.Nonce>().nonce)
        x.recording = false
        x.send(SyncPairMessage.Reveal(hex(nonceA)))
        val code = SyncSas.code(app, local.pin, x.transport.peerPin, nonceA, nonceB, SyncSas.transcriptHash(x.transcript))
        finish(x, delegate.confirm(code, peer.name), SyncPairingException.Code.CODE_MISMATCH)
        return trusted(introduce(x, me), x.transport.peerPin)
    }

    /** After both confirmations (code method): each side sends its real PAIR_PEER, then reads the other's. */
    private suspend fun introduce(x: Exchange, me: SyncPairMessage.Peer): SyncPairMessage.Peer {
        x.send(me)
        return x.expect<SyncPairMessage.Peer>()
    }

    private suspend fun respond(
        x: Exchange,
        window: SyncPairingWindow,
        me: SyncPairMessage.Peer,
        anonymous: SyncPairMessage.Peer,
        local: SyncLocalIdentity,
        delegate: SyncPairingDelegate,
    ): SyncPeer {
        val hello = x.expect<SyncPairMessage.Hello>()
        if (hello.v != 1L || hello.app != app) throw x.fail(SyncPairMessage.Code.INCOMPATIBLE)
        window.admit(hello.method, hello.challenge)?.let { throw x.fail(it) }
        x.send(if (hello.method == SyncPairMessage.Method.CODE) anonymous else me)
        var peer = x.expect<SyncPairMessage.Peer>()
        when (hello.method) {
            SyncPairMessage.Method.QR -> finish(x, delegate.approve(peer.name, peer.platform), SyncPairingException.Code.REJECTED)
            SyncPairMessage.Method.CODE -> {
                val commitment = x.expect<SyncPairMessage.Commit>().commitment
                val nonceB = random(32)
                x.send(SyncPairMessage.Nonce(hex(nonceB)))
                x.recording = false
                val nonceA = unhex(x.expect<SyncPairMessage.Reveal>().nonce)
                if (SyncSas.commitment(nonceA, x.transport.peerPin) != commitment) {
                    window.recordFailure()
                    throw x.fail(SyncPairMessage.Code.CODE_MISMATCH)
                }
                val code = SyncSas.code(app, x.transport.peerPin, local.pin, nonceA, nonceB, SyncSas.transcriptHash(x.transcript))
                try {
                    finish(x, delegate.confirm(code, peer.name), SyncPairingException.Code.CODE_MISMATCH)
                } catch (e: SyncPairingException) {
                    if (e.code == SyncPairingException.Code.CODE_MISMATCH) window.recordFailure()
                    throw e
                }
                peer = introduce(x, me)
            }
        }
        window.complete()
        return trusted(peer, x.transport.peerPin)
    }

    /** Both sides send their user's decision, then read the other's; success only if both approved. */
    private suspend fun finish(x: Exchange, approved: Boolean, failure: SyncPairingException.Code) {
        x.send(SyncPairMessage.Confirm(approved))
        val other = x.expect<SyncPairMessage.Confirm>(user = true).accepted
        if (!approved || !other) throw SyncPairingException(failure)
    }

    private fun trusted(peer: SyncPairMessage.Peer, pin: Sha256Hex) =
        SyncPeer(pin, peer.installation, peer.name, peer.platform, nowMillis())

    companion object {
        /** Default bound on one machine-to-machine PAIR_* read. */
        const val STEP_TIMEOUT_MILLIS = 15_000L

        /** The generic name a device shows before code pairing is confirmed. Swift twin: `SyncPairingSession.genericName`. */
        fun genericName(platform: SyncPlatform): String = when (platform) {
            SyncPlatform.MAC -> "Mac"
            SyncPlatform.IPAD -> "iPad"
            SyncPlatform.IPHONE -> "iPhone"
            SyncPlatform.ANDROID -> "Android"
            SyncPlatform.OTHER -> "Dispositivo"
        }
    }
}

/** Sends and receives PAIR_* frames, recording each frame's wire bytes until the reveal. */
internal class Exchange(val transport: SyncTransport, private val stepTimeoutMillis: Long = SyncPairingSession.STEP_TIMEOUT_MILLIS) {
    val transcript = ArrayList<ByteArray>()
    var recording = true

    /** Frames received so far, well formed or not. */
    var received = 0
        private set

    suspend fun send(message: SyncPairMessage) {
        val frame = SyncPairMessageCodec.frame(message)
        if (recording) transcript.add(frame.encoded())
        transport.send(frame)
    }

    suspend fun receive(user: Boolean = false): SyncPairMessage {
        val frame = (if (user) transport.receive() else bounded()) ?: throw SyncPairingViolation("connection closed")
        received++
        val message = try {
            if (frame.kind != SyncFrameKind.JSON) null else SyncPairMessageCodec.decode(frame.body)
        } catch (_: SyncPairMessageException) {
            null
        } ?: throw fail("malformed message")
        if (recording) transcript.add(frame.encoded())
        if (message is SyncPairMessage.Error) {
            transport.close()
            throw error(message.code)
        }
        return message
    }

    /**
     * One read bounded by [stepTimeoutMillis]. The transport's blocking read does not observe cancellation, so the
     * watchdog closes the transport, which ends the read at once.
     */
    private suspend fun bounded(): dev.mochila.sync.SyncFrame? {
        var timedOut = false
        val frame = coroutineScope {
            val watchdog = launch {
                delay(stepTimeoutMillis)
                timedOut = true
                transport.close()
            }
            try {
                runCatching { transport.receive() }.also { watchdog.cancel() }
            } finally {
                watchdog.cancel()
            }
        }
        if (timedOut) throw SyncTransportException.TimedOut()
        return frame.getOrThrow()
    }

    suspend inline fun <reified T : SyncPairMessage> expect(user: Boolean = false): T {
        val message = receive(user)
        return message as? T ?: throw fail("${message.type} out of order")
    }

    suspend fun fail(code: SyncPairMessage.Code): Exception {
        try {
            transport.send(SyncPairMessageCodec.frame(SyncPairMessage.Error(code)))
        } catch (_: Exception) {
        }
        transport.close()
        return error(code)
    }

    suspend fun fail(violation: String): Exception {
        try {
            transport.send(SyncPairMessageCodec.frame(SyncPairMessage.Error(SyncPairMessage.Code.PROTOCOL)))
        } catch (_: Exception) {
        }
        transport.close()
        return SyncPairingViolation(violation)
    }

    companion object {
        fun error(code: SyncPairMessage.Code): Exception = when (code) {
            SyncPairMessage.Code.EXPIRED -> SyncPairingException(SyncPairingException.Code.EXPIRED)
            SyncPairMessage.Code.RATE_LIMITED -> SyncPairingException(SyncPairingException.Code.RATE_LIMITED)
            SyncPairMessage.Code.CHALLENGE_MISMATCH -> SyncPairingException(SyncPairingException.Code.CHALLENGE_MISMATCH)
            SyncPairMessage.Code.CODE_MISMATCH -> SyncPairingException(SyncPairingException.Code.CODE_MISMATCH)
            SyncPairMessage.Code.REJECTED -> SyncPairingException(SyncPairingException.Code.REJECTED)
            SyncPairMessage.Code.INCOMPATIBLE -> SyncPairingException(SyncPairingException.Code.INCOMPATIBLE)
            SyncPairMessage.Code.PROTOCOL -> SyncPairingViolation("peer reported a protocol violation")
        }
    }
}
