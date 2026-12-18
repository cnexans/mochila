package dev.libreta.sync

import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.PageBackground
import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.conformance.ScenarioRun
import dev.libreta.core.folder
import dev.libreta.core.json
import dev.libreta.core.jsonArr
import dev.libreta.core.jsonObj
import dev.libreta.core.setBackground
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.WireUuid
import java.io.File

/** Builds `conformance/sync/<name>.json` (scenario DSL plus `setBackground`); Swift twin `LibretaSyncFixture`. */
class LibretaSyncFixture(home: File, name: String = "library") : AutoCloseable {
    val root = File(System.getProperty("libreta.conformance.dir"))
    val spec: JsonValue = JsonValue.parse(File(root, "sync/$name.json").readBytes())
    val run = ScenarioRun(home, root)
    val store: LibretaStore get() = run.store

    init {
        for (step in spec["steps"]?.arrayValue.orEmpty()) {
            if (step["do"]?.stringValue == "setBackground") {
                run.clock.advance(1000)
                val page = run.ref(step["page"])
                val bg = step["pdf"]?.let { PageBackground.Pdf(run.ref(it), step["pageIndex"]?.intValue ?: 0) }
                    ?: PageBackground.Image(run.ref(step["image"]))
                store.setBackground(bg, page)
                continue
            }
            val out = run.step(step)
            out["error"]?.let { throw LibretaException.invalid("fixture step ${step["do"]?.stringValue}: $it") }
        }
    }

    override fun close() = run.close()

    fun ref(label: String): String = run.ref("@$label".json)

    val exportLabels: List<String> get() = spec["export"]?.arrayValue.orEmpty().mapNotNull { it.stringValue }

    fun exportAll(exporter: LibretaSyncExporter): List<Pair<String, SyncExportedRevision>> = exportLabels.map { label ->
        val local = ref(label)
        val kind = if (store.folder(local) != null) SyncDocumentKind.FOLDER else SyncDocumentKind.NOTEBOOK
        val doc = exporter.logical(kind, local)
        label to exporter.export(doc, rev(label), emptyList(), AUTHOR, null)
    }

    companion object {
        val AUTHOR: WireUuid = LibretaSyncIdAllocator.derived("author:fixture")
        fun rev(label: String): WireUuid = LibretaSyncIdAllocator.derived("rev:$label")

        fun summary(exported: List<Pair<String, SyncExportedRevision>>): JsonValue = jsonObj(
            "documents" to jsonArr(
                exported.map { (label, r) ->
                    jsonObj(
                        "label" to label.json, "digest" to r.digest.value.json,
                        "manifest" to JsonValue.parse(r.manifestBytes),
                        "records" to jsonArr(
                            r.manifest.records.map { d ->
                                jsonObj(
                                    "id" to d.id.value.json, "type" to d.type.json,
                                    "payload" to JsonValue.parse(r.records[d.hash] ?: ByteArray(0)),
                                )
                            },
                        ),
                    )
                },
            ),
        )
    }
}
