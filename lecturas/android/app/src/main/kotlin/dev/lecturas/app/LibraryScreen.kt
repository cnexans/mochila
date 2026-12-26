@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
package dev.lecturas.app

import androidx.compose.foundation.combinedClickable

import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Sort
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Apps
import androidx.compose.material.icons.filled.AutoStories
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.ViewCarousel
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lecturas.core.Book
import dev.lecturas.core.books
import dev.lecturas.core.requireBook
import dev.lecturas.core.topicSample
import dev.lecturas.core.LibraryTopics
import dev.lecturas.core.TopicPool
import dev.lecturas.core.OfflineOrganization
import dev.lecturas.core.Indexer
import dev.lecturas.core.TextState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.isActive
import dev.lecturas.core.BookSort
import dev.lecturas.core.Format
import dev.lecturas.core.ImportStatus
import dev.lecturas.core.Locator
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.SearchResults
import dev.lecturas.core.TextHit

/** Where the reader should open: the stored position, or a page / spine item asked for (search hit, «p. N»). */
data class OpenRequest(val bookId: String, val locator: Locator? = null, val query: String? = null)

/**
 * The library (docs/SPEC.md «Library UI», mockup Android): top bar with search, «Seguir leyendo», the chip row
 * (categories with counts, Guías, sort), the Focus carousel or the grid, the «Cargar» FAB. Search shows
 * metadata hits and passages with their page («Texto en páginas»).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(model: LibraryModel, onOpen: (OpenRequest) -> Unit) {
    val p = LocalPalette.current
    val state by model.state.collectAsState()
    val query by model.query.collectAsState()
    val results by model.results.collectAsState()
    val chapters by model.hitChapters.collectAsState()
    val batch by model.batch.collectAsState()
    val message by model.message.collectAsState()
    val merge by model.merge.collectAsState()
    val openFicha by model.openFicha.collectAsState()
    val pendingDelete by model.pendingDelete.collectAsState()
    var ficha by rememberSaveable { mutableStateOf<String?>(null) }
    var searching by rememberSaveable { mutableStateOf(false) }
    var settings by rememberSaveable { mutableStateOf(false) }
    // Estante: the book whose card is open.
    var shelfCard by rememberSaveable { mutableStateOf<String?>(null) }
    val snackbar = remember { SnackbarHostState() }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris -> model.import(uris) }
    val launchPicker = { picker.launch(arrayOf("application/pdf", "application/epub+zip", "application/vnd.lecturas+zip", "application/octet-stream")) }

    // After loading a single book its ficha opens directly editable; from the library, in view mode.
    var fichaEditing by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(openFicha) { openFicha?.let { fichaEditing = true; ficha = it; model.fichaOpened() } }
    LaunchedEffect(message) {
        message?.let { snackbar.showSnackbar(it); model.messageShown() }
    }
    LaunchedEffect(pendingDelete) {
        val d = pendingDelete ?: return@LaunchedEffect
        val r = snackbar.showSnackbar("«${d.second}» eliminado", actionLabel = "Deshacer", duration = SnackbarDuration.Long)
        if (r == SnackbarResult.ActionPerformed) model.undoDelete() else model.commitDelete()
    }

    val gallery by model.gallery.collectAsState()
    val galleryScroll = androidx.compose.foundation.lazy.grid.rememberLazyGridState()
    var galleryQuery by rememberSaveable { mutableStateOf("") }
    var alphabetical by rememberSaveable { mutableStateOf(false) }
    Scaffold(
        containerColor = p.ground,
        snackbarHost = { SnackbarHost(snackbar) },
        floatingActionButton = {
            // Hidden while searching: the keyboard would cover it, and loading is not what the search is for.
            // Hidden too while a sheet is up (review round 2: it showed above the import sheet's scrim).
            if (!gallery && !searching && batch == null && ficha == null && !settings) FloatingActionButton(
                onClick = launchPicker, containerColor = p.accent, contentColor = Color.White, shape = RoundedCornerShape(18.dp),
                modifier = Modifier.size(58.dp).semantics { contentDescription = "Cargar libros" }.testTag("cargar"),
            ) { Icon(Icons.Default.Add, null) }
        },
        topBar = {
            TopBar(state.total, query, searching, onSearch = { searching = it; if (!it) model.setQuery("") }, onQuery = model::setQuery,
                view = state.view, gallery = gallery, onView = model::setView, onSettings = { settings = true }, onLoad = launchPicker)
        },
    ) { pad ->
        BoxWithConstraints(Modifier.fillMaxSize().padding(pad)) {
            val wide = maxWidth >= 600.dp
            when {
                gallery -> Column(Modifier.fillMaxSize()) {
                    if (state.total > 0) ChipRow(model, state)
                    TopicGallery(model, state, galleryScroll, galleryQuery, { galleryQuery = it },
                        alphabetical, { alphabetical = !alphabetical }, Modifier.weight(1f))
                }
                searching && query.isNotBlank() -> SearchResultsList(results, query, chapters, state.books + state.continueReading, onRead = { onOpen(OpenRequest(it.id)) }, onFicha = { ficha = it.id },
                    onHit = { h -> onOpen(OpenRequest(h.bookId, h.page?.let { Locator.Pdf(it, null) } ?: Locator.Epub(h.unit, emptyList(), 0, 0.0), query)) },
                    onBookSearch = { id -> onOpen(OpenRequest(id, null, query)) }, onNote = { id -> onOpen(OpenRequest(id)) })
                !state.loaded -> Unit
                state.total == 0 -> EmptyLibrary(launchPicker)
                else -> LibraryContent(model, state, wide, onFicha = { ficha = it.id }, onRead = { onOpen(OpenRequest(it.id)) }, onCard = { shelfCard = it.id })
            }
        }
    }

    shelfCard?.let { id ->
        val b = state.books.firstOrNull { it.id == id }
        if (b == null || state.view != LibraryView.SHELF || gallery || searching) {
            LaunchedEffect(id) { shelfCard = null }
        } else {
            ShelfCardSheet(b, onDismiss = { shelfCard = null }, onRead = { shelfCard = null; onOpen(OpenRequest(id)) },
                onFicha = { shelfCard = null; ficha = id }, onDelete = { shelfCard = null; model.delete(b) })
        }
    }
    ficha?.let { id ->
        FichaSheet(model, id, onDismiss = { ficha = null; fichaEditing = false }, onRead = { ficha = null; onOpen(OpenRequest(id)) }, startEditing = fichaEditing)
    }
    if (settings) SettingsSheet(model, onDismiss = { settings = false })
    batch?.let { b -> ImportSheet(b, onCancel = model::cancelImport, onDismiss = model::dismissBatch) }
    merge?.let { m ->
        AlertDialog(
            onDismissRequest = { model.answerMerge(false) },
            title = { Text("Ya tenés este libro") },
            text = { Text("«${m.title}» ya está en la biblioteca. ¿Sumar sus anotaciones y notas?") },
            confirmButton = { TextButton(onClick = { model.answerMerge(true) }) { Text("Sumar") } },
            dismissButton = { TextButton(onClick = { model.answerMerge(false) }) { Text("Cancelar") } },
        )
    }
}

@Composable
private fun TopBar(
    total: Int, query: String, searching: Boolean, onSearch: (Boolean) -> Unit, onQuery: (String) -> Unit,
    view: LibraryView, gallery: Boolean, onView: (LibraryView) -> Unit, onSettings: () -> Unit, onLoad: () -> Unit,
) {
    val p = LocalPalette.current
    var more by remember { mutableStateOf(false) }
    Surface(color = p.bar, shadowElevation = 0.dp) {
        Column(Modifier.statusBarsPadding()) {
            Row(Modifier.fillMaxWidth().height(64.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                if (searching) {
                    SearchField(query, onQuery, Modifier.weight(1f))
                    IconButton(onClick = { onSearch(false) }) { Icon(Icons.Default.Close, "Cerrar la búsqueda") }
                } else {
                    Text("Lecturas", fontFamily = Fonts.StixSemiBold, fontSize = 26.sp, color = p.text, modifier = Modifier.semantics { heading() })
                    Spacer(Modifier.width(10.dp))
                    // The count takes what the buttons leave (four view buttons fill a phone's bar).
                    Text("${Format.number(total)} ${if (total == 1) "libro" else "libros"}", color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter,
                        maxLines = 1, softWrap = false, overflow = TextOverflow.Clip, modifier = Modifier.weight(1f))
                    IconButton(onClick = { onSearch(true) }, Modifier.testTag("buscar")) { Icon(Icons.Default.Search, "Buscar") }
                    ViewModeButton(Icons.Default.ViewCarousel, "Focus", !gallery && view == LibraryView.FOCUS) { onView(LibraryView.FOCUS) }
                    ViewModeButton(Icons.Default.GridView, "Cuadrícula", !gallery && view == LibraryView.GRID) { onView(LibraryView.GRID) }
                    ViewModeButton(Icons.Default.AutoStories, "Estante", !gallery && view == LibraryView.SHELF) { onView(LibraryView.SHELF) }
                    ViewModeButton(Icons.Default.Apps, "Categorías", gallery) { onView(LibraryView.TOPICS) }
                    Box {
                        IconButton(onClick = { more = true }, Modifier.testTag("library-more")) { Icon(Icons.Default.MoreVert, "Más opciones") }
                        DropdownMenu(more, { more = false }) {
                            DropdownMenuItem(text = { Text("Cargar libros…") }, onClick = { more = false; onLoad() })
                            DropdownMenuItem(text = { Text("Ajustes") }, onClick = { more = false; onSettings() }, modifier = Modifier.testTag("ajustes-item"))
                        }
                    }
                }
            }
            HorizontalDivider(color = p.border)
        }
    }
}

@Composable
private fun ViewModeButton(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, active: Boolean, onClick: () -> Unit) {
    val p = LocalPalette.current
    IconButton(onClick = onClick) {
        Icon(icon, label, tint = if (active) p.accent else p.text,
            modifier = if (active) Modifier.background(p.accentSoft, RoundedCornerShape(10.dp)).padding(6.dp) else Modifier)
    }
}

@Composable
private fun SearchField(query: String, onQuery: (String) -> Unit, modifier: Modifier) {
    val p = LocalPalette.current
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    Row(
        modifier.height(44.dp).background(p.chip, RoundedCornerShape(12.dp)).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Default.Search, null, tint = p.secondary, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Box(Modifier.weight(1f)) {
            if (query.isEmpty()) Text("Título, autor o texto", color = p.secondary, fontSize = 15.sp, fontFamily = Fonts.Inter)
            BasicTextField(
                query, onQuery, singleLine = true,
                textStyle = TextStyle(color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter),
                cursorBrush = androidx.compose.ui.graphics.SolidColor(p.accent),
                modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("search-field")
                    .semantics { contentDescription = "Buscar en la biblioteca" },
            )
        }
    }
}


@Composable
private fun LibraryContent(
    model: LibraryModel, state: LibraryState, wide: Boolean, onFicha: (Book) -> Unit, onRead: (Book) -> Unit, onCard: (Book) -> Unit,
) {
    val p = LocalPalette.current
    val header: @Composable () -> Unit = {
        Column {
            if (state.continueReading.isNotEmpty() && state.filter.isEmpty) ContinueReading(state.continueReading, onRead)
            ChipRow(model, state)
        }
    }
    if (state.view == LibraryView.SHELF) {
        // «Leyendo» is the first shelf: the «Seguir leyendo» row is not shown above it.
        ShelfView(state, header = { ChipRow(model, state) }, empty = { NoMatches(model) }, onCard = onCard, onFicha = onFicha)
    } else if (state.view == LibraryView.FOCUS) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val viewport = maxHeight
            val density = LocalDensity.current
            var headerHeight by remember { mutableStateOf(0.dp) }
            // A short window (a phone in landscape, review round 2): «Seguir leyendo» folds into the chip row, so the
            // carousel keeps the height for a whole cover beside its title and buttons.
            val short = viewport < 480.dp
            val shortHeader: @Composable () -> Unit = {
                ChipRow(model, state, leading = if (state.continueReading.isNotEmpty() && state.filter.isEmpty) ({ ContinueChips(state.continueReading, onRead) }) else null)
            }
            LazyColumn(Modifier.fillMaxSize()) {
                item { Box(Modifier.onSizeChanged { headerHeight = with(density) { it.height.toDp() } }) { if (short) shortHeader() else header() } }
                item {
                    if (state.books.isEmpty()) NoMatches(model)
                    else FocusCarousel(
                        state.books, state.focusedId, onFocus = model::focus, onFicha = onFicha, onRead = onRead,
                        modifier = Modifier.fillMaxWidth().padding(top = 4.dp)
                            .heightIn(min = (viewport - headerHeight - 4.dp).coerceAtLeast(0.dp)),
                        wide = wide, available = (viewport - headerHeight - 4.dp).coerceAtLeast(0.dp),
                    )
                }
            }
        }
    } else {
        val minCell = if (wide) 150.dp else 104.dp
        LazyVerticalGrid(
            GridCells.Adaptive(minCell), Modifier.fillMaxSize().testTag("grid"),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 96.dp),
            horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) { Box(Modifier.padding(horizontal = -0.dp)) { header() } }
            if (state.books.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) { NoMatches(model) }
            items(state.books, key = { it.id }) { b ->
                Column(
                    Modifier.clip(RoundedCornerShape(6.dp)).combinedClickable(onLongClickLabel = "Ficha", onLongClick = { onFicha(b) }, onClick = { onRead(b) })
                        .semantics(mergeDescendants = true) { contentDescription = BookText.accessibility(b) },
                ) {
                    Box(Modifier.fillMaxWidth().aspectRatio(2f / 3f)) {
                        CoverImage(b, minCell, Modifier.fillMaxSize(), describe = false)
                        b.progress?.takeIf { !it.finished && it.fraction > 0 }?.let { pr ->
                            LinearProgressIndicator(
                                progress = { pr.fraction.toFloat() }, color = Color.White, trackColor = Color.Black.copy(alpha = 0.25f),
                                modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(3.dp),
                            )
                        }
                    }
                    Text(b.title, fontFamily = Fonts.InterSemiBold, fontSize = 13.sp, color = p.text, maxLines = 2,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 6.dp))
                    if (b.author.isNotBlank()) Text(b.author, fontSize = 12.sp, color = p.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        fontFamily = Fonts.Inter)
                }
            }
        }
    }
}

@Composable
private fun ContinueReading(books: List<Book>, onRead: (Book) -> Unit) {
    val p = LocalPalette.current
    Column(Modifier.padding(top = 14.dp)) {
        SectionCaption("Seguir leyendo", Modifier.padding(horizontal = 16.dp).semantics { heading() })
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            items(books, key = { it.id }) { b ->
                Row(
                    Modifier.width(260.dp).background(p.bar, RoundedCornerShape(12.dp)).clip(RoundedCornerShape(12.dp))
                        .clickable { onRead(b) }.padding(8.dp)
                        .semantics(mergeDescendants = true) { contentDescription = "Seguir leyendo ${b.title}, ${BookText.continueLine(b)}" },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CoverImage(b, 40.dp, Modifier.size(40.dp, 60.dp), describe = false)
                    Column(Modifier.padding(start = 10.dp).weight(1f)) {
                        Text(b.title, fontFamily = Fonts.InterSemiBold, fontSize = 13.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        // One line, ellipsized (a wrapped second line left «… 15 % ·» dangling).
                        Text(BookText.continueLine(b), fontSize = 12.sp, color = p.secondary, maxLines = 1, softWrap = false,
                            overflow = TextOverflow.Ellipsis, fontFamily = Fonts.Inter)
                        LinearProgressIndicator(
                            progress = { (b.progress?.fraction ?: 0.0).toFloat() }, color = p.accent, trackColor = p.chip,
                            modifier = Modifier.padding(top = 6.dp).fillMaxWidth().height(3.dp).clip(CircleShape),
                        )
                    }
                }
            }
        }
    }
}

/** «Seguir leyendo» as chips (short windows): the cover, the title and «p. 2 de 924», one per book. */
@Composable
private fun ContinueChips(books: List<Book>, onRead: (Book) -> Unit) {
    val p = LocalPalette.current
    Text("SEGUIR", style = Type.caption, color = p.secondary, modifier = Modifier.semantics { heading(); contentDescription = "Seguir leyendo" })
    for (b in books.take(3)) {
        Row(
            Modifier.height(36.dp).background(p.bar, RoundedCornerShape(10.dp)).clip(RoundedCornerShape(10.dp)).clickable { onRead(b) }
                .padding(horizontal = 6.dp).widthIn(max = 260.dp)
                .semantics(mergeDescendants = true) { contentDescription = "Seguir leyendo ${b.title}, ${BookText.continueLine(b)}" },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            CoverImage(b, 20.dp, Modifier.size(20.dp, 30.dp), describe = false)
            Text(b.title, fontFamily = Fonts.InterSemiBold, fontSize = 12.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(start = 6.dp).weight(1f, fill = false))
            Text(" · " + BookText.continueLine(b).substringBefore(" · "), fontSize = 12.sp, color = p.secondary, maxLines = 1, softWrap = false, fontFamily = Fonts.Inter)
        }
    }
}

