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
    /** Further addresses of the same listener, tried in order after [endpoint]. */
    val alternateEndpoints: List<SyncEndpoint> = emptyList(),
    /** When the pairing window closes (whole seconds). Required in the URI; a scanner refuses an expired code. */
    val expiresMillis: Long? = null,
)

class SyncPairingPayloadException(val code: Code, detail: String = "") : Exception("${code.id} $detail".trim()) {
    enum class Code(val id: String) { MALFORMED("malformed"), WRONG_APP("wrong_app"), UNSUPPORTED_VERSION("unsupported_version") }
}

/**
 * The QR text (WIRE.md «Pairing», conformance/pairing):
 * `mochila-sync:1?app=<app>&ep=<host:port>[,<host:port>…]&fp=<pin hex>&ch=<challenge base64url>&exp=<unix seconds>`.
 * One canonical form: these five parameters in this order, no percent-encoding, at most four endpoints.
 */
object SyncPairingUri {
    const val SCHEME = "mochila-sync"
    const val MAX_ENDPOINTS = 4
    private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

    private fun malformed(what: String) = SyncPairingPayloadException(SyncPairingPayloadException.Code.MALFORMED, what)

    fun encode(payload: SyncPairingPayload): String {
        if (payload.v != 1L) throw SyncPairingPayloadException(SyncPairingPayloadException.Code.UNSUPPORTED_VERSION)
        if (!SyncWire.isAppId(payload.app)) throw malformed("app")
        val endpoints = listOf(payload.endpoint) + payload.alternateEndpoints
        if (endpoints.size > MAX_ENDPOINTS || !endpoints.all { it.port in 1..65535 && isHost(it.host) && isLocal(it.host) }) throw malformed("ep")
        val challenge = base64Url(payload.challenge) ?: throw malformed("ch")
        val expires = payload.expiresMillis?.takeIf { it >= 0 } ?: throw malformed("exp")
        val ep = endpoints.joinToString(",") { (if (':' in it.host) "[${it.host}]" else it.host) + ":" + it.port }
        return "$SCHEME:1?app=${payload.app}&ep=$ep&fp=${payload.pin.value}&ch=$challenge&exp=${expires / 1000}"
    }

    fun decode(text: String, app: String): SyncPairingPayload {
        val question = text.indexOf('?')
        if (!text.startsWith("$SCHEME:") || question < 0) throw malformed("scheme")
        val version = text.substring(SCHEME.length + 1, question)
        if (!isDecimal(version)) throw malformed("version")
        if (version != "1") throw SyncPairingPayloadException(SyncPairingPayloadException.Code.UNSUPPORTED_VERSION)
        val pairs = text.substring(question + 1).split("&")
        val names = listOf("app", "ep", "fp", "ch", "exp")
        if (pairs.size != names.size) throw malformed("parameters")
        val values = pairs.zip(names).map { (pair, name) ->
            if (!pair.startsWith("$name=")) throw malformed(name)
            pair.substring(name.length + 1)
        }
        if (!SyncWire.isAppId(values[0])) throw malformed("app")
        if (values[0] != app) throw SyncPairingPayloadException(SyncPairingPayloadException.Code.WRONG_APP)
        val endpoints = values[1].split(",").map(::endpoint)
        if (endpoints.isEmpty() || endpoints.size > MAX_ENDPOINTS) throw malformed("ep")
        val pin = Sha256Hex.parse(values[2]) ?: throw malformed("fp")
        val challenge = hex(values[3]) ?: throw malformed("ch")
        if (!isDecimal(values[4]) || values[4].length > 15) throw malformed("exp")
        return SyncPairingPayload(
            app = values[0], endpoint = endpoints[0], pin = pin, challenge = challenge,
            alternateEndpoints = endpoints.drop(1), expiresMillis = values[4].toLong() * 1000,
        )
    }

    private fun isDecimal(s: String) = s.isNotEmpty() && s.all { it in '0'..'9' } && (s == "0" || s[0] != '0')

