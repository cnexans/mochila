@file:OptIn(dev.libreta.core.LibretaInternalApi::class)

package dev.lecturas.core

import dev.lecturas.core.conformance.LecturasConformance
import dev.libreta.core.CanonicalJson
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaClock
import dev.libreta.core.LibretaException
import dev.libreta.core.StrokePoint
import dev.libreta.core.pages
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The notes write side in Kotlin: `notes/scenarios/annotations.json` (D32 + undo / redo), the notes archive's
 * `.lecturas` round trip with its sheets, and the `.libreta` packages of `notes/libreta/` byte for byte.
 */
class NotesWritesTest {
    private val root = LecturasConformance.root

    private fun temp(clock: LibretaClock = LibretaClock.stepping(1_800_000_000_000)): Pair<Library, File> {
        val dir = java.nio.file.Files.createTempDirectory("lecturas-notes").toFile()
        dir.deleteOnExit()
        return Library(File(dir, "home"), clock) to dir
    }

    private fun importBasic(lib: Library, dir: File): Book {
        val input = File(dir, "basic.pdf")
        File(root, "files/basic.pdf").copyTo(input)
        val r = Importer.run(lib, listOf(input), ImportOptions(minimumFreeBytes = 0))
        Indexer(lib, "test").runAll()
        return r.first().book!!
    }

