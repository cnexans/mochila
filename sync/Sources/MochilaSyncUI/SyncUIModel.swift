import Foundation
import MochilaSyncCore

/// Where the sync screens are. The apps keep it in their sidebar selection (Libreta `LibrarySection.sync`, Lienzo
/// `SidebarItem.sync`). Pins are the hex strings of `SyncDeviceSummary.pin`.
public enum SyncRoute: Hashable, Sendable {
    /// «Mis dispositivos»: this device, the paired devices, consent.
    case devices
    /// «Vincular dispositivo».
    case pairing
    /// «Qué sincronizar» for one pair.
    case selection(String)
    /// The pair's status («Al día con …», «Sincronizando…», pause, forget).
    case status(String)
    /// «Revisar versiones» for one review (`SyncReviewItem.id` string).
    case review(String)

    /// Whether the route is replaced by the consent page. Only «off» does it: without the OS permission the device
    /// list, «Desactivar sincronización» and the offline explanation stay reachable.
    public func showsConsentPage(_ consent: SyncConsentState) -> Bool { consent == .off && self != .devices }

    /// Whether the sidebars list the paired devices and «Vincular otro». Like the main screen, only «off» hides them;
    /// without the OS permission a paired device stays one click away.
    public static func listsDevices(_ consent: SyncConsentState) -> Bool { consent != .off }

    public var pin: String? {
        switch self {
        case .selection(let p), .status(let p): p
        case .devices, .pairing, .review: nil
        }
    }
}

/// What differs between the apps. All text is Spanish (vos), from docs/2026/12-15-sincronizacion-local/ui.
public struct SyncUIConfig {
    /// Wire app ID: "libreta" or "lienzo".
    public var app: String
    /// «Libreta», «Lienzo».
    public var appName: String
    /// «Mi Mac», «Mi iPad».
    public var thisDeviceName: String
    /// «Carpeta y subcarpetas», «Tablero y subtableros».
    public var folderDetail: String
    /// Singular and plural noun of a document («libreta», «tablero»).
    public var documentNoun: (one: String, many: String)
    /// Whether this device can scan a QR with its camera (iPad).
    public var canScan: Bool
    /// Whether «Comparar código de verificación» is offered. On: code (SAS) pairing is enabled on every platform
    /// (Carlos, 2026-12-17; REVIEW.md «Code pairing gate»).
    public var codePairing: Bool = true
    /// Debug builds with MOCHILA_SYNC_E2E=1: expose the QR payload and accept a typed one (test-environment
    /// substitutes for the camera; never product behavior).
    public var e2e: Bool
    /// The clock for countdowns and «hace …». Fakes pass their fixed clock.
    public var now: () -> Date

    public init(app: String, appName: String, thisDeviceName: String, folderDetail: String,
                documentNoun: (one: String, many: String), canScan: Bool, e2e: Bool = SyncUIConfig.e2eEnabled,
                now: @escaping () -> Date = Date.init) {
        self.app = app
        self.appName = appName
        self.thisDeviceName = thisDeviceName
        self.folderDetail = folderDetail
        self.documentNoun = documentNoun
        self.canScan = canScan
        self.e2e = e2e
        self.now = now
    }

    public static func libreta(thisDeviceName: String, canScan: Bool) -> SyncUIConfig {
        SyncUIConfig(app: "libreta", appName: "Libreta", thisDeviceName: thisDeviceName,
                     folderDetail: "Carpeta y subcarpetas", documentNoun: ("libreta", "libretas"), canScan: canScan)
    }

    public static func lienzo(thisDeviceName: String, canScan: Bool) -> SyncUIConfig {
        SyncUIConfig(app: "lienzo", appName: "Lienzo", thisDeviceName: thisDeviceName,
                     folderDetail: "Tablero y subtableros", documentNoun: ("tablero", "tableros"), canScan: canScan)
    }

    /// Debug-only test hooks: compiled in Debug builds and active only under MOCHILA_SYNC_E2E=1.
    public static var e2eEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MOCHILA_SYNC_E2E"] == "1"
        #else
        false
        #endif
    }

    /// A clock that starts at `start` and advances with real time, for fakes with a fixed clock.
    public static func clock(startingAt start: Date) -> () -> Date {
        let origin = Date()
        return { start.addingTimeInterval(Date().timeIntervalSince(origin)) }
    }
}

