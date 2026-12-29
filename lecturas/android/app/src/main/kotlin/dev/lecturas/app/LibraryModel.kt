package dev.lecturas.app

import android.app.Application
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.lecturas.core.Book
import dev.lecturas.core.BookFilter
import dev.lecturas.core.BookSort
import dev.lecturas.core.Category
import dev.lecturas.core.CategoryCount
import dev.lecturas.core.Errors
import dev.lecturas.core.Format
import dev.lecturas.core.FacetCounts
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.ImportResult
import dev.lecturas.core.ImportStatus
import dev.lecturas.core.ImportSummary
import dev.lecturas.core.Importer
import dev.lecturas.core.LecturasArchive
import dev.lecturas.core.LengthBucket
import dev.lecturas.core.Library
import dev.lecturas.core.Locator
import dev.lecturas.core.Search
import dev.lecturas.core.SearchResults
import dev.lecturas.core.TagCount
import dev.lecturas.core.books
import dev.lecturas.core.categories
import dev.lecturas.core.continueReading
import dev.lecturas.core.createCategory
import dev.lecturas.core.facetCounts
import dev.lecturas.core.markDeleted
import dev.lecturas.core.purge
import dev.lecturas.core.restore
import dev.lecturas.core.tags
import dev.libreta.core.IdGenerator
import dev.libreta.core.LibretaException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

enum class LibraryView(val saved: String) {
    FOCUS("focus"), GRID("grid"), SHELF("shelf"), TOPICS("topics");

    companion object {
        /** The view remembered on this device: Focus, Cuadrícula or Estante (the gallery is never restored). */
        fun restored(saved: String?): LibraryView = when (saved) {
            GRID.saved -> GRID
            SHELF.saved -> SHELF
            else -> FOCUS
        }
    }
}

/** What the library screen shows (docs/SPEC.md «Library UI»). */
data class LibraryState(
    val loaded: Boolean = false,
    val total: Int = 0,
    val allBooks: List<Book> = emptyList(),
    val books: List<Book> = emptyList(),
    val continueReading: List<Book> = emptyList(),
    val categories: List<CategoryCount> = emptyList(),
    val facets: FacetCounts? = null,
    val tags: List<TagCount> = emptyList(),
    val subjects: Map<String, String> = emptyMap(),
    val filter: BookFilter = BookFilter.NONE,
    val sort: BookSort = BookSort.DEFAULT,
    val reverse: Boolean = false,
    val view: LibraryView = LibraryView.FOCUS,
    val focusedId: String? = null,
)

/** One file of an import batch (docs/SPEC.md «Import pipeline» UI, CA22). */
data class ImportRow(val name: String, val status: ImportStatus, val label: String, val bookId: String? = null)

data class ImportBatch(val rows: List<ImportRow>, val running: Boolean, val header: String = "") {
    val done: Int get() = rows.count { it.status != ImportStatus.LOADING && it.label != PENDING }

    companion object {
        const val PENDING = "En espera"
    }
}

/** A `.lecturas` whose book is already in the library: «¿Sumar sus anotaciones y notas?». */
data class MergeOffer(val file: File, val title: String)

class LibraryModel(app: Application) : AndroidViewModel(app) {
    private val context: Context get() = getApplication()
    private val subjectPrefs = app.getSharedPreferences("librarySubjects", 0)
    private val prefs = LecturasApp.prefs(app)
    val library: Library get() = LecturasApp.library(context)

    private val _state = MutableStateFlow(
        LibraryState(
            sort = BookSort.of(prefs.getString("sort", "") ?: "") ?: BookSort.DEFAULT,
            reverse = prefs.getBoolean("reverse", false),
            view = LibraryView.restored(prefs.getString("view", null)),
            focusedId = prefs.getString("focused", null),
            filter = savedFilter(prefs),
        ),
    )
    val state: StateFlow<LibraryState> = _state

    private val _query = MutableStateFlow("")
    val query: StateFlow<String> = _query
    private val _results = MutableStateFlow<SearchResults?>(null)
    val results: StateFlow<SearchResults?> = _results
    private var searchJob: Job? = null

    private val _batch = MutableStateFlow<ImportBatch?>(null)
    val batch: StateFlow<ImportBatch?> = _batch
    private var cancelImport = AtomicBoolean(false)

