package dev.lecturas.app

import androidx.activity.compose.BackHandler

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Redo
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Fullscreen
import androidx.compose.material.icons.filled.FullscreenExit
import androidx.compose.material.icons.filled.AutoFixNormal
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.BorderColor
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Draw
import androidx.compose.material.icons.filled.EditNote
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PanTool
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Send
import androidx.compose.material.icons.filled.StickyNote2
import androidx.compose.material.icons.filled.Toc
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Surface
import androidx.compose.material3.ScrollableTabRow
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.systemBars
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.collectAsState
import kotlinx.coroutines.launch
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import kotlin.math.roundToInt
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import dev.lecturas.core.AnnotationColor
import dev.lecturas.core.BookOutline
import dev.lecturas.core.Format
import dev.lecturas.core.HighlightAnchor
import dev.lecturas.core.LibretaPackages
import dev.lecturas.core.Locator
import dev.lecturas.core.OutlineEntry
import dev.lecturas.core.OutlineTarget
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.displayName
import dev.lecturas.core.highlightHex
import dev.lecturas.core.stickyNoteHex

/**
 * The reader (docs/SPEC.md «Reader», mockups Android Reader / ReaderCalco): top bar 56 dp, tool row 52 dp, the page
 * area, the scrubber 48 dp; the Índice / Marcadores / Resaltados / Notas panel; search in the book as a top sheet;
 * the notes sheet beside the book (large screens) or below it (phones), or over the page as a calco.
 */
