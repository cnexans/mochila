package dev.libreta.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Random
import kotlin.math.sin

/**
 * Mirror of LibretaCore `InkPerformanceTests.test_lassoIndexMatchesTheFullScan` and the busy-page lasso timing
 * (review round 6): the lasso's band index answers exactly as the plain even-odd test and the edge prefilter keeps
 * every crossing.
 */
class LassoIndexTest {
    private fun fullScanSelected(pts: List<StrokePoint>, style: StrokeStyle, polygon: List<Point>): Boolean {
        if (pts.isEmpty()) return false
        val inside = pts.count { InkMath.pointInPolygon(it.x, it.y, polygon) }
        if (inside * 2 >= pts.size) return true
        fun touches(a: Point, b: Point, r: Double) = polygon.indices.any { j ->
            InkMath.segmentSegmentDistanceSquared(a, b, polygon[j], polygon[(j + 1) % polygon.size]) <= r * r
        }
        if (pts.size == 1) return touches(pts[0].point, pts[0].point, InkGeometry.reach(pts[0], style))
        for (i in 1 until pts.size) {
            val r = swiftMax(InkGeometry.reach(pts[i - 1], style), InkGeometry.reach(pts[i], style))
            if (touches(pts[i - 1].point, pts[i].point, r)) return true
        }
        return false
    }

    @Test
    fun indexMatchesTheFullScan() {
        val rng = Random(77)
        val tools = listOf(InkTool.BALLPOINT, InkTool.PENCIL, InkTool.HIGHLIGHTER, InkTool.FOUNTAIN)
        repeat(40) { round ->
            val n = 3 + rng.nextInt(120)
            val poly = List(n) { Point(600 * rng.nextDouble(), 800 * rng.nextDouble()) }
            val prepared = Lasso.Prepared(poly)
            repeat(400) {
                val x = -50 + 700 * rng.nextDouble()
                val y = -50 + 900 * rng.nextDouble()
                assertEquals("round $round", InkMath.pointInPolygon(x, y, poly), prepared.contains(x, y))
            }
            for (i in 0 until n) {
                val a = poly[i]
                val b = poly[(i + 1) % n]
                assertEquals(InkMath.pointInPolygon(a.x, a.y, poly), prepared.contains(a.x, a.y))
                val mx = (a.x + b.x) / 2
                val my = (a.y + b.y) / 2
                assertEquals(InkMath.pointInPolygon(mx, my, poly), prepared.contains(mx, my))
            }
            repeat(60) { k ->
                val x0 = 600 * rng.nextDouble()
                val y0 = 800 * rng.nextDouble()
                val pts = List(1 + rng.nextInt(30)) { i ->
                    StrokePoint(x0 + i * 2.0, y0 + 5 * sin(i.toDouble()), rng.nextDouble(), 70 * rng.nextDouble(), 0.0, i.toDouble())
                }
                val style = StrokeStyle(tools[k % 4], "#1C1C1EFF", 0.5 + 8 * rng.nextDouble())
                assertEquals("round $round stroke $k", fullScanSelected(pts, style, poly), Lasso.strokeSelected(pts, style, prepared))
            }
        }
        for (poly in listOf(listOf(Point(0.0, 5.0), Point(10.0, 5.0), Point(20.0, 5.0)), List(3) { Point(3.0, 3.0) })) {
            val prepared = Lasso.Prepared(poly)
            for (p in listOf(Point(5.0, 5.0), Point(3.0, 3.0), Point(-1.0, 5.0))) {
                assertEquals(InkMath.pointInPolygon(p.x, p.y, poly), prepared.contains(p.x, p.y))
            }
        }
    }

    @Test
    fun lassoOverABusyPageIsFast() {
        val rng = Random(5)
        val elements = (0 until 2000).map { k ->
            val x = 500 * rng.nextDouble()
            val y = 800 * rng.nextDouble()
            val pts = List(40) { StrokePoint(x + it * 1.5, y + sin(it / 4.0) * 6, 0.5, 0.0, 0.0, it * 8.0) }
            val c = ElementContent.stroke(StrokeStyle(InkTool.BALLPOINT, "#1C1C1EFF", 1.4), pts)
            Element("e$k", "p", "a0", c, c.bounds(), 0, 0)
        }
        val lasso = List(200) { i ->
            val t = i / 200.0 * 2 * Math.PI
            Point(150 + 140 * kotlin.math.cos(t), 250 + 220 * sin(t))
        }
        Lasso.select(lasso, elements) // warm up the JIT
        val t0 = System.nanoTime()
        val selected = Lasso.select(lasso, elements)
        val ms = (System.nanoTime() - t0) / 1e6
        println(String.format(java.util.Locale.ROOT, "[perf] kotlin lasso over 2000 strokes: %.1f ms, %d selected", ms, selected.size))
        assertTrue(selected.size > 100)
        assertTrue("lasso took $ms ms", ms < 400)
    }
}
