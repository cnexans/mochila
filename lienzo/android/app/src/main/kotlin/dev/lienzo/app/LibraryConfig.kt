package dev.lienzo.app

import android.content.Context
import androidx.annotation.VisibleForTesting
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LinkPreviewer
import java.io.File

/**
 * Where the app's library lives and whether it may use the network. The library is `<filesDir>/library`
 * (private storage). Instrumented tests point both activities at a throwaway directory and turn link
 * previews off before launching them, so they never touch the real library (docs/MOBILE_NOTES.md).
 */
object LibraryConfig {
    @Volatile
    @VisibleForTesting
    var overrideRoot: File? = null

    @Volatile
    @VisibleForTesting
    var networkEnabled: Boolean = true

    fun location(context: Context): LibraryLocation =
        LibraryLocation(overrideRoot ?: File(context.applicationContext.filesDir, "library"))

    /**
     * Link previewer used instead of the network by tests: the recorded HTTP exchanges of `conformance/http/`
     * (`FixtureTransport`), optionally held back to see the placeholder card. Never the live network in tests.
     */
    @Volatile
    @VisibleForTesting
    var previewerOverride: LinkPreviewer? = null

    /**
     * Where MainActivity's system pickers (photos, open and save document) deliver their results, instead of the
     * activity's own registry: tests answer the pickers themselves, also across a recreated activity.
     */
    @Volatile
    @VisibleForTesting
    var activityResultsOverride: androidx.activity.result.ActivityResultRegistry? = null

    /**
     * The link previewer (docs/SPEC.md "Link previews": 8 s per request, the core's chain). Off when [networkEnabled]
     * is false (tests); then cards keep their placeholder and "Actualizar vista previa" says there is no connection.
     */
    fun previewer(): LinkPreviewer = previewerOverride ?: LinkPreviewer(isEnabled = if (networkEnabled) null else false)

    /**
     * Whether cards may load images from the web when the asset store has no copy (a preview's `imageURL`, a video's
     * standard thumbnail). Off with [networkEnabled] (tests: previews must show from the asset store alone).
     */
    val remoteImages: Boolean get() = networkEnabled

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences("lienzo", Context.MODE_PRIVATE)

    /**
     * Sync between the user's devices («Dispositivos»): the user's consent and pause, per library. Separate from
     * [networkEnabled] and link previews: turning previews off never turns sync on, and sync stays off until the user
     * turns it on (RFC «Consent and lifecycle»). Wave 2's SyncController reads them before browsing or listening.
     */
    fun syncConsent(context: Context, location: LibraryLocation): Boolean =
        prefs(context).getBoolean("syncConsent:" + location.path, false)

    fun setSyncConsent(context: Context, location: LibraryLocation, granted: Boolean) {
        prefs(context).edit().putBoolean("syncConsent:" + location.path, granted).apply()
    }

    fun syncPaused(context: Context, location: LibraryLocation): Boolean =
        prefs(context).getBoolean("syncPaused:" + location.path, false)

    fun setSyncPaused(context: Context, location: LibraryLocation, paused: Boolean) {
        prefs(context).edit().putBoolean("syncPaused:" + location.path, paused).apply()
    }

    /** Language of the words of the templates the person last chose (null: by the device's language). */
    fun templateLanguage(context: Context): String? = prefs(context).getString("templateLanguage", null)

    fun setTemplateLanguage(context: Context, language: String) {
        prefs(context).edit().putString("templateLanguage", language).apply()
    }

    /** Last board opened in this library (the share sheet preselects it). */
    fun lastBoard(context: Context, location: LibraryLocation): String? =
        prefs(context).getString("lastBoard:" + location.path, null)

    fun setLastBoard(context: Context, location: LibraryLocation, boardId: String?) {
        prefs(context).edit().apply {
            if (boardId == null) remove("lastBoard:" + location.path) else putString("lastBoard:" + location.path, boardId)
        }.apply()
    }
}
