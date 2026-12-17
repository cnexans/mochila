package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncDiscovery
import dev.mochila.sync.SyncEndpoint
import dev.mochila.sync.SyncFakeAdapter
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncLifecycleEvent
import dev.mochila.sync.SyncLocalIdentity
import dev.mochila.sync.SyncMemoryDiscovery
import dev.mochila.sync.SyncMemoryDiscoveryNetwork
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncPairingUri
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.SyncSqlConnection
import dev.mochila.sync.WireUuid
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * The real controller over a real engine store and the fake adapter: two devices pair over QR, share a document and
 * then exercise the ledgers and the grant rules the screens depend on.
 */
class SyncControllerLedgerTest {
    private val lan = MemoryNetwork()
    private val dns = SyncMemoryDiscoveryNetwork()

    inner class RealSide(val name: String) {
        val dir: File = Files.createTempDirectory("sync-ledger").toFile()
        val sql = SyncSqlConnection.open(File(dir, "library.sqlite").path)
        val store = SqlSyncStore(sql)
        val adapter = SyncFakeAdapter(sql, WireUuid.random())
        val identity: SyncLocalIdentity = SyncCertificate.selfSigned(SyncCertificate.generate())
        val connector = lan.connector(identity.pin)
        val free = FixedFreeSpace(10_000_000_000)
        val controller = SyncController(
            "fake",
            SyncController.Environment(
                settings = CountingSettings(false),
                openStore = { store },
                openAdapter = { adapter },
                enableAdapter = {},
                identity = { identity },
                connector = { connector },
                discovery = { SyncMemoryDiscovery(dns) as SyncDiscovery },
                freeSpace = free,
                stagingDirectory = { File(dir, "staging") },
                deviceName = { name },
                localEndpoints = { port -> listOf(SyncEndpoint("127.0.0.1", port)) },
                changePollMillis = 50,
            ),
        )
        val state get() = controller.state.value
    }

    fun waitUntil(what: String, timeoutMillis: Long = 10_000, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + timeoutMillis
        while (!condition()) {
            if (System.currentTimeMillis() > end) throw AssertionError("timed out waiting for $what")
            Thread.sleep(10)
        }
    }