/// The Spanish strings of the sync screens, as pure functions (tested in MochilaSyncUITests).
public enum SyncText {
    /// «Mac», «iPad», «iPhone», «Android», «otro dispositivo».
    /// A pairing that still needs this screen (a QR on show, a connection, a code or an approval to answer).
    public static func pairingInProgress(_ p: SyncPairingState) -> Bool {
        switch p {
        case .idle, .paired, .failed: false
        case .showingQR, .scanning, .connecting, .comparingCode, .approvingPeer, .awaitingPeer: true
        }
    }

    /// «iPad quiere vincularse…»; the platform is named only when the device's name does not already say it.
    public static func pairingRequest(_ peerName: String, platform: SyncPlatform) -> String {
        let p = platformName(platform)
        let who = peerName.caseInsensitiveCompare(p) == .orderedSame ? peerName : "\(peerName) (\(p))"
        return "\(who) quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante."
    }

    /// Under the QR: a Mac has no camera, so a QR shown for a Mac is a dead end without this.
    public static let qrForMac = "Si el otro dispositivo es una Mac, mostrá el código en la Mac o usá «Comparar código de verificación»."

    public static func platformName(_ p: SyncPlatform) -> String {
        switch p {
        case .mac: "Mac"
        case .ipad: "iPad"
        case .iphone: "iPhone"
        case .android: "Android"
        case .other: "otro dispositivo"
        }
    }

