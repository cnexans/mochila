@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.ArchiveAppend
import dev.libreta.core.CanonicalJson
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.LibretaStore
import dev.libreta.core.Limits
import dev.libreta.core.OperationLog
import dev.libreta.core.PdfSource
import dev.libreta.core.Page
import dev.libreta.core.PageBackground
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperChange
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.PdfComposer
import dev.libreta.core.Rect
import dev.libreta.core.SortKey
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.TextFont
import dev.libreta.core.TextMode
import dev.libreta.core.addElements
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import dev.libreta.core.exportPages
import dev.libreta.core.insertPages
import dev.libreta.core.notebook
import dev.libreta.core.page
import dev.libreta.core.pages
import dev.libreta.core.purgeNotebook
import dev.libreta.core.purgePages
import dev.libreta.core.requirePage
import dev.libreta.core.setPaper
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Base64

// The store side of Notes/NotesNotebook.swift (create / delete / restore / purge sheets, content hashes, send state,
// the editing log) and Notes/LibretaPackage.swift (`.libreta` packages for Libreta, send records), on LibretaCore's
// Kotlin store. Byte-identical sheet packages with Swift for the same library state and clock (`notes/libreta/*`).

/** The three papers of a sheet (docs/SPEC.md «Notes»). */
enum class SheetPaper(val raw: String, val template: PaperTemplate, val displayName: String) {
    RAYADO("rayado", PaperTemplate.RULED_MEDIUM, "Rayado"),
    CUADRICULADO("cuadriculado", PaperTemplate.GRID_5, "Cuadriculado"),
    LISO("liso", PaperTemplate.BLANK, "Liso");

    companion object {
        fun of(template: PaperTemplate): SheetPaper? = entries.firstOrNull { it.template == template }
    }
}

/** SplitMix64: deterministic strokes for tests (the same sequence as Swift's `SeededRandom` for a seed). */
class SeededRandom(seed: Long) {
    private var state = seed

    fun next(): Long {
        state += -0x61c8864680b583ebL
        var z = state
        z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
        z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
        return z xor (z ushr 31)
    }

    fun unit(): Double = (next() ushr 11).toDouble() / (1L shl 53).toDouble()

    /** A wandering stroke of 20…59 points inside a `width` × `height` area (40 pt margins), 8 ms apart. */
    fun stroke(width: Double, height: Double, step: Double = 2.5): List<StrokePoint> {
        val count = 20 + java.lang.Long.remainderUnsigned(next(), 40).toInt()
        val m = minOf(40.0, minOf(width, height) / 4)
        var x = m + unit() * maxOf(1.0, width - 2 * m)
        var y = m + unit() * maxOf(1.0, height - 2 * m)
        var angle = unit() * 2 * Math.PI
        val out = ArrayList<StrokePoint>()
        for (i in 0 until count) {
            angle += (unit() - 0.5) * 0.6
            x = minOf(maxOf(x + Math.cos(angle) * step, 0.0), width)
            y = minOf(maxOf(y + Math.sin(angle) * step, 0.0), height)
            out.add(StrokePoint(x, y, 0.3 + unit() * 0.6, unit() * 60, unit() * 360, i * 8.0))
        }
        return out
    }
}

/** The book's notes notebook on LibretaCore pages (D34–D39, D47): two stores, one protocol (D38). */
object NotesSheets {
    /** Displayed size of a PDF page (points, `/Rotate` applied). */
    fun pageSize(library: Library, book: Book, page: Int): Pair<Double, Double> = PdfBook.open(library, book.id).use { pdf ->
        val s = pdf.pageSize(page)
        if (!(s.first > 0 && s.second > 0)) throw Errors.invalid("La página $page no se puede leer")
        s
    }

    /** The paper of a new sheet: template, white, and the referenced PDF page's size (EPUB: A5). */
    fun paperSpec(library: Library, book: Book, reference: SheetReference?, paper: SheetPaper): PaperSpec {
        if (book.format == BookFormat.PDF) {
            val (w, h) = pageSize(library, book, reference?.pdfPage ?: 1)
            val size = NotesNotebook.sheetSize(w, h).first
            return PaperSpec.custom(paper.template, PaperColor.WHITE, size.width, size.height)
        }
        return PaperSpec.custom(paper.template, PaperColor.WHITE, NotesNotebook.epubSize.width, NotesNotebook.epubSize.height)
    }