    /**
     * RFC «Connection lifecycle» 3: the QR carries a local endpoint, so scanning never connects to the internet.
     * Private and loopback IPv4 (10/8, 172.16/12, 192.168/16, 169.254/16, 127/8), link-local, unique-local and
     * loopback IPv6 (fe80::/10, fc00::/7, ::1), and mDNS names ending in `.local`. Twin of the Swift check.
     */
    fun isLocal(host: String): Boolean {
        if (':' in host) {
            if (host == "::1") return true
            val first = host.substringBefore(':')
            if (first.isEmpty() || first.length > 4) return false
            val v = first.toIntOrNull(16) ?: return false
            return (v and 0xFFC0) == 0xFE80 || (v and 0xFE00) == 0xFC00
        }
        if (host.endsWith(".local")) return host.length > ".local".length
        val parts = host.split(".")
        if (parts.size != 4) return false
        val o = parts.map { p ->
            if (p.isEmpty() || p.length > 3 || !p.all { it in '0'..'9' } || (p != "0" && p[0] == '0')) return false
            p.toInt().takeIf { it <= 255 } ?: return false
        }
        return o[0] == 10 || o[0] == 127 || (o[0] == 172 && o[1] in 16..31) || (o[0] == 192 && o[1] == 168) ||
            (o[0] == 169 && o[1] == 254)
    }

    /** A lowercase DNS name or IPv4 address, or an IPv6 address (bracketed in the URI). No zone index. */
    private fun isHost(host: String): Boolean {
        if (host.isEmpty() || host.toByteArray().size > 253) return false
        if (':' in host) return host.all { it in '0'..'9' || it in 'a'..'f' || it == ':' || it == '.' }
        return host.all { it in '0'..'9' || it in 'a'..'z' || it == '.' || it == '-' } &&
            host[0] != '.' && host[0] != '-' && !host.endsWith(".")
    }

    private fun endpoint(text: String): SyncEndpoint {
        val host: String
        val port: String
        if (text.startsWith("[")) {
            val close = text.indexOf(']')
            if (close < 0 || !text.startsWith(":", close + 1)) throw malformed("ep")
            host = text.substring(1, close)
            port = text.substring(close + 2)
            if (':' !in host) throw malformed("ep")
        } else {
            val colon = text.lastIndexOf(':')
            if (colon < 0) throw malformed("ep")
            host = text.substring(0, colon)
            port = text.substring(colon + 1)
            if (':' in host) throw malformed("ep")
        }
        if (!isDecimal(port) || port.length > 5) throw malformed("ep")
        val number = port.toInt()
        if (number !in 1..65535 || !isHost(host) || !isLocal(host)) throw malformed("ep")
        return SyncEndpoint(host, number)
    }

    /** 64 lowercase hex digits → 43 base64url characters without padding. */
    internal fun base64Url(hex: String): String? {
        if (!SyncWire.isSha256(hex)) return null
        val bytes = ByteArray(32) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        val out = StringBuilder()
        var i = 0
        while (i < bytes.size) {
            val chunk = bytes.copyOfRange(i, minOf(i + 3, bytes.size))
            var n = 0
            chunk.forEachIndexed { k, b -> n = n or ((b.toInt() and 0xFF) shl (16 - 8 * k)) }
            for (k in 0..chunk.size) out.append(ALPHABET[(n shr (18 - 6 * k)) and 0x3F])
            i += 3
        }
        return out.toString()
    }

    /** The inverse; only the canonical 43-character form of 32 bytes is accepted. */
    internal fun hex(text: String): String? {
        if (text.length != 43) return null
        var bits = 0L
        var count = 0
        val bytes = ArrayList<Int>()
        for (c in text) {
            val value = ALPHABET.indexOf(c)
            if (value < 0) return null
            bits = (bits shl 6) or value.toLong()
            count += 6
            if (count >= 8) {
                count -= 8
                bytes.add(((bits shr count) and 0xFF).toInt())
            }
        }
        if (bytes.size != 32 || bits and ((1L shl count) - 1) != 0L) return null
        return bytes.joinToString("") { "%02x".format(it) }
    }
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
