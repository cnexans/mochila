package dev.lienzo.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.lienzo.core.ElementIcon
import dev.lienzo.core.ElementLook
import dev.lienzo.core.ElementPath
import dev.lienzo.core.ElementPreset
import dev.lienzo.core.Item
import dev.lienzo.core.ItemKind
import dev.lienzo.core.element
import dev.lienzo.core.look
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// Notes with a look (`ElementLook`): sticky notes, free text and shapes.

/** Text of the look: sticky and text larger than a card's; shapes small and centred. */
val ElementLook.textStyle: TextStyle
    get() = when (this) {
        ElementLook.STICKY -> CardText.copy(fontSize = 15.sp, lineHeight = 21.sp)
        ElementLook.TEXT -> CardText.copy(fontSize = 18.sp, lineHeight = 25.sp)
        else -> CardText.copy(fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.Medium, textAlign = TextAlign.Center)
    }

/** [textStyle] of free text drawn at another size ([fontScale]: `Item.fontScale`); other looks ignore it. */
fun ElementLook.textStyle(fontScale: Double): TextStyle {
    val base = textStyle
    if (this != ElementLook.TEXT || fontScale == 1.0) return base
    val k = fontScale.toFloat()
    return base.copy(fontSize = base.fontSize * k, lineHeight = base.lineHeight * k)
}

/** Padding of the text inside its box (the values `ElementLook.estimatedHeight` counts with). */
private val ElementLook.textPadding
    get() = when (this) {
        ElementLook.STICKY -> 16.dp
        ElementLook.TEXT -> 4.5.dp
        else -> 12.dp
    }

/** Whether a new one is kept when it is left without text (a blank note or text is removed). */
val ElementLook?.keepsEmpty: Boolean get() = this != null && this != ElementLook.TEXT

/** Text a new card of this element starts with: system pieces are named after what they are. */
val ElementPreset.initialText: String get() = if (group == "systems") title else ""

/** What the card is, for accessibility and menus: the element, or the kind of card. */
fun typeName(item: Item): String = item.takeIf { it.kind == ItemKind.NOTE && it.look != null }?.element?.title ?: kindName(item.kind)

fun ElementPath.toPath(scale: Float = 1f): Path = Path().also { p ->
    for (c in commands) {
        val v = FloatArray(c.values.size) { (c.values[it] * scale).toFloat() }
        when (c.op) {
            'M' -> p.moveTo(v[0], v[1])
            'L' -> p.lineTo(v[0], v[1])
            'C' -> p.cubicTo(v[0], v[1], v[2], v[3], v[4], v[5])
            else -> p.close()
        }
    }
}

/** Outline of a look as a Compose shape: background, clip and touches follow it. */
data class ElementShape(val look: ElementLook) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density): Outline =
        Outline.Generic(look.paths(size.width.toDouble(), size.height.toDouble(), density.density.toDouble()).outline.toPath())
}

/** Border of a shape and the lid of a cylinder. */
fun DrawScope.drawElementLines(look: ElementLook, color: Color) {
    if (!look.isShape) return
    val stroke = Stroke(width = 1.5.dp.toPx(), join = StrokeJoin.Round)
    val p = look.paths(size.width.toDouble(), size.height.toDouble(), density.toDouble())
    drawPath(p.outline.toPath(), color, style = stroke)
    p.detail?.let { drawPath(it.toPath(), color, style = stroke) }
}

/** Selection / hover / agent outline, [inset] outside the look's own. */
fun DrawScope.drawElementHighlight(look: ElementLook, color: Color, width: Float, inset: Float, effect: PathEffect?) = translate(-inset, -inset) {
    val path = look.paths(size.width + 2.0 * inset, size.height + 2.0 * inset, density.toDouble()).outline.toPath()
    drawPath(path, color, style = Stroke(width, join = StrokeJoin.Round, pathEffect = effect))
}

