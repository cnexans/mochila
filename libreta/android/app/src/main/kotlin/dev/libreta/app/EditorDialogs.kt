package dev.libreta.app

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.zIndex
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.AutoFixNormal
import androidx.compose.material.icons.outlined.Bookmark
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.FileCopy
import androidx.compose.material.icons.outlined.Gesture
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material.icons.outlined.StarBorder
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.background
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.libreta.core.ElementContent
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkTool
import dev.libreta.core.PagePosition
import dev.libreta.core.PaperChange
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGroup
import dev.libreta.core.PaperOrientation
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.Rect
import dev.libreta.core.SearchHit
import dev.libreta.core.TextAlign
import dev.libreta.core.TextFont
import dev.libreta.core.TextMode
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * Page thumbnails: a grid in the bottom sheet, a column in the side rail (large screens). Tap goes to the page; long
 * press and drag moves it (drop on another thumbnail), long press alone adds it to the selection («Páginas
 * seleccionadas»); actions on the selection (or the current page).
 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
fun PagesPanel(model: EditorModel, rail: Boolean, onPick: (Int) -> Unit, onDialog: (EditorDialog) -> Unit) {
    val state by model.state.collectAsState()
    val px = with(LocalDensity.current) { 120.dp.roundToPx() }
    val targets = if (state.selectedPages.isNotEmpty()) state.pages.filter { it.id in state.selectedPages }.map { it.id }
    else listOfNotNull(state.currentPage?.id)
    // «Todas / Marcadas», as on Mac and iPad: the bookmarked pages alone.
    var onlyBookmarked by remember { mutableStateOf(false) }
    val shown = state.pages.withIndex().filter { !onlyBookmarked || it.value.bookmarked }
    // The rail is narrow: its four page actions get equal, smaller buttons so none is squeezed.
    val actionSize = if (rail) 38.dp else 48.dp
    Column(if (rail) Modifier.width(168.dp).fillMaxHeight() else Modifier.fillMaxWidth().heightIn(max = 560.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(
                if (state.selectedPages.isEmpty()) "Páginas · ${state.pages.size}" else "${state.selectedPages.size} seleccionadas",
                Modifier.weight(1f).padding(8.dp), style = MaterialTheme.typography.titleSmall,
            )
            IconButton({ onDialog(EditorDialog.AddPage) }, Modifier.testTag("pages.add")) { Icon(Icons.Outlined.Add, "Añadir página") }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), horizontalArrangement = Arrangement.SpaceEvenly) {
            val first = targets.firstOrNull()
            val index = first?.let { model.pageIndex(it) } ?: -1
            IconButton({ first?.let { model.movePage(it, index - 1) } }, Modifier.size(actionSize), enabled = targets.size == 1 && index > 0) {
                Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Mover antes")
            }
            IconButton({ first?.let { model.movePage(it, index + 1) } }, Modifier.size(actionSize), enabled = targets.size == 1 && index in 0 until state.pages.size - 1) {
                Icon(Icons.AutoMirrored.Outlined.ArrowForward, "Mover después")
            }
            IconButton({ first?.let { model.duplicatePage(it) } }, Modifier.size(actionSize), enabled = targets.size == 1) { Icon(Icons.Outlined.FileCopy, "Duplicar página") }
            IconButton({ model.deletePages(targets); model.clearPageSelection() }, enabled = targets.isNotEmpty() && targets.size < state.pages.size,
                modifier = Modifier.size(actionSize).testTag("pages.delete")) { Icon(Icons.Outlined.Delete, "Eliminar páginas") }
        }
        // Whole words only: when both chips do not fit (the 168 dp rail, large fonts) the second goes to its own line
        // (review round 4: «Marcadas» broke as «Marc / adas» in the rail).
        FlowRow(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            FilterChip(!onlyBookmarked, { onlyBookmarked = false }, { Text("Todas", maxLines = 1, softWrap = false) }, modifier = Modifier.testTag("pages.all"))
            FilterChip(onlyBookmarked, { onlyBookmarked = true }, { Text("Marcadas", maxLines = 1, softWrap = false) }, modifier = Modifier.testTag("pages.bookmarked"))
        }
        HorizontalDivider()
        val grid = rememberLazyGridState()
        // Opened at a page other than the first (a package received from Lecturas, a search result): that page's
        // thumbnail shows, not the top of the grid.
        LaunchedEffect(grid) {
            val at = shown.indexOfFirst { it.index == state.currentIndex }
            if (at > 0) grid.scrollToItem(at)
        }
        // Drag to reorder (docs/SPEC.md "Thumbnails"): long press lifts a page, dropping it on another thumbnail moves it
        // there (one undo step). A long press without moving picks the page («Páginas seleccionadas»).
        var dragging by remember { mutableStateOf<String?>(null) }
        var dragOffset by remember { mutableStateOf(Offset.Zero) }
        var dropIndex by remember { mutableStateOf<Int?>(null) }
        fun indexAt(p: Offset): Int? {
            val items = grid.layoutInfo.visibleItemsInfo
            // Grid positions → page indices (the grid may show the bookmarked pages only).
            items.firstOrNull { p.x >= it.offset.x && p.x < it.offset.x + it.size.width && p.y >= it.offset.y && p.y < it.offset.y + it.size.height }
                ?.let { return shown.getOrNull(it.index)?.index }
            return items.minByOrNull { (it.offset.x + it.size.width / 2f - p.x).let { d -> d * d } + (it.offset.y + it.size.height / 2f - p.y).let { d -> d * d } }
                ?.let { shown.getOrNull(it.index)?.index }
        }
        LazyVerticalGrid(
            GridCells.Adaptive(if (rail) 140.dp else 104.dp), Modifier.fillMaxWidth().testTag("pages.grid"), state = grid,
            contentPadding = PaddingValues(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (shown.isEmpty()) item(span = { androidx.compose.foundation.lazy.grid.GridItemSpan(maxLineSpan) }) {
                Text("Ninguna página tiene marcador", Modifier.padding(8.dp).testTag("pages.noBookmarks"), style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            items(shown, key = { it.value.id }) { (i, page) ->
                val selected = page.id in state.selectedPages
                val current = i == state.currentIndex
                val lifted = dragging == page.id
                val currentIndex by rememberUpdatedState(i)
                val pick: () -> Unit = { if (model.state.value.selectedPages.isNotEmpty()) model.togglePageSelected(page.id) else onPick(currentIndex) }
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    modifier = Modifier
                        .zIndex(if (lifted) 1f else 0f)
                        .graphicsLayer {
                            if (lifted) { translationX = dragOffset.x; translationY = dragOffset.y; scaleX = 1.06f; scaleY = 1.06f; alpha = 0.9f }
                        }
                        .pointerInput(page.id) {
                            // The long press belongs to the drag below: no tap after it.
                            detectTapGestures(onTap = { pick() }, onLongPress = {})
                        }
                        .pointerInput(page.id) {
                            var origin = Offset.Zero
                            detectDragGesturesAfterLongPress(
                                onDragStart = { at ->
                                    val info = grid.layoutInfo.visibleItemsInfo.firstOrNull { it.key == page.id }
                                    origin = (info?.offset?.let { Offset(it.x.toFloat(), it.y.toFloat()) } ?: Offset.Zero) + at
                                    dragging = page.id
                                    dragOffset = Offset.Zero
                                    dropIndex = null
                                },
                                onDrag = { change, amount ->
                                    change.consume()
                                    dragOffset += amount
                                    dropIndex = indexAt(origin + dragOffset)
                                },
                                onDragEnd = {
                                    val to = dropIndex
                                    val moved = dragOffset.getDistance() > viewConfiguration.touchSlop
                                    dragging = null
                                    dragOffset = Offset.Zero
                                    dropIndex = null
                                    if (!moved) model.togglePageSelected(page.id)
                                    else if (to != null && to != currentIndex) model.movePage(page.id, to)
                                },
                                onDragCancel = { dragging = null; dragOffset = Offset.Zero; dropIndex = null },
                            )
                        }
                        .semantics {
                            contentDescription = "Página ${i + 1}" + (if (page.bookmarked) ", con marcador" else "") + (if (selected) ", seleccionada" else "")
                            onClick("Ir a la página") { pick(); true }
                            onLongClick(if (selected) "Quitar de la selección" else "Seleccionar") { model.togglePageSelected(page.id); true }
                        }
                        .testTag("page:${i + 1}"),
                ) {
                    Box {
                        PageThumbnail(
                            model.render, page, px, "${page.updatedAt}|${model.version(page.id)}",
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(4.dp))
                                .border(
                                    if (selected || current || dropIndex == i && !lifted) 3.dp else 1.dp,
                                    if (dropIndex == i && !lifted) MaterialTheme.colorScheme.tertiary
                                    else if (selected) MaterialTheme.colorScheme.primary else if (current) MaterialTheme.colorScheme.secondary else Color(0x22000000),
                                    RoundedCornerShape(4.dp),
                                ),
                        )
                        if (page.bookmarked) Icon(Icons.Outlined.Bookmark, null, Modifier.align(Alignment.TopEnd).size(18.dp), tint = Color(0xFFC8352E))
                    }
                    Text("${i + 1}", style = MaterialTheme.typography.labelMedium)
                }
            }
        }
    }
}

