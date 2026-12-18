package dev.libreta.app.sync

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.QrCode
import androidx.compose.material.icons.outlined.WifiOff
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedCard
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDetachedItem
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncReviewChoice
import dev.mochila.sync.SyncReviewItem
import dev.mochila.sync.SyncService
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.SyncServiceState
import dev.mochila.sync.SyncTrashItem
import dev.mochila.sync.SyncUserError
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.ceil

/**
 * The strings of «Revisar versiones», the synchronized Papelera, «Actualización necesaria», the offline explanations,
 * scope exits and the subtree explanation (the Swift `SyncStateText` twin, same words; docs/2026/12-15-sincronizacion-local/ui).
 */
object SyncStateText {
    /**
     * Header of the synchronized deletions in the Papelera. Neutral: its rows include this device's own deletions
     * («Eliminado en este dispositivo»), so it must not say «en otros dispositivos». Apple shows no header.
     */
    const val SYNCED_TRASH_HEADER = "Eliminaciones sincronizadas"

    private val lienzo get() = SyncText.APP == "Lienzo"

    const val REVIEW_TITLE = "Revisar versiones"
    const val KEEP_BOTH = "Conservar ambas"
    const val LATER = "Más tarde"
    const val APPLY = "Aplicar decisión"
    const val WAITING = "Esperando la otra versión"
    const val WAITING_DETAIL = "Vas a poder decidir cuando ambas versiones estén guardadas en este dispositivo."
    const val DEFERRED = "Revisión pendiente. Los demás documentos siguen al día."
    const val THIS_DEVICE = "Este dispositivo"

    fun reviewIntro(r: SyncReviewItem) = "${r.title} · Ambas versiones están guardadas en este dispositivo. Podés decidir sin conexión."

    fun outcome(choice: SyncReviewChoice) =
        if (choice == SyncReviewChoice.KEEP_BOTH) "Se guardarán dos documentos independientes." else "La otra versión quedará archivada."

    fun resolved(choice: SyncReviewChoice, peerName: String) = when (choice) {
        SyncReviewChoice.KEEP_BOTH -> "Se conservaron las dos versiones."
        SyncReviewChoice.KEEP_LOCAL -> "Se aplicó la versión de este dispositivo. La otra quedó archivada."
        SyncReviewChoice.KEEP_REMOTE -> "Se aplicó la versión de $peerName. La otra quedó archivada."
    }

    /** «Hoy, 14:32», «Ayer, 09:05», «12 dic, 18:40». */
    fun editedAt(atMillis: Long?, nowMillis: Long, zone: ZoneId = ZoneId.systemDefault()): String {
        if (atMillis == null) return "Hora desconocida"
        val at = Instant.ofEpochMilli(atMillis).atZone(zone)
        val today: LocalDate = Instant.ofEpochMilli(nowMillis).atZone(zone).toLocalDate()
        val time = "%02d:%02d".format(at.hour, at.minute)
        return when (at.toLocalDate()) {
            today -> "Hoy, $time"
            today.minusDays(1) -> "Ayer, $time"
            else -> {
                val months = listOf("ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic")
                "${at.dayOfMonth} ${months[at.monthValue - 1]}, $time"
            }
        }
    }

    const val TRASH_RETENTION = "Las eliminaciones se conservan durante 30 días en cada dispositivo."
    const val TRASH_EMPTY = "No hay eliminaciones sincronizadas."

    /** «Quedan 29 días», «Queda 1 día», «Se elimina hoy». */
    fun remaining(expiresAtMillis: Long, nowMillis: Long): String {
        val days = ceil((expiresAtMillis - nowMillis).coerceAtLeast(0) / 86_400_000.0).toInt()
        return when (days) {
            0 -> "Se elimina hoy"
            1 -> "Queda 1 día"
            else -> "Quedan $days días"
        }
    }

    fun trashDetail(t: SyncTrashItem, nowMillis: Long) =
        (t.deletedBy?.let { "Eliminado en $it" } ?: "Eliminado en este dispositivo") + " · " + remaining(t.expiresAtMillis, nowMillis)

    fun restored(title: String) = "$title se restauró en la biblioteca."

    const val UPDATE_TITLE = "Actualización necesaria"
    const val RETRY = "Reintentar"

