package dev.mochila.sync.net

import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncDiscovery
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncLifecycleEvent
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncMemoryDiscovery
import dev.mochila.sync.SyncMemoryDiscoveryNetwork
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncServiceAction
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncDiagnostics
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncSessionState
import dev.mochila.sync.SyncSessionSummary
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicInteger

/**
 * The consent gate and lifecycle of the real controller (RFC «Consent and lifecycle»), on the JVM with in-memory
 * fakes: nothing exists and nothing listens before consent; `onStop` closes the listener; QR pairing between two
 * controllers trusts both pins; an approved selection becomes a proposed grant.
 */
class SyncControllerTest {
    /** Security round: a peer's title and kind never describe content of this device (Swift twin in SyncControllerTests). */
    @Test
    fun aPeerCannotRelabelLocalContentInItsProposal() {
        val library = dev.mochila.sync.WireUuid.random()
        val doc = dev.mochila.sync.WireUuid.random()
        val remote = dev.mochila.sync.WireUuid.random()
        val local = listOf(
            dev.mochila.sync.SyncRoot(library, dev.mochila.sync.SyncRootKind.LIBRARY, "Biblioteca", null, 0),
            dev.mochila.sync.SyncRoot(doc, dev.mochila.sync.SyncRootKind.DOCUMENT, "Diario", library, 10),
        )
        fun entry(id: dev.mochila.sync.WireUuid, kind: dev.mochila.sync.SyncRootKind, title: String) =
            dev.mochila.sync.SyncMessage.RootEntry(id, kind, title)
        assertEquals(null, SyncController.incomingItems(listOf(entry(library, dev.mochila.sync.SyncRootKind.FOLDER, "Fotos del viaje")), local))
        assertEquals(null, SyncController.incomingItems(listOf(entry(doc, dev.mochila.sync.SyncRootKind.FOLDER, "Fotos")), local))
        val items = SyncController.incomingItems(
            listOf(
                entry(library, dev.mochila.sync.SyncRootKind.LIBRARY, "Fotos del viaje"),
                entry(doc, dev.mochila.sync.SyncRootKind.DOCUMENT, "Fotos"),
                entry(remote, dev.mochila.sync.SyncRootKind.DOCUMENT, "Recetas"),
            ),
            local,
        )!!
        assertEquals(listOf("Toda la biblioteca", "Diario (${SyncController.ALSO_HERE})", "Recetas"), items.map { it.title })
        assertEquals(
            listOf(dev.mochila.sync.SyncRootKind.LIBRARY, dev.mochila.sync.SyncRootKind.DOCUMENT, dev.mochila.sync.SyncRootKind.DOCUMENT),
            items.map { it.kind },
        )
    }

    private val lan = MemoryNetwork()
    private val dns = SyncMemoryDiscoveryNetwork()

    private inner class Side(
        consent: Boolean = false,
        val name: String = "Pixel",
        dnsNetwork: SyncMemoryDiscoveryNetwork = dns,
        codePairing: Boolean = true,
        peerEndpoint: () -> SyncEndpoint? = { null },
    ) {
        val settings = CountingSettings(consent)
        val store = TestStore()
        val adapter = TestAdapter()
        val identity: SyncLocalIdentity = SyncCertificate.selfSigned(SyncCertificate.generate())
        val connector = lan.connector(identity.pin)
        val discovery = SyncMemoryDiscovery(dnsNetwork)
        val created = AtomicInteger()
        val free = FixedFreeSpace(10_000_000_000)
        val staging: File = Files.createTempDirectory("sync-staging").toFile()
        val diagnostics = SyncDiagnostics()
        val controller = SyncController(
            "libreta",
            SyncController.Environment(
                settings = settings,
                openStore = { created.incrementAndGet(); store },
                openAdapter = { created.incrementAndGet(); adapter },
                enableAdapter = { created.incrementAndGet() },
                identity = { created.incrementAndGet(); identity },
                connector = { created.incrementAndGet(); connector },
                discovery = { created.incrementAndGet(); discovery as SyncDiscovery },
                freeSpace = free,
                stagingDirectory = { staging },
                deviceName = { name },
                localEndpoints = { port -> listOf(SyncEndpoint("127.0.0.1", port)) },
                changePollMillis = 50,
                diagnostics = diagnostics,
                peerEndpoint = peerEndpoint,
                codeConnect = { c, e -> (c as MemoryConnector).connectAny(e) },
                codePairing = codePairing,
            ),
        )
    }

    private fun waitUntil(what: String, timeoutMillis: Long = 5_000, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMillis
        while (!condition()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(10)
        }
    }

    /** Both screens ask their user to approve the other device; nothing is trusted before both say yes. */
    private suspend fun approveBoth(x: Side, y: Side) {
        for (s in listOf(x, y)) waitUntil("device approval on ${s.name}") { s.controller.state.value.pairing is SyncPairingState.ApprovingPeer }
        assertTrue("nothing trusted before the approvals", x.store.peers().isEmpty() && y.store.peers().isEmpty())
        assertEquals(y.name, (x.controller.state.value.pairing as SyncPairingState.ApprovingPeer).peerName)
        x.controller.perform(SyncServiceAction.ConfirmCode(true))
        y.controller.perform(SyncServiceAction.ConfirmCode(true))
    }

