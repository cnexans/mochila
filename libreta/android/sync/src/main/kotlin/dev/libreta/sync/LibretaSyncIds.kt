package dev.libreta.sync

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncStore
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest

/** Mapping kinds of the engine ID table for Libreta rows (Swift `LibretaSyncKind`). */
object LibretaSyncKind {
    const val LIBRARY = "library"
    const val FOLDER = "folder"
    const val NOTEBOOK = "notebook"
    const val PAGE = "page"
    const val ELEMENT = "element"
}

/** The engine's logical ID table as the adapter sees it (Swift `LibretaSyncIDMap`). */
interface LibretaSyncIdMap {
    fun logicalId(kind: String, local: String): WireUuid?
    fun localId(kind: String, logical: WireUuid): String?
    fun map(kind: String, local: String, logical: WireUuid)
}

/** Forwards to the engine store, so mappings commit in the engine transaction. */
class SyncStoreIdMap(val store: SyncStore) : LibretaSyncIdMap {
    override fun logicalId(kind: String, local: String) = store.logicalId(kind, local)
    override fun localId(kind: String, logical: WireUuid) = store.localId(kind, logical)
    override fun map(kind: String, local: String, logical: WireUuid) = store.map(kind, local, logical)
}

/** In-memory mapping for tests and the debug CLI. */
class LibretaMemoryIdMap : LibretaSyncIdMap {
    private val forward = HashMap<String, WireUuid>()
    private val backward = HashMap<String, String>()

    @Synchronized override fun logicalId(kind: String, local: String) = forward["$kind\u0000$local"]

    @Synchronized override fun localId(kind: String, logical: WireUuid) = backward["$kind\u0000${logical.value}"]

    @Synchronized override fun map(kind: String, local: String, logical: WireUuid) {
        forward["$kind\u0000$local"] = logical
        backward["$kind\u0000${logical.value}"] = local
    }

    val count: Int @Synchronized get() = forward.size
}

/** Allocates new logical IDs (Swift `LibretaSyncIDAllocator`). */
class LibretaSyncIdAllocator(private val next: () -> WireUuid) {
    fun allocate(): WireUuid = next()

    companion object {
        val random: LibretaSyncIdAllocator get() = LibretaSyncIdAllocator { WireUuid.random() }

        /** `00000000-0000-4000-8000-%012d` in call order (fixtures, same in Swift). */
        fun sequence(start: Long = 1): LibretaSyncIdAllocator {
            var n = start
            return LibretaSyncIdAllocator {
                synchronized(this) { WireUuid("00000000-0000-4000-8000-%012d".format(n++)) }
            }
        }

        /** First 32 hex digits of SHA-256(text), 8-4-4-4-12: `libreta.pdf.v1` record IDs. */
        fun derived(text: String): WireUuid {
            val h = Sha256Hex.digest(text.toByteArray(Charsets.UTF_8)).value
            return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
        }
    }
}
