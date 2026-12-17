package dev.libreta.app.sync

import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.automirrored.outlined.LibraryBooks
import androidx.compose.material.icons.outlined.PhoneAndroid
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.TabletMac
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncPairingMethod
import dev.mochila.sync.SyncPairingState
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncProposalState
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncSelectionItem
import dev.mochila.sync.SyncService
import dev.mochila.sync.SyncServiceAction
import dev.mochila.sync.SyncServiceState
import dev.mochila.sync.SyncUserError
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Where «Mis dispositivos» is: the list, one device, or pairing. */
sealed interface SyncRoute {
    data object Devices : SyncRoute
    data class Device(val pin: Sha256Hex) : SyncRoute
    data object Pair : SyncRoute
}

/**
 * «Mis dispositivos» (docs/2026/12-15-sincronizacion-local, PRD «First use», prototypes in ui/): consent, devices,
 * pairing by QR or code, the selection with space per device, status, pause, reviews, synced deletions and forget.
 * Renders a [SyncService] only: the app's SyncController in production, FakeSyncService in tests and previews.
 * Test tags are `sync.*`.
 */
@Composable
fun SyncContent(
    service: SyncService,
    route: SyncRoute,
    onNavigate: (SyncRoute) -> Unit,
    modifier: Modifier = Modifier,
    nowMillis: () -> Long = System::currentTimeMillis,
    scanner: @Composable (onText: (String) -> Unit, onCancel: () -> Unit) -> Unit = { _, onCancel -> ScannerUnavailable(onCancel) },
    decodeQr: (String) -> SyncPairingMethod? = { null },
) {
    val state by service.state.collectAsState()
    val scope = rememberCoroutineScope()
    val perform: (SyncServiceAction) -> Unit = { scope.launch { service.perform(it) } }
    Column(modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp).testTag("sync.content")) {
        Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().align(Alignment.CenterHorizontally), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Errors(state.errors, perform)
            DetachedNotices(state.detached, perform)
            when {
                state.consent == SyncConsentState.OFF -> Consent(state, perform)
                route is SyncRoute.Pair -> Pairing(state, perform, onNavigate, scanner, decodeQr)
                route is SyncRoute.Device -> {
                    val device = state.devices.firstOrNull { it.pin == route.pin }
                    if (device == null) Devices(service, state, perform, onNavigate, nowMillis) else Device(service, state, device, perform, onNavigate, nowMillis)
                }
                else -> Devices(service, state, perform, onNavigate, nowMillis)
            }
        }
    }
}

@Composable
private fun Errors(errors: List<SyncUserError>, perform: (SyncServiceAction) -> Unit) {
    for (e in errors) {
        Notice(e.message, Modifier.testTag("sync.error.${e.code.name}")) {
            TextButton({ perform(SyncServiceAction.DismissError(e.id)) }, Modifier.testTag("sync.error.dismiss")) { Text("Cerrar") }
        }
    }
}

@Composable
private fun Notice(text: String, modifier: Modifier = Modifier, action: (@Composable () -> Unit)? = null) {
    Card(modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.secondaryContainer)) {
        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(text, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            action?.invoke()
        }
    }
}

@Composable
private fun Title(text: String) {
    // A heading for TalkBack's heading navigation, as the Apple titles carry .isHeader.
    Text(text, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.testTag("sync.title").semantics { heading() })
}

