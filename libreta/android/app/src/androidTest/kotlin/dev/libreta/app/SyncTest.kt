package dev.libreta.app

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.app.sync.SyncContent
import dev.libreta.app.sync.SyncRoute
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.FakeSyncService.Scenario
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncServiceAction
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * «Mis dispositivos» against FakeSyncService (M17, UI part): consent, pairing by code, the selection with space per
 * device (the PRD 60/50/70 MB case), pause, a manual round, reviews, synced deletions and forget. The real controller
 * (keystore, NSD, lifecycle) arrives in wave 2 and runs the same screens.
 */
@RunWith(AndroidJUnit4::class)
class SyncTest {
    @get:Rule
    val compose = createComposeRule()

    private fun show(scenario: Scenario, start: SyncRoute = SyncRoute.Devices, codePairing: Boolean = true): FakeSyncService {
        val fake = FakeSyncService(scenario, "libreta")
        compose.setContent {
            var route by remember { mutableStateOf(start) }
            CompositionLocalProvider(dev.libreta.app.sync.LocalSyncCodePairing provides codePairing) {
                MaterialTheme { SyncContent(fake, route, { route = it }, nowMillis = { FakeSyncService.NOW }) }
            }
        }
        return fake
    }

    /** Carlos, 2026-12-17: code (SAS) pairing is offered in the product, as on Apple; a host can still hide it. */
    @Test
    fun codePairingIsOfferedInTheProduct() {
        show(Scenario.NO_DEVICES, SyncRoute.Pair)
        compose.onNodeWithTag("sync.pair.showQr").assertIsDisplayed()
        compose.onNodeWithTag("sync.pair.code").assertExists()
    }

    @Test
    fun aHostCanStillHideCodePairing() {
        show(Scenario.NO_DEVICES, SyncRoute.Pair, codePairing = false)
        compose.onNodeWithTag("sync.pair.code").assertDoesNotExist()
    }

    private fun click(tag: String) = compose.onNodeWithTag(tag).performScrollTo().performClick()

    @Test
    fun nothingHappensUntilConsent() {
        val fake = show(Scenario.OFF)
        compose.onNodeWithTag("sync.enable").assertIsDisplayed()
        compose.onNodeWithTag("sync.pair").assertDoesNotExist()
        assertTrue(fake.actions.isEmpty())
        click("sync.enable")
        compose.waitForIdle()
        assertEquals(SyncConsentState.ON, fake.state.value.consent)
        compose.onNodeWithTag("sync.pair").assertIsDisplayed()
    }

    @Test
    fun permissionDeniedIsExplained() {
        show(Scenario.PERMISSION_DENIED)
        compose.onNodeWithTag("sync.permissionDenied").assertIsDisplayed()
    }

