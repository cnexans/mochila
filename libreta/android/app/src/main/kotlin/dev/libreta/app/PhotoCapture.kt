package dev.libreta.app

/**
 * The camera permission gate before «Tomar foto». The manifest declares android.permission.CAMERA (the sync QR scanner,
 * F-096), and Android then refuses ACTION_IMAGE_CAPTURE with a SecurityException until that permission is granted, so
 * photo capture asks for it first and launches the camera only on grant. Pure, so a unit test covers it.
 */
internal object PhotoCapture {
    fun start(
        granted: Boolean,
        request: (onResult: (Boolean) -> Unit) -> Unit,
        launch: () -> Unit,
        denied: () -> Unit,
    ) {
        if (granted) return launch()
        request { ok -> if (ok) launch() else denied() }
    }

    const val DENIED_MESSAGE = "Libreta necesita permiso para usar la cámara"
}