@Composable
private fun Body(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

// MARK: Consent

@Composable
private fun Consent(state: SyncServiceState, perform: (SyncServiceAction) -> Unit) {
    Title(SyncText.TITLE)
    Body(SyncText.CONSENT_BODY)
    if (state.consent == SyncConsentState.PERMISSION_DENIED) {
        Notice(SyncUserError.Code.PERMISSION_DENIED.defaultMessage, Modifier.testTag("sync.permissionDenied"))
    }
    Button({ perform(SyncServiceAction.SetEnabled(true)) }, Modifier.testTag("sync.enable")) { Text(SyncText.ENABLE) }
}

// MARK: Devices

private fun platformIcon(p: SyncPlatform): ImageVector = when (p) {
    SyncPlatform.MAC -> Icons.Outlined.Computer
    SyncPlatform.IPAD -> Icons.Outlined.TabletMac
    else -> Icons.Outlined.PhoneAndroid
}

@Composable
private fun Devices(service: SyncService, state: SyncServiceState, perform: (SyncServiceAction) -> Unit, onNavigate: (SyncRoute) -> Unit, nowMillis: () -> Long) {
    var resolvedNotice by remember { mutableStateOf<String?>(null) }
    val now = nowMillis()
    Title(SyncText.TITLE)
    if (state.consent == SyncConsentState.PERMISSION_DENIED) {
        // Without the OS permission the devices and «Desactivar sincronización» stay reachable.
        Notice(SyncUserError.Code.PERMISSION_DENIED.defaultMessage, Modifier.testTag("sync.permissionDenied"))
    }
    resolvedNotice?.let { Notice(it, Modifier.testTag("sync.resolved")) }
    for (r in state.reviews) ReviewCard(r, now, perform) { resolvedNotice = it }
    if (state.devices.isEmpty()) Body(SyncText.NO_DEVICES)
    for (d in state.devices) {
        ListItem(
            headlineContent = { Text(d.name) },
            supportingContent = { Text(SyncText.status(d, state.paused) + "\n" + SyncText.lastContact(d, now)) },
            leadingContent = { Icon(platformIcon(d.platform), null) },
            modifier = Modifier.clickable { onNavigate(SyncRoute.Device(d.pin)) }.testTag("sync.device.${d.pin.value.take(8)}"),
        )
    }
    OutlinedButton({ onNavigate(SyncRoute.Pair) }, Modifier.testTag("sync.pair")) {
        Icon(Icons.Outlined.Add, null)
        Spacer(Modifier.size(8.dp))
        Text(if (state.devices.isEmpty()) SyncText.PAIR else "Vincular otro")
    }
    HorizontalDivider()
    AutoSyncRow(state.paused, perform)
    // Lienzo has no other Papelera: its section is always here. Libreta's Papelera also lists them.
    val ownTrash = SyncText.APP == "Lienzo"
    if (ownTrash || state.trash.isNotEmpty()) {
        Text("Papelera", style = MaterialTheme.typography.titleSmall)
        SyncTrashSection(service, nowMillis, showsEmpty = ownTrash)
    }
    TextButton({ perform(SyncServiceAction.SetEnabled(false)) }, Modifier.testTag("sync.disable")) { Text(SyncText.DISABLE) }
}

@Composable
private fun AutoSyncRow(paused: Boolean, perform: (SyncServiceAction) -> Unit) {
    ListItem(
        headlineContent = { Text("Sincronización automática") },
        supportingContent = { Text(if (paused) "En pausa" else "Con ambas apps abiertas") },
        leadingContent = { Icon(Icons.Outlined.Sync, null) },
        trailingContent = {
            TextButton({ perform(SyncServiceAction.SetPaused(!paused)) }, Modifier.testTag("sync.pause")) { Text(if (paused) "Reanudar" else "Pausar") }
        },
    )
}

// MARK: One device

@Composable
private fun Device(
    service: SyncService,
    state: SyncServiceState,
    d: SyncDeviceSummary,
    perform: (SyncServiceAction) -> Unit,
    onNavigate: (SyncRoute) -> Unit,
    nowMillis: () -> Long,
) {
    val now = nowMillis()
    val scope = rememberCoroutineScope()
    var confirm by remember { mutableStateOf<String?>(null) }
    var notice by remember(d.pin) { mutableStateOf<String?>(null) }
    var previous by remember(d.pin) { mutableStateOf(d.status) }
    LaunchedEffect(d.status) {
        SyncText.completion(previous, d.status)?.let { notice = it }
        previous = d.status
    }
    val proposal = state.proposals.firstOrNull { it.peer == d.pin }
    if (proposal != null) {
        // A peer's proposal replaces the device page: say who proposes what, as on Apple.
        if (proposal.approvedRemotely && !proposal.approvedLocally) {
            Notice(SyncText.proposalNotice(proposal), Modifier.testTag("sync.proposalNotice"))
        }
        Selection(proposal, d.scope.map { it.id }.toSet(), perform) { notice = it }
        return
    }
    Title(SyncText.headline(d, state.paused))
    val status = d.status
    when (status) {
        is SyncDeviceSummary.Status.Syncing -> {
            Body("Mantené ambas apps abiertas.")
            LinearProgressIndicator(
                progress = { SyncText.percent(status.bytes, status.of) / 100f },
                modifier = Modifier.fillMaxWidth().testTag("sync.progress"),
            )
            Text("${SyncText.percent(status.bytes, status.of)} %", style = MaterialTheme.typography.bodySmall)
        }
        SyncDeviceSummary.Status.Unreachable -> Offline(state, d, perform) { onNavigate(SyncRoute.Pair) }
        is SyncDeviceSummary.Status.Error ->
            if (status.error.code == SyncUserError.Code.UNSUPPORTED_TYPE) UpdateNeeded(d, status.error)
            else Notice(status.error.message, Modifier.testTag("sync.deviceError"))
        SyncDeviceSummary.Status.NoSelection -> Body("Elegí contenido para empezar.")
        else -> Body(SyncText.lastContact(d, now))
    }
    val syncing = status is SyncDeviceSummary.Status.Syncing
    // While the offer waits, name what was offered (prototype: the selected items), not «Sin acceso».
    val offered = d.scope.isEmpty() && d.proposed.isNotEmpty()
    ListItem(
        headlineContent = { Text("Contenido sincronizado") },
        supportingContent = { Text(if (offered) "${SyncText.scopeName(d.proposed)} · esperando aprobación" else SyncText.scopeName(d.scope)) },
        leadingContent = { Icon(Icons.Outlined.Folder, null) },
        trailingContent = {
            // «Editar» reopens the selection prefilled with the pair's grant (expand or narrow it later).
            if (!syncing) TextButton({ perform(SyncServiceAction.EditSelection(d.pin)) }, Modifier.testTag("sync.edit")) { Text("Editar") }
        },
        modifier = Modifier.testTag("sync.scope"),
    )
    if (offered) {
        for (item in d.proposed) ListItem(
            headlineContent = { Text(item.title) },
            supportingContent = { Text("Esperando aprobación") },
            leadingContent = { Icon(if (item.kind == SyncRootKind.DOCUMENT) Icons.Outlined.Description else Icons.Outlined.Folder, null) },
        )
    } else {
        for (line in d.synchronized) {
            val waiting = line.pending || syncing
            ListItem(
                headlineContent = { Text(line.title) },
                supportingContent = { Text(if (waiting) "Cambios pendientes" else "Al día") },
                leadingContent = { Icon(Icons.Outlined.Description, null) },
                trailingContent = { Icon(if (waiting) Icons.Outlined.Sync else Icons.Outlined.CheckCircle, null) },
                modifier = Modifier.testTag("sync.document"),
            )
        }
    }
    if (status !is SyncDeviceSummary.Status.Syncing) AutoSyncRow(state.paused, perform)
    // Matched by pin: two devices can share a name.
    for (r in state.reviews.filter { r -> r.peer?.let { it == d.pin } ?: (r.peerName == d.name) }) ReviewCard(r, now, perform) { notice = it }
    SyncTrashSection(service, nowMillis)
    notice?.let { Notice(it, Modifier.testTag("sync.notice")) }
    val retry = status is SyncDeviceSummary.Status.Unreachable ||
        (status is SyncDeviceSummary.Status.Error && status.error.code == SyncUserError.Code.UNSUPPORTED_TYPE)
    if (retry) {
        OutlinedButton({
            scope.launch {
                service.perform(SyncServiceAction.SyncNow(d.pin))
                val after = service.state.value.devices.firstOrNull { it.pin == d.pin }?.status
                notice = when {
                    after is SyncDeviceSummary.Status.Unreachable -> SyncStateText.stillUnreachable(d.name)
                    after is SyncDeviceSummary.Status.Error && after.error.code == SyncUserError.Code.UNSUPPORTED_TYPE -> SyncStateText.stillNeedsUpdate(d.name)
                    else -> null
                }
            }
        }, Modifier.testTag("sync.retry")) { Text(SyncStateText.RETRY) }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (syncing) {
            OutlinedButton({
                perform(SyncServiceAction.CancelSync(d.pin))
                notice = "Transferencia cancelada. Cambios pendientes para el próximo intento."
            }, Modifier.testTag("sync.cancelSync")) { Text("Cancelar") }
        } else {
            OutlinedButton({ confirm = "forget" }, Modifier.testTag("sync.forget")) { Text("Olvidar dispositivo") }
            val granted = d.documents > 0 || d.scope.isNotEmpty()
            if (granted) OutlinedButton({ confirm = "revoke" }, Modifier.testTag("sync.revoke")) { Text("Quitar acceso") }
            if (!granted && d.proposed.isNotEmpty()) {
                // The offer waits on the other device; «Editar» above changes it.
            } else if (!granted) {
                // Nothing selected: the primary action chooses content (prototype), not an empty round.
                Button({ perform(SyncServiceAction.EditSelection(d.pin)) }, Modifier.testTag("sync.choose")) { Text("Elegir contenido") }
            } else {
                Button({
                    perform(SyncServiceAction.SyncNow(d.pin))
                    notice = if (state.paused) "Sincronización manual con ${d.name}. La pausa sigue activa." else null
                }, Modifier.testTag("sync.now")) { Text("Sincronizar ahora") }
            }
        }
    }
    when (confirm) {
        "forget" -> Confirm(
            "¿Olvidar ${d.name}?", "Se revocará el acceso. Las copias locales seguirán disponibles.", "Olvidar",
            onDismiss = { confirm = null },
        ) { confirm = null; perform(SyncServiceAction.Forget(d.pin)); onNavigate(SyncRoute.Devices) }
        "revoke" -> Confirm(
            "¿Quitar el acceso de ${d.name}?", "Dejan de sincronizarse. Las copias locales se conservan en ambos dispositivos.", "Quitar acceso",
            onDismiss = { confirm = null },
        ) { confirm = null; perform(SyncServiceAction.RevokeAll(d.pin)) }
    }
}

@Composable
private fun Confirm(title: String, text: String, button: String, destructive: Boolean = true, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(text) },
        confirmButton = {
            TextButton(onConfirm, Modifier.testTag("sync.confirm")) {
                Text(button, color = if (destructive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary)
            }
        },
        dismissButton = { TextButton(onDismiss, Modifier.testTag("sync.cancelDialog")) { Text("Cancelar") } },
    )
}

