package dev.lienzo.app

import android.app.Application
import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import dev.lienzo.core.Actor
import dev.lienzo.core.BatchActivity
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.Board
import dev.lienzo.core.BoardInfo
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.BoardPermission
import dev.lienzo.core.BoardDestination
import dev.lienzo.core.FolderListEntry
import dev.lienzo.core.LienzoErrorCode
import dev.lienzo.core.createFolder
import dev.lienzo.core.deleteFolder
import dev.lienzo.core.folderList
import dev.lienzo.core.moveBoard
import dev.lienzo.core.moveFolder
import dev.lienzo.core.renameFolder
import dev.lienzo.core.Connection
import dev.lienzo.core.ConnectionPatch
import dev.lienzo.core.ConnectionPoint
import dev.lienzo.core.ConnectionShape
import dev.lienzo.core.DeepLink
import dev.lienzo.core.ElementPreset
import dev.lienzo.core.TemplateLanguage
import dev.lienzo.core.TemplatePreset
import dev.lienzo.core.TemplateTarget
import dev.lienzo.core.TemplateUse
import dev.lienzo.core.useTemplate
import dev.lienzo.core.Item
import dev.lienzo.core.ItemColor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.ItemPatch
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoArchive
import dev.lienzo.core.LienzoClock
import dev.lienzo.core.LienzoException
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.LinkPreviewMode
import dev.lienzo.core.LinkPreviewOutcome
import dev.lienzo.core.LinkPreviewer
import dev.lienzo.core.MoveTarget
import dev.lienzo.core.NewItem
import dev.lienzo.core.Placement
import dev.lienzo.core.PlacementDirection
import dev.lienzo.core.SearchHit
import dev.lienzo.core.Some
import dev.lienzo.core.UndoReport
import dev.lienzo.core.WikiLinkResolution
import dev.lienzo.core.Writer
import dev.lienzo.core.acceptBatch
import dev.lienzo.core.activity
import dev.lienzo.core.addColumn
import dev.lienzo.core.addItem
import dev.lienzo.core.addRef
import dev.lienzo.core.batches
import dev.lienzo.core.boardInfo
import dev.lienzo.core.changeFlow
import dev.lienzo.core.connect
import dev.lienzo.core.createBoard
import dev.lienzo.core.delete
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.discardBatch
import dev.lienzo.core.disconnect
import dev.lienzo.core.duplicateItems
import dev.lienzo.core.editItem
import dev.lienzo.core.exportArchive
import dev.lienzo.core.importArchive
import dev.lienzo.core.look
import dev.lienzo.core.readArchive
import dev.lienzo.core.writeArchive
import dev.lienzo.core.moveItems
import dev.lienzo.core.renameBoard
import dev.lienzo.core.setPermission
import dev.lienzo.core.batch
import dev.lienzo.core.updateConnection
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.atomic.AtomicReference

/** A board card's target, for its preview ("Sub-tablero · N tarjetas"). */
data class BoardCardInfo(val boardId: String, val title: String, val itemCount: Int, val childCount: Int, val preview: List<Item>, val exists: Boolean)

/** A reference card's target ("↗ REFERENCIA" + path). */
data class RefInfo(val boardId: String, val itemId: String?, val title: String, val path: String, val exists: Boolean)

/** Everything the canvas draws for the open board. */
data class BoardView(
    val board: Board,
    val path: String,
    /** Parent's path (null for a root board). */
    val parentPath: String?,
    /** Live cards ordered by z. */
    val items: List<Item>,
    val connections: List<Connection>,
    /** Title shown for each card (Spanish fallbacks). */
    val titles: Map<String, String>,
    val boardCards: Map<String, BoardCardInfo>,
    val refs: Map<String, RefInfo>,
    /** Asset id → file of the asset store (image cards, and the preview images and site icons of link/video cards). */
    val assetFiles: Map<String, File>,
    /** Cards written by an agent and still untouched (purple outline + "Claude · …" badge). */
    val agentMarks: Map<String, AgentMark>,
    /** Agent batches waiting for "Aceptar"/"Descartar" on this board. */
    val pending: List<String>,
) {
    val itemsById: Map<String, Item> by lazy { items.associateBy { it.id } }

    /** Cards inside each column, in order. */
    val columnChildren: Map<String, List<Item>> by lazy {
        val columns = items.filter { it.kind == ItemKind.COLUMN }.mapTo(HashSet()) { it.id }
        items.filter { it.parentItemId != null && it.parentItemId in columns }.groupBy { it.parentItemId!! }
            .mapValues { (_, v) -> v.sortedBy { it.sortIndex } }
    }

    /** Cards drawn directly on the canvas (cards inside a live column are drawn by the column). */
    val topLevel: List<Item> by lazy { items.filter { it.parentItemId == null || it.parentItemId !in itemsById } }
}

/** A batch in the Activity tab, with the agent authorship it brought (imports of agent work from the Mac). */
data class ActivityEntry(
    val activity: BatchActivity,
    val boardTitles: List<String>,
    /** Agent that wrote the imported cards (when the batch imported agent work), else the batch actor if an agent. */
    val agentActor: String?,
    /** Agent-authored cards this import brought / still untouched. */
    val agentCards: Int,
    val activeAgentCards: Int,
)

/** Ask the canvas to center on a card (and flash it) or fit the board. `nonce` makes repeats distinct. */
data class FocusRequest(val boardId: String, val itemId: String?, val nonce: Long)

data class LibraryState(
    val loading: Boolean = true,
    val boards: List<BoardListEntry> = emptyList(),
    /** Sidebar folders in tree order (schema v4; [LibraryTree] puts boards in them). */
    val folders: List<FolderListEntry> = emptyList(),
    /** Snackbar text (consumed with [LibraryViewModel.messageShown]). */
    val message: String? = null,
    /** Batch the snackbar's "Deshacer" action undoes. */
    val messageUndoBatch: String? = null,
    /** Bumped for every new message, so the snackbar keeps showing after the text is consumed. */
    val messageId: Long = 0,
    val board: BoardView? = null,
    val canGoBack: Boolean = false,
    val activity: List<ActivityEntry> = emptyList(),
    val focus: FocusRequest? = null,
    /** Last batch written by the user in this session ("Deshacer" in the overflow menu). */
    val canUndo: Boolean = false,
    /** Link/video cards whose preview is being fetched (they show a loading state until it is written). */
    val loadingPreviews: Set<String> = emptySet(),
)