@Composable
private fun ChipRow(model: LibraryModel, state: LibraryState, leading: (@Composable () -> Unit)? = null) {
    val p = LocalPalette.current
    val f = state.filter
    val galleryOpen by model.gallery.collectAsState()
    var sortOpen by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (leading != null) {
            leading()
            Box(Modifier.width(1.dp).height(22.dp).background(p.border))
        }
        LChip("Todos", f.categoryIds.isEmpty(), model::clearCategories)
        val selected = f.subjectHashes?.map { state.subjects[it] ?: "Sin categoría" }?.distinct()
        LChip(selected?.singleOrNull() ?: "Categorías", selected != null || galleryOpen, { model.openGallery() })
        for (c in documentTypes(state.categories)) {
            val ids = state.categories.filter { it.category.typeId == c.category.id }.map { it.category.id }.toSet()
            if (c.books == 0 && !f.categoryIds.containsAll(ids)) continue
            LChip("${c.category.name} ${c.books}", f.categoryIds.containsAll(ids), { model.toggleCategories(ids) })
        }
        Box {
            Surface(
                onClick = { sortOpen = true }, shape = RoundedCornerShape(10.dp), color = Color.Transparent,
                modifier = Modifier.semantics { contentDescription = "Ordenar: ${state.sort.label}" },
            ) {
                Row(Modifier.padding(horizontal = 8.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.AutoMirrored.Filled.Sort, null, tint = p.secondary, modifier = Modifier.size(18.dp))
                    Text(" ${state.sort.label}${if (state.reverse) " ↑" else ""}", fontSize = 13.sp, color = p.secondary, fontFamily = Fonts.InterMedium)
                }
            }
            DropdownMenu(sortOpen, { sortOpen = false }) {
                for (s in BookSort.entries) DropdownMenuItem(
                    text = { Text((if (s == state.sort) "✓ " else "") + s.label) }, onClick = { sortOpen = false; model.setSort(s) },
                )
                HorizontalDivider()
                DropdownMenuItem(text = { Text(if (state.reverse) "✓ Orden inverso" else "Orden inverso") }, onClick = { sortOpen = false; model.toggleReverse() })
            }
        }
    }
}

