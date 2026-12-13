@file:OptIn(dev.libreta.core.LibretaInternalApi::class)

package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import dev.libreta.core.CanonicalJson
import dev.libreta.core.ElementContent
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.NotebookFilter
import dev.libreta.core.PagePosition
import dev.libreta.core.PdfObjectIndex
import dev.libreta.core.StrokePoint
import dev.libreta.core.addPage
import dev.libreta.core.createNotebook
import dev.libreta.core.notebooks
import dev.libreta.core.pages
import dev.libreta.core.purgePages
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Notes/AnnotatedPDF.swift and `NotesNotebook.reconcile` in Kotlin: `notes/pdf/annotated.json` (one cross-reference
 * kind each, byte-identical `annotated-<name>.pdf`), `notes/pdf/annotated-table.pdf` from `notes/archives/notes.lecturas`
 * with its sheets, and `notes/scenarios/sheets.json` (create / delete / restore / purge / check / reconcile).
 */
class AnnotatedPdfTest {
    private val root = LecturasConformance.root
    private val clock = 1_800_000_000_000L

    private fun importBasic(t: TempLibrary): Book {
        val r = Importer.run(t.library, listOf(File(root, "files/basic.pdf")), ImportOptions(minimumFreeBytes = 0))
        Indexer(t.library, "test").runAll()
        return r.first().book!!
    }

