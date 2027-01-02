package dev.lienzo.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredHeight
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Category
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.FilterNone
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.Output
import androidx.compose.material.icons.outlined.Polyline
import androidx.compose.material.icons.outlined.Tag
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isCtrlPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.SemanticsPropertyReceiver
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import dev.lienzo.core.BoardListEntry
import dev.lienzo.core.Connection
import dev.lienzo.core.ConnectionPoint
import dev.lienzo.core.ConnectionStyle
import dev.lienzo.core.ElementLook
import dev.lienzo.core.Geometry
import dev.lienzo.core.Item
import dev.lienzo.core.ItemColor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Placement
import dev.lienzo.core.Rect
import dev.lienzo.core.look
import dev.lienzo.core.fontScale
import dev.lienzo.core.TextScale
import dev.mochila.sync.Sha256Hex
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.max
import kotlin.math.roundToInt

private const val MIN_CARD_WIDTH = 80f
private const val MAX_CARD_WIDTH = 2400f
private const val MIN_CARD_HEIGHT = 36f

/** Canvas camera, exposed to UI tests (pinch zoom / pan assertions). */
val CanvasViewportKey = SemanticsPropertyKey<Viewport>("CanvasViewport")
var SemanticsPropertyReceiver.canvasViewport by CanvasViewportKey

/** Per-board canvas state (camera, selection, editing, connect mode); kept while the app runs. */
@Stable
class CanvasController(val boardId: String) {
    var viewport by mutableStateOf(Viewport())
    var initialized by mutableStateOf(false)
    var size by mutableStateOf(IntSize.Zero)
    var density = 1f
    var selectedId by mutableStateOf<String?>(null)
    var editingId by mutableStateOf<String?>(null)
    var connecting by mutableStateOf(false)
    var connectSource by mutableStateOf<String?>(null)
    var flashId by mutableStateOf<String?>(null)

    /** Connection whose bend points are shown and can be dragged. */
    var bendingId by mutableStateOf<String?>(null)

    /** Displayed frame of a card (measured height included); set by the canvas on screen. */
    var frameOf: (String) -> Rect? = { null }

    /** World point at the centre of the visible canvas (new cards go there). */
    fun visibleCenter(): Pair<Double, Double> =
        if (size.width == 0) 0.0 to 0.0 else viewport.toWorld(size.width / 2f, size.height / 2f, density)

    fun startConnect(source: String? = null) {
        connecting = true
        bendingId = null
        connectSource = source
        editingId = null
    }

    fun cancelConnect() {
        connecting = false
        connectSource = null
    }

    /** Fits the whole board on screen. */
    fun fit(items: List<Item>) {
        val bounds = Rect.boundingBox(Geometry.frames(items).values.toList())
        viewport = Viewport.fit(bounds, size.width, size.height, density)
        initialized = true
    }

    /** Shows those cards of `items` (the ones a template just added). */
    fun fit(items: List<Item>, ids: Set<String>) {
        val frames = Geometry.frames(items)
        val bounds = Rect.boundingBox(frames.filterKeys { it in ids }.values.toList()) ?: return
        viewport = Viewport.fit(bounds, size.width, size.height, density)
        initialized = true
    }
}

/** Screen-level actions the canvas asks for (dialogs, intents, clipboard). */
class CanvasUi(
    val onOpenUrl: (String) -> Unit,
    val onPlayVideo: (Item) -> Unit,
    val onOpenExternal: (Item) -> Unit,
    val onViewImage: (Item) -> Unit,
    val onEditTitle: (Item) -> Unit,
    /** «Convertir en…» on a note: choose the element it becomes. */
    val onConvert: (Item) -> Unit,
    val onConnectionTap: (Connection) -> Unit,
    val onWikiLink: (String) -> Unit,
    val onCopy: (label: String, text: String) -> Unit,
)

private data class DragState(val startVersion: Int, val offset: Offset, val active: Boolean)
/** What a resize changes: the size of a card; the letters and width of free text together; only the width free text wraps at. */
private enum class ResizeMode { SIZE, SCALE, WRAP }

/**
 * [height]: only for notes with a look (their minimum height); [startHeight]: when the drag began.
 * Free text ([ResizeMode.SCALE], [ResizeMode.WRAP]): the pointer moved by ([dx], [dy]) from the start; [fontSize] and
 * [factor] are the scaled ones; [x] the left edge while it is dragged (the right edge stays).
 */
private data class ResizeState(
    val startVersion: Int, val width: Float, val active: Boolean, val height: Float? = null, val startHeight: Float = height ?: 0f,
    val mode: ResizeMode = ResizeMode.SIZE, val startWidth: Float = width, val dx: Float = 0f, val dy: Float = 0f,
    val startFontSize: Double? = null, val fontSize: Double? = startFontSize, val factor: Double = 1.0, val startX: Float = 0f, val x: Float? = null,
)
private data class CardMenuState(val itemId: String, val at: Offset)

/**
 * The infinite board: dotted background, connections, cards. Touch: one finger drags a card or pans the
 * background; two fingers pan and pinch-zoom anywhere; double tap on empty space creates a note; long press
 * opens the card menu. S Pen and mouse act as a pointer (hover highlights the card under the pen).
 */
