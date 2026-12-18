package dev.lienzo.sync

import dev.lienzo.core.Json
import dev.lienzo.core.JsonValue
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.syncExecute
import dev.lienzo.core.syncTransaction
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import java.io.File
import java.util.Base64

/** Shared fixtures in lienzo/conformance/sync (twin of SyncTestSupport.swift). */
object SyncFixtures {
    val root = File(System.getProperty("lienzo.conformance.dir"), "sync")

    fun load(name: String): JsonValue = Json.parse(File(root, name).readText())

    private fun sql(v: JsonValue): Any? = when (v) {
        JsonValue.Null -> null
        is JsonValue.Bool -> if (v.value) 1L else 0L
        is JsonValue.Number -> v.value
        is JsonValue.Str -> v.value
        else -> Json.encode(v)
    }

    private fun insert(store: LienzoStore, table: String, o: Map<String, JsonValue>) {
        val cols = o.keys.sorted()
        store.syncExecute(
            "INSERT INTO $table (${cols.joinToString(", ")}) VALUES (${cols.joinToString(", ") { "?" }})",
            cols.map { sql(o.getValue(it)) },
        )
    }

    fun seed(fixture: JsonValue, store: LienzoStore, ids: LienzoSyncIds) {
        store.syncTransaction {
            for (table in listOf("boards", "items", "connections")) {
                for (row in (fixture[table] as JsonValue.Arr).items) insert(store, table, (row as JsonValue.Obj).fields)
            }
            for (a in (fixture["assets"] as JsonValue.Arr).items) {
                val o = (a as JsonValue.Obj).fields.toMutableMap()
                val data = Base64.getDecoder().decode(o.remove("base64")!!.stringValue!!)
                val id = o["id"]!!.stringValue!!
                store.assetFile(id).parentFile.mkdirs()
                store.assetFile(id).writeBytes(data)
                insert(store, "assets", o)
            }
            for (m in (fixture["ids"] as JsonValue.Arr).items) {
                val kind = LienzoSyncIds.Kind.entries.first { it.raw == m["kind"]!!.stringValue }
                ids.map(kind, m["local"]!!.stringValue!!, WireUuid(m["logical"]!!.stringValue!!))
            }
        }
    }

    class ExportArgs(val doc: WireUuid, val rev: WireUuid, val author: WireUuid, val parents: List<WireUuid>, val visible: List<WireUuid>)

    fun exportArgs(fixture: JsonValue): ExportArgs {
        val e = fixture["export"]!!
        fun list(k: String) = (e[k] as JsonValue.Arr).items.map { WireUuid(it.stringValue!!) }
        return ExportArgs(WireUuid(e["doc"]!!.stringValue!!), WireUuid(e["rev"]!!.stringValue!!), WireUuid(e["author"]!!.stringValue!!), list("parents"), list("visible"))
    }

    fun export(fixture: JsonValue, adapter: LienzoSyncAdapter): SyncExportedRevision {
        val a = exportArgs(fixture)
        return adapter.export(a.doc, a.rev, a.parents, a.author, SyncVisibility(a.visible.toSet()))
    }

    /** `{digest, manifest, records:[{hash, id, payload, type}]}` as in the Swift summary. */
    fun summary(r: SyncExportedRevision): JsonValue = JsonValue.Obj(
        mapOf(
            "digest" to JsonValue.Str(r.digest.value),
            "manifest" to JsonValue.Str(String(r.manifestBytes, Charsets.UTF_8)),
            "records" to JsonValue.Arr(
                r.manifest.records.map { d ->
                    JsonValue.Obj(
                        mapOf(
                            "id" to JsonValue.Str(d.id.value), "type" to JsonValue.Str(d.type), "hash" to JsonValue.Str(d.hash.value),
                            "payload" to JsonValue.Str(String(r.records.getValue(d.hash), Charsets.UTF_8)),
                        ),
                    )
                },
            ),
        ),
    )

    /** The Swift CLI built by `make conformance` / `make sync-interop`, or null (cross-checks are then skipped). */
    val cli: String? get() = System.getProperty("lienzo.cli")?.takeIf { File(it).canExecute() }
        ?: if (System.getProperty("lienzo.sync.requireCli") == "1") error("LIENZO_CLI is required (make sync-interop)") else null

    fun runCli(home: File, vararg args: String, stdin: ByteArray? = null): String {
        val p = ProcessBuilder(listOf(cli!!, "--home", home.path) + args.toList())
            .apply { environment()["LIENZO_NO_NETWORK"] = "1"; environment()["LIENZO_NO_OPEN"] = "1" }
            .redirectErrorStream(false)
            .start()
        if (stdin != null) p.outputStream.use { it.write(stdin) } else p.outputStream.close()
        val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
        val err = p.errorStream.readBytes().toString(Charsets.UTF_8)
        check(p.waitFor() == 0) { "lienzo ${args.joinToString(" ")} failed: $err" }
        return out
    }
}
