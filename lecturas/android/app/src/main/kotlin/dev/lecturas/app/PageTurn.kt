package dev.lecturas.app

import android.view.Choreographer
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.sign
import kotlin.math.sqrt

/**
 * How a page turn feels (docs/SPEC.md «Reader» Turning pages; Carlos's «como en Apple Libros»): the page follows the
 * finger or the pen during the drag, and on release it completes or springs back with physics seeded by the gesture's
 * velocity. Pure rules here (JVM-tested in PageTurnTest); [SpringDriver] runs them on the display's frames.
 *
 * - A release turns when the drag went ≥ 40 dp, or when the finger was flung > 300 dp/s in the drag's direction
 *   (a quick short flick turns; a flick back against the drag cancels it).
 * - Past the first or last page the drag rubber-bands (the iOS formula: it slows down the farther it goes).
 */
object PageTurn {
    const val DISTANCE_DP = 40f
    const val FLING_DP_PER_S = 300f

    /**
     * The direction a released drag settles to: +1 next page, −1 previous page, 0 back to the current one.
     * `offset` is how far the page moved (px, positive = to the right, i.e. towards the previous page); `velocity` the
     * finger's horizontal velocity at release (px/s, positive = to the right).
     */
    fun direction(offset: Float, velocity: Float, density: Float, canPrevious: Boolean = true, canNext: Boolean = true): Int {
        val dir = when {
            abs(velocity) > FLING_DP_PER_S * density && (offset == 0f || sign(velocity) == sign(offset)) -> -sign(velocity).toInt()
            abs(velocity) > FLING_DP_PER_S * density -> 0
            offset <= -DISTANCE_DP * density -> 1
            offset >= DISTANCE_DP * density -> -1
            else -> 0
        }
        return when {
            dir > 0 && !canNext -> 0
            dir < 0 && !canPrevious -> 0
            else -> dir
        }
    }

    /** Rubber band past an edge: `overshoot` px of finger travel shown as less and less page travel (≤ `dimension`). */
    fun rubber(overshoot: Float, dimension: Float, c: Float = 0.55f): Float {
        if (overshoot == 0f || dimension <= 0f) return 0f
        val x = abs(overshoot)
        return sign(overshoot) * (1f - 1f / (x * c / dimension + 1f)) * dimension
    }

    /** Spring of a turn that completes: critically damped (no overshoot past the next page), about 0.3 s. */
    val TURN = SpringParams(stiffness = 320f, dampingRatio = 1f, noOvershoot = true)

    /** Spring back to the current page (and off an edge): slightly under-damped, a small natural bounce. */
    val BACK = SpringParams(stiffness = 420f, dampingRatio = 0.78f)
}

/** `noOvershoot`: the value stops at the target instead of passing it (a very fast fling would show a sliver past it). */
data class SpringParams(val stiffness: Float, val dampingRatio: Float, val noOvershoot: Boolean = false)

/**
 * A damped spring (unit mass) from `value` towards `target`, stepped by the frame's elapsed time with the exact
 * solution of the oscillator (stable at any frame rate, like `androidx.dynamicanimation`'s SpringForce).
 */
class Spring(var value: Float, var velocity: Float, val target: Float, val params: SpringParams) {
    /** At rest within half a pixel and 20 px/s of the target. */
    val atRest: Boolean get() = abs(value - target) < 0.5f && abs(velocity) < 20f

    fun step(dtSeconds: Float) {
        val t = dtSeconds.toDouble().coerceIn(0.0, 0.064)
        if (t <= 0.0) return
        val w0 = sqrt(params.stiffness.toDouble())
        val z = params.dampingRatio.toDouble()
        val x0 = (value - target).toDouble()
        val v0 = velocity.toDouble()
        val x: Double
        val v: Double
        if (z < 1.0) {
            val wd = w0 * sqrt(1 - z * z)
            val a = x0
            val b = (v0 + z * w0 * x0) / wd
            val e = exp(-z * w0 * t)
            val c = kotlin.math.cos(wd * t)
            val s = kotlin.math.sin(wd * t)
            x = e * (a * c + b * s)
            v = e * ((b * wd - z * w0 * a) * c - (a * wd + z * w0 * b) * s)
        } else {
            // Critically damped (over-damping is not used).
            val a = x0
            val b = v0 + w0 * x0
            val e = exp(-w0 * t)
            x = e * (a + b * t)
            v = e * (b - w0 * (a + b * t))
        }
        if (params.noOvershoot && x0 != 0.0 && sign(x) != sign(x0)) {
            value = target
            velocity = 0f
            return
        }
        value = (target + x).toFloat()
        velocity = v.toFloat()
        if (atRest) { value = target; velocity = 0f }
    }
}

