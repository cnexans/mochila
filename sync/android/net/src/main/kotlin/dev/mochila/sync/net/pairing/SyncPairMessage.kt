package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.StrictJson
import dev.mochila.sync.SyncFrame
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncJson
import dev.mochila.sync.SyncJsonWriter
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncWire
import dev.mochila.sync.WireUuid

/**
 * PAIR_* control messages (WIRE.md «Pairing»): the only traffic allowed on a connection whose peer is not yet trusted.
 * Strict decoding as for session messages. Twin of SyncPairMessage.swift.
 */
sealed interface SyncPairMessage {
    val type: String

    enum class Method(val wire: String) { QR("qr"), CODE("code") }

    enum class Code(val wire: String) {
        EXPIRED("EXPIRED"), RATE_LIMITED("RATE_LIMITED"), CHALLENGE_MISMATCH("CHALLENGE_MISMATCH"),
        CODE_MISMATCH("CODE_MISMATCH"), REJECTED("REJECTED"), INCOMPATIBLE("INCOMPATIBLE"), PROTOCOL("PROTOCOL"),
    }

    data class Hello(val v: Long, val app: String, val method: Method, val challenge: String?) : SyncPairMessage {
        override val type get() = "PAIR_HELLO"
    }

    data class Peer(val installation: WireUuid, val name: String, val platform: SyncPlatform) : SyncPairMessage {
        override val type get() = "PAIR_PEER"
    }

    data class Commit(val commitment: Sha256Hex) : SyncPairMessage {
        override val type get() = "PAIR_COMMIT"
    }

    data class Nonce(val nonce: String) : SyncPairMessage {
        override val type get() = "PAIR_NONCE"
    }

    data class Reveal(val nonce: String) : SyncPairMessage {
        override val type get() = "PAIR_REVEAL"
    }

    data class Confirm(val accepted: Boolean) : SyncPairMessage {
        override val type get() = "PAIR_CONFIRM"
    }

    data class Error(val code: Code) : SyncPairMessage {
        override val type get() = "PAIR_ERROR"
    }

    companion object {
        const val MAX_NAME_BYTES = 64
        internal val FIELDS = mapOf(
            "PAIR_HELLO" to listOf("v", "app", "method", "challenge"),
            "PAIR_PEER" to listOf("installation", "name", "platform"),
            "PAIR_COMMIT" to listOf("commitment"),
            "PAIR_NONCE" to listOf("nonce"),
            "PAIR_REVEAL" to listOf("nonce"),
            "PAIR_CONFIRM" to listOf("accepted"),
            "PAIR_ERROR" to listOf("code"),
        )
    }
}

class SyncPairMessageException(val code: String, val path: String) : Exception("$code at $path")

object SyncPairMessageCodec {
    fun encode(message: SyncPairMessage): ByteArray {
        val members = mutableListOf<Pair<String, SyncJson>>("type" to SyncJson.Str(message.type))
        when (message) {
            is SyncPairMessage.Hello -> members += listOf(
                "v" to SyncJson.Integer(message.v), "app" to SyncJson.Str(message.app),
                "method" to SyncJson.Str(message.method.wire),
                "challenge" to (message.challenge?.let { SyncJson.Str(it) } ?: SyncJson.Null),
            )
            is SyncPairMessage.Peer -> members += listOf(
                "installation" to SyncJson.Str(message.installation.value), "name" to SyncJson.Str(message.name),
                "platform" to SyncJson.Str(message.platform.wire),
            )
            is SyncPairMessage.Commit -> members += "commitment" to SyncJson.Str(message.commitment.value)
            is SyncPairMessage.Nonce -> members += "nonce" to SyncJson.Str(message.nonce)
            is SyncPairMessage.Reveal -> members += "nonce" to SyncJson.Str(message.nonce)
            is SyncPairMessage.Confirm -> members += "accepted" to SyncJson.Bool(message.accepted)
            is SyncPairMessage.Error -> members += "code" to SyncJson.Str(message.code.wire)
        }
        return SyncJsonWriter.encode(SyncJson.Obj(members))
    }

    fun frame(message: SyncPairMessage) = SyncFrame(SyncFrameKind.JSON, encode(message))

    fun decode(body: ByteArray): SyncPairMessage {
        val json = try {
            StrictJson.parse(body)
        } catch (_: Exception) {
            throw SyncPairMessageException("invalid_json", "")
        }
        val members = (json as? SyncJson.Obj)?.members ?: throw SyncPairMessageException("not_object", "")
        val typeValue = members.firstOrNull { it.first == "type" }?.second ?: throw SyncPairMessageException("missing_type", "type")
        val type = (typeValue as? SyncJson.Str)?.value
        val fields = SyncPairMessage.FIELDS[type] ?: throw SyncPairMessageException("unknown_type", "type")
        for ((key, _) in members) if (key != "type" && key !in fields) throw SyncPairMessageException("unexpected_field", key)
        val values = members.toMap()
        for (field in fields) if (field !in values) throw SyncPairMessageException("missing_field", field)

        fun string(key: String) = (values[key] as? SyncJson.Str)?.value ?: throw SyncPairMessageException("wrong_type", key)
        fun invalid(key: String) = SyncPairMessageException("invalid_value", key)
        fun hex64(key: String) = string(key).also { if (!SyncWire.isSha256(it)) throw invalid(key) }

        return when (type) {
            "PAIR_HELLO" -> {
                val v = (values["v"] as? SyncJson.Integer)?.value ?: throw SyncPairMessageException("wrong_type", "v")
                if (v < 1 || v > SyncWire.MAX_COUNT) throw invalid("v")
                val app = string("app")
                if (!SyncWire.isAppId(app)) throw invalid("app")
                val method = SyncPairMessage.Method.entries.firstOrNull { it.wire == string("method") } ?: throw invalid("method")
                val challenge = if (values["challenge"] == SyncJson.Null) null else hex64("challenge")
                if ((method == SyncPairMessage.Method.QR) != (challenge != null)) throw invalid("challenge")
                SyncPairMessage.Hello(v, app, method, challenge)
            }
            "PAIR_PEER" -> {
                val installation = WireUuid.parse(string("installation")) ?: throw invalid("installation")
                val name = string("name")
                if (name.isEmpty() || name.toByteArray().size > SyncPairMessage.MAX_NAME_BYTES) throw invalid("name")
                val platform = SyncPlatform.entries.firstOrNull { it.wire == string("platform") } ?: throw invalid("platform")
                SyncPairMessage.Peer(installation, name, platform)
            }
            "PAIR_COMMIT" -> SyncPairMessage.Commit(Sha256Hex(hex64("commitment")))
            "PAIR_NONCE" -> SyncPairMessage.Nonce(hex64("nonce"))
            "PAIR_REVEAL" -> SyncPairMessage.Reveal(hex64("nonce"))
            "PAIR_CONFIRM" -> SyncPairMessage.Confirm((values["accepted"] as? SyncJson.Bool)?.value ?: throw SyncPairMessageException("wrong_type", "accepted"))
            else -> SyncPairMessage.Error(SyncPairMessage.Code.entries.firstOrNull { it.wire == string("code") } ?: throw invalid("code"))
        }
    }
}