    /// «hace un momento», «hace 5 min», «hace 1 h», «hace 2 días».
    public static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "hace un momento"
        case ..<3600: return "hace \(Int(s / 60)) min"
        case ..<86_400: return "hace \(Int(s / 3600)) h"
        default:
            let d = Int(s / 86_400)
            return d == 1 ? "hace 1 día" : "hace \(d) días"
        }
    }

    /// «Último encuentro · hace 1 h» or «Sin encuentros todavía».
    public static func lastContact(_ date: Date?, now: Date) -> String {
        guard let date else { return "Sin encuentros todavía" }
        return "Último encuentro · \(ago(date, now: now))"
    }

    /// The sidebar detail under a paired device: «En la red local», «En pausa», «Sin conexión · hace 1 h».
    public static func sidebarDetail(_ d: SyncDeviceSummary, paused: Bool, now: Date) -> String {
        if case .unreachable = d.status {
            return d.lastContact.map { "Sin conexión · \(ago($0, now: now))" } ?? "Sin conexión"
        }
        if paused { return "En pausa" }
        if case .error = d.status { return "Requiere atención" }
        return "En la red local"
    }

    /// The status screen's title.
    public static func statusTitle(_ d: SyncDeviceSummary, paused: Bool) -> String {
        switch d.status {
        case .syncing: return "Sincronizando…"
        case .pending: return "Cambios pendientes"
        case .upToDate:
            if paused { return "Sincronización en pausa" }
            // An open «Revisar versiones» waits on this user: the pair is not current until they decide.
            return d.synchronized.contains(where: \.inReview) ? "Revisar versiones con \(d.name)" : "Al día con \(d.name)"
        case .unreachable: return "\(d.name) está sin conexión"
        case .awaitingApproval: return d.approvedHere ? approvedHereTitle(d.name) : "Confirmar en \(d.name)"
        case .noSelection: return "\(d.name) vinculado"
        case .error(let e): return e.code == .unsupportedType ? "Actualización necesaria" : "Revisá \(d.name)"
        }
    }

    /// This device approved the peer's proposal after its round ended: only a round is missing.
    public static func approvedHereTitle(_ name: String) -> String { "Aprobado · se aplica al próximo encuentro con \(name)" }
    public static let approvedHereDetail = "Se aplica cuando ambas apps estén abiertas en la misma red."
    public static func approvedHereNotice(_ name: String) -> String {
        "Ya aprobaste esta selección. Se aplica al próximo encuentro con \(name)."
    }

    /// The line under the status title. `noun` names the app's documents («libreta», «tablero»).
    public static func statusDetail(_ d: SyncDeviceSummary, now: Date,
                                    noun: (one: String, many: String) = ("documento", "documentos")) -> String {
        switch d.status {
        case .syncing: return "Mantené ambas apps abiertas."
        case .noSelection: return "Elegí contenido para empezar."
        case .awaitingApproval: return d.approvedHere ? approvedHereDetail : "Abrí la app en \(d.name) y aprobá la selección."
        case .pending(let n):
            return n == 1 ? "1 \(noun.one) espera el próximo encuentro." : "\(n) \(noun.many) esperan el próximo encuentro."
        case .error(let e): return e.message
        case .upToDate, .unreachable: return lastContact(d.lastContact, now: now)
        }
    }

    /// «12 de 50 MB».
    public static func progress(bytes: Int, of total: Int) -> String {
        "\(megabytes(bytes)) de \(megabytes(total)) MB"
    }

    /// Decimal MB, rounded down for figures already transferred.
    public static func megabytes(_ bytes: Int) -> Int { bytes / 1_000_000 }

    /// A document's size as disclosed before approving: decimal MB rounded up (1.5 MB reads «2 MB», as on Android's
    /// `SyncText.megabytes`).
    public static func documentMegabytes(_ bytes: Int) -> String {
        "\(bytes <= 0 ? 0 : (bytes - 1) / 1_000_000 + 1) MB"
    }

    /// Free space on the capacity line: MB up to 9999, then GB with one decimal («Libres 20,5 GB»), rounded down, so the
    /// line does not show five-digit MB next to the sidebar's «21 GB disponibles». Kotlin twin: `SyncText.freeFigure`.
    public static func freeFigure(_ mb: Int) -> String {
        mb < 10_000 ? "\(mb) MB" : "\(mb / 1_000),\((mb % 1_000) / 100) GB"
    }

    /// «iPad · A descargar 50 MB · Necesita 70 MB · Libres 60 MB»; before the peer reports its space, «Libres: se
    /// comprueba al conectar» (an unknown figure is never shown as zero). «A descargar», not the prototype's
    /// «Descarga», which reads as a tú imperative (the Android WordingTest rule, same words on both platforms).
    public static func capacity(_ c: SyncCapacitySummary) -> String {
        let free = c.freeMB.map { "Libres " + freeFigure($0) } ?? unknownFree
        return "\(c.deviceName) · A descargar \(c.downloadMB) MB · Necesita \(c.peakMB) MB · \(free)"
    }

    public static let unknownFree = "Libres: se comprueba al conectar"

    /// «Faltan 10 MB en iPad. Reducí la selección o liberá espacio.» when the device lacks room. On the read-only
    /// approval of `proposer`'s selection this side cannot change it: it asks the proposer instead. Kotlin twin:
    /// `SyncText.deficit`.
    public static func deficit(_ c: SyncCapacitySummary, proposer: String? = nil) -> String? {
        guard !c.ready, c.deficitMB > 0 else { return nil }
        let missing = "Faltan \(c.deficitMB) MB en \(c.deviceName)."
        guard let proposer else { return missing + " Reducí la selección o liberá espacio." }
        if c.deviceName == proposer { return missing + " Pedí a \(proposer) que reduzca la selección o libere espacio." }
        return missing + " Liberá espacio o pedí a \(proposer) que reduzca la selección."
    }

    /// «32 GB disponibles», «850 MB disponibles».
    public static func freeSpace(bytes: Int64) -> String {
        if bytes >= 1_000_000_000 { return "\(bytes / 1_000_000_000) GB disponibles" }
        return "\(bytes / 1_000_000) MB disponibles"
    }

    /// «Vence en 1:59» while the two-minute pairing window is open.
    public static func expiry(remaining: TimeInterval) -> String {
        guard remaining > 0 else { return "La vinculación venció. Volvé a empezar en ambos dispositivos." }
        let s = Int(remaining.rounded(.up))
        return String(format: "Vence en %d:%02d", s / 60, s % 60)
    }

    /// «3 libretas», «1 tablero».
    public static func documents(_ n: Int, noun: (one: String, many: String)) -> String {
        n == 1 ? "1 \(noun.one)" : "\(n) \(noun.many)"
    }

    /// The scope sentence of «Confirmar en …».
    /// Built from the granted roots: only a selected library root («Toda la biblioteca») covers future content;
    /// ticking every current item does not.
    public static func scope(_ items: [SyncSelectionItem], folderDetail: String) -> String {
        SyncSelectionLogic.roots(items).map {
            switch $0.kind {
            case .library: libraryScope
            case .folder: "\($0.title) (\(folderDetail.lowercased()))"
            case .document: $0.title
            }
        }
        .joined(separator: ", ")
    }

    public static let libraryScope = "Toda la biblioteca, incluido el contenido futuro"
    /// The row of a library root in «Qué sincronizar».
    public static let libraryTitle = "Toda la biblioteca"
    public static let libraryDetail = "Incluye contenido nuevo"

    public static let emptyScope = "Sin acceso a documentos. Las copias locales se conservan."
    /// «Guardar sin sincronizar» with nothing granted yet (a new pair): the other device may still wait for this one to
    /// choose, and only its user can choose from there instead.
    public static func emptyScopeNewPair(_ name: String) -> String {
        "No se sincroniza nada con \(name). Si preferís elegir desde \(name), tocá «\(chooseHere)» allí."
    }
    public static let noAccess = "Sin acceso a documentos"
    public static let individualScope = "Selección individual"
    public static let completed = "Sincronización completada."

    /// «Contenido sincronizado» as the prototype names it: «Toda la biblioteca», the one folder's title, or
    /// «Selección individual»; «Sin acceso a documentos» without a grant.
    public static func scopeName(_ roots: [SyncSelectionItem]) -> String {
        if roots.isEmpty { return noAccess }
        if roots.contains(where: { $0.kind == .library }) { return libraryTitle }
        if roots.count == 1, roots[0].kind == .folder { return roots[0].title }
        return individualScope
    }

    /// PRD «Existing libraries»: possible duplicates shown before approving.
    public static let duplicatesTitle = "Posibles duplicados"
    public static let duplicatesIntro = "Estos documentos tienen el mismo nombre en ambos dispositivos pero no comparten historial. Se mantienen separados salvo que los vincules."
    public static let link = "Vincular"
    public static let keepSeparate = "Mantener separados"

    /// «Física I: en este dispositivo y en iPad».
    public static func duplicate(_ c: SyncDuplicateCandidate, peerName: String) -> String {
        "\(c.localTitle): en este dispositivo y en \(peerName)"
    }

    /// What the current choice does.
    public static func duplicateOutcome(linked: Bool) -> String {
        linked ? "Se tratarán como el mismo documento." : "Quedarán dos documentos independientes."
    }

    /// «Sincronización completada.» when a round ends with the pair up to date.
    public static func completion(from old: SyncDeviceSummary.Status, to new: SyncDeviceSummary.Status) -> String? {
        if case .syncing = old, new == .upToDate { return completed }
        return nil
    }

    /// The «Confirmar en …» message. A proposal the peer made is already approved there: no second approval asked.
    public static func confirmMessage(_ p: SyncProposalState, folderDetail: String) -> String {
        let then = p.approvedRemotely ? "" : " Después, aprobá también en \(p.peerName)."
        return scope(p.incoming + p.outgoing, folderDetail: folderDetail)
            + ". Los cambios se sincronizarán en ambos sentidos.\(then) Podés revocar el acceso en cualquiera de los dispositivos."
    }
    public static let pairingIsSafe = "Vincular no comparte archivos. Elegí el contenido en el siguiente paso."

    /// The waiting side after pairing (WIRE.md «Session engine» 3: one proposer per new pair).
    public static func awaitingTitle(_ peerName: String) -> String { "Esperando a que \(peerName) elija qué sincronizar" }
    public static func awaitingDetail(_ peerName: String, appName: String) -> String {
        "Cuando \(peerName) elija, vas a ver acá exactamente qué se sincroniza y cuánto espacio ocupa, para aprobarlo o rechazarlo. Mantené \(appName) abierta en ambos dispositivos."
    }
    public static let chooseHere = "Elegir desde este dispositivo"
    /// The read-only approval of the peer's proposal.
    public static func approvalTitle(_ peerName: String) -> String { "\(peerName) propone sincronizar" }
    public static func approvalDetail(_ peerName: String) -> String {
        "Revisá lo que propone \(peerName). Al aprobar, ambos dispositivos podrán editar, restaurar y eliminar lo seleccionado y la sincronización empieza sola. Quitar el acceso conserva las copias locales."
    }
}