    /** The book's notebook id when it has one (`book_notebooks`). */
    fun storedNotebookId(library: Library, bookId: String): String? =
        library.db.queryOne("SELECT notebook_id FROM book_notebooks WHERE book_id = ?", bookId)?.string("notebook_id")

    /**
     * Creates a sheet: a LibretaCore page of the book's notebook (created with the first sheet) inserted where its
     * `position` puts it (after sheets of the same position), then its `sheets` row. Optional plain `text` box and
     * `randomStrokes` seeded ballpoint strokes (tests).
     */
    fun createSheet(
        library: Library, bookId: String, reference: SheetReference?, paper: SheetPaper = SheetPaper.RAYADO, text: String? = null,
        randomStrokes: Int = 0, seed: Long = 1, letter: Boolean = false,
    ): Sheet {
        if (randomStrokes !in 0..10_000) throw Errors.invalid("--random entre 0 y 10000")
        val book = library.requireBook(bookId)
        reference?.pdfPage?.let { Annotations.checkPage(book, it) }
        val spec = if (letter) PaperSpec.custom(paper.template, PaperColor.WHITE, 612.0, 792.0) else paperSpec(library, book, reference, paper)
        val position = reference?.position ?: 0.0
        val store = library.notesStore()
        val nbId = NotesNotebook.notebookId(book.sha256)
        val existingNotebook = store.notebook(nbId)
        val page: Page = if (existingNotebook != null && existingNotebook.deletedAt == null) {
            val live = library.db.query("SELECT page_id, position, created_at FROM sheets WHERE book_id = ? AND deleted_at IS NULL", bookId)
            val existing = store.pages(nbId).map { it.id }.toHashSet()
            val next = live.filter { (it.string("page_id") ?: "") in existing && (it.double("position") ?: 0.0) > position }
                .minWithOrNull(annotationOrder { Triple(it.double("position") ?: 0.0, it.long("created_at") ?: 0, it.string("page_id") ?: "") })
            val at = next?.string("page_id")?.let { PagePosition.Before(it) } ?: PagePosition.End
            store.insertPages(nbId, at, listOf(spec to PageBackground.None))[0]
        } else {
            if (existingNotebook != null) store.purgeNotebook(nbId)
            store.createNotebook(nbId, NotesNotebook.title(book.title), NotesNotebook.cover(book.title, book.cover.color), spec).second
        }
        val contents = ArrayList<ElementContent>()
        if (!text.isNullOrEmpty()) {
            contents.add(ElementContent.Text(TextData(Rect(36.0, 36.0, maxOf(40.0, spec.width - 72), 60.0), TextKey.nfc(text), TextMode.PLAIN, size = 16.0)))
        }
        if (randomStrokes > 0) {
            val rng = SeededRandom(seed)
            repeat(randomStrokes) {
                contents.add(ElementContent.stroke(StrokeStyle(InkTool.BALLPOINT, Annotations.STICKY_INK_COLOR, 2.0), rng.stroke(spec.width, spec.height)))
            }
        }
        if (contents.isNotEmpty()) store.addElements(contents, page.id)
        library.write {
            library.db.run("INSERT OR IGNORE INTO book_notebooks (book_id, notebook_id) VALUES (?, ?)", bookId, nbId)
            library.db.run(
                "INSERT INTO sheets (page_id, book_id, ref_json, ref_label, position, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                page.id, bookId, reference?.let { CanonicalJson.string(it.json) }, reference?.label ?: "", position, library.now(),
            )
            mirrorText(library, store, page.id, bookId)
            Annotations.bump(library, bookId)
        }
        return requireSheet(library, page.id)
    }

