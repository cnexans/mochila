package dev.libreta.app.sync

import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.FakeSyncService.Scenario
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.SyncUserError
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

/** «Revisar versiones», the synchronized Papelera, «Actualización necesaria», offline and scope-exit wording (M29/M30). */
class SyncStateTextTest {
    private val app = SyncServices.APP
    private fun state(s: Scenario) = FakeSyncService.state(s, app)
    private val now = FakeSyncService.NOW
    private val items = FakeSyncService.items(app, true)

    @Test
    fun reviewFollowsThePrototype() = runBlocking {
        val r = state(Scenario.REVIEW_READY).reviews.single()
        assertEquals("${items[1].title} · Ambas versiones están guardadas en este dispositivo. Podés decidir sin conexión.", SyncStateText.reviewIntro(r))
        assertEquals("Hoy, 11:32", SyncStateText.editedAt(r.localEditedAtMillis, now, ZoneOffset.UTC))
        assertEquals("Hoy, 11:38", SyncStateText.editedAt(r.remoteEditedAtMillis, now, ZoneOffset.UTC))
        assertEquals("Ayer, 12:00", SyncStateText.editedAt(now - 86_400_000, now, ZoneOffset.UTC))
        assertEquals("12 dic, 12:00", SyncStateText.editedAt(now - 3 * 86_400_000L, now, ZoneOffset.UTC))
        assertEquals("Se guardarán dos documentos independientes.", SyncStateText.outcome(SyncReviewChoice.KEEP_BOTH))
        assertEquals("La otra versión quedará archivada.", SyncStateText.outcome(SyncReviewChoice.KEEP_LOCAL))
        assertEquals("Se conservaron las dos versiones.", SyncStateText.resolved(SyncReviewChoice.KEEP_BOTH, "iPad"))
        assertEquals("Se aplicó la versión de iPad. La otra quedó archivada.", SyncStateText.resolved(SyncReviewChoice.KEEP_REMOTE, "iPad"))
        val fake = FakeSyncService(Scenario.REVIEW_WAITING, app)
        fake.perform(SyncServiceAction.ResolveReview(r.id, SyncReviewChoice.KEEP_BOTH))
        assertEquals("waiting reviews cannot be resolved", 1, fake.state.value.reviews.size)
    }

    @Test
    fun papeleraCountsDaysFromLocalReceipt() {
        val t = state(Scenario.TRASH).trash.single()
        assertEquals("Eliminado en iPad · Quedan 29 días", SyncStateText.trashDetail(t, now))
        assertEquals("Queda 1 día", SyncStateText.remaining(now + 3_600_000, now))
        assertEquals("Se elimina hoy", SyncStateText.remaining(now - 1, now))
        assertEquals("${items[2].title} se restauró en la biblioteca.", SyncStateText.restored(t.title))
        assertEquals("Las eliminaciones se conservan durante 30 días en cada dispositivo.", SyncStateText.TRASH_RETENTION)
    }

    @Test
    fun updateNeededNamesOnlyTheBlockedDocument() {
        val d = state(Scenario.UNSUPPORTED_TYPE).devices.single()
        val e = (d.status as SyncDeviceSummary.Status.Error).error
        assertEquals("Actualización necesaria", SyncText.headline(d, false))
        assertEquals(items[1].title, e.document)
        assertEquals("Pendiente · imagen v2", SyncStateText.pending(e))
        assertEquals("Pendiente", SyncStateText.pending(SyncUserError(code = SyncUserError.Code.UNSUPPORTED_TYPE)))
        assertEquals("iPad todavía no reconoce un tipo de elemento de ${SyncText.APP}.", SyncStateText.updateIntro("iPad"))
        assertEquals("iPad aún requiere una actualización.", SyncStateText.stillNeedsUpdate("iPad"))
    }

