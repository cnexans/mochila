import Foundation

/// Accessibility identifiers of the sync screens shared by Libreta and Lienzo (macOS and iPad). The XCUITest targets
/// compile this file directly (it imports Foundation only), so tests and views share one source of truth. Stable
/// strings: tests match them; they are never shown.
public enum SyncAccessibilityID {
    public static let screen = "sync.screen"
    public static let title = "sync.title"
    public static let notice = "sync.notice"
    public static let error = "sync.error"

    // Sidebar («Mis dispositivos»)
    public static let sidebarSection = "sync.sidebar.section"
    public static let sidebarThisDevice = "sync.sidebar.thisDevice"
    public static let sidebarPair = "sync.sidebar.pair"
    public static func sidebarDevice(_ pin: String) -> String { "sync.sidebar.device.\(pin)" }

    // Consent
    public static let enable = "sync.consent.enable"
    public static let disable = "sync.consent.disable"

    // Mis dispositivos
    public static let devicesPair = "sync.devices.pair"
    public static func devicesRow(_ pin: String) -> String { "sync.devices.row.\(pin)" }

    // Pairing
    public static let pairShowQR = "sync.pair.showQR"
    public static let pairScan = "sync.pair.scan"
    public static let pairCode = "sync.pair.code"
    public static let pairQR = "sync.pair.qr"
    public static let pairExpiry = "sync.pair.expiry"
    public static let pairCodeValue = "sync.pair.codeValue"
    public static let pairReject = "sync.pair.reject"
    public static let pairAccept = "sync.pair.accept"
    public static let pairCancel = "sync.pair.cancel"
    public static let pairMessage = "sync.pair.message"
    public static let pairScanner = "sync.pair.scanner"
    /// Debug builds under MOCHILA_SYNC_E2E=1 only: a scanned QR payload typed in instead of the camera.
    public static let e2eQRInput = "sync.e2e.qrInput"
    public static let e2eQRSubmit = "sync.e2e.qrSubmit"
    /// Debug builds under MOCHILA_SYNC_E2E=1 only: the shown QR payload as a near-invisible text (XCUITest on macOS
    /// does not expose the accessibility value of the QR image as a string).
    public static let e2eQRPayload = "sync.e2e.qrPayload"

    // Selection («Qué sincronizar»)
    public static let selectionAll = "sync.selection.all"
    /// Spoken value of a check or choice (VoiceOver reads it after the label; UI tests compare it).
    public static let checkedValue = "Seleccionado"
    public static let uncheckedValue = "Sin seleccionar"
    /// «<Device> propone sincronizar …» · «Revisar» on the device page.
    public static let statusProposal = "sync.status.proposal"
    /// The local-network denial notice above the device list.
    public static let permissionDenied = "sync.devices.permissionDenied"
    public static func selectionItem(_ id: String) -> String { "sync.selection.item.\(id)" }
    public static func selectionDuplicate(_ remote: String) -> String { "sync.selection.duplicate.\(remote)" }
    public static func selectionDuplicateLink(_ remote: String) -> String { "sync.selection.duplicate.link.\(remote)" }
    public static func selectionDuplicateSeparate(_ remote: String) -> String { "sync.selection.duplicate.separate.\(remote)" }
    public static let selectionCapacityLocal = "sync.selection.capacity.local"
    public static let selectionCapacityRemote = "sync.selection.capacity.remote"
    public static let selectionDeficit = "sync.selection.deficit"