@Composable
private fun NoMatches(model: LibraryModel) {
    val p = LocalPalette.current
    Column(Modifier.fillMaxWidth().padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text("Ningún libro coincide con estos filtros", color = p.secondary, fontFamily = Fonts.Inter)
        TextButton(onClick = { model.clearFilters() }) { Text("Quitar filtros") }
    }
}

@Composable
private fun EmptyLibrary(onLoad: () -> Unit) {
    val p = LocalPalette.current
    Column(Modifier.fillMaxSize().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Text("Tu biblioteca está vacía", fontFamily = Fonts.StixSemiBold, fontSize = 24.sp, color = p.text)
        Text(
            "Cargá PDFs, EPUBs o archivos .lecturas desde Archivos, o compartilos con «Lecturas» desde otra app.",
            color = p.secondary, fontFamily = Fonts.Inter, fontSize = 15.sp, modifier = Modifier.padding(top = 8.dp),
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
        androidx.compose.material3.Button(onClick = onLoad, modifier = Modifier.padding(top = 20.dp)) { Text("Cargar libros") }
    }
}

@Composable
private fun SearchResultsList(
    results: SearchResults?, query: String, chapters: Map<String, String>, known: List<Book>, onRead: (Book) -> Unit, onFicha: (Book) -> Unit,
    onHit: (TextHit) -> Unit, onBookSearch: (String) -> Unit, onNote: (String) -> Unit,
) {
    val p = LocalPalette.current
    val r = results ?: return
    var showAll by remember(query) { mutableStateOf(false) }
    // The keyboard never hides the last rows (the list ends above it).
    LazyColumn(Modifier.fillMaxSize().imePadding().testTag("search-results"), contentPadding = PaddingValues(16.dp, 8.dp, 16.dp, 24.dp)) {
        if (r.metadata.isEmpty() && r.text.isEmpty() && r.notes.isEmpty()) {
            item {
                Text("Sin resultados para «$query»", fontFamily = Fonts.InterSemiBold, fontSize = 16.sp, color = p.text, modifier = Modifier.padding(top = 12.dp))
                Text(
                    "Busca en título, autor, editorial, ISBN y en el texto de cada página. Todo en este dispositivo.",
                    fontSize = 13.sp, color = p.secondary, fontFamily = Fonts.Inter, modifier = Modifier.padding(top = 6.dp),
                )
            }
            return@LazyColumn
        }
        if (r.metadata.isNotEmpty()) {
            item { SectionHeader("Por título y autor", "${Format.number(r.metadata.size)} ${if (r.metadata.size == 1) "libro" else "libros"}") }
            items(r.metadata, key = { "m" + it.book.id }) { h ->
                Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).combinedClickable(onLongClickLabel = "Ficha", onLongClick = { onFicha(h.book) }, onClick = { onRead(h.book) }).padding(vertical = 6.dp)
                        .semantics(mergeDescendants = true) {},
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CoverImage(h.book, 36.dp, Modifier.size(36.dp, 54.dp), describe = false)
                    Column(Modifier.padding(start = 12.dp)) {
                        Text(h.book.title, fontFamily = Fonts.InterSemiBold, fontSize = 15.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(BookText.authorYear(h.book), fontSize = 13.sp, color = p.secondary, maxLines = 1, fontFamily = Fonts.Inter)
                    }
                }
            }
        }
        item { SectionHeader("Dentro de los libros", r.textHeader, Modifier.padding(top = 12.dp)) }
        // The first 4 text hits (at most 2 per book, round-robin), then «Ver las n páginas restantes» (D15).
        val (preview, more) = dev.lecturas.core.SearchPreview.rows(r.text, rows = 4, perBook = 2)
        val rows = if (showAll) r.text else preview
        itemsIndexed(rows, key = { _, h -> "t" + h.bookId + ":" + h.unit }) { i, h ->
            val where = h.pageLabel?.let { "p. $it" } ?: h.chapter?.let { ReaderFormat.chapterLabel(it).second } ?: chapters["${h.bookId}:${h.unit}"] ?: ""
            Column(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable { onHit(h) }.padding(vertical = 8.dp).testTag("hit")
                    .semantics(mergeDescendants = true) { contentDescription = "${h.title}, ${h.pageLabel?.let { "página $it" } ?: where}: ${h.text}" },
            ) {
                Row {
                    Text(h.title, fontFamily = Fonts.InterSemiBold, fontSize = 13.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f))
                    Text(where, fontSize = 12.sp, color = p.accentText, fontFamily = Fonts.InterMedium, maxLines = 1, modifier = Modifier.padding(start = 8.dp))
                }
                Text(snippet(h, p.text), fontFamily = Fonts.Stix, fontSize = 15.sp, color = p.text, maxLines = 3, modifier = Modifier.padding(top = 2.dp))
            }
            val n = more[h.bookId]
            val lastOfBook = rows.drop(i + 1).none { it.bookId == h.bookId }
            if (!showAll && n != null && lastOfBook) {
                TextButton(onClick = { onBookSearch(h.bookId) }, modifier = Modifier.testTag("more-in-book")) {
                    Text("${Format.number(n)} ${if (n == 1) "página más" else "páginas más"} en este libro", fontSize = 13.sp)
                }
            }
            HorizontalDivider(color = p.border)
        }
        if (!showAll && r.text.size > preview.size) {
            item {
                val remaining = maxOf(r.textPages, r.text.size) - preview.size
                androidx.compose.material3.OutlinedButton(onClick = { showAll = true }, modifier = Modifier.padding(top = 10.dp).testTag("ver-restantes")) {
                    Text("Ver las ${Format.number(remaining)} páginas restantes")
                }
            }
        }
        if (r.notes.isNotEmpty()) {
            item { SectionHeader("En tus notas", Format.number(r.notes.size), Modifier.padding(top = 16.dp)) }
            items(r.notes, key = { "n" + it.refId }) { n ->
                val b = known.firstOrNull { it.id == n.bookId }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable { onNote(n.bookId) }.padding(vertical = 6.dp)) {
                    Text(b?.title ?: "", fontFamily = Fonts.InterSemiBold, fontSize = 13.sp, color = p.text, maxLines = 1)
                    Text(n.text, fontSize = 14.sp, color = p.text, maxLines = 2, fontFamily = Fonts.Stix)
                }
            }
        }
    }
}

