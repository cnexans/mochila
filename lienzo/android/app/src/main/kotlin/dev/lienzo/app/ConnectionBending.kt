package dev.lienzo.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.lienzo.core.Connection
import dev.lienzo.core.ConnectionPoint
import dev.lienzo.core.ConnectionPreset
import dev.lienzo.core.ConnectionRoute
import dev.lienzo.core.ConnectionShape
import dev.lienzo.core.Rect

/**
 * A bend being dragged. [route] is the arrow when the drag started: every step is computed from it. Once released
 * ([active] false) it stays on screen until the store catches up (the connection's version moves on).
 */
data class BendState(
    val connectionId: String,
    val startVersion: Int,
    val route: ConnectionRoute,
    val handle: ConnectionRoute.Handle,
    val pointer: Offset,
    val shape: ConnectionShape,
    val points: List<ConnectionPoint>?,
    val active: Boolean = true,
) {
    fun appliesTo(c: Connection) = c.id == connectionId && (active || c.version == startVersion)

    /** Moves the pointer by [delta] board units. */
    fun moved(delta: Offset, snap: Float): BendState {
        val at = pointer + delta
        val (s, p) = route.dragging(handle.kind, handle.index, at.x.toDouble(), at.y.toDouble(), snap.toDouble())
        return copy(pointer = at, shape = s, points = p)
    }

    companion object {
        fun start(c: Connection, route: ConnectionRoute, handle: ConnectionRoute.Handle) = BendState(
            c.id, c.version, route, handle, Offset(handle.position.x.toFloat(), handle.position.y.toFloat()), c.shape ?: route.shape, c.points,
        )
    }
}

/**
 * Route of [c] between two card frames (board units), with the bend in progress. Null when the connection has no
 * shape (the app's default curve, [ConnectionCurve], is drawn instead) or nothing can be drawn between the cards.
 */
fun routeOf(c: Connection, a: Rect, b: Rect, bend: BendState?): ConnectionRoute? {
    val live = bend?.takeIf { it.appliesTo(c) }
    val shape = (if (live != null) live.shape else c.shape) ?: return null
    return ConnectionRoute.between(a, b, shape, if (live != null) live.points else c.points)
}

/** Where the handles of [c] go: its route, or a straight one for a connection without a shape. */
fun handleRouteOf(c: Connection, a: Rect, b: Rect): ConnectionRoute? =
    ConnectionRoute.between(a, b, c.shape ?: ConnectionShape.STRAIGHT, c.points)

/**
 * One draggable point of the connection being bent, in the board layer: a ring on a bend point (double tap removes
 * it), a small dot on a stretch, which bends the arrow when dragged. Keeps its size on screen at any zoom.
 */
@Composable
fun BendHandle(
    connection: Connection, route: ConnectionRoute, handle: ConnectionRoute.Handle, hidden: Boolean, zoom: Float, density: Float,
    colors: LienzoColors, onBend: (BendState?) -> Unit, onRelease: () -> Unit, onTap: () -> Unit, onRemove: () -> Unit, modifier: Modifier = Modifier,
) {
    val vertex = handle.kind == ConnectionRoute.Handle.Kind.VERTEX
    val scale = zoom.coerceAtLeast(0.05f)
    val currentConnection by rememberUpdatedState(connection)
    val currentRoute by rememberUpdatedState(route)
    val currentHandle by rememberUpdatedState(handle)
    val currentScale by rememberUpdatedState(scale)
    val tap by rememberUpdatedState(onTap)
    val remove by rememberUpdatedState(onRemove)
    val bendTo by rememberUpdatedState(onBend)
    val release by rememberUpdatedState(onRelease)
    val kind = if (vertex) "vertex" else "stretch"
    Box(
        modifier
            .size((36 / scale).dp)
            .pointerInput(connection.id, kind, handle.index) {
                detectTapGestures(onTap = { tap() }, onDoubleTap = { if (vertex) remove() else tap() })
            }
            .pointerInput(connection.id, kind, handle.index) {
                var state: BendState? = null
                detectDragGestures(
                    onDragStart = { state = BendState.start(currentConnection, currentRoute, currentHandle).also { bendTo(it) } },
                    onDragCancel = { state = null; bendTo(null) },
                    onDragEnd = { state = null; release() },
                    onDrag = { change, amount ->
                        change.consume()
                        state = state?.moved(amount / density, snap = 10f / currentScale)?.also { bendTo(it) }
                    },
                )
            }
            .semantics { contentDescription = if (vertex) "Punto ${handle.index + 1} de la flecha" else "Doblar tramo ${handle.index + 1} de la flecha" }
            .testTag("connection.${connection.id}.$kind.${handle.index}"),
        contentAlignment = Alignment.Center,
    ) {
        // Invisible while dragging: the gesture needs the node to stay where it was.
        val dot = Modifier.alpha(if (hidden) 0f else 1f).clip(CircleShape)
        if (vertex) {
            Box(dot.size((16 / scale).dp).background(colors.card).border((2.5f / scale).dp, colors.selection, CircleShape))
        } else {
            Box(dot.size((12 / scale).dp).background(colors.selection.copy(alpha = 0.6f)))
        }
    }
}

