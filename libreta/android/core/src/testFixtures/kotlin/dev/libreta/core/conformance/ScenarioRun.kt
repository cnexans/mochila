package dev.libreta.core.conformance

import dev.libreta.core.AssetInspector
import dev.libreta.core.CanonicalJson
import dev.libreta.core.CoverSpec
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.HandwritingLayout
import dev.libreta.core.IdGenerator
import dev.libreta.core.ImageData
import dev.libreta.core.JsonReader
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaClock
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.NotebookFilter
import dev.libreta.core.NotebookSort
import dev.libreta.core.OperationKind
import dev.libreta.core.OperationLog
import dev.libreta.core.PageBackground
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperSpec
import dev.libreta.core.Rect
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.addElements
import dev.libreta.core.addPage
import dev.libreta.core.bringToFront
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.deleteFolderForever
import dev.libreta.core.deleteNotebookForever
import dev.libreta.core.deletePages
import dev.libreta.core.deletePagesForever
import dev.libreta.core.duplicateNotebook
import dev.libreta.core.duplicatePage
import dev.libreta.core.elements
import dev.libreta.core.exportNotebook
import dev.libreta.core.folders
import dev.libreta.core.importImage
import dev.libreta.core.importNotebook
import dev.libreta.core.insertHandwriting
import dev.libreta.core.insertPages
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import dev.libreta.core.markOpened
import dev.libreta.core.moveFolder
import dev.libreta.core.moveNotebook
import dev.libreta.core.movePages
import dev.libreta.core.notebooks
import dev.libreta.core.page
import dev.libreta.core.pages
import dev.libreta.core.removeElements
import dev.libreta.core.renameFolder
import dev.libreta.core.renameNotebook
import dev.libreta.core.replaceElements
import dev.libreta.core.replaceInkWithText
import dev.libreta.core.requireElement
import dev.libreta.core.requireNotebook
import dev.libreta.core.requirePage
import dev.libreta.core.restoreFolder
import dev.libreta.core.restoreNotebook
import dev.libreta.core.restorePages
import dev.libreta.core.runMaintenance
import dev.libreta.core.search
import dev.libreta.core.setBookmarked
import dev.libreta.core.setCover
import dev.libreta.core.setDefaultPaper
import dev.libreta.core.setFavorite
import dev.libreta.core.setPageText
import dev.libreta.core.setPaper
import dev.libreta.core.setPaperForAllPages
import dev.libreta.core.storeAsset
import dev.libreta.core.trash
import dev.libreta.core.trashFolder
import dev.libreta.core.trashNotebook
import dev.libreta.core.updateElements
import java.io.File
import java.util.Base64

/** A clock that only moves when told to (+1 ms per reading), like the Swift tests' `ManualClock`. */
class ManualClock(start: Long = 1_795_996_800_000) {
    private var value = start

    @Synchronized
    fun next(): Long {
        value += 1
        return value
    }

    @Synchronized
    fun advance(ms: Long) {
        value += ms
    }

    fun advanceDays(days: Long) = advance(days * 86_400_000L)

    val clock: LibretaClock get() = LibretaClock { next() }
}

/**
 * One scenario (conformance/README.md "Scenarios"; Swift `ScenarioRun`): a fresh library, steps run in order, each
 * step's output (or its error) recorded. Generated ids are named afterwards ([normalize]).
 */
class ScenarioRun(home: File, private val root: File) : AutoCloseable {
    val clock = ManualClock()
    val store = LibretaStore(home, clock.clock)

    /** label → id */
    private val labels = LinkedHashMap<String, String>()
    internal val archives = HashMap<String, ByteArray>()
    internal val logs = HashMap<String, OperationLog>()

    override fun close() = store.close()

    // MARK: References

    /** `@label` → id; `@label/N` → the Nth live page of notebook `label`; anything else verbatim. */
    fun ref(v: JsonValue?): String {
        val s = v?.stringValue ?: throw LibretaException.invalid("conformance: missing reference")
        if (!s.startsWith("@")) return s
        val body = s.substring(1)
        val slash = body.indexOf('/')
        if (slash >= 0) {
            val nb = ref(("@" + body.substring(0, slash)).json)
            val n = body.substring(slash + 1).toIntOrNull()
            val p = n?.let { store.page(nb, it) }
                ?: throw LibretaException(dev.libreta.core.LibretaErrorCode.NOT_FOUND, "conformance: no page $s")
            return p.id
        }
        return labels[body] ?: throw LibretaException.invalid("conformance: unknown label $s")
    }

    fun refs(v: JsonValue?): List<String> = (v?.arrayValue ?: emptyList()).map { ref(it) }

