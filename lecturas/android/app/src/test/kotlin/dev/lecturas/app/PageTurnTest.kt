package dev.lecturas.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/**
 * Page turns «como en Apple Libros» (review round 2): a quick short flick turns (SPEC «≥ 40 pt or a fling > 300
 * pt/s»), a flick back against the drag cancels, edges rubber-band, and the settle is a velocity-seeded spring.
 */
class PageTurnTest {
    private val d = 2.625f // a phone's density

    @Test
    fun distanceAloneTurnsPastFortyDp() {
        assertEquals(1, PageTurn.direction(-41 * d, 0f, d))
        assertEquals(-1, PageTurn.direction(41 * d, 0f, d))
        assertEquals(0, PageTurn.direction(-39 * d, 0f, d))
    }

    @Test
    fun aQuickShortFlickTurns() {
        // 12 dp of travel, but flung at 900 dp/s to the left: next page.
        assertEquals(1, PageTurn.direction(-12 * d, -900 * d, d))
        assertEquals(-1, PageTurn.direction(12 * d, 900 * d, d))
        // A slow release under 40 dp stays.
        assertEquals(0, PageTurn.direction(-12 * d, -200 * d, d))
    }

    @Test
    fun aFlickAgainstTheDragCancels() {
        assertEquals(0, PageTurn.direction(-120 * d, 800 * d, d))
        assertEquals(0, PageTurn.direction(120 * d, -800 * d, d))
    }

    @Test
    fun edgesNeverTurn() {
        assertEquals(0, PageTurn.direction(-200 * d, -2000 * d, d, canNext = false))
        assertEquals(0, PageTurn.direction(200 * d, 2000 * d, d, canPrevious = false))
    }

    @Test
    fun rubberBandSlowsDownAndIsBounded() {
        val w = 1080f
        val a = PageTurn.rubber(100f, w)
        val b = PageTurn.rubber(200f, w)
        assertTrue(a in 1f..100f)
        assertTrue(b - a < a) // each extra px of finger moves the page less
        assertTrue(PageTurn.rubber(1e6f, w) < w)
        assertEquals(-a, PageTurn.rubber(-100f, w), 1e-3f)
    }

    private fun run(s: Spring, maxSeconds: Float = 3f): Float {
        var t = 0f
        while (!s.atRest && t < maxSeconds) { s.step(1 / 120f); t += 1 / 120f }
        return t
    }

    @Test
    fun turnSpringIsFasterWithAFlingAndNeverOvershoots() {
        val w = 1080f
        val slow = Spring(-100f, 0f, -w, PageTurn.TURN)
        val fast = Spring(-100f, -6000f, -w, PageTurn.TURN)
        var minFast = 0f
        var t = 0f
        while (!fast.atRest && t < 3f) { fast.step(1 / 120f); minFast = minOf(minFast, fast.value); t += 1 / 120f }
        val tSlow = run(slow)
        assertTrue("fast $t vs slow $tSlow", t < tSlow)
        assertTrue("settles in under 0.6 s ($tSlow)", tSlow < 0.6f)
        assertTrue("never past the next page ($minFast)", minFast >= -w - 0.5f)
        assertEquals(-w, fast.value, 0.01f)
    }

    @Test
    fun backSpringBouncesALittleAndRests() {
        val s = Spring(60f, 0f, 0f, PageTurn.BACK)
        var crossed = false
        var t = 0f
        while (!s.atRest && t < 3f) { s.step(1 / 60f); if (s.value < 0f) crossed = true; t += 1 / 60f }
        assertTrue(crossed)
        assertTrue(t < 1f)
        assertEquals(0f, s.value, 0f)
    }

    @Test
    fun springIsFrameRateIndependent() {
        val a = Spring(-300f, -1500f, -1000f, PageTurn.TURN)
        val b = Spring(-300f, -1500f, -1000f, PageTurn.TURN)
        repeat(12) { a.step(1 / 120f) }
        repeat(6) { b.step(1 / 60f) }
        assertTrue(abs(a.value - b.value) < 1f)
    }
}

class FlingVelocityTest {
    @Test
    fun aQuickFlickHasItsSpeed() {
        val v = FlingVelocity()
        // 90 px in 50 ms, lifted right away: 1800 px/s.
        for (k in 0..5) v.add(1000L + k * 10, 500f - k * 18f)
        assertEquals(-1800f, v.velocity(1052L), 1f)
    }

    @Test
    fun aFingerHeldStillHasStopped() {
        val v = FlingVelocity()
        for (k in 0..5) v.add(1000L + k * 10, 500f - k * 18f)
        assertEquals(0f, v.velocity(1200L), 0f)
    }

    @Test
    fun onlyTheLastMomentCounts() {
        val v = FlingVelocity()
        // A slow drag (10 px / 20 ms) then a quick end (40 px / 10 ms).
        for (k in 0..20) v.add(1000L + k * 20, 800f - k * 10f)
        var x = 800f - 200f
        for (k in 1..8) { x -= 40f; v.add(1400L + k * 10, x) }
        assertTrue(v.velocity(1480L) < -3500f)
    }
}
