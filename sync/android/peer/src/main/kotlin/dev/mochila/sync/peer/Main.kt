package dev.mochila.sync.peer

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncFrame
import dev.mochila.sync.SyncFrameKind
import dev.mochila.sync.SyncFrameLimits
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncMessageCodec
import dev.mochila.sync.SyncPairingDelegate
import dev.mochila.sync.SyncPairingException
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingPayload
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncRole
import dev.mochila.sync.SyncSasCode
import dev.mochila.sync.SyncTransport
import dev.mochila.sync.SyncTransportException
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import dev.mochila.sync.net.SyncFileKeyStorage
import dev.mochila.sync.net.SyncKeyStorageIdentityProvider
import dev.mochila.sync.net.SyncPairingSession
import dev.mochila.sync.net.SyncPairingViolation
import dev.mochila.sync.net.SyncPairingWindow
import dev.mochila.sync.net.SyncTlsConnector
import dev.mochila.sync.net.SyncTrustFile
import dev.mochila.sync.net.errorCode
import java.io.File
import kotlin.concurrent.thread
import kotlin.system.exitProcess
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

// :peer — the Kotlin side of `make interop` (twin: mochila-sync-peer). Same commands, state layout, fake exchange
// and key=value output; see Sources/mochila-sync-peer/main.swift. The fake exchange is not SyncSession: transport,
// pinning, pairing and codec interop only (README «What each interop layer proves»).

private val USAGE = """
    usage: peer identity --app <app> --state <dir>
           peer trust --app <app> --state <dir> --pin <sha256> [--name <alias>]
           peer serve --app <app> --state <dir> [--host 127.0.0.1] [--port 0] [--print-endpoint]
                      [--pair qr|code] [--count <n>] [--reject] [--name <alias>]
           peer connect --app <app> --state <dir> --endpoint <host:port> --pin <sha256>
           peer pair --app <app> --state <dir> (--uri <qr text> | --endpoint <host:port> --code) [--reject]
""".trimIndent()

private fun say(line: String) {
    println(line)
    System.out.flush()
}

private fun fail(code: String, status: Int): Nothing {
    say("error=$code")
    exitProcess(status)
}

private class FakeError(val code: String) : Exception(code)

private class Peer(args: List<String>) {
    val values = HashMap<String, String>()
    val flags = HashSet<String>()

    init {
        var i = 0
        while (i < args.size) {
            val key = args[i]
            if (!key.startsWith("--")) fail("usage", 2)
            val name = key.removePrefix("--")
            if (name in setOf("print-endpoint", "reject", "code")) {
                flags.add(name)
                i++
            } else {
                if (i + 1 >= args.size) fail("usage", 2)
                values[name] = args[i + 1]
                i += 2
            }
        }
    }

    fun required(name: String) = values[name] ?: fail("usage", 2)
    val app get() = required("app")
    val state get() = File(required("state"))
    val docs get() = state.resolve("docs")
    val name get() = values["name"] ?: "peer-kotlin"

    fun identity(): SyncLocalIdentity = try {
        SyncKeyStorageIdentityProvider(SyncFileKeyStorage(state)).loadOrCreate(app)
    } catch (_: Exception) {
        fail("IDENTITY", 1)
    }

    fun trust() = try {
        SyncTrustFile(state.resolve("trust.json"))
    } catch (_: Exception) {
        fail("TRUST_FILE", 1)
    }

    fun installation(): WireUuid {
        val file = state.resolve("installation")
        if (file.exists()) WireUuid.parse(file.readText().trim())?.let { return it }
        val id = WireUuid.random()
        state.mkdirs()
        file.writeText(id.value + "\n")
        return id
    }
}

private fun endpoint(text: String): SyncEndpoint {
    val colon = text.lastIndexOf(':')
    val port = text.substring(colon + 1).toIntOrNull() ?: fail("usage", 2)
    if (colon < 0) fail("usage", 2)
    return SyncEndpoint(text.substring(0, colon), port)
}

private fun report(e: Throwable): Nothing = when (e) {
    is SyncTransportException -> fail(e.errorCode.wire, if (e is SyncTransportException.UntrustedPeer) 3 else 1)
    is SyncPairingException -> fail("PAIRING_" + camel(e.code.id), 5)
    is SyncPairingViolation -> fail("PAIRING_PROTOCOL", 5)
    is FakeError -> fail(e.code, 1)
    else -> fail("FAILED", 1)
}

/** Swift prints SyncPairingError cases in camel case (codeMismatch); match it. */
private fun camel(id: String) = id.split("_").mapIndexed { i, s -> if (i == 0) s else s.replaceFirstChar { it.uppercase() } }.joinToString("")

private class AutoScreen(val accept: Boolean) : SyncPairingDelegate {
    override suspend fun confirm(code: SyncSasCode, peerName: String): Boolean {
        say("prompt=code code=${code.digits}")
        return accept
    }

