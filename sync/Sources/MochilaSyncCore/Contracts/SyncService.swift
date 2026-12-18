import Foundation
import Observation

// The facade the app UIs consume (owners: T7 Libreta UI, T8 Lienzo UI; the real implementation is each app's
// SyncController). UI work starts against `FakeSyncService` and its named scenarios. Kotlin twin: android/core/.../SyncService.kt.
// All user-facing text is Spanish (PRD); identifiers stay English.

/// Local-network consent as the UI shows it.
public enum SyncConsentState: String, CaseIterable, Sendable {
    /// The user has not enabled sync in this app (default). Sync is silent.
    case off
    /// Enabled; the OS permission is granted or not yet asked.
    case on
    /// Enabled, but the OS denied local network access.
    case permissionDenied
}

/// A user-facing problem. `message` is the Spanish reason; `code` lets UI tests assert without matching text.
public struct SyncUserError: Equatable, Hashable, Sendable, Identifiable {
    public enum Code: String, CaseIterable, Sendable {
        case permissionDenied
        case networkIsolated
        case peerNotFound
        case noSpace
        case unsupportedType
        case incompatibleVersion
        case accessRevoked
        case keyChanged
        case pairingExpired
        case codeMismatch
        case pairingRejected
        case transferFailed
    }

    public var id: WireUUID
    public var code: Code
    /// The device the problem concerns, if any.
    public var peer: SHA256Hex?
    public var message: String
    /// The blocked document's title, for «Actualización necesaria» (`unsupportedType`); nil otherwise.
    public var document: String?
    /// What the document is waiting for, as shown after «Pendiente · » («imagen v2»); nil when unknown.
    public var pendingType: String?

    public init(id: WireUUID = .random(), code: Code, peer: SHA256Hex? = nil, message: String? = nil,
                document: String? = nil, pendingType: String? = nil) {
        self.id = id
        self.code = code
        self.peer = peer
        self.message = message ?? code.defaultMessage
        self.document = document
        self.pendingType = pendingType
    }
}

extension SyncUserError.Code {
    /// Default Spanish reasons, from the prototypes in docs/2026/12-15-sincronizacion-local/ui.
    public var defaultMessage: String {
        switch self {
        case .permissionDenied: "Sin acceso a la red local. Permití la red local en Ajustes para sincronizar."
        case .networkIsolated: "No se encontró el dispositivo. Si la red no permite conexiones entre dispositivos, conectá ambos a otra red o al punto de acceso de uno de ellos; los cambios pendientes se conservan."
        case .peerNotFound: "No se encontró el dispositivo. Abrí la app en ambos y conectalos a la misma red."
        case .noSpace: "Sin espacio. Reducí la selección o liberá espacio."
        case .unsupportedType: "Actualizá la app para sincronizar este documento. Ambas versiones siguen intactas."
        case .incompatibleVersion: "Actualizá la app en ambos dispositivos para sincronizar."
        case .accessRevoked: "Sin acceso a documentos. Las copias locales se conservan."
        case .keyChanged: "La identidad del dispositivo cambió. Olvidalo y vinculalo de nuevo."
        case .pairingExpired: "La vinculación venció. Volvé a empezar en ambos dispositivos."
        case .codeMismatch: "Los códigos no coinciden. No se compartió ningún archivo."
        case .pairingRejected: "La vinculación se rechazó. No se compartió ningún archivo."
        case .transferFailed: "La sincronización se interrumpió. Los cambios pendientes se conservan."
        }
    }
}

