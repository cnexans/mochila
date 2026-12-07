package dev.lienzo.app

import dev.lienzo.core.Rect
import kotlin.math.max
import kotlin.math.min

/**
 * Canvas camera: world point `p` (board coordinates, 1 unit = 1 dp) appears on screen at
 * `p * scale * density + offset` (pixels). Pure value type so zoom/pan/fit math is unit-tested on the JVM.
 */
data class Viewport(val scale: Float = 1f, val offsetX: Float = 0f, val offsetY: Float = 0f) {
    fun toWorld(screenX: Float, screenY: Float, density: Float): Pair<Double, Double> =
        ((screenX - offsetX) / (scale * density)).toDouble() to ((screenY - offsetY) / (scale * density)).toDouble()

    fun toScreen(worldX: Double, worldY: Double, density: Float): Pair<Float, Float> =
        (worldX.toFloat() * scale * density + offsetX) to (worldY.toFloat() * scale * density + offsetY)

    fun panned(dx: Float, dy: Float) = copy(offsetX = offsetX + dx, offsetY = offsetY + dy)

    /** Zooms by `factor` keeping the screen point (`cx`, `cy`) fixed, clamped to [MIN_SCALE, MAX_SCALE]. */
    fun zoomed(factor: Float, cx: Float, cy: Float): Viewport {
        val s = (scale * factor).coerceIn(MIN_SCALE, MAX_SCALE)
        val k = s / scale
        return Viewport(s, cx - (cx - offsetX) * k, cy - (cy - offsetY) * k)
    }

    /** Centers world rect `r` in a `width`×`height` px canvas without changing the scale. */
    fun centeredOn(r: Rect, width: Int, height: Int, density: Float): Viewport {
        val cx = (r.x + r.w / 2).toFloat() * scale * density
        val cy = (r.y + r.h / 2).toFloat() * scale * density
        return copy(offsetX = width / 2f - cx, offsetY = height / 2f - cy)
    }

    companion object {
        const val MIN_SCALE = 0.15f
        const val MAX_SCALE = 4f

        /** Fits `content` (world rect) into the canvas with a margin, never zooming in past 1×. */
        fun fit(content: Rect?, width: Int, height: Int, density: Float, marginDp: Float = 24f): Viewport {
            if (content == null || width <= 0 || height <= 0) {
                return Viewport(1f, marginDp * density, marginDp * density)
            }
            val availW = max(1f, width - 2 * marginDp * density)
            val availH = max(1f, height - 2 * marginDp * density)
            val sx = availW / (max(1.0, content.w).toFloat() * density)
            val sy = availH / (max(1.0, content.h).toFloat() * density)
            val s = min(1f, min(sx, sy)).coerceIn(MIN_SCALE, MAX_SCALE)
            val contentW = content.w.toFloat() * s * density
            val contentH = content.h.toFloat() * s * density
            // Center horizontally; content shorter than the screen starts at the top instead of floating mid-screen.
            val ox = (width - contentW) / 2f - content.x.toFloat() * s * density
            val oy = if (contentH <= availH) marginDp * density - content.y.toFloat() * s * density
            else (height - contentH) / 2f - content.y.toFloat() * s * density
            return Viewport(s, ox, oy)
        }
    }
}
