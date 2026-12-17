package dev.mochila.sync

/** One field of a diagnostics line; no free text (see [SyncDiagnostics]). */
sealed interface SyncDiagnosticValue {
    data class Peer(val pin: Sha256Hex) : SyncDiagnosticValue
    data class Id(val id: WireUuid) : SyncDiagnosticValue
    data class Count(val n: Long) : SyncDiagnosticValue
    data class Flag(val b: Boolean) : SyncDiagnosticValue

    /** `[A-Za-z0-9_.-]`, at most 40 characters; anything else becomes `?`. */
    data class Code(val code: String) : SyncDiagnosticValue
}

/**
 * The redacting diagnostics logger: peers and IDs map to random tags that live only as long as this instance, codes
 * must look like identifiers, and [redact] scrubs digests, UUIDs, long hex runs and IP addresses from every line.
 * Never titles, contents, keys, endpoints or persistent IDs. Swift twin: SyncDiagnostics.swift.
 */
class SyncDiagnostics(private val random: SyncRandom = SyncSystemRandom(), private val sink: (String) -> Unit = {}) {
    private val tags = HashMap<String, String>()
    private val lines = ArrayDeque<String>()

    val recent: List<String> @Synchronized get() = lines.toList()

    fun tag(peer: Sha256Hex) = tag("p:${peer.value}", "peer")
    fun tag(id: WireUuid) = tag("i:${id.value}", "id")

    fun record(event: String, vararg fields: Pair<String, SyncDiagnosticValue>) {
        val sb = StringBuilder("sync ").append(code(event))
        for ((key, value) in fields) {
            sb.append(' ').append(code(key)).append('=')
            sb.append(
                when (value) {
                    is SyncDiagnosticValue.Peer -> tag(value.pin)
                    is SyncDiagnosticValue.Id -> tag(value.id)
                    is SyncDiagnosticValue.Count -> value.n.toString()
                    is SyncDiagnosticValue.Flag -> if (value.b) "1" else "0"
                    is SyncDiagnosticValue.Code -> code(value.code)
                },
            )
        }
        val line = redact(sb.toString())
        synchronized(this) {
            lines.addLast(line)
            while (lines.size > CAPACITY) lines.removeFirst()
        }
        sink(line)
    }

    @Synchronized
    private fun tag(key: String, prefix: String): String = tags.getOrPut(key) {
        var t: String
        do {
            t = "$prefix-${random.hex(4)}"
        } while (tags.containsValue(t))
        t
    }

    companion object {
        const val CAPACITY = 500
        private val CODE = Regex("[A-Za-z0-9_.\\-]{1,40}")
        private val PATTERNS = listOf(
            Regex("[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}") to "<uuid>",
            Regex("[0-9A-Fa-f]{12,}") to "<hex>",
            Regex("\\b\\d{1,3}(\\.\\d{1,3}){3}\\b") to "<ip>",
            Regex("\\b[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}\\b") to "<ip>",
        )

        internal fun code(s: String) = if (CODE.matches(s)) s else "?"

        fun redact(line: String): String = PATTERNS.fold(line) { acc, (re, r) -> re.replace(acc, r) }
    }
}
