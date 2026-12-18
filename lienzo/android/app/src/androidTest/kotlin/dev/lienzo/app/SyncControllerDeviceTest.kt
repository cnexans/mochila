package dev.lienzo.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.mochila.sync.net.SyncController
import dev.lienzo.app.sync.SyncServices
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.sync.LienzoSyncAdapter
import dev.lienzo.sync.LienzoSyncSql
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncFixedFreeSpace
import dev.mochila.sync.SyncLifecycleEvent
import dev.mochila.sync.SyncMemoryLifecycleSettings
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.android.NsdDiscovery
import dev.mochila.sync.net.SyncCertificate
import dev.mochila.sync.net.SyncTlsConnector
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files

/**
 * The real controller on the device (M23): the app's controller is idle without consent; two controllers in this
 * process (throwaway libraries, software keys, real TLS 1.3 and NsdManager) pair by QR and «Olvidar» drops the pin.
 * Screens are covered by SyncTest on FakeSyncService.
 */
@RunWith(AndroidJUnit4::class)
class SyncControllerDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val dirs = ArrayList<File>()

    @After
    fun tearDown() {
        dirs.forEach { it.deleteRecursively() }
    }

    private fun waitUntil(what: String, timeoutMillis: Long = 20_000, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMillis
        while (!condition()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(50)
        }
    }

    private fun side(name: String): SyncController {
        val dir = Files.createTempDirectory(context.cacheDir.toPath(), "sync-$name-").toFile().also { dirs += it }
        val location = LibraryLocation(File(dir, "library"))
        val identity = SyncCertificate.selfSigned(SyncCertificate.generate())
        return SyncController(
            "lienzo",
            SyncController.Environment(
                settings = SyncMemoryLifecycleSettings(),
                openStore = { SqlSyncStore(LienzoSyncSql(LienzoStore(location))) },
                openAdapter = { LienzoSyncAdapter(((it as SqlSyncStore).sql as LienzoSyncSql).store) },
                enableAdapter = { (it as LienzoSyncAdapter).enable() },
                identity = { identity },
                connector = { SyncTlsConnector(it) },
                discovery = { NsdDiscovery(context) },
                freeSpace = SyncFixedFreeSpace(10_000_000_000),
                stagingDirectory = { File(dir, "staging") },
                deviceName = { name },
                localEndpoints = { port -> listOf(SyncEndpoint("127.0.0.1", port)) },
            ),
        ).also { it.lifecycle.handle(SyncLifecycleEvent.Foreground) }
    }

    @Test
    fun theAppControllerIsIdleWithoutConsent() {
        val c = SyncServices.controller ?: return
        if (c.state.value.consent == SyncConsentState.ON) return // a developer turned sync on in this install
        assertFalse(c.isStarted)
        assertTrue(c.lifecycle.activity.isEmpty())
    }

    @Test
    fun pairByQrThenForget() = runBlocking {
        val mac = side("Mac")
        val tablet = side("Tablet")
        mac.perform(SyncServiceAction.SetEnabled(true))
        tablet.perform(SyncServiceAction.SetEnabled(true))
        mac.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.state.value.pairing is SyncPairingState.ShowingQr }
        val qr = (mac.state.value.pairing as SyncPairingState.ShowingQr).qrText
        tablet.perform(SyncServiceAction.StartPairing(SyncServices.decodeQr(qr)!!))
        waitUntil("paired") { mac.state.value.pairing is SyncPairingState.Paired && tablet.state.value.pairing is SyncPairingState.Paired }
        val device = tablet.state.value.devices.single()
        assertEquals("Mac", device.name)
        assertEquals(SyncDeviceSummary.Status.NoSelection, device.status)
        tablet.perform(SyncServiceAction.Forget(device.pin))
        assertTrue(tablet.state.value.devices.isEmpty())
    }
}
