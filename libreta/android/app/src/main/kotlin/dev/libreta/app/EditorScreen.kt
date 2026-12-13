package dev.libreta.app

import dev.libreta.core.HandwritingLayout
import android.graphics.PointF
import android.graphics.RectF
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Redo
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Brush
import androidx.compose.material.icons.outlined.HistoryEdu
import androidx.compose.material.icons.outlined.BorderColor
import androidx.compose.material.icons.outlined.Category
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.ContentCut
import androidx.compose.material.icons.outlined.Crop
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FileCopy
import androidx.compose.material.icons.outlined.Functions
import androidx.compose.material.icons.outlined.GridView
import androidx.compose.material.icons.outlined.Highlight
import androidx.compose.material.icons.outlined.IosShare
import androidx.compose.material.icons.outlined.LineWeight
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.outlined.PhotoCamera
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material.icons.outlined.RotateRight
import androidx.compose.material.icons.outlined.Screenshot
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material.icons.outlined.TextFields
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Brush as GBrush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import dev.libreta.core.ElementContent
import dev.libreta.core.EraserMode
import dev.libreta.core.EraserSize
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkTool
import dev.libreta.core.LassoFilter
import dev.libreta.core.PageBackground
import dev.libreta.core.PaperColor
import dev.libreta.core.Point
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** Sheets and dialogs of the editor. */
sealed class EditorDialog {
    object Pages : EditorDialog()
    object Colors : EditorDialog()
    object AddPage : EditorDialog()
    object Paper : EditorDialog()
    object Export : EditorDialog()
    object Search : EditorDialog()
    data class Crop(val pageId: String, val elementId: String) : EditorDialog()
    data class TextStyle(val pageId: String, val elementId: String) : EditorDialog()
    object SelectionColor : EditorDialog()
    object SelectionWidth : EditorDialog()
    object InsertPdf : EditorDialog()
    object HandwritingConsent : EditorDialog()
    data class Convert(val pageId: String, val strokeIds: List<String>) : EditorDialog()
    object Rename : EditorDialog()
}

