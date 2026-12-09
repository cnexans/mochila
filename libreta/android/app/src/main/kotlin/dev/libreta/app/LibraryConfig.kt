package dev.libreta.app

import android.content.Context
import androidx.activity.result.ActivityResultRegistry
import androidx.annotation.VisibleForTesting
import dev.libreta.core.LibraryLocation
import dev.libreta.core.LibretaStore
import dev.libreta.core.runMaintenance
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import java.io.File
import java.util.concurrent.Executors

/**
 * Where the library lives: `filesDir/libreta` (docs/SPEC.md "Architecture"). Instrumented tests point the app at a
 * throwaway directory ([overrideRoot]) before launching an activity, so a test never opens the real library
 * (the Android counterpart of `LIBRETA_HOME`).
 */
object LibraryConfig {
    @Volatile
    @VisibleForTesting
    var overrideRoot: File? = null

    /**
     * Tool settings (pens, colors, favorites) are kept in memory only when set (tests start from the defaults and
     * leave nothing behind).
     */
    @Volatile
    @VisibleForTesting
    var ephemeralSettings: Boolean = false

    /** Low-latency front-buffered ink (CanvasFrontBufferedRenderer); off = the wet stroke is drawn by the view. */
    @Volatile
    var frontBufferedInk: Boolean = true

    /** Where MainActivity's system pickers deliver their results (tests answer them instead of the system UI). */
    @Volatile
    @VisibleForTesting
    var activityResultsOverride: ActivityResultRegistry? = null

    /** Replaces the system share sheet (tests receive the exported file instead of a chooser on top of the app). */
    @Volatile
    @VisibleForTesting
    var shareOverride: ((File, String) -> Unit)? = null

    fun root(context: Context): File = overrideRoot ?: File(context.applicationContext.filesDir, "libreta")

    fun location(context: Context): LibraryLocation = LibraryLocation(root(context))
}

/**
 * The process's one store (docs/CORE_API.md: one connection per process, calls serialized). Reopened when the
 * location changes (tests switch libraries); maintenance (trash purge after 30 days, undo log pruning, unreferenced
 * assets) runs once per opened library, off the main thread.
 */
object Libraries {
    private var current: LibretaStore? = null
    private var maintained = HashSet<String>()

    /** Every store write and slow read of the app runs here, in order (one thread: operations never interleave). */
    val dispatcher: CoroutineDispatcher = Executors.newSingleThreadExecutor { r ->
        Thread(r, "libreta-store").apply { isDaemon = true }
    }.asCoroutineDispatcher()

    @Synchronized
    fun store(context: Context): LibretaStore {
        val location = LibraryConfig.location(context)
        current?.let { if (it.location.root == location.root) return it }
        current?.let { runCatching { it.close() } }
        val store = LibretaStore(location)
        current = store
        return store
    }

    /** Runs maintenance once per library (at launch). */
    fun maintain(store: LibretaStore) {
        val key = store.location.path
        synchronized(this) { if (!maintained.add(key)) return }
        runCatching { store.runMaintenance() }
    }

    @VisibleForTesting
    @Synchronized
    fun closeForTests() {
        current?.let { runCatching { it.close() } }
        current = null
    }
}
