import Foundation
import Observation

/// Named UI states shared by both languages (Kotlin `FakeSyncService.Scenario` uses the same names in UPPER_SNAKE).
/// UI tracks use them for previews, snapshots and UI tests; the e2e harness never uses the fake.
public enum SyncFakeScenario: String, CaseIterable, Sendable {
    case off
    case permissionDenied
    case noDevices
    case pairingQR
    case pairingCode
    case proposalEmpty
    /// The PRD storage case: 60 MB free, 50 MB download, 70 MB peak.
    case proposalNoSpace
    case proposalReady
    case syncing
    case upToDate
    case paused
    case unreachable
    case reviewWaiting
    case reviewReady
    case trash
    case unsupportedType
    /// Up to date, with item 12 (a child document or board) outside this device's selection.
    case outOfSelection
    /// Up to date, with item 12 moved out of the pair's selection on the iPad: a detached local copy.
    case scopeExit
    /// Just paired as the scanner: the iPad chooses what to sync and this device waits for its proposal.
    case awaitingProposal
    /// The iPad's proposal, approved there, waiting for this device's read-only «Aprobar» / «Rechazar».
    case proposalFromPeer
}

/// A scripted `SyncService` for UI work, previews and tests. Deterministic: fixed IDs, names, sizes and clock.
/// `perform` applies simple local transitions (the fake peer approves immediately) and records every action.
@Observable
@MainActor
public final class FakeSyncService: SyncService {
    public private(set) var state: SyncServiceState
    public private(set) var actions: [SyncServiceAction] = []
    /// The last approved selection per pair, so «Editar» starts from it.
    private var approved: [SHA256Hex: SyncProposalState] = [:]
    public let scenario: SyncFakeScenario
    public let app: String

    /// Fixed clock: 2026-12-15 12:00:00 UTC.
    nonisolated public static let now = Date(timeIntervalSince1970: 1_797_336_000)
    nonisolated public static let mb = 1_000_000

    nonisolated public static func uuid(_ n: Int) -> WireUUID {
        WireUUID(String(format: "00000000-0000-4000-8000-%012d", n))!
    }

    nonisolated public static func pin(_ n: Int) -> SHA256Hex {
        SHA256Hex(String(repeating: String(format: "%02d", n % 100), count: 32))!
    }

    nonisolated public static let ipad = pin(1)
    nonisolated public static let android = pin(2)

    public init(scenario: SyncFakeScenario, app: String = "libreta") {
        self.scenario = scenario
        self.app = app
        self.state = Self.state(for: scenario, app: app)
    }

    /// Item titles per app; the folder (or parent board) is item 10, its documents 11–12, a top-level document 13.
    nonisolated public static func items(app: String, selected: Bool) -> [SyncSelectionItem] {
        let t = app == "lienzo"
            ? ["Tesis", "Capítulo 1", "Bibliografía", "Ideas sueltas"]
            : ["Primer cuatrimestre", "Física I", "Álgebra", "Diario"]
        return [
            SyncSelectionItem(id: uuid(10), kind: .folder, title: t[0], parent: nil, bytes: 0, selected: selected),
            SyncSelectionItem(id: uuid(11), kind: .document, title: t[1], parent: uuid(10), bytes: 30 * mb,
                              selected: selected),
            SyncSelectionItem(id: uuid(12), kind: .document, title: t[2], parent: uuid(10), bytes: 15 * mb,
                              selected: selected),
            SyncSelectionItem(id: uuid(13), kind: .document, title: t[3], parent: nil, bytes: 5 * mb,
                              selected: selected),
        ]
    }

    nonisolated static func device(_ status: SyncDeviceSummary.Status, documents: Int = 3) -> SyncDeviceSummary {
        SyncDeviceSummary(pin: ipad, name: "iPad", platform: .ipad, status: status,
                          lastContact: now.addingTimeInterval(-3600), documents: documents)
    }

    nonisolated static func proposal(app: String, selected: Bool, freeMB: Int) -> SyncProposalState {
        var p = SyncProposalState(peer: ipad, peerName: "iPad", outgoing: [], incoming: items(app: app, selected: selected),
                                  local: nil, remote: nil, approvedLocally: false, approvedRemotely: false)
        recompute(&p, freeMB: freeMB)
        return p
    }