    fun requireSheet(library: Library, pageId: String, includeDeleted: Boolean = false): Sheet {
        val r = library.db.queryOne("SELECT * FROM sheets WHERE page_id = ?", pageId)
        val bookId = r?.string("book_id")
        if (r == null || bookId == null || (!includeDeleted && r.long("deleted_at") != null)) {
            throw Errors.notFound("No hay ninguna hoja con id $pageId")
        }
        return Sheet(
            pageId, bookId, r.string("ref_json")?.let { runCatching { JsonValue.parse(it) }.getOrNull() }, r.string("ref_label") ?: "",
            r.double("position") ?: 0.0, r.long("created_at") ?: 0, r.double("calco_dx") ?: 0.0, r.double("calco_dy") ?: 0.0,
        )
    }

    /** Soft-deletes a sheet (the banner's «Deshacer» restores it; [purgeDeleted] removes it for good). */
    fun deleteSheet(library: Library, pageId: String) {
        library.write {
            val s = requireSheet(library, pageId)
            library.db.run("UPDATE sheets SET deleted_at = ? WHERE page_id = ?", library.now(), pageId)
            library.db.run("DELETE FROM notes_fts WHERE kind = 'sheet' AND ref_id = ?", pageId)
            Annotations.bump(library, s.bookId)
        }
    }

    fun restoreSheet(library: Library, pageId: String) {
        val s = requireSheet(library, pageId, includeDeleted = true)
        library.write {
            library.db.run("UPDATE sheets SET deleted_at = NULL WHERE page_id = ?", pageId)
            Annotations.bump(library, s.bookId)
        }
        runCatching { library.write { mirrorText(library, library.notesStore(), pageId, s.bookId) } }
    }

    /** Purges soft-deleted sheets (of one book, or all): rows first, then the pages or the whole notebook. */
    fun purgeDeleted(library: Library, bookId: String? = null): List<String> {
        val rows = if (bookId == null) library.db.query("SELECT page_id, book_id FROM sheets WHERE deleted_at IS NOT NULL")
        else library.db.query("SELECT page_id, book_id FROM sheets WHERE deleted_at IS NOT NULL AND book_id = ?", bookId)
        val out = ArrayList<String>()
        val store = library.notesStore()
        for ((book, list) in rows.groupBy { it.string("book_id") ?: "" }.toSortedMap()) {
            val ids = list.mapNotNull { it.string("page_id") }.sorted()
            val nbId = storedNotebookId(library, book)
            val remaining = library.write {
                for (id in ids) library.db.run("DELETE FROM sheets WHERE page_id = ?", id)
                val n = library.db.scalarInt("SELECT COUNT(*) FROM sheets WHERE book_id = ?", book)
                if (n == 0) library.db.run("DELETE FROM book_notebooks WHERE book_id = ?", book)
                n
            }
            if (nbId != null && store.notebook(nbId) != null) {
                if (remaining == 0) {
                    store.purgeNotebook(nbId)
                } else {
                    val present = store.pages(nbId, includeDeleted = true).map { it.id }.toHashSet()
                    val gone = ids.filter { it in present }
                    if (gone.isNotEmpty()) store.purgePages(gone)
                }
            }
            out += ids
        }
        return out
    }

    fun elements(library: Library, pageId: String): List<Element> = library.notesStore().elements(pageId)

    fun elementCount(library: Library, pageId: String): Int = runCatching { elements(library, pageId).size }.getOrDefault(0)

    /** Lowercase sha256 of the canonical `{paper, background, elements:[{kind, data, stroke?}]}` in z order. */
    fun contentHash(library: Library, pageId: String): String {
        val store = library.notesStore()
        val page = store.requirePage(pageId)
        return contentHash(page.paper, page.background, store.elements(pageId))
    }

    fun contentHash(paper: PaperSpec, background: PageBackground, elements: List<Element>): String {
        val list = elements.map { e ->
            val o = linkedMapOf("kind" to JsonValue.Str(e.content.kind.raw), "data" to e.content.dataJson)
            e.content.strokeBlob?.let { o["stroke"] = JsonValue.Str(Base64.getEncoder().encodeToString(it)) }
            JsonValue.Obj(o)
        }
        val json = obj("paper" to paper.json, "background" to background.json, "elements" to arr(list))
        return Hashing.sha256(CanonicalJson.bytes(json))
    }

