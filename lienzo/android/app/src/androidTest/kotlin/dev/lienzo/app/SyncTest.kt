package dev.lienzo.app

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lienzo.app.sync.SyncContent
import dev.lienzo.app.sync.SyncRoute
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.FakeSyncService.Scenario
import dev.mochila.sync.SyncConsentState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * «Dispositivos» against FakeSyncService (M23, UI part): consent, pairing by code, selection and capacity, status,
 * pause, forget, and the out-of-selection board and reference cards. The real controller arrives in wave 2.
 */
@RunWith(AndroidJUnit4::class)
class SyncTest {
    @get:Rule
    val compose = createComposeRule()

    private fun show(scenario: Scenario, start: SyncRoute = SyncRoute.Devices, codePairing: Boolean = true): FakeSyncService {
        val fake = FakeSyncService(scenario, "lienzo")
        compose.setContent {
            var route by remember { mutableStateOf(start) }
            CompositionLocalProvider(dev.lienzo.app.sync.LocalSyncCodePairing provides codePairing) {
                LienzoTheme { SyncContent(fake, route, { route = it }, nowMillis = { FakeSyncService.NOW }) }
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
    fun consentThenPairingByCode() {
        val fake = show(Scenario.OFF)
        compose.onNodeWithTag("sync.pair").assertDoesNotExist()
        click("sync.enable")
        compose.waitForIdle()
        assertEquals(SyncConsentState.ON, fake.state.value.consent)
        click("sync.pair")
        click("sync.pair.code")
        compose.onNodeWithTag("sync.sas").assertTextContains("482 913")
        click("sync.sas.accept")
        click("sync.chooseContent")
        compose.onNodeWithText("Tesis").assertIsDisplayed()
        compose.onNodeWithTag("sync.approve").assertTextContains("Guardar sin sincronizar")
    }

    @Test
    fun capacityBlocksUntilTheSelectionShrinks() {
        show(Scenario.PROPOSAL_NO_SPACE, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithTag("sync.deficit").performScrollTo().assertTextContains("Faltan 10 MB", substring = true)
        compose.onNodeWithTag("sync.approve").assertIsNotEnabled()
        click("sync.item.in.Bibliografía")
        click("sync.item.in.Ideas sueltas")
        compose.onNodeWithTag("sync.approve").assertIsEnabled()
    }

    @Test
    fun statusPauseAndForget() {
        val fake = show(Scenario.PAUSED, SyncRoute.Device(FakeSyncService.IPAD))
        // Pending changes win over the pause in the title, as on Apple and in the prototype.
        compose.onNodeWithText("Cambios pendientes").assertIsDisplayed()
        click("sync.pause")
        compose.waitForIdle()
        assertEquals(false, fake.state.value.paused)
        click("sync.forget")
        compose.onNodeWithTag("sync.confirm").performClick()
        compose.waitForIdle()
        assertTrue(fake.state.value.devices.isEmpty())
    }

    @Test
    fun outOfSelectionCards() {
        compose.setContent {
            LienzoTheme {
                androidx.compose.foundation.layout.Column {
                    BoardCardContent(null, "Capítulo 2", outOfSelection = true)
                    RefCardContent(null, "Notas", outOfSelection = true)
                }
            }
        }
        assertEquals(2, compose.onAllNodes(androidx.compose.ui.test.hasText("Ampliá la selección en Dispositivos para recibirlo.")).fetchSemanticsNodes().size)
        assertEquals(2, compose.onAllNodes(androidx.compose.ui.test.hasTestTag("card.outOfSelection")).fetchSemanticsNodes().size)
    }
}
