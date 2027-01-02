package dev.lienzo.app

import androidx.compose.material.icons.outlined.Devices
import dev.lienzo.app.sync.QrScanner
import dev.lienzo.app.sync.SyncContent
import dev.lienzo.app.sync.SyncRoute
import dev.lienzo.app.sync.SyncServices
import dev.lienzo.app.sync.SyncText
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.outlined.AccountTree
import androidx.compose.material.icons.outlined.AutoAwesomeMosaic
import androidx.compose.material.icons.outlined.Category
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.DriveFileRenameOutline
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.FileOpen
import androidx.compose.material.icons.outlined.FitScreen
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.LibraryAdd
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.NorthEast
import androidx.compose.material.icons.outlined.Polyline
import androidx.compose.material.icons.outlined.SmartDisplay
import androidx.compose.material.icons.automirrored.outlined.StickyNote2
import androidx.compose.material.icons.outlined.ViewColumn
import androidx.compose.material.icons.automirrored.outlined.ViewQuilt
import androidx.compose.material3.Button
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberDrawerState
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.lienzo.core.BoardDestination
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.FolderListEntry
import dev.lienzo.core.Connection
import dev.lienzo.core.ConnectionRoute
import dev.lienzo.core.Item
import dev.lienzo.core.ItemKind
import dev.lienzo.core.TemplateLanguage
import dev.lienzo.core.TemplatePreset
import dev.lienzo.core.URLTools
import dev.lienzo.core.WikiLinkResolution
import kotlinx.coroutines.launch

/**
 * Bottom navigation / rail destinations (mockup: Lienzo · Tableros · Actividad), plus «Dispositivos»: sync between the
 * user's own devices (package `sync`, docs/2026/12-15-sincronizacion-local).
 */
enum class Tab { CANVAS, BOARDS, ACTIVITY, DEVICES }

/** What the screen needs from the activity (pickers, intents, clipboard). */
class AppHost(
    val importArchive: () -> Unit,
    val pickImages: (cx: Double, cy: Double) -> Unit,
    val shareExport: (boardId: String) -> Unit,
    val saveExport: (boardId: String, title: String) -> Unit,
    val openUrl: (String) -> Unit,
    val openYouTube: (Item) -> Unit,
    val copy: (label: String, text: String) -> Unit,
    /** Text or copied images on the clipboard (null when empty). */
    val clipboard: () -> ClipboardContent?,
)

/** Dialogs and sheets of the main screen (one at a time). */
private sealed class Overlay {
    object NewCard : Overlay()

    /** «Elementos»: a new one, or the look of `convert`. */
    data class Elements(val convert: Item? = null) : Overlay()
    /** «Plantillas»: the template bank. */
    object Templates : Overlay()
    object NewRootBoard : Overlay()
    data class NewChildBoard(val parentId: String, val onCanvas: Boolean) : Overlay()
    data class RenameBoard(val entry: BoardListEntry) : Overlay()
    data class DeleteBoard(val boardId: String, val title: String) : Overlay()

    /** «Nueva carpeta» at the root (`parent` null) or inside a folder. */
    data class NewFolder(val parent: FolderListEntry?) : Overlay()
    data class NewBoardInFolder(val folder: FolderListEntry) : Overlay()
    data class RenameFolder(val folder: FolderListEntry) : Overlay()
    data class DeleteFolder(val folder: FolderListEntry, val contents: FolderContents, val synced: Boolean) : Overlay()

