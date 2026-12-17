package dev.libreta.app

import android.app.Application
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverSpec
import dev.libreta.core.ElementContent
import dev.libreta.core.Folder
import dev.libreta.core.ImageData
import dev.libreta.core.LibretaArchive
import dev.libreta.core.LibretaErrorCode
import dev.libreta.core.LibretaException
import dev.libreta.core.LibretaStore
import dev.libreta.core.Notebook
import dev.libreta.core.NotebookFilter
import dev.libreta.core.NotebookSort
import dev.libreta.core.NotebookSummary
import dev.libreta.core.OperationLog
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperSpec
import dev.libreta.core.PdfImporter
import dev.libreta.core.PdfLimits
import dev.libreta.core.Rect
import dev.libreta.core.SearchHit
import dev.libreta.core.TrashContents
import dev.libreta.core.allFolders
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.deleteFolderForever
import dev.libreta.core.deleteNotebookForever
import dev.libreta.core.deletePagesForever
import dev.libreta.core.duplicateNotebook
import dev.libreta.core.importImage
import dev.libreta.core.openArchive
import dev.libreta.core.importPdf
import dev.libreta.core.moveFolder
import dev.libreta.core.moveNotebook
import dev.libreta.core.notebooks
import dev.libreta.core.page
import dev.libreta.core.pages
import dev.libreta.core.renameFolder
import dev.libreta.core.renameNotebook
import dev.libreta.core.restoreFolder
import dev.libreta.core.restoreNotebook
import dev.libreta.core.restorePages
import dev.libreta.core.search
import dev.libreta.core.setCover
import dev.libreta.core.setFavorite
import dev.libreta.core.trash
import dev.libreta.core.trashFolder
import dev.libreta.core.trashNotebook
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.min

/** What the library shows. */
sealed class LibraryFilter {
    object All : LibraryFilter()
    object Favorites : LibraryFilter()
    object Recent : LibraryFilter()
    data class InFolder(val folderId: String) : LibraryFilter()
    object Trash : LibraryFilter()
    /** «Mis dispositivos» (sync between the user's devices, package `sync`). */
    object Devices : LibraryFilter()
    /** One paired device, by its pin (hex). */
    data class Device(val pin: String) : LibraryFilter()
    /** «Vincular dispositivo». */
    object Pair : LibraryFilter()

    /** The sync screens: no notebooks, no «Nueva». */
    val isSync: Boolean get() = this == Devices || this == Pair || this is Device
}

data class FolderEntry(val folder: Folder, val notebookCount: Int, val childCount: Int) {
    /** What the folder chip shows, as on Mac and iPad: its notebooks plus its subfolders (a folder of folders is not «0»). */
    val count: Int get() = notebookCount + childCount
}

data class LibraryState(
    val filter: LibraryFilter = LibraryFilter.All,
    val sort: NotebookSort = NotebookSort.MODIFIED,
    val query: String = "",
    val folders: List<Folder> = emptyList(),
    /** Folders shown as tiles (children of the open folder, or the root ones in «Todas»). */
    val folderTiles: List<FolderEntry> = emptyList(),
    val notebooks: List<NotebookSummary> = emptyList(),
    val trash: TrashContents? = null,
    val trashCount: Int = 0,
    val hits: List<SearchHit> = emptyList(),
    val loaded: Boolean = false,
) {
    val title: String
        get() = when (val f = filter) {
            LibraryFilter.All -> "Todas las libretas"
            LibraryFilter.Favorites -> "Favoritas"
            LibraryFilter.Recent -> "Recientes"
            LibraryFilter.Trash -> "Papelera"
            // «Vincular dispositivo» is the pairing page's own heading: the bar names the destination, as in Lienzo.
            LibraryFilter.Devices, is LibraryFilter.Device, LibraryFilter.Pair -> "Mis dispositivos"
            is LibraryFilter.InFolder -> folders.firstOrNull { it.id == f.folderId }?.title ?: "Carpeta"
        }
}

sealed class Screen {
    object Library : Screen()
    data class Editor(val notebookId: String, val pageId: String?) : Screen()
}

/** Images shared to Libreta, waiting for the user to pick a notebook. */
data class PendingShare(val images: List<Uri>)