@Composable
fun BoardCanvas(
    view: BoardView,
    controller: CanvasController,
    boards: List<BoardListEntry>,
    vm: LibraryViewModel,
    focus: FocusRequest?,
    ui: CanvasUi,
    modifier: Modifier = Modifier,
    /** «Ampliar selección» on an out-of-selection board or ref card: the pair that offers its target. */
    onExtendSelection: (Sha256Hex) -> Unit = {},
    /** Link/video cards whose preview is being fetched. */
    loadingPreviews: Set<String> = emptySet(),
) {
    val density = LocalDensity.current.density
    controller.density = density
    val colors = LocalLienzoColors.current
    val focusManager = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val boardId = view.board.id
    val sizes = remember(boardId) { mutableStateMapOf<String, IntSize>() }
    val drags = remember(boardId) { mutableStateMapOf<String, DragState>() }
    val resizes = remember(boardId) { mutableStateMapOf<String, ResizeState>() }
    var menu by remember(boardId) { mutableStateOf<CardMenuState?>(null) }
    var bend by remember(boardId) { mutableStateOf<BendState?>(null) }
    val currentView by rememberUpdatedState(view)
    // Sync: a board card or ref whose target is outside a pair's selection shows «Fuera de la selección» (PRD «First use»).
    val syncState by remember { dev.lienzo.app.sync.SyncServices.service().state }.collectAsState()
    /** The paired device that offers [target] when it is outside the selection (null: inside or not synced). */
    fun outOfSelectionPeer(target: String?): Sha256Hex? =
        if (target == null || syncState.outOfSelection.isEmpty()) null
        else dev.lienzo.app.sync.SyncServices.wireId(target)?.let { syncState.outOfSelection[it] }

    // MARK: geometry (world units = dp)

    fun heightOf(item: Item): Double = sizes[item.id]?.let { it.height / density.toDouble() } ?: item.estimatedHeight
    fun widthOf(item: Item): Double = resizes[item.id]?.takeIf { it.active || it.startVersion == item.version }?.width?.toDouble() ?: item.w
    fun lookOf(id: String): ElementLook? = currentView.itemsById[id]?.look
    /** Stored or being dragged; the card grows past it when its text does not fit. Null: automatic. */
    fun minHeightOf(item: Item): Double? {
        val r = resizes[item.id]?.takeIf { it.active || it.startVersion == item.version }
        if (r?.mode == ResizeMode.SCALE) return item.h?.let { it * r.factor }
        return r?.height?.toDouble() ?: item.h
    }
    /** Free text being scaled is drawn at the size it will have. */
    fun fontScaleOf(item: Item): Double =
        resizes[item.id]?.takeIf { (it.active || it.startVersion == item.version) && it.mode == ResizeMode.SCALE }?.let { TextScale.factor(it.fontSize) } ?: item.fontScale
    fun offsetOf(item: Item): Offset {
        val drag = drags[item.id]?.takeIf { it.active || it.startVersion == item.version }?.offset ?: Offset.Zero
        // The left edge of free text follows its wrap handle.
        val wrapX = resizes[item.id]?.takeIf { (it.active || it.startVersion == item.version) && it.mode == ResizeMode.WRAP }?.x
        return if (wrapX == null) drag else drag + Offset((wrapX - item.x).toFloat(), 0f)
    }

    fun frame(item: Item, v: BoardView = currentView): Rect? {
        val parent = item.parentItemId?.let { v.itemsById[it] }
        if (parent != null) {
            val col = frame(parent, v) ?: return null
            var y = col.y + ColumnHeaderHeight
            for (c in v.columnChildren[parent.id].orEmpty()) {
                val h = heightOf(c)
                if (c.id == item.id) {
                    val o = offsetOf(item)
                    return Rect(col.x + Geometry.COLUMN_INSET + o.x, y + o.y, col.w - 2 * Geometry.COLUMN_INSET, h)
                }
                y += h + Geometry.COLUMN_SPACING
            }
            return null
        }
        val o = offsetOf(item)
        return Rect(item.x + o.x, item.y + o.y, widthOf(item), heightOf(item))
    }

    SideEffect { controller.frameOf = { id -> currentView.itemsById[id]?.let { frame(it) } } }

    fun contains(r: Rect, x: Double, y: Double) = x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h

    /** Index in `column` for a card dropped at world y (cards whose centre is above it come first). */
    fun indexIn(column: Item, y: Double, excluding: String): Int =
        currentView.columnChildren[column.id].orEmpty().filter { it.id != excluding }
            .count { c -> frame(c)?.let { it.y + it.h / 2 < y } ?: false }

    fun scheduleCleanup(id: String) {
        scope.launch {
            delay(4000)
            drags[id]?.let { if (!it.active) drags.remove(id) }
            resizes[id]?.let { if (!it.active) resizes.remove(id) }
        }
    }

    /** Saves the released bend; it stays on screen until the store has it. */
    fun finishBend() {
        val released = bend?.copy(active = false) ?: return
        bend = released
        vm.bendConnection(released.connectionId, released.shape, released.points)
        scope.launch {
            delay(4000)
            if (bend === released) bend = null
        }
    }

    // Drop offsets that the store has caught up with (the card's version moved on).
    LaunchedEffect(view) {
        for ((id, d) in drags.toMap()) {
            val item = view.itemsById[id]
            if (!d.active && (item == null || item.version != d.startVersion)) drags.remove(id)
        }
        for ((id, r) in resizes.toMap()) {
            val item = view.itemsById[id]
            if (!r.active && (item == null || item.version != r.startVersion)) resizes.remove(id)
        }
        bend?.let { b -> if (view.connections.none { b.appliesTo(it) }) bend = null }
        if (controller.bendingId != null && view.connections.none { it.id == controller.bendingId }) controller.bendingId = null
        if (controller.selectedId != null && controller.selectedId !in view.itemsById) controller.selectedId = null
        if (controller.connectSource != null && controller.connectSource !in view.itemsById) controller.cancelConnect()
    }

    // MARK: focus / first fit

    LaunchedEffect(focus?.nonce, boardId, controller.size) {
        if (controller.size.width == 0) return@LaunchedEffect
        val f = focus?.takeIf { it.boardId == boardId }
        val target = f?.itemId?.let { view.itemsById[it] }
        when {
            target != null -> {
                val r = frame(target) ?: Rect(target.x, target.y, target.w, target.estimatedHeight)
                val base = if (controller.initialized) controller.viewport else Viewport()
                controller.viewport = base.copy(scale = max(base.scale, 0.8f)).centeredOn(r, controller.size.width, controller.size.height, density)
                controller.initialized = true
                controller.selectedId = target.id
                controller.flashId = target.id
                vm.focusHandled(f.nonce)
                delay(1800)
                if (controller.flashId == target.id) controller.flashId = null
            }
            !controller.initialized -> {
                controller.fit(view.items)
                f?.let { vm.focusHandled(it.nonce) }
            }
            f != null -> vm.focusHandled(f.nonce)
        }
    }

    // Keep the card being edited above the keyboard.
    LaunchedEffect(controller.editingId, controller.size) {
        val item = controller.editingId?.let { view.itemsById[it] } ?: return@LaunchedEffect
        val r = frame(item) ?: return@LaunchedEffect
        val (sx, sy) = controller.viewport.toScreen(r.x, r.y, density)
        val h = controller.size.height
        val w = controller.size.width
        var vp = controller.viewport
        if (sy < 0 || sy > h * 0.45f) vp = vp.panned(0f, h * 0.12f - sy)
        if (sx < 0 || sx > w * 0.6f) vp = vp.panned(w * 0.08f - sx, 0f)
        controller.viewport = vp
    }

    fun openItem(item: Item) {
        when (item.kind) {
            ItemKind.NOTE -> { controller.selectedId = item.id; controller.editingId = item.id }
            ItemKind.LINK -> item.content.url?.let(ui.onOpenUrl)
            ItemKind.VIDEO -> ui.onPlayVideo(item)
            ItemKind.IMAGE -> ui.onViewImage(item)
            ItemKind.BOARD -> item.content.linkedBoardId?.let { vm.openBoard(it) }
            ItemKind.REF -> vm.followRef(item)
            ItemKind.COLUMN -> ui.onEditTitle(item)
        }
    }

    fun tapCard(item: Item) {
        if (controller.connecting) {
            val source = controller.connectSource
            if (source == null) {
                controller.connectSource = item.id
            } else if (source != item.id) {
                vm.connect(source, item.id)
                controller.cancelConnect()
                controller.selectedId = item.id
            }
            return
        }
        if (controller.editingId != null && controller.editingId != item.id) focusManager.clearFocus()
        menu = null
        controller.bendingId = null
        controller.selectedId = item.id
    }

    fun finishDrag(item: Item) {
        val d = drags[item.id] ?: return
        drags[item.id] = d.copy(active = false)
        if (d.offset.getDistance() < 0.5f) {
            drags.remove(item.id)
            return
        }
        val v = currentView
        val r = frame(item, v) ?: return
        val cx = r.x + r.w / 2
        val cy = r.y + r.h / 2
        val parent = item.parentItemId?.let { v.itemsById[it] }
        val column = if (item.kind == ItemKind.COLUMN) null else v.topLevel.firstOrNull { c ->
            c.kind == ItemKind.COLUMN && c.id != item.id && frame(c, v)?.let { contains(it, cx, cy) } == true
        }
        when {
            column != null -> {
                val index = indexIn(column, cy, item.id)
                val currentIndex = v.columnChildren[column.id].orEmpty().indexOfFirst { it.id == item.id }
                if (parent?.id == column.id && index == currentIndex) drags.remove(item.id)
                else vm.moveIntoColumn(item.id, column.id, index)
            }
            parent != null -> vm.moveOutOfColumn(item.id, r.x, r.y)
            else -> vm.moveTo(item.id, item.x + d.offset.x, item.y + d.offset.y)
        }
        scheduleCleanup(item.id)
    }

    val callbacks = remember(vm, ui) {
        CardCallbacks(
            onToggleTask = { item, line -> vm.toggleTask(item, line) },
            onWikiLink = ui.onWikiLink,
            onUrl = { url -> if (url.startsWith("lienzo://")) vm.openDeepLink(url) else ui.onOpenUrl(url) },
            onPlay = ui.onPlayVideo,
            onOpenExternal = ui.onOpenExternal,
        )
    }

    /** Bottom-right handle of the selected card: drag to change its width (images keep their aspect ratio; shapes and sticky notes change both). */
    @Composable
    fun ResizeHandle(item: Item, modifier: Modifier) {
        val current by rememberUpdatedState(item)
        Box(
            modifier.size(28.dp).pointerInput(item.id) {
                detectDragGestures(
                    onDragStart = { 
                        resizes[current.id] = if (current.look == ElementLook.TEXT) {
                            ResizeState(
                                current.version, current.w.toFloat(), true, startHeight = heightOf(current).toFloat(), mode = ResizeMode.SCALE,
                                startFontSize = current.content.fontSize,
                            )
                        } else {
                            val height = if (current.look.keepsEmpty) heightOf(current).toFloat() else null
                            ResizeState(current.version, current.w.toFloat(), true, height)
                        }
                    },
                    onDragCancel = { resizes.remove(current.id) },
                    onDragEnd = {
                        val r = resizes[current.id] ?: return@detectDragGestures
                        resizes[current.id] = r.copy(active = false)
                        if (r.mode == ResizeMode.SCALE) {
                            if (kotlin.math.abs(r.width - current.w) < 0.5) {
                                resizes.remove(current.id)
                            } else {
                                vm.resizeText(current.id, r.width.toDouble(), r.fontSize, current.h?.let { swiftRounded(it * r.factor) })
                                scheduleCleanup(current.id)
                            }
                            return@detectDragGestures
                        }
                        val w = r.width.toDouble()
                        // Only a height that was dragged is stored: otherwise it stays automatic.
                        val height = r.height?.takeIf { kotlin.math.abs(it - r.startHeight) >= 4f }?.toDouble()
                        if (kotlin.math.abs(w - current.w) < 0.5 && height == null) {
                            resizes.remove(current.id)
                        } else {
                            val h = current.h?.takeIf { current.kind == ItemKind.IMAGE && current.w > 0 }?.let { it * w / current.w } ?: height
                            vm.resize(current.id, w, h)
                            scheduleCleanup(current.id)
                        }
                    },
                    onDrag = { change, amount ->
                        change.consume()
                        val r = resizes[current.id] ?: return@detectDragGestures
                        if (r.mode == ResizeMode.SCALE) {
                            resizes[current.id] = scaledText(r.copy(dx = r.dx + amount.x / density, dy = r.dy + amount.y / density))
                            return@detectDragGestures
                        }
                        resizes[current.id] = r.copy(
                            width = (r.width + amount.x / density).coerceIn(MIN_CARD_WIDTH, MAX_CARD_WIDTH),
                            height = r.height?.let { (it + amount.y / density).coerceIn(MIN_CARD_HEIGHT, MAX_CARD_WIDTH) },
                        )
                    },
                )
            }.testTag("card.${item.id}.resizeHandle"),
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.size(12.dp).clip(CircleShape).background(colors.selection))
        }
    }

    /** Free text: a bar on the left edge that changes only the width its text wraps at (the corner scales it); the right edge stays. */
    @Composable
    fun WrapHandle(item: Item, modifier: Modifier) {
        val current by rememberUpdatedState(item)
        Box(
            modifier.size(width = 24.dp, height = 36.dp).pointerInput(item.id) {
                detectDragGestures(
                    onDragStart = {
                        resizes[current.id] = ResizeState(current.version, current.w.toFloat(), true, mode = ResizeMode.WRAP, startX = current.x.toFloat())
                    },
                    onDragCancel = { resizes.remove(current.id) },
                    onDragEnd = {
                        val r = resizes[current.id] ?: return@detectDragGestures
                        resizes[current.id] = r.copy(active = false)
                        if (kotlin.math.abs(r.width - current.w) < 0.5) {
                            resizes.remove(current.id)
                        } else {
                            vm.rewrapText(current.id, (r.x ?: r.startX).toDouble(), r.width.toDouble())
                            scheduleCleanup(current.id)
                        }
                    },
                    onDrag = { change, amount ->
                        change.consume()
                        val r = resizes[current.id] ?: return@detectDragGestures
                        val dx = r.dx + amount.x / density
                        val w = swiftRounded((r.startWidth - dx).toDouble().coerceIn(TextScale.MIN_WIDTH, TextScale.MAX_WIDTH)).toFloat()
                        resizes[current.id] = r.copy(dx = dx, width = w, x = r.startX + r.startWidth - w)
                    },
                )
            }.testTag("card.${item.id}.wrapHandle"),
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.size(width = 5.dp, height = 20.dp).clip(RoundedCornerShape(3.dp)).background(colors.selection))
        }
    }

    /**
     * One card (top-level or inside a column) with its chrome and gestures. A `ghost` is the stand-in drawn in
     * the world layer while a column's card is dragged: the column clips its children and orders them only
     * among themselves, so the card itself (kept in place, invisible, to carry on the gesture) could not leave
     * the column or rise above other cards.
     */
    @Composable
    fun CardBox(item: Item, column: Item?, modifier: Modifier = Modifier, ghost: Boolean = false) {
        val current by rememberUpdatedState(item)
        val selected = controller.selectedId == item.id && !ghost
        val editing = controller.editingId == item.id && !ghost
        val mark = view.agentMarks[item.id]
        val drag = drags[item.id]?.takeIf { it.active || it.startVersion == item.version }
        val dragging = drag?.active == true
        val hover = remember { MutableInteractionSource() }
        val hovered by hover.collectIsHoveredAsState()
        val isSource = controller.connecting && controller.connectSource == item.id
        val flashing = controller.flashId == item.id
        val dropTarget = item.kind == ItemKind.COLUMN && drags.entries.any { (id, d) ->
            d.active && id != item.id && view.itemsById[id]?.let { other ->
                other.kind != ItemKind.COLUMN && frame(other)?.let { r -> frame(item)?.let { contains(it, r.x + r.w / 2, r.y + r.h / 2) } } == true
            } == true
        }
        val look = item.look
        val shape = if (look != null) remember(look) { ElementShape(look) } else RoundedCornerShape(if (item.kind == ItemKind.COLUMN) 14.dp else 12.dp)
        val title = view.titles[item.id] ?: ""
        val outline: Pair<Color, Float>? = when {
            flashing -> colors.selection to 3f
            isSource -> colors.selection to 2.5f
            dropTarget -> colors.selection to 2.5f
            selected -> colors.selection to 2f
            mark != null -> colors.agent to 2f
            hovered -> colors.selection.copy(alpha = 0.45f) to 1.5f
            else -> null
        }
        val fixedHeight = item.h?.takeIf { column == null && look == null && item.kind in setOf(ItemKind.NOTE, ItemKind.LINK, ItemKind.REF, ItemKind.BOARD) }

        var gestures: Modifier = Modifier
        if (!editing && !ghost) {
            gestures = gestures
                // In connect mode a tap must register at once (no double-tap wait), so the detector is rebuilt.
                .pointerInput(item.id, controller.connecting) {
                    detectTapGestures(
                        onTap = { tapCard(current) },
                        onDoubleTap = if (controller.connecting) null else { _ -> openItem(current) },
                        onLongPress = { p ->
                            if (!controller.connecting) {
                                controller.selectedId = current.id
                                val r = frame(current)
                                if (r != null) {
                                    val (sx, sy) = controller.viewport.toScreen(r.x + p.x / density, r.y + p.y / density, density)
                                    menu = CardMenuState(current.id, Offset(sx, sy))
                                }
                            }
                        },
                    )
                }
                .pointerInput(item.id) {
                    detectDragGestures(
                        onDragStart = {
                            menu = null
                            if (!controller.connecting) controller.selectedId = current.id
                            drags[current.id] = DragState(current.version, Offset.Zero, true)
                        },
                        onDragEnd = { finishDrag(current) },
                        onDragCancel = { drags.remove(current.id) },
                        onDrag = { change, amount ->
                            change.consume()
                            val d = drags[current.id] ?: return@detectDragGestures
                            drags[current.id] = d.copy(offset = d.offset + amount / density)
                        },
                    )
                }
        }

        Box(
            modifier
                .zIndex(if (ghost) 2_000_000f else if (dragging || editing) 1_000_000f else if (column != null) 0f else item.z.toFloat())
                // A column's card being dragged is drawn by its ghost; this one stays put (invisible) for the gesture.
                .then(if (column != null && drag != null && !ghost) Modifier.graphicsLayer { alpha = 0f } else Modifier)
                .then(if (ghost) Modifier else Modifier.hoverable(hover)),
        ) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .then(if (fixedHeight != null) Modifier.requiredHeight(fixedHeight.dp) else Modifier)
                    .then(if (item.kind == ItemKind.COLUMN) Modifier.heightIn(min = (item.h ?: 120.0).dp) else Modifier)
                    .drawWithContent {
                        drawContent()
                        if (look != null) drawElementLines(look, item.color?.let { colors.accent(it) } ?: colors.connection)
                        if (outline != null && look != null) {
                            drawElementHighlight(look, outline.first, outline.second * density, 3f * density, if (isSource) PathEffect.dashPathEffect(floatArrayOf(8f * density, 5f * density)) else null)
                        } else if (outline != null) {
                            val inset = 3f * density
                            drawRoundRect(
                                color = outline.first, topLeft = Offset(-inset, -inset),
                                size = Size(size.width + 2 * inset, size.height + 2 * inset),
                                cornerRadius = CornerRadius(14f * density),
                                style = Stroke(width = outline.second * density, pathEffect = if (isSource) PathEffect.dashPathEffect(floatArrayOf(8f * density, 5f * density)) else null),
                            )
                        }
                    }
                    .shadow(if (look == ElementLook.TEXT) 0.dp else if (dragging || ghost) 10.dp else if (item.kind == ItemKind.COLUMN) 0.dp else 1.5.dp, shape)
                    .clip(shape)
                    .background(
                        when {
                            look == ElementLook.TEXT -> Color.Transparent
                            look == ElementLook.STICKY -> colors.sticky(item.color)
                            item.kind == ItemKind.COLUMN && item.color == null -> colors.column
                            else -> colors.tint(item.color)
                        },
                    )
                    .then(if (ghost) Modifier else Modifier.onSizeChanged { sizes[item.id] = it })
                    .semantics { contentDescription = "${typeName(item)}: $title" }
                    .testTag(if (ghost) "card.${item.id}.ghost" else "card.${item.id}")
                    .then(gestures),
            ) {
                Column {
                    if (mark != null && column == null && look == null) {
                        Text(
                            "${Formatting.actor(mark.actor)} · " + if (mark.batchId.isEmpty()) Formatting.relative(mark.importedAt) else "importado (.lienzo)",
                            fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = colors.agentText, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(start = 14.dp, end = 14.dp, top = 10.dp).testTag("card.${item.id}.agentBadge"),
                        )
                    }
                    when (item.kind) {
                        ItemKind.NOTE -> NoteBody(look, item, if (column == null) minHeightOf(item) else null, fontScaleOf(item)) { body, style -> if (editing) {
                            NoteEditor(
                                itemId = item.id, initial = item.content.text ?: "", boards = boards, currentBoardId = boardId,
                                onDone = { text ->
                                    vm.finishNoteEdit(item.id, current.content.text ?: "", text, keepsEmpty = look.keepsEmpty)
                                    if (controller.editingId == item.id) controller.editingId = null
                                },
                                onSaveDraft = { text -> vm.saveNoteDraft(item.id, current.content.text ?: "", text) },
                                onCreateSubBoard = { title, done ->
                                    val (cx, cy) = (frame(current) ?: Rect(item.x, item.y, item.w, 100.0)).let { it.x + it.w + 160 to it.y + 40 }
                                    vm.addChildBoard(title, cx, cy)
                                    done(title)
                                },
                                modifier = body, style = style,
                                placeholder = if (look?.isShape == true) "Escribe…" else "Escribe… ([[ enlaza un tablero)",
                            )
                        } else {
                            NoteMarkdown(item, callbacks, body, style, if (look == null) "Nota vacía" else if (look == ElementLook.TEXT) "Texto" else "")
                        } }
                        ItemKind.LINK -> LinkCardContent(item, title, view.assetFiles::get, item.id in loadingPreviews)
                        ItemKind.VIDEO -> VideoCardContent(item, title, callbacks, view.assetFiles::get, item.id in loadingPreviews)
                        ItemKind.IMAGE -> ImageCardContent(item, item.content.assetId?.let { view.assetFiles[it] })
                        ItemKind.BOARD -> {
                            val peer = outOfSelectionPeer(view.boardCards[item.id]?.boardId)
                            BoardCardContent(view.boardCards[item.id], title, outOfSelection = peer != null, onExtendSelection = peer?.let { p -> { onExtendSelection(p) } })
                        }
                        ItemKind.REF -> Box {
                            val peer = outOfSelectionPeer(view.refs[item.id]?.boardId)
                            RefCardContent(view.refs[item.id], title, outOfSelection = peer != null, onExtendSelection = peer?.let { p -> { onExtendSelection(p) } })
                        }
                        ItemKind.COLUMN -> {
                            val children = view.columnChildren[item.id].orEmpty()
                            ColumnHeader(title, children.size)
                            Column(
                                Modifier.fillMaxWidth().padding(start = Geometry.COLUMN_INSET.dp, end = Geometry.COLUMN_INSET.dp, bottom = Geometry.COLUMN_INSET.dp),
                                verticalArrangement = Arrangement.spacedBy(Geometry.COLUMN_SPACING.dp),
                            ) {
                                for (child in children) key(child.id) { CardBox(child, item) }
                            }
                        }
                    }
                }
                if (item.kind == ItemKind.REF) DashedBorder(colors.reference, 12f, Modifier.matchParentSize())
            }
            // An element has no header line: the agent's name goes above it.
            if (mark != null && look != null && column == null && !editing) {
                Text(
                    "${Formatting.actor(mark.actor)} · " + if (mark.batchId.isEmpty()) Formatting.relative(mark.importedAt) else "importado (.lienzo)",
                    fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = colors.agentText, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.align(Alignment.TopStart).offset(y = (-22).dp).testTag("card.${item.id}.agentBadge"),
                )
            }
            if (editing) {
                EditingChip(onDone = { focusManager.clearFocus() }, modifier = Modifier.align(Alignment.TopEnd).offset(y = (-30).dp))
            } else if (hovered && (item.kind == ItemKind.LINK || item.kind == ItemKind.VIDEO) && item.content.url != null) {
                // S Pen / mouse hover preview: where the card leads.
                Text(
                    item.content.url!!, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, color = Color.White,
                    modifier = Modifier.align(Alignment.TopStart).offset(y = (-26).dp).clip(RoundedCornerShape(6.dp))
                        .background(Color(0xE6303034)).padding(horizontal = 8.dp, vertical = 3.dp).testTag("card.${item.id}.hover"),
                )
            }
            if (selected && !editing && column == null && !controller.connecting) {
                ResizeHandle(item, Modifier.align(Alignment.BottomEnd).offset(10.dp, 10.dp))
                if (look == ElementLook.TEXT) WrapHandle(item, Modifier.align(Alignment.CenterStart).offset((-14).dp, 0.dp))
                if (look == ElementLook.STICKY) {
                    Box(
                        Modifier.align(Alignment.BottomCenter).offset(y = 44.dp).size(40.dp).clip(CircleShape)
                            .clickable(onClickLabel = "Añadir otra nota adhesiva debajo", role = androidx.compose.ui.semantics.Role.Button) {
                                vm.addStickyBelow(current) { new -> controller.selectedId = new.id; controller.editingId = new.id }
                            }
                            .testTag("card.${item.id}.addSticky"),
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(Modifier.size(24.dp).clip(CircleShape).background(colors.selection), contentAlignment = Alignment.Center) {
                            Icon(Icons.Default.Add, contentDescription = "Añadir otra nota adhesiva debajo", tint = Color.White, modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }
        }
    }

    Box(
        modifier
            .fillMaxSize()
            .clipToBounds()
            .background(colors.canvas)
            .onSizeChanged { controller.size = it }
            .pointerInput(Unit) { detectCanvasTransform(controller) }
            .pointerInput(Unit) { detectWheel(controller, density) }
            .semantics { canvasViewport = controller.viewport }
            .testTag("canvas"),
    ) {
        // Background: dots + connections; taps and one-finger pans that miss every card land here.
        Canvas(
            Modifier
                .fillMaxSize()
                .pointerInput(boardId) {
                    detectTapGestures(
                        onTap = {
                            menu = null
                            if (controller.connecting) controller.cancelConnect()
                            controller.selectedId = null
                            controller.bendingId = null
                            if (controller.editingId != null) focusManager.clearFocus()
                        },
                        onDoubleTap = { p ->
                            if (!controller.connecting) {
                                val (x, y) = controller.viewport.toWorld(p.x, p.y, density)
                                if (controller.editingId != null) focusManager.clearFocus()
                                vm.addNote("", Placement.At(x - 24, y - 20)) { created ->
                                    controller.selectedId = created.id
                                    controller.editingId = created.id
                                }
                            }
                        },
                    )
                }
                .pointerInput(boardId) {
                    detectDragGestures(onDragStart = { menu = null }) { change, amount ->
                        change.consume()
                        controller.viewport = controller.viewport.panned(amount.x, amount.y)
                    }
                }
                .testTag("canvas.background"),
        ) {
            val vp = controller.viewport
            // Dot grid (coarser when zoomed out so it never turns into noise).
            var step = 20f * vp.scale * density
            while (step < 10f * density) step *= 2
            val startX = vp.offsetX.mod(step)
            val startY = vp.offsetY.mod(step)
            val r = max(1f, 1.1f * density * vp.scale.coerceAtMost(1f))
            var y = startY
            while (y < size.height) {
                var x = startX
                while (x < size.width) {
                    drawCircle(colors.canvasDot, r, Offset(x, y))
                    x += step
                }
                y += step
            }
            // Connections.
            val k = vp.scale * density
            for (c in currentView.connections) {
                val a = currentView.itemsById[c.fromId]?.let { frame(it) } ?: continue
                val b = currentView.itemsById[c.toId]?.let { frame(it) } ?: continue
                val route = routeOf(c, a, b, bend, lookOf(c.fromId), lookOf(c.toId))
                val g = ConnectionCurve.between(a, b, lookOf(c.fromId), lookOf(c.toId))
                fun sx(v: Float) = v * k + vp.offsetX
                fun sy(v: Float) = v * k + vp.offsetY
                val color = if (c.id == controller.bendingId) colors.selection else c.color?.let { colors.accent(it) } ?: colors.connection
                // Nothing to draw between overlapping cards without bend points.
                if (route == null && (c.shape != null || bend?.appliesTo(c) == true)) continue
                // The line stops at the base of the arrowhead, which points along its last stretch.
                val line = route?.trimmed(7.0)
                val path = Path().apply {
                    if (line != null) {
                        line.forEachIndexed { i, p -> if (i == 0) moveTo(sx(p.x.toFloat()), sy(p.y.toFloat())) else lineTo(sx(p.x.toFloat()), sy(p.y.toFloat())) }
                    } else {
                        moveTo(sx(g.sx), sy(g.sy))
                        cubicTo(sx(g.c1x), sy(g.c1y), sx(g.c2x), sy(g.c2y), sx(g.ex), sy(g.ey))
                    }
                }
                val width = max(1f, 1.6f * k)
                val effect = when (c.style) {
                    ConnectionStyle.DASHED -> PathEffect.dashPathEffect(floatArrayOf(8f * k, 5f * k))
                    ConnectionStyle.DOTTED -> PathEffect.dashPathEffect(floatArrayOf(2f * k, 4f * k))
                    else -> null
                }
                drawPath(path, color, style = Stroke(width = width, pathEffect = effect, join = StrokeJoin.Round))
                val (dx, dy) = if (route != null && line != null) direction(line.last().takeIf { it != route.end } ?: route.start, route.end) else g.endDirection()
                val ah = 9f * k
                val ex = sx(route?.end?.x?.toFloat() ?: g.ex)
                val ey = sy(route?.end?.y?.toFloat() ?: g.ey)
                val head = Path().apply {
                    moveTo(ex, ey)
                    lineTo(ex - dx * ah - dy * ah * 0.5f, ey - dy * ah + dx * ah * 0.5f)
                    lineTo(ex - dx * ah + dy * ah * 0.5f, ey - dy * ah - dx * ah * 0.5f)
                    close()
                }
                drawPath(head, color)
            }
        }

        // World layer: everything below scales and pans together.
        WorldLayout(
            Modifier.fillMaxSize().graphicsLayer {
                val vp = controller.viewport
                transformOrigin = TransformOrigin(0f, 0f)
                scaleX = vp.scale
                scaleY = vp.scale
                translationX = vp.offsetX
                translationY = vp.offsetY
            },
        ) {
            for (c in view.connections) key(c.id) {
                val a = view.itemsById[c.fromId]?.let { frame(it) }
                val b = view.itemsById[c.toId]?.let { frame(it) }
                if (a != null && b != null) {
                    val (mx, my) = routeOf(c, a, b, bend, lookOf(c.fromId), lookOf(c.toId))?.midpoint?.let { it.x.toFloat() to it.y.toFloat() }
                        ?: ConnectionCurve.between(a, b, lookOf(c.fromId), lookOf(c.toId)).point(0.5f)
                    ConnectionHandle(c, Modifier.offset { IntOffset((mx * density).roundToInt(), (my * density).roundToInt()) }.centered()) {
                        ui.onConnectionTap(c)
                    }
                }
            }
            for (item in view.topLevel) key(item.id) {
                val o = offsetOf(item)
                CardBox(
                    item, null,
                    Modifier
                        .offset { IntOffset(((item.x + o.x) * density).roundToInt(), ((item.y + o.y) * density).roundToInt()) }
                        .width(widthOf(item).dp),
                )
            }
            // Handles of the connection being bent, above the cards.
            view.connections.firstOrNull { it.id == controller.bendingId }?.let { c ->
                val a = view.itemsById[c.fromId]?.let { frame(it) }
                val b = view.itemsById[c.toId]?.let { frame(it) }
                val live = bend?.takeIf { it.appliesTo(c) }
                // While dragging, the handles of the starting route stay (one of them owns the gesture).
                val route = if (a == null || b == null) null else if (live?.active == true) live.route
                    else routeOf(c, a, b, live, lookOf(c.fromId), lookOf(c.toId)) ?: handleRouteOf(c, a, b, lookOf(c.fromId), lookOf(c.toId))
                val zoom = controller.viewport.scale
                for (h in route?.handles(minLength = 44.0 / zoom, avoidsLabel = true).orEmpty()) key("bend.${c.id}.${h.kind}.${h.index}") {
                    BendHandle(
                        c, route!!, h, hidden = live?.active == true, zoom = zoom, density = density, colors = colors,
                        onBend = { bend = it }, onRelease = { finishBend() }, onTap = { ui.onConnectionTap(c) },
                        onRemove = { route.removingVertex(h.index).let { (shape, points) -> vm.bendConnection(c.id, shape, points) } },
                        modifier = Modifier.zIndex(3_000_000f)
                            .offset { IntOffset((h.position.x * density).roundToInt(), (h.position.y * density).roundToInt()) }.centered(),
                    )
                }
            }
            // Cards dragged out of (or within) a column: drawn here, above everything and unclipped.
            for ((id, d) in drags) {
                val item = view.itemsById[id] ?: continue
                val column = item.parentItemId?.let { view.itemsById[it] } ?: continue
                if (!d.active && d.startVersion != item.version) continue
                val r = frame(item) ?: continue
                key("ghost.$id") {
                    CardBox(
                        item, column,
                        Modifier
                            .offset { IntOffset((r.x * density).roundToInt(), (r.y * density).roundToInt()) }
                            .width(r.w.dp),
                        ghost = true,
                    )
                }
            }
        }

        // Long-press menu, in screen space.
        menu?.let { m ->
            val item = view.itemsById[m.itemId]
            if (item == null) {
                menu = null
            } else {
                Box(Modifier.offset { IntOffset(m.at.x.roundToInt(), m.at.y.roundToInt()) }) {
                    CardMenu(
                        item = item, vm = vm, controller = controller, ui = ui,
                        inColumn = item.parentItemId?.let { view.itemsById[it] } != null,
                        onOpen = { openItem(item) },
                        onDismiss = { menu = null },
                    )
                }
            }
        }
    }
}

/** Lays out the text of a note: plain, or inside the outline of its [look] with its icon. */
@Composable
private fun NoteBody(look: ElementLook?, item: Item, minHeight: Double?, fontScale: Double, content: @Composable (Modifier, TextStyle) -> Unit) {
    if (look == null) return content(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), CardText)
    val colors = LocalLienzoColors.current
    ElementBody(look, item.content.icon, MaterialTheme.colorScheme.onSurface, minHeight, fontScale) {
        content(Modifier, look.textStyle(fontScale))
    }
}