/**
 * The editor (docs/SPEC.md "UI": Android mockup, Material 3): top bar (volver, título, «Página n de N», deshacer,
 * rehacer, páginas, más), the canvas, and the tool bar with its contextual row (widths, favorite colors, palette;
 * eraser, lasso options). Thumbnails: bottom sheet, or a side rail on large screens.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EditorScreen(vm: AppViewModel, model: EditorModel, host: AppHost, snackbar: SnackbarHostState) {
    val state by model.state.collectAsState()
    val tools by Tools.state.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    // Foldables and tablets (Adaptive.kt): the actions in the top bar and a thumbnails rail (shown by default on tablets).
    val size = widthClass()
    val wide = size != WidthClass.COMPACT
    var dialog by remember { mutableStateOf<EditorDialog?>(null) }
    var railVisible by remember(size) { mutableStateOf(size == WidthClass.EXPANDED) }
    var selectionFrame by remember { mutableStateOf<RectF?>(null) }
    var selectionDragging by remember { mutableStateOf(false) }
    var zoomLabel by remember { mutableStateOf<String?>(null) }
    var editingText by remember { mutableStateOf(false) }
    var longPress by remember { mutableStateOf<Triple<String, Point, PointF>?>(null) }
    val canvasColor = canvasBackground().toArgb()

    val view = remember(model) {
        NotebookView(context, model).apply {
            contentDescription = "Páginas de la libreta"
        }
    }
    view.canvasColor = canvasColor
    DisposableEffect(view) {
        view.listener = object : NotebookView.Listener {
            override fun onViewportChanged(zoom: Double) {
                zoomLabel = Formatting.percent(zoom)
            }

            override fun onSelectionFrame(frame: RectF?, dragging: Boolean) {
                selectionFrame = frame
                selectionDragging = dragging
            }

            override fun onLongPress(pageId: String, point: Point, screen: PointF) {
                longPress = Triple(pageId, point, screen)
            }

            override fun onTextEditing(active: Boolean) {
                editingText = active
            }

            override fun onTouchStart() {
                longPress = null
            }
        }
        onDispose { view.listener = null }
    }
    LaunchedEffect(model) { model.scrollRequests.collect { view.scrollToPage(it) } }
    // «Escritura a texto»: the model's state (local check); leaving the tool converts what is pending; choosing it
    // without the model asks for the consented download once.
    val handwritingState by HandwritingModel.state.collectAsState()
    var consentAsked by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { HandwritingModel.refresh() }
    LaunchedEffect(tools.tool, handwritingState) {
        if (tools.tool != EditorTool.HANDWRITING) {
            view.handwriting.flush()
            consentAsked = false
        } else if (!consentAsked && !HandwritingModel.ready && handwritingState == HandwritingModel.State.MISSING) {
            // (Offline or failed after consenting, the row offers «Reintentar» instead of asking again.)
            consentAsked = true
            dialog = EditorDialog.HandwritingConsent
        }
    }
    LaunchedEffect(model) { model.messages.collect { snackbar.showSnackbar(it) } }
    LaunchedEffect(zoomLabel) {
        if (zoomLabel != null) {
            kotlinx.coroutines.delay(1200)
            zoomLabel = null
        }
    }
    // Leaving the app (Home, Recents, another app on top) saves the text box being typed, as the iPad does when its
    // scene stops being active: the process may be killed in the background, and the box lives only in the EditText.
    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, view) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) view.finishEditing()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    BackHandler {
        when {
            // The system took a pen stroke that began at the screen edge for its back gesture: stay.
            view.shouldIgnoreBack() -> {}
            editingText -> view.finishEditing()
            state.selection != null -> model.clearSelection()
            else -> {
                view.finishEditing()
                vm.closeEditor()
            }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(state.notebook.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                        Text(state.pageLabel + if (state.pages.any { it.background is PageBackground.Pdf }) " · PDF" else "", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.testTag("editor.pageLabel"))
                    }
                },
                navigationIcon = {
                    IconButton({ view.finishEditing(); vm.closeEditor() }, Modifier.testTag("editor.back")) {
                        Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Volver a la biblioteca")
                    }
                },
                actions = {
                    IconButton(model::undo, enabled = state.canUndo, modifier = Modifier.testTag("editor.undo")) {
                        Icon(Icons.AutoMirrored.Outlined.Undo, state.undoLabel)
                    }
                    IconButton(model::redo, enabled = state.canRedo, modifier = Modifier.testTag("editor.redo")) {
                        Icon(Icons.AutoMirrored.Outlined.Redo, state.redoLabel)
                    }
                    IconButton({ if (wide) railVisible = !railVisible else dialog = EditorDialog.Pages }, Modifier.testTag("editor.pages")) {
                        Icon(AppIcons.thumbnails, "Páginas")
                    }
                    if (wide) {
                        IconButton({ dialog = EditorDialog.Search }) { Icon(AppIcons.search, "Buscar") }
                        IconButton({ dialog = EditorDialog.AddPage }) { Icon(AppIcons.addPage, "Añadir página") }
                        IconButton({ dialog = EditorDialog.Export }) { Icon(AppIcons.export, "Exportar") }
                    }
                    MoreMenu(model, view, wide, tools) { dialog = it }
                },
            )
        },
        bottomBar = {
            if (!editingText) ToolBar(model, view, tools, state, host) { dialog = it }
            else TextBar(model, view) { dialog = it }
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        // consumeWindowInsets: the Scaffold padding already covers the bars, so imePadding only adds the part of the
        // keyboard above them (the Lienzo fix: otherwise the gap is counted twice).
        Row(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding).imePadding()) {
            if (wide && railVisible) {
                PagesPanel(model, rail = true, onPick = { model.goToPage(it) }, onDialog = { dialog = it })
                VerticalDivider()
            }
            Box(Modifier.weight(1f).fillMaxHeight().clipToBounds()) {
                // One AndroidView per canvas: its factory runs once, so a new model needs a new node.
                key(view) { AndroidView({ view }, Modifier.fillMaxSize().clipToBounds().testTag("canvas")) }
                ExportProgressBar(vm, Modifier.align(Alignment.BottomCenter).padding(12.dp).fillMaxWidth())
                zoomLabel?.let {
                    Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.inverseSurface.copy(alpha = 0.85f),
                        modifier = Modifier.align(Alignment.TopCenter).padding(8.dp)) {
                        Text(it, Modifier.padding(horizontal = 10.dp, vertical = 4.dp), color = MaterialTheme.colorScheme.inverseOnSurface,
                            style = MaterialTheme.typography.labelMedium)
                    }
                }
                val frame = selectionFrame
                if (frame != null && !selectionDragging && state.selection != null && !editingText) {
                    SelectionMenu(model, view, frame, host) { dialog = it }
                }
                longPress?.let { (pageId, point, screen) ->
                    // Non-modal (not a popup window): a pen stroke next to it closes it and still draws.
                    LongPressMenu(screen, onDismiss = { longPress = null }, items = listOf(
                        Triple("Pegar", ElementClipboard.data != null) { model.paste(pageId, point) },
                        Triple("Seleccionar todo", true) { model.selectAll(pageId) },
                        Triple("Nuevo texto aquí", true) { view.newTextBox(pageId, point, "") },
                    ))
                }
            }
        }
    }

    when (val d = dialog) {
        EditorDialog.Pages -> {
            // Fully expanded at once: half expanded, the thumbnails sat behind the navigation bar (the panel is at most
            // 560 dp tall anyway).
            val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
            ModalBottomSheet({ dialog = null }, sheetState = sheet) {
                PagesPanel(model, rail = false, onPick = { model.goToPage(it); dialog = null }, onDialog = { dialog = it })
            }
        }
        EditorDialog.Colors -> ColorPickerDialog(
            current = tools.tool.inkTool?.let { tools.color(it, state.currentPage?.paper?.color ?: PaperColor.WHITE) } ?: "#1C1C1E",
            tools = tools, onDismiss = { dialog = null },
        ) { hex -> tools.tool.inkTool?.let { Tools.setColor(it, hex) }; dialog = null }
        EditorDialog.SelectionColor -> ColorPickerDialog("#1C1C1E", tools, { dialog = null }) { hex -> model.recolorSelection(hex); dialog = null }
        EditorDialog.SelectionWidth -> WidthDialog({ dialog = null }) { w -> model.rewidthSelection(w); dialog = null }
        EditorDialog.AddPage -> AddPageDialog(model, { dialog = null })
        EditorDialog.Paper -> PaperDialog(model, { dialog = null })
        EditorDialog.Export -> ExportDialog(vm, model, host, { dialog = null })
        EditorDialog.Search -> SearchDialog(model, { dialog = null })
        is EditorDialog.Crop -> CropDialog(model, d.pageId, d.elementId, { dialog = null })
        is EditorDialog.TextStyle -> TextStyleDialog(model, d.pageId, d.elementId, { dialog = null })
        EditorDialog.InsertPdf -> InsertPdfDialog(vm, model, host, { dialog = null })
        EditorDialog.HandwritingConsent -> HandwritingConsentDialog(model, { dialog = null })
        is EditorDialog.Convert -> ConvertDialog(model, d.pageId, d.strokeIds, { dialog = null })
        EditorDialog.Rename -> TextInputDialog("Renombrar libreta", state.notebook.title, "Renombrar", label = "Título", onDismiss = { dialog = null }) {
            dialog = null
            model.renameNotebook(it) { vm.refresh() }
        }
        null -> {}
    }
}

/** The canvas long-press menu, drawn inside the canvas box (no popup window, no focus, nothing swallowed). */
@Composable
private fun LongPressMenu(at: PointF, onDismiss: () -> Unit, items: List<Triple<String, Boolean, () -> Unit>>) {
    Surface(
        shape = RoundedCornerShape(12.dp), shadowElevation = 6.dp, tonalElevation = 3.dp,
        modifier = Modifier
            .layout { m, c ->
                // At the touch, kept inside the canvas.
                val p = m.measure(c.copy(minWidth = 0, minHeight = 0))
                layout(c.maxWidth, c.maxHeight) {
                    p.place(at.x.roundToInt().coerceIn(0, maxOf(0, c.maxWidth - p.width)), at.y.roundToInt().coerceIn(0, maxOf(0, c.maxHeight - p.height)))
                }
            }
            .width(220.dp).testTag("longpress.menu"),
    ) {
        Column(Modifier.padding(vertical = 4.dp)) {
            for ((label, enabled, action) in items) {
                DropdownMenuItem({ Text(label) }, { onDismiss(); action() }, enabled = enabled)
            }
        }
    }
}