    /** `never` (no `sheet_sends` row), `sent` (the latest send has the current content hash) or `changed`. */
    fun sendState(library: Library, pageId: String): SheetSendState {
        val last = runCatching {
            library.db.queryOne(
                "SELECT ss.content_hash FROM sheet_sends ss JOIN sends s ON s.id = ss.send_id WHERE ss.sheet_id = ?\n" +
                    "ORDER BY s.created_at DESC, s.id DESC LIMIT 1",
                pageId,
            )?.string("content_hash")
        }.getOrNull() ?: return SheetSendState.NEVER
        return if (runCatching { contentHash(library, pageId) }.getOrNull() == last) SheetSendState.SENT else SheetSendState.CHANGED
    }

    /** Non-empty live sheets whose state is not `sent`. */
    fun unsentCount(library: Library, bookId: String): Int =
        library.sheets(bookId).count { elementCount(library, it.pageId) > 0 && sendState(library, it.pageId) != SheetSendState.SENT }

    /** «Van al cuaderno «Notas — X» en Libreta · n nuevas desde el último envío» / «… · Todo enviado». */
    fun sendCaption(library: Library, bookId: String): String {
        val book = library.requireBook(bookId)
        val n = unsentCount(library, bookId)
        val tail = if (n == 0) "Todo enviado" else if (n == 1) "1 nueva desde el último envío" else "${Format.number(n)} nuevas desde el último envío"
        return "Van al cuaderno «${NotesNotebook.title(book.title)}» en Libreta · $tail"
    }

    /**
     * An operation log for editing the book's sheets: scope `ELEMENTS_ONLY` (LibretaCore A13, D38), so sheet add /
     * delete / reorder — done by the notes store itself — are never recorded or undone (Swift `operationLog`).
     */
    fun operationLog(library: Library, bookId: String, sessionId: String): OperationLog {
        val nb = storedNotebookId(library, bookId) ?: throw Errors.notFound("El libro todavía no tiene hojas de notas")
        return OperationLog(library.notesStore(), nb, sessionId, OperationLog.Scope.ELEMENTS_ONLY)
    }

    /** After any change to a sheet's elements: re-mirrors its text boxes into `notes_fts` and bumps the book. */
    fun sheetDidChange(library: Library, pageId: String) {
        val s = requireSheet(library, pageId)
        library.write {
            mirrorText(library, library.notesStore(), pageId, s.bookId)
            Annotations.bump(library, s.bookId)
        }
    }

    internal fun mirrorText(library: Library, store: LibretaStore, pageId: String, bookId: String) {
        val texts = store.elements(pageId).mapNotNull { (it.content as? ElementContent.Text)?.data?.markdown }
        Annotations.setFts(library, bookId, "sheet", pageId, texts.joinToString("\n"))
    }

    /** Changes a sheet's paper template (never moves content). */
    fun setPaper(library: Library, pageId: String, paper: SheetPaper) {
        val s = requireSheet(library, pageId)
        library.notesStore().setPaper(PaperChange(template = paper.template), listOf(pageId))
        library.write { Annotations.bump(library, s.bookId) }
    }

    /** Stores the calco offset (page points), snapping each axis to 0 within 8 pt (D36). */
    fun setCalcoOffset(library: Library, pageId: String, dx: Double, dy: Double): Sheet {
        if (!dx.isFinite() || !dy.isFinite() || Math.abs(dx) > Limits.MAX_COORDINATE || Math.abs(dy) > Limits.MAX_COORDINATE) {
            throw Errors.invalid("Desplazamiento no válido")
        }
        fun snap(v: Double) = if (Math.abs(v) <= NotesNotebook.CALCO_SNAP) 0.0 else roundHalfAway(v * 100) / 100
        library.write {
            requireSheet(library, pageId)
            library.db.run("UPDATE sheets SET calco_dx = ?, calco_dy = ? WHERE page_id = ?", snap(dx), snap(dy), pageId)
        }
        return requireSheet(library, pageId)
    }

