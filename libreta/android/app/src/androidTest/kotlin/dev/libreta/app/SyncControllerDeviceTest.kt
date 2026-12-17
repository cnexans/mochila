package dev.libreta.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.mochila.sync.net.SyncController
import dev.libreta.app.sync.SyncServices
import dev.libreta.core.LibraryLocation
import dev.libreta.core.LibretaStore
import dev.libreta.core.NotebookFilter
import dev.libreta.core.createNotebook
import dev.libreta.core.notebooks
import dev.libreta.sync.LibretaSyncAdapter
import dev.libreta.sync.LibretaSyncSql
import dev.libreta.sync.SyncStoreIdMap
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDiscoveryEvent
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
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The real controller on the device (M17): the app's controller is idle without consent; two controllers in this
 * process (throwaway libraries, software keys, real TLS 1.3 on the emulator's address and NsdManager) pair by QR, agree
 * on a selection and sync a notebook. Screens are covered by SyncTest on FakeSyncService.
 */
@RunWith(AndroidJUnit4::class)
class SyncControllerDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val dirs = ArrayList<File>()
    private val stores = ArrayList<LibretaStore>()

    @After
    fun tearDown() {
        stores.forEach { runCatching { it.close() } }
        dirs.forEach { it.deleteRecursively() }
    }

    private fun waitUntil(what: String, timeoutMillis: Long = 20_000, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMillis
        while (!condition()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(50)
        }
    }

    private fun side(name: String): Pair<SyncController, LibretaStore> {
        val dir = Files.createTempDirectory(context.cacheDir.toPath(), "sync-$name-").toFile().also { dirs += it }
        val library = LibretaStore(LibraryLocation(File(dir, "library"))).also { stores += it }
        val identity = SyncCertificate.selfSigned(SyncCertificate.generate())
        val controller = SyncController(
            "libreta",
            SyncController.Environment(
                settings = SyncMemoryLifecycleSettings(),
                openStore = { SqlSyncStore(LibretaSyncSql(library)) },
                openAdapter = { LibretaSyncAdapter(library, (it as SqlSyncStore).sql, SyncStoreIdMap(it)) },
                enableAdapter = { (it as LibretaSyncAdapter).enable() },
                identity = { identity },
                connector = { SyncTlsConnector(it) },
                discovery = { NsdDiscovery(context) },
                freeSpace = SyncFixedFreeSpace(10_000_000_000),
                stagingDirectory = { File(dir, "staging") },
                deviceName = { name },
                localEndpoints = { port -> listOf(SyncEndpoint("127.0.0.1", port)) },
                changePollMillis = 200,
            ),
        )
        controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        return controller to library
    }

    @Test
    fun theAppControllerIsIdleWithoutConsent() {
        val c = SyncServices.controller ?: return
        if (c.state.value.consent == SyncConsentState.ON) return // a developer turned sync on in this install
        assertFalse(c.isStarted)
        assertTrue(c.lifecycle.activity.isEmpty())
    }

    @Test
    fun nsdFindsAnotherServiceOfThisApp() {
        val nsd = NsdDiscovery(context)
        val other = NsdDiscovery(context)
        val found = java.util.concurrent.CopyOnWriteArrayList<SyncDiscoveryEvent>()
        other.advertise("mochila-test-${System.nanoTime()}", "libreta", 45999)
        try {
            nsd.browse("libreta") { found += it }
            waitUntil("self-discovery") { found.any { it is SyncDiscoveryEvent.Found && it.service.endpoint.port == 45999 } }
        } finally {
            nsd.stopBrowsing()
            other.stopAdvertising()
        }
    }

    @Test
    fun pairSelectAndSyncANotebook() = runBlocking {
        val (mac, macLibrary) = side("Mac")
        val (phone, phoneLibrary) = side("Pixel")
        phoneLibrary.createNotebook("Física I")
        mac.perform(SyncServiceAction.SetEnabled(true))
        phone.perform(SyncServiceAction.SetEnabled(true))
        mac.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.state.value.pairing is SyncPairingState.ShowingQr }
        val qr = (mac.state.value.pairing as SyncPairingState.ShowingQr).qrText
        phone.perform(SyncServiceAction.StartPairing(SyncServices.decodeQr(qr)!!))
        waitUntil("paired") { mac.state.value.pairing is SyncPairingState.Paired && phone.state.value.pairing is SyncPairingState.Paired }

        val macPin = phone.state.value.devices.single().pin
        val proposal = phone.state.value.proposals.single()
        val library = proposal.outgoing.first { it.kind == dev.mochila.sync.SyncRootKind.LIBRARY }
        phone.perform(SyncServiceAction.ToggleSelection(macPin, library.id, incoming = false))
        phone.perform(SyncServiceAction.ApproveSelection(macPin))
        waitUntil("the Mac is asked") { mac.state.value.proposals.any { it.approvedRemotely } }
        val phonePin = mac.state.value.devices.single().pin
        mac.perform(SyncServiceAction.ApproveSelection(phonePin))
        waitUntil("the notebook arrives", timeoutMillis = 40_000) {
            macLibrary.notebooks(NotebookFilter.All).any { it.notebook.title == "Física I" }
        }
        assertEquals(1, macLibrary.notebooks(NotebookFilter.All).size)
    }
}
