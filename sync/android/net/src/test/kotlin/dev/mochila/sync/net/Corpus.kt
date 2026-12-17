package dev.mochila.sync.net

import dev.mochila.sync.StrictJson
import dev.mochila.sync.SyncJson
import java.io.File

/** The shared conformance corpus (sync/conformance), also run by the Swift MochilaSyncNetTests. */
object Corpus {
    val root: File = File(
        System.getProperty("mochila.sync.conformance.dir")
            ?: error("mochila.sync.conformance.dir is not set (run through Gradle)"),
    )

    fun json(path: String): SyncJson = StrictJson.parse(root.resolve(path).readBytes())
}

operator fun SyncJson.get(key: String): SyncJson? = (this as? SyncJson.Obj)?.members?.firstOrNull { it.first == key }?.second

val SyncJson.str: String get() = (this as SyncJson.Str).value
val SyncJson.long: Long get() = (this as SyncJson.Integer).value
val SyncJson.bool: Boolean get() = (this as SyncJson.Bool).value
val SyncJson.items: List<SyncJson> get() = (this as SyncJson.Arr).items

fun hexBytes(hex: String): ByteArray = ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

fun hexString(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