/** «POR TÍTULO, AUTOR Y ETIQUETAS · 3 libros». */
@Composable
private fun SectionHeader(title: String, trailing: String, modifier: Modifier = Modifier) {
    val p = LocalPalette.current
    Row(modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        SectionCaption(title, Modifier.semantics { heading() })
        Text(" · $trailing", fontSize = 12.sp, color = p.secondary, fontFamily = Fonts.Inter, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

private fun snippet(h: TextHit, color: Color): AnnotatedString = buildAnnotatedString {
    append(h.text)
    for (m in h.matches) {
        if (m.size < 2) continue
        val a = m[0].coerceIn(0, h.text.length)
        val b = m[1].coerceIn(a, h.text.length)
        addStyle(SpanStyle(fontWeight = FontWeight.Bold, background = Color(0x55F5D547), color = color), a, b)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ImportSheet(batch: ImportBatch, onCancel: () -> Unit, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    ModalBottomSheet(onDismissRequest = { if (!batch.running) onDismiss() }, containerColor = p.bar, modifier = Modifier.statusBarsPadding()) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 24.dp).windowInsetsPadding(WindowInsets.navigationBars)) {
            Text(
                if (batch.running) "Cargando ${batch.done + 1} de ${batch.rows.size}" else batch.header,
                fontFamily = Fonts.InterSemiBold, fontSize = 16.sp, color = p.text, modifier = Modifier.testTag("import-header"),
            )
            if (batch.running) LinearProgressIndicator(
                progress = { batch.done.toFloat() / batch.rows.size.coerceAtLeast(1) }, color = p.accent,
                modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
            )
            // The status may take two lines and up to 60 % of the row (review round 2: «Rechazado: …» was cut at 170 dp).
            LazyColumn(Modifier.fillMaxWidth().heightIn(max = 420.dp).testTag("import-rows")) {
                items(batch.rows) { r ->
                    BoxWithConstraints(Modifier.fillMaxWidth()) {
                    val statusMax = maxWidth * 0.6f
                    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(r.name, fontSize = 14.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                            fontFamily = Fonts.Inter)
                        Text(
                            r.label, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 8.dp).widthIn(max = statusMax),
                            color = when (r.status) {
                                ImportStatus.ADDED -> Color(0xFF2E7D4F)
                                ImportStatus.REJECTED, ImportStatus.FAILED -> Color(0xFFB3261E)
                                else -> p.secondary
                            },
                            fontFamily = Fonts.Inter, textAlign = androidx.compose.ui.text.style.TextAlign.End,
                        )
                    }
                    }
                }
            }
            Row(Modifier.fillMaxWidth().padding(top = 8.dp), horizontalArrangement = Arrangement.End) {
                if (batch.running) TextButton(onClick = onCancel) { Text("Cancelar") } else TextButton(onClick = onDismiss) { Text("Listo") }
            }
        }
    }
}