    fun optRef(v: JsonValue?): String? = if (v == null || v.isNull) null else ref(v)

    internal fun label(step: JsonValue, id: String) {
        step["as"]?.stringValue?.let { labels[it] = id }
    }

    fun position(v: JsonValue?): PagePosition {
        if (v == null || v.isNull) return PagePosition.End
        if (v.stringValue == "start") return PagePosition.Start
        if (v.stringValue == "end") return PagePosition.End
        v["after"]?.let { return PagePosition.After(ref(it)) }
        v["before"]?.let { return PagePosition.Before(ref(it)) }
        throw LibretaException.invalid("conformance: bad position")
    }

    private fun logFor(nb: String, session: String): OperationLog =
        logs.getOrPut("$nb/$session") { OperationLog(store, nb, session) }

    /** Runs `body` directly, or through the operation log of `session` when the step names one. */
    private fun <T> maybeLogged(step: JsonValue, notebook: () -> String, kind: OperationKind, body: () -> T): Pair<T, JsonValue> {
        val session = step["session"]?.stringValue ?: return body() to JsonValue.Null
        val r = logFor(notebook(), session).perform(kind, body)
        return r.value to (r.record?.json() ?: JsonValue.Null)
    }

    private fun log(step: JsonValue): OperationLog = logFor(ref(step["notebook"]), step["session"]?.stringValue ?: "s")

    private fun notebookOf(page: String): String = store.requirePage(page).notebookId

    // MARK: Steps

    fun step(step: JsonValue): JsonValue {
        clock.advance(1000)
        return try {
            run(step)
        } catch (e: LibretaException) {
            Conformance.errorJson(e)
        } catch (t: Exception) {
            Conformance.errorJson(LibretaException.wrap(t))
        }
    }

    private fun op(rec: JsonValue, vararg more: Pair<String, JsonValue>): JsonValue =
        JsonValue.Obj(linkedMapOf(*more, "op" to rec))