/** «Más colores»: the 12-color palette, recents, hue/saturation/brightness and hex; star = favorite. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ColorPickerDialog(current: String, tools: ToolSettings, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    val start = android.graphics.Color.parseColor(current.take(7))
    val hsv = FloatArray(3).also { android.graphics.Color.colorToHSV(start, it) }
    var h by remember { mutableFloatStateOf(hsv[0]) }
    var s by remember { mutableFloatStateOf(hsv[1]) }
    var v by remember { mutableFloatStateOf(hsv[2]) }
    var hex by remember { mutableStateOf(current.take(7).uppercase()) }
    fun fromHsv() {
        hex = String.format("#%06X", android.graphics.Color.HSVToColor(floatArrayOf(h, s, v)) and 0xFFFFFF)
    }
    fun setHex(value: String) {
        hex = value
        InkPalette.normalized(value)?.let { n ->
            val out = FloatArray(3)
            android.graphics.Color.colorToHSV(android.graphics.Color.parseColor(n), out)
            h = out[0]; s = out[1]; v = out[2]
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Más colores") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).testTag("colorPicker")) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    for (c in InkPalette.colors) Swatch(c.hex, c.name, hex.equals(c.hex, true), 40.dp) { setHex(c.hex) }
                }
                if (tools.recentColors.isNotEmpty()) {
                    Text("Recientes", Modifier.padding(top = 12.dp), style = MaterialTheme.typography.labelLarge)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        for (c in tools.recentColors) Swatch(c, InkPalette.name(c), hex.equals(c, true), 36.dp) { setHex(c) }
                    }
                }
                Text("Tono", Modifier.padding(top = 12.dp), style = MaterialTheme.typography.labelLarge)
                Slider(h, { h = it; fromHsv() }, valueRange = 0f..360f, modifier = Modifier.semantics { contentDescription = "Tono" })
                Text("Saturación", style = MaterialTheme.typography.labelLarge)
                Slider(s, { s = it; fromHsv() }, modifier = Modifier.semantics { contentDescription = "Saturación" })
                Text("Brillo", style = MaterialTheme.typography.labelLarge)
                Slider(v, { v = it; fromHsv() }, modifier = Modifier.semantics { contentDescription = "Brillo" })
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Swatch(InkPalette.normalized(hex) ?: "#000000", "Color elegido", true, 44.dp) {}
                    OutlinedTextField(hex, ::setHex, singleLine = true, label = { Text("Hex") }, modifier = Modifier.weight(1f).testTag("colorPicker.hex"))
                    val normalized = InkPalette.normalized(hex)
                    val fav = normalized != null && normalized in tools.favoriteColors
                    IconButton({ normalized?.let(Tools::toggleFavoriteColor) }, enabled = normalized != null) {
                        Icon(if (fav) Icons.Outlined.Star else Icons.Outlined.StarBorder, if (fav) "Quitar de favoritos" else "Añadir a favoritos")
                    }
                }
            }
        },
        confirmButton = {
            TextButton({ InkPalette.normalized(hex)?.let(onPick) }, enabled = InkPalette.normalized(hex) != null, modifier = Modifier.testTag("dialog.confirm")) { Text("Usar") }
        },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** «Grosor» of selected strokes. */