    /** When a sheet is left: a sheet without elements is discarded (soft delete + purge). True when discarded. */
    fun discardIfEmpty(library: Library, pageId: String): Boolean {
        val s = requireSheet(library, pageId)
        if (elementCount(library, pageId) != 0) return false
        deleteSheet(library, pageId)
        purgeDeleted(library, s.bookId)
        return true
    }

    /** When a sheet was last edited: its page's or newest element's `updatedAt`. */
    fun lastEdited(library: Library, pageId: String): Long {
        val store = runCatching { library.notesStore() }.getOrNull() ?: return 0
        val page = runCatching { store.page(pageId) }.getOrNull() ?: return 0
        val els = runCatching { store.elements(pageId) }.getOrDefault(emptyList())
        return maxOf(page.updatedAt, els.maxOfOrNull { it.updatedAt } ?: 0)
    }

    /** The sheet the panel shows when it opens (D34): newest with the same reference, else newest of the book. */
    fun currentSheet(library: Library, bookId: String, reference: SheetReference?): Sheet? {
        val sheets = library.sheets(bookId)
        val cmp = Comparator<Sheet> { a, b ->
            val ea = lastEdited(library, a.pageId)
            val eb = lastEdited(library, b.pageId)
            when {
                ea != eb -> ea.compareTo(eb)
                a.createdAt != b.createdAt -> a.createdAt.compareTo(b.createdAt)
                else -> a.pageId.compareTo(b.pageId)
            }
        }
        if (reference != null) sheets.filter { sameReference(it, reference) }.maxWithOrNull(cmp)?.let { return it }
        return sheets.maxWithOrNull(cmp)
    }

    internal fun sameReference(s: Sheet, r: SheetReference): Boolean {
        val ref = s.ref?.objectValue ?: return false
        r.pdfPage?.let { p -> return ref["kind"]?.stringValue == "pdf" && ref["page"]?.intValue == p }
        return ref["kind"]?.stringValue == "epub" && s.refLabel == r.label
    }

    /** Sheets whose reference is the PDF page `page`, most recently edited first (the calco's «Hoja 1 de 2»). */
    fun sheets(library: Library, bookId: String, page: Int): List<Sheet> = library.sheets(bookId)
        .filter { it.ref?.objectValue?.get("kind")?.stringValue == "pdf" && it.ref?.objectValue?.get("page")?.intValue == page }
        .sortedByDescending { lastEdited(library, it.pageId) }
}

/** A written `.libreta` package (docs/SPEC.md «Libreta integration»). */
data class ExportedPackage(
    val file: File,
    val bytes: Long,
    val sha256: String,
    val items: Int,
    val sendId: String,
    val kind: String,
    val notebookKey: String,
    val createdAt: Long,
    val sheetItems: List<SheetItem> = emptyList(),
) {
    data class SheetItem(val sheetId: String, val contentHash: String, val key: String)
}

/** `.libreta` packages for Libreta and send tracking (D40, D41). */
object LibretaPackages {
    sealed class Scope {
        object Changed : Scope()
        object All : Scope()
        data class Sheets(val ids: List<String>) : Scope()
        data class Copies(val ids: List<String>) : Scope()
        data class PdfPage(val page: Int) : Scope()
        /** An EPUB screen page as PNG with its white 18 pt band on top already composed, `width` × `height` points. */
        class Image(val png: ByteArray, val width: Double, val height: Double) : Scope()
    }

    enum class Channel(val raw: String) { OPEN_WITH("open-with"), SHARE("share"), INTENT("intent"), FILE("file"), CLI("cli") }

    fun notebookKey(book: Book): String = "lecturas-book:${book.sha256}"

    /** Where the app writes a package before handing it over: `tmp/outbox/«Notas — <Título>».libreta`. */
    fun outboxFile(library: Library, book: Book): File {
        val dir = library.location.outboxDir
        dir.mkdirs()
        return File(dir, FileNaming.fit(FileNaming.sanitize(NotesNotebook.title(book.title)), "libreta"))
    }

