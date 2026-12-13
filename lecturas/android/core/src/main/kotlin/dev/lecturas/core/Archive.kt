@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.ArchiveIdPolicy
import dev.libreta.core.CanonicalJson
import dev.libreta.core.IdGenerator
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.LibretaStore
import dev.libreta.core.PagePosition
import dev.libreta.core.appendPages
import dev.libreta.core.movePages
import dev.libreta.core.Titles
import dev.libreta.core.exportPages
import dev.libreta.core.idIsTaken
import dev.libreta.core.importNotebook
import dev.libreta.core.notebook
import dev.libreta.core.page
import dev.libreta.core.pages
import dev.libreta.core.purgeNotebook
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.Base64

// Exchange/LecturasArchive.swift of LecturasCore: `.lecturas` interchange (docs/SPEC.md «`.lecturas` interchange», D5),
// written byte-identical to the Swift core (pinned by conformance/archives/basic.lecturas).

/** Flushes a file or directory to storage (best effort for directories). */
internal fun fullSync(file: File) {
    runCatching {
        java.nio.channels.FileChannel.open(file.toPath(), java.nio.file.StandardOpenOption.READ).use { it.force(true) }
    }
}

internal fun isLibretaId(s: String): Boolean =
    s.length == IdGenerator.LENGTH && s.all { IdGenerator.ALPHABET.contains(it) }

object LecturasArchive {
    const val MIMETYPE = "application/vnd.lecturas+zip"
    const val VERSION = 1
    const val MAX_ANNOTATIONS = 100_000
    const val MAX_STROKES = 200_000
    const val MAX_BOOK_BYTES: Long = 2L shl 30
    const val MAX_MANIFEST_BYTES = 64 shl 20
    const val FILE_EXTENSION = "lecturas"

    enum class Outcome(val raw: String) { IMPORTED("imported"), MERGED("merged") }

    data class ImportResult(val outcome: Outcome, val book: Book)

    // MARK: Export

    /** The manifest of a book (canonical JSON form of `lecturas.json`). */
    fun manifest(library: Library, bookId: String): JsonValue {
        val book = library.requireBook(bookId)
        val coverFile = library.location.coverFile(bookId)
        var coverSha: String? = null
        if (book.cover.source != null) coverSha = runCatching { Hashing.sha256(coverFile.readBytes()) }.getOrNull()
        val notes = NotesExport.exportNotebook(library, bookId)
        val b = linkedMapOf(
            "id" to JsonValue.Str(book.id), "sha256" to JsonValue.Str(book.sha256), "format" to JsonValue.Str(book.format.raw),
            "fileName" to JsonValue.Str(book.fileName), "originalName" to JsonValue.Str(book.originalName),
            "title" to JsonValue.Str(book.title), "author" to JsonValue.Str(book.author), "year" to jsonOptInt(book.year),
            "publisher" to JsonValue.Str(book.publisher), "isbn" to JsonValue.Str(book.isbn), "language" to JsonValue.Str(book.language),
            "category" to obj("name" to JsonValue.Str(book.category.name), "builtin" to jsonOptString(book.category.builtin)),
            "tags" to arr(book.tags.map { JsonValue.Str(it) }), "pageCount" to num(book.pageCount),
            "chapterCount" to jsonOptInt(book.chapterCount), "tocCount" to num(book.tocCount),
            "pageLabels" to (book.pageLabels ?: JsonValue.Null), "cover" to book.cover.json, "coverColor" to JsonValue.Str(book.coverColor),
            "addedAt" to num(book.addedAt), "updatedAt" to num(book.updatedAt), "openedAt" to jsonOptLong(book.openedAt),
        )
        if (coverSha != null) b["coverSha256"] = JsonValue.Str(coverSha)
        val p = book.progress
        val progress: JsonValue = if (p == null) JsonValue.Null else obj(
            "locator" to p.locator.json, "fraction" to JsonValue.Num(p.fraction), "page" to jsonOptInt(p.page),
            "chapter" to jsonOptString(p.chapter), "updatedAt" to num(p.updatedAt), "finishedAt" to jsonOptLong(p.finishedAt),
        )
        val sheets = library.sheets(bookId).map { s ->
            val o = LinkedHashMap(s.json.objectValue ?: emptyMap())
            o["calcoOffset"] = arr(listOf(JsonValue.Num(s.calcoDX), JsonValue.Num(s.calcoDY)))
            JsonValue.Obj(o)
        }
        return obj(
            "format" to JsonValue.Str("lecturas"), "version" to num(VERSION), "book" to JsonValue.Obj(b), "progress" to progress,
            "bookmarks" to arr(library.bookmarks(bookId).map { it.json }),
            "highlights" to arr(library.highlights(bookId).map { it.json }),
            "markerStrokes" to arr(library.markerStrokes(bookId).map { it.json }),
            "stickyNotes" to arr(library.stickyNotes(bookId).map { it.json }),
            "sheets" to arr(sheets),
            "notesSha256" to (notes?.let { JsonValue.Str(Hashing.sha256(it)) } ?: JsonValue.Null),
        )
    }