    private suspend fun showAndScan(mac: Side, phone: Side) {
        for (s in listOf(mac, phone)) {
            s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
            s.controller.perform(SyncServiceAction.SetEnabled(true))
        }
        mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.controller.state.value.pairing is SyncPairingState.ShowingQr }
        phone.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(SyncPairingUri.decode((mac.controller.state.value.pairing as SyncPairingState.ShowingQr).qrText, "libreta"))))
    }

    /** Security review round 1: showing or scanning the QR is not an approval; rejecting on one screen pairs nobody. */
    @Test
    fun rejectingTheDeviceOnOneScreenPairsNobody() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        for (s in listOf(mac, phone)) waitUntil("device approval") { s.controller.state.value.pairing is SyncPairingState.ApprovingPeer }
        phone.controller.perform(SyncServiceAction.ConfirmCode(true))
        mac.controller.perform(SyncServiceAction.ConfirmCode(false))
        waitUntil("both fail") {
            mac.controller.state.value.pairing is SyncPairingState.Failed && phone.controller.state.value.pairing is SyncPairingState.Failed
        }
        assertTrue(mac.store.peers().isEmpty())
        assertTrue(phone.store.peers().isEmpty())
    }

    /** A host that turns code (SAS) pairing off refuses it without opening a pairing window. */
    @Test
    fun codePairingCanStillBeTurnedOffByTheHost() = runBlocking {
        val a = Side(codePairing = false)
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.perform(SyncServiceAction.SetEnabled(true))
        a.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
        assertTrue(a.controller.state.value.pairing is SyncPairingState.Failed)
        assertFalse("no pairing window opens", a.controller.engine!!.state.pairing)
    }

    /**
     * Carlos 2026-12-17: code (SAS) pairing is on. Two devices that cannot scan find each other, show the same code
     * and pair once both users confirm it; a mismatch on either screen pairs nobody.
     */
    @Test
    fun codePairingPairsTwoDevicesWithoutACamera() = runBlocking {
        for (confirmed in listOf(true, false)) {
            val dnsNet = SyncMemoryDiscoveryNetwork()
            val a = Side(name = "Pixel", dnsNetwork = dnsNet)
            val b = Side(name = "Tablet", dnsNetwork = dnsNet)
            for (s in listOf(a, b)) {
                s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
                s.controller.perform(SyncServiceAction.SetEnabled(true))
            }
            // The lower pin dials; it opens its screen first, so its first attempt finds the other screen closed and
            // must try again once the other user opens it.
            val (first, second) = if (a.identity.pin < b.identity.pin) a to b else b to a
            first.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
            Thread.sleep(1_500)
            second.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
            for (s in listOf(a, b)) waitUntil("code on ${s.name}", 15_000) { s.controller.state.value.pairing is SyncPairingState.ComparingCode }
            val ca = a.controller.state.value.pairing as SyncPairingState.ComparingCode
            val cb = b.controller.state.value.pairing as SyncPairingState.ComparingCode
            assertEquals("both screens show the same code", ca.code, cb.code)
            // Security round 1: device names travel only after both confirmations; the comparison shows the platform.
            assertEquals(SyncPairingSession.genericName(dev.mochila.sync.SyncPlatform.ANDROID), ca.peerName)
            assertEquals(SyncPairingSession.genericName(dev.mochila.sync.SyncPlatform.ANDROID), cb.peerName)
            assertTrue("nothing trusted before both confirm", a.store.peers().isEmpty() && b.store.peers().isEmpty())
            a.controller.perform(SyncServiceAction.ConfirmCode(true))
            b.controller.perform(SyncServiceAction.ConfirmCode(confirmed))
            if (confirmed) {
                waitUntil("paired") {
                    a.controller.state.value.pairing is SyncPairingState.Paired && b.controller.state.value.pairing is SyncPairingState.Paired
                }
                assertEquals(listOf(b.identity.pin), a.store.peers().map { it.pin })
                assertEquals(listOf(a.identity.pin), b.store.peers().map { it.pin })
                // One proposer: the screen the lower pin dialed (the responder, higher pin) chooses; the dialer waits.
                waitUntil("draft on the higher pin") { second.controller.state.value.proposals.size == 1 }
                assertTrue(second.controller.state.value.awaitingProposal.isEmpty())
                assertTrue(first.controller.state.value.proposals.isEmpty())
                assertEquals(setOf(second.identity.pin), first.controller.state.value.awaitingProposal)
            } else {
                waitUntil("both fail") {
                    a.controller.state.value.pairing is SyncPairingState.Failed && b.controller.state.value.pairing is SyncPairingState.Failed
                }
                assertTrue(a.store.peers().isEmpty() && b.store.peers().isEmpty())
            }
        }
    }

    /**
     * Carlos, 2026-12-17: code (SAS) pairing is enabled on every platform. Both screens choose «Comparar código», find
     * each other through discovery, show the same six digits and pair only when both users confirm.
     */
    @Test
    fun codePairingShowsTheSameCodeAndPairsOnlyWhenBothConfirm() = runBlocking {
        for (accept in listOf(false, true)) {
            val net = SyncMemoryDiscoveryNetwork()
            val mac = Side(name = "Mac", dnsNetwork = net)
            val phone = Side(name = "Pixel", dnsNetwork = net)
            for (s in listOf(mac, phone)) {
                s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
                s.controller.perform(SyncServiceAction.SetEnabled(true))
            }
            waitUntil("listening") { mac.connector.isListening && phone.connector.isListening }
            mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
            phone.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
            // The lower pin redials at most once a second until the other screen opens; under load (parallel suites)
            // that took longer than 10 s. Same bound as the Swift twin and codePairingPairsTwoDevicesWithoutACamera.
            waitUntil("codes", 20_000) {
                mac.controller.state.value.pairing is SyncPairingState.ComparingCode &&
                    phone.controller.state.value.pairing is SyncPairingState.ComparingCode
            }
            val a = mac.controller.state.value.pairing as SyncPairingState.ComparingCode
            val b = phone.controller.state.value.pairing as SyncPairingState.ComparingCode
            assertEquals("both screens show the same code", a.code, b.code)
            // Both fakes run on the default platform; real names arrive only after both confirmations.
            assertEquals(SyncPairingSession.genericName(dev.mochila.sync.SyncPlatform.ANDROID), a.peerName)
            assertEquals(SyncPairingSession.genericName(dev.mochila.sync.SyncPlatform.ANDROID), b.peerName)
            assertTrue("nothing is trusted before both confirm", mac.store.peers().isEmpty())
            mac.controller.perform(SyncServiceAction.ConfirmCode(true))
            phone.controller.perform(SyncServiceAction.ConfirmCode(accept))
            if (accept) {
                waitUntil("paired") {
                    mac.controller.state.value.pairing is SyncPairingState.Paired && phone.controller.state.value.pairing is SyncPairingState.Paired
                }
                assertEquals(listOf("Pixel"), mac.store.peers().map { it.name })
                assertEquals(listOf("Mac"), phone.store.peers().map { it.name })
            } else {
                waitUntil("both fail") {
                    mac.controller.state.value.pairing is SyncPairingState.Failed && phone.controller.state.value.pairing is SyncPairingState.Failed
                }
                assertTrue(mac.store.peers().isEmpty())
                assertTrue(phone.store.peers().isEmpty())
            }
            waitUntil("windows close") { !mac.controller.engine!!.state.pairing && !phone.controller.engine!!.state.pairing }
        }
    }

    /** Security review round 1: narrowing a selection takes effect at once with a new active epoch (RFC «Bilateral grants»). */
    @Test
    fun narrowingTheSelectionIsImmediate() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        val peer = mac.identity.pin
        val wide = dev.mochila.sync.SyncGrant(
            peer, dev.mochila.sync.WireUuid.random(),
            listOf(dev.mochila.sync.SyncMessage.SubscribeRoot(phone.adapter.folder, true), dev.mochila.sync.SyncMessage.SubscribeRoot(phone.adapter.notebook, false)),
            emptyList(), SyncGrantState.ACTIVE, 0,
        )
        phone.store.saveGrant(wide)
        phone.controller.perform(SyncServiceAction.CancelSelection(peer))
        phone.controller.perform(SyncServiceAction.EditSelection(peer))
        phone.controller.perform(SyncServiceAction.ToggleSelection(peer, phone.adapter.folder, incoming = false))
        phone.controller.perform(SyncServiceAction.ApproveSelection(peer))
        val live = phone.store.grants(peer).filter { it.state != SyncGrantState.REVOKED }
        assertEquals("one active grant, no pending proposal", listOf(SyncGrantState.ACTIVE), live.map { it.state })
        assertEquals(listOf(phone.adapter.notebook), live.single().outgoing.map { it.id })
        assertTrue("a fresh epoch replaces the wider one", live.single().epoch != wide.epoch)
    }

    @Test
    fun nothingExistsOrListensBeforeConsent() = runBlocking {
        val a = Side()
        a.controller.start()
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.lifecycle.handle(SyncLifecycleEvent.NetworkChanged(true))
        a.controller.perform(SyncServiceAction.SyncNow(null))
        a.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        Thread.sleep(100)
        assertEquals(SyncConsentState.OFF, a.controller.state.value.consent)
        assertFalse(a.controller.isStarted)
        assertEquals("no store, adapter, key, connector or discovery before consent", 0, a.created.get())
        assertFalse(a.store.enabled)
        assertEquals(0, a.connector.listens.get())
        assertEquals(0, a.discovery.count("browse") + a.discovery.count("advertise"))
        assertEquals(SyncPairingState.Idle, a.controller.state.value.pairing)
        assertTrue(a.controller.lifecycle.activity.isEmpty())
    }

    @Test
    fun consentStartsTheListenerAndOnStopClosesIt() = runBlocking {
        val a = Side()
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.perform(SyncServiceAction.SetEnabled(true))
        assertEquals(SyncConsentState.ON, a.controller.state.value.consent)
        assertTrue(a.settings.granted)
        assertTrue("the engine tables are created on enable", a.store.enabled)
        waitUntil("listener") { a.connector.isListening }
        assertTrue(a.discovery.isBrowsing)

        // ProcessLifecycleOwner onStop.
        a.controller.lifecycle.handle(SyncLifecycleEvent.Background)
        assertFalse(a.connector.isListening)
        assertFalse(a.discovery.isBrowsing)
        assertFalse(a.discovery.isAdvertising)
        assertTrue(a.controller.lifecycle.activity.isEmpty())

        // Back in the foreground it listens again; turning sync off stops everything.
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        waitUntil("listener again") { a.connector.isListening }
        a.controller.perform(SyncServiceAction.SetEnabled(false))
        assertFalse(a.connector.isListening)
        assertFalse(a.discovery.isBrowsing)
        assertFalse(a.settings.granted)
        assertEquals(SyncConsentState.OFF, a.controller.state.value.consent)
    }

    @Test
    fun consentFromAnEarlierLaunchStartsOnlyInTheForeground() {
        val a = Side(consent = true)
        a.controller.start()
        waitUntil("engine") { a.controller.isStarted }
        Thread.sleep(100)
        assertEquals("not in the foreground yet", 0, a.connector.listens.get())
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        waitUntil("listener") { a.connector.isListening }
    }

    /**
     * Fix-3 «Android restart»: Application.onCreate builds and starts the controller before instrumentation points the
     * app at its library, whose stored consent is on. The host's SyncServices.libraryChanged() calls start() and
     * refresh() again: the second read of the settings turns sync on without another «Activar».
     */
    @Test
    fun startReadsConsentAgainWhenTheLibraryChangesAfterLaunch() {
        val a = Side(consent = false)
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.start()
        Thread.sleep(100)
        assertFalse("off for the default library", a.controller.isStarted)
        assertEquals(SyncConsentState.OFF, a.controller.state.value.consent)
        a.settings.granted = true // the e2e library, where sync was turned on before the restart
        a.controller.start()
        a.controller.refresh()
        assertEquals(SyncConsentState.ON, a.controller.state.value.consent)
        waitUntil("engine") { a.controller.isStarted }
        waitUntil("listener") { a.connector.isListening }
    }

    @Test
    fun pausingStopsTheListenerUntilResumed() = runBlocking {
        val a = Side(consent = true)
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.perform(SyncServiceAction.SetEnabled(true))
        waitUntil("listener") { a.connector.isListening }
        a.controller.perform(SyncServiceAction.SetPaused(true))
        assertTrue(a.controller.state.value.paused)
        assertFalse(a.connector.isListening)
        a.controller.perform(SyncServiceAction.SetPaused(false))
        waitUntil("listener after resume") { a.connector.isListening }
    }

    @Test
    fun qrPairingTrustsBothPinsAndOffersAnEmptySelection() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        for (s in listOf(mac, phone)) {
            s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
            s.controller.perform(SyncServiceAction.SetEnabled(true))
        }
        mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.controller.state.value.pairing is SyncPairingState.ShowingQr }
        val qr = (mac.controller.state.value.pairing as SyncPairingState.ShowingQr).qrText
        val payload = SyncPairingUri.decode(qr, "libreta")
        assertEquals(mac.identity.pin, payload.pin)

        val scanned: SyncPairingMethod? = SyncPairingMethod.ScannedQr(SyncPairingUri.decode(qr, "libreta"))
        assertNotNull(scanned)
        phone.controller.perform(SyncServiceAction.StartPairing(scanned!!))
        approveBoth(mac, phone)
        waitUntil("both paired") {
            mac.controller.state.value.pairing is SyncPairingState.Paired && phone.controller.state.value.pairing is SyncPairingState.Paired
        }
        assertEquals("Pixel", mac.store.peer(phone.identity.pin)?.name)
        assertEquals("Mac", phone.store.peer(mac.identity.pin)?.name)
        val device = phone.controller.state.value.devices.single()
        assertEquals(mac.identity.pin, device.pin)
        assertEquals(SyncDeviceSummary.Status.NoSelection, device.status)

        // One proposer (Carlos 2026-12-17): the side that showed the QR chooses; the scanner waits for it.
        assertTrue(SyncController.proposesAfterPairing(SyncPairingMethod.ShowQr))
        assertFalse(SyncController.proposesAfterPairing(SyncPairingMethod.Code))
        assertTrue(phone.controller.state.value.proposals.isEmpty())
        assertEquals(setOf(mac.identity.pin), phone.controller.state.value.awaitingProposal)
        assertTrue(mac.controller.state.value.awaitingProposal.isEmpty())
        phone.controller.perform(SyncServiceAction.ToggleSelection(mac.identity.pin, phone.adapter.folder, incoming = false))
        assertTrue("the waiting side has nothing to edit", phone.controller.state.value.proposals.isEmpty())

        // The selection starts with nothing selected; choosing the folder and approving proposes a grant.
        val proposal = mac.controller.state.value.proposals.single()
        assertTrue(proposal.outgoing.none { it.selected })
        mac.controller.perform(SyncServiceAction.ToggleSelection(phone.identity.pin, mac.adapter.folder, incoming = false))
        mac.controller.perform(SyncServiceAction.ToggleSelection(phone.identity.pin, mac.adapter.notebook, incoming = false))
        assertTrue(mac.controller.state.value.proposals.single().canApprove)
        mac.controller.perform(SyncServiceAction.ApproveSelection(phone.identity.pin))
        val grant = mac.store.grants(phone.identity.pin).first()
        assertEquals(SyncGrantState.PROPOSED, grant.state)
        assertEquals("a selected folder covers its selected notebook", listOf(mac.adapter.folder), grant.outgoing.map { it.id })
        assertTrue(grant.outgoing.single().recursive)
        assertTrue(mac.controller.state.value.proposals.isEmpty())

        // «Elegir desde este dispositivo» on the waiting side ends the wait with its own draft.
        phone.controller.perform(SyncServiceAction.EditSelection(mac.identity.pin))
        assertTrue(phone.controller.state.value.awaitingProposal.isEmpty())
        assertEquals(1, phone.controller.state.value.proposals.size)

        // «Olvidar» drops the pin and the grants.
        phone.controller.perform(SyncServiceAction.Forget(mac.identity.pin))
        assertTrue(phone.store.peers().isEmpty())
        assertTrue(phone.controller.state.value.devices.isEmpty())
    }

    @Test
    fun lowFreeSpaceDoesNotBlockASelectionWithNothingToDownload() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        for (s in listOf(mac, phone)) {
            s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
            s.controller.perform(SyncServiceAction.SetEnabled(true))
        }
        mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.controller.state.value.pairing is SyncPairingState.ShowingQr }
        mac.free.bytes = 1_000_000
        phone.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(SyncPairingUri.decode((mac.controller.state.value.pairing as SyncPairingState.ShowingQr).qrText, "libreta"))))
        approveBoth(mac, phone)
        waitUntil("paired") { mac.controller.state.value.proposals.isNotEmpty() }
        // Nothing to download needs no space (SyncCapacityEstimate.selectionPeak, conformance capacity vectors).
        assertTrue(mac.controller.state.value.proposals.single().canApprove)
        // Blocking a download that does not fit is covered only by the selectionPeak vectors (CapacityTest): the fakes
        // here report 0-byte roots and run no rounds.
    }

    /** Security review round 2: «Dejar de sincronizar todo» while paused revokes locally and makes no traffic. */
    @Test
    fun revokingWhilePausedOpensNoListenerOrConnection() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        phone.controller.perform(SyncServiceAction.SetPaused(true))
        assertFalse(phone.connector.isListening)
        val listens = phone.connector.listens.get()
        val connects = phone.connector.connects.get()
        val browses = phone.discovery.count("browse")
        phone.controller.perform(SyncServiceAction.RevokeAll(mac.identity.pin))
        Thread.sleep(300)
        assertTrue(phone.store.grants(mac.identity.pin).all { it.state == SyncGrantState.REVOKED })
        assertEquals(listens, phone.connector.listens.get())
        assertEquals(connects, phone.connector.connects.get())
        assertEquals(browses, phone.discovery.count("browse"))
        assertFalse(phone.connector.isListening)
    }

    /** Security review round 2: going to the background closes the pairing window (Apple closes it in setActive(false)). */
    @Test
    fun backgroundClosesThePairingWindow() = runBlocking {
        val a = Side()
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.perform(SyncServiceAction.SetEnabled(true))
        a.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { a.controller.state.value.pairing is SyncPairingState.ShowingQr }
        a.controller.lifecycle.handle(SyncLifecycleEvent.Background)
        assertFalse(a.controller.engine!!.state.pairing)
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        Thread.sleep(100)
        assertFalse("the window does not come back with the foreground", a.controller.engine!!.state.pairing)
        assertFalse(a.controller.state.value.pairing is SyncPairingState.ShowingQr)
    }

    /** Security review round 2: a QR scanned on the device that shows it never pairs it with itself, and never dials. */
    @Test
    fun scanningThisDevicesOwnQrFailsWithoutConnecting() = runBlocking {
        val a = Side()
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.perform(SyncServiceAction.SetEnabled(true))
        a.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { a.controller.state.value.pairing is SyncPairingState.ShowingQr }
        val qr = (a.controller.state.value.pairing as SyncPairingState.ShowingQr).qrText
        a.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(SyncPairingUri.decode(qr, "libreta"))))
        waitUntil("failed") { a.controller.state.value.pairing is SyncPairingState.Failed }
        assertEquals(SyncController.SELF_PAIRING, (a.controller.state.value.pairing as SyncPairingState.Failed).error.message)
        assertEquals(0, a.connector.connects.get())
        assertTrue(a.store.peers().isEmpty())
    }

    /** Security review round 2: one bad connection (a wrong challenge) closes only that transport; the QR stays up. */
    @Test
    fun aWrongChallengeKeepsTheQrWindowOpen() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        val other = Side(name = "Otro")
        for (s in listOf(mac, phone, other)) {
            s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
            s.controller.perform(SyncServiceAction.SetEnabled(true))
        }
        mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.controller.state.value.pairing is SyncPairingState.ShowingQr }
        val qr = (mac.controller.state.value.pairing as SyncPairingState.ShowingQr).qrText
        val forged = SyncPairingUri.decode(qr, "libreta").copy(challenge = "0".repeat(64))
        other.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(forged)))
        waitUntil("the forged attempt fails") { other.controller.state.value.pairing is SyncPairingState.Failed }
        Thread.sleep(200)
        assertTrue("the QR stays up", mac.controller.state.value.pairing is SyncPairingState.ShowingQr)
        assertTrue(mac.controller.engine!!.state.pairing)
        phone.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(SyncPairingUri.decode(qr, "libreta"))))
        approveBoth(mac, phone)
        waitUntil("both paired") {
            mac.controller.state.value.pairing is SyncPairingState.Paired && phone.controller.state.value.pairing is SyncPairingState.Paired
        }
    }

    @Test
    fun cancellingTheQrClosesThePairingWindow() = runBlocking {
        val a = Side()
        a.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
        a.controller.perform(SyncServiceAction.SetEnabled(true))
        a.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { a.controller.state.value.pairing is SyncPairingState.ShowingQr }
        assertTrue(a.controller.engine!!.state.pairing)
        a.controller.perform(SyncServiceAction.CancelPairing)
        assertEquals(SyncPairingState.Idle, a.controller.state.value.pairing)
        assertFalse(a.controller.engine!!.state.pairing)
    }

    @Test
    fun aLocalWriteStartsARoundWithThePairedDevice() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        for (s in listOf(mac, phone)) {
            s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
            s.controller.perform(SyncServiceAction.SetEnabled(true))
        }
        mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.controller.state.value.pairing is SyncPairingState.ShowingQr }
        phone.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(SyncPairingUri.decode((mac.controller.state.value.pairing as SyncPairingState.ShowingQr).qrText, "libreta"))))
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        val before = phone.connector.connects.get()
        Thread.sleep(300)
        assertEquals("no round without a change", before, phone.connector.connects.get())
        phone.adapter.generationValue += 1
        // DurableWrite is debounced (2 s), then the engine dials the endpoint remembered from the QR.
        waitUntil("a round after the write", timeoutMillis = 6_000) { phone.connector.connects.get() > before }
        // Each session leaves its document bytes in the redacted diagnostics (read by the e2e harness).
        waitUntil("session diagnostics", timeoutMillis = 10_000) { phone.diagnostics.recent.any { it.startsWith("sync session ") } }
        val line = phone.diagnostics.recent.last { it.startsWith("sync session ") }
        assertTrue(line, Regex("""^sync session peer=peer-[0-9a-f]+ end=\S+ sent=\d+ received=\d+ bytesIn=\d+ bytesOut=\d+( state=[a-z]+)?$""").matches(line))
    }

    /** A session that did not end done names the protocol state it stopped in; a done one does not (Swift twin). */
    @Test
    fun sessionLineNamesTheStateOfAFailedSession() {
        val pin = Sha256Hex("ab".repeat(32))
        val d = SyncDiagnostics()
        d.record("session", *SyncController.sessionFields(pin, SyncSessionSummary(SyncSessionSummary.End.Error(SyncErrorCode.UNAUTHORIZED)), SyncSessionState.PLANS).toTypedArray())
        d.record("session", *SyncController.sessionFields(pin, SyncSessionSummary(SyncSessionSummary.End.Done), SyncSessionState.DONE).toTypedArray())
        val (failed, done) = d.recent.takeLast(2)
        assertTrue(failed, failed.endsWith(" end=error.UNAUTHORIZED sent=0 received=0 bytesIn=0 bytesOut=0 state=plans"))
        assertTrue(done, done.endsWith(" end=done sent=0 received=0 bytesIn=0 bytesOut=0"))
        assertFalse(failed.contains(pin.value.take(12)))
    }

    /**
     * PRD «Temporary storage» (60 MB free, a 50 MB download): ROOTS discloses each root's size, so the approving device
     * shows «Sin espacio» and cannot approve; reducing the selection unblocks it.
     */
    @Test
    fun aDownloadThatDoesNotFitCannotBeApprovedUntilTheSelectionShrinks() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        val peer = mac.identity.pin
        phone.controller.perform(SyncServiceAction.CancelSelection(peer))
        phone.free.bytes = 60_000_000
        val big = dev.mochila.sync.WireUuid.random()
        val small = dev.mochila.sync.WireUuid.random()
        val proposal = dev.mochila.sync.SyncScopeProposal(
            peer, dev.mochila.sync.WireUuid.random(),
            listOf(
                dev.mochila.sync.SyncMessage.RootEntry(big, dev.mochila.sync.SyncRootKind.DOCUMENT, "Física", 50_000_000),
                dev.mochila.sync.SyncMessage.RootEntry(small, dev.mochila.sync.SyncRootKind.DOCUMENT, "Notas", 1_000_000),
            ),
            emptyList(), mapOf(big to false, small to false),
        )
        val answer = async(kotlinx.coroutines.Dispatchers.Default) { phone.controller.hooks(peer).decide(proposal) }
        waitUntil("offer") { phone.controller.state.value.proposals.any { it.peer == peer && it.incoming.isNotEmpty() } }
        val offer = phone.controller.state.value.proposals.first { it.peer == peer }
        assertEquals(listOf(50_000_000L, 1_000_000L), offer.incoming.map { it.bytes })
        assertEquals(51L, offer.local!!.downloadMB)
        assertFalse(offer.local!!.ready)
        assertFalse("«Sin espacio» blocks the approval", offer.canApprove)
        phone.controller.perform(SyncServiceAction.ApproveSelection(peer))
        Thread.sleep(100)
        assertFalse("approving is refused, the offer stays", answer.isCompleted)

        // The peer's proposal is approved or rejected as a whole: unticking changes nothing here; «Rechazar» declines
        // it and the proposer reduces its selection.
        phone.controller.perform(SyncServiceAction.ToggleSelection(peer, big, incoming = true))
        assertEquals(offer, phone.controller.state.value.proposals.first { it.peer == peer })
        phone.controller.perform(SyncServiceAction.CancelSelection(peer))
        assertFalse("rejected: the offer is declined", answer.await())
        assertTrue(phone.controller.state.value.proposals.none { it.peer == peer })
    }

    /**
     * The status page lists what was offered while it waits, then the granted scope and each document; a revocation
     * from the other device is told instead of silently falling back to «Elegí contenido».
     */
    @Test
    fun statusShowsTheOfferTheScopeAndARemoteRevocation() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        val peer = mac.identity.pin
        val notebook = listOf(dev.mochila.sync.SyncMessage.SubscribeRoot(phone.adapter.notebook, false))
        val proposed = dev.mochila.sync.SyncGrant(peer, dev.mochila.sync.WireUuid.random(), notebook, emptyList(), SyncGrantState.PROPOSED, 0)
        phone.store.saveGrant(proposed)
        phone.controller.refresh()
        val waiting = phone.controller.state.value.devices.single()
        assertEquals(listOf("Física I"), waiting.proposed.map { it.title })
        assertTrue(waiting.scope.isEmpty())

        phone.store.saveGrant(proposed.copy(state = SyncGrantState.ACTIVE))
        phone.controller.refresh()
        val active = phone.controller.state.value.devices.single()
        assertEquals(listOf(phone.adapter.notebook), active.scope.map { it.id })
        assertEquals(listOf("Física I"), active.synchronized.map { it.title })
        assertTrue(active.proposed.isEmpty())

        phone.store.saveGrant(proposed.copy(state = SyncGrantState.REVOKED))
        phone.controller.hooks(peer).event(dev.mochila.sync.SyncSessionEvent.ScopeChanged(proposed.epoch, dev.mochila.sync.SyncScopeState.REVOKE))
        waitUntil("remote revocation notice") {
            phone.controller.state.value.errors.any { it.message == SyncController.remoteRevoked("Mac") }
        }
    }

    /**
     * Review round 2 (fix2-lienzo), twin of `testAFolderThatIsAlsoADocumentStaysOnTheDevicePage`: a Lienzo board that
     * gains a sub-board becomes a folder root but is still a document with its own cards, so the device page keeps
     * listing it; a plain folder stays out of the document list.
     */
    @Test
    fun aFolderThatIsAlsoADocumentStaysOnTheDevicePage() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        val peer = mac.identity.pin
        val tesis = dev.mochila.sync.WireUuid.random()
        phone.adapter.extraRoots = listOf(
            dev.mochila.sync.SyncRoot(tesis, dev.mochila.sync.SyncRootKind.FOLDER, "E2E Tesis", null, 512, containerDocument = true),
        )
        val roots = listOf(phone.adapter.folder, phone.adapter.notebook, tesis).map { dev.mochila.sync.SyncMessage.SubscribeRoot(it, false) }
        phone.store.saveGrant(dev.mochila.sync.SyncGrant(peer, dev.mochila.sync.WireUuid.random(), roots, emptyList(), SyncGrantState.ACTIVE, 0))
        phone.controller.refresh()
        val lines = phone.controller.state.value.devices.single().synchronized
        assertEquals(setOf("Física I", "E2E Tesis"), lines.map { it.title }.toSet())
        assertTrue("a plain folder stays out", lines.none { it.id == phone.adapter.folder })
    }

    /**
     * PRD «Existing libraries»: a same-title document is previewed with the peer's proposal and kept separate unless the
     * user links it; «Vincular» relinks the local copy to the offered ID when the proposal is approved.
     */
    @Test
    fun possibleDuplicatesArePreviewedAndLinkedOnlyWhenChosen() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { phone.controller.state.value.pairing is SyncPairingState.Paired }
        val peer = mac.identity.pin
        phone.controller.perform(SyncServiceAction.CancelSelection(peer))
        val remote = dev.mochila.sync.WireUuid.random()
        val other = dev.mochila.sync.WireUuid.random()
        val proposal = dev.mochila.sync.SyncScopeProposal(
            peer, dev.mochila.sync.WireUuid.random(),
            listOf(
                dev.mochila.sync.SyncMessage.RootEntry(remote, dev.mochila.sync.SyncRootKind.DOCUMENT, "física  i"),
                dev.mochila.sync.SyncMessage.RootEntry(other, dev.mochila.sync.SyncRootKind.DOCUMENT, "Diario"),
            ),
            emptyList(), mapOf(remote to false, other to false),
        )
        val answer = async(kotlinx.coroutines.Dispatchers.Default) { phone.controller.hooks(peer).decide(proposal) }
        waitUntil("offer") { phone.controller.state.value.proposals.any { it.peer == peer && it.incoming.isNotEmpty() } }
        val offer = phone.controller.state.value.proposals.first { it.peer == peer }
        assertEquals(listOf(phone.adapter.notebook to remote), offer.duplicates.map { it.local to it.remote })
        assertTrue("kept separate unless the user links them", offer.linked.isEmpty())
        phone.controller.perform(SyncServiceAction.SetDuplicateLink(peer, remote, true))
        assertEquals(setOf(remote), phone.controller.state.value.proposals.first { it.peer == peer }.linked)
        phone.controller.perform(SyncServiceAction.ApproveSelection(peer))
        assertTrue(answer.await())
        assertEquals(listOf(phone.adapter.notebook to remote), phone.adapter.relinked.toList())
    }

    /**
     * e2e harness substitute: with no discovery between the two (each on its own mDNS network, like emulators behind
     * NAT), the side that showed the QR reaches the scanner only through the Debug peer endpoint hint.
     */
    @Test
    fun theQrSideDialsTheScannerThroughThePeerEndpointHintWithoutDiscovery() = runBlocking {
        lateinit var phone: Side
        val mac = Side(name = "Mac", dnsNetwork = SyncMemoryDiscoveryNetwork()) {
            phone.connector.port?.let { SyncEndpoint("127.0.0.1", it) }
        }
        phone = Side(name = "Pixel", dnsNetwork = SyncMemoryDiscoveryNetwork())
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { mac.controller.state.value.pairing is SyncPairingState.Paired }
        val before = mac.connector.connects.get()
        mac.adapter.generationValue += 1
        waitUntil("a round from the QR side", timeoutMillis = 6_000) { mac.connector.connects.get() > before }
        waitUntil("session diagnostics", timeoutMillis = 10_000) { mac.diagnostics.recent.any { it.startsWith("sync session ") } }
    }

    @Test
    fun withoutTheHintTheQrSideCannotReachTheScanner() = runBlocking {
        val mac = Side(name = "Mac", dnsNetwork = SyncMemoryDiscoveryNetwork())
        val phone = Side(name = "Pixel", dnsNetwork = SyncMemoryDiscoveryNetwork())
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { mac.controller.state.value.pairing is SyncPairingState.Paired }
        mac.adapter.generationValue += 1
        Thread.sleep(3_500)
        assertTrue("no session without an endpoint", mac.diagnostics.recent.none { it.startsWith("sync session ") })
    }

    /**
     * Fix round 3 (Swift twin testAnOpenDraftTakesNewRootsAndKeepsTicks): an open draft takes roots created while it
     * is open and keeps the user's ticks; «Editar» survives one failed read and names a second one, instead of opening
     * nothing under «La sincronización se interrumpió».
     */
    @Test
    fun anOpenDraftTakesNewRootsAndEditSurvivesAFailedRead() = runBlocking {
        val mac = Side(name = "Mac")
        val phone = Side(name = "Pixel")
        showAndScan(mac, phone)
        approveBoth(mac, phone)
        waitUntil("paired") { mac.controller.state.value.pairing is SyncPairingState.Paired }
        val peer = phone.identity.pin
        waitUntil("draft") { mac.controller.state.value.proposals.any { it.peer == peer } }
        mac.controller.perform(SyncServiceAction.ToggleSelection(peer, mac.adapter.notebook, incoming = false))
        val later = dev.mochila.sync.WireUuid.random()
        mac.adapter.extraRoots = listOf(dev.mochila.sync.SyncRoot(later, dev.mochila.sync.SyncRootKind.DOCUMENT, "Nueva", null, 1))
        mac.controller.refresh()
        val draft = mac.controller.state.value.proposals.first { it.peer == peer }
        assertEquals(true, draft.outgoing.first { it.id == mac.adapter.notebook }.selected)
        assertEquals(false, draft.outgoing.first { it.id == later }.selected)

        mac.controller.perform(SyncServiceAction.CancelSelection(peer))
        mac.adapter.failRoots.set(1)
        mac.controller.perform(SyncServiceAction.EditSelection(peer))
        assertTrue("one failed read is retried", mac.controller.state.value.proposals.any { it.peer == peer })
        assertTrue(mac.controller.state.value.errors.isEmpty())

        mac.controller.perform(SyncServiceAction.CancelSelection(peer))
        mac.adapter.failRoots.set(2)
        mac.controller.perform(SyncServiceAction.EditSelection(peer))
        assertTrue(mac.controller.state.value.proposals.none { it.peer == peer })
        assertEquals(listOf(SyncController.SELECTION_FAILED), mac.controller.state.value.errors.map { it.message })
        assertTrue(mac.diagnostics.recent.any { it.startsWith("sync selection ") && "refused=IllegalStateException" in it })
    }

    @Test
    fun mergeRootsKeepsTicksCoversChildrenOfTickedFoldersAndDropsDeleted() {
        val lib = dev.mochila.sync.WireUuid.random()
        val folder = dev.mochila.sync.WireUuid.random()
        val gone = dev.mochila.sync.WireUuid.random()
        val child = dev.mochila.sync.WireUuid.random()
        val other = dev.mochila.sync.WireUuid.random()
        val draft = listOf(
            dev.mochila.sync.SyncSelectionItem(lib, dev.mochila.sync.SyncRootKind.LIBRARY, "Biblioteca", null, 0, false),
            dev.mochila.sync.SyncSelectionItem(folder, dev.mochila.sync.SyncRootKind.FOLDER, "Carpeta", lib, 0, true),
            dev.mochila.sync.SyncSelectionItem(gone, dev.mochila.sync.SyncRootKind.DOCUMENT, "Borrado", lib, 0, true),
        )
        val roots = listOf(
            dev.mochila.sync.SyncRoot(lib, dev.mochila.sync.SyncRootKind.LIBRARY, "Biblioteca", null, 0),
            dev.mochila.sync.SyncRoot(folder, dev.mochila.sync.SyncRootKind.FOLDER, "Carpeta renombrada", lib, 0),
            dev.mochila.sync.SyncRoot(child, dev.mochila.sync.SyncRootKind.DOCUMENT, "Nuevo en la carpeta", folder, 5),
            dev.mochila.sync.SyncRoot(other, dev.mochila.sync.SyncRootKind.DOCUMENT, "Nuevo suelto", lib, 5),
        )
        val merged = SyncController.mergeRoots(draft, roots)
        assertEquals(listOf(lib, folder, child, other), merged.map { it.id })
        assertEquals(listOf(false, true, true, false), merged.map { it.selected })
        assertEquals("Carpeta renombrada", merged[1].title)
        assertEquals(draft, SyncController.mergeRoots(draft, emptyList()))
    }
}