    internal fun nextSendId(library: Library, book: Book, time: Long): String {
        val n = library.db.scalarInt("SELECT COUNT(*) FROM sends WHERE book_id = ?", book.id)
        return LibretaPackage.derivedId("send:${book.sha256}:$time:$n")
    }

    /**
     * Writes the package to `file` (canonical; sheet packages byte-identical with Swift for the same state and clock)
     * and, with `record`, records the send at once (apps call [recordSend] after the hand-off). `invalid` «No hay hojas
     * con contenido para enviar» when the scope selects no non-empty sheet.
     */
    fun export(library: Library, bookId: String, scope: Scope, file: File, record: Boolean, channel: Channel): ExportedPackage {
        val book = library.requireBook(bookId)
        val time = library.now()
        val sendId = nextSendId(library, book, time)
        val data: ByteArray
        var kind = "page"
        var items = 1
        var sheetItems = emptyList<ExportedPackage.SheetItem>()
        when (scope) {
            is Scope.PdfPage -> {
                Annotations.checkPage(book, scope.page)
                val (pdf, w, h) = composePagePdf(library, book, scope.page)
                data = pagePackage(book, sendId, time, pdf, "application/pdf", 0, w, h, ReaderFormat.pageLabel(scope.page, book.pageLabels))
            }
            is Scope.Image -> {
                val png = scope.png
                if (png.size < 4 || png[0] != 0x89.toByte() || png[1] != 0x50.toByte() || png[2] != 0x4E.toByte() || png[3] != 0x47.toByte()) {
                    throw Errors.invalid("La imagen de la página no es PNG")
                }
                if (scope.width < NotesNotebook.MIN_SIDE / 4 || scope.height <= LibretaPackage.BAND_HEIGHT || scope.width > NotesNotebook.MAX_SIDE ||
                    scope.height > NotesNotebook.MAX_SIDE
                ) throw Errors.invalid("Tamaño de página no válido")
                data = pagePackage(book, sendId, time, png, "image/png", null, scope.width, scope.height, "")
            }
            else -> {
                val r = sheetPackage(library, book, scope, sendId, time)
                data = r.first
                kind = "sheets"
                items = r.second.size
                sheetItems = r.second
            }
        }
        file.absoluteFile.parentFile?.mkdirs()
        val tmp = File(file.absoluteFile.parentFile, ".${file.name}.tmp")
        try {
            tmp.writeBytes(data)
            if (!tmp.renameTo(file)) throw java.io.IOException("rename")
        } catch (e: java.io.IOException) {
            tmp.delete()
            throw Errors.ioError("No se puede escribir ${file.name}: ${SystemErrorText.spanish(e)}")
        }
        val pkg = ExportedPackage(file, data.size.toLong(), Hashing.sha256(data), items, sendId, kind, notebookKey(book), time, sheetItems)
        if (record) recordSend(library, bookId, pkg, channel)
        return pkg
    }

    /** Records a send after a successful hand-off (`sends`, and `sheet_sends` for sheets that still exist). Idempotent. */
    fun recordSend(library: Library, bookId: String, pkg: ExportedPackage, channel: Channel) {
        if (pkg.sendId.isEmpty() || pkg.kind !in setOf("sheets", "page", "book")) throw Errors.invalid("No es un paquete para Libreta")
        library.write {
            library.requireBook(bookId)
            if (library.db.queryOne("SELECT 1 AS x FROM sends WHERE id = ?", pkg.sendId) != null) return@write
            library.db.run(
                "INSERT INTO sends (id, book_id, kind, channel, notebook_key, package_sha256, item_count, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                pkg.sendId, bookId, pkg.kind, channel.raw, pkg.notebookKey, pkg.sha256, pkg.items, pkg.createdAt,
            )
            for (item in pkg.sheetItems) {
                library.db.run(
                    "INSERT OR IGNORE INTO sheet_sends (sheet_id, send_id, content_hash, item_key)\n" +
                        "SELECT page_id, ?, ?, ? FROM sheets WHERE page_id = ?",
                    pkg.sendId, item.contentHash, item.key, item.sheetId,
                )
            }
        }
    }