    /** Writes the book's `.lecturas` to `file` (a temporary file renamed at the end). Returns its sha256 and size. */
    fun export(library: Library, bookId: String, file: File, isCancelled: () -> Boolean = { false }): Pair<String, Long> {
        val book = library.requireBook(bookId)
        val manifest = manifest(library, bookId)
        val notes = NotesExport.exportNotebook(library, bookId)
        val dir = file.absoluteFile.parentFile
        val tmp = File(dir, ".${file.name}.${IdGenerator.make()}.part")
        try {
            ZipWriter(tmp).use { zip ->
                zip.add("mimetype", MIMETYPE.toByteArray(Charsets.UTF_8))
                zip.add("lecturas.json", CanonicalJson.bytes(manifest))
                zip.add("book/${book.fileName}", library.location.bookFile(book.fileName), isCancelled)
                if (book.cover.source != null) {
                    runCatching { library.location.coverFile(bookId).readBytes() }.getOrNull()?.let { zip.add("cover.jpg", it) }
                }
                if (notes != null) zip.add("notes.libreta", notes)
                zip.finish()
            }
            val sha = Hashing.sha256(tmp)
            val bytes = tmp.length()
            try {
                Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (e: java.io.IOException) {
                throw Errors.ioError("No se puede escribir ${file.name}: ${SystemErrorText.spanish(e)}")
            }
            return sha to bytes
        } finally {
            tmp.delete()
        }
    }

    // MARK: Import

    /** A validated archive, ready to write. */
    internal class Validated(
        val manifest: JsonValue,
        val book: Map<String, JsonValue>,
        val sha256: String,
        val format: BookFormat,
        val bookTmp: File,
        val cover: ByteArray?,
        val notes: ByteArray?,
        val bookmarks: List<Bookmark>,
        val highlights: List<Highlight>,
        val markers: List<MarkerStroke>,
        val stickies: List<StickyNote>,
        val sheets: List<Sheet>,
        val progress: BookProgress?,
    )

    /**
     * Imports a `.lecturas`. A book with the same sha256: `conflict` «Ya está: <título>» unless `merge`, which adds the
     * annotations and sheets whose ids the library does not have.
     */
    fun importArchive(library: Library, file: File, merge: Boolean = false, isCancelled: () -> Boolean = { false }): ImportResult {
        val v = validate(library, file, isCancelled)
        try {
            val existing = library.bookBySha256(v.sha256)
            if (existing != null) {
                if (!merge) throw Errors.conflict("Ya está: ${existing.title}", hint = "Usá --merge para sumar sus anotaciones y notas")
                library.write { insertAnnotations(library, existing.id, v, onlyNew = true) }
                if (v.sheets.isNotEmpty() && v.notes != null) NotesExport.importNotebook(library, existing.id, v.notes, v.sheets, merge = true)
                return ImportResult(Outcome.MERGED, library.requireBook(existing.id))
            }
            val b = v.book
            val loc = library.location
            var id = b["id"]?.stringValue ?: IdGenerator.make()
            if (library.book(id) != null || !isLibretaId(id)) id = IdGenerator.make()
            val title = b["title"]?.stringValue ?: MetadataRules.UNTITLED
            val author = b["author"]?.stringValue ?: ""
            val year = b["year"]?.intValue
            var placed: File? = null
            val coverFile = loc.coverFile(id)
            try {
                v.cover?.let { c ->
                    val t = File(loc.coversDir, ".${id}.${IdGenerator.make()}.part")
                    t.writeBytes(c)
                    Files.move(t.toPath(), coverFile.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
                }
                library.write {
                    // Category: builtin slug, else name key (created when missing).
                    val cat = b["category"]?.objectValue ?: emptyMap()
                    var categoryId = Category.defaultId
                    val slug = cat["builtin"]?.stringValue
                    val builtin = slug?.let { s -> Category.builtins.firstOrNull { it.slug == s } }
                    if (builtin != null) {
                        categoryId = builtin.id
                    } else {
                        val clean = cat["name"]?.stringValue?.let { runCatching { Category.sanitize(it) }.getOrNull() }
                        if (clean != null) categoryId = library.findCategory(clean)?.id ?: library.createCategory(clean).id
                    }
                    val name = library.freeFileName(FileNaming.name(author, title, year, v.format.fileExtension), null)
                    val now = library.now()
                    val size = v.bookTmp.length()
                    library.db.run(
                        "INSERT INTO files (sha256, format, file_name, name_key, byte_size, added_at) VALUES (?, ?, ?, ?, ?, ?)",
                        v.sha256, v.format.raw, name, TextKey.fileNameKey(name), size, now,
                    )
                    var cover = b["cover"]?.let { runCatching { BookCover.fromJson(it) }.getOrNull() } ?: BookCover.generated
                    if (v.cover == null) cover = BookCover(BookCover.Mode.GENERATED, null, null, cover.color, cover.showAuthor)
                    library.db.run(
                        """INSERT INTO books (id, file_sha256, original_name, title, author, year, publisher, isbn, language, category_id,
                               page_count, chapter_count, toc_count, page_labels_json, cover_json, cover_color, text_state, title_key,
                               author_key, added_at, updated_at, opened_at)
                           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?, ?, ?)""",
                        id, v.sha256, b["originalName"]?.stringValue ?: name, title, author, year, b["publisher"]?.stringValue ?: "",
                        b["isbn"]?.stringValue ?: "", b["language"]?.stringValue ?: "", categoryId, b["pageCount"]?.intValue ?: 1,
                        b["chapterCount"]?.intValue, b["tocCount"]?.intValue ?: 0,
                        b["pageLabels"]?.takeIf { !it.isNull }?.let { CanonicalJson.string(it) },
                        cover.json.canonical, b["coverColor"]?.stringValue ?: CoverPalette.color(title, null).background,
                        Titles.collationKey(title), Titles.collationKey(author), b["addedAt"]?.longValue ?: now,
                        b["updatedAt"]?.longValue ?: now, b["openedAt"]?.longValue,
                    )
                    val tags = b["tags"]?.arrayValue?.mapNotNull { it.stringValue } ?: emptyList()
                    if (tags.isNotEmpty()) library.addTags(tags, id)
                    library.rewriteMetaIndex(id)
                    v.progress?.let { p ->
                        library.db.run(
                            "INSERT INTO progress (book_id, locator_json, fraction, page, chapter, updated_at, finished_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                            id, p.locator.jsonText, p.fraction, p.page, p.chapter, p.updatedAt, p.finishedAt,
                        )
                    }
                    insertAnnotations(library, id, v, onlyNew = false)
                    val dest = loc.bookFile(name)
                    try {
                        Files.move(v.bookTmp.toPath(), dest.toPath(), StandardCopyOption.ATOMIC_MOVE)
                    } catch (e: java.io.IOException) {
                        throw Errors.ioError("No se puede guardar «$name»: ${SystemErrorText.spanish(e)}")
                    }
                    placed = dest
                    fullSync(loc.booksDir)
                }
            } catch (e: Throwable) {
                placed?.let { runCatching { Files.move(it.toPath(), v.bookTmp.toPath()) } }
                if (v.cover != null) coverFile.delete()
                throw e
            }
            if (v.sheets.isNotEmpty() && v.notes != null) NotesExport.importNotebook(library, id, v.notes, v.sheets, merge = false)
            return ImportResult(Outcome.IMPORTED, library.requireBook(id))
        } finally {
            v.bookTmp.delete()
        }
    }

    /**
     * Inserts the validated annotations (ids kept; with `onlyNew`, rows whose id exists are skipped; without it, a taken
     * id gets a new one). Call inside a write.
     */
    internal fun insertAnnotations(library: Library, bookId: String, v: Validated, onlyNew: Boolean) {
        val db = library.db
        fun freeId(table: String, column: String, id: String): String? {
            val taken = db.queryOne("SELECT 1 AS x FROM $table WHERE $column = ?", id) != null
            if (!taken) return id
            return if (onlyNew) null else IdGenerator.make()
        }
        for (b in v.bookmarks) {
            val id = freeId("bookmarks", "id", b.id) ?: continue
            db.run(
                "INSERT INTO bookmarks (id, book_id, locator_json, position, name, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                id, bookId, b.locator.jsonText, b.position, b.name, b.createdAt, b.updatedAt,
            )
        }
        for (h in v.highlights) {
            val id = freeId("highlights", "id", h.id) ?: continue
            db.run(
                "INSERT INTO highlights (id, book_id, anchor_json, position, color, text, note, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                id, bookId, h.anchor.json.canonical, h.position, h.color.raw, h.text, h.note, h.createdAt, h.updatedAt,
            )
            if (h.note.isNotEmpty()) db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, 'highlight', ?, ?)", bookId, id, h.note)
        }
        for (m in v.markers) {
            val id = freeId("marker_strokes", "id", m.id) ?: continue
            db.run(
                "INSERT INTO marker_strokes (id, book_id, anchor_json, position, data_json, stroke_blob, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                id, bookId, m.anchor.canonical, m.position, m.style.canonical, m.stroke, m.createdAt, m.updatedAt,
            )
        }
        for (s in v.stickies) {
            val id = freeId("sticky_notes", "id", s.id) ?: continue
            db.run(
                "INSERT INTO sticky_notes (id, book_id, anchor_json, position, color, text, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                id, bookId, s.anchor.canonical, s.position, s.color.raw, s.text, s.createdAt, s.updatedAt,
            )
            for (st in s.strokes) {
                db.run(
                    "INSERT INTO sticky_strokes (id, note_id, z, data_json, stroke_blob) VALUES (?, ?, ?, ?, ?)",
                    IdGenerator.make(), id, st.z, st.style.canonical, st.stroke,
                )
            }
            if (s.text.isNotEmpty()) db.run("INSERT INTO notes_fts (book_id, kind, ref_id, text) VALUES (?, 'sticky', ?, ?)", bookId, id, s.text)
        }
        if (onlyNew) db.run("UPDATE books SET updated_at = max(updated_at, ?) WHERE id = ?", library.now(), bookId)
    }

    // MARK: Validation

    internal fun validate(library: Library, file: File, isCancelled: () -> Boolean): Validated {
        val what = "El archivo .lecturas"
        ZipReader(file, ZipLimits.LECTURAS, what).use { zip ->
            fun bad(m: String) = Errors.invalid("$what no es válido: $m")
            val first = zip.entries.firstOrNull()
            val mt = first?.takeIf { it.name == "mimetype" }?.let { runCatching { zip.read(it, 256) }.getOrNull() }
            if (mt == null || String(mt, Charsets.UTF_8) != MIMETYPE) throw bad("falta «mimetype» con «$MIMETYPE»")
            val manifestData = zip.read("lecturas.json", MAX_MANIFEST_BYTES) ?: throw bad("falta lecturas.json")
            val manifest = JsonValue.parse(manifestData)
            val f = JsonFields(manifest, "lecturas.json")
            if (f.string("format") != "lecturas") throw bad("formato desconocido")
            val version = f.int("version", 1..Int.MAX_VALUE)
            if (version > VERSION) {
                throw Errors.invalid("El archivo es de una versión más nueva de Lecturas ($version)", hint = "Actualizá Lecturas")
            }
            val book = f.value("book")?.objectValue ?: throw bad("falta «book»")
            val bf = JsonFields(JsonValue.Obj(LinkedHashMap(book)), "lecturas.json book")
            val sha = bf.string("sha256")
            if (sha.length != 64 || !sha.all { it in '0'..'9' || it in 'a'..'f' }) throw bad("sha256 del libro no válido")
            val format = BookFormat.of(bf.string("format")) ?: throw bad("formato de libro desconocido")
            bf.string("title")
            bf.int("pageCount", 1..10_000_000)
            bf.value("cover")?.takeIf { !it.isNull }?.let { BookCover.fromJson(it) }
            val bookEntries = zip.entries.filter { it.name.startsWith("book/") }
            if (bookEntries.size != 1 || bookEntries[0].method != 0) throw bad("debe tener exactamente un libro guardado sin comprimir")
            val bookEntry = bookEntries[0]
            if (bookEntry.size > MAX_BOOK_BYTES) throw Errors.invalid("El libro supera 2 GB")
            val tmp = File(library.location.tmpDir, "${IdGenerator.make()}.import")
            try {
                val digest = MessageDigest.getInstance("SHA-256")
                java.io.FileOutputStream(tmp).use { out ->
                    zip.stream(bookEntry, MAX_BOOK_BYTES, isCancelled) { b, off, len ->
                        digest.update(b, off, len)
                        out.write(b, off, len)
                    }
                    if (Hashing.hex(digest.digest()) != sha) throw bad("el libro no coincide con su sha256")
                    out.fd.sync()
                }
            } catch (e: java.io.IOException) {
                tmp.delete()
                throw Errors.ioError("No se puede escribir ${tmp.name}: ${SystemErrorText.spanish(e)}")
            } catch (e: Throwable) {
                tmp.delete()
                throw e
            }
            try {
                var cover: ByteArray? = null
                zip.entry("cover.jpg")?.let { e ->
                    val c = zip.read(e, CoverRules.MAX_IMAGE_BYTES)
                    val want = bf.optionalString("coverSha256")
                    if (want != null && Hashing.sha256(c) != want) throw bad("la portada no coincide con su sha256")
                    cover = c
                }
                var notes: ByteArray? = null
                zip.entry("notes.libreta")?.let { e ->
                    val n = zip.read(e)
                    val want = f.optionalString("notesSha256")
                    if (want == null || Hashing.sha256(n) != want) throw bad("las notas no coinciden con su sha256")
                    notes = n
                }
                var count = 0
                var strokes = 0
                fun rows(key: String): List<JsonValue> {
                    if (!f.has(key)) return emptyList()
                    val a = f.array(key)
                    count += a.size
                    if (count > MAX_ANNOTATIONS) throw Errors.invalid("$what tiene más de $MAX_ANNOTATIONS anotaciones")
                    return a
                }
                data class Common(val id: String, val position: Double, val createdAt: Long, val updatedAt: Long)
                fun common(r: JsonFields): Common {
                    val id = r.string("id")
                    if (!isLibretaId(id)) throw r.fail("id", "no es un identificador válido")
                    return Common(id, r.double("position", -1e12..1e12), r.long("createdAt"), r.long("updatedAt"))
                }
                fun blob(r: JsonFields, key: String): ByteArray {
                    val d = runCatching { Base64.getDecoder().decode(r.string(key)) }.getOrNull()
                    if (d == null || d.isEmpty() || d.size > (4 shl 20)) throw r.fail(key, "no es un trazo válido")
                    strokes += 1
                    if (strokes > MAX_STROKES) throw Errors.invalid("$what tiene más de $MAX_STROKES trazos")
                    return d
                }
                val bookmarks = rows("bookmarks").map { j ->
                    val r = JsonFields(j, "marcador")
                    val c = common(r)
                    Bookmark(
                        c.id, "", Locator.fromJson(r.value("locator") ?: JsonValue.Null), c.position,
                        MetadataRules.clean(r.optionalString("name") ?: "", 200), c.createdAt, c.updatedAt,
                    )
                }
                val highlights = rows("highlights").map { j ->
                    val r = JsonFields(j, "resaltado")
                    val c = common(r)
                    val color = AnnotationColor.of(r.string("color")) ?: throw r.fail("color", "no es un color válido")
                    // Validated like stored rows (Swift): text ≤ 4 000 characters, note ≤ 4 000.
                    val text = TextKey.nfc(r.string("text"))
                    if (TextKey.scalarCount(text) > HighlightAnchor.MAX_TEXT) throw r.fail("text", "tiene más de ${HighlightAnchor.MAX_TEXT} caracteres")
                    val rawNote = r.optionalString("note") ?: ""
                    val note = try { Annotations.cleanNote(rawNote) } catch (e: LibretaException) { throw r.fail("note", "tiene más de ${Annotations.MAX_NOTE} caracteres") }
                    Highlight(
                        c.id, "", HighlightAnchor.fromJson(r.value("anchor") ?: JsonValue.Null), c.position, color, text,
                        note, c.createdAt, c.updatedAt,
                    )
                }
                val markers = rows("markerStrokes").map { j ->
                    val r = JsonFields(j, "trazo")
                    val c = common(r)
                    val anchor = r.value("anchor")
                    val style = r.value("style")
                    if (anchor?.objectValue == null || style?.objectValue == null) throw r.fail("anchor", "falta o no es un objeto")
                    MarkerStroke(c.id, "", anchor, c.position, style, blob(r, "stroke"), c.createdAt, c.updatedAt)
                }
                val stickies = rows("stickyNotes").map { j ->
                    val r = JsonFields(j, "nota adhesiva")
                    val c = common(r)
                    val color = AnnotationColor.of(r.string("color")) ?: throw r.fail("color", "no es un color válido")
                    val anchor = r.value("anchor")
                    if (anchor?.objectValue == null) throw r.fail("anchor", "falta o no es un objeto")
                    val st = (if (r.has("strokes")) r.array("strokes") else emptyList()).map { s ->
                        val sf = JsonFields(s, "trazo de nota")
                        val style = sf.value("style")
                        if (style?.objectValue == null) throw sf.fail("style", "falta")
                        StickyNote.Stroke("", sf.int("z", 0..1_000_000), style, blob(sf, "stroke"))
                    }
                    val rawText = r.optionalString("text") ?: ""
                    val text = try { Annotations.checkStickyText(rawText) } catch (e: LibretaException) { throw r.fail("text", "supera 64 KB") }
                    StickyNote(c.id, "", anchor, c.position, color, text, st, c.createdAt, c.updatedAt)
                }
                val sheets = rows("sheets").map { j ->
                    val r = JsonFields(j, "hoja")
                    val pageId = r.string("pageId")
                    if (!isLibretaId(pageId)) throw r.fail("pageId", "no es un identificador válido")
                    var dx = 0.0
                    var dy = 0.0
                    val off = r.value("calcoOffset")?.arrayValue
                    if (off != null && off.size == 2) { dx = off[0].doubleValue ?: 0.0; dy = off[1].doubleValue ?: 0.0 }
                    Sheet(
                        pageId, "", r.value("ref")?.takeIf { !it.isNull }, r.optionalString("refLabel") ?: "",
                        r.double("position", -1e12..1e12), r.long("createdAt"), dx, dy,
                    )
                }
                if (sheets.isNotEmpty() && notes == null) throw bad("tiene hojas pero falta notes.libreta")
                var progress: BookProgress? = null
                f.value("progress")?.takeIf { !it.isNull }?.let { p ->
                    val pf = JsonFields(p, "progreso")
                    progress = BookProgress(
                        Locator.fromJson(pf.value("locator") ?: JsonValue.Null), pf.double("fraction", 0.0..1.0),
                        pf.optionalInt("page", 1..10_000), pf.optionalString("chapter"), pf.long("updatedAt"), pf.optionalLong("finishedAt"),
                    )
                }
                return Validated(
                    manifest, book, sha, format, tmp, cover, notes, bookmarks, highlights, markers, stickies, sheets, progress,
                )
            } catch (e: Throwable) {
                tmp.delete()
                throw e
            }
        }
    }
}

/**
 * The book's notes notebook inside `.lecturas` (Notes/NotesNotebook.swift `NotesHooks.exportNotebook` /
 * `importNotebook`). Export is LibretaCore's `exportPages` of the live sheets (byte-identical with Swift). Import keeps
 * the archive's ids when they are free (`KEEP_WHEN_FREE`); merging sheets into a book that already has a live notes
 * notebook appends them with LibretaCore's `appendPages` (A11) and re-aligns the notebook to the sheets' order, as
 * Swift does (review round 2 replaced K9's refusal).
 */
object NotesExport {
    fun exportNotebook(library: Library, bookId: String): ByteArray? {
        val sheets = library.sheets(bookId)
        if (sheets.isEmpty()) return null
        val nbId = NotesSheets.storedNotebookId(library, bookId) ?: return null
        val store = library.notesStore()
        val present = store.pages(nbId).map { it.id }.toHashSet()
        val ids = sheets.map { it.pageId }.filter { it in present }
        if (ids.isEmpty()) return null
        return store.exportPages(nbId, ids)
    }