    /** «Mover a…» of a board or a folder. */
    data class MoveTo(val subject: MoveSubject) : Overlay()
    object NewLink : Overlay()
    object NewColumn : Overlay()
    object NewRef : Overlay()
    data class EditTitle(val item: Item) : Overlay()
    data class EditConnection(val connection: Connection) : Overlay()
    data class PlayVideo(val item: Item) : Overlay()
    data class ViewImage(val item: Item) : Overlay()
    object BoardInfo : Overlay()
    data class CreateWikiBoard(val title: String) : Overlay()
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LienzoApp(state: LibraryState, vm: LibraryViewModel, host: AppHost) {
    var tab by rememberSaveable { mutableStateOf(Tab.CANVAS) }
    var overlay by remember { mutableStateOf<Overlay?>(null) }
    var searching by rememberSaveable { mutableStateOf(false) }
    val controllers = remember { HashMap<String, CanvasController>() }
    val view = state.board
    val controller = view?.let { v -> controllers.getOrPut(v.board.id) { CanvasController(v.board.id) } }
    // Sync defers applying a received board while one of its cards is being edited here.
    DisposableEffect(controllers) {
        val probe = { boardId: String -> controllers[boardId]?.editingId != null }
        SyncServices.editingProbe = probe
        onDispose { if (SyncServices.editingProbe === probe) SyncServices.editingProbe = null }
    }
    val snackbar = remember { SnackbarHostState() }
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()

    // Keyed on the message id (not the text): consuming the message must not cancel the snackbar on screen.
    LaunchedEffect(state.messageId) {
        val m = state.message ?: return@LaunchedEffect
        val undo = state.messageUndoBatch
        vm.messageShown()
        val result = snackbar.showSnackbar(m, actionLabel = if (undo != null) "Deshacer" else null, withDismissAction = undo == null, duration = SnackbarDuration.Short)
        if (result == SnackbarResult.ActionPerformed && undo != null) vm.undoBatch(undo)
    }
    // A board opened from search, a ref, a deep link or an import is shown on the canvas.
    LaunchedEffect(state.focus?.nonce) { if (state.focus != null) tab = Tab.CANVAS }

    BackHandler(enabled = drawer.isOpen) { scope.launch { drawer.close() } }
    BackHandler(enabled = controller?.connecting == true) { controller?.cancelConnect() }
    BackHandler(enabled = tab != Tab.CANVAS) { tab = Tab.CANVAS }
    BackHandler(enabled = tab == Tab.CANVAS && state.canGoBack && controller?.connecting != true && controller?.bendingId == null) { vm.back() }
    BackHandler(enabled = tab == Tab.CANVAS && controller?.bendingId != null) { controller?.bendingId = null }

    fun openBoard(id: String, itemId: String? = null) {
        vm.openBoard(id, itemId)
        tab = Tab.CANVAS
        scope.launch { drawer.close() }
    }

    val treeActions = BoardTreeActions(
        onOpen = { openBoard(it) },
        onNewChild = { overlay = Overlay.NewChildBoard(it.board.id, onCanvas = false) },
        onRename = { overlay = Overlay.RenameBoard(it) },
        onExport = { host.shareExport(it.board.id) },
        onDelete = { overlay = Overlay.DeleteBoard(it.board.id, it.board.title) },
        onMoveBoard = { overlay = Overlay.MoveTo(MoveSubject.Board(it.board.id, it.board.title)) },
        onNewFolder = { overlay = Overlay.NewFolder(it) },
        onNewBoardInFolder = { overlay = Overlay.NewBoardInFolder(it) },
        onRenameFolder = { overlay = Overlay.RenameFolder(it) },
        onMoveFolder = { overlay = Overlay.MoveTo(MoveSubject.Folder(it.folder.id, it.folder.title)) },
        onDeleteFolder = { f ->
            val rows = LibraryTree.rows(state.boards, state.folders)
            val synced = LibraryTree.boardIds(rows, f.folder.id).any { dev.lienzo.app.sync.SyncServices.isSynced(it) }
            overlay = Overlay.DeleteFolder(f, LibraryTree.contents(rows, f.folder.id), synced)
        },
    )

    // Canvas callbacks open this screen's dialogs.
    val canvasUi = remember(vm, host) {
        CanvasUi(
            onOpenUrl = host.openUrl,
            onPlayVideo = { overlay = Overlay.PlayVideo(it) },
            onOpenExternal = host.openYouTube,
            onViewImage = { overlay = Overlay.ViewImage(it) },
            onEditTitle = { overlay = Overlay.EditTitle(it) },
            onConvert = { overlay = Overlay.Elements(it) },
            onConnectionTap = { overlay = Overlay.EditConnection(it) },
            onWikiLink = { target ->
                scope.launch {
                    when (val r = vm.resolveWiki(target)) {
                        is WikiLinkResolution.Resolved -> openBoard(r.boardId, r.itemId)
                        is WikiLinkResolution.Ambiguous -> vm.notify("«$target» es ambiguo: escribe la ruta del tablero (/Padre/Hijo)")
                        WikiLinkResolution.Unresolved ->
                            if (!target.contains('#')) overlay = Overlay.CreateWikiBoard(target.trim()) else vm.notify("No se encontró «$target»")
                    }
                }
            },
            onCopy = host.copy,
        )
    }

    val templateLanguage by vm.templateLanguage.collectAsStateWithLifecycle()
    // A template on this board: show what it added. On a new board the view model opens it (and the canvas fits it).
    val useTemplate = { preset: TemplatePreset, newBoard: Boolean ->
        vm.useTemplate(preset, newBoard) { use ->
            tab = Tab.CANVAS
            if (!use.createdBoard) vm.state.value.board?.let { v -> controller?.fit(v.items, use.result.idMap.values.toSet()) }
        }
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val expanded = maxWidth >= 840.dp
        val medium = maxWidth >= 600.dp
        val content: @Composable () -> Unit = {
            MainScaffold(
                state = state, vm = vm, host = host, tab = tab, controller = controller, snackbar = snackbar,
                showMenuButton = !expanded, showBottomBar = !medium, extendedFab = medium,
                onTab = { tab = it }, onMenu = { scope.launch { drawer.open() } }, onSearch = { searching = true },
                onOverlay = { overlay = it }, onOpenBoard = ::openBoard, treeActions = treeActions, canvasUi = canvasUi,
                templateLanguage = templateLanguage, onUseTemplate = useTemplate,
            )
        }
        if (expanded) {
            Row(Modifier.fillMaxSize()) {
                Rail(tab) { tab = it }
                if (tab == Tab.CANVAS) {
                    Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, modifier = Modifier.width(300.dp).fillMaxHeight()) {
                        TreePanel(state, treeActions, host, onNewRoot = { overlay = Overlay.NewRootBoard }, onNewFolder = { overlay = Overlay.NewFolder(null) })
                    }
                }
                Box(Modifier.weight(1f)) { content() }
            }
        } else {
            ModalNavigationDrawer(
                drawerState = drawer,
                gesturesEnabled = drawer.isOpen,
                drawerContent = {
                    ModalDrawerSheet(modifier = Modifier.width(320.dp).testTag("drawer")) {
                        TreePanel(
                            state, treeActions, host, onNewRoot = { overlay = Overlay.NewRootBoard; scope.launch { drawer.close() } },
                            onNewFolder = { overlay = Overlay.NewFolder(null) },
                        )
                    }
                },
            ) {
                Row(Modifier.fillMaxSize()) {
                    if (medium) Rail(tab) { tab = it }
                    Box(Modifier.weight(1f)) { content() }
                }
            }
        }
    }

