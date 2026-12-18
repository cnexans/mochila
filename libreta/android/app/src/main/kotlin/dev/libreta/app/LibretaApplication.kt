package dev.libreta.app

import android.app.Application
import dev.libreta.core.ImageCodecs
import dev.libreta.core.PdfImporter

/**
 * Installs the platform seams of the Kotlin core (docs/ANDROID_NOTES.md "Platform seams"): pixel work for image
 * import, the PDF first-page thumbnail for imported PDFs, and MathJax in an isolated JavaScript sandbox; and the sync
 * controller («Mis dispositivos»), which stays idle until the user turns sync on.
 */
class LibretaApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        ImageCodecs.codec = AndroidImageCodec
        PdfImporter.thumbnailRenderer = PdfPages.thumbnailRenderer(this)
        Fonts.init(this)
        MathSupport.install(this)
        HandwritingModel.install(this)
        // Sync between the user's devices: builds the controller and its lifecycle hooks; nothing runs until consent.
        dev.libreta.app.sync.SyncServices.start(this)
    }
}