    fun updateIntro(peerName: String) = "$peerName todavía no reconoce un tipo de elemento de ${SyncText.APP}."
    fun pending(e: SyncUserError) = e.pendingType?.let { "Pendiente · $it" } ?: "Pendiente"
    fun stillNeedsUpdate(peerName: String) = "$peerName aún requiere una actualización."

    const val OFFLINE_SAVED = "Los cambios están guardados en este dispositivo."
    const val CONNECT_QR = "Conectar con código QR"
    const val QR_OFFER = "Si el otro dispositivo no aparece, conectalos directamente: mostrá un código QR y escanealo desde el otro."

    /** Why a paired device is not reachable: permission denial and network isolation are explained separately. */
    enum class Offline { PERMISSION_DENIED, NETWORK_ISOLATED, NOT_FOUND }

    fun offlineReason(state: SyncServiceState, peer: Sha256Hex): Offline = when {
        state.consent == SyncConsentState.PERMISSION_DENIED || state.errors.any { it.code == SyncUserError.Code.PERMISSION_DENIED } ->
            Offline.PERMISSION_DENIED
        state.errors.any { it.code == SyncUserError.Code.NETWORK_ISOLATED && (it.peer == null || it.peer == peer) } -> Offline.NETWORK_ISOLATED
        else -> Offline.NOT_FOUND
    }

    fun offlineExplanation(reason: Offline): String = when (reason) {
        Offline.PERMISSION_DENIED ->
            "${SyncText.APP} no tiene permiso para usar la red local en este dispositivo. Permití la red local para ${SyncText.APP} en Ajustes y volvé a abrir la app."
        Offline.NETWORK_ISOLATED ->
            "La red no permite conexiones entre dispositivos (pasa en algunas redes públicas o de invitados). Conectá ambos al punto de acceso de tu teléfono o a otra red. Los cambios pendientes se conservan."
        Offline.NOT_FOUND ->
            "Conectá ambos dispositivos a la misma red o al punto de acceso de tu teléfono. Permití el acceso a la red local y abrí ${SyncText.APP} en ambos. Los cambios pendientes se conservan."
    }

    fun stillUnreachable(peerName: String) = "No se encontró $peerName. Revisá si la red permite conexiones entre dispositivos. Los cambios pendientes se conservan."

    fun scopeExit(d: SyncDetachedItem) =
        "${d.title} salió de la selección en ${d.peerName}. La copia de este dispositivo se conserva y ya no se sincroniza con ${d.peerName}."

    /** Appended to an existing delete confirmation (Lienzo's board dialog) when the item is synchronized. */
    fun subtreeSyncNote(): String = if (lienzo) {
        "Este tablero y sus subtableros se sincronizan: la eliminación llega a cada dispositivo que los incluye en su selección. Cada uno los conserva 30 días en la Papelera y se pueden restaurar."
    } else {
        "Esta carpeta se sincroniza: la eliminación llega a cada dispositivo que la incluye en su selección. Cada uno la conserva 30 días en la Papelera y se puede restaurar."
    }

    /** The confirmation before deleting a synchronized folder (Libreta) or board (Lienzo) with its subtree. */
    fun subtreeDeletion(title: String, documents: Int): Pair<String, String> {
        val container = if (lienzo) "el tablero" else "la carpeta"
        // The pronouns agree with the container: «la carpeta … la incluye … la conserva», «el tablero … lo incluye».
        val pronoun = if (lienzo) "lo" else "la"
        val moved = if (lienzo) {
            when (documents) {
                0 -> "también se mueven sus tarjetas"
                1 -> "también se mueven sus tarjetas y 1 subtablero"
                else -> "también se mueven sus tarjetas y $documents subtableros"
            }
        } else {
            when (documents) {
                0 -> "también se mueve lo que contiene"
                1 -> "también se mueven 1 libreta y sus subcarpetas"
                else -> "también se mueven $documents libretas y sus subcarpetas"
            }
        }
        return "¿Mover $container «$title» a la Papelera?" to
            "Se sincroniza con tus dispositivos: $moved en cada dispositivo que $pronoun incluye en su selección. Cada uno $pronoun conserva 30 días en la Papelera y se puede restaurar."
    }
}