    if (searching) {
        SearchScreen(vm, onOpen = { b, i -> searching = false; openBoard(b, i) }, onClose = { searching = false })
        BackHandler { searching = false }
    }

    val center = { controller?.visibleCenter() ?: (0.0 to 0.0) }
    when (val o = overlay) {
        null -> Unit
        Overlay.NewCard -> NewCardSheet(
            onDismiss = { overlay = null },
            onPick = { kind ->
                overlay = null
                val (cx, cy) = center()
                when (kind) {
                    NewCardKind.NOTE -> vm.addNoteNear("", cx, cy) { item -> controller?.selectedId = item.id; controller?.editingId = item.id }
                    NewCardKind.ELEMENT -> overlay = Overlay.Elements()
                    NewCardKind.TEMPLATE -> overlay = Overlay.Templates
                    NewCardKind.LINK -> overlay = Overlay.NewLink
                    NewCardKind.IMAGE -> host.pickImages(cx, cy)
                    NewCardKind.COLUMN -> overlay = Overlay.NewColumn
                    NewCardKind.BOARD -> view?.let { overlay = Overlay.NewChildBoard(it.board.id, onCanvas = true) }
                    NewCardKind.REF -> overlay = Overlay.NewRef
                    NewCardKind.PASTE -> when (val clip = host.clipboard()) {
                        is ClipboardContent.Text -> vm.paste(clip.text, cx, cy)
                        is ClipboardContent.Images -> vm.addImages(clip.uris.map(Uri::parse), cx, cy)
                        null -> vm.notify("El portapapeles está vacío")
                    }
                    NewCardKind.CONNECT -> controller?.startConnect()
                }
            },
        )
        is Overlay.Elements -> ElementSheet(if (o.convert == null) "Elementos" else "Convertir en", onDismiss = { overlay = null }) { preset ->
            overlay = null
            val (cx, cy) = center()
            if (o.convert != null) vm.convert(o.convert.id, preset)
            else vm.addElementNear(preset, cx, cy) { item -> controller?.selectedId = item.id; controller?.editingId = item.id }
        }
        Overlay.Templates -> TemplateSheet(
            language = templateLanguage, canUseHere = view != null && tab == Tab.CANVAS, onLanguage = vm::setTemplateLanguage,
            onDismiss = { overlay = null },
        ) { preset, newBoard ->
            overlay = null
            useTemplate(preset, newBoard)
        }
        Overlay.NewRootBoard -> TextPromptDialog("Nuevo tablero", "Título", confirm = "Crear", validate = UserErrors::isValidBoardTitle,
            problem = UserErrors::boardTitleProblem, onDismiss = { overlay = null }) {
            overlay = null
            vm.createBoard(it)
            tab = Tab.CANVAS
        }
        is Overlay.NewChildBoard -> TextPromptDialog("Nuevo sub-tablero", "Título", confirm = "Crear", validate = UserErrors::isValidBoardTitle,
            problem = UserErrors::boardTitleProblem, onDismiss = { overlay = null }) {
            overlay = null
            if (o.onCanvas) {
                val (cx, cy) = center()
                vm.addChildBoard(it, cx, cy)
            } else {
                vm.createBoard(it, o.parentId, open = false)
            }
        }
        is Overlay.RenameBoard -> TextPromptDialog("Renombrar tablero", "Título", initial = o.entry.board.title, confirm = "Guardar", validate = UserErrors::isValidBoardTitle,
            problem = UserErrors::boardTitleProblem, onDismiss = { overlay = null }) {
            overlay = null
            vm.renameBoard(o.entry.board.id, it)
        }
        is Overlay.DeleteBoard -> ConfirmDialog(
            "¿Eliminar «${o.title}»?",
            "Se eliminan el tablero, sus tarjetas y sus sub-tableros. Puedes deshacerlo desde Actividad." +
                if (dev.lienzo.app.sync.SyncServices.isSynced(o.boardId)) "\n\n" + dev.lienzo.app.sync.SyncStateText.subtreeSyncNote() else "",
            "Eliminar",
            onDismiss = { overlay = null },
        ) {
            overlay = null
            vm.deleteBoard(o.boardId)
        }
        is Overlay.NewFolder -> TextPromptDialog(
            if (o.parent == null) "Nueva carpeta" else "Nueva carpeta en «${o.parent.folder.title}»", "Título", confirm = "Crear",
            validate = UserErrors::isValidBoardTitle, problem = UserErrors::boardTitleProblem, onDismiss = { overlay = null },
        ) {
            overlay = null
            vm.createFolder(it, o.parent?.folder?.id)
        }
        is Overlay.NewBoardInFolder -> TextPromptDialog(
            "Nuevo tablero en «${o.folder.folder.title}»", "Título", confirm = "Crear",
            validate = UserErrors::isValidBoardTitle, problem = UserErrors::boardTitleProblem, onDismiss = { overlay = null },
        ) {
            overlay = null
            vm.createBoard(it, folderId = o.folder.folder.id, open = false)
        }
        is Overlay.RenameFolder -> TextPromptDialog(
            "Renombrar carpeta", "Título", initial = o.folder.folder.title, confirm = "Guardar",
            validate = UserErrors::isValidBoardTitle, problem = UserErrors::boardTitleProblem, onDismiss = { overlay = null },
        ) {
            overlay = null
            vm.renameFolder(o.folder.folder.id, it)
        }
        is Overlay.DeleteFolder -> ConfirmDialog(
            "¿Eliminar la carpeta «${o.folder.folder.title}»?",
            Formatting.folderDeletion(o.contents) + ". Puedes deshacerlo desde Actividad." +
                if (o.synced) "\n\n" + dev.lienzo.app.sync.SyncStateText.subtreeSyncNote() else "",
            "Eliminar",
            onDismiss = { overlay = null },
        ) {
            overlay = null
            vm.deleteFolder(o.folder.folder.id)
        }
        is Overlay.MoveTo -> {
            val destinations = remember(state.boards, state.folders, o.subject) {
                LibraryTree.destinations(LibraryTree.rows(state.boards, state.folders), o.subject)
            }
            MoveToDialog(o.subject, destinations, onDismiss = { overlay = null }) { d ->
                overlay = null
                when (val subject = o.subject) {
                    is MoveSubject.Board -> vm.moveBoard(
                        subject.id, subject.title,
                        when (d.kind) {
                            MoveDestination.Kind.ROOT -> BoardDestination.Root
                            MoveDestination.Kind.FOLDER -> BoardDestination.InFolder(d.id!!)
                            MoveDestination.Kind.BOARD -> BoardDestination.InBoard(d.id!!)
                        },
                    )
                    is MoveSubject.Folder -> vm.moveFolder(subject.id, subject.title, d.id.takeIf { d.kind == MoveDestination.Kind.FOLDER })
                }
            }
        }
        Overlay.NewLink -> TextPromptDialog(
            "Nuevo enlace", "URL (un enlace de YouTube crea un video)", confirm = "Añadir", keyboardType = KeyboardType.Uri,
            validate = { URLTools.normalize(it.trim()) != null }, onDismiss = { overlay = null },
        ) {
            overlay = null
            val (cx, cy) = center()
            vm.addLink(it.trim(), cx, cy)
        }
        Overlay.NewColumn -> TextPromptDialog("Nueva columna", "Título", confirm = "Crear", onDismiss = { overlay = null }) {
            overlay = null
            val (cx, cy) = center()
            vm.addColumn(it, cx, cy)
        }
        Overlay.NewRef -> RefPickerDialog(state.boards, view?.board?.id, loadCards = { vm.cardsOf(it) }, onDismiss = { overlay = null }) { b, i ->
            overlay = null
            val (cx, cy) = center()
            vm.addRef(b, i, cx, cy)
        }
        is Overlay.EditTitle -> if (o.item.kind == ItemKind.LINK) {
            EditLinkDialog(o.item, onDismiss = { overlay = null }) { title, url ->
                overlay = null
                if (title != (o.item.content.title ?: "")) vm.editTitle(o.item.id, title)
                if (url.trim() != o.item.content.url) vm.editUrl(o.item.id, url)
            }
        } else {
            TextPromptDialog(
                "Editar título", "Título", initial = o.item.content.title ?: "", confirm = "Guardar",
                validate = { o.item.kind != ItemKind.COLUMN || it.isNotBlank() }, onDismiss = { overlay = null },
            ) {
                overlay = null
                vm.editTitle(o.item.id, it)
            }
        }
        is Overlay.EditConnection -> ConnectionDialog(
            o.connection,
            fromTitle = view?.titles?.get(o.connection.fromId) ?: "", toTitle = view?.titles?.get(o.connection.toId) ?: "",
            onDismiss = { overlay = null },
            onSave = { overlay = null; if (it != (o.connection.label ?: "")) vm.setConnectionLabel(o.connection.id, it) },
            onDelete = { overlay = null; vm.disconnect(o.connection.id) },
            onForm = { preset, label ->
                overlay = null
                if (label != (o.connection.label ?: "")) vm.setConnectionLabel(o.connection.id, label)
                val from = controller?.frameOf?.invoke(o.connection.fromId)
                val to = controller?.frameOf?.invoke(o.connection.toId)
                if (from != null && to != null) vm.bendConnection(o.connection.id, preset.shape, ConnectionRoute.presetPoints(preset, from, to))
                controller?.bendingId = o.connection.id
            },
            onBend = { label ->
                overlay = null
                if (label != (o.connection.label ?: "")) vm.setConnectionLabel(o.connection.id, label)
                controller?.bendingId = o.connection.id
            },
        )
        is Overlay.PlayVideo -> VideoPlayerDialog(o.item, onOpenExternal = { overlay = null; host.openYouTube(o.item) }, onDismiss = { overlay = null })
        is Overlay.ViewImage -> ImageViewerDialog(o.item.content.assetId?.let { view?.assetFiles?.get(it) }, o.item.content.title) { overlay = null }
        Overlay.BoardInfo -> view?.let { v ->
            BoardInfoSheet(
                v.board.id, vm, refreshKey = state.boards, onOpen = { b, i -> overlay = null; openBoard(b, i) },
                onCopy = host.copy, onDismiss = { overlay = null },
            )
        }
        is Overlay.CreateWikiBoard -> ConfirmDialog(
            "«${o.title}» no existe", "¿Crear un sub-tablero «${o.title}» en este tablero?", "Crear", destructive = false,
            onDismiss = { overlay = null },
        ) {
            overlay = null
            view?.let { vm.createBoard(o.title, it.board.id, open = true) }
        }
    }

}

