package dev.mochila.sync

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Pins the small amount of behavior that ships with the frozen interfaces; mirrors the Swift ContractTests. */
class ContractTest {
    @Test
    fun lifecyclePolicyIsSilentWithoutConsentForegroundOrPermission() {
        assertEquals(emptySet<SyncActivity>(), SyncLifecyclePolicy.allowed(SyncLifecycleState()))
        assertEquals(emptySet<SyncActivity>(), SyncLifecyclePolicy.allowed(SyncLifecycleState(consent = true)))
        assertEquals(
            emptySet<SyncActivity>(),
            SyncLifecyclePolicy.allowed(SyncLifecycleState(consent = true, foreground = true, networkPermission = false)),
        )
        assertEquals(SyncLifecyclePolicy.ALL, SyncLifecyclePolicy.allowed(SyncLifecycleState(consent = true, foreground = true)))
    }

    @Test
    fun pauseAllowsOnlyAManualEncounterOrPairing() {
        val paused = SyncLifecycleState(consent = true, paused = true, foreground = true, networkPermission = true)
        assertEquals(emptySet<SyncActivity>(), SyncLifecyclePolicy.allowed(paused))
        assertEquals(
            setOf(SyncActivity.BROWSE, SyncActivity.LISTEN, SyncActivity.EXCHANGE),
            SyncLifecyclePolicy.allowed(paused.copy(manualEncounter = true)),
        )
        // Security review round 1: a pairing window never lifts the pause for exchange.
        assertEquals(setOf(SyncActivity.BROWSE, SyncActivity.ADVERTISE, SyncActivity.LISTEN), SyncLifecyclePolicy.allowed(paused.copy(pairing = true)))
        assertEquals(SyncLifecyclePolicy.ALL, SyncLifecyclePolicy.allowed(paused.copy(pairing = true, manualEncounter = true)))
    }

    @Test
    fun capacityRoundsCostsUpAndFreeSpaceDown() {
        val e = SyncCapacityEstimate(50_000_001, 70_000_000, 60_999_999, measured = true)
        val c = e.capacity(WireUuid("00000000-0000-4000-8000-000000000001"))
        assertEquals(listOf(51L, 70L, 60L), listOf(c.downloadMB, c.peakMB, c.freeMB))
        assertFalse(c.ready)
        assertEquals(9_000_001L, e.deficitBytes)
        assertEquals(0L, SyncCapacityEstimate.megabytesUp(0))
        assertFalse(SyncCapacityEstimate(0, 0, 1, measured = false).ready)
    }

    @Test
    fun sasCodeAcceptsSixAsciiDigitsOnly() {
        assertEquals("482 913", SyncSasCode.parse("482913").toString())
        assertNull(SyncSasCode.parse("48291"))
        assertNull(SyncSasCode.parse("48291a"))
        assertNull(SyncSasCode.parse("４８２９１３"))
    }

    @Test
    fun memoryTransportDeliversFramesInOrderAndEndsOnClose() = runBlocking {
        val (a, b) = SyncMemoryTransport.pair(FakeSyncService.pin(1), FakeSyncService.pin(2))
        assertEquals(SyncRole.INITIATOR, a.role)
        assertEquals(FakeSyncService.pin(1), b.peerPin)
        a.send(SyncFrame(SyncFrameKind.BINARY, byteArrayOf(1)))
        a.send(SyncFrame(SyncFrameKind.BINARY, byteArrayOf(2)))
        assertEquals(listOf<Byte>(1), b.receive()!!.body.toList())
        assertEquals(listOf<Byte>(2), b.receive()!!.body.toList())
        a.close()
        assertNull(b.receive())
        try {
            a.send(SyncFrame(SyncFrameKind.BINARY, byteArrayOf(3)))
            fail("send after close")
        } catch (_: SyncTransportException.Closed) {
        }
    }

    @Test
    fun userErrorsCarrySpanishDefaults() {
        SyncUserError.Code.entries.forEach { assertTrue(it.defaultMessage.isNotEmpty()) }
        assertTrue(SyncUserError.Code.UNSUPPORTED_TYPE.defaultMessage.startsWith("Actualizá "))
    }

    @Test
    fun scenariosMatchTheSwiftNames() {
        val swift = listOf(
            "off", "permissionDenied", "noDevices", "pairingQR", "pairingCode", "proposalEmpty", "proposalNoSpace",
            "proposalReady", "syncing", "upToDate", "paused", "unreachable", "reviewWaiting", "reviewReady", "trash",
            "unsupportedType", "outOfSelection", "scopeExit", "awaitingProposal", "proposalFromPeer",
        )
        val snake = swift.map { it.replace(Regex("([a-z])([A-Z])"), "$1_$2").uppercase() }
        assertEquals(snake, FakeSyncService.Scenario.entries.map { it.name })
        FakeSyncService.Scenario.entries.forEach { FakeSyncService(it, "lienzo") }
        assertEquals(SyncConsentState.OFF, FakeSyncService(FakeSyncService.Scenario.OFF).state.value.consent)
    }