@Composable
fun ReaderScreen(bookId: String, start: Locator?, query: String?, onClose: () -> Unit, onStartUsed: () -> Unit) {
    val context = LocalContext.current
    val p = LocalPalette.current
    val model = remember(bookId) { ReaderModel(context, bookId, start) }
    val notes = remember(bookId) { NotesModel(model) }
    DisposableEffect(model) { onDispose { notes.close(); model.close() } }
    LaunchedEffect(Unit) {
        onStartUsed()
        // From a library text hit: the reader shows the hit's page with the phrase marked; the search sheet stays
        // collapsed, without the keyboard, until the user asks for it.
        if (!query.isNullOrBlank()) { model.searchQuiet = true; model.search(query) }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val obs = LifecycleEventObserver { _, e ->
            if (e == Lifecycle.Event.ON_PAUSE) { model.flushProgress(); notes.flush() }
            // Back from Libreta (or anywhere): the send state may have changed.
            if (e == Lifecycle.Event.ON_RESUME) notes.refreshSendState()
        }
        lifecycle.addObserver(obs)
        onDispose { lifecycle.removeObserver(obs) }
    }
    val changes by LecturasApp.changes.collectAsState()
    LaunchedEffect(changes) { notes.refreshSendState() }
    val uiScope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    LaunchedEffect(model.message) { model.message?.let { snackbar.showSnackbar(it); model.message = null } }
    LaunchedEffect(model.undoBanner) {
        val b = model.undoBanner ?: return@LaunchedEffect
        model.undoBanner = null
        if (snackbar.showSnackbar(b, "Deshacer", duration = SnackbarDuration.Short) == SnackbarResult.ActionPerformed) model.undo()
    }
    val send = rememberLibretaSend { model.message = it }

    var panel by rememberSaveable { mutableStateOf<Int?>(null) }
    var searchOpen by rememberSaveable { mutableStateOf(!query.isNullOrBlank()) }
    var searchCollapsed by rememberSaveable { mutableStateOf(!query.isNullOrBlank()) }
    var more by remember { mutableStateOf(false) }
    var textSettings by remember { mutableStateOf(false) }
    var goToOpen by remember { mutableStateOf(false) }
    // Close transient reader UI before the activity handles Back and leaves the book.
    BackHandler(enabled = searchOpen || panel != null || notes.open) {
        when {
            searchOpen -> {
                searchOpen = false
                searchCollapsed = false
                model.clearSearch()
            }
            panel != null -> panel = null
            notes.expanded -> notes.expanded = false
            notes.open -> notes.toggle()
        }
    }
    val scrub = remember { ScrubDrag() }
    var externalLink by remember { mutableStateOf<String?>(null) }
    model.onExternalLink = { externalLink = it }
    // «Enviar página actual»: the PDF page, or the EPUB screen page as a picture (D41).
    val sendPage: () -> Unit = {
        if (model.isPdf) send(model.book, LibretaPackages.Scope.PdfPage(model.page))
        else uiScope.launch {
            val img = model.epubPageImage()
            if (img == null) model.message = "No se pudo tomar la imagen de la página" else send(model.book, img)
        }
    }

    Box(Modifier.fillMaxSize().background(if (p.dark) Color(0xFF2A2927) else Color(0xFFD9D5CD))) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val wide = maxWidth >= 840.dp || (maxWidth >= 600.dp && maxWidth > maxHeight)
            val compact = maxWidth < 600.dp
            val fullWidth = maxWidth
            val fullHeight = maxHeight
            // A short screen (a phone in landscape): the notes panel would get only its header and footer beside the
            // book; the bars hide while it is open and the panel folds into one tool row and one footer (review round 2).
            val shortHeight = maxHeight < 480.dp
            val densePanel = notes.open && !notes.calco && shortHeight
            val chrome = model.chrome && !notes.expanded
            // On a short screen the bars float over the page instead of taking its height (review round 3: in a phone's
            // landscape they took 57 % of it): the page keeps its size whether they show or not.
            val overlayChrome = shortHeight && !densePanel
            val safe = WindowInsets.systemBars.union(WindowInsets.displayCutout)
            // Without the bars (or under floating ones) the page stays clear of the status and navigation bars.
            Column(Modifier.fillMaxSize().then(if (!chrome || overlayChrome) Modifier.windowInsetsPadding(safe) else Modifier)) {
                if (!overlayChrome) AnimatedVisibility(chrome, enter = slideInVertically { -it }, exit = slideOutVertically { -it }) {
                    Column {
                        TopBar(model, onClose, compact = compact, onIndex = { panel = if (panel == null) 0 else null },
                            onSearch = { searchOpen = !searchOpen; searchCollapsed = false },
                            onSendPage = sendPage, onNotes = { notes.toggle() }, onMore = { more = true }, notesOpen = notes.open,
                            onGoTo = { goToOpen = true })
                        if (notes.open && notes.calco) CalcoToolRow(notes) else ToolRow(model)
                    }
                }
                Row(Modifier.weight(1f).fillMaxWidth()) {
                    if (panel != null && wide && !notes.expanded) {
                        SidePanel(model, notes, panel ?: 0, { panel = it }, Modifier.width(300.dp).fillMaxHeight(), onClose = { panel = null }, onSend = send)
                    }
                    val sheetBeside = notes.open && !notes.calco && (wide || shortHeight || (fullWidth >= 700.dp && panel == null))
                    val sheetBelow = notes.open && !notes.calco && !sheetBeside
                    if (!notes.expanded || sheetBelow) BoxWithConstraints(Modifier.weight(1f).fillMaxHeight()) {
                        // The sheet below the book never takes the book's whole height: its share is of this area (not
                        // of the screen) and the book keeps at least a third of it (review round 3: after a resize from a
                        // tablet to a phone the page was left 0 px tall under the sheet).
                        val sheetHeight = (fullHeight * notes.heightFraction).coerceAtMost(maxHeight - minOf(220.dp, maxHeight / 3)).coerceAtLeast(0.dp)
                        Column(Modifier.fillMaxSize()) {
                            if (!notes.expanded) Box(Modifier.weight(1f).fillMaxWidth().clipToBounds().testTag("page-area")) {
                                if (model.isPdf) PdfPageArea(model) else EpubPageArea(model)
                                if (notes.open && notes.calco) CalcoOverlay(notes, Modifier.fillMaxSize())
                                model.backLabel?.let { label -> BackPill(label, Modifier.align(Alignment.BottomCenter).padding(bottom = if (overlayChrome && chrome) 60.dp else 12.dp)) { model.goBack() } }
                            }
                            androidx.compose.animation.AnimatedVisibility(visible = sheetBelow) {
                                NotesPanel(notes, send, if (notes.expanded) Modifier.fillMaxSize() else Modifier.fillMaxWidth().height(sheetHeight), compact = true)
                            }
                        }
                    }
                    androidx.compose.animation.AnimatedVisibility(visible = sheetBeside,
                        enter = androidx.compose.animation.expandHorizontally(expandFrom = Alignment.End),
                        exit = androidx.compose.animation.shrinkHorizontally(shrinkTowards = Alignment.End)) {
                        NotesPanel(notes, send, if (notes.expanded) Modifier.fillMaxSize() else Modifier.width((fullWidth * notes.widthFraction).coerceAtLeast(320.dp).coerceAtMost(fullWidth * 0.62f)).fillMaxHeight(),
                        compact = false, dense = densePanel)
                    }
                }
                if (!overlayChrome) AnimatedVisibility(chrome, enter = slideInVertically { it }, exit = slideOutVertically { it }) { Scrubber(model, scrub, onGoTo = { goToOpen = true }) }
            }
            if (overlayChrome) {
                AnimatedVisibility(chrome, Modifier.align(Alignment.TopStart).fillMaxWidth(), enter = slideInVertically { -it }, exit = slideOutVertically { -it }) {
                    Column(Modifier.testTag("chrome-top")) {
                        TopBar(model, onClose, compact = compact, onIndex = { panel = if (panel == null) 0 else null },
                            onSearch = { searchOpen = !searchOpen; searchCollapsed = false },
                            onSendPage = sendPage, onNotes = { notes.toggle() }, onMore = { more = true }, notesOpen = notes.open,
                            onGoTo = { goToOpen = true })
                        if (notes.open && notes.calco) CalcoToolRow(notes) else ToolRow(model)
                    }
                }
                AnimatedVisibility(chrome, Modifier.align(Alignment.BottomStart).fillMaxWidth(), enter = slideInVertically { it }, exit = slideOutVertically { it }) {
                    Scrubber(model, scrub, onGoTo = { goToOpen = true })
                }
            }
            // Above the scrubber (48 dp + the navigation bar), never clipped by it.
            if (scrub.value != null && chrome) ScrubBubble(model, scrub, Modifier.align(Alignment.BottomStart).fillMaxWidth().navigationBarsPadding().padding(bottom = 56.dp))
            if (panel != null && !wide) {
                Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.3f)).clickable(onClickLabel = "Cerrar el panel") { panel = null }.semantics { contentDescription = "Cerrar el panel" })
                SidePanel(model, notes, panel ?: 0, { panel = it }, Modifier.width(320.dp).fillMaxHeight().statusBarsPadding(), onClose = { panel = null }, onSend = send,
                    afterJump = { panel = null })
            }
            if (searchOpen) SearchSheet(model, collapsed = searchCollapsed, onExpand = { searchCollapsed = false },
                onClose = { searchOpen = false; searchCollapsed = false; model.clearSearch() })
            Box(Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(top = 56.dp, end = 8.dp)) {
                DropdownMenu(more, { more = false }) {
                    if (compact) {
                        DropdownMenuItem(text = { Text("Buscar en el libro") }, onClick = { more = false; searchOpen = true; searchCollapsed = false },
                            modifier = Modifier.testTag("buscar-en-libro"))
                        DropdownMenuItem(
                            text = { Text(if (model.bookmarked) "Quitar marcador" else "Marcar página") },
                            onClick = { more = false; model.toggleBookmark() }, modifier = Modifier.testTag("marcar"),
                        )
                        DropdownMenuItem(text = { Text("Enviar página actual a Libreta") }, onClick = { more = false; sendPage() },
                            modifier = Modifier.testTag("enviar-pagina"))
                        HorizontalDivider()
                    }
                    if (!model.isPdf) DropdownMenuItem(text = { Text("Aa · Texto…") }, onClick = { more = false; textSettings = true })
                    DropdownMenuItem(text = { Text("Ir a la página…") }, onClick = { more = false; goToOpen = true }, modifier = Modifier.testTag("ir-a-pagina"))
                    if (model.isPdf) DropdownMenuItem(
                        text = { Text(if (model.continuous) "✓ Scroll continuo" else "Scroll continuo") },
                        onClick = { more = false; model.changeContinuous(!model.continuous) },
                    )
                    if (model.isPdf && p.dark) DropdownMenuItem(
                        text = { Text(if (model.darkPages) "✓ Página oscura" else "Página oscura") },
                        onClick = { more = false; model.changeDarkPages(!model.darkPages) },
                    )
                    DropdownMenuItem(
                        text = { Text(if (model.finished) "Marcar como no terminado" else "Marcar como terminado") },
                        onClick = { more = false; model.setFinished(!model.finished) }, modifier = Modifier.testTag("terminado"),
                    )
                    HorizontalDivider()
                    DropdownMenuItem(text = { Text("Enviar notas a Libreta") }, onClick = { more = false; send(model.book, LibretaPackages.Scope.Changed) })
                    DropdownMenuItem(text = { Text("Exportar .lecturas…") }, onClick = { more = false; Exports.shareLecturas(context, model.book) { model.message = it } })
                    if (model.isPdf) DropdownMenuItem(text = { Text("Exportar PDF con anotaciones…") }, onClick = { more = false; Exports.shareAnnotatedPdf(context, model.book) { model.message = it } })
                    DropdownMenuItem(text = { Text("Notas como PDF…") }, onClick = {
                        more = false
                        Exports.sharePdf(context, model.book, { model.message = it }) { NotesPdf.sheets(context, model.lib, model.book) }
                    })
                }
            }
        }
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 56.dp))
    }

    model.openSticky?.let { id -> StickyCard(model, notes, id) }
    model.openHighlight?.let { id -> HighlightMenu(model, id) }
    if (textSettings) EpubTextSettings(onDismiss = { textSettings = false })
    if (goToOpen) GoToPageDialog(model) { goToOpen = false }
    externalLink?.let { url -> ExternalLinkDialog(url) { externalLink = null } }
}