private class TopicDraft {
    val groups = mutableMapOf<String, String>()
    val names = androidx.compose.runtime.mutableStateMapOf<String, String>()
    val initial = mutableSetOf<String>()
    val proposals = mutableMapOf<Book, String>()
    val skipped = androidx.compose.runtime.mutableStateMapOf<String, Boolean>()
    val uncertain = mutableSetOf<String>()
    val expanded = androidx.compose.runtime.mutableStateMapOf<String, Boolean>()
}

@Composable
internal fun SubjectReview(model: LibraryModel, service: SemanticService?, close: () -> Unit) {
    var total by remember { mutableStateOf(0) }
    var phase by remember { mutableStateOf(0) }
    var progress by remember { mutableStateOf(0) }
    var done by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(0) }
    var recommended by remember { mutableStateOf(0) }
    var maximum by remember { mutableStateOf(0) }
    var failure by remember { mutableStateOf<String?>(null) }
    var corpus by remember { mutableStateOf<LibraryTopics.Corpus?>(null) }
    var books by remember { mutableStateOf(emptyList<Book>()) }
    var pools by remember { mutableStateOf(emptyList<TopicPool>()) }
    var poolIndex by remember { mutableStateOf(0) }
    val cache = remember { mutableMapOf<Pair<Int, Int>, TopicDraft>() }
    val choices = remember { androidx.compose.runtime.mutableStateMapOf<Int, Int>() }
    fun prefix(i: Int) = if (pools.size > 1) "type/${pools[i].type ?: "other"}/" else ""
    var count by remember { mutableStateOf(0) }
    var filter by remember { mutableStateOf("") }
    var draft by remember { mutableStateOf(TopicDraft()) }
    val groups = draft.groups
    val names = draft.names
    val proposals = draft.proposals
    val skipped = draft.skipped
    val initial = draft.initial
    fun choose(k: Int) {
        if (!done || k == (if (count == 0) recommended else count)) return
        val stored = cache[poolIndex to k]
        if (stored != null) choices[poolIndex] = k
        draft = stored ?: TopicDraft()
        done = stored != null
        phase = 1
        count = k
    }
    fun switchPool(i: Int) {
        if (!done || i == poolIndex) return
        val k = choices.getValue(i)
        draft = cache.getValue(i to k)
        count = k
        recommended = pools[i].recommended
        maximum = pools[i].maximum
        poolIndex = i
        filter = ""
    }
    LaunchedEffect(model, count, poolIndex) {
        if (done) return@LaunchedEffect
        try {
            if (corpus == null && maximum == 0) {
                val lib = withContext(Dispatchers.IO) { model.library }
                books = withContext(Dispatchers.IO) { lib.books() }
                total = books.size
                val samples = mutableMapOf<String, String>()
                val scanner = Indexer(lib, "android-${java.util.UUID.randomUUID()}", AndroidImages::recognize)
                var lastUpdate = android.os.SystemClock.elapsedRealtime()
                for ((index, book) in books.withIndex()) {
                    try {
                        val name = withContext(Dispatchers.IO) {
                            val id = book.id
                            val current = lib.requireBook(id)
                            if (current.textState in listOf(TextState.NONE, TextState.FAILED)) scanner.requeue(id)
                            if (current.textState != TextState.DONE) {
                                if (scanner.claim(id)) scanner.index(id, isCancelled = { !isActive })
                                else for (attempt in 1..20) {
                                    if (lib.requireBook(id).textState != TextState.INDEXING) break
                                    kotlinx.coroutines.delay(250)
                                }
                            }
                            val indexed = lib.requireBook(id)
                            check(indexed.textState == TextState.DONE || indexed.textState == TextState.NONE)
                            val text = lib.topicSample(indexed)
                            samples[book.sha256] = text
                            if (service == null) OfflineOrganization.subject(text) else null
                        }
                        if (name != null) proposals[book] = name
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (_: Exception) { failed++ }
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (now - lastUpdate >= 250 || index + 1 == total) {
                        progress = index + 1
                        lastUpdate = now
                    }
                }
                phase = 1
                if (service != null) {
                    withContext(Dispatchers.IO) { service.prepare(books.filter { it.sha256 in samples }.associate { it.sha256 to it.title }, samples) }
                    pools = TopicPool.plan(books.associate { it.sha256 to it.category.typeId }, dev.lecturas.core.Category.defaultId)
                    if (pools.isEmpty()) throw SemanticService.Failure("No hay documentos para analizar.")
                    recommended = pools.first().recommended
                    maximum = pools.first().maximum
                } else {
                    val data = withContext(Dispatchers.Default) { LibraryTopics.prepare(samples) { !isActive } }
                    corpus = data
                    recommended = data.recommended
                    maximum = data.maximum
                }
            }
            val targets = if (service != null && choices.isEmpty()) pools.indices else poolIndex..poolIndex
            for (i in targets) {
                val k = if (i != poolIndex) pools[i].recommended else if (count == 0) recommended else count
                val item = if (i == poolIndex) draft else TopicDraft()
                if (maximum >= 2) item.proposals.clear()
                val evidence = mutableMapOf<String, String>()
                val topics = if (service != null) {
                    val (assignments, uncertain) = withContext(Dispatchers.IO) { service.analyze(k, pools[i]) }
                    item.uncertain.addAll(uncertain)
                    assignments
                }
                else withContext(Dispatchers.Default) {
                    LibraryTopics.analyze(checkNotNull(corpus), k.takeIf { maximum >= 2 }, evidence, item.uncertain) { !isActive }
                }
                val saved = model.topicNames
                phase = 2
                val suggested = localTopicNames(evidence, saved)
                val canonical = mutableMapOf<String, String>()
                for (book in books) {
                    topics[book.sha256]?.let { item.proposals[book] = it }
                    val term = item.proposals[book] ?: continue
                    val name = saved[prefix(i) + term] ?: suggested[term] ?: term
                    val group = canonical.getOrPut(dev.lecturas.core.TextKey.key(name)) { name }
                    item.groups[term] = group
                    item.names[group] = group
                    if (book.sha256 in item.uncertain) {
                        item.skipped[book.id] = true
                    } else if (group == model.state.value.subjects[book.sha256]) {
                        item.skipped[book.id] = true
                        item.initial.add(book.id)
                    }
                }
                cache[i to k] = item
                choices[i] = k
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            if (service != null) {
                failure = (e as? SemanticService.Failure)?.message ?: "No se pudo completar el análisis. Probá más tarde o usá el modo sin conexión."
                return@LaunchedEffect
            }
            failed++
        }
        done = true
    }
    val selected = mutableMapOf<String, String>()
    val aliases = mutableMapOf<String, String>()
    if (done) for ((i, k) in choices) {
        val item = cache.getValue(i to k)
        for ((book, term) in item.proposals) {
            val name = item.names[item.groups[term]]
            if (book.id in item.skipped || name.isNullOrBlank()) continue
            selected[book.sha256] = prefix(i) + term
            aliases[prefix(i) + term] = name
        }
    }
    AlertDialog(onDismissRequest = {},
        properties = androidx.compose.ui.window.DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false),
        title = { Text(if (done) "Revisar categorías" else "Organizando tu biblioteca") },
        text = {
            Column {
                if (failure != null) Text(failure.orEmpty())
                else if (!done) IndexProgressPanel(progress, total, phase, service != null)
                else {
                    val currentBooks = if (pools.size > 1) books.filter { it.sha256 in pools[poolIndex].ids } else books
                    if (pools.size > 1) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        pools.forEachIndexed { i, pool ->
                            val label = books.firstOrNull { it.category.typeId == pool.type }?.category?.typeName ?: "Otros tipos"
                            LChip("$label · ${pool.ids.size}", i == poolIndex, { switchPool(i) })
                        }
                    }
                    if (maximum >= 2) {
                        Text("Cantidad de grupos")
                        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            val active = if (count == 0) recommended else count
                            LChip("Auto · ${recommended}", active == recommended, { choose(recommended) })
                            val options = (listOf(4, 8, 10, 16) + (2..maximum)).distinct()
                            for (k in options.filter { it <= maximum && it != recommended }) {
                                LChip("$k", active == k, { choose(k) })
                            }
                        }
                    }
                    if (pools.size <= 1 || pools[poolIndex].type == null) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        LChip("Todos", filter.isEmpty(), { filter = "" })
                        for (type in currentBooks.map { it.category.typeName }.distinct().sorted()) {
                            LChip(type, filter == type, { filter = type })
                        }
                    }
                    Text("${names.values.filter { it.isNotBlank() }.distinct().size} categorías · ${draft.uncertain.size} por revisar · $failed pendientes")
                    Text(if (pools.size > 1) "Cada tipo con 12 o más documentos tiene grupos propios. Aplicar guarda los marcados de todas las pestañas." else "El filtro solo cambia la vista. Aplicar guarda todos los marcados.", fontSize = 12.sp)
                    val byTopic = currentBooks.groupBy { book -> proposals[book]?.let { groups[it] }.orEmpty() }
                    val visible = byTopic.mapValues { (_, list) -> list.filter { filter.isEmpty() || it.category.typeName == filter } }
                        .filterValues { it.isNotEmpty() }.toSortedMap()
                    val collapse = visible.keys.all { draft.expanded[it] == true }
                    TextButton(onClick = { visible.keys.forEach { draft.expanded[it] = !collapse } }) {
                        Text(if (collapse) "Contraer todo" else "Desplegar todo")
                    }
                    LazyColumn(Modifier.heightIn(max = 350.dp)) {
                        for ((group, members) in visible) {
                            val open = draft.expanded[group] == true
                            item(key = "topic:$group") {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    TextButton(onClick = { draft.expanded[group] = !open }) {
                                        Text((if (open) "▾ " else "▸ ") + members.size)
                                    }
                                    if (group.isEmpty()) Text("Sin propuesta")
                                    else androidx.compose.material3.OutlinedTextField(
                                        value = names[group].orEmpty(), singleLine = true,
                                        label = { Text("Nombre de la categoría") },
                                        onValueChange = { value ->
                                            names[group] = value.take(80)
                                            byTopic[group].orEmpty().forEach { if (initial.remove(it.id)) skipped.remove(it.id) }
                                        })
                                }
                                if (open) Text(groups.filterValues { it == group }.keys.sorted().joinToString(" · "))
                            }
                            if (open) items(members.sortedBy { it.title }, key = { it.id }) { book ->
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    if (group.isNotEmpty()) androidx.compose.material3.Checkbox(book.id !in skipped, { enabled ->
                                        initial.remove(book.id)
                                        if (enabled) skipped.remove(book.id) else skipped[book.id] = true
                                    })
                                    Column {
                                        Text(book.title)
                                        Text(book.category.typeLabel + if (book.sha256 in draft.uncertain) " · Revisar" else "", fontSize = 12.sp)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            if (done) TextButton(enabled = selected.isNotEmpty(), onClick = {
                model.applySubjects(selected, aliases)
                close()
            }) { Text("Aplicar (${selected.size})") }
        }, dismissButton = { TextButton(onClick = close) { Text("Cancelar") } })
}

private suspend fun localTopicNames(evidence: Map<String, String>, saved: Map<String, String>): Map<String, String> {
    val client = runCatching { com.google.mlkit.genai.prompt.Generation.getClient() }.getOrNull()
    try {
        val ready = client != null && try {
            client.checkStatus() == com.google.mlkit.genai.common.FeatureStatus.AVAILABLE
        } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { false }
        return dev.lecturas.core.TopicNaming.suggest(evidence, saved) { prompt ->
            if (!ready || client == null) null else try {
                client.generateContent(prompt).candidates.firstOrNull()?.text
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
        }
    } finally {
        client?.close()
    }
}

@Composable
private fun IndexProgressPanel(completed: Int, total: Int, phase: Int, online: Boolean) {
    val p = LocalPalette.current
    val fraction by androidx.compose.animation.core.animateFloatAsState(
        targetValue = completed.toFloat() / total.coerceAtLeast(1),
        animationSpec = androidx.compose.animation.core.tween(240, easing = androidx.compose.animation.core.LinearEasing),
        label = "Progreso de indexación",
    )
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(if (online) "OCR local y análisis en línea" else "Todo se procesa en este dispositivo", color = p.secondary)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("Documentos", Modifier.weight(1f))
            Text("$completed de $total", style = androidx.compose.ui.text.TextStyle(fontFeatureSettings = "tnum"))
        }
        LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth(), color = p.accent)
        listOf("Leer texto y escaneos", "Agrupar por tema", "Nombrar y unificar categorías").forEachIndexed { index, title ->
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Box(Modifier.size(32.dp).background(p.accent.copy(alpha = if (index <= phase) 0.14f else 0.05f),
                    androidx.compose.foundation.shape.CircleShape), contentAlignment = Alignment.Center) {
                    if (index == phase) androidx.compose.material3.CircularProgressIndicator(
                        modifier = Modifier.size(18.dp), color = p.accent, strokeWidth = 2.dp)
                    else Text(if (index < phase) "✓" else "${index + 1}", color = p.secondary)
                }
                Text(title, color = if (index == phase) p.accentText else p.secondary)
            }
        }
    }
}