@Composable
fun WidthDialog(onDismiss: () -> Unit, onPick: (Double) -> Unit) {
    var w by remember { mutableFloatStateOf(2f) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Grosor") },
        text = {
            Column {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (p in InkGeometry.widthPresets(InkTool.BALLPOINT) + InkGeometry.widthPresets(InkTool.MARKER)) {
                        FilterChip(w.toDouble() == p, { w = p.toFloat() }, { Text(Formatting.points(p)) })
                    }
                }
                Slider(w, { w = (it * 10).roundToInt() / 10f }, valueRange = 0.2f..24f, modifier = Modifier.semantics { contentDescription = "Grosor en puntos" })
                Text(Formatting.points(w.toDouble()))
            }
        },
        confirmButton = { TextButton({ onPick(w.toDouble()) }, Modifier.testTag("dialog.confirm")) { Text("Aplicar") } },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/**
 * Template, paper color, margin, size and orientation of «Añadir página» and «Cambiar papel». Everything wraps (a phone's
 * dialog is narrow): the four paper colors are circular swatches with their names, as in the new-notebook sheet.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PaperFields(model: EditorModel, paper: PaperSpec, showSize: Boolean, onChange: (PaperSpec) -> Unit) {
    Text("Plantilla", style = MaterialTheme.typography.labelLarge)
    for (group in PaperGroup.entries) {
        PaperGroupHeading(group)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (t in group.templates) {
                val selected = paper.template == t
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.width(68.dp)) {
                    PaperPreview(
                        model.render, PaperSpec.standard(t, templatePreviewColor(paper.color), PaperSize.A5), 52.dp,
                        Modifier.width(52.dp).border(if (selected) 3.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else Color(0x22000000))
                            .clickable { onChange(paper.choosingTemplate(t)) }
                            .semantics { contentDescription = templateName(t) + if (selected) ", seleccionada" else "" }
                            .testTag("paperTemplate:" + t.raw),
                    )
                    Text(
                        t.displayName, style = templateLabelStyle(), maxLines = 2, textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }
    }
    Text("Color de hoja", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
        for (c in PaperColor.values()) {
            val selected = paper.color == c
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Box(
                    Modifier.size(40.dp).clip(androidx.compose.foundation.shape.CircleShape)
                        .background(Color(dev.libreta.core.PaperPalette.colors(c).paper.argb))
                        .border(if (selected) 3.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, androidx.compose.foundation.shape.CircleShape)
                        .clickable { onChange(paper.with(color = c)) }
                        .semantics { contentDescription = c.displayName; role = androidx.compose.ui.semantics.Role.RadioButton; this.selected = selected }
                        .testTag("paperColor:" + c.raw),
                )
                Text(c.displayName, style = MaterialTheme.typography.labelSmall)
            }
        }
    }
    MarginToggle(paper, Modifier.testTag("paper.margin"), onChange)
    if (showSize) {
        Text("Tamaño", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (sz in PaperSize.standard) FilterChip(paper.size == sz, { onChange(paper.with(size = sz)) }, { Text(sz.displayName) },
                modifier = Modifier.testTag("paperSize:" + sz.displayName))
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (o in PaperOrientation.values()) FilterChip(paper.orientation == o, { onChange(paper.with(orientation = o)) }, { Text(o.displayName) })
        }
    }
}

/**
 * The paper color template previews are drawn on: the chosen one, except black, where the thin dark rules vanish at
 * thumbnail size and the templates would look alike (white shows their geometry).
 */
fun templatePreviewColor(c: PaperColor): PaperColor = if (c == PaperColor.BLACK) PaperColor.WHITE else c

/** Template names under their previews: small, on up to two lines, hyphenated in Spanish when a word is too long. */
@Composable
fun templateLabelStyle() = MaterialTheme.typography.labelSmall.copy(
    hyphens = androidx.compose.ui.text.style.Hyphens.Auto,
    localeList = androidx.compose.ui.text.intl.LocaleList("es"),
    letterSpacing = androidx.compose.ui.unit.TextUnit.Unspecified,
)

/**
 * One choice of a radio group: the button and its label are one selectable row (Material's pattern), so TalkBack reads
 * «Al final, botón de selección» and a tap anywhere on the row picks it (review round 4: the buttons had no label).
 */
@Composable
fun RadioRow(label: String, selected: Boolean, modifier: Modifier = Modifier, enabled: Boolean = true, onSelect: () -> Unit) {
    Row(
        modifier.fillMaxWidth().heightIn(min = 48.dp)
            .selectable(selected, enabled = enabled, role = androidx.compose.ui.semantics.Role.RadioButton, onClick = onSelect)
            .padding(end = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected, onClick = null, enabled = enabled, modifier = Modifier.padding(horizontal = 12.dp))
        Text(label, color = if (enabled) Color.Unspecified else MaterialTheme.colorScheme.onSurface.copy(alpha = 0.38f))
    }
}

/** «Añadir página»: template for the new page, after the current one or at the end. */
@Composable
fun AddPageDialog(model: EditorModel, onDismiss: () -> Unit) {
    val state by model.state.collectAsState()
    var paper by remember { mutableStateOf(state.currentPage?.paper?.takeIf { state.currentPage?.background == dev.libreta.core.PageBackground.None } ?: state.notebook.defaultPaper) }
    var atEnd by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Añadir página") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                PaperFields(model, paper, showSize = true) { paper = it }
                RadioRow("Después de esta página", !atEnd, Modifier.testTag("addPage.after")) { atEnd = false }
                RadioRow("Al final", atEnd, Modifier.testTag("addPage.end")) { atEnd = true }
            }
        },
        confirmButton = {
            TextButton({
                val cur = state.currentPage?.id
                model.addPage(if (atEnd || cur == null) PagePosition.End else PagePosition.After(cur), paper)
                onDismiss()
            }, Modifier.testTag("dialog.confirm")) { Text("Añadir") }
        },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** «Cambiar papel»: template / color / size / orientation for this page, the selected pages or the whole notebook. */