// MARK: Composables

/**
 * A state notice card («Sincronización completada.», a cancellation, a restore, a scope exit, an error). Its text is a
 * polite live region, so TalkBack reads it when it appears or changes without the user moving focus (as Apple's
 * NoticeView posts an announcement).
 */
@Composable
internal fun StateNotice(text: String, modifier: Modifier = Modifier, action: (@Composable () -> Unit)? = null) {
    Card(modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer)) {
        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(text, Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyMedium)
            action?.invoke()
        }
    }
}

/** Scope exits: «… salió de la selección en …» with «Cerrar». */
@Composable
internal fun DetachedNotices(items: List<SyncDetachedItem>, perform: (SyncServiceAction) -> Unit) {
    for (d in items) {
        StateNotice(SyncStateText.scopeExit(d), Modifier.testTag("sync.detached.${d.doc.value}")) {
            TextButton({ perform(SyncServiceAction.DismissError(d.id)) }, Modifier.testTag("sync.detached.dismiss")) { Text("Cerrar") }
        }
    }
}

/** «Revisar versiones»: two previews with device and time, «Conservar ambas», «Más tarde» and «Aplicar decisión». */
/**
 * «Aplicar decisión»: resolves the review and returns the notice to show, only when it took effect (the review left
 * the state); a failure shows as the controller's error instead (as «Restaurar» in the Papelera).
 */
internal suspend fun resolveReview(service: SyncService, r: SyncReviewItem, choice: SyncReviewChoice): String? {
    service.perform(SyncServiceAction.ResolveReview(r.id, choice))
    return if (service.state.value.reviews.none { it.id == r.id }) SyncStateText.resolved(choice, r.peerName) else null
}

@Composable
internal fun ReviewCard(r: SyncReviewItem, nowMillis: Long, onApply: (SyncReviewChoice) -> Unit) {
    var choice by remember(r.id) { mutableStateOf(SyncReviewChoice.KEEP_BOTH) }
    var notice by remember(r.id) { mutableStateOf<String?>(null) }
    Card(Modifier.fillMaxWidth().testTag("sync.review")) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(SyncStateText.REVIEW_TITLE, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium)
            Text(SyncStateText.reviewIntro(r), style = MaterialTheme.typography.bodyMedium)
            if (r.waiting) {
                Text("${SyncStateText.WAITING}. ${SyncStateText.WAITING_DETAIL}", Modifier.testTag("sync.review.waiting"), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Preview(SyncStateText.THIS_DEVICE, r.localSummary, SyncStateText.editedAt(r.localEditedAtMillis, nowMillis), choice == SyncReviewChoice.KEEP_LOCAL, !r.waiting, "sync.review.local", Modifier.weight(1f)) {
                    choice = SyncReviewChoice.KEEP_LOCAL
                }
                Preview(r.peerName, r.remoteSummary, SyncStateText.editedAt(r.remoteEditedAtMillis, nowMillis), choice == SyncReviewChoice.KEEP_REMOTE, !r.waiting, "sync.review.remote", Modifier.weight(1f)) {
                    choice = SyncReviewChoice.KEEP_REMOTE
                }
            }
            FilterChip(
                choice == SyncReviewChoice.KEEP_BOTH, { choice = SyncReviewChoice.KEEP_BOTH }, { Text(SyncStateText.KEEP_BOTH) },
                Modifier.testTag("sync.review.both"), enabled = !r.waiting,
            )
            Text(SyncStateText.outcome(choice), Modifier.testTag("sync.review.outcome"), color = MaterialTheme.colorScheme.onSurfaceVariant)
            notice?.let { StateNotice(it, Modifier.testTag("sync.review.notice")) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ notice = SyncStateText.DEFERRED }, Modifier.testTag("sync.review.later")) { Text(SyncStateText.LATER) }
                // The card leaves with the review: the caller resolves it and tells the outcome one level up (the
                // devices or device page) only once it took effect (resolveReview).
                Button({ onApply(choice) }, Modifier.testTag("sync.review.apply"), enabled = !r.waiting) {
                    Text(SyncStateText.APPLY)
                }
            }
        }
    }
}

