package dev.libreta.core.conformance

import dev.libreta.core.ArchiveAppend
import dev.libreta.core.ArchiveIdPolicy
import dev.libreta.core.CanonicalJson
import dev.libreta.core.CoverSpec
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.OperationLog
import dev.libreta.core.PaperSpec
import dev.libreta.core.appendPages
import dev.libreta.core.createNotebook
import dev.libreta.core.exportNotebook
import dev.libreta.core.exportPages
import dev.libreta.core.importNotebook
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import dev.libreta.core.purgeNotebook
import dev.libreta.core.purgePages
import java.io.File

/**
 * Scenario steps of docs/SPEC.md «Core additions for Lecturas», A11–A13 (Swift `SendersConformance.swift`;
 * conformance/README.md "Senders"): `exportPages`, `importNotebook` (with `idPolicy` and its `idMap`), `appendPages`,
 * `purgePages`, `purgeNotebook`, `createNotebookWithId` and `openLog` (a session with a `scope`). Null for any other
 * step.
 */
@OptIn(LibretaInternalApi::class)
internal fun ScenarioRun.sendersStep(s: JsonValue, root: File): JsonValue? {
    fun data(): ByteArray {
        s["archive"]?.stringValue?.let { a -> archives[a]?.let { return it } }
        s["file"]?.stringValue?.let { return File(root, it).readBytes() }
        s["text"]?.stringValue?.let { return it.toByteArray(Charsets.UTF_8) }
        s["json"]?.let { return CanonicalJson.bytes(it) }
        throw LibretaException.invalid("conformance: the step needs archive, file, text or json")
    }
    fun idPolicy(): ArchiveIdPolicy = when (s["idPolicy"]?.stringValue ?: "fresh") {
        "fresh" -> ArchiveIdPolicy.FRESH
        "preserve" -> ArchiveIdPolicy.PRESERVE
        "keepWhenFree" -> ArchiveIdPolicy.KEEP_WHEN_FREE
        else -> throw LibretaException.invalid("conformance: bad idPolicy")
    }
    /** `[[old, new], …]` in the archive's order (notebook, pages, elements; Swift `idMap(_:archive:)`). */
    fun idMap(m: Map<String, String>, archive: ByteArray): JsonValue {
        val a = JsonValue.parse(archive)
        val order = listOfNotNull(a["notebook"]?.get("id")?.stringValue) +
            (a["pages"]?.arrayValue ?: emptyList()).mapNotNull { it["id"]?.stringValue } +
            (a["elements"]?.arrayValue ?: emptyList()).mapNotNull { it["id"]?.stringValue }
        return JsonValue.Arr(order.mapNotNull { old -> m[old]?.let { JsonValue.Arr(listOf(old.json, it.json)) } })
    }
    return when (s["do"]?.stringValue) {
        "exportPages" -> {
            val nb = ref(s["notebook"])
            val append = s["append"]?.let { a ->
                ArchiveAppend(
                    a["notebookKey"]?.stringValue ?: "", a["title"]?.stringValue ?: "", a["source"]?.stringValue ?: "",
                    (a["items"]?.arrayValue ?: emptyList()).map { ArchiveAppend.Item(ref(it["page"]), it["key"]?.stringValue ?: "") },
                )
            }
            val bytes = store.exportPages(nb, refs(s["pages"]), append)
            s["as"]?.stringValue?.let { archives[it] = bytes }
            val json = JsonValue.parse(bytes)
            jsonObj(
                "archive" to summarize(json), "canonical" to CanonicalJson.bytes(json).contentEquals(bytes).json,
                "sameAsExportNotebook" to bytes.contentEquals(store.exportNotebook(nb)).json,
            )
        }
        "importNotebook" -> {
            val bytes = data()
            val r = store.importNotebook(bytes, optRef(s["folder"]), idPolicy())
            label(s, r.notebook.id)
            jsonObj(
                "notebook" to r.notebook.json, "pageCount" to r.pageCount.json, "elementCount" to r.elementCount.json,
                "assetCount" to r.assetCount.json, "idMap" to idMap(r.idMap, bytes),
            )
        }
        "appendPages" -> {
            val bytes = data()
            jsonObj("idMap" to idMap(store.appendPages(bytes, ref(s["into"]), idPolicy()), bytes))
        }
        "purgePages" -> {
            store.purgePages(refs(s["pages"]))
            JsonValue.Null
        }
        "purgeNotebook" -> {
            store.purgeNotebook(ref(s["notebook"]))
            JsonValue.Null
        }
        "createNotebookWithId" -> {
            val (n, p) = store.createNotebook(
                s["id"]?.stringValue ?: "", s["title"]?.stringValue ?: "",
                s["cover"]?.let { CoverSpec.fromJson(it) } ?: CoverSpec.default,
                s["paper"]?.let { PaperSpec.fromJson(it) } ?: PaperSpec.default,
                s["firstPageId"]?.stringValue,
            )
            label(s, n.id)
            jsonObj("notebook" to n.json, "firstPage" to p.json)
        }
        "openLog" -> {
            val nb = ref(s["notebook"])
            val session = s["session"]?.stringValue ?: "s"
            val raw = s["scope"]?.stringValue ?: "full"
            val scope = OperationLog.Scope.entries.firstOrNull { it.raw == raw } ?: throw LibretaException.invalid("conformance: bad scope")
            val log = OperationLog(store, nb, session, scope)
            logs["$nb/$session"] = log
            jsonObj("scope" to log.scope.raw.json)
        }
        else -> null
    }
}
