package dev.libreta.app

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import dev.libreta.core.notebook
import dev.libreta.core.page
import dev.libreta.core.pages
import dev.libreta.core.deleteFolderForever
import dev.libreta.core.deleteNotebookForever
import dev.libreta.core.deletePagesForever
import dev.libreta.core.trash
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Sort
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.AutoStories
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.CreateNewFolder
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.Menu
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material.icons.outlined.UploadFile
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material.icons.outlined.Devices
import androidx.compose.material.icons.outlined.QrCode2
import dev.libreta.app.sync.QrScanner
import dev.libreta.app.sync.SyncContent
import dev.libreta.app.sync.SyncRoute
import dev.libreta.app.sync.SyncServices
import dev.libreta.app.sync.SyncText
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncConsentState
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.PermanentDrawerSheet
import androidx.compose.material3.PermanentNavigationDrawer
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.libreta.core.Folder
import dev.libreta.core.Notebook
import dev.libreta.core.NotebookSort
import dev.libreta.core.NotebookSummary
import dev.libreta.core.SearchHit
import kotlinx.coroutines.launch

/** Dialogs of the library. */
private sealed class LibraryDialog {
    object NewNotebook : LibraryDialog()
    object NewFolder : LibraryDialog()
    data class RenameNotebook(val notebook: Notebook) : LibraryDialog()
    data class RenameFolder(val folder: Folder) : LibraryDialog()
    data class MoveNotebook(val notebook: Notebook) : LibraryDialog()
    data class MoveFolder(val folder: Folder) : LibraryDialog()
    data class Cover(val notebook: Notebook) : LibraryDialog()
    data class Export(val notebook: Notebook) : LibraryDialog()
    /** `keep`: synchronized deletions, listed in the sync section, which keep their retention (review fix 3). */
    data class EmptyTrash(val count: Int, val keep: Set<String> = emptySet()) : LibraryDialog()
    /** «Eliminar» on a Papelera row: a permanent deletion, confirmed first (as on Mac and iPad). */
    data class DeleteForever(val confirmation: TrashConfirmation, val delete: () -> Unit) : LibraryDialog()
}

/** The wording of a permanent deletion from the Papelera (the Apple apps' `TrashConfirmation`, same words). */
data class TrashConfirmation(val title: String, val message: String, val button: String) {
    companion object {
        fun emptyTrash(count: Int) = TrashConfirmation(
            "Vaciar Papelera", "Se eliminará para siempre todo lo que hay en la Papelera (${Formatting.items(count)}).", "Vaciar Papelera",
        )
        fun notebook(title: String) = TrashConfirmation(
            "¿Eliminar «$title» definitivamente?", "Se eliminará para siempre la libreta con todas sus páginas.", "Eliminar definitivamente",
        )
        fun folder(title: String) = TrashConfirmation(
            "¿Eliminar la carpeta «$title» definitivamente?", "Se eliminará para siempre la carpeta con todo lo que contiene.", "Eliminar definitivamente",
        )
        fun page(notebookTitle: String) = TrashConfirmation(
            "¿Eliminar la página definitivamente?", "Se eliminará para siempre esta página de «$notebookTitle».", "Eliminar definitivamente",
        )
    }
}