    override suspend fun approve(peerName: String, platform: SyncPlatform): Boolean {
        say("prompt=approve")
        return accept
    }
}

private class FakeExchange(val peer: Peer, val transport: SyncTransport) {
    var sent = 0L
    var received = 0L
    var docsReceived = 0

    fun local(): Map<WireUuid, ByteArray> =
        (peer.docs.listFiles() ?: emptyArray()).mapNotNull { f -> WireUuid.parse(f.name)?.let { it to f.readBytes() } }.toMap()

    suspend fun send(m: SyncMessage) = transport.send(SyncMessageCodec.frame(m))

    suspend fun receive(): SyncMessage {
        val frame = transport.receive() ?: throw FakeError("CLOSED")
        if (frame.kind != SyncFrameKind.JSON) throw FakeError(SyncErrorCode.PROTOCOL.wire)
        val m = SyncMessageCodec.decode(frame.body)
        if (m is SyncMessage.ErrorReport) throw FakeError(m.code.wire)
        return m
    }

    fun hello() = SyncMessage.Hello(1, peer.app, 1, emptyList(), listOf("${peer.app}.fake.v1"), 16_777_216)

    suspend fun checkHello(m: SyncMessage) {
        if (m !is SyncMessage.Hello) throw FakeError(SyncErrorCode.PROTOCOL.wire)
        if (m.app != peer.app || m.v != 1L || m.adapter != 1L) {
            runCatching { send(SyncMessage.ErrorReport(SyncErrorCode.INCOMPATIBLE, null)) }
            throw FakeError(SyncErrorCode.INCOMPATIBLE.wire)
        }
    }

    fun heads(): SyncMessage.Heads = SyncMessage.Heads(
        local().entries.sortedBy { it.key.value }.map { (id, data) ->
            val digest = Sha256Hex.digest(data)
            SyncMessage.HeadEntry(id, rev(digest), SyncHeadKind.UPDATE, digest)
        },
        true,
    )

    suspend fun run() {
        if (transport.role == SyncRole.INITIATOR) {
            send(hello())
            checkHello(receive())
            say("authenticated=true")
            send(heads())
            val theirs = receive() as? SyncMessage.Heads ?: throw FakeError("PROTOCOL")
            pull(theirs.entries)
            serve()
        } else {
            checkHello(receive())
            say("authenticated=true")
            send(hello())
            val theirs = receive() as? SyncMessage.Heads ?: throw FakeError("PROTOCOL")
            send(heads())
            serve()
            pull(theirs.entries)
        }
        say("session sent_bytes=$sent received_bytes=$received docs_received=$docsReceived")
    }

    suspend fun pull(entries: List<SyncMessage.HeadEntry>) {
        val have = local()
        peer.docs.mkdirs()
        for (entry in entries) {
            if (have.containsKey(entry.doc)) continue
            send(SyncMessage.Want(entry.digest, 0))
            val header = receive() as? SyncMessage.DataHeader ?: throw FakeError("PROTOCOL")
            if (header.hash != entry.digest) throw FakeError("PROTOCOL")
            val body = java.io.ByteArrayOutputStream()
            while (body.size() < header.length) {
                val frame = transport.receive() ?: throw FakeError("PROTOCOL")
                if (frame.kind != SyncFrameKind.BINARY) throw FakeError("PROTOCOL")
                body.write(frame.body)
            }
            val end = receive() as? SyncMessage.End ?: throw FakeError("PROTOCOL")
            val bytes = body.toByteArray()
            if (end.hash != entry.digest || Sha256Hex.digest(bytes) != entry.digest) throw FakeError(SyncErrorCode.INVALID_OBJECT.wire)
            received += bytes.size
            docsReceived++
            peer.docs.resolve(entry.doc.value).writeBytes(bytes)
        }
        send(SyncMessage.Done(EPOCH))
    }

    suspend fun serve() {
        val byDigest = local().values.associateBy { Sha256Hex.digest(it) }
        while (true) {
            when (val m = receive()) {
                is SyncMessage.Want -> {
                    val data = byDigest[m.hash]
                    if (data == null || m.offset > data.size) {
                        send(SyncMessage.ErrorReport(SyncErrorCode.UNAUTHORIZED, null))
                        throw FakeError("UNAUTHORIZED")
                    }
                    val rest = data.copyOfRange(m.offset.toInt(), data.size)
                    send(SyncMessage.DataHeader(m.hash, m.offset, rest.size.toLong()))
                    var i = 0
                    while (i < rest.size) {
                        val end = minOf(rest.size, i + SyncFrameLimits.MAX_BINARY_BODY)
                        transport.send(SyncFrame(SyncFrameKind.BINARY, rest.copyOfRange(i, end)))
                        i = end
                    }
                    send(SyncMessage.End(m.hash))
                    sent += rest.size
                }
                is SyncMessage.Done -> return
                else -> throw FakeError("PROTOCOL")
            }
        }
    }