    private val _message = MutableStateFlow<String?>(null)
    val message: StateFlow<String?> = _message
    private val _merge = MutableStateFlow<MergeOffer?>(null)
    val merge: StateFlow<MergeOffer?> = _merge

    /** The ficha to open after a single book was loaded (directly editable, docs/SPEC.md «Ficha»). */
    private val _openFicha = MutableStateFlow<String?>(null)
    val openFicha: StateFlow<String?> = _openFicha

    /** A deletion that can still be undone (banner «Libro eliminado · Deshacer»). */
    private val _pendingDelete = MutableStateFlow<Pair<String, String>?>(null)
    val pendingDelete: StateFlow<Pair<String, String>?> = _pendingDelete

    init {
        viewModelScope.launch { LecturasApp.changes.collect { reload() } }
        viewModelScope.launch(Dispatchers.IO) { runCatching { library.purge(pendingDeletionsSafe()) } }
        LecturasApp.startIndexing(app)
    }

    private fun pendingDeletionsSafe(): List<String> = runCatching {
        library.db.query("SELECT id FROM books WHERE deleted_at IS NOT NULL").mapNotNull { it.string("id") }
    }.getOrDefault(emptyList())

    fun reload() {
        val s = _state.value
        viewModelScope.launch {
            val next = withContext(Dispatchers.IO) {
                runCatching {
                    val lib = library
                    val all = lib.books()
                    val subjects = all.mapNotNull { b ->
                        subjectPrefs.getString(b.sha256, null)?.let { b.sha256 to it }
                    }.toMap()
                    val books = lib.books(s.filter, s.sort, s.reverse)
                    s.copy(
                        loaded = true, allBooks = all, total = all.size, subjects = subjects, books = books, continueReading = lib.continueReading(),
                        categories = lib.categories(), facets = lib.facetCounts(s.filter), tags = lib.tags().filter { it.books > 0 },
                        focusedId = s.focusedId?.takeIf { id -> books.any { it.id == id } } ?: books.firstOrNull()?.id,
                    )
                }.getOrElse { s.copy(loaded = true) }
            }
            _state.value = next.copy(filter = _state.value.filter, sort = _state.value.sort, reverse = _state.value.reverse,
                view = _state.value.view)
            if (_query.value.isNotBlank()) runSearch(_query.value)
        }
    }

    // MARK: Filters, sort, view

    /** Filters are kept across restarts (categories, lengths and tags; per device). */
    private fun setFilter(f: BookFilter) {
        _state.value = _state.value.copy(filter = f)
        prefs.edit()
            .putString("filterCategories", f.categoryIds.joinToString(SEP))
            .putString("filterLengths", f.lengths.joinToString(SEP) { it.name })
            .putString("filterTags", f.tags.joinToString(SEP))
            .apply()
        reload()
    }

    val gallery = MutableStateFlow(false)

    fun openGallery() {
        gallery.value = true
    }

    fun showTopics(typeId: String, names: Set<String>) {
        val s = _state.value
        val ids = s.categories.filter { it.category.typeId == typeId }.map { it.category.id }.toSet()
        val hashes = if (names.isEmpty()) null else s.allBooks.filter {
            it.category.id in ids && (s.subjects[it.sha256] ?: "Sin categoría") in names
        }.map { it.sha256 }.toSet()
        setFilter(s.filter.copy(categoryIds = ids, subjectHashes = hashes))
        gallery.value = false
    }

    fun selectSubject(name: String?) {
        val hashes = name?.let { _state.value.subjects.filterValues { it == name }.keys }
        setFilter(_state.value.filter.copy(subjectHashes = hashes))
    }

    val topicNames: Map<String, String> get() = subjectPrefs.all.entries
        .filter { it.key.startsWith("topic:") }
        .associate { it.key.removePrefix("topic:") to it.value.toString() }

    fun applySubjects(choices: Map<String, String>, names: Map<String, String>) {
        val edit = subjectPrefs.edit()
        choices.forEach { (hash, term) ->
            val name = names[term]?.trim().orEmpty()
            if (name.isNotEmpty()) edit.putString(hash, name).putString("topic:$term", name)
        }
        edit.apply()
        selectSubject(null)
    }

    fun clearFilters() = setFilter(BookFilter.NONE)

    fun clearCategories() = setFilter(_state.value.filter.copy(categoryIds = emptySet(), subjectHashes = null))