@Composable
fun ElementIconView(name: String, color: Color, modifier: Modifier = Modifier) {
    val path = remember(name) { ElementIcon.path(name) } ?: return
    val tint = remember(name) { ElementIcon.tint(name) }
    Canvas(modifier) {
        val k = size.minDimension / ElementIcon.BOX.toFloat()
        tint?.let { drawPath(it.toPath(k), color, alpha = ElementIcon.TINT_OPACITY.toFloat()) }
        drawPath(path.toPath(k), color, style = Stroke(2f * k, cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}

/**
 * Icon and text of an element inside its outline. The card is as high as its text needs, and never less than
 * [minHeight] (dp; null = the look's own for its width). Shapes centre their content in the visible body.
 */
@Composable
fun ElementBody(look: ElementLook, icon: String?, iconColor: Color, minHeight: Double?, fontScale: Double = 1.0, content: @Composable () -> Unit) {
    val k = if (look == ElementLook.TEXT) fontScale else 1.0
    Column(
        Modifier.elementLayout(look, minHeight, k).padding(look.textPadding * k.toFloat()),
        horizontalAlignment = if (look.isShape) Alignment.CenterHorizontally else Alignment.Start,
    ) {
        if (icon != null && ElementIcon.path(icon) != null) {
            ElementIconView(icon, iconColor, Modifier.size(ICON_HEIGHT))
            Spacer(Modifier.height(8.dp))
        }
        content()
    }
}

private val ICON_HEIGHT = 32.dp

private fun Modifier.elementLayout(look: ElementLook, minHeight: Double?, fontScale: Double) = layout { measurable, constraints ->
    val w = constraints.maxWidth
    val inner = (w * look.textWidth).roundToInt()
    val p = measurable.measure(Constraints(minWidth = inner, maxWidth = inner))
    val dp = density.toDouble()
    val h = max((minHeight ?: look.minHeight(w / dp, fontScale)) * dp, ceil(p.height / look.textHeight)).roundToInt()
    if (!look.isShape) return@layout layout(w, h) { p.place(0, 0) }
    // The lid covers part of the box: the text goes in the middle of the rest.
    fun lid(along: Int) = min(along * 0.14, 14 * dp).roundToInt()
    val dx = if (look == ElementLook.QUEUE) -lid(w) else 0
    val dy = if (look == ElementLook.CYLINDER) lid(h) else 0
    layout(w, h) { p.place(((w - p.width) / 2 + dx).coerceAtLeast(0), ((h - p.height) / 2 + dy).coerceIn(0, max(0, h - p.height))) }
}

/** «Elementos»: the catalogue by groups, with a search field. Also used to turn a card into another element. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ElementSheet(title: String, onDismiss: () -> Unit, onPick: (ElementPreset) -> Unit) {
    var query by remember { mutableStateOf("") }
    val found = remember(query) { ElementPreset.search(query) }
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), modifier = Modifier.testTag("elements"),
    ) {
        Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(horizontal = 24.dp))
        OutlinedTextField(
            query, { query = it }, singleLine = true, placeholder = { Text("Buscar elementos") }, leadingIcon = { Icon(Icons.Filled.Search, null) },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp).testTag("elements.query"),
        )
        LazyVerticalGrid(GridCells.Adaptive(88.dp), contentPadding = PaddingValues(16.dp), modifier = Modifier.fillMaxWidth().weight(1f, fill = false)) {
            for ((id, name) in ElementPreset.groups) {
                val elements = found.filter { it.group == id }
                if (elements.isEmpty()) continue
                item(key = "group.$id", span = { GridItemSpan(maxLineSpan) }) {
                    Text(name, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(8.dp))
                }
                items(elements, key = { it.id }) { e ->
                    Column(
                        Modifier.clickable { onPick(e) }.padding(horizontal = 4.dp, vertical = 10.dp).testTag("elements.${e.id}"),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        ElementPreview(e)
                        Spacer(Modifier.height(6.dp))
                        Text(e.title, style = MaterialTheme.typography.labelMedium.copy(fontSize = 11.sp, letterSpacing = 0.sp), textAlign = TextAlign.Center, maxLines = 2)
                    }
                }
            }
            if (found.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                Text("No hay elementos con ese nombre", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(8.dp))
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}

/** The icon of an element, or a small drawing of its look. */
@Composable
private fun ElementPreview(e: ElementPreset) {
    val colors = LocalLienzoColors.current
    val ink = MaterialTheme.colorScheme.onSurface
    Box(Modifier.size(56.dp, 40.dp), contentAlignment = Alignment.Center) {
        val icon = e.icon
        val look = e.look
        when {
            icon != null -> ElementIconView(icon, ink, Modifier.size(36.dp))
            look == ElementLook.TEXT -> Text("Aa", fontSize = 24.sp, fontWeight = FontWeight.Medium, color = ink)
            look == ElementLook.STICKY -> Canvas(Modifier.size(36.dp)) {
                drawPath(look.paths(size.width.toDouble(), size.height.toDouble(), density.toDouble()).outline.toPath(), colors.sticky(null))
            }
            else -> Canvas(Modifier.size(52.dp, 36.dp)) {
                // A cylinder needs a deeper lid to be recognized at this size.
                val lines = (look ?: ElementLook.RECTANGLE).paths(size.width.toDouble(), size.height.toDouble(), density * 0.6)
                drawPath(lines.outline.toPath(), colors.card)
                drawPath(lines.outline.toPath(), ink, style = Stroke(1.5.dp.toPx(), join = StrokeJoin.Round))
                lines.detail?.let { drawPath(it.toPath(), ink, style = Stroke(1.5.dp.toPx())) }
                if (look == null) for (i in 1..2) {
                    val y = size.height * i / 3
                    drawLine(ink, Offset(size.width * 0.2f, y), Offset(size.width * (if (i == 1) 0.8f else 0.6f), y), 1.5.dp.toPx(), StrokeCap.Round)
                }
            }
        }
    }
}
