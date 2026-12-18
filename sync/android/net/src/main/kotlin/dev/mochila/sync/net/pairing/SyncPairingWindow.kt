package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.digest
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * The listener's explicit pairing window (WIRE.md «Pairing»). Unknown keys pass TLS only while it is open. It closes
 * after two minutes, after a successful pairing, after three failures (rate limit) or when cancelled. The QR challenge
 * is single-use. Twin of SyncPairingWindow.swift.
 */
class SyncPairingWindow(
    val app: String,
    challenge: String? = null,
    /** Whether this window also admits code (SAS) pairing; QR is always admitted. */
    val allowsCode: Boolean = true,
    private val nowMillis: () -> Long = System::currentTimeMillis,
) {
    enum class Closure { EXPIRED, RATE_LIMITED, PAIRED, CANCELLED }

    val challenge: String = challenge ?: SyncPairingRandom.hex32()
    val openedMillis = nowMillis()
    val expiresMillis get() = openedMillis + DURATION_MILLIS
    private var challengeSpent = false

    /** True once a PAIR_HELLO presented the QR challenge: the QR on screen can no longer pair anyone. */
    val isChallengeSpent: Boolean @Synchronized get() = challengeSpent
    private var failures = 0
    private var closure: Closure? = null

    @get:Synchronized
    val closed: Closure?
        get() = closure ?: when {
            failures >= MAX_FAILURES -> Closure.RATE_LIMITED
            nowMillis() >= expiresMillis -> Closure.EXPIRED
            else -> null
        }

    val isOpen get() = closed == null

    @Synchronized
    internal fun admit(method: SyncPairMessage.Method, challenge: String?): SyncPairMessage.Code? {
        when (closed) {
            Closure.RATE_LIMITED -> return SyncPairMessage.Code.RATE_LIMITED
            null -> {}
            else -> return SyncPairMessage.Code.EXPIRED
        }
        if (method != SyncPairMessage.Method.QR) return if (allowsCode) null else SyncPairMessage.Code.INCOMPATIBLE
        if (challengeSpent || challenge == null ||
            !MessageDigest.isEqual(challenge.toByteArray(), this.challenge.toByteArray())
        ) {
            failures++
            return SyncPairMessage.Code.CHALLENGE_MISMATCH
        }
        challengeSpent = true
        return null
    }

    @Synchronized fun recordFailure() { failures++ }

    @Synchronized fun complete() { if (closure == null) closure = Closure.PAIRED }

    @Synchronized fun cancel() { if (closure == null) closure = Closure.CANCELLED }

    companion object {
        const val DURATION_MILLIS = 120_000L
        const val MAX_FAILURES = 3

        /** HELLO feature for builds that offer code (SAS) pairing; advertised only when the host enables it. */
        const val CODE_FEATURE = "pair.sas.v1"

        /** Listener policy: trusted pins always; any other key only while the window is open. */
        fun admits(pin: Sha256Hex, trusted: (Sha256Hex) -> Boolean, window: SyncPairingWindow?) =
            trusted(pin) || window?.isOpen == true
    }
}

object SyncPairingRandom {
    private val random = SecureRandom()
    fun bytes(count: Int) = ByteArray(count).also { random.nextBytes(it) }
    fun hex32() = hex(bytes(32))
}

internal fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }

internal fun unhex(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

/** Short authentication string, commit-reveal numeric comparison (WIRE.md «Pairing»). Twin of SyncSAS in Swift. */
object SyncSas {
    private val LABEL = "mochila-sas-v1".toByteArray()
    private val COMMIT_LABEL = "mochila-sas-commit-v1".toByteArray()

    fun commitment(nonce: ByteArray, initiatorPin: Sha256Hex): Sha256Hex =
        Sha256Hex.digest(COMMIT_LABEL + nonce + unhex(initiatorPin.value))

    fun transcriptHash(frames: List<ByteArray>): ByteArray =
        MessageDigest.getInstance("SHA-256").apply { frames.forEach { update(it) } }.digest()

    fun code(
        app: String,
        initiatorPin: Sha256Hex,
        responderPin: Sha256Hex,
        initiatorNonce: ByteArray,
        responderNonce: ByteArray,
        transcriptHash: ByteArray,
    ): dev.mochila.sync.SyncSasCode {
        val appBytes = app.toByteArray()
        val digest = MessageDigest.getInstance("SHA-256").digest(
            LABEL + byteArrayOf(appBytes.size.toByte()) + appBytes + unhex(initiatorPin.value) + unhex(responderPin.value) +
                initiatorNonce + responderNonce + transcriptHash,
        )
        val n = ((digest[0].toLong() and 0xFF) shl 24) or ((digest[1].toLong() and 0xFF) shl 16) or
            ((digest[2].toLong() and 0xFF) shl 8) or (digest[3].toLong() and 0xFF)
        return dev.mochila.sync.SyncSasCode.parse("%06d".format(n % 1_000_000))!!
    }
}