    fun toggleCategories(ids: Set<String>) {
        if (gallery.value) {
            setFilter(_state.value.filter.copy(categoryIds = ids, subjectHashes = null))
            return
        }
        val cur = _state.value.filter.categoryIds
        val next = if (cur.containsAll(ids)) cur - ids else if (_state.value.filter.subjectHashes != null) ids else cur + ids
        setFilter(_state.value.filter.copy(categoryIds = next, subjectHashes = null))
    }

    fun toggleLength(l: LengthBucket) {
        val cur = _state.value.filter.lengths
        setFilter(_state.value.filter.copy(lengths = if (l in cur) cur - l else cur + l))
    }

    fun toggleTag(name: String) {
        val cur = _state.value.filter.tags
        val key = dev.lecturas.core.TagRules.key(name)
        val has = cur.any { dev.lecturas.core.TagRules.key(it) == key }
        setFilter(_state.value.filter.copy(tags = if (has) cur.filter { dev.lecturas.core.TagRules.key(it) != key } else cur + name))
    }

    fun setSort(sort: BookSort) {
        prefs.edit().putString("sort", sort.raw).apply()
        _state.value = _state.value.copy(sort = sort)
        reload()
    }

    fun toggleReverse() {
        val r = !_state.value.reverse
        prefs.edit().putBoolean("reverse", r).apply()
        _state.value = _state.value.copy(reverse = r)
        reload()
    }

    fun setView(v: LibraryView) {
        if (v == LibraryView.TOPICS) {
            openGallery()
            return
        }
        gallery.value = false
        prefs.edit().putString("view", v.saved).apply()
        _state.value = _state.value.copy(view = v)
    }

    fun focus(id: String) {
        if (_state.value.focusedId == id) return
        prefs.edit().putString("focused", id).apply()
        _state.value = _state.value.copy(focusedId = id)
    }

    fun newCategory(name: String) {
        viewModelScope.launch(Dispatchers.IO) {
            runCatching { library.createCategory(name) }.onFailure { say(it) }
            LecturasApp.changed()
        }
    }

    // MARK: Search

    fun setQuery(q: String) {
        _query.value = q
        searchJob?.cancel()
        if (q.isBlank()) {
            _results.value = null
            return
        }
        searchJob = viewModelScope.launch {
            delay(150)
            runSearch(q)
        }
    }

    /** EPUB text hits carry no chapter in the core: «bookId:unit» → «Cap. 7» from the book's outline (cached per book). */
    private val _hitChapters = MutableStateFlow<Map<String, String>>(emptyMap())
    val hitChapters: StateFlow<Map<String, String>> = _hitChapters
    private val outlines = HashMap<String, List<dev.lecturas.core.OutlineEntry>>()

    private suspend fun runSearch(q: String) {
        val filter = _state.value.filter
        val r = withContext(Dispatchers.IO) { runCatching { Search.run(library, q, filter) }.getOrNull() }
        if (_query.value != q) return
        _results.value = r
        val epubHits = r?.text?.filter { it.page == null && it.chapter == null } ?: emptyList()
        if (epubHits.isEmpty()) return
        val labels = withContext(Dispatchers.IO) {
            val out = HashMap<String, String>()
            for (h in epubHits) {
                val outline = synchronized(outlines) { outlines[h.bookId] } ?: runCatching {
                    dev.lecturas.core.EpubBook.open(library, h.bookId).use { e -> e.outline().ifEmpty { e.spineSections() } }
                }.getOrDefault(emptyList()).also { o -> synchronized(outlines) { outlines[h.bookId] = o } }
                dev.lecturas.core.BookOutline.chapter(outline, Locator.Epub(h.unit, emptyList(), 0, 0.0))?.let {
                    out["${h.bookId}:${h.unit}"] = dev.lecturas.core.ReaderFormat.chapterLabel(it.title).second
                }
            }
            out
        }
        if (_query.value == q) _hitChapters.value = _hitChapters.value + labels
    }

    // MARK: Import

