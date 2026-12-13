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
import dev.lecturas.core.BookSort
import dev.lecturas.core.Format
import dev.lecturas.core.ImportStatus
import dev.lecturas.core.LengthBucket
import dev.lecturas.core.Locator
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.SearchResults
import dev.lecturas.core.TextHit

/** Where the reader should open: the stored position, or a page / spine item asked for (search hit, «p. N»). */
data class OpenRequest(val bookId: String, val locator: Locator? = null, val query: String? = null)

/**
 * The library (docs/SPEC.md «Library UI», mockup Android): top bar with search, «Seguir leyendo», the chip row
 * (categories with counts, Guías, length, tags, sort), the Focus carousel or the grid, the «Cargar» FAB. Search shows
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

    Scaffold(
        containerColor = p.ground,
        snackbarHost = { SnackbarHost(snackbar) },
        floatingActionButton = {
            // Hidden while searching: the keyboard would cover it, and loading is not what the search is for.
            // Hidden too while a sheet is up (review round 2: it showed above the import sheet's scrim).
            if (!searching && batch == null && ficha == null && !settings) FloatingActionButton(
                onClick = launchPicker, containerColor = p.accent, contentColor = Color.White, shape = RoundedCornerShape(18.dp),
                modifier = Modifier.size(58.dp).semantics { contentDescription = "Cargar libros" }.testTag("cargar"),
            ) { Icon(Icons.Default.Add, null) }
        },
        topBar = {
            TopBar(state.total, query, searching, onSearch = { searching = it; if (!it) model.setQuery("") }, onQuery = model::setQuery,
                view = state.view, onView = model::setView, onSettings = { settings = true }, onLoad = launchPicker)
        },
    ) { pad ->
        BoxWithConstraints(Modifier.fillMaxSize().padding(pad)) {
            val wide = maxWidth >= 600.dp
            when {
                searching && query.isNotBlank() -> SearchResultsList(results, query, chapters, state.books + state.continueReading, onRead = { onOpen(OpenRequest(it.id)) }, onFicha = { ficha = it.id },
                    onHit = { h -> onOpen(OpenRequest(h.bookId, h.page?.let { Locator.Pdf(it, null) } ?: Locator.Epub(h.unit, emptyList(), 0, 0.0), query)) },
                    onBookSearch = { id -> onOpen(OpenRequest(id, null, query)) }, onNote = { id -> onOpen(OpenRequest(id)) })
                !state.loaded -> Unit
                state.total == 0 -> EmptyLibrary(launchPicker)
                else -> LibraryContent(model, state, wide, onFicha = { ficha = it.id }, onRead = { onOpen(OpenRequest(it.id)) })
            }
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
    view: LibraryView, onView: (LibraryView) -> Unit, onSettings: () -> Unit, onLoad: () -> Unit,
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
                    Text("${Format.number(total)} ${if (total == 1) "libro" else "libros"}", color = p.secondary, fontSize = 13.sp, fontFamily = Fonts.Inter)
                    Spacer(Modifier.weight(1f))
                    IconButton(onClick = { onSearch(true) }, Modifier.testTag("buscar")) { Icon(Icons.Default.Search, "Buscar") }
                    IconButton(onClick = { onView(if (view == LibraryView.FOCUS) LibraryView.GRID else LibraryView.FOCUS) }) {
                        if (view == LibraryView.FOCUS) Icon(Icons.Default.GridView, "Ver en cuadrícula") else Icon(Icons.Default.ViewCarousel, "Ver en Focus")
                    }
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
            if (query.isEmpty()) Text("Título, autor, etiqueta o texto", color = p.secondary, fontSize = 15.sp, fontFamily = Fonts.Inter)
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
private fun LibraryContent(model: LibraryModel, state: LibraryState, wide: Boolean, onFicha: (Book) -> Unit, onRead: (Book) -> Unit) {
    val p = LocalPalette.current
    val header: @Composable () -> Unit = {
        Column {
            if (state.continueReading.isNotEmpty() && state.filter.isEmpty) ContinueReading(state.continueReading, onRead)
            ChipRow(model, state)
        }
    }
    if (state.view == LibraryView.FOCUS) {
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
    val guides = LibraryModel.guideIds(state.categories)
    var tagsOpen by remember { mutableStateOf(false) }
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
        for (c in state.categories) {
            if (c.category.id in guides) continue
            if (c.books == 0 && c.category.id !in f.categoryIds) continue
            LChip("${c.category.name} ${c.books}", c.category.id in f.categoryIds, { model.toggleCategories(setOf(c.category.id)) },
                description = "${c.category.name}, ${c.books} ${if (c.books == 1) "libro" else "libros"}")
        }
        val guideCount = state.categories.filter { it.category.id in guides }.sumOf { it.books }
        if (guideCount > 0) LChip("Guías $guideCount", guides.isNotEmpty() && f.categoryIds.containsAll(guides), { model.toggleCategories(guides) })
        Box(Modifier.width(1.dp).height(22.dp).background(p.border))
        for (l in LengthBucket.entries) {
            LChip(if (l in f.lengths) l.selectedLabel else l.label, l in f.lengths, { model.toggleLength(l) })
        }
        // «Etiquetas ▾»: the chosen tags by name («Juegos de Rol, D&D 5e ▾»); the sheet searches 1 000+ tags lazily.
        if (state.tags.isNotEmpty() || f.tags.isNotEmpty()) {
            val label = if (f.tags.isEmpty()) "Etiquetas ▾" else ReaderFormat.ellipsize(f.tags.joinToString(", "), 32) + " ▾"
            LChip(label, f.tags.isNotEmpty(), { tagsOpen = true }, description = if (f.tags.isEmpty()) "Etiquetas" else "Etiquetas: ${f.tags.joinToString(", ")}")
        }
        if (tagsOpen) TagFilterSheet(state, onToggle = model::toggleTag, onClear = { f.tags.forEach(model::toggleTag) }, onDismiss = { tagsOpen = false })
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

/**
 * The tag filter (docs/SPEC.md «Library UI» «Etiquetas ▾»): a search field and a lazy list with counts, the chosen tags
 * first, then by count; multi-select (a book must carry every chosen tag).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TagFilterSheet(state: LibraryState, onToggle: (String) -> Unit, onClear: () -> Unit, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    var q by remember { mutableStateOf("") }
    val chosen = state.filter.tags.map { dev.lecturas.core.TagRules.key(it) }.toSet()
    val key = dev.lecturas.core.TagRules.key(q)
    val rows = remember(state.tags, q, chosen) {
        state.tags.filter { key.isEmpty() || dev.lecturas.core.TagRules.key(it.tag.name).contains(key) }
            .sortedWith(
                compareByDescending<dev.lecturas.core.TagCount> { dev.lecturas.core.TagRules.key(it.tag.name) in chosen }
                    .thenByDescending { key.isNotEmpty() && dev.lecturas.core.TagRules.key(it.tag.name).startsWith(key) }
                    .thenByDescending { it.books }.thenBy { dev.lecturas.core.TagRules.key(it.tag.name) },
            )
    }
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = p.bar, modifier = Modifier.statusBarsPadding().testTag("tag-sheet")) {
        Column(Modifier.padding(horizontal = 16.dp).fillMaxHeight(0.8f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Etiquetas", fontFamily = Fonts.InterSemiBold, fontSize = 17.sp, color = p.text, modifier = Modifier.weight(1f))
                if (chosen.isNotEmpty()) TextButton(onClick = onClear) { Text("Quitar (${chosen.size})") }
            }
            Row(
                Modifier.fillMaxWidth().padding(vertical = 8.dp).height(44.dp).background(p.chip, RoundedCornerShape(12.dp)).padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Default.Search, null, tint = p.secondary, modifier = Modifier.size(20.dp))
                Box(Modifier.weight(1f).padding(start = 8.dp)) {
                    if (q.isEmpty()) Text("Buscar etiquetas", color = p.secondary, fontSize = 15.sp, fontFamily = Fonts.Inter)
                    BasicTextField(q, { q = it }, singleLine = true, textStyle = TextStyle(color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter),
                        cursorBrush = androidx.compose.ui.graphics.SolidColor(p.accent),
                        modifier = Modifier.fillMaxWidth().testTag("tag-search").semantics { contentDescription = "Buscar etiquetas" })
                }
            }
            if (rows.isEmpty()) Text(if (state.tags.isEmpty()) "Todavía no hay etiquetas" else "Ninguna etiqueta contiene «$q»",
                color = p.secondary, fontFamily = Fonts.Inter, modifier = Modifier.padding(vertical = 16.dp))
            LazyColumn(Modifier.fillMaxWidth().weight(1f).imePadding()) {
                items(rows, key = { it.tag.id }) { t ->
                    val on = dev.lecturas.core.TagRules.key(t.tag.name) in chosen
                    Row(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(if (on) p.accentSoft else Color.Transparent)
                            .clickable { onToggle(t.tag.name) }.padding(horizontal = 12.dp, vertical = 12.dp).testTag("tag-row")
                            .semantics(mergeDescendants = true) { selected = on },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(t.tag.name, fontSize = 15.sp, color = if (on) p.accentText else p.text, fontFamily = Fonts.Inter, modifier = Modifier.weight(1f),
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(Format.number(t.books), fontSize = 13.sp, color = p.secondary, fontFamily = Fonts.Inter)
                        if (on) Text("  ✓", color = p.accentText, fontFamily = Fonts.InterSemiBold)
                    }
                }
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
                    "Busca en título, autor, etiquetas, editorial, ISBN y en el texto de cada página. Todo en este dispositivo.",
                    fontSize = 13.sp, color = p.secondary, fontFamily = Fonts.Inter, modifier = Modifier.padding(top = 6.dp),
                )
            }
            return@LazyColumn
        }
        if (r.metadata.isNotEmpty()) {
            item { SectionHeader("Por título, autor y etiquetas", "${Format.number(r.metadata.size)} ${if (r.metadata.size == 1) "libro" else "libros"}") }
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