/** Swift `.rounded()`: half away from zero, as the core rounds sizes. */
private fun swiftRounded(v: Double): Double = if (v < 0) -kotlin.math.floor(-v + 0.5) else kotlin.math.floor(v + 0.5)

/**
 * Corner drag of free text ([ResizeMode.SCALE]): the direction the pointer moved most in sets the ratio, and
 * `TextScale.scaled` keeps letters and width within their limits (shared with the core and the other apps).
 */
private fun scaledText(r: ResizeState): ResizeState {
    val s = scaledTextSize(r.startWidth.toDouble(), r.startHeight.toDouble(), r.startFontSize, r.dx.toDouble(), r.dy.toDouble())
    return r.copy(width = s.width.toFloat(), fontSize = s.fontSize, factor = s.factor)
}

/** Free text of [width] × [height] whose corner moved by ([dx], [dy]) dp. */
internal fun scaledTextSize(width: Double, height: Double, fontSize: Double?, dx: Double, dy: Double): TextScale.Scaled {
    val h = maxOf(1.0, height)
    val k = if (kotlin.math.abs(dx) / width >= kotlin.math.abs(dy) / h) (width + dx) / width else (h + dy) / h
    return TextScale.scaled(width, h, fontSize, width * k, h * k)
}

/** Unit vector from [a] to [b]. */
private fun direction(a: ConnectionPoint, b: ConnectionPoint): Pair<Float, Float> {
    val dx = b.x - a.x
    val dy = b.y - a.y
    val l = kotlin.math.hypot(dx, dy)
    return if (l > 0) (dx / l).toFloat() to (dy / l).toFloat() else 1f to 0f
}