    /** Imports content URIs (picker, share, «Abrir con»): `.lecturas` archives and books, with per-file status. */
    fun import(uris: List<Uri>) {
        if (uris.isEmpty() || _batch.value?.running == true) return
        cancelImport = AtomicBoolean(false)
        val cancelled = cancelImport
        val names = uris.map { displayName(it) }
        _batch.value = ImportBatch(names.map { ImportRow(it, ImportStatus.LOADING, ImportBatch.PENDING) }, running = true)
        viewModelScope.launch(Dispatchers.IO) {
            val dir = File(context.cacheDir, "import/${IdGenerator.make()}").apply { mkdirs() }
            val rows = names.map { ImportRow(it, ImportStatus.LOADING, ImportBatch.PENDING) }.toMutableList()
            fun publish(running: Boolean, header: String = "") { _batch.value = ImportBatch(rows.toList(), running, header) }
            val results = ArrayList<ImportResult>()
            try {
                for ((i, uri) in uris.withIndex()) {
                    if (cancelled.get()) {
                        rows[i] = ImportRow(names[i], ImportStatus.CANCELLED, "Cancelado")
                        results += ImportResult(names[i], ImportStatus.CANCELLED)
                        continue
                    }
                    rows[i] = rows[i].copy(label = "Cargando…")
                    publish(true)
                    val local = runCatching { copyIn(uri, File(dir, "$i").apply { mkdirs() }, names[i]) }.getOrElse { e ->
                        val r = ImportResult(names[i], ImportStatus.FAILED, error = asLibreta(e))
                        rows[i] = ImportRow(names[i], r.status, r.label)
                        results += r
                        null
                    } ?: continue
                    val r = if (isLecturasArchive(local)) importArchive(local) else Importer.run(
                        library, listOf(local), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages, scanReader = AndroidImages::recognize, organizeOffline = true),
                        isCancelled = { cancelled.get() },
                    ).firstOrNull() ?: ImportResult(names[i], ImportStatus.REJECTED, error = Errors.invalid("No es un PDF ni un EPUB"))
                    rows[i] = ImportRow(names[i], r.status, r.label, r.book?.id)
                    results += r
                    publish(true)
                    LecturasApp.changed()
                }
            } finally {
                dir.deleteRecursively()
                val summary = ImportSummary(results)
                publish(false, summary.header)
                LecturasApp.changed()
                LecturasApp.startIndexing(context)
                val added = results.filter { it.status == ImportStatus.ADDED }
                if (results.size == 1 && added.size == 1) _openFicha.value = added[0].book?.id
                added.lastOrNull()?.book?.id?.let { focus(it) }
            }
        }
    }

    fun cancelImport() = cancelImport.set(true)

    fun dismissBatch() {
        if (_batch.value?.running != true) _batch.value = null
    }

    fun fichaOpened() {
        _openFicha.value = null
    }

    private fun importArchive(file: File): ImportResult = try {
        val r = LecturasArchive.importArchive(library, file)
        ImportResult(file.name, ImportStatus.ADDED, r.book)
    } catch (e: LibretaException) {
        if (e.message.startsWith("Ya está: ")) {
            val keep = File(context.cacheDir, "merge-${IdGenerator.make()}.lecturas")
            file.copyTo(keep, overwrite = true)
            _merge.value = MergeOffer(keep, e.message.removePrefix("Ya está: "))
            ImportResult(file.name, ImportStatus.SKIPPED, duplicateTitle = e.message.removePrefix("Ya está: "))
        } else ImportResult(file.name, ImportStatus.REJECTED, error = e)
    } catch (e: Exception) {
        ImportResult(file.name, ImportStatus.FAILED, error = asLibreta(e))
    }

    /** «Ya tenés este libro. ¿Sumar sus anotaciones y notas?» answered. */
    fun answerMerge(accept: Boolean) {
        val offer = _merge.value ?: return
        _merge.value = null
        viewModelScope.launch(Dispatchers.IO) {
            if (accept) {
                runCatching { LecturasArchive.importArchive(library, offer.file, merge = true) }
                    .onSuccess { say("Anotaciones y notas sumadas a «${it.book.title}»") }
                    .onFailure { say(it) }
                LecturasApp.changed()
            }
            offer.file.delete()
        }
    }

    // MARK: Delete (D16: hidden at once, undo banner, purged later)

    fun delete(book: Book) {
        viewModelScope.launch(Dispatchers.IO) {
            _pendingDelete.value?.let { (id, _) -> runCatching { library.purge(listOf(id)) } }
            runCatching { library.markDeleted(listOf(book.id)) }.onFailure { say(it) }
            _pendingDelete.value = book.id to book.title
            LecturasApp.changed()
        }
    }

    fun undoDelete() {
        val (id, _) = _pendingDelete.value ?: return
        _pendingDelete.value = null
        viewModelScope.launch(Dispatchers.IO) {
            runCatching { library.restore(listOf(id)) }
            LecturasApp.changed()
        }
    }

    fun commitDelete() {
        val (id, _) = _pendingDelete.value ?: return
        _pendingDelete.value = null
        viewModelScope.launch(Dispatchers.IO) { runCatching { library.purge(listOf(id)) } }
    }

    // MARK: Whole library (D16, D17 «Datos»)

    /** «Exportar toda la biblioteca…» in progress: done / total, or null. */
    private val _exportAll = MutableStateFlow<Pair<Int, Int>?>(null)
    val exportAll: StateFlow<Pair<Int, Int>?> = _exportAll
    private var cancelExport = AtomicBoolean(false)

    /**
     * Writes one `.lecturas` per book («<file stem>.lecturas»; the folder's provider adds « (1)» on a collision) into the
     * folder picked with `OpenDocumentTree`, with progress and «Cancelar». This is export, not sync: the folder (a card,
     * a computer over USB, a cloud folder the user picked) is how the books reach a new device.
     */
    fun exportAll(tree: Uri) {
        if (_exportAll.value != null) return
        cancelExport = AtomicBoolean(false)
        val cancelled = cancelExport
        viewModelScope.launch(Dispatchers.IO) {
            val books = runCatching { library.books() }.getOrDefault(emptyList())
            _exportAll.value = 0 to books.size
            var done = 0
            var failed = 0
            try {
                val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                val tmp = File(context.cacheDir, "export-all").apply { deleteRecursively(); mkdirs() }
                for (b in books) {
                    if (cancelled.get()) break
                    try {
                        val f = File(tmp, "book.lecturas")
                        LecturasArchive.export(library, b.id, f)
                        val stem = b.fileName.substringBeforeLast('.').ifBlank { Exports.baseName(b) }
                        val doc = DocumentsContract.createDocument(context.contentResolver, parent, LecturasArchive.MIMETYPE, "$stem.lecturas")
                            ?: throw Errors.ioError("No se pudo crear «$stem.lecturas»")
                        context.contentResolver.openOutputStream(doc)?.use { o -> f.inputStream().use { it.copyTo(o, 1 shl 20) } }
                            ?: throw Errors.ioError("No se pudo escribir «$stem.lecturas»")
                        f.delete()
                        done++
                    } catch (e: Exception) {
                        failed++
                    }
                    _exportAll.value = (done + failed) to books.size
                }
                tmp.deleteRecursively()
                say(
                    when {
                        cancelled.get() -> "Exportación cancelada · ${Format.number(done)} de ${Format.number(books.size)} libros"
                        failed > 0 -> "${Format.number(done)} libros exportados · ${Format.number(failed)} con error"
                        else -> "${Format.number(done)} ${if (done == 1) "libro exportado" else "libros exportados"}"
                    },
                )
            } catch (e: Exception) {
                say(e)
            } finally {
                _exportAll.value = null
            }
        }
    }

    fun cancelExportAll() = cancelExport.set(true)

    /** «Importar una carpeta…»: every PDF, EPUB and `.lecturas` directly inside the picked folder. */
    fun importFolder(tree: Uri) {
        viewModelScope.launch {
            val uris = withContext(Dispatchers.IO) {
                runCatching {
                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                    val out = ArrayList<Pair<String, Uri>>()
                    context.contentResolver.query(
                        children, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null,
                    )?.use { c ->
                        while (c.moveToNext()) {
                            val name = c.getString(1) ?: continue
                            val ext = name.substringAfterLast('.', "").lowercase()
                            if (ext in setOf("pdf", "epub", "lecturas")) out += name to DocumentsContract.buildDocumentUriUsingTree(tree, c.getString(0))
                        }
                    }
                    out.sortedBy { it.first.lowercase() }.map { it.second }
                }.getOrDefault(emptyList())
            }
            if (uris.isEmpty()) say("La carpeta no tiene PDFs, EPUBs ni archivos .lecturas") else import(uris)
        }
    }

    /** «Revisar biblioteca»: the database's integrity and foreign keys, and every book's file in place. */
    suspend fun checkLibrary(): String = withContext(Dispatchers.IO) {
        runCatching {
            val problems = ArrayList<String>()
            val ic = library.integrityCheck()
            if (ic != "ok") problems += "La base tiene un problema: $ic"
            val fk = library.foreignKeyCheck()
            if (fk.isNotEmpty()) problems += "${fk.size} referencias rotas en la base"
            val missing = library.books().filter { !library.fileOf(it).isFile }
            if (missing.isNotEmpty()) problems += "Falta el archivo de ${missing.size} ${if (missing.size == 1) "libro" else "libros"}: " +
                missing.take(3).joinToString(", ") { "«${it.title}»" }
            if (problems.isEmpty()) "Todo en orden: ${Format.number(library.books().size)} libros revisados" else problems.joinToString("\n")
        }.getOrElse { asLibreta(it).message }
    }

    /** Space used on this device: books, covers, notes (bytes). */
    suspend fun spaceUsed(): Triple<Long, Long, Long> = withContext(Dispatchers.IO) {
        fun size(f: File): Long = if (f.isFile) f.length() else f.listFiles()?.sumOf { size(it) } ?: 0L
        val home = LecturasApp.home(context)
        Triple(size(File(home, "books")), size(File(home, "covers")), size(File(home, "notes")))
    }

    // MARK: Messages

    fun say(text: String) {
        _message.value = text
    }

    fun say(e: Throwable) = say(asLibreta(e).message)

    fun messageShown() {
        _message.value = null
    }

    // MARK: Helpers

    private fun displayName(uri: Uri): String {
        if (uri.scheme == "file") return File(uri.path ?: "archivo").name
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        }.getOrNull()?.takeIf { it.isNotBlank() } ?: (uri.lastPathSegment?.substringAfterLast('/') ?: "archivo")
    }

    private fun copyIn(uri: Uri, dir: File, name: String): File {
        val safe = name.replace('/', '_').replace('\u0000', '_').ifBlank { "archivo" }
        val out = File(dir, safe)
        (context.contentResolver.openInputStream(uri) ?: throw Errors.ioError("No se puede leer $name")).use { input ->
            out.outputStream().use { input.copyTo(it, 1 shl 20) }
        }
        return out
    }

    companion object {
        private const val SEP = "\u001F"

        private fun split(v: String?): List<String> = v?.split(SEP)?.filter { it.isNotEmpty() } ?: emptyList()

        fun savedFilter(prefs: android.content.SharedPreferences): BookFilter = BookFilter(
            categoryIds = split(prefs.getString("filterCategories", null)).toSet(),
            lengths = split(prefs.getString("filterLengths", null)).mapNotNull { n -> LengthBucket.entries.firstOrNull { it.name == n } }.toSet(),
            tags = split(prefs.getString("filterTags", null)),
        )

        fun asLibreta(e: Throwable): LibretaException = e as? LibretaException
            ?: LibretaException(dev.libreta.core.LibretaErrorCode.IO, spanish(e))

        /** Platform errors in Spanish (review round 2: «open failed: EACCES (Permission denied)» reached the snackbar). */
        fun spanish(e: Throwable): String {
            val m = e.message ?: ""
            return when {
                e is SecurityException || "EACCES" in m || "Permission denied" in m ->
                    "Lecturas no tiene permiso para leer ese archivo. Abrilo desde Archivos o con «Cargar libros»."
                e is java.io.FileNotFoundException || "ENOENT" in m -> "No se encontró el archivo."
                "ENOSPC" in m -> "No queda espacio en el dispositivo."
                m.isBlank() -> "Error inesperado"
                else -> m
            }
        }

        /** A `.lecturas` archive: a zip whose first entry is `mimetype` = `application/vnd.lecturas+zip`. */
        fun isLecturasArchive(f: File): Boolean {
            if (f.name.lowercase().endsWith(".lecturas")) return true
            val head = ByteArray(120)
            val n = runCatching { f.inputStream().use { it.read(head) } }.getOrDefault(0)
            if (n < 60 || head[0] != 0x50.toByte() || head[1] != 0x4B.toByte()) return false
            return String(head, 0, n, Charsets.ISO_8859_1).contains("mimetype" + LecturasArchive.MIMETYPE)
        }

        /** Built-in guide categories shown as one chip. */
        fun guideIds(categories: List<CategoryCount>): Set<String> =
            categories.filter { it.category.builtin in Category.guideSlugs }.map { it.category.id }.toSet()
    }
}