/// Tree rules of «Qué sincronizar»: a folder covers its subtree; unchecking a document inside a selected folder
/// narrows the folder to its checked documents; nested selections count once.
public enum SyncSelectionLogic {
    /// Items in tree order (parents before children, siblings in the given order), with their depth.
    public static func ordered(_ items: [SyncSelectionItem]) -> [(item: SyncSelectionItem, depth: Int)] {
        let ids = Set(items.map(\.id))
        var out: [(SyncSelectionItem, Int)] = []
        func visit(_ parent: WireUUID?, _ depth: Int) {
            for item in items where item.parent == parent || (parent == nil && item.parent.map { !ids.contains($0) } == true) {
                out.append((item, depth))
                visit(item.id, depth + 1)
            }
        }
        visit(nil, 0)
        return out
    }

    public static func descendants(of id: WireUUID, in items: [SyncSelectionItem]) -> [SyncSelectionItem] {
        let children = items.filter { $0.parent == id }
        return children + children.flatMap { descendants(of: $0.id, in: items) }
    }

    public static func ancestors(of id: WireUUID, in items: [SyncSelectionItem]) -> [SyncSelectionItem] {
        guard let parent = items.first(where: { $0.id == id })?.parent,
              let p = items.first(where: { $0.id == parent }) else { return [] }
        return [p] + ancestors(of: p.id, in: items)
    }

