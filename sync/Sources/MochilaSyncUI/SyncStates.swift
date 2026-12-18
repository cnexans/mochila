import Foundation
import MochilaSyncCore
import SwiftUI

// «Revisar versiones», the synchronized Papelera, «Actualización necesaria», the offline explanations, scope exits and
// the subtree explanation before deleting (docs/2026/12-15-sincronizacion-local/ui, PRD «Daily behavior» and
// «Compatibility requirement»). Strings are pure functions in `SyncStateText` (tested in MochilaSyncUITests).

/// The Spanish strings of the review, Papelera, compatibility and connectivity states.
public enum SyncStateText {
    // MARK: Revisar versiones

    public static let reviewTitle = "Revisar versiones"
    public static let keepBoth = "Conservar ambas"
    public static let later = "Más tarde"
    public static let apply = "Aplicar decisión"
    public static let waiting = "Esperando la otra versión"
    public static let waitingDetail = "Vas a poder decidir cuando ambas versiones estén guardadas en este dispositivo."
    public static let deferred = "Revisión pendiente. Los demás documentos siguen al día."
    public static let resolvedEmpty = "No quedan versiones para revisar."

    /// «Física I · Ambas versiones están guardadas en este dispositivo. Podés decidir sin conexión.»
    public static func reviewIntro(_ r: SyncReviewItem) -> String {
        "\(r.title) · Ambas versiones están guardadas en este dispositivo. Podés decidir sin conexión."
    }

    /// What applying the current choice will do.
    public static func outcome(_ choice: SyncReviewChoice) -> String {
        choice == .keepBoth ? "Se guardarán dos documentos independientes." : "La otra versión quedará archivada."
    }

    /// The notice after «Aplicar decisión».
    public static func resolved(_ choice: SyncReviewChoice, thisDevice: String, peerName: String) -> String {
        switch choice {
        case .keepBoth: "Se conservaron las dos versiones."
        case .keepLocal: "Se aplicó la versión de \(thisDevice). La otra quedó archivada."
        case .keepRemote: "Se aplicó la versión de \(peerName). La otra quedó archivada."
        }
    }