@Composable
private fun Preview(device: String, summary: String, time: String, selected: Boolean, enabled: Boolean, tag: String, modifier: Modifier, onClick: () -> Unit) {
    OutlinedCard(
        modifier.clickable(enabled = enabled, onClick = onClick).testTag(tag)
            .semantics { this.selected = selected; contentDescription = "Versión de $device, $time. $summary" },
        border = BorderStroke(if (selected) 2.dp else 1.dp, if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant),
    ) {
        Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(summary, Modifier.heightIn(min = 48.dp), style = MaterialTheme.typography.bodySmall)
            Text(device, style = MaterialTheme.typography.labelLarge)
            Text(time, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/**
 * The synchronized deletions: retention line, «Quedan N días» and «Restaurar» with its notice. Libreta shows it in its
 * Papelera; Lienzo's Papelera is this section.
 */
@Composable
fun SyncTrashSection(service: SyncService, nowMillis: () -> Long = System::currentTimeMillis, showsEmpty: Boolean = false) {
    val state by service.state.collectAsState()
    val scope = rememberCoroutineScope()
    var notice by remember { mutableStateOf<String?>(null) }
    if (state.trash.isEmpty() && !showsEmpty && notice == null) return
    Column(Modifier.fillMaxWidth().testTag("sync.trash"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(SyncStateText.TRASH_RETENTION, Modifier.testTag("sync.trash.retention"), style = MaterialTheme.typography.bodySmall)
        notice?.let { StateNotice(it, Modifier.testTag("sync.trash.notice")) }
        if (state.trash.isEmpty() && showsEmpty) Text(SyncStateText.TRASH_EMPTY, color = MaterialTheme.colorScheme.onSurfaceVariant)
        for (t in state.trash) {
            ListItem(
                headlineContent = { Text(t.title) },
                supportingContent = { Text(SyncStateText.trashDetail(t, nowMillis())) },
                leadingContent = { Icon(Icons.Outlined.Delete, null) },
                trailingContent = {
                    TextButton({
                        scope.launch {
                            service.perform(SyncServiceAction.Restore(t.doc))
                            // Only a restore that took effect says so; a failure shows as an error (as on Apple).
                            if (service.state.value.trash.none { it.doc == t.doc }) notice = SyncStateText.restored(t.title)
                        }
                    }, Modifier.testTag("sync.restore")) {
                        Text("Restaurar")
                    }
                },
                modifier = Modifier.testTag("sync.trash.item"),
            )
        }
    }
}

/** «Actualización necesaria»: the blocked document, «Pendiente · imagen v2» and the reason. */
@Composable
internal fun UpdateNeeded(d: SyncDeviceSummary, e: SyncUserError) {
    Text(SyncStateText.updateIntro(d.name), style = MaterialTheme.typography.bodyMedium)
    e.document?.let { doc ->
        ListItem(
            headlineContent = { Text(doc) },
            supportingContent = { Text(SyncStateText.pending(e)) },
            leadingContent = { Icon(Icons.Outlined.Description, null) },
            modifier = Modifier.testTag("sync.pendingDocument"),
        )
    }
    StateNotice(e.message, Modifier.testTag("sync.updateNotice"))
}

/** «… está sin conexión»: what is saved, why (permission versus network isolation) and the direct QR offer. */
@Composable
internal fun Offline(state: SyncServiceState, d: SyncDeviceSummary, perform: (SyncServiceAction) -> Unit, onPair: () -> Unit) {
    val reason = SyncStateText.offlineReason(state, d.pin)
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.WifiOff, null)
        Spacer(Modifier.size(8.dp))
        Text(SyncStateText.OFFLINE_SAVED, style = MaterialTheme.typography.bodyMedium)
    }
    Text(SyncStateText.offlineExplanation(reason), Modifier.testTag("sync.offline.${reason.name}"), style = MaterialTheme.typography.bodyMedium)
    if (reason != SyncStateText.Offline.PERMISSION_DENIED) {
        Text(SyncStateText.QR_OFFER, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedButton({ perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr)); onPair() }, Modifier.testTag("sync.connectQr")) {
            Icon(Icons.Outlined.QrCode, null)
            Spacer(Modifier.size(8.dp))
            Text(SyncStateText.CONNECT_QR)
        }
    }
}
