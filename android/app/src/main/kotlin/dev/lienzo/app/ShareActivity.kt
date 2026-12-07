package dev.lienzo.app

import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import dev.lienzo.core.Actor
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.DeepLink
import dev.lienzo.core.Item
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.LinkPreview
import dev.lienzo.core.LinkPreviewer
import dev.lienzo.core.writeLinkPreview
import dev.lienzo.core.Placement
import dev.lienzo.core.PlacementDirection
import dev.lienzo.core.createBoard
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Share target "Guardar en Lienzo" (mockup: bottom sheet with a board picker). Text becomes a note, a URL a
 * link card (YouTube → video card), images image cards, in the chosen board. A link is saved at once and its
 * preview (image, title, site icon) joins the same batch when it arrives, also after the sheet has closed.
 */
class ShareActivity : ComponentActivity() {
    val share: ShareViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val payload = payloadOf(intent)
        if (payload == null) {
            Toast.makeText(this, "Nada que guardar en Lienzo", Toast.LENGTH_SHORT).show()
            finish()
            return
        }
        // Not only on a fresh start: after process death Android restores this activity (savedInstanceState set)
        // with a new, empty view model, and the intent still carries what was shared.
        if (share.state.value.payload == null) share.start(payload)
        setContent {
            LienzoTheme {
                val state by share.state.collectAsStateWithLifecycle()
                ShareSheet(
                    state = state, onSelect = share::select, onNewBoardTitle = share::setNewBoardTitle,
                    onSave = { open -> share.save { saved -> done(saved, open) } },
                    onDismiss = { finish() },
                )
            }
        }
    }

    private fun done(saved: ShareViewModel.Saved, open: Boolean) {
        Toast.makeText(this, "Guardado en «${saved.boardTitle}»", Toast.LENGTH_SHORT).show()
        if (open) {
            val link = saved.itemIds.firstOrNull()?.let { DeepLink.item(saved.boardId, it) } ?: DeepLink.board(saved.boardId)
            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link), this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        finish()
    }

    companion object {
        /** Reads an `ACTION_SEND` / `ACTION_SEND_MULTIPLE` intent into a [SharePayload]. */
        fun payloadOf(intent: Intent?): SharePayload? {
            if (intent == null) return null
            val streams = ArrayList<Uri>()
            when (intent.action) {
                Intent.ACTION_SEND -> intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)?.let(streams::add)
                Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)?.let(streams::addAll)
                else -> return null
            }
            if (streams.isEmpty() && intent.type?.startsWith("image/") == true) {
                val clip = intent.clipData
                if (clip != null) for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(streams::add)
            }
            return SharePayload.from(
                text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(),
                subject = intent.getStringExtra(Intent.EXTRA_SUBJECT) ?: intent.getStringExtra(Intent.EXTRA_TITLE),
                streams = streams.map { it.toString() },
                mimeType = intent.type,
            )
        }
    }
}

