package dev.lienzo.app

import dev.lienzo.core.Rect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GeometryUiTest {
    private val eps = 1e-3

    @Test
    fun screenAndWorldRoundTrip() {
        val v = Viewport(scale = 1.5f, offsetX = 30f, offsetY = -12f)
        val (sx, sy) = v.toScreen(100.0, 40.0, 2f)
        assertEquals(330f, sx, 1e-3f)
        assertEquals(108f, sy, 1e-3f)
        val (wx, wy) = v.toWorld(sx, sy, 2f)
        assertEquals(100.0, wx, eps)
        assertEquals(40.0, wy, eps)
    }

    @Test
    fun zoomKeepsTheFocusPointFixedAndClamps() {
        val v = Viewport(1f, 10f, 20f)
        val before = v.toWorld(200f, 300f, 3f)
        val z = v.zoomed(2f, 200f, 300f)
        val after = z.toWorld(200f, 300f, 3f)
        assertEquals(2f, z.scale, 1e-6f)
        assertEquals(before.first, after.first, eps)
        assertEquals(before.second, after.second, eps)
        assertEquals(Viewport.MAX_SCALE, v.zoomed(100f, 0f, 0f).scale, 1e-6f)
        assertEquals(Viewport.MIN_SCALE, v.zoomed(0.001f, 0f, 0f).scale, 1e-6f)
    }

    @Test
    fun fitShowsEverythingWithoutZoomingIn() {
        val content = Rect(-100.0, 50.0, 2000.0, 600.0)
        val v = Viewport.fit(content, 1000, 2000, 2.5f)
        assertTrue(v.scale < 1f)
        val (l, t) = v.toScreen(content.x, content.y, 2.5f)
        val (r, b) = v.toScreen(content.x + content.w, content.y + content.h, 2.5f)
        assertTrue(l >= 0f && r <= 1000f && t >= 0f && b <= 2000f)
        assertEquals(1f, Viewport.fit(Rect(0.0, 0.0, 100.0, 100.0), 1000, 2000, 2.5f).scale, 1e-6f)
    }

    @Test
    fun centersOnARect() {
        val v = Viewport(2f, 0f, 0f).centeredOn(Rect(100.0, 100.0, 50.0, 50.0), 800, 600, 1f)
        val (x, y) = v.toScreen(125.0, 125.0, 1f)
        assertEquals(400f, x, 1e-3f)
        assertEquals(300f, y, 1e-3f)
    }

    @Test
    fun connectionsLeaveTheFacingSides() {
        val a = Rect(0.0, 0.0, 100.0, 50.0)
        val right = ConnectionCurve.between(a, Rect(300.0, 0.0, 100.0, 50.0))
        assertEquals(100f to 25f, right.sx to right.sy)
        assertEquals(300f to 25f, right.ex to right.ey)
        assertEquals(1f to 0f, right.endDirection())
        val below = ConnectionCurve.between(a, Rect(0.0, 300.0, 100.0, 50.0))
        assertEquals(50f to 50f, below.sx to below.sy)
        assertEquals(50f to 300f, below.ex to below.ey)
        val left = ConnectionCurve.between(a, Rect(-300.0, 10.0, 100.0, 50.0))
        assertEquals(0f, left.sx)
        assertEquals(-200f, left.ex)
        val (mx, _) = right.point(0.5f)
        assertEquals(200f, mx, 1e-3f)
    }
}
