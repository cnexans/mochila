package dev.libreta.app

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.PanTool
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * The toolbar icons of the approved mockups, shared with the Mac and iPad apps (`App/Shared/Views/Icons.swift`,
 * `AppIcon`): 24 × 24 outline drawings with a 1.8 stroke, round caps and joins, from the same SVG path data. Drawn in
 * black and tinted by `Icon`.
 */
object AppIcons {
    private sealed class Part {
        class P(val d: String) : Part()
        class R(val x: Float, val y: Float, val w: Float, val h: Float, val r: Float) : Part()
        class E(val cx: Float, val cy: Float, val rx: Float, val ry: Float, val dashed: Boolean = false) : Part()
        class Dot(val cx: Float, val cy: Float, val r: Float) : Part()
    }

    private fun icon(name: String, vararg parts: Part): ImageVector {
        val b = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
        fun stroke(d: String) = b.addPath(
            PathParser().parsePathString(d).toNodes(), stroke = SolidColor(Color.Black), strokeLineWidth = 1.8f,
            strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round,
        )
        for (p in parts) when (p) {
            is Part.P -> stroke(p.d)
            is Part.R -> {
                val (x, y, w, h, r) = listOf(p.x, p.y, p.w, p.h, p.r)
                stroke("M${x + r} ${y}H${x + w - r}A$r $r 0 0 1 ${x + w} ${y + r}V${y + h - r}A$r $r 0 0 1 ${x + w - r} ${y + h}" +
                    "H${x + r}A$r $r 0 0 1 $x ${y + h - r}V${y + r}A$r $r 0 0 1 ${x + r} ${y}Z")
            }
            is Part.E -> if (!p.dashed) {
                stroke("M${p.cx - p.rx} ${p.cy}A${p.rx} ${p.ry} 0 1 0 ${p.cx + p.rx} ${p.cy}A${p.rx} ${p.ry} 0 1 0 ${p.cx - p.rx} ${p.cy}Z")
            } else {
                // Dashes of 3 and gaps of 2.5 along the ellipse (ImageVector has no dash effect).
                val steps = 240
                val pts = (0..steps).map { k -> val t = 2 * PI * k / steps; Pair(p.cx + p.rx * cos(t).toFloat(), p.cy + p.ry * sin(t).toFloat()) }
                val d = StringBuilder()
                var run = 0f
                var on = true
                for (k in 1..steps) {
                    val (x0, y0) = pts[k - 1]
                    val (x1, y1) = pts[k]
                    val len = kotlin.math.hypot(x1 - x0, y1 - y0)
                    if (on) {
                        if (run == 0f) d.append("M$x0 $y0")
                        d.append("L$x1 $y1")
                    }
                    run += len
                    if (on && run >= 3f || !on && run >= 2.5f) { on = !on; run = 0f }
                }
                stroke(d.toString())
            }
            is Part.Dot -> b.addPath(
                PathParser().parsePathString("M${p.cx - p.r} ${p.cy}A${p.r} ${p.r} 0 1 0 ${p.cx + p.r} ${p.cy}A${p.r} ${p.r} 0 1 0 ${p.cx - p.r} ${p.cy}Z").toNodes(),
                fill = SolidColor(Color.Black),
            )
        }
        return b.build()
    }

    val ballpoint by lazy { icon("ballpoint", Part.P("M5 19l2-6 9-9 4 4-9 9z"), Part.P("M14 6l4 4")) }
    val fountain by lazy { icon("fountain", Part.P("M12 3l5 7-5 11-5-11z"), Part.P("M12 10v5")) }
    val pencil by lazy { icon("pencil", Part.P("M4 20l1-4L16 5l3 3L8 19z"), Part.P("M4 20l4-1")) }
    val marker by lazy { icon("marker", Part.P("M9 15l8-8 3 3-8 8z"), Part.P("M9 15l-4 5h5l2-2")) }
    val highlighter by lazy { icon("highlighter", Part.P("M8 16l2-6 6-6 4 4-6 6z"), Part.P("M8 16l-3 4h7")) }
    val eraser by lazy { icon("eraser", Part.P("M4 15l9-9 7 7-7 7H9z"), Part.P("M9 20h11")) }
    val lasso by lazy { icon("lasso", Part.E(12f, 10f, 8f, 5f, dashed = true), Part.P("M8 15c-1 2 0 4 2 5")) }
    val handwriting by lazy { icon("handwriting", Part.P("M3 18l4-12 4 12M4.5 14h5"), Part.P("M13 20l1.5-4 6-6 2.5 2.5-6 6z")) }
    val shapes by lazy { icon("shapes", Part.R(3f, 10f, 10f, 10f, 1f), Part.E(15f, 9f, 6f, 6f)) }
    val text by lazy { icon("text", Part.P("M5 7V4h14v3M12 4v16M9 20h6")) }
    val formula by lazy { icon("formula", Part.P("M17 5H7l6 7-6 7h10")) }
    val image by lazy { icon("image", Part.R(3f, 5f, 18f, 14f, 2f), Part.P("M3 16l5-5 4 4 3-3 6 6"), Part.E(16f, 9f, 1.5f, 1.5f)) }
    val thumbnails by lazy { icon("thumbnails", Part.R(4f, 4f, 7f, 7f, 1f), Part.R(13f, 4f, 7f, 7f, 1f), Part.R(4f, 13f, 7f, 7f, 1f), Part.R(13f, 13f, 7f, 7f, 1f)) }
    val search by lazy { icon("search", Part.E(11f, 11f, 6f, 6f), Part.P("M16 16l4 4")) }
    val addPage by lazy { icon("addPage", Part.P("M6 3h8l4 4v14H6z"), Part.P("M12 10v7M8.5 13.5h7")) }
    val export by lazy { icon("export", Part.P("M12 15V3M7 8l5-5 5 5"), Part.P("M5 13v7h14v-7")) }
    val more by lazy { icon("more", Part.Dot(5f, 12f, 1.8f), Part.Dot(12f, 12f, 1.8f), Part.Dot(19f, 12f, 1.8f)) }
    /** «Mano»: Material's PanTool (the Apple apps use SF Symbol `hand.raised`; docs/SPEC.md "UI", **Mano**). */
    val hand: ImageVector get() = Icons.Outlined.PanTool
    val folder by lazy { icon("folder", Part.P("M3 6h7l2 2h9v11H3z")) }

    /** The icon of each editor tool (the same drawing as on Mac and iPad). */
    fun tool(t: EditorTool): ImageVector = when (t) {
        EditorTool.HAND -> hand
        EditorTool.BALLPOINT -> ballpoint
        EditorTool.FOUNTAIN -> fountain
        EditorTool.PENCIL -> pencil
        EditorTool.MARKER -> marker
        EditorTool.HIGHLIGHTER -> highlighter
        EditorTool.ERASER -> eraser
        EditorTool.LASSO -> lasso
        EditorTool.SHAPES -> shapes
        EditorTool.TEXT -> text
        EditorTool.HANDWRITING -> handwriting
    }
}