/** State and saving of the share sheet; it opens its own connection to the library (WAL allows both). */
class ShareViewModel @JvmOverloads constructor(
    application: Application,
    private val location: LibraryLocation = LibraryConfig.location(application),
    private val previewer: LinkPreviewer = LibraryConfig.previewer(),
) : AndroidViewModel(application) {
    data class State(
        val loading: Boolean = true,
        val payload: SharePayload? = null,
        val boards: List<BoardListEntry> = emptyList(),
        val selected: String? = null,
        /** Title of the board created when the library is empty. */
        val newBoardTitle: String = DEFAULT_BOARD,
        /** Title of the shared page, once its preview is known (shown in the sheet). */
        val previewTitle: String? = null,
        val saving: Boolean = false,
        val error: String? = null,
    )

    data class Saved(
        val boardId: String,
        val boardTitle: String,
        val itemIds: List<String>,
        /** Batch of the save (the previews join it). */
        val batchId: String? = null,
        /** The link and video cards saved (their previews follow). */
        val linkIds: List<String> = emptyList(),
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private var store: LienzoStore? = null

    /** The shared link's preview, resolved while the user picks a board (it outlives the sheet: see [fillLater]). */
    private var prefetch: Deferred<LinkPreview?>? = null
    private var saved = false

    fun start(payload: SharePayload) {
        _state.update { it.copy(payload = payload) }
        viewModelScope.launch {
            val app = getApplication<Application>()
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val s = LienzoStore(location)
                    store = s
                    val boards = s.boardList()
                    val last = LibraryConfig.lastBoard(app, location)?.takeIf { id -> boards.any { it.board.id == id } }
                    boards to (last ?: boards.firstOrNull()?.board?.id)
                }
            }
            result.onSuccess { (boards, selected) -> _state.update { it.copy(loading = false, boards = boards, selected = selected) } }
                .onFailure { e -> _state.update { it.copy(loading = false, error = "No se pudo abrir la biblioteca: ${UserErrors.describe(e)}") } }
        }
        val url = when (payload) {
            is SharePayload.Link -> payload.url
            is SharePayload.Video -> payload.url
            else -> null
        }
        // Resolve the preview while the user picks a board. Saving never waits for it: the card is saved as the
        // core's placeholder and the preview joins its batch when it arrives.
        if (url != null && previewer.isEnabled) {
            val job = background.async { runCatching { previewer.preview(url) }.getOrNull() }
            prefetch = job
            viewModelScope.launch {
                job.await()?.title?.let { t -> _state.update { it.copy(previewTitle = t) } }
            }
        }
    }

    fun select(boardId: String) = _state.update { it.copy(selected = boardId) }

    fun setNewBoardTitle(title: String) = _state.update { it.copy(newBoardTitle = title) }

    fun save(onSaved: (Saved) -> Unit) {
        val st = _state.value
        val payload = st.payload ?: return
        if (st.saving) return
        _state.update { it.copy(saving = true, error = null) }
        val resolver = getApplication<Application>().contentResolver
        viewModelScope.launch {
            val result = withContext(Dispatchers.IO) {
                // Shared images are copied before the write (the URI grant belongs to this activity), one at a time
                // into the library's staging area: however many photos are shared, at most one buffer is in memory.
                val files = ArrayList<StagedFile>()
                try {
                    val s = store ?: LienzoStore(location).also { store = it }
                    (payload as? SharePayload.Images)?.uris?.forEach { files += ContentImport.stage(resolver, Uri.parse(it), location) }
                    val r = s.write(Actor.USER, "guardar en Lienzo (compartido)") { w ->
                        val boardId = st.selected?.takeIf { s.board(it) != null }
                            ?: w.createBoard(st.newBoardTitle.trim().ifEmpty { DEFAULT_BOARD }).board.id
                        val items: List<Item> = when (payload) {
                            is SharePayload.Link -> {
                                val link = ContentImport.addLink(w, boardId, payload.url, payload.title, Placement.Auto)
                                listOf(link) + listOfNotNull(payload.note?.let { ContentImport.addNote(w, boardId, it, Placement.Near(link.id, PlacementDirection.BELOW)) })
                            }
                            is SharePayload.Video -> {
                                val video = ContentImport.addLink(w, boardId, payload.url, payload.title, Placement.Auto)
                                listOf(video) + listOfNotNull(payload.note?.let { ContentImport.addNote(w, boardId, it, Placement.Near(video.id, PlacementDirection.BELOW)) })
                            }
                            is SharePayload.Text -> listOf(ContentImport.addNote(w, boardId, payload.text, Placement.Auto))
                            is SharePayload.Images -> {
                                var previous: Item? = null
                                val images = files.map { f ->
                                    val placement = previous?.let { Placement.Near(it.id, PlacementDirection.RIGHT) } ?: Placement.Auto
                                    ContentImport.addImage(w, boardId, f, placement).also { previous = it }
                                }
                                images + listOfNotNull(payload.caption?.takeIf { images.isNotEmpty() }?.let {
                                    ContentImport.addNote(w, boardId, it, Placement.Near(images.first().id, PlacementDirection.BELOW))
                                })
                            }
                        }
                        boardId to items
                    }
                    val (boardId, items) = r.value
                    LibraryConfig.setLastBoard(getApplication(), location, boardId)
                    Result.success(Saved(boardId, s.requireBoard(boardId).title, items.map { it.id }, r.batch?.id, LinkPreviewFill.linkIds(items)))
                } catch (e: Throwable) {
                    // Including OutOfMemoryError: the sheet reports it instead of crashing.
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    Result.failure(e)
                } finally {
                    files.forEach { it.close() }
                }
            }
            result.onSuccess { done ->
                saved = true
                if (done.linkIds.isNotEmpty() && previewer.isEnabled) {
                    fillLater(location, previewer, LinkPreviewQueue.shared(getApplication()), done, prefetch)
                }
                onSaved(done)
            }.onFailure { e -> _state.update { it.copy(saving = false, error = "No se pudo guardar: ${UserErrors.describe(e)}") } }
        }
    }

    override fun onCleared() {
        // Shared, then dismissed without saving: the page is not needed any more.
        if (!saved) prefetch?.cancel()
        store?.close()
        store = null
    }

    companion object {
        const val DEFAULT_BOARD = "Guardados"

        /** Work that outlives the share sheet: the previews of what it saved. */
        private val background = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        /**
         * Writes the previews of the link/video cards the sheet saved into the share's batch (one undo step with the
         * cards), on its own connection, after the sheet has closed. The prefetched preview is used when it is the
         * card's; the cards are recorded in [LinkPreviewQueue] meanwhile, so if the process dies first the app
         * completes them the next time it is in front.
         */
        private fun fillLater(location: LibraryLocation, previewer: LinkPreviewer, queue: LinkPreviewQueue, saved: Saved, prefetch: Deferred<LinkPreview?>?) {
            background.launch {
                runCatching {
                    queue.tracking(location.path, saved.linkIds, saved.batchId) {
                        LienzoStore(location).use { s ->
                            val ready = prefetch?.await()
                            for (id in saved.linkIds) {
                                val url = s.item(id)?.content?.url ?: continue
                                if (ready != null && ready.url == dev.lienzo.core.URLTools.normalize(url)) {
                                    s.writeLinkPreview(id, ready, Actor.USER, saved.batchId, LinkPreviewFill.INTENT)
                                } else {
                                    LinkPreviewFill.fill(s, listOf(id), saved.batchId, previewer, null)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ShareSheet(
    state: ShareViewModel.State,
    onSelect: (String) -> Unit,
    onNewBoardTitle: (String) -> Unit,
    onSave: (open: Boolean) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = LocalLienzoColors.current
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        modifier = Modifier.testTag("share.sheet"),
    ) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).navigationBarsPadding().padding(bottom = 18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Guardar en Lienzo", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            Text(
                describe(state.payload, state.previewTitle), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.testTag("share.summary"),
            )
            if (state.boards.isEmpty() && !state.loading) {
                val problem = UserErrors.boardTitleProblem(state.newBoardTitle)
                OutlinedTextField(
                    value = state.newBoardTitle, onValueChange = onNewBoardTitle, singleLine = true, label = { Text("Nuevo tablero") },
                    isError = problem != null, supportingText = problem?.let { { Text(it) } },
                    modifier = Modifier.fillMaxWidth().testTag("share.newBoard"),
                )
            } else {
                Text("Tablero", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                BoardPicker(state.boards, state.selected, onSelect)
            }
            state.error?.let { Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.testTag("share.error")) }
            val canSave = !state.loading && !state.saving && state.payload != null &&
                (state.boards.isNotEmpty() || UserErrors.boardTitleProblem(state.newBoardTitle) == null)
            Button(
                onClick = { onSave(false) }, enabled = canSave,
                colors = ButtonDefaults.buttonColors(containerColor = colors.selection),
                shape = RoundedCornerShape(22.dp),
                modifier = Modifier.fillMaxWidth().height(48.dp).testTag("share.save"),
            ) { Text(if (state.saving) "Guardando…" else "Guardar") }
            TextButton(
                onClick = { onSave(true) }, enabled = canSave,
                modifier = Modifier.fillMaxWidth().testTag("share.saveOpen"),
            ) { Text("Guardar y abrir el tablero") }
        }
    }
}

@Composable
private fun BoardPicker(boards: List<BoardListEntry>, selected: String?, onSelect: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val current = boards.firstOrNull { it.board.id == selected }
    androidx.compose.foundation.layout.Box {
        OutlinedTextField(
            value = current?.path ?: "", onValueChange = {}, readOnly = true, singleLine = true,
            trailingIcon = { Icon(Icons.Filled.ArrowDropDown, null) },
            modifier = Modifier.fillMaxWidth().testTag("share.board"),
        )
        // Transparent layer over the field: the whole field opens the list.
        androidx.compose.foundation.layout.Box(
            Modifier.matchParentSize().padding(top = 8.dp)
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { open = true }
                .testTag("share.board.open"),
        )
        DropdownMenu(expanded = open, onDismissRequest = { open = false }, modifier = Modifier.testTag("share.board.menu")) {
            for (e in boards) {
                DropdownMenuItem(
                    text = { Text(e.path, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    onClick = { open = false; onSelect(e.board.id) },
                    modifier = Modifier.testTag("share.board.${e.board.id}"),
                )
            }
        }
    }
}

/** "youtube.com/watch?v=… → tarjeta de video" (as in the mockup). */
private fun describe(payload: SharePayload?, previewTitle: String?): String = when (payload) {
    null -> ""
    is SharePayload.Video -> shortUrl(payload.url) + " → tarjeta de video" + ((payload.title ?: previewTitle)?.let { "\n«$it»" } ?: "")
    is SharePayload.Link -> shortUrl(payload.url) + " → tarjeta de enlace" + ((payload.title ?: previewTitle)?.let { "\n«$it»" } ?: "")
    is SharePayload.Text -> "Texto → nota\n" + payload.text.take(160)
    is SharePayload.Images -> Formatting.plural(payload.uris.size, "imagen", "imágenes") + " → " + if (payload.uris.size == 1) "tarjeta de imagen" else "tarjetas de imagen"
}

private fun shortUrl(url: String): String {
    val noScheme = url.substringAfter("://").removePrefix("www.")
    return if (noScheme.length > 48) noScheme.take(46) + "…" else noScheme
}
