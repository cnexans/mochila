package dev.libreta.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/** Mirror of LibretaCore `InkSparseTests`: sparse samples, the eraser and mouse taper, the pencil's local pressure. */
class InkSparseTest {
    private fun onCurve(o: InkOutline): List<Point> = o.paths.flatMap { it.commands }.mapNotNull {
        when (it) {
            is PathCommand.Move -> it.p
            is PathCommand.Line -> it.p
            is PathCommand.Quad -> it.to
            is PathCommand.Cubic -> it.to
            else -> null
        }
    }

    @Test
    fun sparseCircleIsRound() {
        val pts = (0..12).map { k ->
            val a = k / 12.0 * 2 * Math.PI
            StrokePoint(100 + 20 * cos(a), 100 + 20 * sin(a), 0.5)
        }
        val o = InkGeometry.outline(pts, StrokeStyle(InkTool.BALLPOINT, "#000000FF", 2.0))
        var checked = 0
        for (p in onCurve(o)) {
            val angle = atan2(p.y - 100, p.x - 100) * 180 / Math.PI
            if (abs(angle) <= 40) continue
            val d = hypot(p.x - 100, p.y - 100)
            assertTrue("$d", d > 18.94 && d < 21.06)
            checked++
        }
        assertTrue(checked > 40)
        val v = listOf(0.0 to 0.0, 10.0 to 20.0, 20.0 to 0.0).map { StrokePoint(it.first, it.second, 0.5) }
        assertEquals(3, InkGeometry.densify(v).size)
        val jump = listOf(StrokePoint(0.0, 0.0, null, azimuth = 350.0), StrokePoint(6.0, 0.0, null, azimuth = 40.0))
        assertEquals(8, InkGeometry.densify(jump, roll = true).size)
        assertEquals(2, InkGeometry.densify(jump).size)
        val dense = (0 until 50).map { StrokePoint(it * 0.4, sin(it * 0.04) * 5, 0.5) }
        assertEquals(dense.size, InkGeometry.densify(dense).size)
    }

    @Test
    fun preciseEraserKeepsMouseTaper() {
        val style = StrokeStyle(InkTool.FOUNTAIN, "#000000FF", 2.0)
        val pts = (0..20).map { StrokePoint(it * 5.0, 0.0, null, time = it * 8.0) }
        val pieces = Eraser.split(pts, style, listOf(Point(50.0, 0.0)), 5.0)
        assertEquals(2, pieces.size)
        val left = pieces.first()
        assertEquals(0.5, left.last().pressure!!, 1e-9)
        val cutX = left.last().x
        val nearCut = onCurve(InkGeometry.outline(left, style)).filter { it.x > cutX - 1.5 && it.x <= cutX + 1.5 }
        assertEquals(1.0, nearCut.maxOf { abs(it.y) }, 0.02)
        val whole = onCurve(InkGeometry.outline(pts, style))
        for (x in listOf(2.0, 10.0, 25.0)) {
            fun width(ps: List<Point>) = ps.filter { abs(it.x - x) < 0.3 }.maxOfOrNull { abs(it.y) } ?: -1.0
            assertEquals(width(whole), width(onCurve(InkGeometry.outline(left, style))), 0.02)
        }
        assertEquals(0.0, InkGeometry.taperedPressures(pts, style).first().pressure!!, 0.0)
    }

    @Test
    fun pencilFollowsLocalPressure() {
        val pts = (0..40).map { StrokePoint(it * 2.5, 0.0, 0.05 + 0.9 * it / 40.0) }
        val style = StrokeStyle(InkTool.PENCIL, "#4A4A4AFF", 1.6)
        val paint = InkGeometry.outline(pts, style, 9).paint
        val g = paint.grain!!
        assertNotNull(g.pressure)
        val flatGrain = g.copy(strength = 0.0)
        val light = InkGeometry.grainAlpha(3.0, 0.0, flatGrain)
        val middle = InkGeometry.grainAlpha(50.0, 0.0, flatGrain)
        assertTrue(light < 0.6)
        // Review round 3: the paint's opacity is the stroke's largest local opacity (the hardest end), factors <= 1.
        val largest = 0.35 + 0.65 * 0.95
        assertEquals(largest, paint.opacity, 1e-9)
        assertEquals((0.35 + 0.65 * 0.5) / largest, middle, 0.02)
        assertEquals(1.0, InkGeometry.grainAlpha(100.0, 0.0, flatGrain), 0.02)
        assertTrue(light < middle)
        assertNull(InkGeometry.outline(pts.map { it.copy(pressure = null) }, style, 9).paint.grain?.pressure)
    }
}