/**
 * Runs a [Spring] on the display's frames (Choreographer), calling `onValue` each frame and `onEnd` once at rest.
 * `cancel()` stops it where it is (no `onEnd`).
 */
class SpringDriver(
    from: Float, velocity: Float, target: Float, params: SpringParams,
    private val onValue: (Float) -> Unit, private val onEnd: () -> Unit,
) : Choreographer.FrameCallback {
    val spring = Spring(from, velocity, target, params)
    private var last = 0L
    var running = false
        private set

    val target: Float get() = spring.target

    fun start(): SpringDriver {
        running = true
        last = 0L
        // «Quitar animaciones» (animator duration scale 0): straight to the end.
        if (!android.animation.ValueAnimator.areAnimatorsEnabled()) {
            finish()
            return this
        }
        Choreographer.getInstance().postFrameCallback(this)
        return this
    }

    fun cancel() {
        if (!running) return
        running = false
        Choreographer.getInstance().removeFrameCallback(this)
    }

    /** Jumps to the end now (`onEnd` runs). */
    fun finish() {
        if (!running) return
        cancel()
        spring.value = spring.target
        spring.velocity = 0f
        onValue(spring.target)
        onEnd()
    }

    override fun doFrame(frameTimeNanos: Long) {
        if (!running) return
        if (last != 0L) spring.step((frameTimeNanos - last) / 1e9f) else spring.step(1f / 120f)
        last = frameTimeNanos
        onValue(spring.value)
        if (spring.atRest) {
            running = false
            onEnd()
        } else Choreographer.getInstance().postFrameCallback(this)
    }
}

/**
 * The finger's horizontal velocity at release (px/s), from the samples of the last 80 ms before the last movement
 * (batched history included). A finger held still for 100 ms before lifting has stopped (0). Used instead of the
 * platform's VelocityTracker, whose estimate at ACTION_UP came out 0 for short, quick flicks.
 */
class FlingVelocity(private val windowMs: Long = 80, private val stopMs: Long = 100) {
    private val times = LongArray(SIZE)
    private val xs = FloatArray(SIZE)
    private var count = 0
    private var next = 0

    fun reset() { count = 0; next = 0 }

    fun add(timeMs: Long, x: Float) {
        times[next] = timeMs
        xs[next] = x
        next = (next + 1) % SIZE
        if (count < SIZE) count++
    }

    fun add(e: android.view.MotionEvent) {
        for (h in 0 until e.historySize) add(e.getHistoricalEventTime(h), e.getHistoricalX(h))
        add(e.eventTime, e.x)
    }

    /** Velocity in px/s when lifted at `upTimeMs`. */
    fun velocity(upTimeMs: Long): Float {
        if (count < 2) return 0f
        val last = (next - 1 + SIZE) % SIZE
        val tl = times[last]
        if (upTimeMs - tl > stopMs) return 0f
        var first = last
        for (k in 1 until count) {
            val i = (last - k + SIZE) % SIZE
            if (tl - times[i] > windowMs) break
            first = i
        }
        if (first == last) {
            // One sample in the window: the step from the one before.
            val prev = (last - 1 + SIZE) % SIZE
            val dt = tl - times[prev]
            return if (dt in 1..stopMs) (xs[last] - xs[prev]) * 1000f / dt else 0f
        }
        val dt = tl - times[first]
        return if (dt <= 0) 0f else (xs[last] - xs[first]) * 1000f / dt
    }

    companion object {
        private const val SIZE = 32
    }
}
