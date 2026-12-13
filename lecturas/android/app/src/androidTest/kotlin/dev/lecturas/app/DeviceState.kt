package dev.lecturas.app

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.PointF
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.Window
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

/**
 * The emulator as the injected-input tests need it, and evidence when it is not.
 *
 * Tests that inject MotionEvents through the system (`UiAutomation.injectInputEvent`, [Stylus]) depend on the app's
 * window being the one that receives touches at that point of the screen. On a cold emulator another window can
 * take them for a while (a system dialog, the notification shade, a window of the IME or System UI): the injection
 * still succeeds and the canvas never sees the events, so the test times out waiting for ink that was never drawn.
 * [ensureInputReaches] proves delivery to the app's window with a harmless probe (a mouse hover, which neither inks
 * nor counts as pen or palm activity) before a test injects anything, tries to clear what blocks it, and otherwise fails at once with
 * the window and input state instead of 15 s later with "timed out waiting".
 */
object DeviceState {
    private const val TAG = "LecturasTest"
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()

    fun shell(cmd: String): String =
        instrumentation.uiAutomation.executeShellCommand(cmd).use { fd ->
            ParcelFileDescriptor.AutoCloseInputStream(fd).readBytes().toString(Charsets.UTF_8)
        }

    /** The additional test output directory (pulled by Gradle into build/outputs/connected_android_test_additional_output). */
    fun outputDir(): File? = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")?.let { File(it).apply { mkdirs() } }

    /** The window that has input focus, as `dumpsys window` names it (null when none). */
    fun focusedWindow(): String? =
        shell("dumpsys window").lineSequence().firstOrNull { it.trim().startsWith("mCurrentFocus=") }
            ?.substringAfter("mCurrentFocus=")?.trim()?.takeIf { it != "null" }

    /** Screenshot, windows, input dispatcher and activities, saved under `diagnostics/<name>/` of the test output. */
    fun capture(name: String): File? {
        val dir = File(outputDir() ?: return null, "diagnostics/" + name.replace(Regex("[^A-Za-z0-9._-]"), "_")).apply { mkdirs() }
        runCatching {
            instrumentation.uiAutomation.takeScreenshot()?.let { bmp ->
                File(dir, "screen.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
        }
        for ((file, cmd) in listOf(
            "windows.txt" to "dumpsys window windows",
            "window.txt" to "dumpsys window",
            "input.txt" to "dumpsys input",
            "activities.txt" to "dumpsys activity activities",
        )) {
            runCatching { File(dir, file).writeText(shell(cmd)) }
        }
        Log.w(TAG, "diagnostics saved in $dir (focus: ${runCatching { focusedWindow() }.getOrNull()})")
        return dir
    }

    /** Clears what commonly sits over the app on a cold emulator (shade, system dialogs, keyguard). */
    fun recover() {
        shell("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
        shell("cmd statusbar collapse")
        shell("wm dismiss-keyguard")
        val focus = focusedWindow()
        // Another app's window (a system "not responding" dialog, say) has the focus: Back closes it. Never sent when
        // the app itself (or nobody) has the focus, where it would close the editor.
        if (focus != null && !focus.contains(instrumentation.targetContext.packageName)) {
            Log.w(TAG, "focus is on $focus: sending Back")
            shell("input keyevent KEYCODE_BACK")
        }
        instrumentation.waitForIdleSync()
        SystemClock.sleep(500)
    }

    /**
     * True when an injected pointer event at the center of `view` reaches the window of `view` within `timeoutMs`
     * (seen by its `Window.Callback`, before any view handles it). The probe is a mouse hover (enter, move, exit): no
     * ink, no tap, and not a stylus, so palm rejection and «a stylus was seen» are untouched.
     */
    fun probe(activity: Activity, view: View, onUi: (() -> Unit) -> Unit, timeoutMs: Long = 2_000): Boolean {
        val seen = AtomicInteger()
        var center = PointF()
        var original: Window.Callback? = null
        onUi {
            val loc = IntArray(2)
            view.getLocationOnScreen(loc)
            center = PointF(loc[0] + view.width / 2f, loc[1] + view.height / 2f)
            val cb = activity.window.callback
            original = cb
            activity.window.callback = object : Window.Callback by cb {
                override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
                    if (event.isFromSource(InputDevice.SOURCE_MOUSE)) seen.incrementAndGet()
                    return cb.dispatchGenericMotionEvent(event)
                }
            }
        }
        try {
            val t = SystemClock.uptimeMillis()
            fun hover(action: Int, dx: Float) {
                val props = arrayOf(MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_MOUSE })
                val coords = arrayOf(MotionEvent.PointerCoords().apply { x = center.x + dx; y = center.y })
                val e = MotionEvent.obtain(t, SystemClock.uptimeMillis(), action, 1, props, coords, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_MOUSE, 0)
                try {
                    instrumentation.uiAutomation.injectInputEvent(e, true)
                } finally {
                    e.recycle()
                }
            }
            hover(MotionEvent.ACTION_HOVER_ENTER, 0f)
            hover(MotionEvent.ACTION_HOVER_MOVE, 2f)
            val end = SystemClock.uptimeMillis() + timeoutMs
            while (seen.get() == 0 && SystemClock.uptimeMillis() < end) {
                instrumentation.waitForIdleSync()
                SystemClock.sleep(20)
            }
            hover(MotionEvent.ACTION_HOVER_EXIT, 2f)
            instrumentation.waitForIdleSync()
            return seen.get() > 0
        } finally {
            onUi { original?.let { activity.window.callback = it } }
        }
    }

    /**
     * Makes sure injected input reaches `view` (see the class comment): probe; if it does not arrive, save the
     * evidence, clear the usual culprits and probe again; fail with the evidence after `attempts`.
     */
    fun ensureInputReaches(activity: Activity, view: View, onUi: (() -> Unit) -> Unit, name: String, attempts: Int = 4) {
        repeat(attempts) { attempt ->
            if (probe(activity, view, onUi)) {
                if (attempt > 0) Log.w(TAG, "$name: input reaches the canvas after ${attempt} recovery attempt(s)")
                return
            }
            val dir = capture("$name-input-$attempt")
            Log.w(TAG, "$name: injected input did not reach the canvas (attempt ${attempt + 1}); evidence in $dir")
            recover()
        }
        throw AssertionError(
            "Injected input does not reach the canvas: another window takes it (focus: ${focusedWindow()}). " +
                "Screenshot and dumpsys output are in the test's additional output (diagnostics/$name-input-*).",
        )
    }
}

/** Saves a screenshot and the window/input state when a test fails (while its activity is still up). */
class DiagnosticsOnFailure : TestWatcher() {
    override fun failed(e: Throwable?, description: Description) {
        runCatching { DeviceState.capture("${description.testClass.simpleName}.${description.methodName}-failed") }
    }
}