@Composable
private fun Rail(tab: Tab, onTab: (Tab) -> Unit) {
    NavigationRail(modifier = Modifier.testTag("rail")) {
        Spacer(Modifier.height(12.dp))
        for (t in Tab.entries) {
            NavigationRailItem(
                selected = tab == t, onClick = { onTab(t) },
                icon = { Icon(t.icon, null) }, label = { Text(t.label) },
                modifier = Modifier.testTag("nav.${t.tag}"),
            )
        }
    }
}

private val Tab.label get() = when (this) { Tab.CANVAS -> "Lienzo"; Tab.BOARDS -> "Tableros"; Tab.ACTIVITY -> "Actividad"; Tab.DEVICES -> "Dispositivos" }
private val Tab.tag get() = when (this) { Tab.CANVAS -> "canvas"; Tab.BOARDS -> "boards"; Tab.ACTIVITY -> "activity"; Tab.DEVICES -> "devices" }
private val Tab.icon: ImageVector get() = when (this) { Tab.CANVAS -> Icons.AutoMirrored.Outlined.ViewQuilt; Tab.BOARDS -> Icons.Outlined.AccountTree; Tab.ACTIVITY -> Icons.Outlined.History; Tab.DEVICES -> Icons.Outlined.Devices }

@Composable
private fun TreePanel(state: LibraryState, actions: BoardTreeActions, host: AppHost, onNewRoot: () -> Unit, onNewFolder: () -> Unit) {
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 8.dp, top = 20.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Tableros", style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            IconButton(onClick = host.importArchive, modifier = Modifier.testTag("tree.import")) { Icon(Icons.Outlined.FileOpen, "Importar .lienzo") }
            IconButton(onClick = onNewFolder, modifier = Modifier.testTag("tree.newFolder")) { Icon(Icons.Outlined.CreateNewFolder, "Nueva carpeta") }
            IconButton(onClick = onNewRoot, modifier = Modifier.testTag("tree.newBoard")) { Icon(Icons.Outlined.LibraryAdd, "Nuevo tablero") }
        }
        BoardTree(state.boards, state.folders, state.board?.board?.id, actions, Modifier.weight(1f))
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MainScaffold(
    state: LibraryState,
    vm: LibraryViewModel,
    host: AppHost,
    tab: Tab,
    controller: CanvasController?,
    snackbar: SnackbarHostState,
    showMenuButton: Boolean,
    showBottomBar: Boolean,
    extendedFab: Boolean,
    onTab: (Tab) -> Unit,
    onMenu: () -> Unit,
    onSearch: () -> Unit,
    onOverlay: (Overlay) -> Unit,
    onOpenBoard: (String, String?) -> Unit,
    templateLanguage: TemplateLanguage,
    onUseTemplate: (TemplatePreset, Boolean) -> Unit,
    treeActions: BoardTreeActions,
    canvasUi: CanvasUi,
) {
    val view = state.board
    var boardFilter by rememberSaveable { mutableStateOf("") }
    var syncRoute by remember { mutableStateOf<SyncRoute>(SyncRoute.Devices) }
    BackHandler(enabled = tab == Tab.DEVICES && syncRoute != SyncRoute.Devices) { syncRoute = SyncRoute.Devices }
    val syncScope = rememberCoroutineScope()
    Scaffold(
        topBar = {
            TopAppBar(
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surface),
                navigationIcon = {
                    if (tab == Tab.CANVAS && showMenuButton) {
                        IconButton(onClick = onMenu, modifier = Modifier.testTag("topbar.menu")) { Icon(Icons.Filled.Menu, "Menú de tableros") }
                    } else if (tab == Tab.CANVAS && state.canGoBack) {
                        IconButton(onClick = { vm.back() }, modifier = Modifier.testTag("topbar.back")) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Atrás") }
                    }
                },
                title = {
                    when (tab) {
                        Tab.CANVAS -> if (view != null) {
                            Column(Modifier.semantics(mergeDescendants = true) {}.testTag("topbar.title")) {
                                Text(view.board.title, fontSize = 20.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                val parent = view.parentPath?.trim('/')?.replace("/", " / ")
                                Text(
                                    (parent?.let { "$it · " } ?: "") + Formatting.plural(view.items.size, "tarjeta", "tarjetas"),
                                    fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.then(if (view.board.parentId != null) Modifier.clickable { vm.openParent() } else Modifier).testTag("topbar.subtitle"),
                                )
                            }
                        } else Text("Lienzo")
                        Tab.BOARDS -> Text("Tableros")
                        Tab.ACTIVITY -> Text("Actividad")
                        Tab.DEVICES -> Text(SyncText.TITLE)
                    }
                },
                actions = {
                    IconButton(onClick = onSearch, modifier = Modifier.testTag("topbar.search")) { Icon(Icons.Filled.Search, "Buscar") }
                    when (tab) {
                        Tab.CANVAS -> if (view != null && controller != null) OverflowMenu(state, vm, host, controller, onOverlay)
                        Tab.BOARDS -> {
                            IconButton(onClick = { onOverlay(Overlay.NewFolder(null)) }, modifier = Modifier.testTag("boards.newFolder")) {
                                Icon(Icons.Outlined.CreateNewFolder, "Nueva carpeta")
                            }
                            IconButton(onClick = { onOverlay(Overlay.NewRootBoard) }, modifier = Modifier.testTag("boards.newBoard")) {
                                Icon(Icons.Outlined.LibraryAdd, "Nuevo tablero")
                            }
                        }
                        Tab.ACTIVITY, Tab.DEVICES -> Unit
                    }
                },
            )
        },
        bottomBar = {
            if (showBottomBar) {
                NavigationBar(modifier = Modifier.testTag("bottomNav")) {
                    for (t in Tab.entries) {
                        NavigationBarItem(
                            selected = tab == t, onClick = { onTab(t) }, icon = { Icon(t.icon, null) }, label = { Text(t.label) },
                            modifier = Modifier.testTag("nav.${t.tag}"),
                        )
                    }
                }
            }
        },
        floatingActionButton = {
            if (tab == Tab.CANVAS && view != null && controller != null && controller.editingId == null && !controller.connecting) {
                if (extendedFab) {
                    ExtendedFloatingActionButton(
                        onClick = { onOverlay(Overlay.NewCard) }, icon = { Icon(Icons.Filled.Add, null) }, text = { Text("Nueva tarjeta") },
                        modifier = Modifier.testTag("fab.newCard"),
                    )
                } else {
                    FloatingActionButton(onClick = { onOverlay(Overlay.NewCard) }, modifier = Modifier.testTag("fab.newCard")) {
                        Icon(Icons.Filled.Add, "Nueva tarjeta")
                    }
                }
            }
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        // consumeWindowInsets: the Scaffold padding already covers the bottom bar / navigation bar, so the canvas'
        // imePadding() must only add the part of the keyboard that rises above it (otherwise the gap is counted twice).
        Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)) {
            when {
                state.loading -> Unit
                tab == Tab.DEVICES -> SyncContent(
                    SyncServices.service(), syncRoute, { syncRoute = it },
                    scanner = { onText, onCancel -> QrScanner(onText, onCancel) }, decodeQr = SyncServices::decodeQr,
                )
                // A library with folders but no board still shows its tree in «Tableros».
                state.boards.isEmpty() && tab != Tab.ACTIVITY && (tab != Tab.BOARDS || state.folders.isEmpty()) -> EmptyLibrary(onNewBoard = { onOverlay(Overlay.NewRootBoard) }, onImport = host.importArchive)
                tab == Tab.CANVAS && view != null && controller != null -> {
                    BoardCanvas(
                        view = view, controller = controller, boards = state.boards, vm = vm, focus = state.focus,
                        ui = canvasUi, modifier = Modifier.fillMaxSize().imePadding(), loadingPreviews = state.loadingPreviews,
                        // «Ampliar selección» (Apple AppModel.extendSelection): «Dispositivos» on that pair, its selection
                        // open as a draft. Approval by both devices still applies.
                        onExtendSelection = { peer ->
                            syncRoute = SyncRoute.Device(peer)
                            onTab(Tab.DEVICES)
                            syncScope.launch { SyncServices.service().perform(dev.mochila.sync.SyncServiceAction.EditSelection(peer)) }
                        },
                    )
                    if (view.items.isEmpty() && controller.editingId == null && !controller.connecting) {
                        EmptyBoardTemplates(
                            templateLanguage, onUse = { onUseTemplate(it, false) }, onAll = { onOverlay(Overlay.Templates) },
                            modifier = Modifier.align(Alignment.Center),
                        )
                    }
                    // Banners sit at the bottom (the FAB hides while connecting) so they never cover the cards to tap.
                    Column(
                        Modifier.align(Alignment.BottomCenter).padding(bottom = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        if (controller.connecting) ConnectBanner(controller)
                        if (view.pending.isNotEmpty()) PendingBanner(view.pending.first(), vm)
                    }
                }
                tab == Tab.BOARDS -> Column(Modifier.fillMaxSize()) {
                    OutlinedTextField(
                        value = boardFilter, onValueChange = { boardFilter = it }, singleLine = true, placeholder = { Text("Filtrar tableros") },
                        leadingIcon = { Icon(Icons.Filled.Search, null) }, shape = RoundedCornerShape(28.dp),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).testTag("boards.filter"),
                    )
                    BoardTree(state.boards, state.folders, view?.board?.id, treeActions, Modifier.weight(1f), filter = boardFilter, contentPadding = PaddingValues(bottom = 24.dp))
                }
                tab == Tab.ACTIVITY -> ActivityScreen(state.activity, view?.board?.id, vm, onOpenChange = onOpenBoard)
            }
        }
    }
}