/**
 * The library (docs/SPEC.md "UI", Library mockup adapted to Material 3): a drawer with Todas / Favoritas / Recientes /
 * folders / Papelera; folder tiles and a grid of covers (title, date, page count); search over titles, typed text and
 * PDF text; sort; «+ Nueva» (libreta, carpeta, importar PDF, importar .libreta); a menu per notebook.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(vm: AppViewModel, host: AppHost, snackbar: SnackbarHostState) {
    val state by vm.library.collectAsState()
    val busy by vm.busy.collectAsState()
    var dialog by remember { mutableStateOf<LibraryDialog?>(null) }
    // The search shows while it is open or holds a query: the query lives in the view model and outlives this screen
    // (opening a hit replaces the library with the editor), so coming back shows the field with it (review round 5:
    // the results stayed under «Todas las libretas» with the field closed).
    var searchOpen by remember { mutableStateOf(false) }
    val searching = searchOpen || state.query.isNotEmpty()
    val wide = widthClass() == WidthClass.EXPANDED
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()

    val drawerContent: @Composable () -> Unit = {
        LibraryDrawer(state, vm) { filter ->
            vm.show(filter)
            searchOpen = false
            scope.launch { drawer.close() }
        }
    }
    val content: @Composable () -> Unit = {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = {
                        if (searching) {
                            // Opening the search puts the caret in the field and shows the keyboard (typing at once works).
                            val focus = remember { FocusRequester() }
                            val keyboard = LocalSoftwareKeyboardController.current
                            OutlinedTextField(
                                state.query, vm::search, singleLine = true,
                                placeholder = { Text("Buscar en libretas, texto y PDFs") },
                                modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("library.search"),
                            )
                            // Focused when opened with the magnifier, not when the screen comes back with a query.
                            LaunchedEffect(Unit) {
                                if (searchOpen && state.query.isEmpty()) {
                                    focus.requestFocus()
                                    keyboard?.show()
                                }
                            }
                        } else {
                            Text(state.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    },
                    navigationIcon = {
                        if (!wide) IconButton({ scope.launch { drawer.open() } }) { Icon(Icons.Outlined.Menu, "Menú de la biblioteca") }
                    },
                    actions = {
                        // «Mis dispositivos» has nothing to search or sort.
                        if (state.filter.isSync) return@TopAppBar
                        if (searching) {
                            IconButton({ searchOpen = false; vm.search("") }, Modifier.testTag("library.closeSearch")) { Icon(Icons.Outlined.Close, "Cerrar búsqueda") }
                        } else {
                            IconButton({ searchOpen = true }, Modifier.testTag("library.searchButton")) { Icon(Icons.Outlined.Search, "Buscar") }
                        }
                        SortMenu(state.sort, vm::sort)
                    },
                )
            },
            floatingActionButton = {
                if (state.filter != LibraryFilter.Trash && !state.filter.isSync) NewMenu(
                    onNotebook = { dialog = LibraryDialog.NewNotebook },
                    onFolder = { dialog = LibraryDialog.NewFolder },
                    onPdf = host.importPdf,
                    onLibreta = host.importLibreta,
                )
            },
            snackbarHost = { SnackbarHost(snackbar) },
        ) { padding ->
            Column(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding()) {
                ExportProgressBar(vm, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp))
                busy?.let {
                    LinearProgressIndicator(Modifier.fillMaxWidth())
                    Text(it, Modifier.padding(horizontal = 16.dp, vertical = 4.dp), style = MaterialTheme.typography.bodySmall)
                }
                when {
                    state.query.isNotBlank() -> SearchResults(vm, state.hits)
                    state.filter == LibraryFilter.Trash -> TrashView(vm, state) { dialog = it }
                    state.filter.isSync -> SyncContent(
                        vm.sync, syncRoute(state.filter), onNavigate = { vm.show(syncFilter(it)) },
                        scanner = { onText, onCancel -> QrScanner(onText, onCancel) }, decodeQr = SyncServices::decodeQr,
                    )
                    else -> NotebookGrid(vm, state, host, onDialog = { dialog = it })
                }
            }
        }
    }

    if (wide) {
        PermanentNavigationDrawer({ PermanentDrawerSheet(Modifier.width(280.dp)) { drawerContent() } }) { content() }
    } else {
        ModalNavigationDrawer({ ModalDrawerSheet { drawerContent() } }, drawerState = drawer) { content() }
    }

    // Back undoes the last navigation step before leaving the app (review round 4): the drawer closes, then the search
    // closes (and clears), then a folder goes to its parent (a top folder, Favoritas, Recientes and Papelera to «Todas»).
    // The last handler composed wins, so they are declared from the outermost step to the innermost.
    BackHandler(enabled = !searching && state.filter != LibraryFilter.All) { vm.show(parentFilter(state)) }
    BackHandler(enabled = searching) {
        searchOpen = false
        vm.search("")
    }
    BackHandler(enabled = !wide && (drawer.currentValue == DrawerValue.Open || drawer.targetValue == DrawerValue.Open)) {
        scope.launch { drawer.close() }
    }

    val currentFolder = (state.filter as? LibraryFilter.InFolder)?.folderId
    when (val d = dialog) {
        LibraryDialog.NewNotebook -> NewNotebookSheet(vm, host, onDismiss = { dialog = null }) { title, cover, paper ->
            dialog = null
            vm.createNotebook(title, cover, paper, currentFolder)
        }
        is LibraryDialog.Cover -> NewNotebookSheet(vm, host, editing = d.notebook, onDismiss = { dialog = null }) { _, cover, _ ->
            dialog = null
            vm.setCover(d.notebook.id, cover)
        }
        LibraryDialog.NewFolder -> TextInputDialog("Nueva carpeta", "Carpeta sin título", "Crear", onDismiss = { dialog = null }) {
            dialog = null
            vm.createFolder(it, currentFolder)
        }
        is LibraryDialog.RenameNotebook -> TextInputDialog("Renombrar libreta", d.notebook.title, "Renombrar", label = "Título", onDismiss = { dialog = null }) {
            dialog = null
            vm.renameNotebook(d.notebook.id, it)
        }
        is LibraryDialog.RenameFolder -> TextInputDialog("Renombrar carpeta", d.folder.title, "Renombrar", onDismiss = { dialog = null }) {
            dialog = null
            vm.renameFolder(d.folder.id, it)
        }
        is LibraryDialog.MoveNotebook -> FolderPickerDialog("Mover «${d.notebook.title}» a…", state.folders, null, { dialog = null }) {
            dialog = null
            vm.moveNotebook(d.notebook.id, it)
        }
        is LibraryDialog.MoveFolder -> FolderPickerDialog("Mover «${d.folder.title}» a…", state.folders, d.folder.id, { dialog = null }) {
            dialog = null
            vm.moveFolder(d.folder.id, it)
        }
        is LibraryDialog.Export -> ExportNotebookDialog(vm, host, d.notebook) { dialog = null }
        is LibraryDialog.EmptyTrash -> TrashConfirmation.emptyTrash(d.count).let { c ->
            ConfirmDialog(c.title, c.message, c.button, onDismiss = { dialog = null }, destructive = true) { dialog = null; vm.emptyTrash(d.keep) }
        }
        is LibraryDialog.DeleteForever -> ConfirmDialog(
            d.confirmation.title, d.confirmation.message, d.confirmation.button, onDismiss = { dialog = null }, destructive = true,
        ) { dialog = null; d.delete() }
        null -> {}
    }
}

/** Where Back goes from the library's current filter: a folder's parent folder, else «Todas las libretas». */
internal fun parentFilter(state: LibraryState): LibraryFilter {
    if (state.filter == LibraryFilter.Pair || state.filter is LibraryFilter.Device) return LibraryFilter.Devices
    val folderId = (state.filter as? LibraryFilter.InFolder)?.folderId ?: return LibraryFilter.All
    val parent = state.folders.firstOrNull { it.id == folderId }?.parentId ?: return LibraryFilter.All
    return if (state.folders.any { it.id == parent }) LibraryFilter.InFolder(parent) else LibraryFilter.All
}