    private fun run(s: JsonValue): JsonValue {
        val d = s["do"]?.stringValue ?: ""
        return when (d) {
            // Folders
            "createFolder" -> {
                val f = store.createFolder(s["title"]?.stringValue ?: "", optRef(s["parent"]))
                label(s, f.id)
                f.json
            }
            "renameFolder" -> store.renameFolder(ref(s["folder"]), s["title"]?.stringValue ?: "").json
            "moveFolder" -> store.moveFolder(ref(s["folder"]), optRef(s["parent"])).json
            "trashFolder" -> { store.trashFolder(ref(s["folder"])); JsonValue.Null }
            "restoreFolder" -> { store.restoreFolder(ref(s["folder"])); JsonValue.Null }
            "deleteFolderForever" -> { store.deleteFolderForever(ref(s["folder"])); JsonValue.Null }
            "folders" -> JsonValue.Arr(store.folders(optRef(s["parent"])).map { it.json })

            // Notebooks
            "createNotebook" -> {
                val n = store.createNotebook(
                    s["title"]?.stringValue ?: "", optRef(s["folder"]),
                    s["cover"]?.let { CoverSpec.fromJson(it) } ?: CoverSpec.default,
                    s["paper"]?.let { PaperSpec.fromJson(it) } ?: PaperSpec.default,
                )
                label(s, n.id)
                n.json
            }
            "renameNotebook" -> store.renameNotebook(ref(s["notebook"]), s["title"]?.stringValue ?: "").json
            "moveNotebook" -> store.moveNotebook(ref(s["notebook"]), optRef(s["folder"])).json
            "setFavorite" -> store.setFavorite(ref(s["notebook"]), s["value"]?.boolValue ?: true).json
            "setCover" -> store.setCover(ref(s["notebook"]), CoverSpec.fromJson(s["cover"])).json
            "setDefaultPaper" -> store.setDefaultPaper(ref(s["notebook"]), PaperSpec.fromJson(s["paper"])).json
            "duplicateNotebook" -> {
                val n = store.duplicateNotebook(ref(s["notebook"]))
                label(s, n.id)
                n.json
            }
            "trashNotebook" -> { store.trashNotebook(ref(s["notebook"])); JsonValue.Null }
            "restoreNotebook" -> { store.restoreNotebook(ref(s["notebook"])); JsonValue.Null }
            "deleteNotebookForever" -> { store.deleteNotebookForever(ref(s["notebook"])); JsonValue.Null }
            "markOpened" -> {
                store.markOpened(ref(s["notebook"]), optRef(s["page"]))
                store.requireNotebook(ref(s["notebook"])).json
            }
            "notebooks" -> {
                val filter = when (s["filter"]?.stringValue ?: "all") {
                    "favorites" -> NotebookFilter.Favorites
                    "recent" -> NotebookFilter.Recent(s["limit"]?.intValue ?: 20)
                    "trash" -> NotebookFilter.Trash
                    "folder" -> NotebookFilter.InFolder(optRef(s["folder"]))
                    else -> NotebookFilter.All
                }
                val sort = NotebookSort.of(s["sort"]?.stringValue ?: "modified") ?: NotebookSort.MODIFIED
                JsonValue.Arr(
                    store.notebooks(filter, sort).map { x ->
                        jsonObj(
                            "id" to x.notebook.id.json, "title" to x.notebook.title.json, "pageCount" to x.pageCount.json,
                            "firstPage" to JsonValue.str(x.firstPage?.id),
                        )
                    },
                )
            }
            "notebook" -> store.requireNotebook(ref(s["notebook"])).json

            // Pages
            "addPage" -> {
                val nb = ref(s["notebook"])
                val paper = s["paper"]?.let { PaperSpec.fromJson(it) }
                val pos = position(s["position"])
                val (p, rec) = maybeLogged(s, { nb }, OperationKind.ADD_PAGE) { store.addPage(nb, pos, paper) }
                label(s, p.id)
                op(rec, "page" to p.json)
            }
            "insertPages" -> {
                val nb = ref(s["notebook"])
                val specs = (s["pages"]?.arrayValue ?: emptyList()).map {
                    PaperSpec.fromJson(it["paper"]) to PageBackground.fromJson(it["background"])
                }
                JsonValue.Arr(store.insertPages(nb, position(s["position"]), specs).map { it.json })
            }
            "duplicatePage" -> {
                val pid = ref(s["page"])
                val (p, rec) = maybeLogged(s, { notebookOf(pid) }, OperationKind.DUPLICATE_PAGE) { store.duplicatePage(pid) }
                label(s, p.id)
                op(rec, "page" to p.json)
            }
            "deletePages" -> {
                val ids = refs(s["pages"])
                val (_, rec) = maybeLogged(s, { notebookOf(ids.firstOrNull() ?: "") }, OperationKind.DELETE_PAGE) { store.deletePages(ids) }
                op(rec)
            }
            "restorePages" -> { store.restorePages(refs(s["pages"])); JsonValue.Null }
            "deletePagesForever" -> { store.deletePagesForever(refs(s["pages"])); JsonValue.Null }
            "movePages" -> {
                val ids = refs(s["pages"])
                val pos = position(s["position"])
                val (_, rec) = maybeLogged(s, { notebookOf(ids.firstOrNull() ?: "") }, OperationKind.MOVE_PAGE) { store.movePages(ids, pos) }
                op(rec)
            }
            "setBookmarked" -> {
                val pid = ref(s["page"])
                val (_, rec) = maybeLogged(s, { notebookOf(pid) }, OperationKind.BOOKMARK) {
                    store.setBookmarked(pid, s["value"]?.boolValue ?: true)
                }
                op(rec)
            }
            "setPaper" -> {
                val ids = refs(s["pages"])
                val (_, rec) = maybeLogged(s, { notebookOf(ids.firstOrNull() ?: "") }, OperationKind.PAPER) {
                    store.setPaper(StoragePure.paperChange(s["change"]), ids)
                }
                op(rec)
            }
            "setPaperAll" -> {
                val nb = ref(s["notebook"])
                val (_, rec) = maybeLogged(s, { nb }, OperationKind.PAPER) {
                    store.setPaperForAllPages(StoragePure.paperChange(s["change"]), nb)
                }
                op(rec)
            }
            "setPageText" -> { store.setPageText(ref(s["page"]), s["text"]?.stringValue ?: ""); JsonValue.Null }
            "pages" -> JsonValue.Arr(store.pages(ref(s["notebook"]), s["includeDeleted"]?.boolValue ?: false).map { it.json })

            // Elements
            "addElements" -> {
                val pid = ref(s["page"])
                val contents = (s["elements"]?.arrayValue ?: emptyList()).map(::content)
                val (els, rec) = maybeLogged(s, { notebookOf(pid) }, OperationKind.ADD) { store.addElements(contents, pid) }
                s["as"]?.arrayValue?.let { names -> names.zip(els).forEach { (n, e) -> n.stringValue?.let { labels[it] = e.id } } }
                op(rec, "elements" to JsonValue.Arr(els.map(::elementJson)))
            }
            "updateElement" -> {
                var e = store.requireElement(ref(s["element"]))
                s["content"]?.let { e = e.copy(content = content(it)) }
                s["page"]?.let { e = e.copy(pageId = ref(it)) }
                s["zKey"]?.stringValue?.let { e = e.copy(zKey = it) }
                val target = e
                val (els, rec) = maybeLogged(s, { notebookOf(target.pageId) }, OperationKind.TRANSFORM) { store.updateElements(listOf(target)) }
                op(rec, "elements" to JsonValue.Arr(els.map(::elementJson)))
            }
            "removeElements" -> {
                val ids = refs(s["elements"])
                val pageHint = ids.firstOrNull()?.let { store.requireElement(it).pageId }
                val (_, rec) = maybeLogged(s, { notebookOf(pageHint ?: "") }, OperationKind.REMOVE) { store.removeElements(ids) }
                op(rec)
            }
            "replaceElements" -> {
                val ids = refs(s["elements"])
                val pid = ref(s["page"])
                val contents = (s["with"]?.arrayValue ?: emptyList()).map(::content)
                val (els, rec) = maybeLogged(s, { notebookOf(pid) }, OperationKind.ERASE) { store.replaceElements(ids, contents, pid) }
                op(rec, "elements" to JsonValue.Arr(els.map(::elementJson)))
            }
            "bringToFront" -> { store.bringToFront(refs(s["elements"])); JsonValue.Null }
            // «Escritura a texto» (one operation each, through the session's log)
            "replaceInkWithText" -> {
                val e = log(s).replaceInkWithText(
                    refs(s["strokes"]), TextData.fromJson(s["data"]), ref(s["page"]), s["keepInk"]?.boolValue ?: false,
                )
                label(s, e.id)
                jsonObj("element" to elementJson(e))
            }
            "insertHandwriting" -> {
                var e = store.requireElement(ref(s["element"]))
                val c = e.content
                if (c is ElementContent.Text) {
                    val markdown = HandwritingLayout.inserting(s["text"]?.stringValue ?: "", c.data.markdown, c.data.mode, s["index"]?.intValue)
                    e = e.copy(content = ElementContent.Text(c.data.copy(markdown = markdown)))
                }
                jsonObj("element" to elementJson(log(s).insertHandwriting(refs(s["strokes"]), e)))
            }
            "elements" -> JsonValue.Arr(store.elements(ref(s["page"])).map(::elementJson))
            "elementsIn" -> {
                val r = JsonReader(s["rect"], "rect")
                val rect = Rect(r.double("x"), r.double("y"), r.double("w"), r.double("h"))
                JsonValue.Arr(store.elements(ref(s["page"]), rect).map { it.id.json })
            }

            // Undo
            "undo" -> log(s).undo().json()
            "redo" -> log(s).redo().json()
            "undoLog" -> JsonValue.Arr(
                OperationLog.entries(store, ref(s["notebook"]), s["session"]?.stringValue)
                    .map { it.json(s["changes"]?.boolValue ?: false) },
            )

            // Assets
            "importImage" -> {
                val a = store.importImage(File(root, ref(s["file"])).readBytes())
                label(s, a.id)
                a.json
            }
            "storeFile" -> {
                val data = File(root, ref(s["file"])).readBytes()
                val mime = AssetInspector.mimeType(data)
                val a = store.storeAsset(data, mime, pageCount = if (mime == "application/pdf") AssetInspector.pdfPageCount(data) else null)
                label(s, a.id)
                a.json
            }
            "assets" -> StoreAccess.allAssets(store)

            // Search / trash / maintenance
            "search" -> JsonValue.Arr(store.search(s["query"]?.stringValue ?: "", s["limit"]?.intValue ?: 50).map { it.json })
            "trash" -> {
                val t = store.trash()
                jsonObj(
                    "folders" to JsonValue.Arr(t.folders.map { it.id.json }),
                    "notebooks" to JsonValue.Arr(t.notebooks.map { it.id.json }),
                    "pages" to JsonValue.Arr(t.pages.map { it.id.json }),
                )
            }
            "advanceDays" -> { clock.advanceDays((s["days"]?.intValue ?: 0).toLong()); JsonValue.Null }
            "maintenance" -> {
                val r = store.runMaintenance()
                jsonObj(
                    "purgedFolders" to r.purgedFolders.json, "purgedNotebooks" to r.purgedNotebooks.json,
                    "purgedPages" to r.purgedPages.json, "prunedOperations" to r.prunedOperations.json,
                    "deletedAssets" to r.deletedAssets.json,
                )
            }

            // Exchange
            "exportNotebook" -> {
                val data = store.exportNotebook(ref(s["notebook"]))
                s["as"]?.stringValue?.let { archives[it] = data }
                summarize(JsonValue.parse(data))
            }
            "exportBytes" -> {
                val data = store.exportNotebook(ref(s["notebook"]))
                val expected = File(root, s["file"]?.stringValue ?: "").readBytes()
                jsonObj("equal" to data.contentEquals(expected).json, "size" to data.size.json)
            }
            "importArchive" -> {
                val a = s["archive"]?.stringValue?.let { archives[it] }
                val data = when {
                    a != null -> a
                    s["file"]?.stringValue != null -> File(root, s["file"]!!.stringValue!!).readBytes()
                    s["text"]?.stringValue != null -> s["text"]!!.stringValue!!.toByteArray(Charsets.UTF_8)
                    s["json"] != null -> CanonicalJson.bytes(s["json"]!!)
                    else -> throw LibretaException.invalid("conformance: importArchive needs archive, file, text or json")
                }
                val r = store.importNotebook(data, optRef(s["folder"]), s["preservingIds"]?.boolValue ?: false)
                label(s, r.notebook.id)
                jsonObj(
                    "notebook" to r.notebook.json, "pageCount" to r.pageCount.json, "elementCount" to r.elementCount.json,
                    "assetCount" to r.assetCount.json,
                )
            }
            // Receiving from other apps (ReceiveConformance.kt).
            else -> receiveStep(s, root, archives) { label(s, it) }
                // Sending apps and permanent deletion (SendersConformance.kt).
                ?: sendersStep(s, root)
                ?: throw LibretaException.invalid("conformance: unknown step $d")
        }
    }