    /// The items whose `selected` must flip when the user toggles `id`.
    public static func toggles(for id: WireUUID, in items: [SyncSelectionItem]) -> [WireUUID] {
        guard let item = items.first(where: { $0.id == id }) else { return [] }
        let target = !item.selected
        var flips = [id]
        flips += descendants(of: id, in: items).filter { $0.selected != target }.map(\.id)
        if !target { flips += ancestors(of: id, in: items).filter(\.selected).map(\.id) }
        return flips
    }

    public static func allSelected(_ items: [SyncSelectionItem]) -> Bool {
        !items.isEmpty && items.allSatisfy(\.selected)
    }

    /// «Toda la biblioteca»: select everything, or clear everything when all is selected.
    public static func togglesForAll(_ items: [SyncSelectionItem]) -> [WireUUID] {
        let target = !allSelected(items)
        return items.filter { $0.selected != target }.map(\.id)
    }

    /// Selected items not covered by a selected ancestor (what the scope sentence names).
    public static func roots(_ items: [SyncSelectionItem]) -> [SyncSelectionItem] {
        items.filter { $0.selected && !ancestors(of: $0.id, in: items).contains(where: \.selected) }
    }

    /// Whether the draft grants anything the pair's active grant (`granted` roots) does not cover: an item that is
    /// neither granted nor under a granted ancestor (then both devices approve). Narrowing never expands.
    public static func expands(_ items: [SyncSelectionItem], from granted: Set<WireUUID>) -> Bool {
        items.contains { item in
            item.selected && !granted.contains(item.id) && !ancestors(of: item.id, in: items).contains { granted.contains($0.id) }
        }
    }

    /// Whether saving the draft needs «Revisar acceso» and its scope sheet: a peer's proposal always does (this screen
    /// approves the exact selection), and so does anything beyond the active grant.
    public static func needsReview(_ p: SyncProposalState, granted: Set<WireUUID>) -> Bool {
        (p.approvedRemotely && !p.approvedLocally) || expands(p.incoming + p.outgoing, from: granted)
    }
}

/// The page notice of `SyncScreen`. A route change clears it, except a notice carried across that change: «Guardar sin
/// sincronizar» sets «Sin acceso a documentos…» together with the move to the device page, and clearing on the route
/// change wiped it before it ever showed (fix round 2).
public struct SyncNotices: Equatable {
    public var shown: String?
    public var carried: String?

    public init(shown: String? = nil, carried: String? = nil) {
        self.shown = shown
        self.carried = carried
    }

    public mutating func routeChanged() {
        shown = carried
        carried = nil
    }
}
