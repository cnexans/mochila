package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.StrictJson
import dev.mochila.sync.SyncJson
import dev.mochila.sync.SyncJsonWriter
import dev.mochila.sync.SyncPeer
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncTrustStore
import dev.mochila.sync.WireUuid
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions

/**
 * A [SyncTrustStore] in memory and, with [file], in a 0600 JSON file (CLI, :peer and tests only; the apps use
 * SyncStore). Same layout as SyncTrustFile.swift: an array of {pin, installation, name, platform, pairedAt (seconds)}.
 */
class SyncTrustFile(val file: File? = null) : SyncTrustStore {
    private val byPin = LinkedHashMap<Sha256Hex, SyncPeer>()

    init {
        if (file != null && file.exists()) {
            val items = (StrictJson.parse(file.readBytes()) as? SyncJson.Arr)?.items ?: error("trust file")
            for (item in items) {
                val fields = (item as? SyncJson.Obj)?.members?.toMap() ?: error("trust file")
                fun str(k: String) = (fields[k] as? SyncJson.Str)?.value ?: error("trust file")
                val pin = Sha256Hex.parse(str("pin")) ?: error("trust file")
                byPin[pin] = SyncPeer(
                    pin,
                    WireUuid.parse(str("installation")) ?: error("trust file"),
                    str("name"),
                    SyncPlatform.entries.firstOrNull { it.wire == str("platform") } ?: error("trust file"),
                    ((fields["pairedAt"] as? SyncJson.Integer)?.value ?: error("trust file")) * 1000,
                )
            }
        }
    }

    @Synchronized override fun peer(pin: Sha256Hex) = byPin[pin]

    @Synchronized override fun peers() = byPin.values.sortedBy { it.pin.value }

    @Synchronized fun isTrusted(pin: Sha256Hex) = byPin.containsKey(pin)

    @Synchronized override fun trust(peer: SyncPeer) {
        byPin[peer.pin] = peer
        save()
    }

    @Synchronized override fun forget(pin: Sha256Hex) {
        byPin.remove(pin)
        save()
    }

    private fun save() {
        val file = file ?: return
        val items = peers().map {
            SyncJson.Obj(
                listOf(
                    "pin" to SyncJson.Str(it.pin.value),
                    "installation" to SyncJson.Str(it.installation.value),
                    "name" to SyncJson.Str(it.name),
                    "platform" to SyncJson.Str(it.platform.wire),
                    "pairedAt" to SyncJson.Integer(it.pairedAtMillis / 1000),
                ),
            )
        }
        file.parentFile?.mkdirs()
        val path = file.toPath()
        if (!Files.exists(path)) Files.createFile(path, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        file.writeBytes(SyncJsonWriter.encode(SyncJson.Arr(items)))
    }
}
