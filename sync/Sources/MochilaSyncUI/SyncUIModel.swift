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
    /// Whether «Comparar código de verificación» is offered. Off while the real controllers gate code (SAS) pairing
    /// (REVIEW.md); FakeSyncService scenarios turn it on.
    public var codePairing: Bool = false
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
        case .upToDate: return paused ? "Sincronización en pausa" : "Al día con \(d.name)"
        case .unreachable: return "\(d.name) está sin conexión"
        case .awaitingApproval: return "Confirmar en \(d.name)"
        case .noSelection: return "\(d.name) vinculado"
        case .error(let e): return e.code == .unsupportedType ? "Actualización necesaria" : "Revisá \(d.name)"
        }
    }

    /// The line under the status title.
    public static func statusDetail(_ d: SyncDeviceSummary, now: Date) -> String {
        switch d.status {
        case .syncing: return "Mantené ambas apps abiertas."
        case .noSelection: return "Elegí contenido para empezar."
        case .awaitingApproval: return "Abrí la app en \(d.name) y aprobá la selección."
        case .pending(let n):
            return n == 1 ? "1 documento espera el próximo encuentro." : "\(n) documentos esperan el próximo encuentro."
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

    /// «iPad · Descarga 50 MB · Necesita 70 MB · Libres 60 MB»; before the peer reports its space, «Libres: se
    /// comprueba al conectar» (an unknown figure is never shown as zero).
    public static func capacity(_ c: SyncCapacitySummary) -> String {
        let free = c.freeMB.map { "Libres \($0) MB" } ?? unknownFree
        return "\(c.deviceName) · Descarga \(c.downloadMB) MB · Necesita \(c.peakMB) MB · \(free)"
    }

    public static let unknownFree = "Libres: se comprueba al conectar"

    /// «Faltan 10 MB en iPad. Reducí la selección o liberá espacio.» when the device lacks room.
    public static func deficit(_ c: SyncCapacitySummary) -> String? {
        guard !c.ready, c.deficitMB > 0 else { return nil }
        return "Faltan \(c.deficitMB) MB en \(c.deviceName). Reducí la selección o liberá espacio."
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
    public static let pairingIsSafe = "Vincular no comparte archivos. Elegí el contenido en el siguiente paso."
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

    /// Whether the draft grants anything the pair did not have when editing started (then both devices approve).
    public static func expands(_ items: [SyncSelectionItem], from initial: Set<WireUUID>) -> Bool {
        items.contains { $0.selected && !initial.contains($0.id) }
    }
}
