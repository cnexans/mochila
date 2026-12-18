package dev.mochila.sync

import kotlinx.coroutines.flow.StateFlow

// The facade the app UIs consume (owners: T7 Libreta UI, T8 Lienzo UI; the real implementation is each app's
// SyncController). Swift twin: Contracts/SyncService.swift, which documents every case. User-facing text is Spanish.

enum class SyncConsentState { OFF, ON, PERMISSION_DENIED }

/** A user-facing problem. [message] is the Spanish reason; [code] lets UI tests assert without matching text. */
data class SyncUserError(
    val id: WireUuid = WireUuid.random(),
    val code: Code,
    val peer: Sha256Hex? = null,
    val message: String = code.defaultMessage,
    /** The blocked document's title, for «Actualización necesaria» (UNSUPPORTED_TYPE); null otherwise. */
    val document: String? = null,
    /** What the document is waiting for, shown after «Pendiente · » («imagen v2»); null when unknown. */
    val pendingType: String? = null,
) {
    enum class Code(val defaultMessage: String) {
        PERMISSION_DENIED("Sin acceso a la red local. Permití la red local en Ajustes para sincronizar."),
        NETWORK_ISOLATED("No se encontró el dispositivo. Si la red no permite conexiones entre dispositivos, conectá ambos a otra red o al punto de acceso de uno de ellos; los cambios pendientes se conservan."),
        PEER_NOT_FOUND("No se encontró el dispositivo. Abrí la app en ambos y conectalos a la misma red."),
        NO_SPACE("Sin espacio. Reducí la selección o liberá espacio."),
        UNSUPPORTED_TYPE("Actualizá la app para sincronizar este documento. Ambas versiones siguen intactas."),
        INCOMPATIBLE_VERSION("Actualizá la app en ambos dispositivos para sincronizar."),
        ACCESS_REVOKED("Sin acceso a documentos. Las copias locales se conservan."),
        KEY_CHANGED("La identidad del dispositivo cambió. Olvidalo y vinculalo de nuevo."),
        PAIRING_EXPIRED("La vinculación venció. Volvé a empezar en ambos dispositivos."),
        CODE_MISMATCH("Los códigos no coinciden. No se compartió ningún archivo."),
        PAIRING_REJECTED("La vinculación se rechazó. No se compartió ningún archivo."),
        TRANSFER_FAILED("La sincronización se interrumpió. Los cambios pendientes se conservan."),
    }
}

/** One paired device as «Mis dispositivos» lists it. */
data class SyncDeviceSummary(
    val pin: Sha256Hex,
    val name: String,
    val platform: SyncPlatform,
    val status: Status,
    val lastContactMillis: Long?,
    val documents: Int,
    /**
     * The active grant's roots, both directions (`selected` true), for «Contenido sincronizado»: «Toda la biblioteca»,
     * a folder's title or «Selección individual». Empty without an active grant.
     */
    val scope: List<SyncSelectionItem> = emptyList(),
    /** What this device proposed and still waits to be approved on the peer («Confirmar en …»). */
    val proposed: List<SyncSelectionItem> = emptyList(),
    /** The documents of the active grant this device holds, each with whether it waits for the next encounter. */
    val synchronized: List<SyncDocumentLine> = emptyList(),
    /**
     * [Status.AwaitingApproval] because this device approved the peer's proposal after its round ended: nothing is
     * asked of either user, the next round applies it («Aprobado · se aplica al próximo encuentro con …»).
     */
    val approvedHere: Boolean = false,
) {
    val id get() = pin

    sealed interface Status {
        data object UpToDate : Status
        data class Syncing(val bytes: Long, val of: Long) : Status
        data class Pending(val documents: Int) : Status
        data object Unreachable : Status
        data object AwaitingApproval : Status
        data object NoSelection : Status
        data class Error(val error: SyncUserError) : Status
    }
}

/** The pairing flow («Mis dispositivos → Vincular dispositivo»). */
sealed interface SyncPairingState {
    data object Idle : SyncPairingState
    data class ShowingQr(val qrText: String, val expiresAtMillis: Long) : SyncPairingState
    data object Scanning : SyncPairingState
    data class Connecting(val peerName: String?) : SyncPairingState
    data class ComparingCode(val code: SyncSasCode, val peerName: String) : SyncPairingState
    /** The other device authenticated (QR); this screen approves or rejects it with ConfirmCode(true|false). */
    data class ApprovingPeer(val peerName: String, val platform: SyncPlatform) : SyncPairingState
    data class AwaitingPeer(val peerName: String) : SyncPairingState
    data class Paired(val device: SyncDeviceSummary) : SyncPairingState
    data class Failed(val error: SyncUserError) : SyncPairingState
}

data class SyncSelectionItem(
    val id: WireUuid,
    val kind: SyncRootKind,
    val title: String,
    val parent: WireUuid?,
    val bytes: Long,
    val selected: Boolean,
)

/** Space figures for one device, in decimal MB as disclosed. */
data class SyncCapacitySummary(
    val deviceName: String,
    val downloadMB: Long,
    val peakMB: Long,
    /** null until the device itself reports it (a peer's CAPACITY): never shown as a computed placeholder. */
    val freeMB: Long?,
    val ready: Boolean,
) {
    val deficitMB get() = freeMB?.let { maxOf(0, peakMB - it) } ?: 0
}