    @Test
    fun annotationsScenario() {
        val (lib, dir) = temp()
        val b = importBasic(lib, dir)
        val pt = TextSelection.positionedText(lib, b.id, 1)
        val session = AnnotationSession(lib, b.id)
        val doc = JsonValue.parse(File(root, "notes/scenarios/annotations.json").readBytes())
        val failures = ArrayList<String>()
        doc.objectValue!!["steps"]!!.arrayValue!!.forEachIndexed { i, step ->
            val s = step.objectValue!!
            val got: JsonValue = try {
                when (s["op"]?.stringValue) {
                    "highlight" -> {
                        val r = s["range"]!!.arrayValue!!.map { it.intValue!! }
                        session.perform(AnnotationOperation.HIGHLIGHT) {
                            Annotations.addHighlight(
                                lib, b.id, 1, r[0] until r[1], AnnotationColor.of(s["color"]?.stringValue ?: "") ?: AnnotationColor.YELLOW,
                                s["note"]?.stringValue ?: "", pt,
                            )
                        }
                    }
                    "recolor" -> {
                        val h = lib.highlights(b.id)[s["index"]?.intValue ?: 0]
                        session.perform(AnnotationOperation.HIGHLIGHT_COLOR) {
                            Annotations.updateHighlight(lib, h.id, AnnotationColor.of(s["color"]?.stringValue ?: ""), null)
                        }
                    }
                    "delete" -> {
                        val h = lib.highlights(b.id)[s["index"]?.intValue ?: 0]
                        session.perform(AnnotationOperation.HIGHLIGHT_DELETE) { Annotations.deleteHighlight(lib, h.id) }
                    }
                    "undo" -> session.undo()
                    "redo" -> session.redo()
                    else -> error("op")
                }
                JsonValue.Arr(lib.highlights(b.id).map { h ->
                    val a = h.anchor as HighlightAnchor.PdfText
                    JsonValue.Arr(listOf(JsonValue.Num(a.start.toDouble()), JsonValue.Num(a.end.toDouble()), JsonValue.Str(h.color.raw), JsonValue.Str(h.note)))
                })
            } catch (e: Throwable) {
                LecturasConformance.err(e)
            }
            if (got != s["out"]) failures += "paso $i ${s["op"]}: esperado ${s["out"]?.let { CanonicalJson.string(it) }}, obtenido ${CanonicalJson.string(got)}"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun bookmarksStickiesMarkersPersistAndUndo() {
        val (lib, dir) = temp()
        val b = importBasic(lib, dir)
        val session = AnnotationSession(lib, b.id)
        val m = session.perform(AnnotationOperation.BOOKMARK) { Annotations.toggleBookmark(lib, b.id, 2) }
        assertNotNull(m)
        val n = session.perform(AnnotationOperation.STICKY) { Annotations.addStickyNote(lib, b.id, 1, 300.0, 400.0, "Revisar", AnnotationColor.BLUE) }
        session.perform(AnnotationOperation.STICKY_INK) {
            Annotations.addStickyInk(lib, n.id, listOf((0 until 12).map { StrokePoint(20 + it * 12.0, 40 + (it % 3) * 8.0) }))
        }
        val pts = (0 until 30).map { StrokePoint(100 + it * 5.0, 200.0, 0.5) }
        val stroke = session.perform(AnnotationOperation.MARKER) { Annotations.addMarkerStroke(lib, b.id, 1, pts, AnnotationColor.GREEN, 18.0) }
        assertEquals(1, lib.markerStrokes(b.id).size)
        val erased = session.perform(AnnotationOperation.MARKER_ERASE) { Annotations.eraseMarkerStrokes(lib, b.id, 1, listOf(150.0 to 190.0, 150.0 to 210.0)) }
        assertEquals(listOf(stroke.id), erased)
        session.undo()
        assertEquals(1, lib.markerStrokes(b.id).size)
        assertEquals(1, lib.stickyNotes(b.id).single().strokes.size)
        assertEquals("Revisar", lib.stickyNotes(b.id).single().text)
        // Reopened from disk: everything is where it was.
        lib.close()
        val again = Library(lib.location.root, LibretaClock.stepping(1_900_000_000_000))
        assertEquals(2, again.bookmarks(b.id).single().locator.pdfPage)
        assertEquals(1, again.markerStrokes(b.id).size)
        assertEquals(AnnotationColor.BLUE, again.stickyNotes(b.id).single().color)
        // Search finds sticky text (notes_fts).
        assertTrue(Search.run(again, "Revisar").notes.any { it.kind == "sticky" })
        // An empty note closed is deleted.
        val empty = Annotations.addStickyNote(again, b.id, 3, 10.0, 10.0)
        assertTrue(Annotations.closeStickyNote(again, empty.id))
        again.close()
    }

    @Test
    fun sheetsCreateDeleteRestore() {
        val (lib, dir) = temp()
        val b = importBasic(lib, dir)
        val s3 = NotesSheets.createSheet(lib, b.id, SheetReference.pdf(3, null), text = "Tres")
        val s1 = NotesSheets.createSheet(lib, b.id, SheetReference.pdf(1, null), text = "Uno")
        assertEquals(listOf(s1.pageId, s3.pageId), lib.sheets(b.id).map { it.pageId })
        assertEquals("p. 3", s3.refLabel)
        // The notebook keeps position order.
        val store = lib.notesStore()
        val nb = NotesSheets.storedNotebookId(lib, b.id)!!
        assertEquals(NotesNotebook.notebookId(b.sha256), nb)
        assertEquals(listOf(s1.pageId, s3.pageId), store.pages(nb).map { it.id })
        NotesSheets.deleteSheet(lib, s1.pageId)
        assertEquals(listOf(s3.pageId), lib.sheets(b.id).map { it.pageId })
        NotesSheets.restoreSheet(lib, s1.pageId)
        assertEquals(2, lib.sheets(b.id).size)
        val empty = NotesSheets.createSheet(lib, b.id, SheetReference.pdf(2, null))
        assertTrue(NotesSheets.discardIfEmpty(lib, empty.pageId))
        assertFalse(NotesSheets.discardIfEmpty(lib, s3.pageId))
        assertEquals(SheetSendState.NEVER, NotesSheets.sendState(lib, s3.pageId))
        assertEquals(s3.pageId, NotesSheets.currentSheet(lib, b.id, SheetReference.pdf(3, null))?.pageId)
        assertTrue(Search.run(lib, "Tres").notes.any { it.kind == "sheet" })
    }

    @Test
    fun notesArchiveRoundTripAndPackages() {
        val archive = File(root, "notes/archives/notes.lecturas")
        val expected = File(root, "notes/libreta/sheets.libreta").readBytes()
        val expectedCopy = File(root, "notes/libreta/copy.libreta").readBytes()
        // The send time recorded in the expected packages (their reference elements' createdAt).
        fun time(bytes: ByteArray): Long = JsonValue.parse(bytes).objectValue!!["elements"]!!.arrayValue!!
            .last().objectValue!!["createdAt"]!!.doubleValue!!.toLong()
        val (lib0, dir) = temp()
        val r = LecturasArchive.importArchive(lib0, archive)
        val book = r.book
        assertEquals(4, lib0.sheets(book.id).size)
        // `.lecturas` export with the notes notebook: byte-identical to the archive.
        val out = File(dir, "again.lecturas")
        LecturasArchive.export(lib0, book.id, out)
        assertArrayEquals(archive.readBytes(), out.readBytes())
        lib0.close()
        // Packages at the recorded clock.
        val lib = Library(File(dir, "home"), LibretaClock { time(expected) })
        val p = LibretaPackages.export(lib, book.id, LibretaPackages.Scope.Changed, File(dir, "p.libreta"), record = false, channel = LibretaPackages.Channel.CLI)
        assertEquals(String(expected), String(p.file.readBytes()))
        lib.close()
        val lib2 = Library(File(dir, "home"), LibretaClock { time(expectedCopy) })
        val first = lib2.sheets(book.id).first()
        val c = LibretaPackages.export(lib2, book.id, LibretaPackages.Scope.Copies(listOf(first.pageId)), File(dir, "c.libreta"), record = true, channel = LibretaPackages.Channel.INTENT)
        assertEquals(String(expectedCopy), String(c.file.readBytes()))
        assertEquals(SheetSendState.SENT, NotesSheets.sendState(lib2, first.pageId))
        assertTrue(NotesSheets.sendCaption(lib2, book.id).startsWith("Van al cuaderno «Notas — "))
        // Nothing left to send for an empty scope.
        val e = runCatching { LibretaPackages.export(lib2, book.id, LibretaPackages.Scope.Sheets(listOf("nope")), File(dir, "x.libreta"), false, LibretaPackages.Channel.CLI) }
        assertTrue(e.exceptionOrNull() is LibretaException)
        lib2.close()
    }

    /**
     * Review round 2 (finding 8): merging a `.lecturas` with sheets into a book that already has a live notes notebook
     * appends the new sheets with LibretaCore's `appendPages` (A11, ids kept when free) instead of refusing (K9); sheets
     * both sides have are not duplicated and the notebook follows the sheets' order.
     */
    @Test
    fun mergeSheetsIntoALiveNotebook() {
        val archive = File(root, "notes/archives/notes.lecturas")
        val (a, dirA) = temp()
        val bookA = LecturasArchive.importArchive(a, archive).book
        val fromA = NotesSheets.createSheet(a, bookA.id, SheetReference.pdf(2, null), text = "Hoja de A")
        val exported = File(dirA, "a.lecturas")
        LecturasArchive.export(a, bookA.id, exported)
        a.close()
        val (b, _) = temp()
        val bookB = LecturasArchive.importArchive(b, archive).book
        val own = NotesSheets.createSheet(b, bookB.id, SheetReference.pdf(1, null), text = "Hoja de B")
        val r = LecturasArchive.importArchive(b, exported, merge = true)
        assertEquals(LecturasArchive.Outcome.MERGED, r.outcome)
        val sheets = b.sheets(bookB.id)
        assertEquals(6, sheets.size)
        assertEquals(1, sheets.count { it.pageId == fromA.pageId })
        assertTrue(sheets.any { it.pageId == own.pageId })
        val nb = NotesSheets.storedNotebookId(b, bookB.id)!!
        assertEquals(sheets.map { it.pageId }, b.notesStore().pages(nb).map { it.id })
        assertTrue(Search.run(b, "Hoja de A").notes.any { it.kind == "sheet" })
        // Merging the same archive again adds nothing.
        LecturasArchive.importArchive(b, exported, merge = true)
        assertEquals(6, b.sheets(bookB.id).size)
        b.close()
    }

    @Test
    fun pagePackageComposesThePage() {
        val (lib, dir) = temp()
        val b = importBasic(lib, dir)
        val p = LibretaPackages.export(lib, b.id, LibretaPackages.Scope.PdfPage(2), File(dir, "page.libreta"), record = true, channel = LibretaPackages.Channel.INTENT)
        val json = JsonValue.parse(p.file.readBytes()).objectValue!!
        assertEquals("page:${p.sendId}", json["append"]!!.objectValue!!["items"]!!.arrayValue!![0].objectValue!!["key"]!!.stringValue)
        val asset = java.util.Base64.getDecoder().decode(json["assets"]!!.arrayValue!![0].objectValue!!["data"]!!.stringValue!!)
        assertEquals("%PDF", String(asset.copyOfRange(0, 4)))
        // Libreta's Kotlin core reads the one-page PDF.
        assertEquals(1, dev.libreta.core.PdfImporter.open(asset).pageCount)
    }
}