    internal fun sheetPackage(library: Library, book: Book, scope: Scope, sendId: String, time: Long): Pair<ByteArray, List<ExportedPackage.SheetItem>> {
        val all = library.sheets(book.id)
        var copy = false
        val chosen: List<Sheet> = when (scope) {
            is Scope.Changed -> all
            is Scope.All -> { copy = true; all }
            is Scope.Sheets, is Scope.Copies -> {
                val ids = if (scope is Scope.Sheets) scope.ids else (scope as Scope.Copies).ids
                for (id in ids) if (all.none { it.pageId == id }) throw Errors.notFound("No hay ninguna hoja con id $id")
                if (scope is Scope.Copies) copy = true
                all.filter { it.pageId in ids }
            }
            else -> emptyList()
        }
        val nbId = NotesSheets.storedNotebookId(library, book.id) ?: throw Errors.invalid("No hay hojas con contenido para enviar")
        val store = library.notesStore()
        val items = ArrayList<ExportedPackage.SheetItem>()
        val pages = ArrayList<Triple<Sheet, Page, List<Element>>>()
        for (s in chosen) {
            val page = store.page(s.pageId) ?: continue
            if (page.deletedAt != null) continue
            val els = store.elements(s.pageId)
            if (els.isEmpty()) continue
            val hash = NotesSheets.contentHash(page.paper, page.background, els)
            var key = "sheet:${s.pageId}:${hash.take(16)}"
            if (copy) key += ":$sendId"
            items.add(ExportedPackage.SheetItem(s.pageId, hash, key))
            pages.add(Triple(s, page, els))
        }
        if (items.isEmpty()) throw Errors.invalid("No hay hojas con contenido para enviar")
        val append = ArchiveAppend(notebookKey(book), NotesNotebook.title(book.title), "Lecturas", items.map { ArchiveAppend.Item(it.sheetId, it.key) })
        val json = JsonValue.parse(store.exportPages(nbId, pages.map { it.second.id }, append)).objectValue!!.toMutableMap()
        val nb = (json["notebook"]?.objectValue ?: emptyMap()).toMutableMap()
        nb["id"] = JsonValue.Str(NotesNotebook.notebookId(book.sha256))
        nb["title"] = JsonValue.Str(NotesNotebook.title(book.title))
        nb["cover"] = NotesNotebook.cover(book.title, book.cover.color).json
        nb["defaultPaper"] = pages[0].second.paper.json
        json["notebook"] = JsonValue.Obj(LinkedHashMap(nb))
        val elements = ArrayList(json["elements"]?.arrayValue ?: emptyList())
        for ((sheet, page, els) in pages) {
            val origin = LibretaPackage.referenceOrigin(
                page.paper.width, page.paper.height, els.map { LibretaPackage.Rect(it.bounds.x, it.bounds.y, it.bounds.w, it.bounds.h) },
            )
            val topZ = els.map { it.zKey }.maxWithOrNull { a, b -> utf8Compare(a, b) }
            elements.add(
                referenceElement(
                    LibretaPackage.derivedId("ref:${page.id}:$sendId"), page.id, SortKey.between(topZ, null), origin.x, origin.y,
                    LibretaPackage.referenceText(book.title, sheet.refLabel), time,
                ),
            )
        }
        json["elements"] = JsonValue.Arr(elements)
        return CanonicalJson.bytes(JsonValue.Obj(LinkedHashMap(json))) to items
    }

    private fun utf8Compare(a: String, b: String): Int {
        val x = a.toByteArray(Charsets.UTF_8)
        val y = b.toByteArray(Charsets.UTF_8)
        for (i in 0 until minOf(x.size, y.size)) {
            val c = (x[i].toInt() and 0xFF) - (y[i].toInt() and 0xFF)
            if (c != 0) return c
        }
        return x.size - y.size
    }

