package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.digest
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
import dev.mochila.sync.SyncUserError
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

    inner class RealSide(val name: String, decisionTimeoutMillis: Long = 100_000) {
        val dir: File = Files.createTempDirectory("sync-ledger").toFile()
        val sql = SyncSqlConnection.open(File(dir, "library.sqlite").path)
        val store = SqlSyncStore(sql)
        val adapter = SyncFakeAdapter(sql, WireUuid.random())
        val identity: SyncLocalIdentity = SyncCertificate.selfSigned(SyncCertificate.generate())
        val connector = lan.connector(identity.pin)
        val free = FixedFreeSpace(10_000_000_000)
        /** [free] behind an optional delay per check (the receiver checks before every WANT): slows a transfer down. */
        @Volatile var freeDelayMillis = 0L
        val diagnostics = dev.mochila.sync.SyncDiagnostics()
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
                freeSpace = object : dev.mochila.sync.SyncFreeSpaceProvider {
                    override fun freeBytes(): Long {
                        freeDelayMillis.takeIf { it > 0 }?.let { Thread.sleep(it) }
                        return free.freeBytes()
                    }
                },
                stagingDirectory = { File(dir, "staging") },
                deviceName = { name },
                localEndpoints = { port -> listOf(SyncEndpoint("127.0.0.1", port)) },
                changePollMillis = 50,
                diagnostics = diagnostics,
                decisionTimeoutMillis = decisionTimeoutMillis,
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

    /** Review round 3, Swift twin `testCancelSyncMidTransferCommitsNothingAndTheRetryCompletesOnce`. */
    @Test
    fun cancelSyncMidTransferCommitsNothingAndTheRetryCompletesOnce() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val doc = WireUuid.random()
        mac.adapter.createDoc(doc, "Fotos")
        for (i in 0 until 12) mac.adapter.addImage(doc, WireUuid.random(), ByteArray(1_000_000) { i.toByte() })
        val (macPin, phonePin) = pair(mac, phone)
        phone.freeDelayMillis = 150
        if (mac.state.proposals.none { it.peer == phonePin }) mac.controller.perform(SyncServiceAction.EditSelection(phonePin))
        mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, doc, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        waitUntil("incoming proposal") { phone.state.proposals.any { it.peer == macPin && it.incoming.isNotEmpty() } }
        phone.controller.perform(SyncServiceAction.ApproveSelection(macPin))
        waitUntil("transfer under way", 20_000) {
            (phone.state.devices.firstOrNull()?.status as? SyncDeviceSummary.Status.Syncing)?.let { it.bytes > 0 } == true
        }
        phone.controller.perform(SyncServiceAction.CancelSync(macPin))
        try {
            waitUntil("cancelled round", 20_000) { phone.diagnostics.recent.any { it.startsWith("sync session ") && "end=cancelled" in it } }
        } catch (e: AssertionError) {
            System.err.println("PHONE\n" + phone.diagnostics.recent.joinToString("\n") + "\nMAC\n" + mac.diagnostics.recent.joinToString("\n"))
            throw e
        }
        assertTrue("no partial commit", doc !in phone.adapter.allDocs())
        assertEquals(0, phone.adapter.totalApplies())
        // No automatic retry undoes the user's cancel: the changes wait for the next trigger.
        Thread.sleep(1_500)
        assertTrue("no automatic retry after «Cancelar»", doc !in phone.adapter.allDocs())

        phone.freeDelayMillis = 0
        phone.controller.perform(SyncServiceAction.SyncNow(macPin))
        waitUntil("document after the retry", 30_000) { doc in phone.adapter.allDocs() }
        val head = mac.store.heads(doc).first()
        assertEquals("one copy, applied once", 1, phone.adapter.applyCount(doc, head.rev))
        assertEquals(listOf(doc), phone.adapter.allDocs())
    }

    /** Swift twin `testExpiredTrashIsPurgedByTheControllerAndLeavesThePapelera` (fix round 2). */
    @Test
    fun expiredTrashIsPurgedByTheControllerAndLeavesThePapelera() = runBlocking {
        val d = RealSide("Mac")
        d.controller.perform(SyncServiceAction.SetEnabled(true))
        val old = WireUuid.random()
        val fresh = WireUuid.random()
        d.adapter.createDoc(old, "Vieja")
        d.adapter.createDoc(fresh, "Nueva")
        val day = 24L * 60 * 60 * 1000
        for ((doc, age) in listOf(old to 31L, fresh to 1L)) {
            val deletion = WireUuid.random()
            d.store.saveRevision(dev.mochila.sync.SyncStoredRevision(doc, deletion, emptyList(), Sha256Hex.digest(doc.value.toByteArray()),
                dev.mochila.sync.SyncHeadKind.DELETE, WireUuid.random()))
            d.store.setHead(doc, deletion)
            d.store.saveTrashMarker(dev.mochila.sync.SyncTrashMarker(doc, deletion, listOf(doc), System.currentTimeMillis() - age * day, true))
        }
        d.controller.refresh()
        assertEquals("an expired payload is never offered for «Restaurar»", listOf(fresh), d.state.trash.map { it.doc })
        d.controller.maintainTrash()
        assertEquals("purged, the marker stays", false, d.store.trashMarkers().first { it.doc == old }.restorable)
        assertEquals(true, d.store.trashMarkers().first { it.doc == fresh }.restorable)
        assertEquals(listOf(fresh), d.state.trash.map { it.doc })
    }

    /** Swift twin `testRestoringADocumentGoneHereDropsItsRowAndSaysWhy` (review fix 3). */
    @Test
    fun restoringADocumentGoneHereDropsItsRowAndSaysWhy() = runBlocking {
        val d = RealSide("Mac")
        d.controller.perform(SyncServiceAction.SetEnabled(true))
        val gone = WireUuid.random()
        val deletion = WireUuid.random()
        d.store.saveRevision(dev.mochila.sync.SyncStoredRevision(gone, deletion, emptyList(), Sha256Hex.digest(gone.value.toByteArray()),
            dev.mochila.sync.SyncHeadKind.DELETE, WireUuid.random()))
        d.store.setHead(gone, deletion)
        d.store.saveTrashMarker(dev.mochila.sync.SyncTrashMarker(gone, deletion, listOf(gone), System.currentTimeMillis(), true))
        d.controller.refresh()
        val title = d.state.trash.single { it.doc == gone }.title
        d.controller.perform(SyncServiceAction.Restore(gone))
        assertTrue("nothing left to restore: the row goes", d.state.trash.none { it.doc == gone })
        assertEquals("the marker stays", false, d.store.trashMarkers().first { it.doc == gone }.restorable)
        assertEquals(listOf(SyncController.goneMessage(title)), d.state.errors.map { it.message })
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

    /**
     * PRD «Compatibility»: a document the peer cannot read is rejected per plan and the round still ends DONE. Both
     * devices name the blocked document («Actualizá la app…») instead of «Al día», until an update lets it through.
     */
    @Test
    fun anUnsupportedDocumentIsNamedOnBothDevicesAndTheDeviceIsNotUpToDate() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val doc = WireUuid.random()
        mac.adapter.createDoc(doc, "Notas")
        val (_, phonePin) = pair(mac, phone)
        share(mac, phone, listOf(doc))
        waitUntil("up to date") { mac.state.devices.singleOrNull()?.status == SyncDeviceSummary.Status.UpToDate }

        // The phone's app is older: its HELLO leaves the image type out. The Mac adds an image to «Notas».
        phone.adapter.supportedTypes = listOf("fake.note.v1", "fake.root.v1")
        mac.adapter.addImage(doc, WireUuid.random(), byteArrayOf(1, 2, 3))
        mac.controller.perform(SyncServiceAction.SyncNow(phonePin))
        fun blocked(s: RealSide) = (s.state.devices.singleOrNull()?.status as? SyncDeviceSummary.Status.Error)?.error
            ?.takeIf { it.code == SyncUserError.Code.UNSUPPORTED_TYPE }
        for (s in listOf(mac, phone)) {
            waitUntil("unsupported on ${s.name}", 20_000) { blocked(s) != null }
            assertEquals("Notas", blocked(s)?.document)
            assertEquals(SyncUserError.Code.UNSUPPORTED_TYPE.defaultMessage, blocked(s)?.message)
            assertTrue(s.state.devices.single().status != SyncDeviceSummary.Status.UpToDate)
        }

        // Updated: the next round delivers it and the notice goes away.
        phone.adapter.supportedTypes = SyncFakeAdapter.ALL_TYPES
        mac.controller.perform(SyncServiceAction.SyncNow(phonePin))
        waitUntil("up to date after the update", 20_000) {
            mac.state.devices.single().status == SyncDeviceSummary.Status.UpToDate && blocked(phone) == null
        }
    }

    /** F-148 (fix round 2, Swift twin `testNarrowingAFolderToOneOfItsDocumentsTakesEffectImmediately`). */
    @Test
    fun narrowingAFolderToOneOfItsDocumentsTakesEffectImmediately() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val kept = WireUuid.random()
        val dropped = WireUuid.random()
        mac.adapter.createDoc(kept, "Queda")
        mac.adapter.createDoc(dropped, "Sale")
        val (macPin, phonePin) = pair(mac, phone)
        val library = mac.adapter.library
        mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, library, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        waitUntil("incoming proposal") { phone.state.proposals.any { it.peer == macPin && it.incoming.isNotEmpty() } }
        phone.controller.perform(SyncServiceAction.ApproveSelection(macPin))
        waitUntil("documents received", 20_000) { phone.adapter.allDocs().toSet() == setOf(kept, dropped) }
        waitUntil("active") { mac.store.grant(phonePin)?.state == SyncGrantState.ACTIVE }
        assertEquals(listOf(SyncMessage.SubscribeRoot(library, true)), mac.store.grant(phonePin)!!.outgoing)

        mac.controller.perform(SyncServiceAction.EditSelection(phonePin))
        for (item in mac.state.proposals.single().outgoing.filter { it.selected && it.id != kept }) {
            mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, item.id, incoming = false))
        }
        assertEquals(listOf(kept), mac.state.proposals.single().outgoing.filter { it.selected }.map { it.id })
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        val active = mac.store.grants(phonePin).single { it.state == SyncGrantState.ACTIVE }
        assertEquals("in effect at once", listOf(SyncMessage.SubscribeRoot(kept, false)), active.outgoing)
        assertTrue("no approval is awaited", mac.store.grants(phonePin).none { it.state == SyncGrantState.PROPOSED })
        waitUntil("the peer adopts the narrowing", 20_000) {
            phone.store.grants(macPin).firstOrNull { it.state == SyncGrantState.ACTIVE }?.epoch == active.epoch
        }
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

    /**
     * Carlos 2026-12-17 (real Android ↔ iPad): an incoming proposal is approved or rejected as a whole. The scanner
     * waits for it, cannot edit it, and approving starts the sync without another tap.
     */
    @Test
    fun anIncomingProposalIsReadOnlyAndApprovingSyncs() = runBlocking {
        val mac = RealSide("Mac")
        val phone = RealSide("Pixel")
        val a = WireUuid.random()
        val b = WireUuid.random()
        mac.adapter.createDoc(a, "A")
        mac.adapter.createDoc(b, "B")
        val (macPin, phonePin) = pair(mac, phone)
        assertEquals(setOf(macPin), phone.state.awaitingProposal)
        for (doc in listOf(a, b)) mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, doc, incoming = false))
        mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
        waitUntil("incoming proposal") { phone.state.proposals.any { it.peer == macPin && it.incoming.size == 2 } }
        assertTrue(phone.state.awaitingProposal.isEmpty())
        val offer = phone.state.proposals.single()
        assertTrue(offer.approvedRemotely && !offer.approvedLocally)
        phone.controller.perform(SyncServiceAction.ToggleSelection(macPin, b, incoming = true))
        phone.controller.perform(SyncServiceAction.EditSelection(macPin))
        assertEquals(listOf(offer), phone.state.proposals)
        phone.controller.perform(SyncServiceAction.ApproveSelection(macPin))
        waitUntil("both documents", 20_000) { phone.adapter.allDocs().toSet() == setOf(a, b) }
        waitUntil("up to date", 20_000) { phone.state.devices.single().status == SyncDeviceSummary.Status.UpToDate }
    }

    /**
     * No dead end when the approving user is slow: the round ends before the idle timer without declining, the
     * proposal stays on screen, and a later «Aprobar» syncs; a later «Rechazar» declines it at the next round.
     */
    @Test
    fun aLateAnswerToAProposalIsKeptForTheNextRound() = runBlocking {
        for (approve in listOf(true, false)) {
            val mac = RealSide("Mac")
            val phone = RealSide("Pixel", decisionTimeoutMillis = 300)
            val a = WireUuid.random()
            mac.adapter.createDoc(a, "A")
            val (macPin, phonePin) = pair(mac, phone)
            mac.controller.perform(SyncServiceAction.ToggleSelection(phonePin, a, incoming = false))
            mac.controller.perform(SyncServiceAction.ApproveSelection(phonePin))
            waitUntil("parked", 20_000) { phone.diagnostics.recent.any { it.startsWith("sync decision ") && "parked" in it } }
            assertEquals(listOf(macPin), phone.state.proposals.map { it.peer })
            assertTrue("nothing was declined", mac.state.errors.none { it.code == SyncUserError.Code.ACCESS_REVOKED })
            if (approve) {
                phone.controller.perform(SyncServiceAction.ApproveSelection(macPin))
                waitUntil("document received", 30_000) { phone.adapter.allDocs() == listOf(a) }
            } else {
                phone.controller.perform(SyncServiceAction.CancelSelection(macPin))
                waitUntil("declined on the Mac", 30_000) { mac.state.errors.any { it.code == SyncUserError.Code.ACCESS_REVOKED } }
                assertTrue(mac.store.grants(phonePin).none { it.state != SyncGrantState.REVOKED })
                assertTrue(phone.adapter.allDocs().isEmpty())
            }
        }
    }
}
