package dev.lienzo.app

import dev.lienzo.core.ConnectionPoint
import dev.lienzo.core.ConnectionRoute
import dev.lienzo.core.ConnectionShape
import dev.lienzo.core.ElementLook
import dev.lienzo.core.Rect
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Curve of a connection between two card frames (world units): it leaves the side of the source that faces
 * the target and enters the facing side of the target, as a cubic Bézier. Pure, unit-tested on the JVM.
 */
data class ConnectionCurve(
    val sx: Float, val sy: Float,
    val c1x: Float, val c1y: Float,
    val c2x: Float, val c2y: Float,
    val ex: Float, val ey: Float,
) {
    /** Point at `t` ∈ [0, 1]. */
    fun point(t: Float): Pair<Float, Float> {
        val u = 1 - t
        val a = u * u * u
        val b = 3 * u * u * t
        val c = 3 * u * t * t
        val d = t * t * t
        return (a * sx + b * c1x + c * c2x + d * ex) to (a * sy + b * c1y + c * c2y + d * ey)
    }

    /** Unit direction of the curve where it reaches the target (for the arrowhead). */
    fun endDirection(): Pair<Float, Float> {
        var dx = ex - c2x
        var dy = ey - c2y
        if (dx == 0f && dy == 0f) { dx = ex - sx; dy = ey - sy }
        val len = sqrt(dx * dx + dy * dy).takeIf { it > 0f } ?: return 1f to 0f
        return dx / len to dy / len
    }

    companion object {
        /** Where the outline of [r] is, straight from its center toward ([dx], [dy]). */
        private fun side(r: Rect, look: ElementLook, dx: Double, dy: Double): ConnectionPoint? =
            ConnectionRoute.between(r, r.copy(x = r.x + dx * 4 * r.w, y = r.y + dy * 4 * r.h), ConnectionShape.STRAIGHT, gap = 0.0, fromLook = look)?.start

        /** [fromLook], [toLook]: looks of the cards; the curve touches the outline of a shape, not its box. */
        fun between(a: Rect, b: Rect, fromLook: ElementLook? = null, toLook: ElementLook? = null): ConnectionCurve {
            val acx = (a.x + a.w / 2).toFloat()
            val acy = (a.y + a.h / 2).toFloat()
            val bcx = (b.x + b.w / 2).toFloat()
            val bcy = (b.y + b.h / 2).toFloat()
            val dx = bcx - acx
            val dy = bcy - acy
            val gapX = abs(dx) - ((a.w + b.w) / 2).toFloat()
            val gapY = abs(dy) - ((a.h + b.h) / 2).toFloat()
            return if (gapX >= gapY) {
                val sign = if (dx >= 0) 1f else -1f
                val sx = fromLook?.let { side(a, it, sign.toDouble(), 0.0)?.x?.toFloat() } ?: if (sign > 0) (a.x + a.w).toFloat() else a.x.toFloat()
                val ex = toLook?.let { side(b, it, -sign.toDouble(), 0.0)?.x?.toFloat() } ?: if (sign > 0) b.x.toFloat() else (b.x + b.w).toFloat()
                val k = max(30f, abs(ex - sx) * 0.45f)
                ConnectionCurve(sx, acy, sx + sign * k, acy, ex - sign * k, bcy, ex, bcy)
            } else {
                val sign = if (dy >= 0) 1f else -1f
                val sy = fromLook?.let { side(a, it, 0.0, sign.toDouble())?.y?.toFloat() } ?: if (sign > 0) (a.y + a.h).toFloat() else a.y.toFloat()
                val ey = toLook?.let { side(b, it, 0.0, -sign.toDouble())?.y?.toFloat() } ?: if (sign > 0) b.y.toFloat() else (b.y + b.h).toFloat()
                val k = max(30f, abs(ey - sy) * 0.45f)
                ConnectionCurve(acx, sy, acx, sy + sign * k, bcx, ey - sign * k, bcx, ey)
            }
        }
    }
}