    companion object {
        val EPOCH = WireUuid("00000000-0000-4000-8000-000000000000")

        fun rev(digest: Sha256Hex): WireUuid {
            val h = Sha256Hex.digest("rev:${digest.value}".toByteArray()).value.take(32)
            return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
        }
    }
}

fun main(args: Array<String>) {
    if (args.isEmpty()) {
        System.err.println(USAGE)
        exitProcess(2)
    }
    val peer = Peer(args.drop(1))
    thread(isDaemon = true) {
        Thread.sleep(60_000)
        fail("TIMEOUT", 4)
    }
    runBlocking {
        when (args[0]) {
            "identity" -> say("pin=${peer.identity().pin.value}")
            "trust" -> {
                val pin = Sha256Hex.parse(peer.required("pin")) ?: fail("usage", 2)
                peer.trust().trust(SyncPeer(pin, WireUuid.random(), peer.values["name"] ?: "peer", SyncPlatform.OTHER, System.currentTimeMillis()))
                say("trusted=${pin.value}")
            }
            "serve" -> serve(peer)
            "connect" -> {
                val pin = Sha256Hex.parse(peer.required("pin")) ?: fail("usage", 2)
                try {
                    val transport = SyncTlsConnector(peer.identity()).connect(endpoint(peer.required("endpoint")), pin)
                    FakeExchange(peer, transport).run()
                    transport.close()
                } catch (e: Exception) {
                    report(e)
                }
            }
            "pair" -> pair(peer)
            else -> {
                System.err.println(USAGE)
                exitProcess(2)
            }
        }
    }
    exitProcess(0)
}

private suspend fun serve(peer: Peer) {
    val local = peer.identity()
    val trust = peer.trust()
    val count = peer.values["count"]?.toIntOrNull() ?: 1
    val pairMethod = peer.values["pair"]
    val window = pairMethod?.let { SyncPairingWindow(peer.app) }
    val connector = SyncTlsConnector(local, peer.values["host"])
    val handled = Channel<Boolean>(Channel.UNLIMITED)
    val me = peer.installation()
    val scope = CoroutineScope(Dispatchers.IO)
    val port = try {
        connector.listen(peer.values["port"]?.toIntOrNull() ?: 0, { SyncPairingWindow.admits(it, trust::isTrusted, window) }) { transport ->
            scope.launch {
                try {
                    if (trust.isTrusted(transport.peerPin)) {
                        FakeExchange(peer, transport).run()
                    } else {
                        val paired = SyncPairingSession(peer.app, me, window)
                            .pair(transport, SyncPairingMethod.ShowQr, local, peer.name, SyncPlatform.ANDROID, AutoScreen("reject" !in peer.flags))
                        trust.trust(paired)
                        say("paired=${paired.pin.value} alias=${paired.name}")
                    }
                    transport.close()
                    handled.send(true)
                } catch (e: Exception) {
                    transport.close()
                    say("handled_error=${e.javaClass.simpleName}")
                    handled.send(false)
                }
            }
        }
    } catch (e: Exception) {
        report(e)
    }
    val host = peer.values["host"] ?: "127.0.0.1"
    say("pin=${local.pin.value}")
    if ("print-endpoint" in peer.flags) say("endpoint=$host:$port")
    if (window != null && pairMethod == "qr") {
        say("uri=" + SyncPairingUri.encode(SyncPairingPayload(app = peer.app, endpoint = SyncEndpoint(host, port), pin = local.pin, challenge = window.challenge, expiresMillis = window.expiresMillis)))
    }
    say("listening=true")
    var ok = true
    repeat(count) { ok = handled.receive() && ok }
    connector.stopListening()
    exitProcess(if (ok) 0 else 1)
}

private suspend fun pair(peer: Peer) {
    val local = peer.identity()
    val trust = peer.trust()
    val screen = AutoScreen("reject" !in peer.flags)
    val session = SyncPairingSession(peer.app, peer.installation())
    try {
        val paired = peer.values["uri"]?.let { uri ->
            val payload = SyncPairingUri.decode(uri, peer.app)
            val transport = SyncTlsConnector(local).connect(payload.endpoint, payload.pin)
            session.pair(transport, SyncPairingMethod.ScannedQr(payload), local, peer.name, SyncPlatform.ANDROID, screen).also { transport.close() }
        } ?: run {
            val transport = SyncTlsConnector(local).connectForCodePairing(endpoint(peer.required("endpoint")))
            session.pair(transport, SyncPairingMethod.Code, local, peer.name, SyncPlatform.ANDROID, screen).also { transport.close() }
        }
        trust.trust(paired)
        say("paired=${paired.pin.value} alias=${paired.name}")
    } catch (e: Exception) {
        report(e)
    }
}
