package dev.libreta.core.conformance

import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaStore
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import dev.libreta.core.requireAsset

/** Reads of the store that only the conformance harness needs (raw SQL). */
internal object StoreAccess {
    fun schemaDump(store: LibretaStore): JsonValue {
        val objects = store.db.query(
            """
            SELECT type, name, tbl_name, sql FROM sqlite_master
            WHERE name NOT LIKE 'sqlite_%' AND name NOT LIKE 'search_fts_%' ORDER BY name
            """.trimIndent(),
        ).map { r ->
            jsonObj(
                "type" to (r.string("type") ?: "").json, "name" to (r.string("name") ?: "").json,
                "table" to (r.string("tbl_name") ?: "").json, "sql" to JsonValue.str(r.string("sql")),
            )
        }
        val columns = linkedMapOf<String, JsonValue>()
        for (t in listOf("folders", "notebooks", "pages", "elements", "assets", "operations", "search_docs")) {
            columns[t] = JsonValue.Arr(
                store.db.query("PRAGMA table_info($t)").map { r ->
                    jsonObj(
                        "name" to (r.string("name") ?: "").json, "type" to (r.string("type") ?: "").json,
                        "notnull" to (r.int("notnull") ?: 0).json, "pk" to (r.int("pk") ?: 0).json,
                        "default" to JsonValue.str(r.string("dflt_value")),
                    )
                },
            )
        }
        return jsonObj("userVersion" to store.schemaVersion.json, "objects" to JsonValue.Arr(objects), "columns" to JsonValue.Obj(columns))
    }

    fun allAssets(store: LibretaStore): JsonValue = JsonValue.Arr(
        store.db.query("SELECT id FROM assets ORDER BY id").map { r -> store.requireAsset(r.string("id")!!).json },
    )
}