internal fun syncRoute(filter: LibraryFilter): SyncRoute = when (filter) {
    LibraryFilter.Pair -> SyncRoute.Pair
    is LibraryFilter.Device -> SyncRoute.Device(Sha256Hex(filter.pin))
    else -> SyncRoute.Devices
}

internal fun syncFilter(route: SyncRoute): LibraryFilter = when (route) {
    SyncRoute.Pair -> LibraryFilter.Pair
    is SyncRoute.Device -> LibraryFilter.Device(route.pin.value)
    SyncRoute.Devices -> LibraryFilter.Devices
}

@Composable
private fun LibraryDrawer(state: LibraryState, vm: AppViewModel, onPick: (LibraryFilter) -> Unit) {
    val sync by vm.sync.state.collectAsState()
    LazyColumn(Modifier.fillMaxSize().padding(horizontal = 12.dp).testTag("library.drawer")) {
        item {
            Text("Biblioteca", Modifier.padding(16.dp), style = MaterialTheme.typography.titleMedium)
            NavigationDrawerItem(
                label = { Text("Todas las libretas") }, selected = state.filter == LibraryFilter.All, onClick = { onPick(LibraryFilter.All) },
                icon = { Icon(Icons.Outlined.AutoStories, null) },
            )
            NavigationDrawerItem(
                label = { Text("Favoritas") }, selected = state.filter == LibraryFilter.Favorites, onClick = { onPick(LibraryFilter.Favorites) },
                icon = { Icon(Icons.Outlined.StarBorder, null) },
            )
            NavigationDrawerItem(
                label = { Text("Recientes") }, selected = state.filter == LibraryFilter.Recent, onClick = { onPick(LibraryFilter.Recent) },
                icon = { Icon(Icons.Outlined.History, null) },
            )
            Text("Carpetas", Modifier.padding(start = 16.dp, top = 16.dp, bottom = 8.dp), style = MaterialTheme.typography.labelLarge)
        }
        val ordered = ArrayList<Pair<Folder, Int>>()
        fun add(parent: String?, depth: Int) {
            for (f in state.folders.filter { it.parentId == parent }.sortedBy { it.sortKey }) { ordered += f to depth; add(f.id, depth + 1) }
        }
        add(null, 0)
        items(ordered) { (f, depth) ->
            NavigationDrawerItem(
                label = { Text(f.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                selected = (state.filter as? LibraryFilter.InFolder)?.folderId == f.id,
                onClick = { onPick(LibraryFilter.InFolder(f.id)) },
                icon = { Icon(Icons.Outlined.Folder, null) },
                modifier = Modifier.padding(start = (16 * depth).dp),
            )
        }
        item {
            // «Mis dispositivos» between Carpetas and Papelera, as in the prototype and the Apple sidebar: this device
            // with its free space, each paired device with its status, and «Vincular dispositivo / otro».
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            NavigationDrawerItem(
                label = { Text(SyncText.TITLE) },
                selected = state.filter == LibraryFilter.Devices,
                onClick = { onPick(LibraryFilter.Devices) },
                icon = { Icon(Icons.Outlined.Devices, null) },
                modifier = Modifier.testTag("drawer.devices"),
            )
            NavigationDrawerItem(
                label = {
                    Column {
                        Text(SyncText.THIS_DEVICE)
                        Text(SyncText.freeSpace(remember { vm.store.location.root.usableSpace }), style = MaterialTheme.typography.bodySmall)
                    }
                },
                selected = false,
                onClick = { onPick(LibraryFilter.Devices) },
                modifier = Modifier.padding(start = 16.dp).testTag("drawer.thisDevice"),
            )
            if (sync.consent == SyncConsentState.ON) {
                for (d in sync.devices) {
                    NavigationDrawerItem(
                        label = {
                            Column {
                                Text(d.name, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(SyncText.sidebarDetail(d, sync.paused, System.currentTimeMillis()), style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        },
                        selected = (state.filter as? LibraryFilter.Device)?.pin == d.pin.value,
                        onClick = { onPick(LibraryFilter.Device(d.pin.value)) },
                        modifier = Modifier.padding(start = 16.dp).testTag("drawer.device.${d.pin.value}"),
                    )
                }
            }
            NavigationDrawerItem(
                label = { Text(if (sync.devices.isEmpty()) SyncText.PAIR else SyncText.PAIR_ANOTHER) },
                selected = state.filter == LibraryFilter.Pair,
                onClick = { onPick(if (sync.consent == SyncConsentState.ON) LibraryFilter.Pair else LibraryFilter.Devices) },
                icon = { Icon(Icons.Outlined.QrCode2, null) },
                modifier = Modifier.testTag("drawer.pair"),
            )
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
            NavigationDrawerItem(
                label = { Text(if (state.trashCount > 0) "Papelera · ${state.trashCount}" else "Papelera") },
                selected = state.filter == LibraryFilter.Trash, onClick = { onPick(LibraryFilter.Trash) },
                icon = { Icon(Icons.Outlined.Delete, null) },
                modifier = Modifier.testTag("drawer.trash"),
            )
            Text(
                SyncText.footer(sync),
                Modifier.padding(16.dp).testTag("drawer.syncFooter"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun SortMenu(sort: NotebookSort, onSort: (NotebookSort) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }) { Icon(Icons.AutoMirrored.Outlined.Sort, "Ordenar: " + sortName(sort)) }
        DropdownMenu(open, { open = false }) {
            for (s in listOf(NotebookSort.MODIFIED, NotebookSort.CREATED, NotebookSort.NAME)) {
                DropdownMenuItem(
                    text = { Text((if (s == sort) "✓ " else "") + sortName(s)) },
                    onClick = { open = false; onSort(s) },
                )
            }
        }
    }
}

private fun sortName(s: NotebookSort) = when (s) {
    NotebookSort.MODIFIED -> "Modificación"
    NotebookSort.CREATED -> "Creación"
    NotebookSort.NAME -> "Nombre"
    NotebookSort.MANUAL -> "Manual"
}

@Composable
private fun NewMenu(onNotebook: () -> Unit, onFolder: () -> Unit, onPdf: () -> Unit, onLibreta: () -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        ExtendedFloatingActionButton(
            onClick = { open = true }, icon = { Icon(Icons.Outlined.Add, null) }, text = { Text("Nueva") },
            modifier = Modifier.testTag("library.new"),
        )
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text("Libreta") }, { open = false; onNotebook() }, leadingIcon = { Icon(Icons.Outlined.AutoStories, null) }, modifier = Modifier.testTag("new.notebook"))
            DropdownMenuItem({ Text("Carpeta") }, { open = false; onFolder() }, leadingIcon = { Icon(Icons.Outlined.CreateNewFolder, null) }, modifier = Modifier.testTag("new.folder"))
            DropdownMenuItem({ Text("Importar PDF") }, { open = false; onPdf() }, leadingIcon = { Icon(Icons.Outlined.PictureAsPdf, null) })
            DropdownMenuItem({ Text("Importar .libreta") }, { open = false; onLibreta() }, leadingIcon = { Icon(Icons.Outlined.UploadFile, null) })
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NotebookGrid(vm: AppViewModel, state: LibraryState, host: AppHost, onDialog: (LibraryDialog) -> Unit) {
    if (state.loaded && state.notebooks.isEmpty() && state.folderTiles.isEmpty()) {
        Column(Modifier.fillMaxSize().padding(32.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                when (state.filter) {
                    LibraryFilter.Favorites -> "No hay libretas favoritas"
                    LibraryFilter.Recent -> "Todavía no abriste ninguna libreta"
                    else -> "No hay libretas"
                },
                style = MaterialTheme.typography.titleMedium, modifier = Modifier.testTag("library.empty"),
            )
            Spacer(Modifier.height(8.dp))
            Text("Creá una con «Nueva» o importá un PDF o un archivo .libreta.", style = MaterialTheme.typography.bodyMedium,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        }
        return
    }
    // Larger covers and more air on foldables and tablets (Adaptive.kt).
    val size = widthClass()
    val minCover = WidthClass.coverMinWidth(size)
    val coverPx = with(LocalDensity.current) { (minCover + 24.dp).roundToPx() }
    val gap = if (size == WidthClass.COMPACT) 16.dp else 24.dp
    LazyVerticalGrid(
        GridCells.Adaptive(minCover), Modifier.fillMaxSize().testTag("library.grid"),
        contentPadding = PaddingValues(gap, 8.dp, gap, 96.dp),
        horizontalArrangement = Arrangement.spacedBy(gap), verticalArrangement = Arrangement.spacedBy(gap),
    ) {
        items(state.folderTiles, key = { "f:" + it.folder.id }) { entry -> FolderTile(vm, entry, onDialog) }
        // «Importar PDF» lives in «Nueva» (as in the Library mockup): the grid holds folders and covers only.
        if (state.folderTiles.isNotEmpty()) item(span = { GridItemSpan(maxLineSpan) }) { Spacer(Modifier.height(4.dp)) }
        items(state.notebooks, key = { "n:" + it.notebook.id }) { summary -> NotebookCard(vm, summary, coverPx, onDialog) }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FolderTile(vm: AppViewModel, entry: FolderEntry, onDialog: (LibraryDialog) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Surface(
            shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.secondaryContainer,
            modifier = Modifier.height(56.dp).fillMaxWidth()
                .combinedClickable(onClick = { vm.show(LibraryFilter.InFolder(entry.folder.id)) }, onLongClick = { menu = true })
                .semantics { contentDescription = Formatting.folderLabel(entry.folder.title, entry.count) }
                .testTag("folder:" + entry.folder.title),
        ) {
            Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.Folder, null)
                Text("${entry.folder.title} · ${entry.count}", Modifier.padding(start = 8.dp).weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("Renombrar") }, { menu = false; onDialog(LibraryDialog.RenameFolder(entry.folder)) })
            DropdownMenuItem({ Text("Mover a…") }, { menu = false; onDialog(LibraryDialog.MoveFolder(entry.folder)) })
            DropdownMenuItem({ Text("Mover a la Papelera") }, {
                menu = false
                if (dev.libreta.app.sync.SyncServices.isSynced(entry.folder.id, vm.sync)) {
                    val (title, message) = dev.libreta.app.sync.SyncStateText.subtreeDeletion(entry.folder.title, entry.notebookCount)
                    onDialog(LibraryDialog.DeleteForever(TrashConfirmation(title, message, "Mover a la Papelera")) { vm.trashFolder(entry.folder.id) })
                } else {
                    vm.trashFolder(entry.folder.id)
                }
            })
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NotebookCard(vm: AppViewModel, summary: NotebookSummary, coverPx: Int, onDialog: (LibraryDialog) -> Unit) {
    val nb = summary.notebook
    var menu by remember { mutableStateOf(false) }
    val subtitle = Formatting.notebookSubtitle(nb.updatedAt, summary.pageCount, summary.firstPage?.background is dev.libreta.core.PageBackground.Pdf)
    Column(
        Modifier.combinedClickable(onClick = { vm.openNotebook(nb.id) }, onLongClick = { menu = true })
            .semantics { contentDescription = "Libreta «${nb.title}», $subtitle" }
            .testTag("notebook:" + nb.title),
    ) {
        Box {
            CoverImage(vm.render, nb.cover, nb.title, nb.defaultPaper, coverPx, summary.firstPage, Modifier.fillMaxWidth())
            if (nb.favorite) Icon(Icons.Filled.Star, "Favorita", Modifier.align(Alignment.TopEnd).padding(6.dp).size(18.dp), tint = androidx.compose.ui.graphics.Color(0xFFF4C842))
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(top = 6.dp)) {
                Text(nb.title, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                // Date and page count never cut: a second line when the column is narrow.
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
            }
            Box {
                IconButton({ menu = true }, Modifier.size(36.dp).testTag("notebookMenu:" + nb.title)) { Icon(Icons.Outlined.MoreVert, "Opciones de «${nb.title}»") }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("Renombrar") }, { menu = false; onDialog(LibraryDialog.RenameNotebook(nb)) }, modifier = Modifier.testTag("menu.rename"))
                    DropdownMenuItem({ Text("Cambiar portada") }, { menu = false; onDialog(LibraryDialog.Cover(nb)) })
                    DropdownMenuItem({ Text("Duplicar") }, { menu = false; vm.duplicateNotebook(nb.id) }, modifier = Modifier.testTag("menu.duplicate"))
                    DropdownMenuItem({ Text("Mover a…") }, { menu = false; onDialog(LibraryDialog.MoveNotebook(nb)) }, modifier = Modifier.testTag("menu.move"))
                    DropdownMenuItem({ Text("Exportar") }, { menu = false; onDialog(LibraryDialog.Export(nb)) })
                    DropdownMenuItem(
                        { Text(if (nb.favorite) "Quitar de favoritas" else "Marcar como favorita") },
                        { menu = false; vm.setFavorite(nb.id, !nb.favorite) }, modifier = Modifier.testTag("menu.favorite"),
                    )
                    DropdownMenuItem({ Text("Eliminar") }, { menu = false; vm.trashNotebook(nb.id) }, modifier = Modifier.testTag("menu.delete"))
                }
            }
        }
    }
}

@Composable
private fun SearchResults(vm: AppViewModel, hits: List<SearchHit>) {
    if (hits.isEmpty()) {
        Text("Sin resultados", Modifier.padding(24.dp).testTag("search.empty"), style = MaterialTheme.typography.bodyLarge)
        return
    }
    val thumbPx = with(LocalDensity.current) { 64.dp.roundToPx() }
    LazyColumn(Modifier.fillMaxSize().testTag("search.results")) {
        items(hits) { hit ->
            Row(
                Modifier.fillMaxWidth().clickable { vm.openNotebook(hit.notebookId, hit.pageId) }.padding(horizontal = 16.dp, vertical = 10.dp)
                    .semantics { contentDescription = searchResultDescription(hit) },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val page by androidx.compose.runtime.produceState<dev.libreta.core.Page?>(null, hit.pageId) {
                    value = hit.pageId?.let { id -> kotlinx.coroutines.withContext(Libraries.dispatcher) { runCatching { vm.store.page(id) }.getOrNull() } }
                }
                val shown = page
                if (shown != null) PageThumbnail(vm.render, shown, thumbPx, shown.updatedAt.toString(), Modifier.width(48.dp))
                else Icon(Icons.Outlined.AutoStories, null, Modifier.size(48.dp))
                Column(Modifier.padding(start = 12.dp).weight(1f)) {
                    Text(hit.notebookTitle + (hit.pageNumber?.let { " · página $it" } ?: ""), style = MaterialTheme.typography.titleSmall)
                    Snippet(hit)
                }
            }
        }
    }
}


/**
 * The Papelera (review round 5, as on Mac and iPad): sections of notebooks (with their cover), folders and pages (with
 * a thumbnail and the page's former number), each with when it goes for good; «Eliminar» is destructive and asks first,
 * with the Apple apps' wording. «Restaurar» needs no confirmation.
 */
@Composable
private fun TrashView(vm: AppViewModel, state: LibraryState, onDialog: (LibraryDialog) -> Unit) {
    val synced by vm.sync.state.collectAsState()
    // Synchronized deletions are listed once, in the sync section (review fix 3).
    val keep = remember(state.trash, synced) { state.trash?.let { dev.libreta.app.sync.SyncServices.syncTrashed(it, synced) } ?: emptySet() }
    val trash = state.trash?.let { TrashPages.hiding(it, keep) }
    if (trash == null || trash.folders.isEmpty() && trash.notebooks.isEmpty() && trash.pages.isEmpty()) {
        Column(Modifier.padding(16.dp)) {
            if (synced.consent == dev.mochila.sync.SyncConsentState.ON) dev.libreta.app.sync.SyncTrashSection(vm.sync)
            if (synced.trash.isEmpty()) {
                Text("La Papelera está vacía", Modifier.padding(8.dp, 24.dp).testTag("trash.empty"), style = MaterialTheme.typography.bodyLarge)
            }
        }
        return
    }
    val count = trash.folders.size + trash.notebooks.size + trash.pages.size
    val density = LocalDensity.current
    val coverPx = with(density) { 56.dp.roundToPx() }
    val thumbPx = with(density) { 88.dp.roundToPx() }
    // Notebook titles and former page numbers of the trashed pages (read once per trash content).
    val pageInfo by androidx.compose.runtime.produceState(emptyMap<String, Pair<String, Int>>(), trash.pages) {
        value = kotlinx.coroutines.withContext(Libraries.dispatcher) {
            runCatching {
                trash.pages.groupBy { it.notebookId }.flatMap { (nbId, trashed) ->
                    val title = vm.store.notebook(nbId)?.title ?: ""
                    val live = vm.store.pages(nbId)
                    trashed.map { p -> p.id to (title to TrashPages.formerNumber(p, live, trashed)) }
                }.toMap()
            }.getOrDefault(emptyMap())
        }
    }
    LazyColumn(Modifier.fillMaxSize().testTag("trash.list"), contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 32.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Lo que está en la Papelera se elimina definitivamente a los 30 días.", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                TextButton(
                    { onDialog(LibraryDialog.EmptyTrash(count, keep)) }, Modifier.testTag("trash.emptyAll"),
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                ) { Text("Vaciar Papelera") }
            }
        }
        if (synced.consent == dev.mochila.sync.SyncConsentState.ON && synced.trash.isNotEmpty()) {
            item { TrashSection(dev.libreta.app.sync.SyncStateText.SYNCED_TRASH_HEADER) }
            item { dev.libreta.app.sync.SyncTrashSection(vm.sync) }
        }
        if (trash.notebooks.isNotEmpty()) item { TrashSection("Libretas") }
        items(trash.notebooks, key = { "n:" + it.id }) { n ->
            TrashRow(
                "Libreta «${n.title}»", n.title, Formatting.purge(n.deletedAt),
                leading = { CoverImage(vm.render, n.cover, n.title, n.defaultPaper, coverPx, null, Modifier.width(56.dp)) },
                onRestore = { vm.restoreNotebook(n.id) },
                onDelete = { onDialog(LibraryDialog.DeleteForever(TrashConfirmation.notebook(n.title)) { vm.deleteNotebookForever(n.id) }) },
            )
        }
        if (trash.folders.isNotEmpty()) item { TrashSection("Carpetas") }
        items(trash.folders, key = { "f:" + it.id }) { f ->
            TrashRow(
                "Carpeta «${f.title}»", f.title, Formatting.purge(f.deletedAt),
                leading = { Icon(Icons.Outlined.Folder, null, Modifier.width(56.dp).size(32.dp)) },
                onRestore = { vm.restoreFolder(f.id) },
                onDelete = { onDialog(LibraryDialog.DeleteForever(TrashConfirmation.folder(f.title)) { vm.deleteFolderForever(f.id) }) },
            )
        }
        if (trash.pages.isNotEmpty()) item { TrashSection("Páginas") }
        items(trash.pages, key = { "p:" + it.id }) { p ->
            val (title, number) = pageInfo[p.id] ?: ("" to 0)
            val name = if (number > 0) "Página $number de «$title»" else "Página de «$title»"
            TrashRow(
                "Página de «$title»", name, Formatting.purge(p.deletedAt),
                leading = { PageThumbnail(vm.render, p, thumbPx, p.updatedAt.toString(), Modifier.width(44.dp)) },
                onRestore = { vm.restorePage(p.id) },
                onDelete = { onDialog(LibraryDialog.DeleteForever(TrashConfirmation.page(title)) { vm.deletePageForever(p.id) }) },
                tag = p.id,
            )
        }
    }
}

/** Former positions of trashed pages. */
internal object TrashPages {
    /** The trash without the notebooks and folders in `ids` (the sync section lists them; review fix 3). */
    fun hiding(trash: dev.libreta.core.TrashContents, ids: Set<String>): dev.libreta.core.TrashContents =
        if (ids.isEmpty()) trash
        else trash.copy(folders = trash.folders.filter { it.id !in ids }, notebooks = trash.notebooks.filter { it.id !in ids })

    /** «Vaciar Papelera» without the notebooks and folders in `keep` (synchronized deletions keep their retention). */
    fun empty(store: dev.libreta.core.LibretaStore, keep: Set<String>) {
        val t = store.trash()
        if (t.pages.isNotEmpty()) store.deletePagesForever(t.pages.map { it.id })
        t.notebooks.filter { it.id !in keep }.forEach { store.deleteNotebookForever(it.id) }
        t.folders.filter { it.id !in keep }.forEach { store.deleteFolderForever(it.id) }
    }

    /**
     * The number the page had in its notebook: 1 + the live and trashed pages (of `trashed`, the same notebook's) that
     * sort before it. Sort keys order pages (fractional indexing; plain string order).
     */
    fun formerNumber(page: dev.libreta.core.Page, live: List<dev.libreta.core.Page>, trashed: List<dev.libreta.core.Page>): Int =
        1 + live.count { it.sortKey < page.sortKey } + trashed.count { it.id != page.id && it.sortKey < page.sortKey }
}

@Composable
private fun TrashSection(title: String) {
    Text(title, Modifier.padding(top = 16.dp, bottom = 4.dp), style = MaterialTheme.typography.titleSmall)
}

/**
 * A row of the Papelera: a picture (cover, folder, page thumbnail), what it is and when it goes, «Restaurar» and a
 * destructive «Eliminar» that asks first. `label` is the stable test/accessibility name («Libreta «Noche»»).
 */
@Composable
private fun TrashRow(
    label: String, name: String, purge: String?, leading: @Composable () -> Unit,
    onRestore: () -> Unit, onDelete: () -> Unit, tag: String = label,
) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 6.dp).testTag("trash:$label"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.width(56.dp), contentAlignment = Alignment.Center) { leading() }
        Column(Modifier.weight(1f).padding(horizontal = 12.dp).semantics(mergeDescendants = true) {}) {
            Text(name, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyLarge)
            purge?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        Column(horizontalAlignment = Alignment.End) {
            OutlinedButton(onRestore, Modifier.testTag("restore:$label")) { Text("Restaurar") }
            TextButton(
                onDelete,
                Modifier.testTag("delete:$tag").semantics { contentDescription = "Eliminar definitivamente" },
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            ) { Text("Eliminar") }
        }
    }
}

/** «Exportar» from the library: .libreta (share or save) or PDF. */
@Composable
fun ExportNotebookDialog(vm: AppViewModel, host: AppHost, notebook: Notebook, onDismiss: () -> Unit) {
    // The work runs in the view model's scope: this dialog's own scope ends when it is dismissed.
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Exportar «${notebook.title}»") },
        text = {
            Column(Modifier.testTag("libraryExportDialog")) {
                TextButton({
                    onDismiss()
                    vm.runExport(".libreta", host.share) { vm.exportLibreta(notebook.id) to Exports.LIBRETA_MIME }
                }, Modifier.testTag("libraryExport.libreta")) { Text("Compartir .libreta") }
                TextButton({ onDismiss(); host.saveLibreta(notebook.id, notebook.title) }) { Text("Guardar .libreta en Archivos") }
                TextButton({
                    onDismiss()
                    vm.runExport("PDF", host.share) { p -> vm.exportPdf(notebook.id, emptyList(), p) to "application/pdf" }
                }, Modifier.testTag("libraryExport.pdf")) { Text("Compartir PDF") }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

@Suppress("unused")
private fun keep(b: Modifier) = b.background(androidx.compose.ui.graphics.Color.Transparent)
