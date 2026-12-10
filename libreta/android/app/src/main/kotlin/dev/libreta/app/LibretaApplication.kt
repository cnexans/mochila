package dev.libreta.app

import android.app.Application
import dev.libreta.core.ImageCodecs
import dev.libreta.core.PdfImporter

/**
 * Installs the platform seams of the Kotlin core (docs/ANDROID_NOTES.md "Platform seams"): pixel work for image
 * import, the PDF first-page thumbnail for imported PDFs, and MathJax in an isolated JavaScript sandbox.
 */
class LibretaApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        ImageCodecs.codec = AndroidImageCodec
        PdfImporter.thumbnailRenderer = PdfPages.thumbnailRenderer(this)
        Fonts.init(this)
        MathSupport.install(this)
        HandwritingModel.install(this)
    }
}