    /// «Hoy, 14:32», «Ayer, 09:05», «12 dic, 18:40»; «Hora desconocida» without a date.
    public static func editedAt(_ date: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let date else { return "Hora desconocida" }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return "Hoy, \(time)" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            return "Ayer, \(time)"
        }
        let months = ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"]
        let d = calendar.dateComponents([.day, .month], from: date)
        return "\(d.day ?? 1) \(months[((d.month ?? 1) - 1) % 12]), \(time)"
    }

    // MARK: Papelera

    public static let trashRetention = "Las eliminaciones se conservan durante 30 días en cada dispositivo."
    public static let trashEmpty = "No hay eliminaciones sincronizadas."

    /// «Quedan 29 días», «Queda 1 día», «Se elimina hoy» (whole days, rounded up, from local receipt + 30).
    public static func remaining(_ expiresAt: Date, now: Date) -> String {
        let days = Int((max(0, expiresAt.timeIntervalSince(now)) / 86_400).rounded(.up))
        switch days {
        case 0: return "Se elimina hoy"
        case 1: return "Queda 1 día"
        default: return "Quedan \(days) días"
        }
    }

    /// «Eliminado en iPad · Quedan 29 días».
    public static func trashDetail(_ t: SyncTrashItem, now: Date) -> String {
        let by = t.deletedBy.map { "Eliminado en \($0)" } ?? "Eliminado en este dispositivo"
        return "\(by) · \(remaining(t.expiresAt, now: now))"
    }

    /// «Álgebra se restauró en la biblioteca.»
    public static func restored(_ title: String) -> String { "\(title) se restauró en la biblioteca." }

    // MARK: Actualización necesaria

    public static let updateTitle = "Actualización necesaria"
    public static let retry = "Reintentar"

    /// «iPad todavía no reconoce un tipo de elemento de Libreta.»
    public static func updateIntro(peerName: String, appName: String) -> String {
        "\(peerName) todavía no reconoce un tipo de elemento de \(appName)."
    }

    /// «Pendiente · imagen v2».
    public static func pending(_ e: SyncUserError) -> String {
        e.pendingType.map { "Pendiente · \($0)" } ?? "Pendiente"
    }

    /// After «Reintentar» while the peer still lacks the type.
    public static func stillNeedsUpdate(peerName: String) -> String { "\(peerName) aún requiere una actualización." }

    // MARK: Sin conexión

    public static let offlineSaved = "Los cambios están guardados en este dispositivo."
    public static let connectQR = "Conectar con código QR"
    public static let qrOffer = "Si el otro dispositivo no aparece, conectalos directamente: mostrá un código QR y escanealo desde el otro."

    /// Why a paired device is not reachable. Permission denial and network isolation are explained separately (PRD
    /// «Daily behavior»); otherwise the general advice.
    public enum Offline: Equatable, Sendable {
        case permissionDenied
        case networkIsolated
        case notFound
    }

    public static func offlineReason(_ state: SyncServiceState, peer: SHA256Hex) -> Offline {
        if state.consent == .permissionDenied || state.errors.contains(where: { $0.code == .permissionDenied }) {
            return .permissionDenied
        }
        if state.errors.contains(where: { $0.code == .networkIsolated && ($0.peer == nil || $0.peer == peer) }) {
            return .networkIsolated
        }
        return .notFound
    }

    public static func offlineExplanation(_ reason: Offline, appName: String) -> String {
        switch reason {
        case .permissionDenied:
            "\(appName) no tiene permiso para usar la red local en este dispositivo. Permití la red local para \(appName) en Ajustes y volvé a abrir la app."
        case .networkIsolated:
            "La red no permite conexiones entre dispositivos (pasa en algunas redes públicas o de invitados). Conectá ambos al punto de acceso de tu teléfono o a otra red. Los cambios pendientes se conservan."
        case .notFound:
            "Conectá ambos dispositivos a la misma red o al punto de acceso de tu teléfono. Permití el acceso a la red local y abrí \(appName) en ambos. Los cambios pendientes se conservan."
        }
    }

    /// After «Reintentar» while the device is still not found.
    public static func stillUnreachable(peerName: String) -> String {
        "No se encontró \(peerName). Revisá si la red permite conexiones entre dispositivos. Los cambios pendientes se conservan."
    }

    // MARK: Scope exit and subtree

    /// «Álgebra salió de la selección en iPad. La copia de este dispositivo se conserva y ya no se sincroniza con iPad.»
    public static func scopeExit(_ d: SyncDetachedItem) -> String {
        "\(d.title) salió de la selección en \(d.peerName). La copia de este dispositivo se conserva y ya no se sincroniza con \(d.peerName)."
    }

    /// Appended to an existing delete confirmation (Lienzo's board alert) when the item is synchronized.
    public static func subtreeSyncNote(app: String) -> String {
        if app == "lienzo" {
            return "Este tablero y sus subtableros se sincronizan: la eliminación llega a cada dispositivo que los incluye en su selección. Cada uno los conserva 30 días en la Papelera y se pueden restaurar."
        }
        return "Esta carpeta se sincroniza: la eliminación llega a cada dispositivo que la incluye en su selección. Cada uno la conserva 30 días en la Papelera y se puede restaurar."
    }

    /// The confirmation before deleting a synchronized folder (Libreta) or board (Lienzo) with its subtree.
    public static func subtreeDeletion(app: String, title: String, documents: Int) -> (title: String, message: String) {
        let lienzo = app == "lienzo"
        let container = lienzo ? "el tablero" : "la carpeta"
        // The pronouns agree with the container: «la carpeta … la incluye … la conserva», «el tablero … lo incluye».
        let pronoun = lienzo ? "lo" : "la"
        let moved: String
        if lienzo {
            moved = documents == 0 ? "también se mueven sus tarjetas" : documents == 1 ? "también se mueven sus tarjetas y 1 subtablero"
                : "también se mueven sus tarjetas y \(documents) subtableros"
        } else {
            moved = documents == 0 ? "también se mueve lo que contiene" : documents == 1 ? "también se mueven 1 libreta y sus subcarpetas"
                : "también se mueven \(documents) libretas y sus subcarpetas"
        }
        return ("¿Mover \(container) «\(title)» a la Papelera?",
                "Se sincroniza con tus dispositivos: \(moved) en cada dispositivo que \(pronoun) incluye en su selección. Cada uno \(pronoun) conserva 30 días en la Papelera y se puede restaurar.")
    }
}