    @Test
    fun annotatedCases() {
        val doc = JsonValue.parse(File(root, "notes/pdf/annotated.json").readBytes())
        val failures = ArrayList<String>()
        for (c in doc.objectValue!!["cases"]!!.arrayValue!!) {
            val o = c.objectValue!!
            val name = o["name"]!!.stringValue!!
            TempLibrary(clock).use { t ->
                val r = Importer.run(t.library, listOf(File(root, "notes/files/${o["file"]!!.stringValue}")), ImportOptions(minimumFreeBytes = 0))
                val b = r.first().book ?: error("$name: ${r.first().label}")
                insert(t.library, b.id, c)
                val out = File(t.root, "out.pdf")
                val w = AnnotatedPdf.write(t.library, b.id, out)
                val data = out.readBytes()
                val got = linkedMapOf<String, JsonValue>("incremental" to JsonValue.Bool(w.incremental), "items" to JsonValue.Num(w.items.toDouble()))
                if (w.incremental) {
                    got["sha256"] = JsonValue.Str(w.sha256)
                    val index = PdfObjectIndex.read(data)
                    assertTrue("$name: ${index.problems}", index.verified)
                    got["section"] = JsonValue.Str(index.lastSection.raw)
                    got["annots"] = JsonValue.Arr(index.pages.map { JsonValue.Num(it.annots.size.toDouble()) })
                    val pinned = File(root, "notes/pdf/annotated-$name.pdf")
                    if (!data.contentEquals(pinned.readBytes())) failures += "notes/pdf/annotated-$name.pdf no es idéntico byte a byte"
                } else {
                    // Swift counts the redrawn pages with CoreGraphics; here the composed file's page tree.
                    got["pages"] = JsonValue.Num(PdfBook.openFile(out).use { it.pageCount }.toDouble())
                }
                val want = o["out"]
                if (want != JsonValue.Obj(got)) {
                    failures += "notes/pdf/annotated.json $name: esperado ${want?.let { CanonicalJson.string(it) }}, obtenido ${CanonicalJson.string(JsonValue.Obj(got))}"
                }
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun annotatedArchiveWithSheets() {
        TempLibrary(clock).use { t ->
            val r = LecturasArchive.importArchive(t.library, File(root, "notes/archives/notes.lecturas"))
            val out = File(t.root, "a.pdf")
            val w = AnnotatedPdf.write(t.library, r.book.id, out, includeSheets = true)
            assertTrue(w.incremental)
            assertArrayEquals("notes/pdf/annotated-table.pdf", File(root, "notes/pdf/annotated-table.pdf").readBytes(), out.readBytes())
        }
    }

    @Test
    fun nothingToExportAndEpubRefused() {
        TempLibrary(clock).use { t ->
            val b = importBasic(t)
            val e = runCatching { AnnotatedPdf.write(t.library, b.id, File(t.root, "x.pdf")) }.exceptionOrNull() as LibretaException
            assertEquals("El libro no tiene anotaciones para exportar", e.message)
        }
    }

    @Test
    fun sheetsScenario() {
        TempLibrary(clock).use { t ->
            val lib = t.library
            val b = importBasic(t)
            val names = HashMap<String, String>()
            val ids = ArrayList<String>()
            fun name(id: String): String = names.getOrPut(id) { "s${names.size}" }
            val doc = JsonValue.parse(File(root, "notes/scenarios/sheets.json").readBytes())
            val failures = ArrayList<String>()
            doc.objectValue!!["steps"]!!.arrayValue!!.forEachIndexed { i, step ->
                val s = step.objectValue!!
                fun id() = ids[s["sheet"]?.intValue ?: 0]
                val got: JsonValue = try {
                    var findings: List<String> = emptyList()
                    val store = lib.notesStore()
                    val nb = NotesNotebook.notebookId(b.sha256)
                    when (s["op"]?.stringValue) {
                        "create" -> {
                            val ref = s["page"]?.intValue?.let { SheetReference.pdf(it, null) }
                            val sheet = NotesSheets.createSheet(lib, b.id, ref, text = s["text"]?.stringValue)
                            ids += sheet.pageId; name(sheet.pageId)
                        }
                        "delete" -> NotesSheets.deleteSheet(lib, id())
                        "restore" -> NotesSheets.restoreSheet(lib, id())
                        "purge" -> NotesSheets.purgeDeleted(lib)
                        "discardIfEmpty" -> NotesSheets.discardIfEmpty(lib, id())
                        "breakMissingPage" -> store.purgePages(listOf(id()))
                        "breakOrphanPage" -> { val p = store.addPage(nb, PagePosition.Start); ids += p.id; name(p.id) }
                        "breakOrphanNotebook" -> store.createNotebook("suelto")
                        "check" -> findings = NotesReconcile.reconcile(lib, repair = false).map { it.kind }
                        "reconcile" -> findings = NotesReconcile.reconcile(lib, repair = true).map { it.kind }
                        else -> error("op")
                    }
                    val sheets = lib.sheets(b.id).map { JsonValue.Arr(listOf(JsonValue.Str(name(it.pageId)), JsonValue.Str(it.refLabel), JsonValue.Num(it.position))) }
                    val order = runCatching { store.pages(nb).map { JsonValue.Str(name(it.id)) } }.getOrDefault(emptyList())
                    JsonValue.Obj(
                        linkedMapOf(
                            "sheets" to JsonValue.Arr(sheets), "order" to JsonValue.Arr(order), "findings" to JsonValue.Arr(findings.map { JsonValue.Str(it) }),
                            "notebooks" to JsonValue.Num(store.notebooks(NotebookFilter.All).size.toDouble()),
                        ),
                    )
                } catch (e: Throwable) {
                    LecturasConformance.err(e)
                }
                if (got != s["out"]) failures += "paso $i ${s["op"]}: esperado ${s["out"]?.let { CanonicalJson.string(it) }}, obtenido ${CanonicalJson.string(got)}"
            }
            assertTrue(failures.joinToString("\n"), failures.isEmpty())
            // check() includes the reconciliation and reports a clean library.
            assertEquals(emptyList<String>(), lib.check().map { it.kind })
        }
    }

    /** The Swift runner's `insert`: a case's annotations with their ids and times. */
    private fun insert(lib: Library, bookId: String, c: JsonValue) {
        val o = c.objectValue!!
        lib.write {
            for (h in o["highlights"]?.arrayValue ?: emptyList()) {
                val anchor = HighlightAnchor.fromJson(h.objectValue!!["anchor"])
                val page = when (anchor) { is HighlightAnchor.PdfText -> anchor.page; is HighlightAnchor.PdfRect -> anchor.page; else -> 1 }
                lib.db.run(
                    "INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, '', ?, ?, ?)",
                    h.objectValue!!["id"]?.stringValue ?: "", bookId, CanonicalJson.string(anchor.json), page.toDouble(),
                    h.objectValue!!["color"]?.stringValue ?: "yellow", h.objectValue!!["note"]?.stringValue ?: "", clock, clock,
                )
            }
            for (m in o["markers"]?.arrayValue ?: emptyList()) {
                val mo = m.objectValue!!
                val pts = (mo["points"]?.arrayValue ?: emptyList()).map { p -> p.arrayValue!!.map { it.doubleValue!! } }.map { StrokePoint(it[0], it[1]) }
                val style = Annotations.markerStyle(AnnotationColor.of(mo["color"]?.stringValue ?: "") ?: AnnotationColor.YELLOW, mo["width"]?.doubleValue ?: 18.0)
                val content = ElementContent.stroke(style, pts)
                val bounds = content.bounds()
                val page = mo["page"] ?: JsonValue.Num(1.0)
                lib.db.run(
                    "INSERT INTO marker_strokes (id, book_id, anchor_json, position, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at)\n" +
                        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    mo["id"]?.stringValue ?: "", bookId, CanonicalJson.string(JsonValue.Obj(linkedMapOf("kind" to JsonValue.Str("pdf"), "page" to page))),
                    page.doubleValue ?: 1.0, CanonicalJson.string(style.json), content.strokeBlob ?: ByteArray(0),
                    bounds.minX, bounds.minY, bounds.maxX, bounds.maxY, clock, clock,
                )
            }
            for (s in o["stickies"]?.arrayValue ?: emptyList()) {
                val so = s.objectValue!!
                val anchor = JsonValue.Obj(
                    linkedMapOf(
                        "kind" to JsonValue.Str("pdf"), "page" to (so["page"] ?: JsonValue.Num(1.0)), "x" to (so["x"] ?: JsonValue.Num(0.0)),
                        "y" to (so["y"] ?: JsonValue.Num(0.0)), "pinned" to (so["pinned"] ?: JsonValue.Bool(false)),
                    ),
                )
                lib.db.run(
                    "INSERT INTO sticky_notes (id, book_id, anchor_json, position, color, text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    so["id"]?.stringValue ?: "", bookId, CanonicalJson.string(anchor), so["page"]?.doubleValue ?: 1.0,
                    so["color"]?.stringValue ?: "yellow", so["text"]?.stringValue ?: "", clock, clock,
                )
            }
        }
    }
}