    fun importNotebook(library: Library, bookId: String, data: ByteArray, sheets: List<Sheet>, merge: Boolean) {
        val book = library.requireBook(bookId)
        val store = library.notesStore()
        val nbId = NotesNotebook.notebookId(book.sha256)
        val archive = (JsonValue.parse(data).objectValue ?: throw Errors.invalid("notes.libreta no es válido")).toMutableMap()
        var pages = archive["pages"]?.arrayValue ?: return
        if (pages.isEmpty()) return
        if (merge) {
            val known = library.db.query("SELECT page_id FROM sheets").mapNotNull { it.string("page_id") }.toHashSet()
            pages = pages.filter { p ->
                val id = p.objectValue?.get("id")?.stringValue ?: return@filter false
                id !in known && store.page(id) == null
            }
            if (pages.isEmpty()) return
            val keep = pages.mapNotNull { it.objectValue?.get("id")?.stringValue }.toHashSet()
            archive["pages"] = JsonValue.Arr(pages)
            archive["elements"] = JsonValue.Arr((archive["elements"]?.arrayValue ?: emptyList()).filter { (it.objectValue?.get("pageId")?.stringValue ?: "") in keep })
        }
        val filtered = CanonicalJson.bytes(JsonValue.Obj(LinkedHashMap(archive)))
        val existing = store.notebook(nbId)
        val map: Map<String, String>
        if (existing != null && existing.deletedAt == null) {
            map = store.appendPages(filtered, nbId, ArchiveIdPolicy.KEEP_WHEN_FREE)
        } else {
            if (existing != null) store.purgeNotebook(nbId)
            // Imported under the book's deterministic id: the archive's notebook id is replaced first.
            val nb = (archive["notebook"]?.objectValue ?: emptyMap()).toMutableMap()
            nb["id"] = JsonValue.Str(nbId)
            nb["title"] = JsonValue.Str(NotesNotebook.title(book.title))
            archive["notebook"] = JsonValue.Obj(LinkedHashMap(nb))
            val r = store.importNotebook(CanonicalJson.bytes(JsonValue.Obj(LinkedHashMap(archive))), null, ArchiveIdPolicy.KEEP_WHEN_FREE)
            map = r.idMap
            if (r.notebook.id != nbId) {
                // The deterministic id was taken by something else: keep the import, linked under its own id.
                library.write { library.db.run("INSERT OR REPLACE INTO book_notebooks (book_id, notebook_id) VALUES (?, ?)", bookId, r.notebook.id) }
            }
        }
        val bySheet = sheets.associateBy { it.pageId }
        library.write {
            library.db.run("INSERT OR IGNORE INTO book_notebooks (book_id, notebook_id) VALUES (?, ?)", bookId, nbId)
            val last = library.db.queryOne("SELECT MAX(position) AS m FROM sheets WHERE book_id = ?", bookId)?.double("m") ?: 0.0
            for (p in pages) {
                val oldId = p.objectValue?.get("id")?.stringValue ?: continue
                val newId = map[oldId] ?: continue
                val s = bySheet[oldId]
                library.db.run(
                    "INSERT OR IGNORE INTO sheets (page_id, book_id, ref_json, ref_label, position, created_at, calco_dx, calco_dy)\n" +
                        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    newId, bookId, s?.ref?.let { CanonicalJson.string(it) }, s?.refLabel ?: "", s?.position ?: last,
                    s?.createdAt ?: library.now(), s?.calcoDX ?: 0.0, s?.calcoDY ?: 0.0,
                )
                NotesSheets.mirrorText(library, store, newId, bookId)
            }
        }
        // Merged pages were appended at the end: re-align the notebook's order to the sheets' `position`.
        NotesSheets.storedNotebookId(library, bookId)?.let { realignOrder(library, store, it, bookId) }
    }

    /** Moves the notebook's sheet pages into `sheets.position` order (Swift `NotesNotebook.realignOrder`, repair). */
    internal fun realignOrder(library: Library, store: LibretaStore, notebookId: String, bookId: String): Boolean {
        val pages = store.pages(notebookId).map { it.id }
        val present = pages.toHashSet()
        val wanted = library.sheets(bookId).map { it.pageId }.filter { it in present }
        val wantedSet = wanted.toHashSet()
        val current = pages.filter { it in wantedSet }
        if (wanted == current) return false
        var previous: String? = null
        for (id in wanted) {
            store.movePages(listOf(id), previous?.let { PagePosition.After(it) } ?: PagePosition.Start)
            previous = id
        }
        return true
    }
}