    @Test
    fun permissionDenialAndNetworkIsolationAreExplainedSeparately() {
        val ipad = FakeSyncService.IPAD
        val isolated = state(Scenario.UNREACHABLE)
        assertEquals(SyncStateText.Offline.NETWORK_ISOLATED, SyncStateText.offlineReason(isolated, ipad))
        assertEquals(SyncStateText.Offline.PERMISSION_DENIED, SyncStateText.offlineReason(isolated.copy(consent = SyncConsentState.PERMISSION_DENIED), ipad))
        assertEquals(SyncStateText.Offline.NOT_FOUND, SyncStateText.offlineReason(isolated.copy(errors = emptyList()), ipad))
        val texts = SyncStateText.Offline.entries.map(SyncStateText::offlineExplanation)
        assertEquals(3, texts.toSet().size)
        assertTrue(texts[0].contains("Ajustes"))
        assertTrue(texts[1].contains("punto de acceso"))
        assertFalse(texts[1].contains("Ajustes"))
        assertEquals("No se encontró iPad. Revisá si la red permite conexiones entre dispositivos. Los cambios pendientes se conservan.", SyncStateText.stillUnreachable("iPad"))
        // PRD «Phone hotspot»: a paired device that cannot be reached is always NOT_FOUND; queued work is kept.
        assertTrue(texts[2].endsWith("Los cambios pendientes se conservan."))
        // PRD «Phone hotspot»: how to switch networks, and queued work is kept.
        assertTrue(dev.mochila.sync.SyncUserError.Code.NETWORK_ISOLATED.defaultMessage.endsWith("los cambios pendientes se conservan."))
    }

    @Test
    fun scopeExitAndSubtreeNeverNameADestination() = runBlocking {
        val fake = FakeSyncService(Scenario.SCOPE_EXIT, app)
        val d = fake.state.value.detached.single()
        assertEquals(
            "${items[2].title} salió de la selección en iPad. La copia de este dispositivo se conserva y ya no se sincroniza con iPad.",
            SyncStateText.scopeExit(d),
        )
        fake.perform(SyncServiceAction.DismissError(d.id))
        assertTrue(fake.state.value.detached.isEmpty())
        val (title, message) = SyncStateText.subtreeDeletion(items[0].title, 2)
        assertTrue(title, title.startsWith("¿Mover ") && title.endsWith("«${items[0].title}» a la Papelera?"))
        assertTrue(message.contains("30 días"))
    }

    @Test
    fun syncedFoldersFollowTheSelection() {
        val up = FakeSyncService(Scenario.UP_TO_DATE, app)
        val folder = FakeSyncService.uuid(10).value
        assertTrue(SyncServices.isSynced(folder, up))
        assertFalse(SyncServices.isSynced("not-a-uuid", up))
        assertFalse(SyncServices.isSynced(folder, FakeSyncService(Scenario.OFF, app)))
    }

    /** The Papelera header covers this device's own synchronized deletions too, so it never says «otros dispositivos». */
    @Test
    fun syncedTrashHeaderIsNeutral() {
        assertEquals("Eliminaciones sincronizadas", SyncStateText.SYNCED_TRASH_HEADER)
        assertFalse(SyncStateText.SYNCED_TRASH_HEADER.contains("otros dispositivos"))
    }

    @Test
    fun movingASyncedFolderExplainsTheSubtree() {
        val (title, message) = SyncStateText.subtreeDeletion("Universidad", 3)
        assertEquals("¿Mover la carpeta «Universidad» a la Papelera?", title)
        assertTrue(message.contains("3 libretas y sus subcarpetas"))
        assertTrue(message, message.contains("que la incluye en su selección. Cada uno la conserva"))
        val empty = SyncStateText.subtreeDeletion("Vacía", 0).second
        assertTrue(empty, empty.contains("también se mueve lo que contiene") && !empty.contains("subcarpetas"))
        assertEquals(
            "Esta carpeta se sincroniza: la eliminación llega a cada dispositivo que la incluye en su selección. Cada uno la conserva 30 días en la Papelera y se puede restaurar.",
            SyncStateText.subtreeSyncNote(),
        )
    }

    /** Fix round 3: «Aplicar decisión» confirms only a decision that took effect (Apple twin in SyncUITests). */
    @Test
    fun applyingADecisionConfirmsOnlyWhenItTookEffect() = runBlocking {
        val ready = FakeSyncService(Scenario.REVIEW_READY, app)
        val review = ready.state.value.reviews.single()
        assertEquals("Se conservaron las dos versiones.", resolveReview(ready, review, SyncReviewChoice.KEEP_BOTH))
        val stuckState = kotlinx.coroutines.flow.MutableStateFlow(FakeSyncService(Scenario.REVIEW_READY, app).state.value)
        val stuck = object : dev.mochila.sync.SyncService {
            override val state = stuckState
            override suspend fun perform(action: SyncServiceAction) = Unit
        }
        assertEquals(null, resolveReview(stuck, review, SyncReviewChoice.KEEP_LOCAL))
    }
}