    /// Download is the selected incoming bytes; peak adds 20 MB of scratch when anything is selected.
    nonisolated static func recompute(_ p: inout SyncProposalState, freeMB: Int) {
        let down = p.incoming.filter(\.selected).map(\.bytes).reduce(0, +) / mb
        let up = p.outgoing.filter(\.selected).map(\.bytes).reduce(0, +) / mb
        let peak = down == 0 ? 0 : down + 20
        p.local = SyncCapacitySummary(deviceName: "Este dispositivo", downloadMB: down, peakMB: peak, freeMB: freeMB,
                                      ready: peak <= freeMB)
        let remotePeak = up == 0 ? 0 : up + 20
        p.remote = SyncCapacitySummary(deviceName: "iPad", downloadMB: up, peakMB: remotePeak, freeMB: 1000,
                                       ready: remotePeak <= 1000)
    }

    nonisolated public static func state(for scenario: SyncFakeScenario, app: String) -> SyncServiceState {
        var s = SyncServiceState(consent: .on)
        switch scenario {
        case .off:
            s.consent = .off
        case .permissionDenied:
            s.consent = .permissionDenied
            s.errors = [SyncUserError(id: uuid(90), code: .permissionDenied)]
        case .noDevices:
            break
        case .pairingQR:
            s.pairing = .showingQR(qrText: "mochila-sync:fake", expiresAt: now.addingTimeInterval(120))
        case .pairingCode:
            s.pairing = .comparingCode(code: SyncSASCode("482913")!, peerName: "iPad")
        case .proposalEmpty:
            s.devices = [device(.noSelection, documents: 0)]
            s.proposals = [proposal(app: app, selected: false, freeMB: 5000)]
        case .proposalNoSpace:
            s.devices = [device(.awaitingApproval, documents: 0)]
            s.proposals = [proposal(app: app, selected: true, freeMB: 60)]
        case .proposalReady:
            s.devices = [device(.awaitingApproval, documents: 0)]
            var p = proposal(app: app, selected: true, freeMB: 5000)
            p.incoming[3].selected = false
            recompute(&p, freeMB: 5000)
            s.proposals = [p]
        case .syncing:
            s.devices = [device(.syncing(bytes: 12 * mb, of: 50 * mb))]
        case .upToDate:
            s.devices = [device(.upToDate)]
            s.synced = Set((10...13).map(uuid))
        case .paused:
            s.paused = true
            s.devices = [device(.pending(documents: 2))]
        case .unreachable:
            s.devices = [device(.unreachable)]
            s.errors = [SyncUserError(id: uuid(91), code: .networkIsolated, peer: ipad)]
        case .reviewWaiting, .reviewReady:
            s.devices = [device(.upToDate)]
            let t = items(app: app, selected: true)[1].title
            s.reviews = [SyncReviewItem(id: uuid(30), doc: uuid(11), title: t, peerName: "iPad",
                                        waiting: scenario == .reviewWaiting, localSummary: "Editado en este dispositivo",
                                        remoteSummary: "Editado en iPad", localEditedAt: now.addingTimeInterval(-1680),
                                        remoteEditedAt: now.addingTimeInterval(-1320))]
        case .trash:
            s.devices = [device(.upToDate)]
            let t = items(app: app, selected: true)[2].title
            s.trash = [SyncTrashItem(doc: uuid(12), title: t, deletedBy: "iPad",
                                     receivedAt: now.addingTimeInterval(-86400),
                                     expiresAt: now.addingTimeInterval(29 * 86400), affected: 1)]
        case .unsupportedType:
            let t = items(app: app, selected: true)[1].title
            s.devices = [device(.error(SyncUserError(id: uuid(92), code: .unsupportedType, peer: ipad, document: t,
                                                     pendingType: "imagen v2")))]
        case .outOfSelection:
            s.devices = [device(.upToDate, documents: 1)]
            s.outOfSelection = [uuid(12): ipad]
        case .scopeExit:
            s.devices = [device(.upToDate, documents: 2)]
            let t = items(app: app, selected: true)[2].title
            s.detached = [SyncDetachedItem(id: uuid(94), doc: uuid(12), title: t, peerName: "iPad")]
        case .awaitingProposal:
            s.devices = [device(.noSelection, documents: 0)]
            s.awaitingProposal = [ipad]
        case .proposalFromPeer:
            s.devices = [device(.noSelection, documents: 0)]
            var p = proposal(app: app, selected: true, freeMB: 5000)
            p.approvedRemotely = true
            s.proposals = [p]
        }
        return s
    }