val ConnectionPreset.title: String
    get() = when (this) {
        ConnectionPreset.STRAIGHT -> "Recta"
        ConnectionPreset.CURVE_C -> "Curva en C"
        ConnectionPreset.CURVE_S -> "Curva en S"
        ConnectionPreset.CURVE_U -> "Curva en U"
        ConnectionPreset.ELBOW_L -> "Ángulo en L"
        ConnectionPreset.ELBOW_Z -> "Ángulo en Z"
        ConnectionPreset.ELBOW_U -> "Ángulo en U"
    }

/** One button per ready-made form; the ones of the current [shape] are tinted. */
@Composable
fun ConnectionFormRow(shape: ConnectionShape?, tint: Color, selected: Color, onPick: (ConnectionPreset) -> Unit, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        for (preset in ConnectionPreset.entries) {
            val isCurrent = preset.shape == shape
            Box(
                Modifier.size(38.dp).clip(RoundedCornerShape(8.dp))
                    .background(if (isCurrent) selected.copy(alpha = 0.12f) else Color.Transparent)
                    .selectable(selected = isCurrent, onClick = { onPick(preset) })
                    .semantics { contentDescription = preset.title }
                    .testTag("connection.form.${preset.raw}"),
                contentAlignment = Alignment.Center,
            ) {
                val color = if (isCurrent) selected else tint
                Canvas(Modifier.size(20.dp)) {
                    drawPath(
                        formPath(preset, size.width, size.height), color,
                        style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )
                }
            }
        }
    }
}

/** Line drawing of a form in a [w]×[h] box. */
private fun formPath(preset: ConnectionPreset, w: Float, h: Float) = Path().apply {
    fun move(x: Float, y: Float) = moveTo(x * w, y * h)
    fun line(x: Float, y: Float) = lineTo(x * w, y * h)
    fun curve(x1: Float, y1: Float, x2: Float, y2: Float, x: Float, y: Float) = cubicTo(x1 * w, y1 * h, x2 * w, y2 * h, x * w, y * h)
    when (preset) {
        ConnectionPreset.STRAIGHT -> { move(0.05f, 0.95f); line(0.95f, 0.05f) }
        ConnectionPreset.CURVE_C -> { move(0.8f, 0.05f); curve(0f, 0.05f, 0f, 0.95f, 0.8f, 0.95f) }
        ConnectionPreset.CURVE_S -> {
            move(0.9f, 0.1f)
            curve(0.4f, -0.1f, 0.05f, 0.3f, 0.5f, 0.5f)
            curve(0.95f, 0.7f, 0.6f, 1.1f, 0.1f, 0.9f)
        }
        ConnectionPreset.CURVE_U -> { move(0.1f, 0.05f); curve(0.1f, 1.2f, 0.9f, 1.2f, 0.9f, 0.05f) }
        ConnectionPreset.ELBOW_L -> { move(0.15f, 0.05f); line(0.15f, 0.9f); line(0.95f, 0.9f) }
        ConnectionPreset.ELBOW_Z -> { move(0f, 0.1f); line(0.5f, 0.1f); line(0.5f, 0.9f); line(1f, 0.9f) }
        ConnectionPreset.ELBOW_U -> { move(0.1f, 0.05f); line(0.1f, 0.9f); line(0.9f, 0.9f); line(0.9f, 0.05f) }
    }
}