    @Test
    fun fakeNoSpaceScenarioMatchesThePrdAndUnblocksWhenReduced() = runBlocking {
        val fake = FakeSyncService(FakeSyncService.Scenario.PROPOSAL_NO_SPACE)
        val p = fake.state.value.proposals[0]
        assertEquals(SyncCapacitySummary("Este dispositivo", 50, 70, 60, false), p.local)
        assertEquals(10L, p.local!!.deficitMB)
        assertFalse(p.canApprove)
        val ipad = FakeSyncService.IPAD
        fake.perform(SyncServiceAction.ApproveSelection(ipad))
        assertEquals(1, fake.state.value.proposals.size)
        fake.perform(SyncServiceAction.ToggleSelection(ipad, FakeSyncService.uuid(13), incoming = true))
        fake.perform(SyncServiceAction.ToggleSelection(ipad, FakeSyncService.uuid(12), incoming = true))
        assertEquals(50L, fake.state.value.proposals[0].local!!.peakMB)
        assertTrue(fake.state.value.proposals[0].canApprove)
        fake.perform(SyncServiceAction.ApproveSelection(ipad))
        assertTrue(fake.state.value.proposals.isEmpty())
        assertEquals(SyncDeviceSummary.Status.UpToDate, fake.state.value.devices[0].status)
        assertEquals(1, fake.state.value.devices[0].documents)
        assertEquals(4, fake.actions.size)
    }

    @Test
    fun fakePairingByCode() = runBlocking {
        val fake = FakeSyncService(FakeSyncService.Scenario.NO_DEVICES)
        fake.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
        assertEquals(SyncPairingState.ComparingCode(SyncSasCode.parse("482913")!!, "iPad"), fake.state.value.pairing)
        fake.perform(SyncServiceAction.ConfirmCode(false))
        assertEquals(SyncUserError.Code.CODE_MISMATCH, (fake.state.value.pairing as SyncPairingState.Failed).error.code)
        fake.perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code))
        fake.perform(SyncServiceAction.ConfirmCode(true))
        assertEquals(listOf("iPad"), fake.state.value.devices.map { it.name })
        assertEquals(emptyList<SyncSelectionItem>(), fake.state.value.proposals.first().incoming.filter { it.selected })
    }

    @Test
    fun fakeEditsCancelsAndExtendsTheSelection() = runBlocking {
        val ipad = FakeSyncService.IPAD
        val fake = FakeSyncService(FakeSyncService.Scenario.OUT_OF_SELECTION, "lienzo")
        assertEquals(mapOf(FakeSyncService.uuid(12) to ipad), fake.state.value.outOfSelection)
        fake.perform(SyncServiceAction.EditSelection(ipad))
        assertEquals(listOf(FakeSyncService.uuid(11)), fake.state.value.proposals.first().incoming.filter { it.selected }.map { it.id })
        fake.perform(SyncServiceAction.ToggleSelection(ipad, FakeSyncService.uuid(12), incoming = true))
        fake.perform(SyncServiceAction.ApproveSelection(ipad))
        assertEquals(emptyMap<WireUuid, Sha256Hex>(), fake.state.value.outOfSelection)
        assertEquals(2, fake.state.value.devices.first().documents)
        fake.perform(SyncServiceAction.EditSelection(ipad))
        assertEquals(
            listOf(FakeSyncService.uuid(11), FakeSyncService.uuid(12)),
            fake.state.value.proposals.first().incoming.filter { it.selected }.map { it.id },
        )

        val syncing = FakeSyncService(FakeSyncService.Scenario.SYNCING)
        syncing.perform(SyncServiceAction.CancelSync(ipad))
        assertEquals(SyncDeviceSummary.Status.Pending(3), syncing.state.value.devices.first().status)
    }

    @Test
    fun reviewTrashCompatibilityAndScopeExitScenarios() = runBlocking {
        val review = FakeSyncService.state(FakeSyncService.Scenario.REVIEW_READY, "libreta").reviews.single()
        assertEquals(FakeSyncService.NOW - 1_680_000, review.localEditedAtMillis)
        assertEquals(FakeSyncService.NOW - 1_320_000, review.remoteEditedAtMillis)
        val e = (FakeSyncService.state(FakeSyncService.Scenario.UNSUPPORTED_TYPE, "lienzo").devices.single().status as SyncDeviceSummary.Status.Error).error
        assertEquals("Capítulo 1", e.document)
        assertEquals("imagen v2", e.pendingType)
        assertNull(SyncUserError(code = SyncUserError.Code.NO_SPACE).document)
        assertEquals(4, FakeSyncService.state(FakeSyncService.Scenario.UP_TO_DATE, "libreta").synced.size)
        val exit = FakeSyncService(FakeSyncService.Scenario.SCOPE_EXIT)
        assertEquals(listOf("Álgebra"), exit.state.value.detached.map { it.title })
        exit.perform(SyncServiceAction.DismissError(FakeSyncService.uuid(94)))
        assertTrue(exit.state.value.detached.isEmpty())
    }
}

class DisplayNameTest {
    /** Two devices called «iPad» stay distinguishable: the later pairing reads «iPad (2)». */
    @org.junit.Test
    fun repeatedNamesAreNumberedInPairingOrder() {
        val a = Sha256Hex.digest("a".toByteArray()); val b = Sha256Hex.digest("b".toByteArray()); val c = Sha256Hex.digest("c".toByteArray())
        val names = SyncDisplayNames.names(
            listOf(
                SyncPeer(b, WireUuid.random(), "iPad", SyncPlatform.IPAD, 1_005),
                SyncPeer(a, WireUuid.random(), "iPad", SyncPlatform.IPAD, 1_000),
                SyncPeer(c, WireUuid.random(), "Mac", SyncPlatform.MAC, 1_000),
            ),
        )
        org.junit.Assert.assertEquals(mapOf(a to "iPad", b to "iPad (2)", c to "Mac"), names)
    }
}