// MARK: Selection

@Composable
private fun Selection(p: SyncProposalState, granted: Set<dev.mochila.sync.WireUuid>, perform: (SyncServiceAction) -> Unit, onNotice: (String) -> Unit) {
    Title("Qué sincronizar")
    Body("Ambos dispositivos podrán editar, restaurar y eliminar lo seleccionado. Quitar el acceso conserva las copias locales.")
    if (p.incoming.isNotEmpty()) {
        Text("Desde ${p.peerName}", style = MaterialTheme.typography.titleSmall)
        SelectionItems(p, p.incoming, incoming = true, perform)
    }
    if (p.outgoing.isNotEmpty()) {
        Text("Desde este dispositivo", style = MaterialTheme.typography.titleSmall)
        SelectionItems(p, p.outgoing, incoming = false, perform)
    }
    if (p.duplicates.isNotEmpty()) Duplicates(p, perform)
    Card(Modifier.fillMaxWidth().testTag("sync.capacity")) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            for (c in listOfNotNull(p.local, p.remote)) {
                Text(SyncText.capacity(c), style = MaterialTheme.typography.bodyMedium)
                SyncText.deficit(c)?.let {
                    Text(it, color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold, modifier = Modifier.testTag("sync.deficit"))
                }
            }
            if (p.local == null || p.remote == null) Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                Spacer(Modifier.size(8.dp))
                Text("Calculando espacio…", style = MaterialTheme.typography.bodySmall)
            }
            Text(SyncText.TEMPORARY, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (SyncText.waitingRemote(p)) Notice("Esperando que ${p.peerName} apruebe la selección.", Modifier.testTag("sync.waitingRemote"))
    var reviewing by remember(p.peer) { mutableStateOf(false) }
    val empty = SyncText.selectedCount(p) == 0
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedButton({ perform(SyncServiceAction.CancelSelection(p.peer)) }, Modifier.testTag("sync.selection.cancel")) { Text("Cancelar") }
        Button(
            // «Revisar acceso» shows the exact scope before approving anything beyond the grant (or a peer's
            // proposal); a narrowing takes effect at once (prototype save()); an empty selection saves (revokes)
            // directly and says what that keeps.
            {
                when {
                    empty -> { perform(SyncServiceAction.ApproveSelection(p.peer)); onNotice(SyncText.EMPTY_SCOPE) }
                    SyncText.needsReview(p, granted) -> reviewing = true
                    else -> perform(SyncServiceAction.ApproveSelection(p.peer))
                }
            },
            Modifier.testTag("sync.approve"),
            enabled = (empty || p.canApprove) && !p.approvedLocally,
        ) { Text(SyncText.approveLabel(p)) }
    }
    if (reviewing) {
        Confirm(
            "Confirmar en ${p.peerName}", SyncText.confirmScope(p), "Aprobar", destructive = false,
            onDismiss = { reviewing = false },
        ) { reviewing = false; perform(SyncServiceAction.ApproveSelection(p.peer)) }
    }
}