/** Places children at their own `offset`, measured without constraints (cards may be anywhere on the board). */
@Composable
private fun WorldLayout(modifier: Modifier, content: @Composable () -> Unit) {
    Layout(content, modifier) { measurables, constraints ->
        val placeables = measurables.map { it.measure(Constraints()) }
        layout(constraints.maxWidth, constraints.maxHeight) { placeables.forEach { it.place(0, 0) } }
    }
}

/** Centres a composable on its offset point. */
private fun Modifier.centered() = layout { measurable, constraints ->
    val p = measurable.measure(constraints)
    layout(p.width, p.height) { p.place(-p.width / 2, -p.height / 2) }
}

/** Two fingers anywhere (even on a card) pan and zoom; consumed in the Initial pass so cards let go. */
private suspend fun androidx.compose.ui.input.pointer.PointerInputScope.detectCanvasTransform(controller: CanvasController) {
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        do {
            val event = awaitPointerEvent(PointerEventPass.Initial)
            if (event.changes.count { it.pressed } >= 2) {
                val zoom = event.calculateZoom()
                val pan = event.calculatePan()
                val c = event.calculateCentroid(useCurrent = true)
                if (zoom != 1f || pan != Offset.Zero) {
                    controller.viewport = controller.viewport.panned(pan.x, pan.y).zoomed(zoom, c.x, c.y)
                }
                event.changes.forEach { if (it.positionChanged()) it.consume() }
            }
        } while (event.changes.any { it.pressed })
    }
}