@Composable
private fun ConnectBanner(controller: CanvasController) {
    Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.inverseSurface, shadowElevation = 4.dp, modifier = Modifier.testTag("connectBanner")) {
        Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (controller.connectSource == null) "Toca la tarjeta de origen" else "Ahora toca la tarjeta destino",
                color = MaterialTheme.colorScheme.inverseOnSurface, style = MaterialTheme.typography.bodyMedium,
            )
            TextButton(onClick = { controller.cancelConnect() }, modifier = Modifier.testTag("connectBanner.cancel")) {
                Text("Cancelar", color = MaterialTheme.colorScheme.inversePrimary)
            }
        }
    }
}

@Composable
private fun PendingBanner(batchId: String, vm: LibraryViewModel) {
    val colors = LocalLienzoColors.current
    Surface(shape = RoundedCornerShape(20.dp), color = colors.agent, shadowElevation = 4.dp, modifier = Modifier.testTag("pendingBanner")) {
        Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Claude propone cambios", color = androidx.compose.ui.graphics.Color.White, style = MaterialTheme.typography.bodyMedium)
            TextButton(onClick = { vm.acceptBatch(batchId) }) { Text("Aceptar", color = androidx.compose.ui.graphics.Color.White) }
            TextButton(onClick = { vm.discardBatch(batchId) }) { Text("Descartar", color = androidx.compose.ui.graphics.Color.White) }
        }
    }
}