/// One paired device as «Mis dispositivos» lists it. Each device keeps its own last contact (PRD «First use» 4).
public struct SyncDeviceSummary: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable {
        /// «Al día con <name>» at `lastContact`.
        case upToDate
        /// «Sincronizando…» with transferred and total bytes.
        case syncing(bytes: Int, of: Int)
        /// Changes waiting for the next encounter.
        case pending(documents: Int)
        /// Not seen on this network; shows the last contact.
        case unreachable
        /// A selection proposal is waiting for one or both approvals.
        case awaitingApproval
        /// Paired, nothing selected yet.
        case noSelection
        case error(SyncUserError)
    }

    public var id: SHA256Hex { pin }
    public var pin: SHA256Hex
    public var name: String
    public var platform: SyncPlatform
    public var status: Status
    public var lastContact: Date?
    /// Documents this pair exchanges (effective scope size).
    public var documents: Int
    /// The active grant's roots, both directions (`selected` true), for «Contenido sincronizado»: «Toda la
    /// biblioteca», a folder's title or «Selección individual». Empty without an active grant.
    public var scope: [SyncSelectionItem]
    /// What this device proposed and still waits to be approved on the peer («Confirmar en …»).
    public var proposed: [SyncSelectionItem]
    /// The documents of the active grant this device holds, each with whether it waits for the next encounter.
    public var synchronized: [SyncDocumentLine]
    /// `.awaitingApproval` because this device approved the peer's proposal after its round ended: nothing is asked
    /// of either user, the next round applies it («Aprobado · se aplica al próximo encuentro con …»).
    public var approvedHere: Bool

    public init(pin: SHA256Hex, name: String, platform: SyncPlatform, status: Status, lastContact: Date?,
                documents: Int, scope: [SyncSelectionItem] = [], proposed: [SyncSelectionItem] = [],
                synchronized: [SyncDocumentLine] = [], approvedHere: Bool = false) {
        self.pin = pin
        self.name = name
        self.platform = platform
        self.status = status
        self.lastContact = lastContact
        self.documents = documents
        self.scope = scope
        self.proposed = proposed
        self.synchronized = synchronized
        self.approvedHere = approvedHere
    }
}

/// One synchronized document on the pair's status page (ok or still syncing).
public struct SyncDocumentLine: Equatable, Sendable, Identifiable {
    public var id: WireUUID
    public var title: String
    /// Changes not yet acknowledged by the peer.
    public var pending: Bool
    /// An open «Revisar versiones» for this document and peer: it waits on the user's decision, not on the next
    /// encounter, so it is not pending (fix round 2).
    public var inReview: Bool

    public init(id: WireUUID, title: String, pending: Bool, inReview: Bool = false) {
        self.id = id
        self.title = title
        self.pending = pending
        self.inReview = inReview
    }
}

/// The pairing flow («Mis dispositivos → Vincular dispositivo»).
public enum SyncPairingState: Equatable, Sendable {
    case idle
    /// Showing the QR (and listening) until `expiresAt`. `qrText` is what the code encodes.
    case showingQR(qrText: String, expiresAt: Date)
    /// Waiting for a scan (camera) or a nearby device offering a code.
    case scanning
    case connecting(peerName: String?)
    /// Both screens show `code`; the user confirms or rejects.
    case comparingCode(code: SyncSASCode, peerName: String)
    /// The other device authenticated (QR); this screen asks its user to approve or reject it with
    /// `.confirmCode(true|false)` (RFC «Connection lifecycle» 3). Nothing is trusted before both screens approve.
    case approvingPeer(peerName: String, platform: SyncPlatform)
    /// This side confirmed; waiting for the other screen.
    case awaitingPeer(peerName: String)
    case paired(SyncDeviceSummary)
    case failed(SyncUserError)
}

/// A selectable item in a proposal, local or remote.
public struct SyncSelectionItem: Equatable, Sendable, Identifiable {
    public var id: WireUUID
    public var kind: SyncRootKind
    public var title: String
    /// Parent in the tree view, nil at top level.
    public var parent: WireUUID?
    public var bytes: Int
    public var selected: Bool

    public init(id: WireUUID, kind: SyncRootKind, title: String, parent: WireUUID?, bytes: Int, selected: Bool) {
        self.id = id
        self.kind = kind
        self.title = title
        self.parent = parent
        self.bytes = bytes
        self.selected = selected
    }
}

/// Space figures for one device, in decimal MB as disclosed (PRD «Before the first transfer»).
public struct SyncCapacitySummary: Equatable, Sendable {
    public var deviceName: String
    public var downloadMB: Int
    public var peakMB: Int
    /// nil until the device itself reports it (a peer's CAPACITY): never shown as a computed placeholder.
    public var freeMB: Int?
    public var ready: Bool

    public init(deviceName: String, downloadMB: Int, peakMB: Int, freeMB: Int?, ready: Bool) {
        self.deviceName = deviceName
        self.downloadMB = downloadMB
        self.peakMB = peakMB
        self.freeMB = freeMB
        self.ready = ready
    }

    /// «Faltan N MB» when not ready.
    public var deficitMB: Int { freeMB.map { max(0, peakMB - $0) } ?? 0 }
}