    public func perform(_ action: SyncServiceAction) async {
        actions.append(action)
        var s = state
        switch action {
        case .setEnabled(let on):
            s.consent = on ? .on : .off
        case .setPaused(let paused):
            s.paused = paused
        case .syncNow(let peer):
            for i in s.devices.indices where peer == nil || s.devices[i].pin == peer {
                s.devices[i].status = .upToDate
                s.devices[i].lastContact = Self.now
            }
        case .startPairing(let method):
            switch method {
            case .showQR:
                s.pairing = .showingQR(qrText: "mochila-sync:fake", expiresAt: Self.now.addingTimeInterval(120))
            case .scannedQR:
                s.pairing = .awaitingPeer(peerName: "iPad")
            case .code:
                s.pairing = .comparingCode(code: SyncSASCode("482913")!, peerName: "iPad")
            }
        case .confirmCode(let matches):
            if matches {
                let d = Self.device(.noSelection, documents: 0)
                s.pairing = .paired(d)
                s.devices.removeAll { $0.pin == d.pin }
                s.devices.append(d)
                s.proposals.removeAll { $0.peer == d.pin }
                s.proposals.append(Self.proposal(app: app, selected: false, freeMB: 5000))
            } else {
                s.pairing = .failed(SyncUserError(id: Self.uuid(93), code: .codeMismatch))
            }
        case .cancelPairing:
            s.pairing = .idle
        case .toggleSelection(let peer, let item, let incoming):
            if let p = s.proposals.firstIndex(where: { $0.peer == peer }) {
                let free = s.proposals[p].local?.freeMB ?? 5000
                if incoming, let i = s.proposals[p].incoming.firstIndex(where: { $0.id == item }) {
                    s.proposals[p].incoming[i].selected.toggle()
                } else if !incoming, let i = s.proposals[p].outgoing.firstIndex(where: { $0.id == item }) {
                    s.proposals[p].outgoing[i].selected.toggle()
                }
                Self.recompute(&s.proposals[p], freeMB: free)
            }
        case .approveSelection(let peer):
            if let p = s.proposals.firstIndex(where: { $0.peer == peer }), s.proposals[p].canApprove {
                let count = (s.proposals[p].incoming + s.proposals[p].outgoing)
                    .filter { $0.selected && $0.kind == .document }.count
                let granted = s.proposals.remove(at: p)
                approved[peer] = granted
                for item in granted.incoming where item.selected { s.outOfSelection[item.id] = nil }
                for i in s.devices.indices where s.devices[i].pin == peer {
                    s.devices[i].status = .upToDate
                    s.devices[i].documents = count
                    s.devices[i].lastContact = Self.now
                }
            }
        case .cancelSelection(let peer):
            s.proposals.removeAll { $0.peer == peer }
        case .revokeAll(let peer):
            for i in s.devices.indices where s.devices[i].pin == peer {
                s.devices[i].status = .noSelection
                s.devices[i].documents = 0
            }
        case .forget(let peer):
            approved[peer] = nil
            s.devices.removeAll { $0.pin == peer }
            s.proposals.removeAll { $0.peer == peer }
        case .resolveReview(let id, _):
            s.reviews.removeAll { $0.id == id && !$0.waiting }
        case .restore(let doc):
            s.trash.removeAll { $0.doc == doc }
        case .dismissError(let id):
            s.errors.removeAll { $0.id == id }
            s.detached.removeAll { $0.id == id }
        case .editSelection(let peer):
            s.awaitingProposal.remove(peer)
            if !s.proposals.contains(where: { $0.peer == peer }), let d = s.devices.first(where: { $0.pin == peer }) {
                var p = approved[peer] ?? Self.proposal(app: app, selected: false, freeMB: 5000)
                p.peerName = d.name
                if approved[peer] == nil, s.outOfSelection.values.contains(peer) {
                    // The outOfSelection scenario keeps only item 11.
                    p.incoming[1].selected = true
                    Self.recompute(&p, freeMB: 5000)
                }
                s.proposals.append(p)
            }
        case .setDuplicateLink(let peer, let remote, let link):
            if let i = s.proposals.firstIndex(where: { $0.peer == peer }) {
                if link { s.proposals[i].linked.insert(remote) } else { s.proposals[i].linked.remove(remote) }
            }
        case .cancelSync(let peer):
            for i in s.devices.indices where s.devices[i].pin == peer {
                if case .syncing = s.devices[i].status {
                    s.devices[i].status = .pending(documents: max(1, s.devices[i].documents))
                }
            }
        }
        state = s
    }
}
