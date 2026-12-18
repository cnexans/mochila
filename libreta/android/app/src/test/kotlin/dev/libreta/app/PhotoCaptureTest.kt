package dev.libreta.app

import org.junit.Assert.assertEquals
import org.junit.Test

/** «Tomar foto» asks for the declared CAMERA permission before launching the camera (regression after F-096). */
class PhotoCaptureTest {
    private val log = ArrayList<String>()

    private fun start(granted: Boolean, answer: Boolean? = null) = PhotoCapture.start(
        granted = granted,
        request = { onResult -> log += "request"; answer?.let(onResult) },
        launch = { log += "launch" },
        denied = { log += "denied" },
    )

    @Test fun grantedLaunchesWithoutAsking() {
        start(granted = true)
        assertEquals(listOf("launch"), log)
    }

    @Test fun notGrantedAsksFirstAndLaunchesOnGrant() {
        start(granted = false, answer = true)
        assertEquals(listOf("request", "launch"), log)
    }

    @Test fun deniedNeverLaunches() {
        start(granted = false, answer = false)
        assertEquals(listOf("request", "denied"), log)
    }

    @Test fun pendingRequestLaunchesNothingYet() {
        start(granted = false)
        assertEquals(listOf("request"), log)
    }
}