/** Mouse wheel / trackpad (DeX, keyboards with touchpads): scroll pans, Ctrl+scroll zooms. */
private suspend fun androidx.compose.ui.input.pointer.PointerInputScope.detectWheel(controller: CanvasController, density: Float) {
    awaitPointerEventScope {
        while (true) {
            val event = awaitPointerEvent()
            if (event.type != PointerEventType.Scroll) continue
            val change = event.changes.firstOrNull() ?: continue
            val delta = change.scrollDelta
            if (event.keyboardModifiers.isCtrlPressed) {
                controller.viewport = controller.viewport.zoomed(if (delta.y < 0) 1.1f else 1 / 1.1f, change.position.x, change.position.y)
            } else {
                controller.viewport = controller.viewport.panned(-delta.x * 48f * density, -delta.y * 48f * density)
            }
            change.consume()
        }
    }
}

@Composable
private fun ConnectionHandle(c: Connection, modifier: Modifier, onTap: () -> Unit) {
    val colors = LocalLienzoColors.current
    val label = c.label
    if (label.isNullOrBlank()) {
        Box(modifier.size(26.dp).clip(CircleShape).clickable(onClick = onTap).testTag("connection.${c.id}"), contentAlignment = Alignment.Center) {
            Box(Modifier.size(8.dp).clip(CircleShape).background(c.color?.let { colors.accent(it) } ?: colors.connection))
        }
    } else {
        Text(
            label, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurface,
            modifier = modifier.clip(RoundedCornerShape(10.dp)).background(colors.card).clickable(onClick = onTap)
                .padding(horizontal = 8.dp, vertical = 3.dp).testTag("connection.${c.id}"),
        )
    }
}