    /// Whether a capacity line («iPad · A descargar 51 MB · Necesita 106 MB · Libres 60 MB») says the device has room:
    /// what it needs fits in what it has free. A line without a reported free space («Libres: se comprueba al conectar»)
    /// counts as ready, as the screen does. UI tests read it from the line's text: neither platform exposes a state.
    public static func capacityLineReady(_ line: String) -> Bool {
        func megabytes(after word: String) -> Int? {
            guard let r = line.range(of: word + " ") else { return nil }
            let rest = line[r.upperBound...]
            guard let whole = Int(rest.prefix { $0.isNumber }) else { return nil }
            // «Libres 20,5 GB» above 9999 MB (SyncText.freeFigure).
            let after = rest.drop { $0.isNumber }
            if after.hasPrefix(","), let tenth = Int(after.dropFirst().prefix { $0.isNumber }),
               after.dropFirst().drop(while: { $0.isNumber }).hasPrefix(" GB") {
                return whole * 1_000 + tenth * 100
            }
            return whole
        }
        guard let needed = megabytes(after: "Necesita"), let free = megabytes(after: "Libres") else { return true }
        return needed <= free
    }
    public static let selectionCancel = "sync.selection.cancel"
    /// «Revisar acceso», «Guardar», «Guardar sin sincronizar» or the disabled «Sin espacio».
    public static let selectionPrimary = "sync.selection.primary"
    public static let selectionWaiting = "sync.selection.waiting"
    /// «Esperando a que … elija qué sincronizar»: this device waits for the peer's first proposal.
    public static let selectionAwaiting = "sync.selection.awaiting"
    /// «Elegir desde este dispositivo» on the waiting screen (ends the wait with this device's own draft).
    public static let selectionAwaitingChoose = "sync.selection.awaiting.choose"
    /// «Volver» on the waiting screen.
    public static let selectionAwaitingBack = "sync.selection.awaiting.back"
    /// The read-only approval of the peer's proposal («… propone sincronizar»).
    public static let selectionApproval = "sync.selection.approval"
    public static let confirmApprove = "sync.confirm.approve"
    public static let confirmCancel = "sync.confirm.cancel"

    // Status
    public static let statusTitle = "sync.status.title"
    public static let statusDetail = "sync.status.detail"
    public static let statusProgress = "sync.status.progress"
    public static let statusCancel = "sync.status.cancel"
    public static let statusEdit = "sync.status.edit"
    public static let statusScope = "sync.status.scope"
    public static let statusPause = "sync.status.pause"
    public static let statusAutomatic = "sync.status.automatic"
    public static let statusSyncNow = "sync.status.syncNow"
    public static let statusChoose = "sync.status.choose"
    public static let statusForget = "sync.status.forget"
    public static let forgetConfirm = "sync.forget.confirm"
    public static let forgetCancel = "sync.forget.cancel"

    // «Fuera de la selección» (Lienzo cards)
    public static func outOfSelection(_ id: String) -> String { "sync.outOfSelection.\(id)" }
    public static func extendSelection(_ id: String) -> String { "sync.extendSelection.\(id)" }

    // «Revisar versiones»
    public static func reviewRow(_ id: String) -> String { "sync.review.row.\(id)" }
    public static func reviewOpen(_ id: String) -> String { "sync.review.open.\(id)" }
    public static let reviewLocal = "sync.review.local"
    public static let reviewRemote = "sync.review.remote"
    public static let reviewBoth = "sync.review.both"
    public static let reviewOutcome = "sync.review.outcome"
    public static let reviewLater = "sync.review.later"
    public static let reviewApply = "sync.review.apply"
    public static let reviewWaiting = "sync.review.waiting"
    public static let reviewBack = "sync.review.back"

    // Synchronized Papelera
    public static let trashSection = "sync.trash.section"
    public static let trashRetention = "sync.trash.retention"
    public static let trashNotice = "sync.trash.notice"
    public static func trashItem(_ doc: String) -> String { "sync.trash.item.\(doc)" }
    public static func trashRestore(_ doc: String) -> String { "sync.trash.restore.\(doc)" }

    // «Actualización necesaria», «… está sin conexión»
    public static let statusRetry = "sync.status.retry"
    public static let statusPendingDocument = "sync.status.pendingDocument"
    public static let statusUpdateNotice = "sync.status.updateNotice"
    public static let statusOffline = "sync.status.offline"
    public static let statusConnectQR = "sync.status.connectQR"

    // Scope exit and subtree deletion
    public static func detached(_ doc: String) -> String { "sync.detached.\(doc)" }
    public static let subtreeConfirm = "sync.subtree.confirm"
    public static let subtreeCancel = "sync.subtree.cancel"
}
