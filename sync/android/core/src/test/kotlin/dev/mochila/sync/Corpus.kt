package dev.mochila.sync

import java.io.File

/** The shared conformance corpus (sync/conformance), also run by the Swift MochilaSyncCoreTests. */
object Corpus {
    val root: File = File(
        System.getProperty("mochila.sync.conformance.dir")
            ?: error("mochila.sync.conformance.dir is not set (run through Gradle)"),
    )

    fun bytes(path: String): ByteArray = root.resolve(path).readBytes()

    /** Corpus files are read with the engine's own strict reader. */
    fun json(path: String): SyncJson = StrictJson.parse(bytes(path))
}

operator fun SyncJson.get(key: String): SyncJson? = (this as? SyncJson.Obj)?.members?.firstOrNull { it.first == key }?.second

val SyncJson.str: String? get() = (this as? SyncJson.Str)?.value
val SyncJson.long: Long? get() = (this as? SyncJson.Integer)?.value
val SyncJson.bool: Boolean? get() = (this as? SyncJson.Bool)?.value
val SyncJson.items: List<SyncJson>? get() = (this as? SyncJson.Arr)?.items
val SyncJson.members: List<Pair<String, SyncJson>>? get() = (this as? SyncJson.Obj)?.members

fun hexBytes(hex: String): ByteArray {
    require(hex.length % 2 == 0) { "odd hex length" }
    return ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}

fun hexString(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