// MARK: Revisar versiones

/// One pending review as a row that opens «Revisar versiones».
struct ReviewRow: View {
    let review: SyncReviewItem
    let open: () -> Void

    var body: some View {
        InfoRow(symbol: "rectangle.on.rectangle", title: "\(SyncStateText.reviewTitle) · \(review.title)",
                detail: review.waiting ? SyncStateText.waiting : "Editado en este dispositivo y en \(review.peerName)",
                id: SyncAccessibilityID.reviewRow(review.id.string)) {
            Button("Revisar", action: open)
                .syncRowAction()
                .accessibilityIdentifier(SyncAccessibilityID.reviewOpen(review.id.string))
        }
    }
}

struct ReviewView: View {
    let service: any SyncService
    let review: SyncReviewItem
    let config: SyncUIConfig
    @Binding var notice: String?
    let perform: (SyncServiceAction) -> Void
    @State private var choice: SyncReviewChoice = .keepBoth

    var body: some View {
        let r = review
        VStack(alignment: .leading, spacing: 14) {
            Title(SyncStateText.reviewTitle)
            Text(SyncStateText.reviewIntro(r))
            if r.waiting {
                NoticeView(text: "\(SyncStateText.waiting). \(SyncStateText.waitingDetail)")
                    .accessibilityIdentifier(SyncAccessibilityID.reviewWaiting)
            }
            HStack(alignment: .top, spacing: 12) {
                preview(device: config.thisDeviceName, summary: r.localSummary, at: r.localEditedAt, pick: .keepLocal,
                        id: SyncAccessibilityID.reviewLocal)
                preview(device: r.peerName, summary: r.remoteSummary, at: r.remoteEditedAt, pick: .keepRemote,
                        id: SyncAccessibilityID.reviewRemote)
            }
            Button(SyncStateText.keepBoth) { choice = .keepBoth }
                .buttonStyle(.bordered)
                .tint(choice == .keepBoth ? .accentColor : .secondary)
                .disabled(r.waiting)
                .accessibilityValue(choice == .keepBoth ? SyncAccessibilityID.checkedValue : SyncAccessibilityID.uncheckedValue)
                .accessibilityIdentifier(SyncAccessibilityID.reviewBoth)
            Text(SyncStateText.outcome(choice))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(SyncAccessibilityID.reviewOutcome)
            HStack {
                Button(SyncStateText.later) { notice = SyncStateText.deferred }
                    .accessibilityIdentifier(SyncAccessibilityID.reviewLater)
                Spacer()
                Button(SyncStateText.apply) {
                    let picked = choice, thisDevice = config.thisDeviceName
                    Task { @MainActor in
                        notice = await Self.resolve(service, review: r, choice: picked, thisDevice: thisDevice)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(r.waiting)
                .accessibilityIdentifier(SyncAccessibilityID.reviewApply)
            }
        }
    }

    /// «Aplicar decisión»: the notice to show, only once the decision took effect (the review left the state); a
    /// failure shows as the controller's error instead, as «Restaurar» in the Papelera.
    @MainActor
    static func resolve(_ service: any SyncService, review r: SyncReviewItem, choice: SyncReviewChoice,
                        thisDevice: String) async -> String? {
        await service.perform(.resolveReview(id: r.id, choice))
        guard !service.state.reviews.contains(where: { $0.id == r.id }) else { return nil }
        return SyncStateText.resolved(choice, thisDevice: thisDevice, peerName: r.peerName)
    }

    private func preview(device: String, summary: String, at: Date?, pick: SyncReviewChoice, id: String) -> some View {
        let on = choice == pick
        let time = SyncStateText.editedAt(at, now: config.now())
        return Button { choice = pick } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(summary)
                    .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                Text(device).bold()
                Text(time).font(.caption).foregroundStyle(.secondary)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).stroke(on ? Color.accentColor : Color.secondary.opacity(0.3),
                                                                   lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(review.waiting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Versión de \(device), \(time). \(summary)")
        .accessibilityValue(on ? SyncAccessibilityID.checkedValue : SyncAccessibilityID.uncheckedValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }
}

// MARK: Papelera

/// The synchronized deletions of the Papelera: retention line, «Quedan N días» and «Restaurar» with its notice.
/// Libreta shows it inside its Papelera; Lienzo's Papelera is this section.
public struct SyncTrashSection: View {
    let service: any SyncService
    let config: SyncUIConfig
    /// Whether to say so when there is nothing (Lienzo's Papelera has no other content).
    let showsEmpty: Bool
    @State private var notice: String?

    public init(service: any SyncService, config: SyncUIConfig, showsEmpty: Bool = false) {
        self.service = service
        self.config = config
        self.showsEmpty = showsEmpty
    }

    public var body: some View {
        let trash = service.state.trash
        VStack(alignment: .leading, spacing: 10) {
            if !trash.isEmpty || showsEmpty || notice != nil {
                Text(SyncStateText.trashRetention)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(SyncAccessibilityID.trashRetention)
            }
            if let notice {
                NoticeView(text: notice).accessibilityIdentifier(SyncAccessibilityID.trashNotice)
            }
            if trash.isEmpty && showsEmpty {
                Text(SyncStateText.trashEmpty).foregroundStyle(.secondary)
            }
            ForEach(trash) { t in
                InfoRow(symbol: "doc", title: t.title, detail: SyncStateText.trashDetail(t, now: config.now()),
                        id: SyncAccessibilityID.trashItem(t.doc.string)) {
                    Button("Restaurar") {
                        Task { @MainActor in
                            await service.perform(.restore(doc: t.doc))
                            // Only a restore that took effect says so; a failure shows as an error.
                            if !service.state.trash.contains(where: { $0.doc == t.doc }) { notice = SyncStateText.restored(t.title) }
                        }
                    }
                    .syncRowAction()
                    .accessibilityIdentifier(SyncAccessibilityID.trashRestore(t.doc.string))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SyncAccessibilityID.trashSection)
    }
}

// MARK: Actualización necesaria and sin conexión

/// The body of the status page when the pair needs an update.
struct UpdateNeededView: View {
    let device: SyncDeviceSummary
    let error: SyncUserError
    let config: SyncUIConfig

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SyncStateText.updateIntro(peerName: device.name, appName: config.appName))
            if let doc = error.document {
                InfoRow(symbol: "doc", title: doc, detail: SyncStateText.pending(error),
                        id: SyncAccessibilityID.statusPendingDocument)
            }
            NoticeView(text: error.message, warning: true)
                .accessibilityIdentifier(SyncAccessibilityID.statusUpdateNotice)
        }
    }
}

/// The body of the status page when the device is not reachable, with the QR direct-connection offer.
struct OfflineView: View {
    let state: SyncServiceState
    let device: SyncDeviceSummary
    let config: SyncUIConfig
    let connectQR: () -> Void

    var body: some View {
        let reason = SyncStateText.offlineReason(state, peer: device.pin)
        VStack(alignment: .leading, spacing: 10) {
            Label(SyncStateText.offlineSaved, systemImage: "wifi.slash")
            Text(SyncStateText.offlineExplanation(reason, appName: config.appName))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(SyncAccessibilityID.statusOffline)
            if reason != .permissionDenied {
                Text(SyncStateText.qrOffer).font(.callout).foregroundStyle(.secondary)
                Button(action: connectQR) { Label(SyncStateText.connectQR, systemImage: "qrcode") }
                    .accessibilityIdentifier(SyncAccessibilityID.statusConnectQR)
            }
        }
    }
}

/// «… salió de la selección en …» with «Cerrar».
struct DetachedNotice: View {
    let item: SyncDetachedItem
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            NoticeView(text: SyncStateText.scopeExit(item))
            Button("Cerrar", action: dismiss).syncRowAction()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(SyncAccessibilityID.detached(item.doc.string))
    }
}