@Composable
private fun MoreMenu(model: EditorModel, view: NotebookView, wide: Boolean, tools: ToolSettings, onDialog: (EditorDialog) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val state by model.state.collectAsState()
    Box {
        IconButton({ open = true }, Modifier.testTag("editor.more")) { Icon(AppIcons.more, "Más opciones") }
        DropdownMenu(open, { open = false }) {
            fun item(text: String, tag: String? = null, enabled: Boolean = true, action: () -> Unit) {}
            if (!wide) {
                DropdownMenuItem({ Text("Buscar") }, { open = false; onDialog(EditorDialog.Search) })
                DropdownMenuItem({ Text("Añadir página") }, { open = false; onDialog(EditorDialog.AddPage) }, modifier = Modifier.testTag("more.addPage"))
                DropdownMenuItem({ Text("Exportar") }, { open = false; onDialog(EditorDialog.Export) }, modifier = Modifier.testTag("more.export"))
            }
            DropdownMenuItem({ Text("Renombrar libreta…") }, { open = false; onDialog(EditorDialog.Rename) }, modifier = Modifier.testTag("more.rename"))
            DropdownMenuItem({ Text("Pegar") }, { open = false; view.visibleCenter()?.let { (p, pt) -> model.paste(p, pt) } },
                enabled = ElementClipboard.data != null, modifier = Modifier.testTag("more.paste"))
            DropdownMenuItem({ Text("Seleccionar todo") }, { open = false; model.selectAll() }, modifier = Modifier.testTag("more.selectAll"))
            HorizontalDivider()
            DropdownMenuItem({ Text("Cambiar papel") }, { open = false; onDialog(EditorDialog.Paper) }, modifier = Modifier.testTag("more.paper"))
            val page = state.currentPage
            if (page != null) {
                DropdownMenuItem({ Text(if (page.bookmarked) "Quitar marcador" else "Añadir marcador") }, { open = false; model.setBookmarked(page.id, !page.bookmarked) })
                DropdownMenuItem({ Text("Duplicar página") }, { open = false; model.duplicatePage(page.id) }, modifier = Modifier.testTag("more.duplicatePage"))
                DropdownMenuItem({ Text("Eliminar página") }, { open = false; model.deletePages(listOf(page.id)) }, enabled = state.pages.size > 1)
            }
            DropdownMenuItem({ Text("Insertar PDF") }, { open = false; onDialog(EditorDialog.InsertPdf) })
            HorizontalDivider()
            DropdownMenuItem({ Text("Ajustar al ancho") }, { open = false; view.fitWidth() })
            DropdownMenuItem({ Text("Ajustar a la página") }, { open = false; view.fitPage() })
            DropdownMenuItem(
                { Text((if (tools.fingerDraws) "✓ " else "") + "Dibujar con el dedo") },
                { open = false; Tools.update { it.copy(fingerDrawing = !it.fingerDraws) } },
                modifier = Modifier.testTag("more.finger"),
            )
        }
    }
}