/// The selection for one pair being edited or approved. Starts with nothing selected.
public struct SyncProposalState: Equatable, Sendable, Identifiable {
    public var id: SHA256Hex { peer }
    public var peer: SHA256Hex
    public var peerName: String
    /// Items this device offers.
    public var outgoing: [SyncSelectionItem]
    /// Items the peer offers.
    public var incoming: [SyncSelectionItem]
    public var local: SyncCapacitySummary?
    public var remote: SyncCapacitySummary?
    public var approvedLocally: Bool
    public var approvedRemotely: Bool
    /// Possible duplicates (PRD «Existing libraries»): a local and an offered document with the same kind and title
    /// but no shared history. Shown before approving; kept separate unless the user links them.
    public var duplicates: [SyncDuplicateCandidate]
    /// The offered (remote) IDs of `duplicates` the user chose to link («Vincular»); linked when the proposal is
    /// approved, so the next round opens «Revisar versiones» instead of keeping two copies.
    public var linked: Set<WireUUID>

    public init(peer: SHA256Hex, peerName: String, outgoing: [SyncSelectionItem], incoming: [SyncSelectionItem],
                local: SyncCapacitySummary?, remote: SyncCapacitySummary?, approvedLocally: Bool,
                approvedRemotely: Bool, duplicates: [SyncDuplicateCandidate] = [], linked: Set<WireUUID> = []) {
        self.duplicates = duplicates
        self.linked = linked
        self.peer = peer
        self.peerName = peerName
        self.outgoing = outgoing
        self.incoming = incoming
        self.local = local
        self.remote = remote
        self.approvedLocally = approvedLocally
        self.approvedRemotely = approvedRemotely
    }

    /// Approval is possible only when both devices have room.
    public var canApprove: Bool { (local?.ready ?? false) && (remote?.ready ?? false) }
}

/// «Revisar versiones».
public struct SyncReviewItem: Equatable, Sendable, Identifiable {
    public var id: WireUUID
    public var doc: WireUUID
    public var title: String
    public var peerName: String
    /// The paired device the review concerns (names can repeat: two devices called «iPad»).
    public var peer: SHA256Hex?
    /// «Esperando la otra versión»: resolution disabled until both inputs are durable.
    public var waiting: Bool
    public var localSummary: String
    public var remoteSummary: String
    /// When each version was saved, for the previews («Hoy, 14:32»); nil when unknown.
    public var localEditedAt: Date?
    public var remoteEditedAt: Date?

    public init(id: WireUUID, doc: WireUUID, title: String, peerName: String, waiting: Bool, localSummary: String,
                remoteSummary: String, localEditedAt: Date? = nil, remoteEditedAt: Date? = nil, peer: SHA256Hex? = nil) {
        self.id = id
        self.peer = peer
        self.doc = doc
        self.title = title
        self.peerName = peerName
        self.waiting = waiting
        self.localSummary = localSummary
        self.remoteSummary = remoteSummary
        self.localEditedAt = localEditedAt
        self.remoteEditedAt = remoteEditedAt
    }
}

/// «Papelera»: synchronized deletions, recoverable for 30 days from local receipt.
public struct SyncTrashItem: Equatable, Sendable, Identifiable {
    public var id: WireUUID { doc }
    public var doc: WireUUID
    public var title: String
    /// Device the deletion came from; nil when deleted on this device.
    public var deletedBy: String?
    public var receivedAt: Date
    public var expiresAt: Date
    /// Items in the deleted subtree, for the confirmation text.
    public var affected: Int

    public init(doc: WireUUID, title: String, deletedBy: String?, receivedAt: Date, expiresAt: Date, affected: Int) {
        self.doc = doc
        self.title = title
        self.deletedBy = deletedBy
        self.receivedAt = receivedAt
        self.expiresAt = expiresAt
        self.affected = affected
    }
}

/// A scope exit: a document that left a pair's selection on the other device (moved out of a selected folder or
/// board). The local copy stays, detached, and no longer syncs with `peerName`. Never names the destination (PRD
/// «Before the first transfer»). Dismissed with `SyncServiceAction.dismissError(id:)`.
public struct SyncDetachedItem: Equatable, Sendable, Identifiable {
    public var id: WireUUID
    public var doc: WireUUID
    public var title: String
    public var peerName: String

    public init(id: WireUUID, doc: WireUUID, title: String, peerName: String) {
        self.id = id
        self.doc = doc
        self.title = title
        self.peerName = peerName
    }
}