@Composable
private fun EmptyLibrary(onNewBoard: () -> Unit, onImport: () -> Unit) {
    Column(
        Modifier.fillMaxSize().padding(32.dp).testTag("empty"),
        verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(Icons.Outlined.Dashboard, null, modifier = Modifier.size(56.dp), tint = LocalLienzoColors.current.selection)
        Spacer(Modifier.height(16.dp))
        Text("Tu lienzo está vacío", style = MaterialTheme.typography.titleLarge)
        Spacer(Modifier.height(8.dp))
        Text(
            "Crea un tablero, o importa un .lienzo exportado desde Lienzo en tu Mac o iPad.",
            textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(24.dp))
        Button(onClick = onNewBoard, modifier = Modifier.testTag("empty.newBoard")) { Text("Crear tablero") }
        Spacer(Modifier.height(8.dp))
        OutlinedButton(onClick = onImport, modifier = Modifier.testTag("import")) { Text("Importar .lienzo") }
    }
}

@Composable
private fun OverflowMenu(state: LibraryState, vm: LibraryViewModel, host: AppHost, controller: CanvasController, onOverlay: (Overlay) -> Unit) {
    val view = state.board ?: return
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }, modifier = Modifier.testTag("topbar.more")) { Icon(Icons.Filled.MoreVert, "Más opciones") }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            MenuEntry("Este tablero", Icons.Outlined.Info, "more.info") { open = false; onOverlay(Overlay.BoardInfo) }
            MenuEntry("Conectar tarjetas", Icons.Outlined.Polyline, "more.connect") { open = false; controller.startConnect() }
            MenuEntry("Ajustar a la pantalla", Icons.Outlined.FitScreen, "more.fit") { open = false; controller.fit(view.items) }
            if (state.canUndo) MenuEntry("Deshacer", Icons.AutoMirrored.Filled.Undo, "more.undo") { open = false; vm.undoLast() }
            HorizontalDivider()
            MenuEntry("Nuevo sub-tablero", Icons.Outlined.LibraryAdd, "more.newChild") { open = false; onOverlay(Overlay.NewChildBoard(view.board.id, onCanvas = true)) }
            MenuEntry("Renombrar tablero", Icons.Outlined.DriveFileRenameOutline, "more.rename") {
                open = false
                state.boards.firstOrNull { it.board.id == view.board.id }?.let { onOverlay(Overlay.RenameBoard(it)) }
            }
            HorizontalDivider()
            MenuEntry("Compartir .lienzo", Icons.Outlined.IosShare, "more.share") { open = false; host.shareExport(view.board.id) }
            MenuEntry("Guardar .lienzo en Archivos", Icons.Outlined.FileDownload, "more.save") { open = false; host.saveExport(view.board.id, view.board.title) }
            MenuEntry("Importar .lienzo", Icons.Outlined.FileOpen, "more.import") { open = false; host.importArchive() }
            HorizontalDivider()
            MenuEntry("Eliminar tablero", Icons.Outlined.Delete, "more.delete", destructive = true) {
                open = false
                onOverlay(Overlay.DeleteBoard(view.board.id, view.board.title))
            }
        }
    }
}

