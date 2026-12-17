package dev.mochila.sync

import java.security.PrivateKey

/**
 * This installation's per-app P-256 key and self-signed certificate (DER encoder: track T3). Peers trust [pin], never
 * the certificate fields. On Android the key lives in AndroidKeyStore and is not extractable.
 */
class SyncLocalIdentity(val privateKey: PrivateKey, certificateDer: ByteArray, val pin: Sha256Hex) {
    private val der = certificateDer.copyOf()
    val certificateDer: ByteArray get() = der.copyOf()
}

/** Loads or creates the per-app identity in secure storage (AndroidKeyStore in the apps, a file in tests and :peer). */
interface SyncIdentityProvider {
    fun loadOrCreate(app: String): SyncLocalIdentity
    fun reset(app: String)
}

/** What a QR code conveys: a local endpoint, the listener's key pin and a random single-use challenge (64 hex). */
data class SyncPairingPayload(
    val v: Long = 1,
    val app: String,
    val endpoint: SyncEndpoint,
    val pin: Sha256Hex,
    val challenge: String,
)

class SyncPairingPayloadException(val code: Code, detail: String = "") : Exception("${code.id} $detail".trim()) {
    enum class Code(val id: String) { MALFORMED("malformed"), WRONG_APP("wrong_app"), UNSUPPORTED_VERSION("unsupported_version") }
}

/** The QR text encoding. Compile-only stub until T3 freezes the URI in WIRE.md and conformance/pairing. */
object SyncPairingUri {
    fun encode(payload: SyncPairingPayload): String = throw SyncNotImplemented("SyncPairingUri.encode (T3)")
    fun decode(text: String, app: String): SyncPairingPayload = throw SyncNotImplemented("SyncPairingUri.decode (T3)")
}

/** How the two devices verify each other. */
sealed interface SyncPairingMethod {
    data object ShowQr : SyncPairingMethod
    data class ScannedQr(val payload: SyncPairingPayload) : SyncPairingMethod
    data object Code : SyncPairingMethod
}

/** A six-digit code both screens display. */
@JvmInline
value class SyncSasCode private constructor(val digits: String) {
    override fun toString() = "${digits.take(3)} ${digits.takeLast(3)}"

    companion object {
        fun parse(digits: String): SyncSasCode? =
            if (digits.length == 6 && digits.all { it in '0'..'9' }) SyncSasCode(digits) else null
    }
}

/** Callbacks a pairing run needs from the UI. Both screens must approve. */
interface SyncPairingDelegate {
    suspend fun confirm(code: SyncSasCode, peerName: String): Boolean
    suspend fun approve(peerName: String, platform: SyncPlatform): Boolean
}

class SyncPairingException(val code: Code) : Exception(code.id) {
    enum class Code(val id: String) {
        EXPIRED("expired"),
        CODE_MISMATCH("code_mismatch"),
        REJECTED("rejected"),
        CHALLENGE_MISMATCH("challenge_mismatch"),
        RATE_LIMITED("rate_limited"),
        INCOMPATIBLE("incompatible"),
    }
}

/** Runs PAIR_* over a connected transport (owner: T3). The caller stores the returned peer in its [SyncTrustStore]. */
interface SyncPairing {
    suspend fun pair(
        transport: SyncTransport,
        method: SyncPairingMethod,
        local: SyncLocalIdentity,
        deviceName: String,
        platform: SyncPlatform,
        delegate: SyncPairingDelegate,
    ): SyncPeer

    companion object {
        const val WINDOW_MILLIS = 120_000L
    }
}