    @Test
    fun pairingByCodeOpensAnEmptySelection() {
        val fake = show(Scenario.NO_DEVICES)
        click("sync.pair")
        click("sync.pair.code")
        compose.onNodeWithTag("sync.sas").assertTextContains("482 913")
        click("sync.sas.reject")
        compose.onNodeWithTag("sync.pair.failed").assertIsDisplayed()
        click("sync.pair.code")
        click("sync.sas.accept")
        // As Apple: a confirmed pairing moves on to «Qué sincronizar» by itself (fix round 2).
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Qué sincronizar").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Qué sincronizar").assertIsDisplayed()
        compose.onNodeWithTag("sync.approve").assertTextContains("Guardar sin sincronizar")
        assertTrue(fake.actions.contains(SyncServiceAction.ConfirmCode(true)))
    }

    /**
     * Carlos 2026-12-17: one proposer after pairing. The scanner waits, naming who chooses, and can still choose from
     * here; the peer's proposal is read-only with «Rechazar» / «Aprobar», no toggles and no second dialog.
     */
    @Test
    fun theWaitingSideNamesWhoChoosesAndApprovesReadOnly() {
        val waiting = show(Scenario.AWAITING_PROPOSAL, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithText("Esperando a que iPad elija qué sincronizar").assertIsDisplayed()
        compose.onNodeWithTag("sync.approve").assertDoesNotExist()
        click("sync.awaiting.choose")
        compose.waitForIdle()
        assertTrue(waiting.state.value.awaitingProposal.isEmpty())
        compose.onNodeWithText("Qué sincronizar").assertIsDisplayed()
    }

    @Test
    fun aPeersProposalIsApprovedAsAWhole() {
        val fake = show(Scenario.PROPOSAL_FROM_PEER, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithText("iPad propone sincronizar").assertIsDisplayed()
        compose.onNodeWithTag("sync.item.in.Física I").performScrollTo().assertIsOn()
        compose.onNodeWithTag("sync.item.in.Física I").performClick()
        compose.waitForIdle()
        assertTrue("rows are read-only", fake.actions.none { it is SyncServiceAction.ToggleSelection })
        compose.onNodeWithTag("sync.selection.cancel").assertTextContains("Rechazar")
        compose.onNodeWithTag("sync.approve").assertTextContains("Aprobar")
        click("sync.approve")
        compose.waitForIdle()
        compose.onNodeWithTag("sync.confirm").assertDoesNotExist()
        assertTrue(fake.actions.contains(SyncServiceAction.ApproveSelection(FakeSyncService.IPAD)))
    }

    @Test
    fun showQrDrawsTheCode() {
        show(Scenario.NO_DEVICES, SyncRoute.Pair)
        click("sync.pair.showQr")
        compose.onNodeWithTag("sync.qr").assertIsDisplayed()
        click("sync.pair.cancel")
        compose.onNodeWithTag("sync.pair.showQr").assertIsDisplayed()
    }

    @Test
    fun theSelectionWaitsForSpace() {
        val fake = show(Scenario.PROPOSAL_NO_SPACE, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithTag("sync.deficit").performScrollTo().assertTextContains("Faltan 10 MB", substring = true)
        compose.onNodeWithTag("sync.approve").assertIsNotEnabled()
        click("sync.item.in.Álgebra")
        click("sync.item.in.Diario")
        compose.onNodeWithTag("sync.deficit").assertDoesNotExist()
        compose.onNodeWithTag("sync.approve").assertIsEnabled()
        click("sync.approve")
        // «Revisar acceso» shows the exact scope before approving.
        compose.onNodeWithText("Confirmar en iPad").assertIsDisplayed()
        compose.onNodeWithTag("sync.confirm").performClick()
        compose.waitForIdle()
        assertTrue(fake.state.value.proposals.isEmpty())
        compose.onNodeWithText("Al día con iPad").assertIsDisplayed()
    }

    @Test
    fun pauseAndAManualRound() {
        val fake = show(Scenario.PAUSED, SyncRoute.Device(FakeSyncService.IPAD))
        // Pending changes win over the pause in the title, as on Apple and in the prototype.
        compose.onNodeWithText("Cambios pendientes").assertIsDisplayed()
        click("sync.now")
        compose.waitForIdle()
        // The manual round leaves pause on.
        assertTrue(fake.state.value.paused)
        click("sync.pause")
        compose.waitForIdle()
        assertEquals(false, fake.state.value.paused)
        compose.onNodeWithText("Al día con iPad").assertIsDisplayed()
    }

    @Test
    fun aPairWithNothingGrantedChoosesContentAndAGrantCanBeEdited() {
        val fake = show(Scenario.UP_TO_DATE, SyncRoute.Device(FakeSyncService.IPAD))
        click("sync.edit")
        compose.waitForIdle()
        assertTrue(fake.actions.contains(SyncServiceAction.EditSelection(FakeSyncService.IPAD)))
        compose.onNodeWithText("Qué sincronizar").assertIsDisplayed()
    }

    @Test
    fun forgetAsksFirst() {
        val fake = show(Scenario.UP_TO_DATE, SyncRoute.Device(FakeSyncService.IPAD))
        click("sync.forget")
        compose.onNodeWithTag("sync.cancelDialog").performClick()
        assertEquals(1, fake.state.value.devices.size)
        click("sync.forget")
        compose.onNodeWithTag("sync.confirm").performClick()
        compose.waitForIdle()
        assertTrue(fake.state.value.devices.isEmpty())
        // ui/README «Olvidar y confirmar → Se vuelve a la vinculación», as on Apple.
        compose.onNodeWithTag("sync.pair.showQr").assertIsDisplayed()
    }

    @Test
    fun reviewsWaitForTheOtherVersion() {
        show(Scenario.REVIEW_WAITING, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithTag("sync.review.waiting").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("sync.review.apply").assertIsNotEnabled()
    }

    @Test
    fun aReadyReviewKeepsBoth() {
        val fake = show(Scenario.REVIEW_READY, SyncRoute.Device(FakeSyncService.IPAD))
        click("sync.review.apply")
        compose.waitForIdle()
        assertTrue(fake.state.value.reviews.isEmpty())
    }

    /** Fix round 3: the app bar names the screen, and the Papelera is not repeated under one device. */
    @Test
    fun theDevicesListLeavesItsTitleToTheAppBar() {
        show(Scenario.TRASH, SyncRoute.Devices)
        assertTrue(compose.onAllNodesWithText("Mis dispositivos").fetchSemanticsNodes().isEmpty())
    }

    @Test
    fun noPapeleraUnderADevice() {
        show(Scenario.TRASH, SyncRoute.Device(FakeSyncService.IPAD))
        assertTrue(compose.onAllNodesWithTag("sync.restore").fetchSemanticsNodes().isEmpty())
    }

    @Test
    fun syncedDeletionsRestore() {
        // The synchronized Papelera is on the devices list, not under one device (fix round 3).
        val fake = show(Scenario.TRASH, SyncRoute.Devices)
        compose.onNodeWithText("Eliminado en iPad · Quedan 29 días").performScrollTo().assertIsDisplayed()
        click("sync.restore")
        compose.waitForIdle()
        assertTrue(fake.state.value.trash.isEmpty())
    }

    @Test
    fun unreachableAndUnsupportedAreExplained() {
        show(Scenario.UNREACHABLE, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithTag("sync.error.NETWORK_ISOLATED").assertIsDisplayed()
        compose.onNodeWithText("iPad está sin conexión").assertIsDisplayed()
        // TalkBack reads a notice when it appears (fix round 2): the notice text is a polite live region.
        val live = androidx.compose.ui.test.SemanticsMatcher.expectValue(
            androidx.compose.ui.semantics.SemanticsProperties.LiveRegion, androidx.compose.ui.semantics.LiveRegionMode.Polite,
        )
        assertTrue(compose.onAllNodes(live, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty())
    }

    @Test
    fun aScannedQrStartsPairing() {
        val fake = FakeSyncService(Scenario.NO_DEVICES, "libreta")
        compose.setContent {
            var route by remember { mutableStateOf<SyncRoute>(SyncRoute.Pair) }
            MaterialTheme {
                SyncContent(
                    fake, route, { route = it },
                    scanner = { onText, _ -> androidx.compose.runtime.LaunchedEffect(Unit) { onText("mochila-sync:test") } },
                    decodeQr = { if (it == "mochila-sync:test") SyncPairingMethod.Code else null },
                )
            }
        }
        click("sync.pair.scan")
        compose.waitForIdle()
        compose.onNodeWithTag("sync.sas").assertIsDisplayed()
    }
}