/** The selection for one pair being edited or approved. Starts with nothing selected. */
data class SyncProposalState(
    val peer: Sha256Hex,
    val peerName: String,
    val outgoing: List<SyncSelectionItem>,
    val incoming: List<SyncSelectionItem>,
    val local: SyncCapacitySummary?,
    val remote: SyncCapacitySummary?,
    val approvedLocally: Boolean,
    val approvedRemotely: Boolean,
    /**
     * Possible duplicates (PRD «Existing libraries»): a local and an offered document with the same kind and title but
     * no shared history. Shown before approving; kept separate unless the user links them.
     */
    val duplicates: List<SyncDuplicateCandidate> = emptyList(),
    /** The offered (remote) IDs of [duplicates] the user chose to link («Vincular»); linked when approved. */
    val linked: Set<WireUuid> = emptySet(),
) {
    val id get() = peer
    val canApprove get() = (local?.ready ?: false) && (remote?.ready ?: false)
}

/** One synchronized document on the pair's status page (ok, or [pending] changes not yet acknowledged by the peer). */
/**
 * [inReview]: an open «Revisar versiones» for this document and peer; it waits on the user's decision, not on the next
 * encounter, so it is not [pending] (fix round 2).
 */
data class SyncDocumentLine(val id: WireUuid, val title: String, val pending: Boolean, val inReview: Boolean = false)

/** «Revisar versiones». [waiting] shows «Esperando la otra versión». */
data class SyncReviewItem(
    val id: WireUuid,
    val doc: WireUuid,
    val title: String,
    val peerName: String,
    val waiting: Boolean,
    val localSummary: String,
    val remoteSummary: String,
    /** When each version was saved, for the previews; null when unknown. */
    val localEditedAtMillis: Long? = null,
    val remoteEditedAtMillis: Long? = null,
    /** The paired device the review concerns (names can repeat: two devices called «iPad»). */
    val peer: Sha256Hex? = null,
)

/** «Papelera». [deletedBy] is null when deleted on this device. */
data class SyncTrashItem(
    val doc: WireUuid,
    val title: String,
    val deletedBy: String?,
    val receivedAtMillis: Long,
    val expiresAtMillis: Long,
    val affected: Int,
) {
    val id get() = doc
}

/**
 * A scope exit: a document that left a pair's selection on the other device. The local copy stays, detached, and no
 * longer syncs with [peerName]; the destination is never named. Dismissed with [SyncServiceAction.DismissError].
 */
data class SyncDetachedItem(val id: WireUuid, val doc: WireUuid, val title: String, val peerName: String)

/** Everything the sync screens render. */
data class SyncServiceState(
    val consent: SyncConsentState = SyncConsentState.OFF,
    val paused: Boolean = false,
    val devices: List<SyncDeviceSummary> = emptyList(),
    val pairing: SyncPairingState = SyncPairingState.Idle,
    val proposals: List<SyncProposalState> = emptyList(),
    val reviews: List<SyncReviewItem> = emptyList(),
    val trash: List<SyncTrashItem> = emptyList(),
    val errors: List<SyncUserError> = emptyList(),
    /**
     * Documents referenced by local documents that this device does not keep because they are outside its selection,
     * mapped to the paired device that offers them («Fuera de la selección» · «Ampliar selección»; never fetched
     * silently).
     */
    val outOfSelection: Map<WireUuid, Sha256Hex> = emptyMap(),
    /** Scope exits to tell the user about («… salió de la selección»). */
    val detached: List<SyncDetachedItem> = emptyList(),
    /** Local folders, boards and documents inside some pair's approved selection: deleting one explains the subtree. */
    val synced: Set<WireUuid> = emptySet(),
    /**
     * Paired devices whose user chooses what this pair syncs: this device was the pairing initiator (it scanned the
     * QR, or dialed in code pairing) and waits for their proposal. The UI shows «Esperando a que <name> elija qué
     * sincronizar» instead of an editable selection, then the read-only approval when the proposal arrives.
     */
    val awaitingProposal: Set<Sha256Hex> = emptySet(),
)

/** Every user action. */
sealed interface SyncServiceAction {
    data class SetEnabled(val enabled: Boolean) : SyncServiceAction
    data class SetPaused(val paused: Boolean) : SyncServiceAction
    data class SyncNow(val peer: Sha256Hex?) : SyncServiceAction
    data class StartPairing(val method: SyncPairingMethod) : SyncServiceAction
    data class ConfirmCode(val matches: Boolean) : SyncServiceAction
    data object CancelPairing : SyncServiceAction
    data class ToggleSelection(val peer: Sha256Hex, val item: WireUuid, val incoming: Boolean) : SyncServiceAction
    data class ApproveSelection(val peer: Sha256Hex) : SyncServiceAction
    data class CancelSelection(val peer: Sha256Hex) : SyncServiceAction
    data class RevokeAll(val peer: Sha256Hex) : SyncServiceAction
    data class Forget(val peer: Sha256Hex) : SyncServiceAction
    data class ResolveReview(val id: WireUuid, val choice: SyncReviewChoice) : SyncServiceAction
    data class Restore(val doc: WireUuid) : SyncServiceAction
    /** Dismisses an error or a scope-exit notice ([SyncDetachedItem]) with that ID. */
    data class DismissError(val id: WireUuid) : SyncServiceAction
    /** «Editar» / «Ampliar selección»: open a draft prefilled with the pair's current selection. */
    data class EditSelection(val peer: Sha256Hex) : SyncServiceAction
    /** «Cancelar» during «Sincronizando…»: stop the running round; unsent changes stay pending. */
    data class CancelSync(val peer: Sha256Hex) : SyncServiceAction
    /** «Vincular» (true) or «Mantener separados» (false) for a possible duplicate in the pair's proposal. */
    data class SetDuplicateLink(val peer: Sha256Hex, val remote: WireUuid, val link: Boolean) : SyncServiceAction
}

/** The facade. [perform] returns after [state] reflects the action's immediate effect. */
interface SyncService {
    val state: StateFlow<SyncServiceState>
    suspend fun perform(action: SyncServiceAction)
}