    /** Element content from a step: `{kind:"stroke", style, points}`, `{kind:"text", data}`, `{kind:"image", data}`. */
    private fun content(v: JsonValue): ElementContent = when (v["kind"]?.stringValue) {
        "stroke" -> ElementContent.stroke(StrokeStyle.fromJson(v["style"]), StoragePure.points(v["points"]))
        "text" -> ElementContent.Text(TextData.fromJson(v["data"]))
        "image" -> {
            val d = LinkedHashMap(v["data"]?.objectValue ?: emptyMap())
            val a = d["assetId"]?.stringValue
            if (a != null && a.startsWith("@")) d["assetId"] = ref(a.json).json
            ElementContent.Image(ImageData.fromJson(JsonValue.Obj(d)))
        }
        else -> throw LibretaException.invalid("conformance: bad element kind")
    }

    private fun elementJson(e: Element): JsonValue {
        val o = LinkedHashMap(e.json.objectValue ?: emptyMap())
        o["bounds"] = e.bounds.json
        return JsonValue.Obj(o)
    }

    /** Archive JSON with asset bytes replaced by their size. */
    internal fun summarize(archive: JsonValue): JsonValue {
        val o = archive.objectValue ?: return archive
        val assets = (o["assets"]?.arrayValue ?: emptyList()).map { a ->
            val x = LinkedHashMap(a.objectValue ?: emptyMap())
            x["data"]?.stringValue?.let { d ->
                val n = try { Base64.getDecoder().decode(d).size } catch (e: IllegalArgumentException) { -1 }
                x["data"] = "<$n bytes>".json
            }
            JsonValue.Obj(x)
        }
        return JsonValue.Obj(o + ("assets" to JsonValue.Arr(assets)))
    }