@Composable
fun PaperDialog(model: EditorModel, onDismiss: () -> Unit) {
    val state by model.state.collectAsState()
    val start = state.currentPage?.paper ?: state.notebook.defaultPaper
    var paper by remember { mutableStateOf(start) }
    var scope by remember { mutableStateOf(PaperScope.PAGE) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Cambiar papel") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).testTag("paperDialog")) {
                PaperFields(model, paper, showSize = true) { paper = it }
                Text("Aplicar a", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
                for (s in PaperScope.values()) {
                    val enabled = s != PaperScope.SELECTED || state.selectedPages.isNotEmpty()
                    RadioRow(s.displayName, scope == s, Modifier.testTag("paperScope:" + s.name), enabled) { scope = s }
                }
                Text("El contenido no se mueve. Las páginas de PDF conservan su tamaño.", style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = {
            TextButton({
                val change = PaperChange(
                    template = paper.template.takeIf { it != start.template || scope != PaperScope.PAGE },
                    color = paper.color.takeIf { it != start.color || scope != PaperScope.PAGE },
                    size = paper.size.takeIf { it != start.size },
                    orientation = paper.orientation.takeIf { it != start.orientation },
                    margin = paper.margin.takeIf { it != start.margin || scope != PaperScope.PAGE },
                )
                model.setPaper(change, scope)
                onDismiss()
            }, Modifier.testTag("dialog.confirm")) { Text("Aplicar") }
        },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** «Exportar»: PDF (all / this page), image of this page, `.libreta` (share or save). */
@Composable
fun ExportDialog(vm: AppViewModel, model: EditorModel, host: AppHost, onDismiss: () -> Unit) {
    val state by model.state.collectAsState()
    val page = state.currentPage
    // The work runs in the view model's scope: this dialog (and its coroutine scope) is gone once it is dismissed.
    fun go(label: String, work: suspend (progress: (Int, Int) -> Unit) -> Pair<java.io.File, String>) {
        onDismiss()
        vm.runExport(label, host.share, work)
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Exportar") },
        text = {
            Column(Modifier.testTag("exportDialog")) {
                TextButton({ go("PDF") { p -> vm.exportPdf(model.notebookId, emptyList(), p) to "application/pdf" } }, Modifier.testTag("export.pdf")) { Text("PDF · toda la libreta") }
                if (page != null) {
                    TextButton({ go("PDF") { p -> vm.exportPdf(model.notebookId, listOf(page.id), p) to "application/pdf" } }, Modifier.testTag("export.pdfPage")) { Text("PDF · esta página") }
                    TextButton({ go("PNG") { vm.exportImage(model.notebookId, page.id, ImageFormat.PNG) to "image/png" } }, Modifier.testTag("export.png")) { Text("PNG · esta página") }
                    TextButton({ go("JPEG") { vm.exportImage(model.notebookId, page.id, ImageFormat.JPEG) to "image/jpeg" } }, Modifier.testTag("export.jpeg")) { Text("JPEG · esta página") }
                }
                if (state.selectedPages.isNotEmpty()) {
                    val ids = state.pages.filter { it.id in state.selectedPages }.map { it.id }
                    TextButton({ go("PDF") { p -> vm.exportPdf(model.notebookId, ids, p) to "application/pdf" } }) { Text("PDF · páginas seleccionadas") }
                }
                HorizontalDivider()
                TextButton({ go(".libreta") { vm.exportLibreta(model.notebookId) to Exports.LIBRETA_MIME } }, Modifier.testTag("export.libreta")) { Text("Compartir .libreta") }
                TextButton({ onDismiss(); host.saveLibreta(model.notebookId, state.notebook.title) }) { Text("Guardar .libreta en Archivos") }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** Search in this notebook (typed text and PDF text). */
@Composable
fun SearchDialog(model: EditorModel, onDismiss: () -> Unit) {
    var query by remember { mutableStateOf("") }
    var hits by remember { mutableStateOf<List<SearchHit>>(emptyList()) }
    LaunchedEffect(query) {
        kotlinx.coroutines.delay(150)
        hits = if (query.isBlank()) emptyList() else model.search(query)
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Buscar en la libreta") },
        text = {
            Column {
                OutlinedTextField(query, { query = it }, singleLine = true, placeholder = { Text("Texto o PDF") }, modifier = Modifier.fillMaxWidth().testTag("editorSearch.field"))
                LazyColumn(Modifier.heightIn(max = 360.dp)) {
                    items(hits) { hit ->
                        Column(Modifier.fillMaxWidth().clickable {
                            val i = hit.pageId?.let { model.pageIndex(it) } ?: -1
                            if (i >= 0) model.goToPage(i)
                            onDismiss()
                        }.padding(vertical = 8.dp)) {
                            Text("Página ${hit.pageNumber ?: "?"}", style = MaterialTheme.typography.titleSmall)
                            Snippet(hit)
                        }
                    }
                    if (query.isNotBlank() && hits.isEmpty()) item { Text("Sin resultados", Modifier.padding(8.dp)) }
                }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onDismiss) { Text("Cerrar") } },
    )
}

/** «Recortar»: margins of the image in percent; «Restablecer» shows it whole again. */
@Composable
fun CropDialog(model: EditorModel, pageId: String, elementId: String, onDismiss: () -> Unit) {
    val e = model.loadedElements(pageId).firstOrNull { it.id == elementId }
    val img = (e?.content as? ElementContent.Image)?.data
    val size = img?.let { model.render.assets.imageSize(it.assetId) }
    if (img == null || size == null) { onDismiss(); return }
    val w = size.first.toDouble()
    val h = size.second.toDouble()
    val c = img.crop ?: Rect(0.0, 0.0, w, h)
    var l by remember { mutableFloatStateOf((c.x / w).toFloat()) }
    var t by remember { mutableFloatStateOf((c.y / h).toFloat()) }
    var r by remember { mutableFloatStateOf(((w - c.x - c.w) / w).toFloat()) }
    var b by remember { mutableFloatStateOf(((h - c.y - c.h) / h).toFloat()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Recortar imagen") },
        text = {
            Column {
                @Composable
                fun side(name: String, value: Float, set: (Float) -> Unit) {
                    Text("$name · ${(value * 100).roundToInt()} %", style = MaterialTheme.typography.labelLarge)
                    Slider(value, set, valueRange = 0f..0.45f, modifier = Modifier.semantics { contentDescription = "Recorte $name" })
                }
                side("Izquierda", l) { l = it }
                side("Arriba", t) { t = it }
                side("Derecha", r) { r = it }
                side("Abajo", b) { b = it }
            }
        },
        confirmButton = {
            TextButton({
                val crop = Rect(l * w, t * h, (1 - l - r) * w, (1 - t - b) * h)
                model.cropImage(pageId, elementId, if (l == 0f && t == 0f && r == 0f && b == 0f) null else crop)
                onDismiss()
            }, Modifier.testTag("dialog.confirm")) { Text("Recortar") }
        },
        dismissButton = {
            Row {
                TextButton({ model.cropImage(pageId, elementId, null); onDismiss() }) { Text("Restablecer") }
                TextButton(onDismiss) { Text("Cancelar") }
            }
        },
    )
}

/** Style of a text box: font, size, color, alignment, Markdown or plain. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TextStyleDialog(model: EditorModel, pageId: String, elementId: String, onDismiss: () -> Unit) {
    val e = model.loadedElements(pageId).firstOrNull { it.id == elementId }
    val data = (e?.content as? ElementContent.Text)?.data
    if (data == null) { onDismiss(); return }
    var font by remember { mutableStateOf(data.font) }
    var size by remember { mutableFloatStateOf(data.size.toFloat()) }
    var color by remember { mutableStateOf(data.color.take(7).uppercase()) }
    var align by remember { mutableStateOf(data.align) }
    var mode by remember { mutableStateOf(data.mode) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Estilo del texto") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text("Fuente", style = MaterialTheme.typography.labelLarge)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    for ((f, n) in listOf(TextFont.SYSTEM to "Sistema", TextFont.SERIF to "Serif", TextFont.MONO to "Mono", TextFont.HAND to "Manuscrita")) {
                        FilterChip(font == f, { font = f }, { Text(n) })
                    }
                }
                Text("Tamaño · ${size.roundToInt()} pt", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
                Slider(size, { size = it.roundToInt().toFloat() }, valueRange = 8f..72f, modifier = Modifier.semantics { contentDescription = "Tamaño del texto" })
                Text("Color", style = MaterialTheme.typography.labelLarge)
                FlowRow {
                    for (c in InkPalette.colors) Swatch(c.hex, c.name, color.equals(c.hex, true), 36.dp) { color = c.hex }
                }
                Text("Alineación", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    for ((a, n) in listOf(TextAlign.LEFT to "Izquierda", TextAlign.CENTER to "Centro", TextAlign.RIGHT to "Derecha", TextAlign.JUSTIFY to "Justificado")) {
                        FilterChip(align == a, { align = a }, { Text(n) })
                    }
                }
                Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilterChip(mode == TextMode.MARKDOWN, { mode = TextMode.MARKDOWN }, { Text("Markdown") })
                    FilterChip(mode == TextMode.PLAIN, { mode = TextMode.PLAIN }, { Text("Texto simple") })
                }
            }
        },
        confirmButton = {
            TextButton({
                model.restyleText(elementId, pageId) { it.copy(font = font, size = size.toDouble(), color = "${color}FF", align = align, mode = mode) }
                onDismiss()
            }, Modifier.testTag("dialog.confirm")) { Text("Aplicar") }
        },
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

/** «Insertar PDF»: its pages after the current one or at the end. */
@Composable
fun InsertPdfDialog(vm: AppViewModel, model: EditorModel, host: AppHost, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    fun pick(atEnd: Boolean) {
        onDismiss()
        host.pickPdf { uri ->
            scope.launch {
                // Copied to a temporary file (not read whole into memory here); the model reads it on the store thread.
                val file = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    runCatching {
                        val f = Documents.tempFile(vm.getApplication(), "pdf")
                        Documents.open(vm.getApplication(), uri).use { input ->
                            Documents.copy(input, f, dev.libreta.core.PdfLimits.MAX_BYTES.toLong(), dev.libreta.core.PdfImporter.TOO_LARGE)
                        }
                        f
                    }
                }
                file.onSuccess { model.insertPdf(it, atEnd, deleteAfter = true) }.onFailure { model.message(Formatting.error(it, "No se pudo leer el PDF")) }
            }
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Insertar PDF") },
        text = {
            Column {
                TextButton({ pick(false) }) { Text("Después de esta página") }
                TextButton({ pick(true) }) { Text("Al final") }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onDismiss) { Text("Cancelar") } },
    )
}