@Composable
private fun MenuEntry(text: String, icon: ImageVector, tag: String, destructive: Boolean = false, onClick: () -> Unit) {
    val color = if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
    DropdownMenuItem(
        text = { Text(text, color = color) }, leadingIcon = { Icon(icon, null, tint = color) },
        onClick = onClick, modifier = Modifier.testTag(tag),
    )
}

/** Kinds offered by "Nueva tarjeta". */
enum class NewCardKind(val label: String, val icon: ImageVector, val tag: String) {
    NOTE("Nota", Icons.AutoMirrored.Outlined.StickyNote2, "note"),
    ELEMENT("Elementos", Icons.Outlined.Category, "elements"),
    TEMPLATE("Plantillas", Icons.Outlined.AutoAwesomeMosaic, "templates"),
    LINK("Enlace o video", Icons.Outlined.Link, "link"),
    IMAGE("Imagen", Icons.Outlined.Image, "image"),
    COLUMN("Columna", Icons.Outlined.ViewColumn, "column"),
    BOARD("Tablero", Icons.Outlined.Dashboard, "board"),
    REF("Referencia", Icons.Outlined.NorthEast, "ref"),
    PASTE("Pegar", Icons.Outlined.ContentPaste, "paste"),
    CONNECT("Conectar", Icons.Outlined.Polyline, "connect"),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NewCardSheet(onDismiss: () -> Unit, onPick: (NewCardKind) -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), modifier = Modifier.testTag("newCard")) {
        Text("Nueva tarjeta", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(horizontal = 24.dp))
        LazyVerticalGrid(
            columns = GridCells.Adaptive(88.dp),
            contentPadding = PaddingValues(16.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            items(NewCardKind.entries) { k ->
                Column(
                    Modifier.padding(4.dp).clickable { onPick(k) }.padding(vertical = 12.dp).testTag("newCard.${k.tag}"),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.secondaryContainer, modifier = Modifier.size(56.dp)) {
                        Box(contentAlignment = Alignment.Center) { Icon(k.icon, null, tint = MaterialTheme.colorScheme.onSecondaryContainer) }
                    }
                    Spacer(Modifier.height(6.dp))
                    Text(k.label, style = MaterialTheme.typography.labelMedium, textAlign = TextAlign.Center, maxLines = 2)
                }
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}
