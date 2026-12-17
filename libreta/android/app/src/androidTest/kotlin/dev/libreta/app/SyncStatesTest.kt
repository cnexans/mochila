package dev.libreta.app

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.app.sync.SyncContent
import dev.libreta.app.sync.SyncRoute
import dev.libreta.app.sync.SyncServices
import dev.libreta.app.sync.SyncTrashSection
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.FakeSyncService.Scenario
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncServiceAction
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * «Revisar versiones», the synchronized Papelera, «Actualización necesaria», offline and scope exits against
 * FakeSyncService (M29/M30, UI part).
 */
@RunWith(AndroidJUnit4::class)
class SyncStatesTest {
    @get:Rule
    val compose = createComposeRule()

    private fun show(scenario: Scenario, start: SyncRoute = SyncRoute.Devices): FakeSyncService {
        val fake = FakeSyncService(scenario, SyncServices.APP)
        compose.setContent {
            var route by remember { mutableStateOf(start) }
            MaterialTheme { SyncContent(fake, route, { route = it }, nowMillis = { FakeSyncService.NOW }) }
        }
        return fake
    }

    private fun click(tag: String) = compose.onNodeWithTag(tag).performScrollTo().performClick()

    @Test
    fun reviewShowsBothVersionsDefersAndKeepsBoth() {
        val fake = show(Scenario.REVIEW_READY)
        compose.onNodeWithTag("sync.review.local").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("sync.review.remote").assertIsDisplayed()
        compose.onNodeWithTag("sync.review.outcome").assertTextContains("dos documentos independientes", substring = true)
        click("sync.review.remote")
        compose.onNodeWithTag("sync.review.outcome").assertTextContains("quedará archivada", substring = true)
        click("sync.review.later")
        compose.onNodeWithTag("sync.review.notice").assertIsDisplayed()
        click("sync.review.both")
        click("sync.review.apply")
        compose.waitForIdle()
        assertTrue(fake.state.value.reviews.isEmpty())
        assertTrue(fake.actions.last() is SyncServiceAction.ResolveReview)
    }

    @Test
    fun aWaitingReviewCannotBeApplied() {
        show(Scenario.REVIEW_WAITING)
        compose.onNodeWithTag("sync.review.waiting").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("sync.review.apply").assertIsNotEnabled()
    }

    @Test
    fun papeleraRestoresWithANotice() {
        val fake = FakeSyncService(Scenario.TRASH, SyncServices.APP)
        compose.setContent { MaterialTheme { SyncTrashSection(fake, { FakeSyncService.NOW }) } }
        compose.onNodeWithTag("sync.trash.retention").assertIsDisplayed()
        compose.onNodeWithText("Eliminado en iPad · Quedan 29 días").assertIsDisplayed()
        compose.onNodeWithTag("sync.restore").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("sync.trash.notice").assertTextContains("se restauró en la biblioteca", substring = true)
        assertTrue(fake.state.value.trash.isEmpty())
    }

    @Test
    fun updateNeededNamesTheDocumentAndRetries() {
        show(Scenario.UNSUPPORTED_TYPE, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithText("Actualización necesaria").assertIsDisplayed()
        compose.onNodeWithText("Pendiente · imagen v2").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("sync.updateNotice").assertIsDisplayed()
        click("sync.retry")
        compose.waitForIdle()
        compose.onNodeWithText("Al día con iPad").assertIsDisplayed()
    }

    @Test
    fun offlineExplainsIsolationAndOffersQr() {
        val fake = show(Scenario.UNREACHABLE, SyncRoute.Device(FakeSyncService.IPAD))
        compose.onNodeWithTag("sync.offline.NETWORK_ISOLATED").performScrollTo().assertIsDisplayed()
        click("sync.connectQr")
        compose.waitForIdle()
        assertTrue(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr) in fake.actions)
        compose.onNodeWithTag("sync.qr").assertIsDisplayed()
    }

    @Test
    fun scopeExitIsDismissible() {
        val fake = show(Scenario.SCOPE_EXIT)
        val tag = "sync.detached." + FakeSyncService.uuid(12).value
        compose.onNodeWithTag(tag).assertIsDisplayed()
        click("sync.detached.dismiss")
        compose.waitForIdle()
        assertTrue(fake.state.value.detached.isEmpty())
    }
}
