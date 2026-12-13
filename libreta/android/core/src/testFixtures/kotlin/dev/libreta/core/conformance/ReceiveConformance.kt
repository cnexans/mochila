package dev.libreta.core.conformance

import dev.libreta.core.ArchiveOpenResult
import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.jsonObj
import dev.libreta.core.json
import dev.libreta.core.notebookLinks
import dev.libreta.core.openArchive
import dev.libreta.core.receiveArchive
import dev.libreta.core.receivedItems
import java.io.File

/**
 * Scenario steps of docs/SPEC.md «Receiving notes from Lecturas» (Swift `ReceiveConformance.swift`):
 * `receiveArchive` and `openArchive` (`archive` label, `file`, `text` or `json`; `folder`; `as` labels the notebook)
 * and `links` (`notebook_links` by key, `received_items` in the order received). Null for any other step.
 */
internal fun ScenarioRun.receiveStep(s: JsonValue, root: File, archives: Map<String, ByteArray>, label: (String) -> Unit): JsonValue? {
    fun data(): ByteArray {
        s["archive"]?.stringValue?.let { a -> archives[a]?.let { return it } }
        s["file"]?.stringValue?.let { return File(root, it).readBytes() }
        s["text"]?.stringValue?.let { return it.toByteArray(Charsets.UTF_8) }
        s["json"]?.let { return CanonicalJson.bytes(it) }
        throw LibretaException.invalid("conformance: the step needs archive, file, text or json")
    }
    return when (s["do"]?.stringValue) {
        "receiveArchive" -> {
            val r = store.receiveArchive(data(), optRef(s["folder"]))
            label(r.notebook.id)
            r.json
        }
        "openArchive" -> when (val r = store.openArchive(data(), optRef(s["folder"]))) {
            is ArchiveOpenResult.Imported -> {
                label(r.notebook.id)
                jsonObj(
                    "imported" to jsonObj(
                        "notebook" to r.notebook.json, "pageCount" to r.result.pageCount.json,
                        "elementCount" to r.result.elementCount.json, "assetCount" to r.result.assetCount.json,
                    ),
                )
            }
            is ArchiveOpenResult.Received -> {
                label(r.notebook.id)
                jsonObj("received" to r.result.json)
            }
        }
        "links" -> jsonObj(
            "links" to JsonValue.Arr(store.notebookLinks().map { it.json }),
            "items" to JsonValue.Arr(
                store.receivedItems().map { i ->
                    jsonObj("notebookId" to i.notebookId.json, "key" to i.key.json, "pageId" to JsonValue.str(i.pageId))
                },
            ),
        )
        else -> null
    }
}