/**
 * Owns the on-device library (`<filesDir>/library`, or [LibraryConfig.overrideRoot] in tests) and every
 * user action. Writes run one at a time off the main thread, each in its own batch (actor `user`); the
 * state is rebuilt from the store after each write and whenever the change log moves ([changeFlow]).
 */
class LibraryViewModel @JvmOverloads constructor(
    application: Application,
    private val location: LibraryLocation = LibraryConfig.location(application),
    private val previewer: LinkPreviewer = LibraryConfig.previewer(),
) : AndroidViewModel(application) {
    private val _state = MutableStateFlow(LibraryState())
    val state: StateFlow<LibraryState> = _state.asStateFlow()

    /** Completed once the library is open (actions requested before that wait for it). */
    private val opened = CompletableDeferred<LienzoStore?>()
    private var store: LienzoStore? = null
    private val provenance = Provenance.shared(File(location.root, Provenance.FILE_NAME))
    private val previewQueue = LinkPreviewQueue.shared(application)

    /** Previews being fetched per card (main thread only): a card re-pointed while loading has two. */
    private val previewsLoading = HashMap<String, Int>()

    @OptIn(ExperimentalCoroutinesApi::class)
    private val writes = Dispatchers.IO.limitedParallelism(1)
    private val refreshLock = Mutex()

    private var currentBoardId: String? = null
    private val history = ArrayDeque<String>()
    private val userBatches = ArrayDeque<String>()
    private var focusNonce = 0L

    /** The library's connection once opened (also while [init] is still setting up), for [onCleared] to close. */
    private val openStore = AtomicReference<LienzoStore?>(null)

    /** Every coroutine of [viewModelScope] (its job is cancelled before [onCleared] runs). */
    private val work: Job = viewModelScope.coroutineContext.job

    init {
        viewModelScope.launch {
            val s = try {
                withContext(Dispatchers.IO) { LienzoStore(location).also { openStore.set(it) } }
            } catch (e: LienzoException) {
                _state.update { it.copy(loading = false, message = "No se pudo abrir la biblioteca: ${UserErrors.describe(e)}", messageId = it.messageId + 1) }
                opened.complete(null)
                return@launch
            }
            store = s
            val app = getApplication<Application>()
            currentBoardId = withContext(Dispatchers.IO) {
                LibraryConfig.lastBoard(app, location)?.takeIf { s.board(it) != null }
                    ?: s.rootBoards().firstOrNull()?.id
            }
            withContext(Dispatchers.IO) { provenance.prune { entity, id -> Provenance.liveVersion(s, entity, id) } }
            opened.complete(s)
            refresh()
        }
    }

    /**
     * Keeps the state in step with writes made elsewhere (share sheet, link previews, tests) while the UI is
     * visible: MainActivity runs it in `repeatOnLifecycle(STARTED)`, so nothing polls in the background. It
     * refreshes once on start (catching up with whatever happened meanwhile), then on every change. Every writer
     * on Android is in this process and posts [dev.lienzo.core.ChangeNotifier]: the poll is only a slow fallback.
     * This view model's own writes refresh by themselves.
     */
    suspend fun observeChanges() {
        val s = opened.await() ?: return
        // Observe from the seq read before the refresh, so writes racing with it still trigger another one.
        val since = withContext(Dispatchers.IO) { s.latestSeq() }
        refresh()
        resumePendingLinkPreviews(s)
        s.changeFlow(since = since, pollIntervalMs = FALLBACK_POLL_MS).collect { refresh() }
    }

    // MARK: - State

    private suspend fun refresh() {
        refreshLock.withLock { refreshLocked() }
    }

    private suspend fun refreshLocked() {
        val s = store ?: return
        val result = withContext(Dispatchers.IO) {
            runCatching {
                val boards = s.boardList()
                var id = currentBoardId
                if (id != null && s.board(id) == null) {
                    // The open board was deleted (here or by an undo): fall back to its nearest live ancestor.
                    id = s.board(id, includeDeleted = true)?.parentId?.let { p -> generateSequence(p) { s.board(it, true)?.parentId }.firstOrNull { s.board(it) != null } }
                        ?: boards.firstOrNull()?.board?.id
                    currentBoardId = id
                }
                if (id == null) currentBoardId = boards.firstOrNull()?.board?.id.also { id = it }
                Snapshot(boards, s.folderList(), id?.let { buildView(s, it) }, buildActivity(s))
            }
        }
        result.onSuccess { (boards, folders, view, activity) ->
            _state.update { st ->
                st.copy(
                    loading = false, boards = boards, folders = folders, board = view, activity = activity,
                    canGoBack = history.isNotEmpty(), canUndo = userBatches.isNotEmpty(),
                )
            }
        }.onFailure { e -> _state.update { it.copy(loading = false, message = "No se pudo leer la biblioteca: ${UserErrors.describe(e)}", messageId = it.messageId + 1) } }
    }

    private data class Snapshot(val boards: List<BoardListEntry>, val folders: List<FolderListEntry>, val board: BoardView?, val activity: List<ActivityEntry>)

    private fun buildView(s: LienzoStore, boardId: String): BoardView = s.read {
        val snap = s.snapshot(boardId)
        val items = snap.items.sortedWith(compareBy<Item> { it.z }.thenBy { it.createdAt })
        val titles = HashMap<String, String>()
        val boardCards = HashMap<String, BoardCardInfo>()
        val refs = HashMap<String, RefInfo>()
        val assets = HashMap<String, File>()
        for (i in items) {
            titles[i.id] = title(s, i)
            when (i.kind) {
                ItemKind.BOARD -> {
                    val t = i.content.linkedBoardId
                    val b = t?.let { s.board(it) }
                    boardCards[i.id] = BoardCardInfo(
                        boardId = t ?: "", title = b?.title ?: i.content.title ?: "Tablero",
                        itemCount = b?.let { s.itemCount(it.id) } ?: 0, childCount = b?.let { s.children(it.id).size } ?: 0,
                        preview = b?.let { s.previewItems(it.id, 4) } ?: emptyList(), exists = b != null,
                    )
                }
                ItemKind.REF -> {
                    val t = i.content.linkedBoardId
                    val b = t?.let { s.board(it) }
                    val target = i.content.linkedItemId?.let { s.item(it) }
                    refs[i.id] = RefInfo(
                        boardId = t ?: "", itemId = i.content.linkedItemId,
                        title = if (b == null) i.content.title ?: "Referencia" else if (target != null) "${b.title} › ${title(s, target)}" else b.title,
                        path = b?.let { s.path(it.id) } ?: "", exists = b != null && (i.content.linkedItemId == null || target != null),
                    )
                }
                ItemKind.IMAGE -> i.content.assetId?.let { a -> assets[a] = s.assetFile(a) }
                ItemKind.LINK, ItemKind.VIDEO -> {
                    // Stored previews (offline, and after a .lienzo import): the card falls back to `imageURL`.
                    i.content.imageAssetId?.let { a -> assets[a] = s.assetFile(a) }
                    i.content.iconAssetId?.let { a -> assets[a] = s.assetFile(a) }
                }
                else -> Unit
            }
        }
        val marks = provenance.active(items).toMutableMap()
        // Agent writes made directly in this library (none on the phone today) also count, while recent.
        val now = System.currentTimeMillis() / 1000.0
        for (i in items) if (Actor.isAgent(i.updatedBy) && i.id !in marks && now - i.updatedAt < AGENT_RECENT_SECONDS) {
            marks[i.id] = AgentMark(i.updatedBy, i.version, "", i.updatedAt)
        }
        val parent = snap.board.parentId?.let { s.board(it) }
        BoardView(
            board = snap.board, path = snap.path, parentPath = parent?.let { s.path(it.id) },
            items = items, connections = snap.connections, titles = titles, boardCards = boardCards, refs = refs,
            assetFiles = assets, agentMarks = marks,
            pending = s.batches(status = BatchStatus.PENDING, boardId = boardId).map { it.id },
        )
    }

    private fun buildActivity(s: LienzoStore): List<ActivityEntry> = s.activity(limit = 60).map { a ->
        val agentCards = provenance.forBatch(a.batch.id)
        val active = if (agentCards.isEmpty()) 0 else provenance.active(agentCards.keys.mapNotNull { s.item(it) }).size
        ActivityEntry(
            activity = a,
            boardTitles = a.boardIds.mapNotNull { s.board(it, includeDeleted = true)?.title },
            agentActor = agentCards.values.firstOrNull()?.actor ?: a.batch.actor.takeIf { Actor.isAgent(it) },
            agentCards = agentCards.size,
            activeAgentCards = active,
        )
    }

    /** Card title with Spanish fallbacks (the core's are English). */
    private fun title(s: LienzoStore, i: Item): String = when (i.kind) {
        ItemKind.NOTE -> i.intrinsicTitle ?: if (i.look != null) typeName(i) else "Nota sin título"
        ItemKind.IMAGE -> i.content.title?.takeIf { it.isNotEmpty() } ?: i.content.assetId?.let { s.asset(it)?.originalName } ?: "Imagen"
        ItemKind.COLUMN -> i.intrinsicTitle ?: "Columna"
        ItemKind.LINK -> LinkDisplay.title(i.content, "Enlace")
        ItemKind.VIDEO -> LinkDisplay.title(i.content, "Video")
        ItemKind.BOARD, ItemKind.REF -> s.displayTitle(i)
    }

    fun messageShown() = _state.update { it.copy(message = null, messageUndoBatch = null) }

    private fun say(text: String, undoBatch: String? = null) = _state.update { it.copy(message = text, messageUndoBatch = undoBatch, messageId = it.messageId + 1) }

    /** "$prefix: <Spanish reason>" (never the core's English message). */
    private fun failure(prefix: String, e: Throwable) = say("$prefix: ${UserErrors.describe(e)}")

    // MARK: - Writes

    /**
     * Runs `body` in one user batch off the main thread, then refreshes. `then` runs on the main thread with the
     * result; failures become a snackbar ("$failure: …").
     */
    private fun <T> write(
        intent: String,
        failure: String = "No se pudo guardar",
        /** Whole snackbar text for some failures (null: "$failure: …"). */
        failureText: ((Throwable) -> String?)? = null,
        undoMessage: ((T) -> String?)? = null,
        /** Runs before the refresh, with the value and the batch (link previews start here, see [startLinkPreviews]). */
        written: ((T, String?) -> Unit)? = null,
        body: (Writer) -> T,
        then: (suspend (T) -> Unit)? = null,
    ): Job = viewModelScope.launch {
        val s = opened.await() ?: return@launch
        val result = withContext(writes) { runCatching { s.write(Actor.USER, intent, body) } }
        result.onSuccess { r ->
            r.batch?.let { b -> rememberUserBatch(b.id) }
            written?.invoke(r.value, r.batch?.id)
            refresh()
            undoMessage?.invoke(r.value)?.let { say(it, r.batch?.id) }
            then?.invoke(r.value)
        }.onFailure { e -> failureText?.invoke(e)?.let { say(it) } ?: failure(failure, e) }
    }

    private fun rememberUserBatch(id: String) {
        userBatches.addLast(id)
        while (userBatches.size > 50) userBatches.removeFirst()
    }

    /** Waits for every queued write (tests and the share flow). */
    suspend fun awaitIdle() {
        opened.await()
        withContext(writes) { }
        refresh()
    }

    // MARK: - Navigation

    fun openBoard(id: String, itemId: String? = null, push: Boolean = true) {
        viewModelScope.launch {
            val s = opened.await() ?: return@launch
            val exists = withContext(Dispatchers.IO) { s.board(id) != null }
            if (!exists) { say("El tablero ya no existe"); return@launch }
            val from = currentBoardId
            if (push && from != null && from != id) {
                history.addLast(from)
                while (history.size > 100) history.removeFirst()
            }
            currentBoardId = id
            LibraryConfig.setLastBoard(getApplication(), location, id)
            _state.update { it.copy(focus = FocusRequest(id, itemId, ++focusNonce)) }
            refresh()
        }
    }

    /** Back through the boards visited (false when there is nothing to go back to). */
    fun back(): Boolean {
        val prev = history.removeLastOrNull() ?: return false
        openBoard(prev, push = false)
        return true
    }

    fun openParent() {
        val parent = _state.value.board?.board?.parentId ?: return
        openBoard(parent)
    }

    fun focusHandled(nonce: Long) = _state.update { if (it.focus?.nonce == nonce) it.copy(focus = null) else it }

    /** `lienzo://b/<board>[#<item>]` from another app or a note. */
    fun openDeepLink(url: String) {
        val parsed = DeepLink.parse(url) ?: run { say("Enlace de Lienzo no válido"); return }
        viewModelScope.launch {
            val s = opened.await() ?: return@launch
            val board = withContext(Dispatchers.IO) { runCatching { s.resolveBoard(parsed.boardId) }.getOrNull() }
            if (board == null) { say("Ese tablero no está en este dispositivo"); return@launch }
            openBoard(board.id, parsed.itemId)
        }
    }

    /** Opens what a ref card points at (and flashes the target card). */
    fun followRef(item: Item) {
        val target = item.content.linkedBoardId ?: return
        openBoard(target, item.content.linkedItemId)
    }

    /** Resolves a `[[wiki link]]` tapped in a note. */
    suspend fun resolveWiki(target: String): WikiLinkResolution {
        val s = opened.await() ?: return WikiLinkResolution.Unresolved
        return withContext(Dispatchers.IO) { s.resolveWikiTarget(target, currentBoardId) }
    }

    suspend fun search(query: String): List<SearchHit> {
        val s = opened.await() ?: return emptyList()
        if (query.isBlank()) return emptyList()
        return withContext(Dispatchers.IO) { runCatching { s.search(query, limit = 60) }.getOrDefault(emptyList()) }
    }

    suspend fun boardInfo(boardId: String): BoardInfo? {
        val s = opened.await() ?: return null
        return withContext(Dispatchers.IO) { runCatching { s.boardInfo(boardId) }.getOrNull() }
    }

    /** Cards of a board (reference picker). */
    suspend fun cardsOf(boardId: String): List<Pair<Item, String>> {
        val s = opened.await() ?: return emptyList()
        return withContext(Dispatchers.IO) {
            runCatching { s.items(boardId).filter { it.kind != ItemKind.BOARD }.map { it to title(s, it) } }.getOrDefault(emptyList())
        }
    }

    // MARK: - Boards

    /**
     * New root board (or child of `parentId` with its card at auto placement, or a top-level board in `folderId`);
     * opens it when `open`.
     */
    fun createBoard(title: String, parentId: String? = null, placement: Placement = Placement.Auto, open: Boolean = true, folderId: String? = null) =
        write("nuevo tablero", "No se pudo crear el tablero", body = { it.createBoard(title.trim(), parentId, placement, folderId = folderId) }) { created ->
            if (open) openBoard(created.board.id)
        }

    /** «Mover a…» of a board: one undoable batch; a cycle is refused with its own sentence and changes nothing. */
    fun moveBoard(id: String, title: String, destination: BoardDestination) = write(
        "mover tablero", "No se pudo mover", failureText = { cycleText(it, title) },
        undoMessage = { _: Any -> "Tablero movido" },
        body = { it.moveBoard(id, destination) },
    )

    // MARK: - Folders

    fun createFolder(title: String, parentId: String? = null) =
        write("nueva carpeta", "No se pudo crear la carpeta", body = { it.createFolder(title.trim(), parentId) })

    fun renameFolder(id: String, title: String) = write("renombrar carpeta", "No se pudo renombrar", body = { it.renameFolder(id, title.trim()) })

    /** «Mover a…» of a folder (`parentId` null = the root). */
    fun moveFolder(id: String, title: String, parentId: String?) = write(
        "mover carpeta", "No se pudo mover", failureText = { cycleText(it, title) },
        undoMessage = { _: Any -> "Carpeta movida" },
        body = { it.moveFolder(id, parentId) },
    )

    /** Deletes a folder with the folders and boards inside it, in one batch («Deshacer» in the snackbar). */
    fun deleteFolder(id: String) = write(
        "eliminar carpeta", "No se pudo eliminar",
        undoMessage = { _: Any -> "Carpeta eliminada" },
        body = { it.deleteFolder(id) },
    )

    private fun cycleText(e: Throwable, title: String): String? =
        if ((e as? LienzoException)?.code == LienzoErrorCode.CYCLE) "No se puede mover «$title» dentro de sí mismo" else null

    fun renameBoard(id: String, title: String) = write("renombrar tablero", "No se pudo renombrar", body = { it.renameBoard(id, title.trim()) })

    fun deleteBoard(id: String) = write(
        "eliminar tablero", "No se pudo eliminar",
        undoMessage = { _: Any -> "Tablero eliminado" },
        body = { it.deleteBoard(id) },
    )

    fun setPermission(id: String, permission: BoardPermission) =
        write("permiso del tablero", body = { it.setPermission(id, permission) })

    // MARK: - Cards

    private fun board(): String? = currentBoardId

    fun addNote(text: String, placement: Placement, then: ((Item) -> Unit)? = null) {
        val b = board() ?: return
        write("nueva nota", body = { ContentImport.addNote(it, b, text, placement) }) { then?.invoke(it) }
    }

    /** Note centred at world point (`cx`, `cy`) without overlapping other cards. */
    fun addNoteNear(text: String, cx: Double, cy: Double, then: ((Item) -> Unit)? = null) {
        val b = board() ?: return
        write("nueva nota", body = { w ->
            ContentImport.addNote(w, b, text, ContentImport.freeSpot(w.store, b, cx, cy, ItemKind.NOTE.defaultWidth, 60.0))
        }) { then?.invoke(it) }
    }

    /** A sticky note, a shape or any other element centred at world point (`cx`, `cy`) without overlapping other cards. */
    fun addElementNear(preset: ElementPreset, cx: Double, cy: Double, then: ((Item) -> Unit)? = null) {
        val b = board() ?: return
        val spec = NewItem.element(preset, preset.initialText)
        val h = Item(boardId = b, kind = ItemKind.NOTE, w = preset.width, content = spec.content).estimatedHeight
        write("nuevo elemento", body = { w ->
            w.addItem(b, spec.copy(placement = ContentImport.freeSpot(w.store, b, cx, cy, preset.width, h)))
        }) { then?.invoke(it) }
    }

    /** Another sticky note below [item], in the same color and size. */
    fun addStickyBelow(item: Item, then: ((Item) -> Unit)? = null) {
        val b = board() ?: return
        val spec = NewItem.element(ElementPreset.required("sticky"), "", item.color, Placement.Near(item.id, PlacementDirection.BELOW))
        write("nuevo elemento", body = { it.addItem(b, spec.copy(w = item.w, h = item.h)) }) { then?.invoke(it) }
    }

    // MARK: - Templates

    private val _templateLanguage = MutableStateFlow(
        TemplateLanguage.from(LibraryConfig.templateLanguage(application)) ?: TemplateGallery.defaultLanguage(),
    )
    /** Language of the words of the templates (docs/SPEC.md «Templates»); the choice is remembered. */
    val templateLanguage: StateFlow<TemplateLanguage> = _templateLanguage.asStateFlow()

    fun setTemplateLanguage(language: TemplateLanguage) {
        _templateLanguage.value = language
        LibraryConfig.setTemplateLanguage(getApplication(), language.raw)
    }

    /**
     * Puts a template on the open board (below what it holds) or on a new top-level board, as one batch the snackbar
     * undoes. `then` gets what was written once the screen shows it.
     */
    fun useTemplate(preset: TemplatePreset, newBoard: Boolean, then: ((TemplateUse) -> Unit)? = null) {
        val language = _templateLanguage.value
        val title = preset.title[language]
        val target = if (newBoard) {
            TemplateTarget.NewBoard(TemplateGallery.uniqueTitle(title, _state.value.boards))
        } else {
            TemplateTarget.OnBoard(board() ?: return)
        }
        write(
            "plantilla «$title»", "No se pudo usar la plantilla", undoMessage = { _: TemplateUse -> "Plantilla «$title» añadida" },
            body = { it.useTemplate(preset.id, language, target) },
        ) { use ->
            if (use.createdBoard) openBoard(use.boardId)
            then?.invoke(use)
        }
    }

    fun convert(id: String, preset: ElementPreset) = write("convertir", body = { it.editItem(id, ItemPatch(element = preset)) })

    /**
     * Link or video card near (`cx`, `cy`), on the canvas at once as the core's placeholder (URL, site = host; YouTube
     * → video card). Its preview (title, image, site icon, PDF first page) is fetched next and written into the SAME
     * batch, so one undo removes card and preview ([startLinkPreviews]).
     */
    fun addLink(url: String, cx: Double, cy: Double, title: String? = null) {
        val b = board() ?: return
        write("nuevo enlace", "No se pudo añadir el enlace", written = { item: Item, batch -> startLinkPreviews(listOf(item.id), batch) }, body = { w ->
            val kind = if (dev.lienzo.core.YouTube.videoId(url) != null) ItemKind.VIDEO else ItemKind.LINK
            ContentImport.addLink(w, b, url, title, ContentImport.freeSpot(w.store, b, cx, cy, kind.defaultWidth, 140.0))
        })
    }

    // MARK: - Link previews

    private fun beginLoading(ids: List<String>) {
        for (id in ids) previewsLoading[id] = (previewsLoading[id] ?: 0) + 1
        _state.update { it.copy(loadingPreviews = previewsLoading.keys.toSet()) }
    }

    private fun endLoading(ids: List<String>) {
        for (id in ids) {
            val n = (previewsLoading[id] ?: 1) - 1
            if (n <= 0) previewsLoading.remove(id) else previewsLoading[id] = n
        }
        _state.update { it.copy(loadingPreviews = previewsLoading.keys.toSet()) }
    }

    /**
     * Fetches the previews of just-created (or re-pointed) link/video cards and writes them into `continuing`, the
     * batch that created them (one undo step; if that batch is undone meanwhile nothing is written). The cards show a
     * loading state until then. Recorded in [LinkPreviewQueue] while it runs, so a process killed meanwhile completes
     * them at the next start ([resumePendingLinkPreviews]). Nothing happens when previews are off.
     */
    private fun startLinkPreviews(ids: List<String>, continuing: String?) {
        val s = store ?: return
        if (ids.isEmpty() || !previewer.isEnabled) return
        beginLoading(ids)
        viewModelScope.launch {
            val result = try {
                Result.success(withContext(Dispatchers.IO) { LinkPreviewFill.fill(s, ids, continuing, previewer, previewQueue) })
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Result.failure(e)
            } finally {
                endLoading(ids)
            }
            result.onFailure { failure("No se pudo guardar la vista previa", it) }
            refresh()
        }
    }

    /**
     * "Actualizar vista previa" (card menu): fetches the card's preview again and replaces it (fields the page no
     * longer has are cleared) as ONE new batch, undoable. A page that cannot be read changes nothing (the core only
     * fills empty fields then), and the user is told; so is an image the page still declares but that could not be
     * downloaded (the core keeps the stored one): [LinkPreviewFill.refreshMessage].
     */
    fun refreshLinkPreview(id: String) {
        val s = store ?: return
        if (id in previewsLoading) return
        if (!previewer.isEnabled) {
            say("Sin conexión: no se puede actualizar la vista previa")
            return
        }
        beginLoading(listOf(id))
        viewModelScope.launch {
            val result: Result<List<LinkPreviewOutcome>> = try {
                Result.success(withContext(Dispatchers.IO) { LinkPreviewFill.fill(s, listOf(id), null, previewer, null, LinkPreviewMode.REFRESH) })
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Result.failure(e)
            } finally {
                endLoading(listOf(id))
            }
            result.onSuccess { outcomes ->
                val written = outcomes.firstOrNull { it.changed }
                written?.batch?.id?.let(::rememberUserBatch)
                refresh()
                // The undo button stays whenever something was written, even when the image could not be downloaded.
                say(LinkPreviewFill.refreshMessage(outcomes.map(LinkPreviewFill.RefreshResult::of)), written?.batch?.id)
            }.onFailure { failure("No se pudo actualizar la vista previa", it) }
        }
    }

    /**
     * Completes the previews [LinkPreviewQueue] still holds for this library (the process died while they loaded, or
     * the share sheet's process did), each in the batch that created its card. Cards that are gone or already have a
     * preview are dropped from the queue.
     */
    private suspend fun resumePendingLinkPreviews(s: LienzoStore) {
        if (!previewer.isEnabled) return
        val library = location.path
        val groups = withContext(Dispatchers.IO) {
            val done = ArrayList<String>()
            val byBatch = LinkedHashMap<String?, MutableList<String>>()
            for (e in previewQueue.resumable(library)) {
                if (e.itemId in previewsLoading) continue
                val item = runCatching { s.item(e.itemId) }.getOrNull()
                if (item == null || (item.kind != ItemKind.LINK && item.kind != ItemKind.VIDEO) || LinkDisplay.hasPreview(item)) {
                    done += e.itemId
                } else {
                    byBatch.getOrPut(e.batchId) { ArrayList() } += e.itemId
                }
            }
            previewQueue.remove(done, library)
            byBatch
        }
        for ((batch, ids) in groups) startLinkPreviews(ids, batch)
    }

    fun addImages(uris: List<Uri>, cx: Double, cy: Double) {
        val b = board() ?: return
        if (uris.isEmpty()) return
        val resolver = getApplication<Application>().contentResolver
        write("añadir imágenes", "No se pudo añadir la imagen", body = { w ->
            var x = cx
            // One photo at a time: each is copied to the staging area (never held in memory) and moved into the store.
            uris.map { uri ->
                ContentImport.stage(resolver, uri, location).use { file ->
                    val placement = ContentImport.freeSpot(w.store, b, x, cy, ItemKind.IMAGE.defaultWidth, 180.0)
                    ContentImport.addImage(w, b, file, placement).also { x = it.x + it.w + 40 + it.w / 2 }
                }
            }
        })
    }

    fun addColumn(title: String, cx: Double, cy: Double) {
        val b = board() ?: return
        write("nueva columna", "No se pudo crear la columna", body = { w ->
            w.addColumn(b, title.trim(), placement = ContentImport.freeSpot(w.store, b, cx, cy, ItemKind.COLUMN.defaultWidth, 120.0))
        })
    }

    fun addChildBoard(title: String, cx: Double, cy: Double) {
        val b = board() ?: return
        write("nuevo sub-tablero", "No se pudo crear el tablero", body = { w ->
            w.createBoard(title.trim(), b, ContentImport.freeSpot(w.store, b, cx, cy, ItemKind.BOARD.defaultWidth, 140.0))
        })
    }

    fun addRef(targetBoardId: String, targetItemId: String?, cx: Double, cy: Double) {
        val b = board() ?: return
        write("nueva referencia", "No se pudo crear la referencia", body = { w ->
            w.addRef(b, targetBoardId, targetItemId, placement = ContentImport.freeSpot(w.store, b, cx, cy, ItemKind.REF.defaultWidth, 90.0))
        })
    }

    /**
     * Clipboard text near (`cx`, `cy`), with the Mac/iPad paste rules ([PasteContent.classify]): one link, video or
     * reference card per line when every line is a URL or a `lienzo://` deep link, otherwise one note with the
     * whole text.
     */
    fun paste(text: String, cx: Double, cy: Double) {
        val entries = PasteContent.classify(text)
        when (val single = entries.singleOrNull()) {
            null -> if (entries.isEmpty()) say("El portapapeles está vacío") else pasteCards(entries, cx, cy)
            is PasteEntry.Note -> addNoteNear(single.text, cx, cy)
            is PasteEntry.Link -> addLink(single.url, cx, cy)
            is PasteEntry.Ref -> addRef(single.boardId, single.itemId, cx, cy)
        }
    }

    /**
     * Several pasted cards in ONE batch: the first near (`cx`, `cy`), the others in rows of
     * [PasteContent.ROW_LENGTH], never overlapping (as on the Mac). The link previews follow in the same batch.
     */
    private fun pasteCards(entries: List<PasteEntry>, cx: Double, cy: Double) {
        val b = board() ?: return
        write(PasteContent.intent(entries), "No se pudo pegar", written = { created: List<Item>, batch ->
            startLinkPreviews(LinkPreviewFill.linkIds(created), batch)
        }, body = { w ->
            val created = ArrayList<Item>()
            var rowStart: Item? = null
            entries.forEachIndexed { index, entry ->
                val placement = when {
                    index == 0 -> ContentImport.freeSpot(w.store, b, cx, cy, entry.kind.defaultWidth, 140.0)
                    index % PasteContent.ROW_LENGTH == 0 -> Placement.Near(rowStart!!.id, PlacementDirection.BELOW)
                    else -> Placement.Near(created.last().id, PlacementDirection.RIGHT)
                }
                val item = when (entry) {
                    is PasteEntry.Link -> ContentImport.addLink(w, b, entry.url, null, placement)
                    is PasteEntry.Ref -> w.addRef(b, entry.boardId, entry.itemId, placement = placement)
                    is PasteEntry.Note -> ContentImport.addNote(w, b, entry.text, placement)
                }
                if (index % PasteContent.ROW_LENGTH == 0) rowStart = item
                created += item
            }
            created
        })
    }

    fun editNote(id: String, text: String) = write("editar nota", body = { it.editItem(id, ItemPatch(text = text)) })

    /** Commits an inline edit: an empty new note is removed instead of kept blank, unless [keepsEmpty] (sticky notes and shapes). */
    fun finishNoteEdit(id: String, original: String, text: String, keepsEmpty: Boolean = false) {
        if (keepsEmpty) {
            if (text != original) editNote(id, text)
            return
        }
        if (text == original) {
            if (text.isBlank()) write("eliminar nota vacía", body = { it.delete(listOf(id)) })
            return
        }
        if (text.isBlank()) write("eliminar nota vacía", body = { it.delete(listOf(id)) }) else editNote(id, text)
    }

    /**
     * Saves the text of a note still being edited (the app went to the background: it may be killed there). The
     * editor stays open; blank drafts are not saved (finishing the edit decides whether the note goes away).
     */
    fun saveNoteDraft(id: String, saved: String, text: String) {
        if (text != saved && text.isNotBlank()) editNote(id, text)
    }

    fun toggleTask(item: Item, line: Int) {
        val text = item.content.text ?: return
        val updated = MarkdownBlocks.toggleTask(text, line)
        if (updated != text) editNote(item.id, updated)
    }

    fun editTitle(id: String, title: String) = write("editar título", body = { it.editItem(id, ItemPatch(title = title.trim())) })

    /**
     * Points a link/video card at another URL: the core clears what described the old page, and the new preview is
     * fetched and written into the same batch (one undo step).
     */
    fun editUrl(id: String, url: String) {
        val trimmed = url.trim()
        write("editar enlace", "No se pudo cambiar el enlace", written = { item: Item, batch -> startLinkPreviews(listOf(item.id), batch) }, body = { w ->
            w.editItem(id, ItemPatch(url = trimmed))
        })
    }

    fun setColor(ids: List<String>, color: ItemColor?) =
        write("color", body = { w -> ids.map { w.editItem(it, ItemPatch(color = Some(color))) } })

    fun moveTo(id: String, x: Double, y: Double) = write("mover", body = { it.moveItems(listOf(id), MoveTarget.To(x, y)) })

    fun resize(id: String, w: Double, h: Double?) =
        write("cambiar tamaño", body = { it.editItem(id, ItemPatch(w = w, h = if (h != null) Some(h) else null)) })

    /** Corner of free text: its letters and width together; a stored height grows with them. */
    fun resizeText(id: String, w: Double, fontSize: Double?, h: Double?) =
        write("cambiar tamaño del texto", body = { it.editItem(id, ItemPatch(w = w, h = if (h != null) Some(h) else null, fontSize = Some(fontSize))) })

    /** Left edge of free text: only the width it wraps at; the right edge stays. */
    fun rewrapText(id: String, x: Double, w: Double) =
        write("cambiar ancho del texto", body = { it.editItem(id, ItemPatch(x = x, w = w)) })

    fun moveIntoColumn(id: String, columnId: String, index: Int?) =
        write("mover a la columna", body = { it.moveItems(listOf(id), MoveTarget.IntoColumn(columnId, index)) })

    /**
     * Takes a card out of its column: dropped at (`x`, `y`) after a drag, else (menu) placed by the core next to
     * the column on free space.
     */
    fun moveOutOfColumn(id: String, x: Double? = null, y: Double? = null) = write("sacar de la columna", body = { w ->
        w.moveItems(listOf(id), MoveTarget.OutOfColumn)
        if (x != null && y != null) w.moveItems(listOf(id), MoveTarget.To(x, y))
    })

    fun duplicate(ids: List<String>) = write("duplicar", body = { it.duplicateItems(ids) })

    fun delete(ids: List<String>) = write(
        "eliminar", "No se pudo eliminar",
        undoMessage = { r: dev.lienzo.core.DeleteResult ->
            val n = r.items.size
            if (n == 1) "Tarjeta eliminada" else if (n > 1) "$n tarjetas eliminadas" else if (r.connections.isNotEmpty()) "Conexión eliminada" else null
        },
        body = { it.delete(ids) },
    )

    fun connect(from: String, to: String, label: String? = null) =
        write("conectar", "No se pudo conectar", body = { it.connect(from, to, label?.trim()?.ifEmpty { null }) })

    fun setConnectionLabel(id: String, label: String) =
        write("etiqueta de conexión", body = { it.updateConnection(id, ConnectionPatch(label = Some(label.trim().ifEmpty { null }))) })

    /** Shape and bend points of an arrow (dragged by hand, or one of the ready-made forms). */
    fun bendConnection(id: String, shape: ConnectionShape, points: List<ConnectionPoint>?) =
        write("forma de la flecha", body = { it.updateConnection(id, ConnectionPatch(shape = Some(shape), points = Some(points))) })

    fun disconnect(id: String) = write("eliminar conexión", undoMessage = { _: Any -> "Conexión eliminada" }, body = { it.disconnect(id) })

    // MARK: - Batches

    fun undoBatch(batchId: String) = write("deshacer lote", "No se pudo deshacer", body = { ContentImport.undo(it, batchId) }) { report ->
        say(undoText("Lote deshecho", report))
    }

    /** Undoes the user's last batch of this session (skipping batches already undone, e.g. from Activity). */
    fun undoLast() {
        if (userBatches.isEmpty()) { say("Nada que deshacer"); return }
        viewModelScope.launch {
            val s = opened.await() ?: return@launch
            // `userBatches` is only touched on the main thread; the statuses are read off it.
            var id: String? = null
            while (id == null) {
                val next = userBatches.removeLastOrNull() ?: break
                val status = withContext(Dispatchers.IO) { runCatching { s.batch(next)?.status }.getOrNull() }
                if (status == BatchStatus.APPLIED || status == BatchStatus.PENDING) id = next
            }
            if (id == null) {
                refresh()
                say("Nada que deshacer")
                return@launch
            }
            val result = withContext(writes) { runCatching { s.write(Actor.USER, "deshacer") { ContentImport.undo(it, id) }.value } }
            result.onSuccess { report ->
                refresh()
                say(undoText("Deshecho", report))
            }.onFailure { failure("No se pudo deshacer", it) }
        }
    }

    /** "Deshecho" / "Lote deshecho", plus the changes skipped because they were edited after the batch. */
    private fun undoText(done: String, report: UndoReport): String =
        if (report.conflicts.isEmpty()) done
        else "$done · ${Formatting.plural(report.conflicts.size, "cambio omitido", "cambios omitidos")} (editados después)"

    fun acceptBatch(batchId: String) = write("aceptar lote", body = { it.acceptBatch(batchId) }) { say("Cambios aceptados") }

    fun discardBatch(batchId: String) = write("descartar lote", body = { it.discardBatch(batchId) }) { say("Cambios descartados") }

    /** Deletes the still-untouched agent cards an import brought (one batch, undoable). */
    fun removeAgentCards(importBatchId: String) {
        viewModelScope.launch {
            val s = opened.await() ?: return@launch
            val ids = withContext(Dispatchers.IO) {
                val marks = provenance.forBatch(importBatchId)
                provenance.active(marks.keys.mapNotNull { s.item(it) }).keys.toList()
            }
            if (ids.isEmpty()) { say("No quedan tarjetas de Claude sin editar"); return@launch }
            write("quitar tarjetas del agente", undoMessage = { r: dev.lienzo.core.DeleteResult ->
                Formatting.plural(r.items.size, "tarjeta de Claude quitada", "tarjetas de Claude quitadas")
            }, body = { it.delete(ids) })
        }
    }

    // MARK: - .lienzo

    /**
     * Imports a `.lienzo` file (file picker, "Abrir con", "Compartir", Quick Share) as a new root board tree and
     * opens it. The file is streamed ([readArchive]): only its metadata is held in memory, each image goes
     * straight from the file into the asset store, so archives with many photos import on a phone's heap.
     */
    fun importArchive(uri: Uri) {
        val app = getApplication<Application>()
        viewModelScope.launch {
            val s = opened.await() ?: return@launch
            val outcome = withContext(writes) {
                try {
                    val input = app.contentResolver.openInputStream(uri) ?: throw UserFacingException("no se puede leer el archivo")
                    val staged = input.use { s.readArchive(it) }
                    staged.use {
                        val archive = it.archive
                        val rootTitle = archive.boards.firstOrNull { b -> b.id == archive.root }?.title ?: "tablero"
                        // Agent authorship is recorded inside the import's transaction, before it commits: whoever
                        // sees the imported rows (an export, the refresh after the commit) also sees who wrote them,
                        // and a process killed right after the commit cannot lose them.
                        var recorded: String? = null
                        val r = try {
                            s.write(Actor.USER, "importar «$rootTitle» (.lienzo)") { w ->
                                val imported = w.importArchive(archive, null, null)
                                recorded = w.batchId
                                provenance.recordImport(
                                    archive, imported.idMap, w.batchId, LienzoClock.now(),
                                    version = { entity, id -> Provenance.liveVersion(w.store, entity, id) },
                                    uncommitted = true,
                                )
                                imported
                            }
                        } catch (e: Throwable) {
                            recorded?.let(provenance::importFailed)
                            throw e
                        }
                        recorded?.let(provenance::importCommitted)
                        val result = r.value
                        val batchId = r.batch?.id
                        Result.success(Triple(result.rootBoardId, app.getString(R.string.imported, s.requireBoard(result.rootBoardId).title), batchId))
                    }
                } catch (e: OutOfMemoryError) {
                    // Never take the app down for a file from elsewhere (the import itself streams; this is a last resort).
                    Result.failure(UserFacingException("no hay memoria suficiente para este archivo"))
                } catch (e: Exception) {
                    // LienzoException (not a .lienzo, invalid content), IOException, SecurityException (revoked grant)…
                    Result.failure(e)
                }
            }
            outcome.onSuccess { (root, text, batchId) ->
                batchId?.let { userBatches.addLast(it) }
                refresh()
                say(text)
                openBoard(root)
            }.onFailure { e -> say(app.getString(R.string.import_failed, UserErrors.describe(e))) }
        }
    }

    /**
     * Archive of a board and its sub-boards, with agent authorship restored for untouched imported cards. With
     * `includeAssetData` false the assets carry no bytes: [writeArchive] streams them from the store.
     *
     * Runs on the writes dispatcher, after every write queued before it (an import still running, an edit), so
     * the export holds what the user did before asking for it.
     */
    suspend fun exportArchive(boardId: String, withChildren: Boolean = true, includeAssetData: Boolean = true): LienzoArchive {
        val s = opened.await() ?: throw UserFacingException("la biblioteca no está abierta")
        return withContext(writes) { provenance.restoreAuthorship(s.exportArchive(boardId, withChildren, includeAssetData)) }
    }

    /** Streams `archive` (without asset data) to `out`: images are copied from the asset store as base64, never all in memory. */
    private suspend fun writeExport(archive: LienzoArchive, out: OutputStream) {
        val s = opened.await() ?: throw UserFacingException("la biblioteca no está abierta")
        withContext(Dispatchers.IO) { s.writeArchive(archive, out) }
    }

    /** Writes the board's `.lienzo` into the cache (`exports/`) for the share sheet. */
    suspend fun exportToCache(boardId: String, withChildren: Boolean = true): File {
        val archive = exportArchive(boardId, withChildren, includeAssetData = false)
        val title = archive.boards.firstOrNull { it.id == archive.root }?.title ?: "Lienzo"
        val dir = File(getApplication<Application>().cacheDir, "exports")
        val file = withContext(Dispatchers.IO) {
            dir.deleteRecursively()
            dir.mkdirs()
            File(dir, Formatting.exportFileName(title))
        }
        try {
            withContext(Dispatchers.IO) { file.outputStream().use { writeExport(archive, it) } }
        } catch (e: Throwable) {
            withContext(NonCancellable + Dispatchers.IO) { file.delete() }
            throw e
        }
        return file
    }

    /**
     * Writes the board's `.lienzo` to a document the user picked ("Guardar en Archivos"). The picker has already
     * created the document: if the export fails (the board was deleted meanwhile, the disk is full…) it is deleted,
     * so no empty or truncated `.lienzo` is left looking like a saved board.
     */
    fun exportToUri(boardId: String, uri: Uri) {
        val app = getApplication<Application>()
        viewModelScope.launch {
            val r = runCatching {
                val archive = exportArchive(boardId, includeAssetData = false)
                withContext(Dispatchers.IO) {
                    val out = app.contentResolver.openOutputStream(uri, "wt") ?: throw IOException("cannot write $uri")
                    out.use { writeExport(archive, it) }
                }
            }
            r.onSuccess { say("Exportado") }.onFailure { e ->
                withContext(NonCancellable + Dispatchers.IO) { discardDocument(uri) }
                failure("No se pudo exportar", e)
            }
        }
    }

    /**
     * The picker created a document for an export this process no longer knows about (the activity that asked
     * for it is gone and its state with it): the empty document is deleted and the user told to save again.
     */
    fun exportLost(uri: Uri) {
        viewModelScope.launch {
            withContext(NonCancellable + Dispatchers.IO) { discardDocument(uri) }
            say("No se pudo exportar: no se sabe qué tablero guardar. Vuelve a intentarlo")
        }
    }

    /** Deletes a document the system picker created (best effort: some providers cannot delete). */
    private fun discardDocument(uri: Uri) {
        val resolver = getApplication<Application>().contentResolver
        runCatching {
            if (uri.scheme == ContentResolver.SCHEME_FILE) {
                uri.path?.let { File(it).delete() }
            } else if (!DocumentsContract.deleteDocument(resolver, uri)) {
                // Not deletable: at least leave it empty rather than half written.
                resolver.openOutputStream(uri, "wt")?.close()
            }
        }
    }

    fun exportFailed(e: Throwable) = failure("No se pudo exportar", e)

    fun notify(text: String) = say(text)

    override fun onCleared() {
        store = null
        // Cancelling does not stop a read or write already running on an IO thread: it finishes on the open store,
        // then the store closes. Closing it under them failed with "connection is closed" and crashed the process.
        CoroutineScope(Dispatchers.IO + NonCancellable).launch {
            work.join()
            withContext(writes) { openStore.getAndSet(null)?.close() }
        }
    }

    companion object {
        /** How long a card written by an agent in this library keeps its purple highlight (as on the Mac). */
        const val AGENT_RECENT_SECONDS = 10.0

        /** Change-log poll while visible, behind the in-process notifications (the Mac app's fallback timer is 2 s too). */
        const val FALLBACK_POLL_MS = 2_000L
    }
}