/**
 * The app's state: the library (filters, folders, notebooks, trash, search) and the open notebook. Every store call
 * runs on [Libraries.dispatcher]; results are published here on the main thread.
 */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    val store: LibretaStore = Libraries.store(app)
    /** Sync between the user's devices («Mis dispositivos»); off until the user turns it on. */
    val sync: dev.mochila.sync.SyncService get() = dev.libreta.app.sync.SyncServices.service()
    val render = RenderService(store)

    private val _library = MutableStateFlow(LibraryState())
    val library: StateFlow<LibraryState> = _library
    private val _screen = MutableStateFlow<Screen>(Screen.Library)
    val screen: StateFlow<Screen> = _screen
    private val _editor = MutableStateFlow<EditorModel?>(null)
    val editor: StateFlow<EditorModel?> = _editor
    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 8)
    val messages: SharedFlow<String> = _messages
    private val _share = MutableStateFlow<PendingShare?>(null)
    val share: StateFlow<PendingShare?> = _share
    /** Work in progress shown by the library (imports). */
    private val _busy = MutableStateFlow<String?>(null)
    val busy: StateFlow<String?> = _busy

    private var searchJob: Job? = null

    private val syncProbe = dev.libreta.sync.LibretaDirtyEditorProbe { id ->
        _editor.value?.let { it.notebookId == id && it.state.value.text != null } == true
    }

    init {
        Tools.load(app)
        viewModelScope.launch {
            withContext(Libraries.dispatcher) {
                Libraries.maintain(store)
                Documents.cleanUp(app)
            }
            refresh()
        }
        // Sync: apply defers a notebook with a text session open in the editor, and received revisions reload the
        // library and the open notebook (the store's data_version does not move for writes on the same connection).
        dev.libreta.app.sync.SyncServices.editorProbe = syncProbe
        viewModelScope.launch {
            dev.libreta.app.sync.SyncServices.changes.collect { change ->
                refresh()
                val e = _editor.value
                if (e != null && e.notebookId in change.notebooks && e.state.value.text == null) {
                    openNotebook(e.notebookId, e.state.value.currentPage?.id)
                }
            }
        }
    }

    override fun onCleared() {
        if (dev.libreta.app.sync.SyncServices.editorProbe === syncProbe) dev.libreta.app.sync.SyncServices.editorProbe = null
        super.onCleared()
    }

    private val context: Context get() = getApplication()

    fun message(text: String) {
        _messages.tryEmit(text)
    }

    /** Runs a store action off the main thread, then refreshes the library; errors become messages. */
    private fun <T> act(context: String? = null, body: () -> T, done: (T) -> Unit = {}) {
        viewModelScope.launch {
            val r = withContext(Libraries.dispatcher) { runCatching(body) }
            r.onSuccess(done).onFailure { _messages.tryEmit(Formatting.error(it, context)) }
            refresh()
        }
    }

    /** Waits for queued store work (tests). */
    suspend fun idle() {
        withContext(Libraries.dispatcher) {}
        withContext(Dispatchers.Main) {}
    }

    // MARK: Library

    fun refresh() {
        viewModelScope.launch {
            val s = _library.value
            val next = withContext(Libraries.dispatcher) {
                runCatching {
                    val folders = store.allFolders()
                    val live = folders.filter { it.deletedAt == null }
                    val trash = store.trash()
                    val trashCount = trash.folders.size + trash.notebooks.size + trash.pages.size
                    val all = store.notebooks(NotebookFilter.All, s.sort)
                    fun entry(f: Folder) = FolderEntry(
                        f, all.count { it.notebook.folderId == f.id }, live.count { it.parentId == f.id },
                    )
                    when (val f = s.filter) {
                        LibraryFilter.All -> s.copy(
                            folders = live, folderTiles = live.filter { it.parentId == null }.map(::entry),
                            notebooks = all, trash = null, trashCount = trashCount, loaded = true,
                        )
                        LibraryFilter.Favorites -> s.copy(
                            folders = live, folderTiles = emptyList(), notebooks = store.notebooks(NotebookFilter.Favorites, s.sort),
                            trash = null, trashCount = trashCount, loaded = true,
                        )
                        LibraryFilter.Recent -> s.copy(
                            folders = live, folderTiles = emptyList(), notebooks = store.notebooks(NotebookFilter.Recent(30), s.sort),
                            trash = null, trashCount = trashCount, loaded = true,
                        )
                        is LibraryFilter.InFolder -> {
                            if (live.none { it.id == f.folderId }) {
                                s.copy(filter = LibraryFilter.All, folders = live, folderTiles = live.filter { it.parentId == null }.map(::entry),
                                    notebooks = all, trash = null, trashCount = trashCount, loaded = true)
                            } else s.copy(
                                folders = live, folderTiles = live.filter { it.parentId == f.folderId }.map(::entry),
                                notebooks = store.notebooks(NotebookFilter.InFolder(f.folderId), s.sort),
                                trash = null, trashCount = trashCount, loaded = true,
                            )
                        }
                        LibraryFilter.Trash -> s.copy(
                            folders = live, folderTiles = emptyList(), notebooks = emptyList(), trash = trash, trashCount = trashCount, loaded = true,
                        )
                        LibraryFilter.Devices, LibraryFilter.Pair, is LibraryFilter.Device -> s.copy(
                            folders = live, folderTiles = emptyList(), notebooks = emptyList(), trash = null, trashCount = trashCount, loaded = true,
                        )
                    }
                }.getOrNull()
            } ?: return@launch
            // Only if nothing changed the filter meanwhile.
            if (_library.value.filter == s.filter && _library.value.sort == s.sort) {
                _library.value = next.copy(query = _library.value.query, hits = _library.value.hits)
            }
        }
    }

    fun show(filter: LibraryFilter) {
        _library.value = _library.value.copy(filter = filter, query = "", hits = emptyList())
        refresh()
    }

    fun sort(sort: NotebookSort) {
        _library.value = _library.value.copy(sort = sort)
        refresh()
    }

    fun search(query: String) {
        _library.value = _library.value.copy(query = query)
        searchJob?.cancel()
        if (query.isBlank()) {
            _library.value = _library.value.copy(hits = emptyList())
            return
        }
        searchJob = viewModelScope.launch {
            delay(150)
            val hits = withContext(Libraries.dispatcher) { runCatching { store.search(query, 100) }.getOrDefault(emptyList()) }
            if (_library.value.query == query) _library.value = _library.value.copy(hits = hits)
        }
    }

    fun createNotebook(title: String, cover: CoverSpec, paper: PaperSpec, folderId: String?, open: Boolean = true) =
        act("No se pudo crear la libreta", { store.createNotebook(title, folderId, cover, paper) }) { if (open) openNotebook(it.id) }

    fun createFolder(title: String, parentId: String?) = act("No se pudo crear la carpeta", { store.createFolder(title, parentId) })
    fun renameFolder(id: String, title: String) = act("No se pudo renombrar", { store.renameFolder(id, title) })
    fun moveFolder(id: String, parentId: String?) = act("No se pudo mover", { store.moveFolder(id, parentId) })
    fun trashFolder(id: String) = act("No se pudo eliminar", { store.trashFolder(id) })
    fun renameNotebook(id: String, title: String) = act("No se pudo renombrar", { store.renameNotebook(id, title) })
    fun setCover(id: String, cover: CoverSpec) = act("No se pudo cambiar la portada", { store.setCover(id, cover) })
    fun duplicateNotebook(id: String) = act("No se pudo duplicar", { store.duplicateNotebook(id) })
    fun moveNotebook(id: String, folderId: String?) = act("No se pudo mover", { store.moveNotebook(id, folderId) })
    fun setFavorite(id: String, on: Boolean) = act(null, { store.setFavorite(id, on) })
    fun trashNotebook(id: String) = act("No se pudo eliminar", { store.trashNotebook(id) }) { message("Libreta en la Papelera") }
    fun restoreNotebook(id: String) = act("No se pudo restaurar", { store.restoreNotebook(id) })
    fun restoreFolder(id: String) = act("No se pudo restaurar", { store.restoreFolder(id) })
    fun restorePage(id: String) = act("No se pudo restaurar", { store.restorePages(listOf(id)) })
    fun deleteNotebookForever(id: String) = act("No se pudo eliminar", { store.deleteNotebookForever(id) })
    fun deleteFolderForever(id: String) = act("No se pudo eliminar", { store.deleteFolderForever(id) })
    fun deletePageForever(id: String) = act("No se pudo eliminar", { store.deletePagesForever(listOf(id)) })

    fun emptyTrash() = act("No se pudo vaciar la Papelera", {
        val t = store.trash()
        if (t.pages.isNotEmpty()) store.deletePagesForever(t.pages.map { it.id })
        t.notebooks.forEach { store.deleteNotebookForever(it.id) }
        t.folders.forEach { store.deleteFolderForever(it.id) }
    })

    /** Photo cover from an image («Foto propia…»): imports the image and returns its asset id. */
    fun importCoverImage(uri: Uri, done: (String) -> Unit) {
        viewModelScope.launch {
            val r = withContext(Libraries.dispatcher) { runCatching { store.importImage(readUri(uri, 50L * 1024 * 1024 + 1)).id } }
            r.onSuccess(done).onFailure { _messages.tryEmit(Formatting.error(it, "No se pudo usar la imagen")) }
        }
    }

    // MARK: Files in and out

    fun displayName(uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/')

    /** Reads a document (refusing more than `limit` bytes). */
    fun readUri(uri: Uri, limit: Long): ByteArray {
        val input = context.contentResolver.openInputStream(uri) ?: throw LibretaException(LibretaErrorCode.IO, "No se pudo abrir el archivo")
        input.use {
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val n = it.read(buf)
                if (n < 0) break
                total += n
                if (total > limit) throw LibretaException(LibretaErrorCode.INVALID, "El archivo es demasiado grande")
                out.write(buf, 0, n)
            }
            return out.toByteArray()
        }
    }

    private fun folderForImports(): String? = (_library.value.filter as? LibraryFilter.InFolder)?.folderId

    /**
     * A `.libreta` or a PDF (by content). Neither is read whole into memory here: the archive streams into the core,
     * the PDF goes through a temporary file ([Documents]). A `.libreta` goes through the core's `openArchive`: with an
     * `append` object (a package another app sends, e.g. Lecturas' notes) it is received into its linked notebook,
     * which opens at the first appended page (its last page when nothing new arrived); otherwise it imports as a new
     * notebook (docs/SPEC.md «Receiving notes from Lecturas»).
     */
    fun importDocument(uri: Uri, open: Boolean = true) {
        val name = displayName(uri) ?: "Documento"
        _busy.value = "Importando «$name»…"
        viewModelScope.launch {
            val folder = folderForImports()
            val r = withContext(Libraries.dispatcher) {
                runCatching {
                    Documents.open(context, uri).use { input ->
                        if (Documents.isPdf(Documents.peek(input))) {
                            Documents.withTempCopy(context, input, "pdf", PdfLimits.MAX_BYTES.toLong(), PdfImporter.TOO_LARGE) { file ->
                                Opened(store.importPdf(file, name, folder).notebook)
                            }
                        } else {
                            val opened = store.openArchive(input, folder)
                            val received = opened.receive ?: return@use Opened(opened.notebook)
                            val page = received.firstAppendedPageId ?: store.pages(received.notebook.id).lastOrNull()?.id
                            Opened(received.notebook, received.message, page)
                        }
                    }
                }
            }
            _busy.value = null
            r.onSuccess { o ->
                message(o.message ?: "Importada «${o.notebook.title}»")
                if (open) openNotebook(o.notebook.id, o.pageId)
            }.onFailure { _messages.tryEmit(Formatting.error(it, "No se pudo importar «$name»")) }
            refresh()
        }
    }

    /** What [importDocument] opens: the notebook, the confirmation of a receive, the page to show. */
    private data class Opened(val notebook: Notebook, val message: String? = null, val pageId: String? = null)

    /** `.libreta` of a notebook written (streamed) to the exports directory (share sheet). */
    suspend fun exportLibreta(notebookId: String): File = withContext(Libraries.dispatcher) {
        val title = Exports.title(store, notebookId)
        Exports.exportFile(context, Formatting.fileName(title, LibretaArchive.FILE_EXTENSION)).also { Exports.libreta(store, notebookId, it) }
    }

    /** «Guardar en Archivos»: the `.libreta` streamed into the chosen document (never whole in memory). */
    fun exportLibretaTo(notebookId: String, uri: Uri) = act("No se pudo guardar", {
        val out = context.contentResolver.openOutputStream(uri, "wt") ?: throw LibretaException(LibretaErrorCode.IO, "No se pudo escribir el archivo")
        out.use { Exports.libreta(store, notebookId, it) }
    }) { message("Guardado") }

    /** PDF of a notebook (or some pages): drawn off the store thread, page by page (`progress(done, total)`). */
    suspend fun exportPdf(notebookId: String, pageIds: List<String>, progress: (Int, Int) -> Unit = { _, _ -> }): File {
        val title = withContext(Libraries.dispatcher) { Exports.title(store, notebookId) }
        val f = Exports.exportFile(context, Formatting.fileName(title, "pdf"))
        Exports.pdf(store, render, notebookId, pageIds, f, progress)
        return f
    }

    suspend fun exportImage(notebookId: String, pageId: String, format: ImageFormat): File {
        val (title, page, number) = withContext(Libraries.dispatcher) {
            val page = store.page(pageId) ?: throw LibretaException.notFound("la página", pageId)
            Triple(Exports.title(store, notebookId), page, store.pages(notebookId).indexOfFirst { it.id == pageId } + 1)
        }
        val bytes = Exports.image(store, render, page, format)
        return withContext(Exports.dispatcher) { Exports.writeShareFile(context, Formatting.fileName("$title p$number", format.extension), bytes) }
    }

    /** An export running (what, pages done of total; total 0 while it starts), shown with «Cancelar». */
    data class ExportProgress(val label: String, val done: Int, val total: Int)

    private val _export = MutableStateFlow<ExportProgress?>(null)
    val export: StateFlow<ExportProgress?> = _export
    private var exportJob: Job? = null

    /**
     * Runs an export in the view model's scope — it outlives the dialog that started it (a dialog's own scope is
     * cancelled as soon as it closes) — then hands the file to `deliver` (the share sheet). One export at a time.
     */
    fun runExport(label: String, deliver: (File, String) -> Unit, work: suspend (progress: (Int, Int) -> Unit) -> Pair<File, String>) {
        exportJob?.cancel()
        val progress = ExportProgress(label, 0, 0)
        _export.value = progress
        var job: Job? = null
        job = viewModelScope.launch {
            val r = runCatching { work { done, total -> if (exportJob === job) _export.value = ExportProgress(label, done, total) } }
            if (exportJob === job) _export.value = null
            r.onSuccess { (f, mime) -> deliver(f, mime) }.onFailure { e ->
                if (e !is kotlinx.coroutines.CancellationException) _messages.tryEmit(Formatting.error(e, "No se pudo exportar"))
            }
        }
        exportJob = job
    }

    fun cancelExport() {
        val job = exportJob ?: return
        exportJob = null
        job.cancel()
        _export.value = null
        message("Exportación cancelada")
    }

    // MARK: Share target

    fun offerShare(images: List<Uri>) {
        if (images.isNotEmpty()) _share.value = PendingShare(images)
    }

    fun dismissShare() {
        _share.value = null
    }

    /** Shared images go on a new page at the end of a notebook (one undo step each), then the notebook opens. */
    fun addSharedImages(notebookId: String?) {
        val share = _share.value ?: return
        _share.value = null
        viewModelScope.launch {
            val r = withContext(Libraries.dispatcher) {
                runCatching {
                    val id = notebookId ?: store.createNotebook("Imágenes", folderForImports(), CoverSpec.of(CoverDesign.KRAFT), PaperSpec.default).id
                    val log = OperationLog(store, id, sessionId(id))
                    var firstPage: String? = null
                    for (uri in share.images) {
                        val asset = store.importImage(readUri(uri, 50L * 1024 * 1024 + 1))
                        val page = if (notebookId == null && firstPage == null) store.pages(id).first() else log.addPage(PagePosition.End)
                        if (firstPage == null) firstPage = page.id
                        val w = (asset.width ?: 1).toDouble()
                        val h = (asset.height ?: 1).toDouble()
                        val k = min(1.0, min(page.paper.width * 0.8 / w, page.paper.height * 0.8 / h))
                        val frame = Rect((page.paper.width - w * k) / 2, (page.paper.height - h * k) / 2, w * k, h * k)
                        log.addElements(listOf(ElementContent.Image(ImageData(frame, 0.0, null, asset.id))), page.id)
                    }
                    id to firstPage
                }
            }
            r.onSuccess { (id, page) -> openNotebook(id, page) }.onFailure { _messages.tryEmit(Formatting.error(it, "No se pudo añadir la imagen")) }
            refresh()
        }
    }

    // MARK: Editor

    /** The undo history's session of a notebook on this device (stable across relaunches). */
    fun sessionId(notebookId: String): String {
        val prefs = context.getSharedPreferences("libreta-sessions", Context.MODE_PRIVATE)
        val key = LibraryConfig.root(context).path + "|" + notebookId
        return prefs.getString(key, null) ?: dev.libreta.core.IdGenerator.make().also { prefs.edit().putString(key, it).apply() }
    }

    fun openNotebook(id: String, pageId: String? = null) {
        viewModelScope.launch {
            val model = withContext(Libraries.dispatcher) {
                runCatching { EditorModel(context, store, render, id, sessionId(id), viewModelScope, pageId) }
            }
            model.onSuccess {
                _editor.value = it
                _screen.value = Screen.Editor(id, pageId)
            }.onFailure { _messages.tryEmit(Formatting.error(it, "No se pudo abrir la libreta")) }
        }
    }

    fun closeEditor() {
        _editor.value = null
        _screen.value = Screen.Library
        refresh()
    }

    fun notebookTitle(id: String): String? = _library.value.notebooks.firstOrNull { it.notebook.id == id }?.notebook?.title

    @Suppress("unused")
    private fun unused(n: Notebook) = n
}