    internal fun referenceElement(id: String, pageId: String, zKey: String, x: Double, y: Double, text: String, time: Long): JsonValue {
        val data = TextData(
            Rect(x, y, LibretaPackage.REFERENCE_WIDTH, LibretaPackage.REFERENCE_HEIGHT), text, TextMode.PLAIN, TextFont.SYSTEM,
            LibretaPackage.REFERENCE_FONT_SIZE, LibretaPackage.REFERENCE_COLOR,
        )
        return obj(
            "id" to JsonValue.Str(id), "pageId" to JsonValue.Str(pageId), "kind" to JsonValue.Str("text"), "zKey" to JsonValue.Str(zKey),
            "data" to data.json, "createdAt" to JsonValue.Num(time.toDouble()), "updatedAt" to JsonValue.Num(time.toDouble()),
        )
    }

    /** A one-page package: a white page with the asset as its background and the reference at (12, 4). */
    internal fun pagePackage(
        book: Book, sendId: String, time: Long, asset: ByteArray, mime: String, pageIndex: Int?, width: Double, height: Double, label: String,
    ): ByteArray {
        val assetId = Hashing.sha256(asset)
        val pageId = LibretaPackage.derivedId("page:$sendId")
        val paper = PaperSpec.custom(PaperTemplate.BLANK, PaperColor.WHITE, round2(width), round2(height))
        val background: PageBackground = if (pageIndex != null) PageBackground.Pdf(assetId, pageIndex) else PageBackground.Image(assetId)
        val t = JsonValue.Num(time.toDouble())
        val page = obj(
            "id" to JsonValue.Str(pageId), "sortKey" to JsonValue.Str("a0"), "paper" to paper.json, "background" to background.json,
            "bookmarked" to JsonValue.Bool(false), "createdAt" to t, "updatedAt" to t,
        )
        val reference = referenceElement(
            LibretaPackage.derivedId("ref:$pageId:$sendId"), pageId, "a0", 12.0, 4.0, LibretaPackage.referenceText(book.title, label), time,
        )
        val append = ArchiveAppend(notebookKey(book), NotesNotebook.title(book.title), "Lecturas", listOf(ArchiveAppend.Item(pageId, "page:$sendId")))
        val json = obj(
            "format" to JsonValue.Str("libreta"), "version" to JsonValue.Num(1.0), "append" to append.json,
            "assets" to arr(listOf(obj("id" to JsonValue.Str(assetId), "mime" to JsonValue.Str(mime), "data" to JsonValue.Str(Base64.getEncoder().encodeToString(asset))))),
            "notebook" to obj(
                "id" to JsonValue.Str(NotesNotebook.notebookId(book.sha256)), "title" to JsonValue.Str(NotesNotebook.title(book.title)),
                "cover" to NotesNotebook.cover(book.title, book.cover.color).json, "defaultPaper" to paper.json, "createdAt" to t, "updatedAt" to t,
            ),
            "pages" to arr(listOf(page)), "elements" to arr(listOf(reference)),
        )
        return CanonicalJson.bytes(json)
    }

    /**
     * The current PDF page as a one-page vector PDF 18 pt taller than the page (white band on top, page untouched
     * below), through LibretaCore Kotlin's `PdfComposer` (the page is placed inside a frame). Returns (bytes, w, h).
     */
    internal fun composePagePdf(library: Library, book: Book, page: Int): Triple<ByteArray, Double, Double> {
        val (pw, ph) = NotesSheets.pageSize(library, book, page)
        val (size, scale) = NotesNotebook.sheetSize(pw, ph + LibretaPackage.BAND_HEIGHT)
        val w = size.width
        val h = size.height
        val pageH = h - LibretaPackage.BAND_HEIGHT * scale
        // The book is read at random (LibretaCore A9), never whole: any book that opens can send a page.
        val src = PdfSource.file(library.location.bookFile(book.fileName))
        val out = ByteArrayOutputStream()
        try {
            PdfComposer.compose(
                listOf(src), listOf(PdfComposer.OutputPage(w, h, listOf(PdfComposer.Layer(0, page - 1, listOf(0.0, 0.0, w, pageH))))), out, book.title,
                PdfBook.PDF_LIMITS,
            )
        } finally {
            src.close()
        }
        return Triple(out.toByteArray(), w, h)
    }
}