/** PRD «Existing libraries»: look-alikes are previewed before approving and stay separate unless linked. */
@Composable
private fun Duplicates(p: SyncProposalState, perform: (SyncServiceAction) -> Unit) {
    Text(SyncText.DUPLICATES_TITLE, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall)
    Body(SyncText.DUPLICATES_INTRO)
    for (c in p.duplicates) {
        val linked = c.remote in p.linked
        Column(Modifier.fillMaxWidth().testTag("sync.duplicate.${c.remote.value}")) {
            Text(SyncText.duplicate(c, p.peerName))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(!linked, { perform(SyncServiceAction.SetDuplicateLink(p.peer, c.remote, false)) }, { Text(SyncText.KEEP_SEPARATE) },
                    Modifier.testTag("sync.duplicate.separate"))
                FilterChip(linked, { perform(SyncServiceAction.SetDuplicateLink(p.peer, c.remote, true)) }, { Text(SyncText.LINK) },
                    Modifier.testTag("sync.duplicate.link"))
            }
            Text(SyncText.duplicateOutcome(linked), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun SelectionItems(p: SyncProposalState, items: List<SyncSelectionItem>, incoming: Boolean, perform: (SyncServiceAction) -> Unit) {
    val depths = remember(items) { SyncText.depths(items) }
    if (incoming && items.none { it.kind == SyncRootKind.LIBRARY } && items.size > 1) {
        // Selects every item offered now; only a library root covers future content (as on Apple).
        val all = items.all { it.selected }
        Row(
            Modifier.fillMaxWidth().toggleable(all, role = Role.Checkbox) {
                for (i in items) if (i.selected == all) perform(SyncServiceAction.ToggleSelection(p.peer, i.id, incoming))
            }.testTag("sync.selectAll"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Checkbox(all, null)
            Icon(Icons.AutoMirrored.Outlined.LibraryBooks, null)
            Spacer(Modifier.size(8.dp))
            Column {
                Text("Seleccionar todo")
                Text("Todo lo que ofrece ahora ${p.peerName}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    for (item in items) {
        val tag = "sync.item.${if (incoming) "in" else "out"}.${item.title}"
        // One focusable checkbox per row for TalkBack: the row toggles, the checkbox only draws the state.
        Row(
            Modifier.fillMaxWidth().padding(start = (24 * (depths[item.id] ?: 0)).dp)
                .toggleable(item.selected, role = Role.Checkbox) { perform(SyncServiceAction.ToggleSelection(p.peer, item.id, incoming)) }
                .testTag(tag),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Checkbox(item.selected, null)
            Icon(
                when (item.kind) {
                    SyncRootKind.LIBRARY -> Icons.AutoMirrored.Outlined.LibraryBooks
                    SyncRootKind.FOLDER -> Icons.Outlined.Folder
                    SyncRootKind.DOCUMENT -> Icons.Outlined.Description
                },
                null,
            )
            Spacer(Modifier.size(8.dp))
            Column {
                Text(SyncText.itemTitle(item))
                Text(SyncText.itemDetail(item), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

// MARK: Pairing

/** Shows «Sin cámara: comparar un código numérico». Off in the product until the SAS review is signed off. */
val LocalSyncCodePairing = staticCompositionLocalOf { false }

private fun platformName(p: SyncPlatform) = when (p) {
    SyncPlatform.MAC -> "Mac"
    SyncPlatform.IPAD -> "iPad"
    SyncPlatform.IPHONE -> "iPhone"
    SyncPlatform.ANDROID -> "Android"
    SyncPlatform.OTHER -> "otro dispositivo"
}

@Composable
private fun Pairing(
    state: SyncServiceState,
    perform: (SyncServiceAction) -> Unit,
    onNavigate: (SyncRoute) -> Unit,
    scanner: @Composable (onText: (String) -> Unit, onCancel: () -> Unit) -> Unit,
    decodeQr: (String) -> SyncPairingMethod?,
) {
    var scanning by remember { mutableStateOf(false) }
    var scanError by remember { mutableStateOf<String?>(null) }
    Title(SyncText.PAIR)
    val cancel = { scanning = false; perform(SyncServiceAction.CancelPairing) }
    when (val p = state.pairing) {
        SyncPairingState.Idle, SyncPairingState.Scanning -> if (scanning || p == SyncPairingState.Scanning) {
            Body("Apuntá la cámara al código QR del otro dispositivo.")
            scanner({ text ->
                val method = decodeQr(text)
                if (method == null) scanError = "Ese código no es para vincular ${SyncText.APP}." else { scanning = false; scanError = null; perform(SyncServiceAction.StartPairing(method)) }
            }, { scanning = false })
            scanError?.let { Notice(it, Modifier.testTag("sync.scanError")) }
        } else {
            Body(SyncText.PAIR_BODY)
            Button({ perform(SyncServiceAction.StartPairing(SyncPairingMethod.ShowQr)) }, Modifier.fillMaxWidth().testTag("sync.pair.showQr")) { Text("Mostrar código QR") }
            OutlinedButton({ scanning = true }, Modifier.fillMaxWidth().testTag("sync.pair.scan")) { Text("Escanear código") }
            // Code (SAS) pairing stays hidden until its security review is signed off (REVIEW.md «Code pairing
            // gate»), as on Apple. UI tests of the comparison screen turn it on through LocalSyncCodePairing.
            if (LocalSyncCodePairing.current) {
                TextButton({ perform(SyncServiceAction.StartPairing(SyncPairingMethod.Code)) }, Modifier.fillMaxWidth().testTag("sync.pair.code")) {
                    Text("Sin cámara: comparar un código numérico")
                }
            }
        }
        is SyncPairingState.ShowingQr -> {
            Body("Escaneá este código con ${SyncText.APP} en el otro dispositivo.")
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { QrImage(p.qrText, Modifier.size(240.dp).testTag("sync.qr")) }
            var nowMs by remember(p.expiresAtMillis) { mutableStateOf(System.currentTimeMillis()) }
            LaunchedEffect(p.expiresAtMillis) {
                while (nowMs < p.expiresAtMillis) { delay(1_000); nowMs = System.currentTimeMillis() }
            }
            Text(SyncText.expiry(p.expiresAtMillis - nowMs), Modifier.testTag("sync.qr.expiry"), style = MaterialTheme.typography.bodySmall)
            OutlinedButton(cancel, Modifier.testTag("sync.pair.cancel")) { Text("Cancelar") }
        }
        is SyncPairingState.Connecting -> {
            Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Spacer(Modifier.size(12.dp))
                Body(p.peerName?.let { "Conectando con $it…" } ?: "Conectando…")
            }
            OutlinedButton(cancel, Modifier.testTag("sync.pair.cancel")) { Text("Cancelar") }
        }
        is SyncPairingState.ComparingCode -> {
            Body("Comprobá que ${p.peerName} muestre el mismo código.")
            Text("Código de verificación", style = MaterialTheme.typography.labelLarge)
            Text(
                p.code.toString(), Modifier.testTag("sync.sas"),
                style = MaterialTheme.typography.displaySmall.copy(fontFamily = FontFamily.Monospace, letterSpacing = 4.sp),
            )
            Body("Vincular no comparte archivos. Elegí el contenido en el siguiente paso.")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ perform(SyncServiceAction.ConfirmCode(false)) }, Modifier.testTag("sync.sas.reject")) { Text("No coinciden") }
                Button({ perform(SyncServiceAction.ConfirmCode(true)) }, Modifier.testTag("sync.sas.accept")) { Text("Los códigos coinciden") }
            }
        }
        is SyncPairingState.ApprovingPeer -> {
            // Each screen approves the other device before it is trusted (RFC «Connection lifecycle» 3).
            Body("${p.peerName} (${platformName(p.platform)}) quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante.", Modifier.testTag("sync.approvingPeer"))
            Body("Vincular no comparte archivos. Elegí el contenido en el siguiente paso.")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ perform(SyncServiceAction.ConfirmCode(false)) }, Modifier.testTag("sync.pair.reject")) { Text("Rechazar") }
                Button({ perform(SyncServiceAction.ConfirmCode(true)) }, Modifier.testTag("sync.pair.accept")) { Text("Vincular") }
            }
        }
        is SyncPairingState.AwaitingPeer -> {
            Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Spacer(Modifier.size(12.dp))
                Body("Aprobá la vinculación en ${p.peerName}.", Modifier.testTag("sync.awaitingPeer"))
            }
            OutlinedButton(cancel, Modifier.testTag("sync.pair.cancel")) { Text("Cancelar") }
        }
        is SyncPairingState.Paired -> {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.CheckCircle, null, tint = MaterialTheme.colorScheme.primary)
                Spacer(Modifier.size(8.dp))
                Body("${p.device.name} vinculado. Elegí qué sincronizar.", Modifier.testTag("sync.paired"))
            }
            // Straight to «Qué sincronizar», which starts empty (prototype and Apple), not the device page.
            Button({
                perform(SyncServiceAction.CancelPairing)
                perform(SyncServiceAction.EditSelection(p.device.pin))
                onNavigate(SyncRoute.Device(p.device.pin))
            }, Modifier.testTag("sync.chooseContent")) {
                Text("Elegir contenido")
            }
        }
        is SyncPairingState.Failed -> {
            Notice(p.error.message, Modifier.testTag("sync.pair.failed"))
            Button(cancel, Modifier.testTag("sync.pair.restart")) { Text("Volver a empezar") }
        }
    }
}

@Composable
internal fun ScannerUnavailable(onCancel: () -> Unit) {
    Notice(SyncText.scannerUnavailable(LocalSyncCodePairing.current), Modifier.testTag("sync.scannerUnavailable"))
    OutlinedButton(onCancel) { Text("Volver") }
}