private fun toolIcon(t: EditorTool): ImageVector = AppIcons.tool(t)

@Composable
private fun ToolBar(model: EditorModel, view: NotebookView, tools: ToolSettings, state: EditorModel.State, host: AppHost, onDialog: (EditorDialog) -> Unit) {
    val paper = state.currentPage?.paper?.color ?: PaperColor.WHITE
    var insert by remember { mutableStateOf(false) }
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)) {
        // Very wide windows (tablets in landscape): tools and contextual row side by side, so more of the page shows.
        val oneRow = widthDp() >= WidthClass.ONE_ROW_TOOLBAR_DP
        // Phones: smaller tool buttons; the tools scroll (with a fade at the edge that hides some) while «Insertar»
        // stays pinned at the end, always visible, as in the mockup.
        val compact = widthDp() < 600
        val toolRow: @Composable (Modifier) -> Unit = { mod ->
            Row(mod, verticalAlignment = Alignment.CenterVertically) {
                val scroll = rememberScrollState()
                Row(
                    Modifier.weight(1f, fill = false).fadingEdges(scroll).horizontalScroll(scroll).semantics { contentDescription = "Herramientas" }.testTag("tools.row"),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (t in EditorTool.values()) {
                        val selected = tools.tool == t
                        // «Mano» is `tool.hand` (the Apple apps' identifier); the others keep `tool:<raw>`.
                        val tag = if (t == EditorTool.HAND) "tool.hand" else "tool:" + t.raw
                        ToolButton(toolIcon(t), t.accessibilityLabel, selected, Modifier.testTag(tag), tint = penTint(t, tools, paper), compact = compact) { Tools.select(t) }
                    }
                }
                Box {
                    ToolButton(Icons.Outlined.Add, "Insertar", false, Modifier.testTag("tool:insert"), compact = compact) { insert = true }
                    DropdownMenu(insert, { insert = false }) {
                        DropdownMenuItem({ Text("Fórmula") }, {
                            insert = false
                            if (view.textEditor != null) view.insertInEditor("$$  $$", 3)
                            else view.visibleCenter()?.let { (p, pt) -> view.newTextBox(p, pt, "$$  $$", 3) }
                        }, leadingIcon = { Icon(AppIcons.formula, null) }, modifier = Modifier.testTag("insert.formula"))
                        DropdownMenuItem({ Text("Imagen") }, {
                            insert = false
                            host.pickImage { uri -> insertImage(model, view, host, uri) }
                        }, leadingIcon = { Icon(AppIcons.image, null) }, modifier = Modifier.testTag("insert.image"))
                        DropdownMenuItem({ Text("Cámara") }, {
                            insert = false
                            host.takePhoto { uri -> insertImage(model, view, host, uri) }
                        }, leadingIcon = { Icon(Icons.Outlined.PhotoCamera, null) })
                        DropdownMenuItem({ Text("Páginas de un PDF") }, { insert = false; onDialog(EditorDialog.InsertPdf) },
                            leadingIcon = { Icon(Icons.Outlined.PictureAsPdf, null) })
                    }
                }
            }
        }
        if (oneRow) {
            Row(
                Modifier.navigationBarsPadding().padding(horizontal = 12.dp, vertical = 6.dp).fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                toolRow(Modifier.weight(1f, fill = false))
                VerticalDivider(Modifier.height(32.dp))
                ContextRow(model, tools, paper, onDialog, Modifier.weight(1f, fill = false))
            }
        } else {
            Column(Modifier.navigationBarsPadding().padding(horizontal = 8.dp, vertical = 6.dp)) {
                toolRow(Modifier.fillMaxWidth())
                ContextRow(model, tools, paper, onDialog)
            }
        }
    }
}