    // MARK: Normalization

    /**
     * Timestamps → "@t" (null stays null); ids → "@label" or "@id1", "@id2"… by first appearance (keys in canonical
     * order); `seq` / `targetSeq` kept.
     */
    fun normalize(v: JsonValue): JsonValue {
        val names = HashMap<String, String>()
        for ((l, id) in labels) names[id] = "@$l"
        var counter = 0
        fun name(s: String): String {
            if (!IdGenerator.isId(s)) return s
            names[s]?.let { return it }
            counter += 1
            val n = "@id$counter"
            names[s] = n
            return n
        }
        fun walk(v: JsonValue): JsonValue = when (v) {
            is JsonValue.Str -> name(v.value).json
            is JsonValue.Arr -> JsonValue.Arr(v.items.map { walk(it) })
            is JsonValue.Obj -> {
                val out = LinkedHashMap<String, JsonValue>()
                for (k in CanonicalJson.sortedKeys(v.fields)) {
                    val value = v.fields.getValue(k)
                    if (k in TIMESTAMP_KEYS && value is JsonValue.Num) {
                        out[name(k)] = "@t".json
                        continue
                    }
                    out[name(k)] = walk(value)
                }
                JsonValue.Obj(out)
            }
            else -> v
        }
        return walk(v)
    }

    companion object {
        val TIMESTAMP_KEYS = setOf("createdAt", "updatedAt", "openedAt", "deletedAt")
    }
}