/** «‹ Volver a p. 132» (D21): above the scrubber after a jump. */
@Composable
private fun BackPill(label: String, modifier: Modifier, onClick: () -> Unit) {
    val p = LocalPalette.current
    Surface(onClick = onClick, shape = RoundedCornerShape(18.dp), color = p.bar, shadowElevation = 4.dp, modifier = modifier.testTag("volver-pill")) {
        Text("‹ $label", color = p.accentText, fontFamily = Fonts.InterMedium, fontSize = 14.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp))
    }
}

/**
 * «Ir a la página…» (D21): a label («xii», «47»), «#59» for the physical page, or a number; EPUB a percentage. The field
 * has the focus, a number keyboard when the book's labels are all numbers (EPUB: always), and the keyboard's action
 * goes (review round 3).
 */
@Composable
private fun GoToPageDialog(model: ReaderModel, onDismiss: () -> Unit) {
    var v by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    val n = model.book.pageCount
    val numeric = !model.isPdf || BookText.labelsAreNumbers(model.book.pageLabels)
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
    var fieldFocused by remember { mutableStateOf(false) }
    // The dialog's window comes up after the first frame: retry until the field takes the focus (and the keyboard).
    LaunchedEffect(Unit) {
        repeat(20) {
            kotlinx.coroutines.delay(50)
            if (fieldFocused) return@LaunchedEffect
            runCatching { focus.requestFocus() }
        }
    }
    val go = {
        if (model.goToInput(v)) onDismiss() else error = if (model.isPdf) "No hay una página «$v»" else "Escribí un porcentaje entre 0 y 100"
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Ir a la página") },
        text = {
            Column {
                OutlinedTextField(
                    v, { v = it; error = null }, singleLine = true, isError = error != null,
                    label = { Text(if (model.isPdf) "Página (${ReaderFormat.pageLabel(1, model.book.pageLabels).removePrefix("p. ")}–${Format.number(n)})" else "Porcentaje (0–100 %)") },
                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                        keyboardType = if (numeric) androidx.compose.ui.text.input.KeyboardType.Number else androidx.compose.ui.text.input.KeyboardType.Text,
                        imeAction = androidx.compose.ui.text.input.ImeAction.Go,
                    ),
                    keyboardActions = androidx.compose.foundation.text.KeyboardActions(onGo = { go() }),
                    modifier = Modifier.focusRequester(focus).onFocusChanged { fieldFocused = it.isFocused }.testTag("ir-a-campo"),
                )
                error?.let { Text(it, color = Color(0xFFB3261E), fontSize = 12.sp, modifier = Modifier.padding(top = 4.dp)) }
            }
        },
        confirmButton = { TextButton(onClick = { go() }, modifier = Modifier.testTag("ir-a-ir")) { Text("Ir") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancelar") } },
    )
}

/** An external link of the book: shown, never opened (no network). */
@Composable
private fun ExternalLinkDialog(url: String, onDismiss: () -> Unit) {
    val context = LocalContext.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Enlace externo") },
        text = { Text(url, fontFamily = Fonts.Inter, modifier = Modifier.testTag("link-url")) },
        confirmButton = {
            TextButton(onClick = {
                context.getSystemService(android.content.ClipboardManager::class.java)?.setPrimaryClip(android.content.ClipData.newPlainText("Enlace", url))
                onDismiss()
            }) { Text("Copiar enlace") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cerrar") } },
    )
}

// MARK: Top bar and tool row

@Composable
private fun TopBar(
    model: ReaderModel, onClose: () -> Unit, compact: Boolean, onIndex: () -> Unit, onSearch: () -> Unit, onSendPage: () -> Unit, onNotes: () -> Unit,
    onMore: () -> Unit, notesOpen: Boolean, onGoTo: () -> Unit,
) {
    val p = LocalPalette.current
    Surface(color = p.bar) {
        Row(Modifier.statusBarsPadding().fillMaxWidth().height(56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose, modifier = Modifier.testTag("volver")) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Volver a la biblioteca") }
            // Title over «p. 132 de 412» (a tap: «Ir a la página…», D21).
            Column(Modifier.weight(1f).clip(RoundedCornerShape(8.dp)).clickable(onClickLabel = "Ir a la página") { onGoTo() }.padding(horizontal = 4.dp)) {
                Text(model.book.title, fontFamily = Fonts.InterSemiBold, fontSize = 15.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(model.positionLabel, fontSize = 12.sp, color = p.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis, fontFamily = Fonts.Inter,
                    modifier = Modifier.testTag("position-label"))
            }
            IconButton(onClick = onIndex) { Icon(Icons.Default.Toc, "Índice") }
            // Compact widths (D23): Buscar, Marcar página and Enviar página live in «⋯»; the ribbon stays on the page.
            if (!compact) {
                IconButton(onClick = onSearch, modifier = Modifier.testTag("buscar-en-libro")) { Icon(Icons.Default.Search, "Buscar en el libro") }
                IconButton(onClick = { model.toggleBookmark() }, modifier = Modifier.testTag("marcar")) {
                    if (model.bookmarked) Icon(Icons.Default.Bookmark, "Quitar marcador", tint = p.accent) else Icon(Icons.Default.BookmarkBorder, "Marcar página")
                }
                IconButton(onClick = onSendPage, modifier = Modifier.testTag("enviar-pagina")) { Icon(Icons.Default.Send, "Enviar página actual a Libreta") }
            }
            IconButton(onClick = onNotes, modifier = Modifier.testTag("notas")) {
                Icon(Icons.Default.EditNote, if (notesOpen) "Cerrar notas" else "Notas", tint = if (notesOpen) p.accent else p.text)
            }
            IconButton(onClick = onMore, modifier = Modifier.testTag("mas-opciones")) { Icon(Icons.Default.MoreVert, "Más opciones") }
        }
    }
}

val highlightColors = listOf(AnnotationColor.YELLOW, AnnotationColor.GREEN, AnnotationColor.BLUE, AnnotationColor.PINK)

@Composable
private fun ToolRow(model: ReaderModel) {
    val p = LocalPalette.current
    Surface(color = p.bar) {
        Column {
            HorizontalDivider(color = p.border)
            // Tools, colors and widths scroll sideways when they do not fit; undo and redo stay pinned at the end
            // (review round 2: on phones they were pushed off-screen with any tool active).
            Row(Modifier.fillMaxWidth().height(52.dp), verticalAlignment = Alignment.CenterVertically) {
            Row(
                Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(start = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                ToolButton(model, ReaderTool.MANO, Icons.Default.PanTool)
                ToolButton(model, ReaderTool.RESALTAR, Icons.Default.BorderColor)
                ToolButton(model, ReaderTool.MARCADOR, Icons.Default.Draw)
                ToolButton(model, ReaderTool.NOTA, Icons.Default.StickyNote2)
                if (model.tool != ReaderTool.MANO) {
                    Box(Modifier.padding(horizontal = 6.dp).width(1.dp).height(24.dp).background(p.border))
                    val selected = if (model.tool == ReaderTool.NOTA) model.stickyColor else model.color
                    for (c in highlightColors) {
                        val on = c == selected && !model.eraser
                        Box(
                            Modifier.size(40.dp).clickable { model.selectColor(c) }.semantics { contentDescription = c.displayName; this.selected = on },
                            contentAlignment = Alignment.Center,
                        ) {
                            Box(
                                Modifier.size(24.dp).background(hexColor(if (model.tool == ReaderTool.NOTA) c.stickyNoteHex else c.highlightHex), CircleShape)
                                    .border(if (on) 2.dp else 0.dp, if (on) p.text else Color.Transparent, CircleShape),
                            )
                        }
                    }
                    if (model.tool == ReaderTool.MARCADOR) {
                        for (w in listOf(12.0, 18.0, 24.0)) {
                            val on = model.markerWidth == w && !model.eraser
                            Box(
                                Modifier.size(36.dp).clip(RoundedCornerShape(8.dp)).background(if (on) p.accentSoft else Color.Transparent)
                                    .clickable { model.selectWidth(w) }.semantics { contentDescription = "Ancho ${w.toInt()}"; this.selected = on },
                                contentAlignment = Alignment.Center,
                            ) { Box(Modifier.size(width = 18.dp, height = (w / 4).dp).background(p.text, RoundedCornerShape(2.dp))) }
                        }
                        LChip("Borrador", model.eraser, { model.eraser = !model.eraser })
                    }
                }
                Text(model.tool.hint, fontSize = 12.sp, color = p.secondary, maxLines = 1, fontFamily = Fonts.Inter, modifier = Modifier.padding(start = 8.dp, end = 8.dp))
            }
                IconButton(onClick = { model.undo() }, enabled = model.canUndo, modifier = Modifier.testTag("deshacer")) { Icon(Icons.AutoMirrored.Filled.Undo, "Deshacer") }
                IconButton(onClick = { model.redo() }, enabled = model.canRedo, modifier = Modifier.testTag("rehacer")) { Icon(Icons.AutoMirrored.Filled.Redo, "Rehacer") }
            }
            HorizontalDivider(color = p.border)
        }
    }
}

@Composable
private fun ToolButton(model: ReaderModel, tool: ReaderTool, icon: ImageVector) {
    val p = LocalPalette.current
    val on = model.tool == tool
    Row(
        Modifier.height(40.dp).clip(RoundedCornerShape(10.dp)).background(if (on) p.accentSoft else Color.Transparent)
            .clickable { model.selectTool(tool) }.padding(horizontal = 10.dp).testTag("tool-${tool.name}")
            .semantics(mergeDescendants = true) { selected = on; contentDescription = tool.label },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, tint = if (on) p.accentText else p.text, modifier = Modifier.size(20.dp))
        if (on) Text(" " + tool.label, fontSize = 13.sp, color = p.accentText, fontFamily = Fonts.InterMedium)
    }
}

// MARK: Page areas

@Composable
private fun PdfPageArea(model: ReaderModel) {
    val context = LocalContext.current
    val file = remember(model.bookId) { model.lib.fileOf(model.book) }
    AndroidView(
        factory = {
            PdfReaderView(context, model, file).apply {
                onToggleChrome = { model.chrome = !model.chrome }
                onStickyTap = { model.openSticky = it }
                onHighlightTap = { model.openHighlight = it }
                tag = "pdf-view"
            }
        },
        update = { v ->
            // Read the observed state so recomposition reaches the view.
            model.page; model.version; model.jump; model.continuous; model.tool; model.hits; model.hitIndex; model.color; model.highlights
            model.sizesVersion; model.hitGeometry; model.calcoShown; model.darkPages
            v.onExternalLink = { model.onExternalLink(it) }
            v.sync()
        },
        modifier = Modifier.fillMaxSize(),
    )
}

// MARK: Scrubber

/** A scrubber drag in progress: the slider's value and where the slider lies on screen (root pixels). */
class ScrubDrag {
    var value by mutableStateOf<Float?>(null)
    var sliderLeft by mutableFloatStateOf(0f)
    var sliderRight by mutableFloatStateOf(0f)
}

@Composable
private fun Scrubber(model: ReaderModel, drag: ScrubDrag, onGoTo: () -> Unit) {
    val p = LocalPalette.current
    val dragging = drag.value
    val n = model.book.pageCount.coerceAtLeast(1)
    val track = Modifier.onGloballyPositioned { c ->
        val b = c.boundsInRoot()
        drag.sliderLeft = b.left; drag.sliderRight = b.right
    }
    Surface(color = p.bar) {
        Column(Modifier.navigationBarsPadding()) {
            HorizontalDivider(color = p.border)
            Row(Modifier.fillMaxWidth().height(48.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                if (model.isPdf) {
                    // The first page's label as the book names it: «p. 1», «p. i», but «Cover» rather than «p. Cover»
                    // (review round 2); capped so a long label never squeezes the slider.
                    Text(BookText.scrubberStart(dev.lecturas.core.PageLabels.label(model.book.pageLabels, 1)), fontSize = 12.sp, color = p.secondary,
                        fontFamily = Fonts.Inter, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 88.dp))
                    Slider(
                        value = dragging ?: model.page.toFloat(), onValueChange = { drag.value = it },
                        onValueChangeFinished = { drag.value?.let { model.scrubTo(it.roundToInt().coerceIn(1, n)) }; drag.value = null },
                        valueRange = 1f..n.toFloat().coerceAtLeast(1.0001f), modifier = Modifier.weight(1f).padding(horizontal = 12.dp).then(track)
                            .testTag("scrubber-slider").semantics { contentDescription = "Ir a la página" },
                    )
                    // While dragging, the label is the target's (review round 3).
                    val shown = dragging?.roundToInt()?.coerceIn(1, n) ?: model.page
                    Text(ReaderFormat.pageOf(shown, n, model.book.pageLabels), fontSize = 12.sp, color = if (dragging != null) p.accentText else p.secondary,
                        fontFamily = Fonts.Inter, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.widthIn(max = 160.dp).testTag("scrubber-label").clickable(onClickLabel = "Ir a la página") { onGoTo() })
                } else {
                    val prog = (model.epubLocator?.progression ?: 0.0).toFloat()
                    Slider(
                        value = dragging ?: prog, onValueChange = { drag.value = it },
                        onValueChangeFinished = { drag.value?.let { model.seekEpub(it.toDouble()) }; drag.value = null },
                        modifier = Modifier.weight(1f).padding(horizontal = 12.dp).then(track).testTag("scrubber-slider")
                            .semantics { contentDescription = "Ir a una posición del libro" },
                    )
                    Text(if (dragging != null) model.epubScrubLabel(dragging.toDouble()).second else model.positionLabel, fontSize = 12.sp,
                        color = if (dragging != null) p.accentText else p.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.widthIn(max = 180.dp).testTag("scrubber-label"))
                }
            }
        }
    }
}

/**
 * The scrubber's bubble (docs/SPEC.md «Bottom scrubber»): above the scrubber, over the thumb, outside the scrubber's
 * clipped surface (review round 3: it was drawn inside it and never showed). PDF: the target page's thumbnail (120 dp
 * tall) and its label; EPUB: the chapter title and the %.
 */
@Composable
private fun ScrubBubble(model: ReaderModel, drag: ScrubDrag, modifier: Modifier) {
    val v = drag.value ?: return
    val p = LocalPalette.current
    val n = model.book.pageCount.coerceAtLeast(1)
    val page = v.roundToInt().coerceIn(1, n)
    val frac = if (model.isPdf) (if (n > 1) (page - 1f) / (n - 1f) else 0f) else v.coerceIn(0f, 1f)
    val bmp = if (model.isPdf) {
        val file = remember(model.bookId) { model.lib.fileOf(model.book) }
        androidx.compose.runtime.produceState<androidx.compose.ui.graphics.ImageBitmap?>(null, page) {
            value = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                val (w, h) = PdfPages.pageSize(file, page - 1) ?: return@withContext null
                val th = 240
                PdfPages.bitmap(file, page - 1, (th * w / h.toFloat()).toInt().coerceAtLeast(1), th)?.asImageBitmap()
            }
        }.value
    } else null
    // Over the thumb (the slider's track runs inside its bounds, 10 dp in from each end), kept on screen.
    androidx.compose.ui.layout.Layout(
        content = {
            Surface(shape = RoundedCornerShape(10.dp), shadowElevation = 6.dp, color = p.bar, modifier = Modifier.testTag("scrub-bubble")) {
                Column(Modifier.padding(8.dp).widthIn(max = 220.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    if (model.isPdf) {
                        Box(Modifier.height(120.dp).widthIn(min = 80.dp), contentAlignment = Alignment.Center) {
                            if (bmp != null) androidx.compose.foundation.Image(bmp, null, Modifier.height(120.dp))
                        }
                        Text(ReaderFormat.pageOf(page, n, model.book.pageLabels), fontSize = 12.sp, color = p.text, fontFamily = Fonts.InterMedium,
                            modifier = Modifier.padding(top = 4.dp).testTag("scrub-bubble-label"))
                    } else {
                        val (title, label) = model.epubScrubLabel(v.toDouble())
                        if (!title.isNullOrEmpty()) Text(title, fontSize = 13.sp, color = p.text, fontFamily = Fonts.InterMedium, maxLines = 2,
                            overflow = TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        Text(label, fontSize = 12.sp, color = p.secondary, fontFamily = Fonts.Inter, modifier = Modifier.testTag("scrub-bubble-label"))
                    }
                }
            }
        },
        modifier = modifier,
    ) { measurables, constraints ->
        val c = measurables.first().measure(constraints.copy(minWidth = 0, minHeight = 0))
        layout(constraints.maxWidth, c.height) {
            val inset = 10.dp.toPx()
            val left = drag.sliderLeft + inset
            val right = (drag.sliderRight - inset).coerceAtLeast(left)
            val cx = if (drag.sliderRight > drag.sliderLeft) left + frac * (right - left) else constraints.maxWidth / 2f
            val margin = 8.dp.roundToPx()
            val x = (cx - c.width / 2f).roundToInt().coerceIn(margin, (constraints.maxWidth - c.width - margin).coerceAtLeast(margin))
            c.place(x, 0)
        }
    }
}

// MARK: Side panel

@Composable
fun SidePanel(
    model: ReaderModel, notes: NotesModel, tab: Int, onTab: (Int) -> Unit, modifier: Modifier, onClose: () -> Unit,
    onSend: (dev.lecturas.core.Book, LibretaPackages.Scope) -> Unit, afterJump: () -> Unit = {},
) {
    val p = LocalPalette.current
    Surface(color = p.bar, modifier = modifier, shadowElevation = 4.dp) {
        Column {
            Row(Modifier.fillMaxWidth().padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(model.book.title, fontFamily = Fonts.InterSemiBold, fontSize = 14.sp, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f))
                IconButton(onClick = onClose) { Icon(Icons.Default.Close, "Cerrar el panel") }
            }
            // Scrollable tabs: whole labels at any width.
            ScrollableTabRow(tab, containerColor = p.bar, edgePadding = 4.dp) {
                listOf("Índice", "Marcadores", "Resaltados", "Notas · ${notes.sheets.size}").forEachIndexed { i, t ->
                    Tab(tab == i, { onTab(i) }, text = { Text(t, fontSize = 13.sp, maxLines = 1, softWrap = false) })
                }
            }
            // On a compact screen the panel is modal: a jump closes it so the page shows.
            val jump: (Locator) -> Unit = { model.jumpTo(it); afterJump() }
            when (tab) {
                0 -> OutlineList(model, jump)
                1 -> BookmarkList(model, jump)
                2 -> HighlightList(model, jump)
                else -> SheetList(notes, onSend, afterJump)
            }
        }
    }
}

@Composable
private fun OutlineList(model: ReaderModel, onJump: (Locator) -> Unit) {
    val p = LocalPalette.current
    val entries = model.outline
    if (entries.isEmpty()) {
        Text("Este libro no trae índice", color = p.secondary, modifier = Modifier.padding(16.dp), fontFamily = Fonts.Inter)
        return
    }
    val current = remember(model.page, model.epubLocator, entries) { BookOutline.current(entries, model.currentLocator) }
    val expanded = remember(entries) { mutableStateOf(current?.dropLast(1)?.let { path -> (1..path.size).map { path.take(it) }.toSet() } ?: emptySet()) }
    val rows = remember(entries, expanded.value) {
        val out = ArrayList<Pair<List<Int>, OutlineEntry>>()
        fun walk(list: List<OutlineEntry>, path: List<Int>) {
            list.forEachIndexed { i, e ->
                val pp = path + i
                out += pp to e
                if (pp in expanded.value) walk(e.children, pp)
            }
        }
        walk(entries, emptyList())
        out
    }
    LazyColumn(Modifier.fillMaxSize().testTag("outline"), contentPadding = PaddingValues(vertical = 4.dp)) {
        items(rows, key = { it.first.joinToString(".") }) { (path, e) ->
            val isCurrent = path == current
            val header = path.size == 1 && e.children.any { it.children.isNotEmpty() }
            Row(
                Modifier.fillMaxWidth().background(if (isCurrent) p.accentSoft else Color.Transparent)
                    .clickable(enabled = e.target != null) {
                        when (val t = e.target) {
                            is OutlineTarget.Pdf -> onJump(Locator.Pdf(t.page, null))
                            is OutlineTarget.Epub -> onJump(t.locator)
                            null -> {}
                        }
                    }
                    .padding(start = (8 + 14 * (path.size - 1)).dp, end = 12.dp, top = 8.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (e.children.isNotEmpty()) {
                    val open = path in expanded.value
                    Icon(
                        if (open) Icons.Default.ExpandMore else Icons.Default.ChevronRight, if (open) "Contraer" else "Expandir",
                        Modifier.size(28.dp).clickable { expanded.value = if (open) expanded.value - setOf(path) else expanded.value + setOf(path) },
                        tint = p.secondary,
                    )
                } else Spacer(Modifier.width(28.dp))
                Text(
                    if (header) e.title.uppercase() else e.title, modifier = Modifier.weight(1f),
                    style = if (header) Type.caption else TextStyle(fontFamily = Fonts.Inter, fontSize = 14.sp),
                    color = if (e.target == null) p.secondary.copy(alpha = 0.5f) else if (isCurrent) p.accentText else p.text,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                val t = e.target
                if (t is OutlineTarget.Pdf) Text(ReaderFormat.pageLabel(t.page, model.book.pageLabels).removePrefix("p. "), fontSize = 12.sp, color = p.secondary)
                if (t == null) Text("Sin destino", fontSize = 11.sp, color = p.secondary)
            }
        }
        item { Text("Del esquema del ${if (model.isPdf) "PDF" else "EPUB"} · toca para saltar", fontSize = 11.sp, color = p.secondary, modifier = Modifier.padding(16.dp)) }
    }
}

private fun locLabel(model: ReaderModel, l: Locator): String = when (l) {
    is Locator.Pdf -> ReaderFormat.pageLabel(l.page, model.book.pageLabels)
    is Locator.Epub -> BookOutline.chapter(model.outline, l)?.let { ReaderFormat.chapterLabel(it.title).second } ?: "${(l.progression * 100).toInt()} %"
}

@Composable
private fun BookmarkList(model: ReaderModel, onJump: (Locator) -> Unit) {
    val p = LocalPalette.current
    var renaming by remember { mutableStateOf<Pair<String, String>?>(null) }
    if (model.bookmarks.isEmpty()) Text("Sin marcadores. Tocá la cinta o «Marcar página».", color = p.secondary, modifier = Modifier.padding(16.dp))
    LazyColumn(Modifier.fillMaxSize()) {
        items(model.bookmarks, key = { it.id }) { b ->
            Row(Modifier.fillMaxWidth().clickable { onJump(b.locator) }.padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Bookmark, null, tint = p.accent, modifier = Modifier.size(18.dp))
                Column(Modifier.weight(1f).padding(start = 10.dp)) {
                    Text(b.name.ifEmpty { locLabel(model, b.locator) }, fontSize = 14.sp, color = p.text)
                    if (b.name.isNotEmpty()) Text(locLabel(model, b.locator), fontSize = 12.sp, color = p.secondary)
                }
                TextButton(onClick = { renaming = b.id to b.name }) { Text("Nombre") }
                IconButton(onClick = { model.deleteBookmark(b.id) }) { Icon(Icons.Default.Close, "Borrar marcador") }
            }
        }
    }
    renaming?.let { (id, name) ->
        var v by remember { mutableStateOf(name) }
        AlertDialog(
            onDismissRequest = { renaming = null }, title = { Text("Nombre del marcador") },
            text = { OutlinedTextField(v, { v = it }, singleLine = true) },
            confirmButton = { TextButton(onClick = { model.renameBookmark(id, v); renaming = null }) { Text("Guardar") } },
            dismissButton = { TextButton(onClick = { renaming = null }) { Text("Cancelar") } },
        )
    }
}

@Composable
private fun HighlightList(model: ReaderModel, onJump: (Locator) -> Unit) {
    val p = LocalPalette.current
    val items = remember(model.highlights, model.stickies) {
        (model.highlights.map { Triple(it.position, it.id, true) } + model.stickies.map { Triple(it.position, it.id, false) }).sortedBy { it.first }
    }
    if (items.isEmpty()) Text("Sin resaltados ni notas adhesivas.", color = p.secondary, modifier = Modifier.padding(16.dp))
    LazyColumn(Modifier.fillMaxSize()) {
        items(items, key = { it.second }) { (_, id, isHighlight) ->
            if (isHighlight) {
                val h = model.highlights.first { it.id == id }
                val loc: Locator = when (val a = h.anchor) {
                    is HighlightAnchor.PdfText -> Locator.Pdf(a.page, null)
                    is HighlightAnchor.PdfRect -> Locator.Pdf(a.page, null)
                    is HighlightAnchor.Epub -> model.epub?.let { e -> runCatching { e.locator(a.spine, e.document(a.spine).textMap.offset(a.start) ?: 0) }.getOrNull() }
                        ?: Locator.Epub(a.spine, a.start.path, a.start.offset, h.position / 1_000_000)
                }
                Row(Modifier.fillMaxWidth().clickable { onJump(loc) }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Box(Modifier.width(4.dp).height(40.dp).background(hexColor(h.color.highlightHex), RoundedCornerShape(2.dp)))
                    Column(Modifier.padding(start = 10.dp)) {
                        Text(locLabel(model, loc), fontSize = 12.sp, color = p.secondary)
                        Text(h.text.ifEmpty { "Zona marcada" }, fontSize = 14.sp, color = p.text, maxLines = 3, overflow = TextOverflow.Ellipsis, fontFamily = Fonts.Stix)
                        if (h.note.isNotEmpty()) Text(h.note, fontSize = 13.sp, color = p.accentText, maxLines = 2)
                    }
                }
            } else {
                val s = model.stickies.first { it.id == id }
                val pg = s.anchor.objectValue?.get("page")?.intValue
                Row(Modifier.fillMaxWidth().clickable { pg?.let { onJump(Locator.Pdf(it, null)) }; model.openSticky = s.id }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Box(Modifier.size(14.dp).background(hexColor(s.color.stickyNoteHex), RoundedCornerShape(2.dp)))
                    Column(Modifier.padding(start = 10.dp)) {
                        Text("Nota adhesiva" + (pg?.let { " · " + ReaderFormat.pageLabel(it, model.book.pageLabels) } ?: ""), fontSize = 12.sp, color = p.secondary)
                        Text(s.text.ifEmpty { if (s.strokes.isNotEmpty()) "Nota adhesiva manuscrita" else "Vacía" }, fontSize = 14.sp, color = p.text, maxLines = 3)
                    }
                }
            }
        }
    }
}

// MARK: Search in the book

/**
 * The in-book search as a top sheet (docs/SPEC.md «Reader»): it never grows with the keyboard (the page stays visible
 * below it) and its list is capped. Opened from a library hit it starts collapsed — no keyboard — so the hit's page
 * with its marked phrase is what the reader sees.
 */
@Composable
private fun SearchSheet(model: ReaderModel, collapsed: Boolean, onExpand: () -> Unit, onClose: () -> Unit) {
    val p = LocalPalette.current
    Surface(color = p.bar, shadowElevation = 8.dp, shape = RoundedCornerShape(bottomStart = 16.dp, bottomEnd = 16.dp), modifier = Modifier.fillMaxWidth().testTag("search-sheet")) {
        Column(Modifier.statusBarsPadding().padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                val focus = remember { androidx.compose.ui.focus.FocusRequester() }
                LaunchedEffect(collapsed) { if (!collapsed) runCatching { focus.requestFocus() } }
                Box(Modifier.weight(1f).height(44.dp).background(p.chip, RoundedCornerShape(12.dp)).padding(horizontal = 12.dp), contentAlignment = Alignment.CenterStart) {
                    if (model.searchQuery.isEmpty()) Text("Buscar en el libro", color = p.secondary, fontSize = 15.sp)
                    BasicTextField(
                        model.searchQuery, { model.search(it); onExpand() }, singleLine = true,
                        textStyle = TextStyle(color = p.text, fontSize = 15.sp, fontFamily = Fonts.Inter),
                        cursorBrush = androidx.compose.ui.graphics.SolidColor(p.accent),
                        modifier = Modifier.fillMaxWidth().focusRequester(focus).testTag("book-search-field").semantics { contentDescription = "Buscar en el libro" }
                            .onFocusChanged { if (it.isFocused) onExpand() },
                    )
                }
                IconButton(onClick = { model.nextHit(-1) }, enabled = model.hits.isNotEmpty()) { Icon(Icons.Default.KeyboardArrowUp, "Resultado anterior") }
                IconButton(onClick = { model.nextHit(1) }, enabled = model.hits.isNotEmpty()) { Icon(Icons.Default.KeyboardArrowDown, "Resultado siguiente") }
                IconButton(onClick = onClose) { Icon(Icons.Default.Close, "Cerrar la búsqueda") }
            }
            val status = model.searchError?.let { "No se pudo buscar: $it" } ?: model.searching ?: when {
                model.searchQuery.isBlank() -> null
                model.hits.isEmpty() -> "No aparece en este libro"
                else -> "${Format.number(model.hitIndex + 1)} de ${Format.number(model.hits.size)}"
            }
            status?.let {
                Text(it, fontSize = 12.sp, color = if (model.searchError != null) Color(0xFFB3261E) else p.secondary,
                    modifier = Modifier.padding(top = 6.dp, start = 4.dp).testTag("book-search-status").clickable(enabled = collapsed) { onExpand() })
            }
            if (model.hits.isNotEmpty() && !collapsed) {
                val list = rememberLazyListState()
                // The current hit stays in view («4 de 126» shows row 4).
                LaunchedEffect(model.hitIndex) { if (model.hitIndex >= 0) runCatching { list.animateScrollToItem(model.hitIndex) } }
                LazyColumn(Modifier.fillMaxWidth().heightIn(max = 220.dp), state = list) {
                    itemsIndexed(model.hits) { i, h ->
                        Column(
                            Modifier.fillMaxWidth().background(if (i == model.hitIndex) p.accentSoft else Color.Transparent)
                                .clickable { model.hitIndex = i; model.nextHit(0) }.padding(8.dp).testTag("book-hit"),
                        ) {
                            Text(h.label ?: if (model.isPdf) ReaderFormat.pageLabel(h.unit, model.book.pageLabels) else "Sección ${h.unit + 1}",
                                fontSize = 12.sp, color = p.accentText, fontWeight = FontWeight.Medium)
                            val t = h.text
                            val ann = androidx.compose.ui.text.buildAnnotatedString {
                                append(t)
                                for (r in h.matches) if (r.first >= 0 && r.last < t.length) addStyle(androidx.compose.ui.text.SpanStyle(fontWeight = FontWeight.Bold, background = Color(0x55FFB020)), r.first, r.last + 1)
                            }
                            if (t.isNotEmpty()) Text(ann, fontSize = 14.sp, color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Sticky note card and highlight menu

/**
 * The sticky note card (docs/SPEC.md «Tools» Nota adhesiva, D31, D23): 226 pt wide, centred with a scrim; the pen
 * writes ink on the canvas (handwriting-to-text is off there) and «Escribir con teclado» types text; both can coexist
 * (ink below, text above). «⋯» = Color, Borrar. The card scrolls when taller than 60 % of the screen.
 */
@Composable
private fun StickyCard(model: ReaderModel, notes: NotesModel, id: String) {
    val note = model.stickies.firstOrNull { it.id == id } ?: return
    var text by remember(id) { mutableStateOf(note.text) }
    var typing by remember(id) { mutableStateOf(note.text.isNotEmpty()) }
    var menu by remember { mutableStateOf(false) }
    var expanded by remember(id) { mutableStateOf(false) }
    var erasing by remember(id) { mutableStateOf(false) }
    var inkHeight by remember(id) { mutableFloatStateOf(dev.lecturas.core.StickyLayout.CANVAS_MIN_HEIGHT.toFloat()) }
    val pg = note.anchor.objectValue?.get("page")?.intValue
    val ink = Color(0xFF1D1D1F)
    fun close() {
        if (text != note.text) model.setStickyText(id, text)
        model.closeSticky(id)
    }
    androidx.compose.ui.window.Dialog(onDismissRequest = { close() },
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)) {
        val width = minOf((androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp - 24).dp,
            if (expanded) 620.dp else 290.dp)
        val maxH = (androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp * (if (expanded) 0.94f else 0.75f)).dp.coerceAtLeast(300.dp)
        Surface(shape = RoundedCornerShape(12.dp), color = hexColor(note.color.stickyNoteHex), shadowElevation = 8.dp,
            modifier = Modifier.width(width).heightIn(max = maxH).testTag("sticky-card")) {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Row(Modifier.padding(start = 12.dp, top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Nota" + (pg?.let { " · " + ReaderFormat.pageLabel(it, model.book.pageLabels) } ?: ""), fontFamily = Fonts.InterSemiBold, fontSize = 14.sp,
                        color = ink, modifier = Modifier.weight(1f))
                    IconButton(onClick = { expanded = !expanded }) {
                        Icon(if (expanded) Icons.Default.FullscreenExit else Icons.Default.Fullscreen,
                            if (expanded) "Reducir nota" else "Ampliar nota", tint = ink)
                    }
                    IconButton(onClick = { erasing = !erasing }) {
                        Icon(if (erasing) Icons.Default.Edit else Icons.Default.AutoFixNormal,
                            if (erasing) "Volver a escribir" else "Borrar trazos", tint = ink)
                    }
                    Box {
                        IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreVert, "Opciones de la nota", tint = ink) }
                        DropdownMenu(menu, { menu = false }) {
                            DropdownMenuItem(text = { Text("Copiar a una hoja de página") }, onClick = {
                                menu = false
                                notes.copySticky(note, text, pg)
                                close()
                            })
                            for (c in highlightColors) DropdownMenuItem(text = { Text(c.displayName) }, onClick = { menu = false; model.setStickyColor(id, c) })
                            HorizontalDivider()
                            DropdownMenuItem(text = { Text("Borrar", color = Color(0xFFB3261E)) }, onClick = { menu = false; model.openSticky = null; model.deleteSticky(id) })
                        }
                    }
                }
                if (typing || text.isNotEmpty()) {
                    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
                    LaunchedEffect(typing) { if (typing && text.isEmpty()) runCatching { focus.requestFocus() } }
                    BasicTextField(
                        text, { text = it }, textStyle = TextStyle(fontFamily = Fonts.Inter, fontSize = 15.sp, color = ink),
                        modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(horizontal = 12.dp, vertical = 4.dp).focusRequester(focus)
                            .testTag("sticky-text").semantics { contentDescription = "Texto de la nota" },
                        decorationBox = { inner -> Box { if (text.isEmpty()) Text("Escribí con el teclado…", color = Color(0x991D1D1F), fontSize = 15.sp); inner() } },
                    )
                }
                // Preserve the 226 point coordinate system when enlarged.
                AndroidView(
                    factory = { c ->
                        StickyInkView(c) { pts -> if (erasing) model.eraseStickyInk(id, pts) else model.addStickyInk(id, listOf(pts)) }.apply {
                            onHeight = { inkHeight = it.toFloat() }
                            tag = "sticky-ink"
                        }
                    },
                    update = { v -> v.erasing = erasing; v.setNote(note) },
                    modifier = Modifier.fillMaxWidth().height(width * (inkHeight / 226f)).testTag("sticky-ink")
                        .semantics { contentDescription = if (note.strokes.isEmpty()) "Lienzo de la nota: escribí con el lápiz" else "Nota adhesiva manuscrita" },
                )
                Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                    // Short labels on one line each (review round 2: the two buttons wrapped on the 226 dp card).
                    if (!typing) TextButton(onClick = { typing = true }, contentPadding = PaddingValues(horizontal = 8.dp),
                        modifier = Modifier.testTag("sticky-keyboard").semantics { contentDescription = "Escribir con teclado" }) {
                        Icon(Icons.Default.Keyboard, null, tint = ink, modifier = Modifier.size(18.dp))
                        Text(" Teclado", color = ink, fontSize = 13.sp, maxLines = 1)
                    }
                    else Spacer(Modifier.width(1.dp))
                    TextButton(onClick = { close() }, contentPadding = PaddingValues(horizontal = 8.dp)) { Text("Cerrar nota", color = ink, fontSize = 13.sp, maxLines = 1) }
                }
            }
        }
    }
}

@Composable
private fun HighlightMenu(model: ReaderModel, id: String) {
    val p = LocalPalette.current
    val context = LocalContext.current
    val h = model.highlights.firstOrNull { it.id == id } ?: run { model.openHighlight = null; return }
    var note by remember(id) { mutableStateOf(h.note) }
    AlertDialog(
        onDismissRequest = { if (note != h.note) model.setHighlightNote(id, note); model.openHighlight = null },
        title = { Text("Resaltado") },
        text = {
            Column {
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    for (c in highlightColors) Box(
                        Modifier.size(36.dp).background(hexColor(c.highlightHex), CircleShape)
                            .border(if (c == h.color) 3.dp else 0.dp, if (c == h.color) p.text else Color.Transparent, CircleShape)
                            .clickable { model.recolor(id, c) }.semantics { contentDescription = c.displayName },
                    )
                }
                if (h.text.isNotEmpty()) Text(h.text, maxLines = 4, overflow = TextOverflow.Ellipsis, fontFamily = Fonts.Stix, modifier = Modifier.padding(top = 12.dp))
                OutlinedTextField(note, { note = it }, label = { Text("Nota") }, modifier = Modifier.fillMaxWidth().padding(top = 12.dp))
            }
        },
        confirmButton = {
            TextButton(onClick = { if (note != h.note) model.setHighlightNote(id, note); model.openHighlight = null }) { Text("Listo") }
        },
        dismissButton = {
            Row {
                TextButton(onClick = {
                    val cm = context.getSystemService(android.content.ClipboardManager::class.java)
                    cm?.setPrimaryClip(android.content.ClipData.newPlainText("Resaltado", h.text))
                    model.openHighlight = null
                }) { Text("Copiar") }
                TextButton(onClick = { model.openHighlight = null; model.deleteHighlight(id) }) { Text("Borrar", color = Color(0xFFB3261E)) }
            }
        },
    )
}