private fun insertImage(model: EditorModel, view: NotebookView, host: AppHost, uri: android.net.Uri) {
    val (pageId, center) = view.visibleCenter() ?: return
    Thread {
        val bytes = runCatching {
            view.context.contentResolver.openInputStream(uri)?.use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > 50L * 1024 * 1024 + 1) break
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            }
        }.getOrNull()
        view.post {
            if (bytes == null) model.message("No se pudo leer la imagen") else model.insertImage(pageId, bytes, center)
        }
    }.start()
    @Suppress("UNUSED_EXPRESSION") host
}

private fun penTint(t: EditorTool, tools: ToolSettings, paper: PaperColor): Color? {
    val ink = t.inkTool ?: return null
    if (t == EditorTool.SHAPES || t == EditorTool.HANDWRITING) return null
    val hex = tools.color(ink, paper)
    // Black/white inks would vanish on the toolbar: the default tint then.
    if (hex == "#1C1C1E" || hex == "#F5F5F5") return null
    return Color(android.graphics.Color.parseColor(hex))
}

@Composable
private fun ToolButton(
    icon: ImageVector, label: String, selected: Boolean, modifier: Modifier = Modifier, tint: Color? = null, compact: Boolean = false,
    onClick: () -> Unit,
) {
    val bg = if (selected) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent
    val side = if (compact) 40.dp else 44.dp
    IconButton(
        onClick,
        modifier.size(width = side, height = side).clip(RoundedCornerShape(14.dp)).background(bg)
            .semantics { contentDescription = label; role = Role.Button; this.selected = selected; if (selected) stateDescription = "Seleccionada" },
    ) {
        Icon(icon, null, tint = tint ?: if (selected) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/**
 * The tool's contextual row. Pens: as many favorite colors as leave room for the palette, the three widths and ☆
 * (at least two; the rest are in «Más colores»), so those never scroll out of sight on a phone; whatever does not fit
 * scrolls, with a fade at the edge that hides some. «Escritura a texto» has a wrapping hint and its button instead.
 */
@Composable
private fun ContextRow(model: EditorModel, tools: ToolSettings, paper: PaperColor, onDialog: (EditorDialog) -> Unit, modifier: Modifier = Modifier.fillMaxWidth()) {
    androidx.compose.foundation.layout.BoxWithConstraints(modifier) {
    // «Mano» has no contextual row (docs/SPEC.md "UI", **Mano**).
    if (tools.tool == EditorTool.HAND) return@BoxWithConstraints
    if (tools.tool == EditorTool.HANDWRITING) {
        HandwritingRow(onDialog, Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 2.dp).testTag("contextRow"))
        return@BoxWithConstraints
    }
    val gap = if (maxWidth < 600.dp) 4.dp else 6.dp
    val swatches = ContextRowFit.swatches(maxWidth.value, gap.value)
    val scroll = rememberScrollState()
    Row(
        Modifier.fadingEdges(scroll).horizontalScroll(scroll).padding(top = 6.dp, bottom = 2.dp).testTag("contextRow"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(gap),
    ) {
        val ink = tools.tool.inkTool
        when {
            tools.tool == EditorTool.HANDWRITING -> {}
            ink != null -> {
                if (tools.tool == EditorTool.SHAPES) {
                    // The shape drawn by dragging, or «Ajustar al trazo» (the ink is fitted), as on Mac and iPad.
                    FilterChip(tools.shapeKind == null, { Tools.update { it.copy(shapeKind = null) } }, { Text("Ajustar al trazo") },
                        modifier = Modifier.testTag("shape:fit"))
                    for (k in ExplicitShapes.kinds) {
                        FilterChip(tools.shapeKind == k, { Tools.update { it.copy(shapeKind = k) } }, { Text(k.displayName) },
                            modifier = Modifier.testTag("shape:" + k.raw))
                    }
                    VerticalDivider(Modifier.height(24.dp))
                }
                val current = tools.color(ink, paper)
                val favorites = (listOf(PaperColorsDefaultInk(paper)) + tools.favoriteColors).distinct().take(swatches)
                for (hex in favorites) {
                    Swatch(hex, InkPalette.name(hex), hex.equals(current, true)) { Tools.setColor(ink, hex) }
                }
                Box(
                    Modifier.size(36.dp).padding(5.dp).clip(CircleShape)
                        .background(GBrush.sweepGradient(listOf(Color(0xFFFF8A80), Color(0xFFFFD54F), Color(0xFF81C784), Color(0xFF4FC3F7), Color(0xFFB39DDB), Color(0xFFFF8A80))))
                        .semantics { contentDescription = "Más colores"; role = Role.Button }
                        .testTag("colors.more")
                        .let { m -> m.then(Modifier.clickableNoIndication { onDialog(EditorDialog.Colors) }) },
                )
                Spacer(Modifier.width(8.dp))
                val presets = InkGeometry.widthPresets(ink)
                val names = listOf("Grosor fino", "Grosor medio", "Grosor grueso")
                presets.forEachIndexed { i, w ->
                    val selected = tools.width(ink) == w
                    Box(
                        Modifier.size(36.dp).clip(RoundedCornerShape(12.dp))
                            .background(if (selected) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent)
                            .clickableNoIndication { Tools.setWidth(ink, w) }
                            .semantics { contentDescription = names[i] + " (" + Formatting.points(w) + ")"; role = Role.RadioButton; this.selected = selected }
                            .testTag("width:$i"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(Modifier.size((4 + 4 * i).dp).clip(CircleShape).background(MaterialTheme.colorScheme.onSurface))
                    }
                }
                IconButton({ Tools.saveFavoritePen(paper) }, Modifier.size(36.dp).testTag("pen.saveFavorite")) { Icon(Icons.Outlined.StarBorder, "Guardar como pluma favorita") }
                if (ink == InkTool.HIGHLIGHTER) {
                    FilterChip(tools.highlighterStraight, { Tools.update { it.copy(highlighterStraight = !it.highlighterStraight) } }, { Text("Línea recta") })
                }
                // Favorite pens.
                for (pen in tools.favoritePens) {
                    FilterChip(false, { Tools.applyPen(pen) }, { Text(pen.tool.displayName + " " + Formatting.points(pen.width)) },
                        leadingIcon = { Box(Modifier.size(12.dp).clip(CircleShape).background(Color(android.graphics.Color.parseColor(pen.color)))) },
                        modifier = Modifier.semantics { contentDescription = "Pluma favorita: " + pen.label })
                }
            }
            tools.tool == EditorTool.ERASER -> {
                for (m in EraserMode.values()) {
                    FilterChip(tools.eraserMode == m, { Tools.update { it.copy(eraserMode = m) } }, { Text(m.displayName) }, modifier = Modifier.testTag("eraser:" + m.raw))
                }
                VerticalDivider(Modifier.height(24.dp))
                for (s in EraserSize.values()) {
                    FilterChip(tools.eraserSize == s, { Tools.update { it.copy(eraserSize = s) } }, { Text(s.raw.uppercase()) },
                        modifier = Modifier.semantics { contentDescription = "Goma " + s.displayName.lowercase() })
                }
            }
            tools.tool == EditorTool.LASSO -> {
                for (m in LassoMode.values()) {
                    FilterChip(tools.lassoMode == m, { Tools.update { it.copy(lassoMode = m) } }, { Text(m.displayName) }, modifier = Modifier.testTag("lasso:" + m.raw))
                }
                VerticalDivider(Modifier.height(24.dp))
                for ((f, name) in listOf(LassoFilter.STROKES to "Trazos", LassoFilter.HIGHLIGHTER to "Resaltador", LassoFilter.TEXT to "Texto", LassoFilter.IMAGES to "Imágenes")) {
                    val on = tools.lassoFilter.contains(f)
                    FilterChip(on, {
                        Tools.update { s -> s.copy(lassoFilter = if (on) LassoFilter(s.lassoFilter.rawValue and f.rawValue.inv()) else s.lassoFilter + f) }
                    }, { Text(name) })
                }
                TextButton({ model.selectAll(filter = tools.lassoFilter) }) { Text("Seleccionar todo") }
            }
            tools.tool == EditorTool.TEXT -> {
                // On by default, as on Mac and iPad: new boxes on ruled paper write on the rule of the line tapped.
                FilterChip(tools.snapTextToRules, { Tools.update { it.copy(snapTextToRules = !it.snapTextToRules) } }, { Text("Ajustar a los renglones") },
                    modifier = Modifier.testTag("text.snapToRules").semantics {
                        stateDescription = if (tools.snapTextToRules) "Activado" else "Desactivado"
                    })
                Text("Tocá la página para escribir. Markdown y fórmulas con \$…\$.",
                    style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(8.dp))
            }
        }
    }
    }
}

/** How many favorite colors the pens' contextual row shows in `widthDp`: the rest of the row always fits. */
object ContextRowFit {
    /** Swatch, palette, width and ☆ buttons are 36 dp; 8 dp before the widths; `gapDp` between items. */
    fun swatches(widthDp: Float, gapDp: Float): Int {
        // N swatches + palette + spacer + 3 widths + ☆ = N + 6 items, N + 5 gaps.
        val fixed = 36f + 8f + 3 * 36f + 36f + 5 * gapDp
        val n = ((widthDp - fixed - 2f) / (36f + gapDp)).toInt()
        return n.coerceIn(2, 7)
    }
}

/** A fade at the edges of a horizontally scrolling row where more content hides (the row scrolls). */
fun Modifier.fadingEdges(state: androidx.compose.foundation.ScrollState, width: androidx.compose.ui.unit.Dp = 20.dp): Modifier = this
    .graphicsLayer { compositingStrategy = androidx.compose.ui.graphics.CompositingStrategy.Offscreen }
    .drawWithContent {
        drawContent()
        val w = width.toPx().coerceAtMost(size.width / 2)
        if (state.canScrollBackward) drawRect(
            GBrush.horizontalGradient(listOf(Color.Transparent, Color.Black), startX = 0f, endX = w),
            size = androidx.compose.ui.geometry.Size(w, size.height), blendMode = androidx.compose.ui.graphics.BlendMode.DstIn,
        )
        if (state.canScrollForward) drawRect(
            GBrush.horizontalGradient(listOf(Color.Black, Color.Transparent), startX = size.width - w, endX = size.width),
            topLeft = androidx.compose.ui.geometry.Offset(size.width - w, 0f),
            size = androidx.compose.ui.geometry.Size(w, size.height), blendMode = androidx.compose.ui.graphics.BlendMode.DstIn,
        )
    }

private fun PaperColorsDefaultInk(paper: PaperColor) = dev.libreta.core.PaperPalette.colors(paper).defaultInk.hexRGB

/**
 * A color button. Unselected, it has a faint ring, or a clear 1 dp ring in onSurfaceVariant when its color is close
 * to what it sits on (black or ink blue on the dark toolbar, white on the light one), so it never disappears.
 */
@Composable
fun Swatch(
    hex: String, name: String, selected: Boolean, size: androidx.compose.ui.unit.Dp = 36.dp,
    background: Color = MaterialTheme.colorScheme.surfaceContainer, onClick: () -> Unit,
) {
    val argb = android.graphics.Color.parseColor(hex)
    val ring = when {
        selected -> MaterialTheme.colorScheme.primary
        SwatchRing.needsRing(argb, background.toArgb()) -> MaterialTheme.colorScheme.onSurfaceVariant
        else -> Color(0x33000000)
    }
    Box(
        Modifier.size(size).clickableNoIndication(onClick).semantics {
            contentDescription = name; role = Role.RadioButton; this.selected = selected
        }.testTag("color:$hex"),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(size - 10.dp).clip(CircleShape).background(Color(argb))
                .border(if (selected) 2.dp else 1.dp, ring, CircleShape),
        )
    }
}

fun Modifier.clickableNoIndication(onClick: () -> Unit): Modifier = this.clickable(onClick = onClick)

@Composable
private fun TextBar(model: EditorModel, view: NotebookView, onDialog: (EditorDialog) -> Unit) {
    // Above the keyboard (or the navigation bar): the Scaffold then pads the canvas by this bar, keyboard included.
    Surface(color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.testTag("text.bar")) {
        Row(
            Modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.ime.union(WindowInsets.navigationBars))
                .padding(horizontal = 8.dp, vertical = 4.dp).horizontalScroll(rememberScrollState()),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton({ view.insertInEditor("$  $", 2) }) { Text("\$x\$") }
            TextButton({ view.insertInEditor("$$  $$", 3) }, Modifier.testTag("text.formula")) { Text("Fórmula") }
            TextButton({ view.insertInEditor("**", 1) }) { Text("Negrita") }
            TextButton({ view.insertInEditor("- [ ] ", 6) }) { Text("Tarea") }
            Spacer(Modifier.weight(1f))
            TextButton({ view.finishEditing() }, Modifier.testTag("text.done")) { Text("Listo") }
        }
    }
    @Suppress("UNUSED_EXPRESSION") onDialog
    @Suppress("UNUSED_EXPRESSION") model
}

/**
 * The lasso selection's menu, floating above (or below) the selection and always inside the canvas: it is measured, at
 * most as wide as the canvas (its actions wrap to a second row when they do not fit), and placed at the selection's
 * left edge, moved left when it would cross the right edge (so «Eliminar» never ends up off-screen).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SelectionMenu(model: EditorModel, view: NotebookView, frame: RectF, host: AppHost, onDialog: (EditorDialog) -> Unit) {
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val els = model.selectedElements()
    val single = els.singleOrNull()
    Surface(
        shape = RoundedCornerShape(16.dp), shadowElevation = 6.dp, tonalElevation = 3.dp,
        modifier = Modifier
            .layout { m, c ->
                val margin = (8 * density.density).roundToInt()
                val maxW = maxOf(0, c.maxWidth - 2 * margin)
                val p = m.measure(c.copy(minWidth = 0, minHeight = 0, maxWidth = maxW))
                val gap = 36 * density.density
                val above = frame.top - p.height - gap
                val y = if (above > 4 * density.density) above else frame.bottom + 8 * density.density
                val pos = SelectionMenuPlacement.place(frame.left, y, p.width, p.height, c.maxWidth, c.maxHeight, margin)
                layout(c.maxWidth, c.maxHeight) { p.place(pos.first, pos.second) }
            }
            .testTag("selection.menu"),
    ) {
      Column {
        FlowRow(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.Center) {
            @Composable
            fun action(icon: ImageVector, label: String, tag: String, onClick: () -> Unit) {
                IconButton(onClick, Modifier.testTag("selection.$tag")) { Icon(icon, label) }
            }
            if (single?.content is ElementContent.Text) {
                action(Icons.Outlined.Edit, "Editar texto", "editText") { view.editText(single.pageId, single.id) }
                action(Icons.Outlined.TextFields, "Estilo del texto", "textStyle") { onDialog(EditorDialog.TextStyle(single.pageId, single.id)) }
            }
            if (single?.content is ElementContent.Image) {
                action(Icons.Outlined.Crop, "Recortar", "crop") { onDialog(EditorDialog.Crop(single.pageId, single.id)) }
                action(Icons.Outlined.RotateRight, "Girar 90°", "rotate") { model.rotateSelection(90.0) }
            }
            if (els.any { HandwritingLayout.inkPoints(it) != null }) {
                action(AppIcons.handwriting, "Convertir a texto", "convert") {
                    val ids = els.filter { HandwritingLayout.inkPoints(it) != null }.map { it.id }
                    val pageId = els.first().pageId
                    if (HandwritingModel.ready) onDialog(EditorDialog.Convert(pageId, ids)) else onDialog(EditorDialog.HandwritingConsent)
                }
            }
            if (els.any { it.content !is ElementContent.Image }) action(Icons.Outlined.Palette, "Color", "color") { onDialog(EditorDialog.SelectionColor) }
            if (els.any { it.content is ElementContent.Stroke }) action(Icons.Outlined.LineWeight, "Grosor", "width") { onDialog(EditorDialog.SelectionWidth) }
            action(Icons.Outlined.ContentCopy, "Copiar", "copy") {
                model.copySelection()
                scope.launch { model.selectionImage()?.let(host.copyImage) }
                model.message("Copiado")
            }
            action(Icons.Outlined.ContentCut, "Cortar", "cut") { model.cutSelection() }
            action(Icons.Outlined.FileCopy, "Duplicar", "duplicate") { model.duplicateSelection() }
            action(Icons.Outlined.Screenshot, "Captura", "capture") {
                scope.launch {
                    val png = model.selectionImage()
                    if (png != null) { host.copyImage(png); model.message("Captura copiada como imagen") }
                }
            }
            action(Icons.Outlined.Delete, "Eliminar", "delete") { model.deleteSelection() }
        }
        // A selected text box with more formulas than it caches (the rest show as TeX): the core's notice.
        val markdown = (single?.content as? ElementContent.Text)?.data?.markdown
        val notice = remember(markdown) { markdown?.let { dev.libreta.core.MathTypesetter.formulaNotice(it) } }
        if (notice != null) {
            Text(
                notice, Modifier.padding(start = 12.dp, end = 12.dp, bottom = 8.dp).widthIn(max = 320.dp).testTag("selection.formulaNotice"),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
      }
    }
}

/** Whether a swatch needs a visible ring: its contrast with the background (WCAG ratio) is under 1.6. */
object SwatchRing {
    private fun channel(c: Int): Double {
        val v = c / 255.0
        return if (v <= 0.03928) v / 12.92 else Math.pow((v + 0.055) / 1.055, 2.4)
    }

    fun luminance(argb: Int): Double =
        0.2126 * channel((argb shr 16) and 0xFF) + 0.7152 * channel((argb shr 8) and 0xFF) + 0.0722 * channel(argb and 0xFF)

    fun contrast(a: Int, b: Int): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
    }

    fun needsRing(color: Int, background: Int): Boolean = contrast(color, background) < 1.6
}

/** Where a floating menu goes inside its container (pixels): wanted position, kept `margin` inside every edge. */
object SelectionMenuPlacement {
    fun place(x: Float, y: Float, width: Int, height: Int, containerWidth: Int, containerHeight: Int, margin: Int): Pair<Int, Int> {
        val px = x.roundToInt().coerceAtMost(containerWidth - margin - width).coerceAtLeast(margin)
        val py = y.roundToInt().coerceAtMost(containerHeight - margin - height).coerceAtLeast(margin)
        return px to py
    }
}

@Suppress("unused")
private val keepStar = Icons.Outlined.Star