/// Everything the sync screens render. A value: compare snapshots in tests.
public struct SyncServiceState: Equatable, Sendable {
    public var consent: SyncConsentState
    public var paused: Bool
    public var devices: [SyncDeviceSummary]
    public var pairing: SyncPairingState
    public var proposals: [SyncProposalState]
    public var reviews: [SyncReviewItem]
    public var trash: [SyncTrashItem]
    public var errors: [SyncUserError]
    /// Documents referenced by local documents (a board card pointing at a child board) that this device does not
    /// keep because they are outside its selection, mapped to the paired device that offers them. The UI shows
    /// «Fuera de la selección» with «Ampliar selección» and never fetches them silently (PRD «First use»).
    public var outOfSelection: [WireUUID: SHA256Hex]
    /// Scope exits to tell the user about («… salió de la selección»).
    public var detached: [SyncDetachedItem]
    /// Local folders, boards and documents inside some pair's approved selection (wire IDs). Deleting one of them
    /// first explains that the deletion reaches the whole subtree on every device that syncs it.
    public var synced: Set<WireUUID>
    /// Paired devices whose user chooses what this pair syncs: this device was the pairing initiator (it scanned the
    /// QR, or dialed in code pairing) and waits for their proposal. The UI shows «Esperando a que <name> elija qué
    /// sincronizar» instead of an editable selection, then the read-only approval when the proposal arrives
    /// (WIRE.md «Session engine», single proposer after pairing).
    public var awaitingProposal: Set<SHA256Hex>

    public init(consent: SyncConsentState = .off, paused: Bool = false, devices: [SyncDeviceSummary] = [],
                pairing: SyncPairingState = .idle, proposals: [SyncProposalState] = [],
                reviews: [SyncReviewItem] = [], trash: [SyncTrashItem] = [], errors: [SyncUserError] = [],
                outOfSelection: [WireUUID: SHA256Hex] = [:], detached: [SyncDetachedItem] = [],
                synced: Set<WireUUID> = [], awaitingProposal: Set<SHA256Hex> = []) {
        self.awaitingProposal = awaitingProposal
        self.consent = consent
        self.paused = paused
        self.devices = devices
        self.pairing = pairing
        self.proposals = proposals
        self.reviews = reviews
        self.trash = trash
        self.errors = errors
        self.outOfSelection = outOfSelection
        self.detached = detached
        self.synced = synced
    }
}

/// Every user action. A single enum keeps the facade stable and lets fakes record what the UI did.
public enum SyncServiceAction: Equatable, Sendable {
    case setEnabled(Bool)
    case setPaused(Bool)
    /// «Sincronizar ahora»; nil means every reachable trusted device.
    case syncNow(peer: SHA256Hex?)
    case startPairing(SyncPairingMethod)
    /// The user confirmed (true) or rejected (false) the displayed code (`.comparingCode`) or the device asking to
    /// pair (`.approvingPeer`).
    case confirmCode(Bool)
    case cancelPairing
    /// Toggle one item in the pair's draft selection. `incoming` selects among the peer's items.
    case toggleSelection(peer: SHA256Hex, item: WireUUID, incoming: Bool)
    case approveSelection(peer: SHA256Hex)
    case cancelSelection(peer: SHA256Hex)
    /// Narrowing or revoking takes effect immediately, without remote approval.
    case revokeAll(peer: SHA256Hex)
    case forget(peer: SHA256Hex)
    case resolveReview(id: WireUUID, SyncReviewChoice)
    case restore(doc: WireUUID)
    /// Dismisses an error or a scope-exit notice (`SyncDetachedItem`) with that ID.
    case dismissError(id: WireUUID)
    /// «Editar» / «Ampliar selección»: open a draft for the pair prefilled with its current selection. Approving a
    /// draft that only narrows takes effect without remote approval; expanding needs both approvals again.
    case editSelection(peer: SHA256Hex)
    /// «Cancelar» during «Sincronizando…»: stop the running round; unsent changes stay pending.
    case cancelSync(peer: SHA256Hex)
    /// «Vincular» (true) or «Mantener separados» (false) for a possible duplicate in the pair's proposal (`remote` is
    /// the offered document's ID).
    case setDuplicateLink(peer: SHA256Hex, remote: WireUUID, link: Bool)
}

/// The facade. Implementations are observable on the main actor; `perform` returns after the state reflects the
/// action's immediate effect (network work continues in the background).
@MainActor
public protocol SyncService: AnyObject, Observable {
    var state: SyncServiceState { get }
    func perform(_ action: SyncServiceAction) async
}