fun kindName(kind: ItemKind): String = when (kind) {
    ItemKind.NOTE -> "Nota"
    ItemKind.LINK -> "Enlace"
    ItemKind.VIDEO -> "Video"
    ItemKind.IMAGE -> "Imagen"
    ItemKind.BOARD -> "Tablero"
    ItemKind.REF -> "Referencia"
    ItemKind.COLUMN -> "Columna"
}

fun colorName(color: ItemColor?): String = when (color) {
    null -> "Por defecto"
    ItemColor.WHITE -> "Blanco"
    ItemColor.YELLOW -> "Amarillo (idea)"
    ItemColor.GREEN -> "Verde (decisión)"
    ItemColor.BLUE -> "Azul"
    ItemColor.RED -> "Rojo (riesgo)"
    ItemColor.PURPLE -> "Morado (pregunta)"
}

@Composable
private fun CardMenu(
    item: Item,
    vm: LibraryViewModel,
    controller: CanvasController,
    ui: CanvasUi,
    inColumn: Boolean,
    onOpen: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = LocalLienzoColors.current
    DropdownMenu(expanded = true, onDismissRequest = onDismiss, modifier = Modifier.testTag("cardMenu")) {
        if (item.kind in setOf(ItemKind.LINK, ItemKind.VIDEO, ItemKind.BOARD, ItemKind.REF, ItemKind.IMAGE)) {
            DropdownMenuItem(
                text = { Text("Abrir") }, leadingIcon = { Icon(Icons.AutoMirrored.Filled.OpenInNew, null) },
                onClick = { onDismiss(); onOpen() }, modifier = Modifier.testTag("menu.open"),
            )
        }
        if (item.kind == ItemKind.LINK || item.kind == ItemKind.VIDEO) {
            DropdownMenuItem(
                text = { Text("Actualizar vista previa") }, leadingIcon = { Icon(Icons.Outlined.Refresh, null) },
                onClick = { onDismiss(); vm.refreshLinkPreview(item.id) }, modifier = Modifier.testTag("menu.refreshPreview"),
            )
        }
        val editLabel = if (item.kind == ItemKind.NOTE) "Editar texto" else "Editar título"
        if (item.kind != ItemKind.BOARD && item.kind != ItemKind.REF) {
            DropdownMenuItem(
                text = { Text(editLabel) }, leadingIcon = { Icon(Icons.Outlined.Edit, null) },
                onClick = {
                    onDismiss()
                    if (item.kind == ItemKind.NOTE) { controller.selectedId = item.id; controller.editingId = item.id } else ui.onEditTitle(item)
                },
                modifier = Modifier.testTag("menu.edit"),
            )
        }
        if (item.kind == ItemKind.NOTE) {
            DropdownMenuItem(
                text = { Text("Convertir en…") }, leadingIcon = { Icon(Icons.Outlined.Category, null) },
                onClick = { onDismiss(); ui.onConvert(item) }, modifier = Modifier.testTag("menu.convert"),
            )
        }
        // Color swatches (agent convention: yellow idea, green decision, red risk, purple question).
        Row(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (c in listOf<ItemColor?>(null) + ItemColor.entries) {
                val selected = item.color == c
                Box(
                    Modifier.size(28.dp).clip(CircleShape).background(if (item.look == ElementLook.STICKY) colors.sticky(c) else if (c == null) colors.card else colors.tint(c))
                        .drawWithContent {
                            drawContent()
                            drawCircle(if (selected) colors.selection else colors.accent(c), radius = size.minDimension / 2 - density, style = Stroke((if (selected) 2.5f else 1.5f) * density))
                        }
                        .clickable { onDismiss(); vm.setColor(listOf(item.id), c) }
                        .semantics { contentDescription = colorName(c) }
                        .testTag("menu.color.${c?.raw ?: "default"}"),
                )
            }
        }
        HorizontalDivider()
        DropdownMenuItem(
            text = { Text("Copiar enlace a la tarjeta") }, leadingIcon = { Icon(Icons.Outlined.Link, null) },
            onClick = { onDismiss(); ui.onCopy("Enlace a la tarjeta", item.deepLink) }, modifier = Modifier.testTag("menu.copyLink"),
        )
        DropdownMenuItem(
            text = { Text("Copiar ID para agente") }, leadingIcon = { Icon(Icons.Outlined.Tag, null) },
            onClick = { onDismiss(); ui.onCopy("ID de la tarjeta", item.id) }, modifier = Modifier.testTag("menu.copyId"),
        )
        DropdownMenuItem(
            text = { Text("Duplicar") }, leadingIcon = { Icon(Icons.Outlined.FilterNone, null) },
            onClick = { onDismiss(); vm.duplicate(listOf(item.id)) }, modifier = Modifier.testTag("menu.duplicate"),
        )
        DropdownMenuItem(
            text = { Text("Conectar con…") }, leadingIcon = { Icon(Icons.Outlined.Polyline, null) },
            onClick = { onDismiss(); controller.startConnect(item.id) }, modifier = Modifier.testTag("menu.connect"),
        )
        if (inColumn) {
            DropdownMenuItem(
                text = { Text("Sacar de la columna") }, leadingIcon = { Icon(Icons.Outlined.Output, null) },
                // The core places it next to the column, on free space.
                onClick = { onDismiss(); vm.moveOutOfColumn(item.id) },
                modifier = Modifier.testTag("menu.outOfColumn"),
            )
        }
        HorizontalDivider()
        DropdownMenuItem(
            text = { Text("Eliminar", color = MaterialTheme.colorScheme.error) },
            leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = MaterialTheme.colorScheme.error) },
            onClick = { onDismiss(); vm.delete(listOf(item.id)) }, modifier = Modifier.testTag("menu.delete"),
        )
    }
}