    /** Pairs both sides over QR; returns (macPin as seen by the phone, phonePin as seen by the Mac). */
    suspend fun pair(mac: RealSide, phone: RealSide): Pair<Sha256Hex, Sha256Hex> {
        for (s in listOf(mac, phone)) {
            s.controller.lifecycle.handle(SyncLifecycleEvent.Foreground)
            s.controller.perform(SyncServiceAction.SetEnabled(true))
        }
        mac.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr))
        waitUntil("QR") { mac.state.pairing is SyncPairingState.ShowingQr }
        val qr = (mac.state.pairing as SyncPairingState.ShowingQr).qrText
        phone.controller.perform(SyncServiceAction.StartPairing(SyncPairingMethod.ScannedQr(SyncPairingUri.decode(qr, "fake"))))
        // Each screen approves the other device (security review round 1).
        for (s in listOf(mac, phone)) waitUntil("device approval") { s.state.pairing is SyncPairingState.ApprovingPeer }
        for (s in listOf(mac, phone)) s.controller.perform(SyncServiceAction.ConfirmCode(true))
        waitUntil("paired") { mac.state.pairing is SyncPairingState.Paired && phone.state.pairing is SyncPairingState.Paired }
        waitUntil("drafts") { mac.state.proposals.isNotEmpty() }
        return mac.identity.pin to phone.identity.pin
    }

    /** The Mac offers [docs]; the phone approves; returns once the phone holds them. */
    suspend fun share(mac: RealSide, phone: RealSide, docs: List<WireUuid>) {
        val macPin = mac.identity.pin
        val phonePin = phone.identity.pin
        if (mac.state.proposals.none { it.peer == phonePin }) mac.controller.perform(SyncServiceAction.EditSelection(phonePin))
        for (doc in docs) mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, doc, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        waitUntil("incoming proposal") { phone.state.proposals.any { it.peer == macPin && it.incoming.isNotEmpty() } }
        phone.controller.perform(SyncServiceAction.ApproveSelection(macPin))
        waitUntil("documents received", 20_000) { phone.adapter.allDocs() == docs.sorted() }
    }

    @Test
    fun trashReviewsAndSyncedComeFromTheLedgers() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val doc = WireUuid.random()
        mac.adapter.createDoc(doc, "Notas")
        val (macPin, phonePin) = pair(mac, phone)
        share(mac, phone, listOf(doc))
        waitUntil("synced set") { doc in phone.state.synced && doc in mac.state.synced }

        // A deletion received from the Mac lands in the phone's synchronized Papelera, attributed to the Mac.
        mac.adapter.deleteDoc(doc)
        mac.controller.perform(SyncServiceAction.SyncNow(phonePin))
        waitUntil("trash", 20_000) { phone.state.trash.any { it.doc == doc } }
        val item = phone.state.trash.single { it.doc == doc }
        assertEquals("Mac", item.deletedBy)
        assertEquals("Notas", item.title)
        phone.controller.perform(SyncServiceAction.Restore(doc))
        assertTrue("restored documents leave the Papelera", phone.state.trash.none { it.doc == doc })
        assertEquals(1, phone.adapter.snapshot(doc)?.size)
        assertTrue(phone.state.errors.isEmpty())

        // A ready review shows in «Revisar versiones»; «Aplicar decisión» resolves it.
        val head = phone.store.heads(doc).first()
        val review = SyncReviewRecord(WireUuid.random(), doc, head.rev, head.parents[0], macPin, SyncReviewRecord.State.READY, System.currentTimeMillis())
        phone.store.saveReview(review)
        phone.controller.refresh()
        assertEquals(listOf(review.id), phone.state.reviews.map { it.id })
        assertEquals("Mac", phone.state.reviews.single().peerName)
        phone.controller.perform(SyncServiceAction.ResolveReview(review.id, SyncReviewChoice.KEEP_LOCAL))
        assertTrue(phone.state.reviews.isEmpty())
        assertEquals(SyncReviewRecord.State.RESOLVED, phone.store.review(review.id)?.state)
    }

    /** PRD «First use» 4: up to date only after a completed round; an unreachable device shows «Sin conexión». */
    @Test
    fun statusIsPendingOrUnreachableUnlessARoundConfirmedIt() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val doc = WireUuid.random()
        mac.adapter.createDoc(doc, "Notas")
        val (_, phonePin) = pair(mac, phone)
        share(mac, phone, listOf(doc))
        waitUntil("up to date") { mac.state.devices.singleOrNull()?.status == SyncDeviceSummary.Status.UpToDate }

        phone.controller.lifecycle.handle(SyncLifecycleEvent.Background)
        mac.adapter.setNote(doc, WireUuid.random(), "sin red")
        mac.controller.perform(SyncServiceAction.SyncNow(phonePin))
        waitUntil("unreachable", 20_000) { mac.state.devices.single().status == SyncDeviceSummary.Status.Unreachable }
        assertNotNull(mac.state.devices.single().lastContactMillis)
    }

    /** PRD: either side can revoke access immediately; narrowing needs no remote approval; expanding does. */
    @Test
    fun narrowingTakesEffectAtOnceAndAnEmptySelectionRevokes() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val a = WireUuid.random()
        val b = WireUuid.random()
        mac.adapter.createDoc(a, "A")
        mac.adapter.createDoc(b, "B")
        val (_, phonePin) = pair(mac, phone)
        assertNull("the peer has not reported its free space yet", mac.state.proposals.single().remote?.freeMB)
        share(mac, phone, listOf(a, b))
        waitUntil("active") { mac.store.grant(phonePin)?.state == SyncGrantState.ACTIVE }
        val library = mac.adapter.library

        // «Editar» shows the granted documents ticked; unticking one narrows at once.
        mac.controller.perform(SyncServiceAction.EditSelection(phonePin))
        val draft = mac.state.proposals.single()
        assertEquals(setOf(a, b), draft.outgoing.filter { it.selected }.map { it.id }.toSet())
        assertTrue("the library root is offered", draft.outgoing.any { it.id == library && it.kind == SyncRootKind.LIBRARY })
        mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, b, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        val narrowed = mac.store.grant(phonePin)!!
        assertEquals(SyncGrantState.ACTIVE, narrowed.state)
        assertEquals(listOf(a), narrowed.outgoing.map { it.id })

        // Expanding to the whole library needs both approvals again.
        mac.controller.perform(SyncServiceAction.EditSelection(phonePin))
        mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, library, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        val proposed = mac.store.grants(phonePin).last { it.state != SyncGrantState.REVOKED && it.state != SyncGrantState.ACTIVE }
        assertEquals(listOf(SyncMessage.SubscribeRoot(library, true)), proposed.outgoing)

        // «Guardar sin sincronizar» with nothing selected revokes the active grant immediately.
        waitUntil("no open decision") { mac.state.proposals.isEmpty() }
        mac.controller.perform(SyncServiceAction.EditSelection(phonePin))
        for (item in mac.state.proposals.single().outgoing.filter { it.selected }) {
            mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, item.id, incoming = false))
        }
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        assertTrue("no grant stays active or proposed", mac.store.grants(phonePin).all { it.state == SyncGrantState.REVOKED })
    }

    /** Unticking part of an incoming proposal declines it and proposes back the exact subset. */
    @Test
    fun narrowingAnIncomingProposalProposesTheSubset() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val a = WireUuid.random()
        val b = WireUuid.random()
        mac.adapter.createDoc(a, "A")
        mac.adapter.createDoc(b, "B")
        val (macPin, phonePin) = pair(mac, phone)
        for (doc in listOf(a, b)) mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, doc, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        waitUntil("incoming proposal") { phone.state.proposals.any { it.peer == macPin && it.incoming.size == 2 } }
        phone.controller.perform(SyncServiceAction.ToggleSelection(macPin, b, incoming = true))
        phone.controller.perform(SyncServiceAction.ApproveSelection(macPin))
        val counter = phone.store.grants(macPin).last()
        assertEquals(SyncGrantState.PROPOSED, counter.state)
        assertEquals(listOf(a), counter.incoming.map { it.id })
        assertTrue(counter.outgoing.isEmpty())
    }
}
