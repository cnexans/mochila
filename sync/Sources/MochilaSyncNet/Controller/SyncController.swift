import Foundation
import MochilaSyncCore
import Observation

// The real `SyncService` behind «Mis dispositivos» in the Apple apps (wave-2 wiring, sync/CONTRACTS.md). The apps
// (App/Shared/Sync/SyncAppHost.swift in Libreta and Lienzo) build one with their store, adapter, Keychain identity,
// Bonjour discovery and the NWConnection connector, and forward their lifecycle (macOS active/resign, iPad
// scenePhase) to `setActive`.
//
// Network activity goes through `SyncLifecycleEngine` only, so the RFC «Consent and lifecycle» guarantees hold here
// too: before consent no identity is created and nothing is browsed, advertised, listened on or connected; in the
// background, while paused or without local-network permission everything stops; while paused «Sincronizar ahora»
// runs one foreground encounter with the named device.

/// Host pieces of a `SyncController`. Everything that touches the network is injected so tests can count calls.
public struct SyncControllerDependencies {
    public var app: String
    /// Sent to the peer while pairing («Mi Mac», «iPad de …»); shown only on the paired device.
    public var deviceName: String
    public var platform: SyncPlatform
    /// The engine store over the host's library connection (`SQLSyncStore(sql: <host SyncSQL>)`). Opening it must
    /// not create tables: `enable()` runs only when the user gives consent.
    public var openStore: () throws -> SyncStore
    /// The app adapter over that store. A throwing factory leaves sync without documents (rounds fail).
    public var makeAdapter: (SyncStore) throws -> SyncAdapter
    public var identity: SyncIdentityProvider
    public var discovery: SyncDiscovery
    public var makeConnector: (SyncLocalIdentity) -> SyncConnector
    public var freeSpace: SyncFreeSpaceProvider
    public var estimator: SyncCapacityEstimator
    /// Private directory for staged objects.
    public var stagingDirectory: URL
    public var lifecycle: SyncLifecycleConfiguration
    /// The endpoint the QR advertises for a bound listener port (default: the first local IPv4 address). The e2e
    /// harness overrides it for emulator NAT (Debug only).
    public var qrEndpoint: (UInt16) -> SyncEndpoint?
    /// Test-environment substitute (Debug, e2e harness only; nil in the product): where the paired device listens when
    /// discovery cannot see it (an emulator behind NAT). Remembered for every trusted peer, so the side that showed
    /// the QR can dial the scanner too.
    public var peerEndpoint: SyncEndpoint? = nil
    /// Code (SAS) pairing on this device (on by default since 2026-12-17; REVIEW.md «Code pairing gate»).
    public var codePairing: Bool = true
    /// How long a round waits for this user's answer to the peer's proposal. Shorter than the session idle timer
    /// (120 s): after it the round ends without declining and the proposal stays on screen; a later «Aprobar» is
    /// kept as approved and reused by the next round, a later «Rechazar» declines it then.
    public var decisionTimeout: TimeInterval = 100
    /// While this device waits for the pairing responder to choose what to sync, how often it asks for a round so a
    /// proposal reaches it even when the other device cannot find it (no discovery). 0 disables it.
    public var awaitingRoundInterval: TimeInterval = 5
    /// Code (SAS) pairing: a connection that accepts whatever key the listener presents (the SAS binds both pins).
    /// The default uses `SyncCodePairingConnector` (the NWConnection connector); tests that wrap the connector replace it.
    public var codeConnect: (SyncConnector, SyncEndpoint) async throws -> SyncTransport = { connector, endpoint in
        guard let c = connector as? SyncCodePairingConnector else { throw SyncPairingError.incompatible }
        return try await c.connectForCodePairing(to: endpoint)
    }
    /// False forces sync off whatever the stored consent says (Lienzo under LIENZO_NO_NETWORK=1).
    public var networkAllowed: Bool
    /// HELLO features this build implements.
    public var features: [String]
    /// How often the controller reads the adapter generation while it may exchange, to turn local edits into
    /// `durableWrite` events (hosts whose store has no write notification). 0 disables it.
    public var changePollInterval: TimeInterval
    public var scheduler: SyncScheduler
    public var diagnostics: SyncDiagnostics
    public var now: @Sendable () -> Date

    public init(app: String, deviceName: String, platform: SyncPlatform, openStore: @escaping () throws -> SyncStore,
                makeAdapter: @escaping (SyncStore) throws -> SyncAdapter, identity: SyncIdentityProvider,
                discovery: SyncDiscovery, makeConnector: @escaping (SyncLocalIdentity) -> SyncConnector,
                freeSpace: SyncFreeSpaceProvider, estimator: SyncCapacityEstimator = SyncDefaultCapacityEstimator(),
                stagingDirectory: URL, lifecycle: SyncLifecycleConfiguration? = nil,
                qrEndpoint: ((UInt16) -> SyncEndpoint?)? = nil, networkAllowed: Bool = true, features: [String] = [],
                changePollInterval: TimeInterval = 3, scheduler: SyncScheduler = SyncDispatchScheduler(), diagnostics: SyncDiagnostics = SyncDiagnostics(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.app = app
        self.deviceName = deviceName
        self.platform = platform
        self.openStore = openStore
        self.makeAdapter = makeAdapter
        self.identity = identity
        self.discovery = discovery
        self.makeConnector = makeConnector
        self.freeSpace = freeSpace
        self.estimator = estimator
        self.stagingDirectory = stagingDirectory
        self.lifecycle = lifecycle ?? SyncLifecycleConfiguration(app: app)
        self.qrEndpoint = qrEndpoint ?? { port in SyncLocalAddress.ipv4().first.map { SyncEndpoint(host: $0, port: port) } }
        self.networkAllowed = networkAllowed
        self.features = features
        self.changePollInterval = changePollInterval
        self.scheduler = scheduler
        self.diagnostics = diagnostics
        self.now = now
    }
}

/// Pins the lifecycle engine trusts, readable from any thread without touching SQLite under the engine lock.
final class SyncPinSet: @unchecked Sendable {
    private let lock = NSLock()
    private var pins: [SHA256Hex] = []
    var all: [SHA256Hex] { lock.withLock { pins } }
    func set(_ new: [SHA256Hex]) { lock.withLock { pins = new.sorted() } }
}

@MainActor
@Observable
public final class SyncController: SyncService {
    public private(set) var state = SyncServiceState()

    @ObservationIgnored public let dependencies: SyncControllerDependencies
    /// Called on the main actor with the documents a round committed locally (the host reloads open editors).
    @ObservationIgnored public var onCommitted: (([WireUUID]) -> Void)?

    @ObservationIgnored private var store: SyncStore?
    @ObservationIgnored private var adapter: SyncAdapter?
    @ObservationIgnored private(set) var engine: SyncLifecycleEngine?
    @ObservationIgnored private var identity: SyncLocalIdentity?
    @ObservationIgnored private var connector: SyncConnector?
    @ObservationIgnored private let pins = SyncPinSet()
    @ObservationIgnored private var active = false
    @ObservationIgnored private var pairing: Pairing?
    @ObservationIgnored private var decisions: [SHA256Hex: CheckedContinuation<Bool, Never>] = [:]
    /// The peer's proposal on screen, live (a round waits in `decisions`) or parked (that round ended unanswered).
    @ObservationIgnored private var offers: [SHA256Hex: SyncScopeProposal] = [:]
    /// Epochs the user rejected after their round ended: declined at the next proposal without asking again.
    @ObservationIgnored private var declined: Set<WireUUID> = []
    /// The transport of each running round (closed to end a round that waits too long for the user).
    @ObservationIgnored private var transports: [SHA256Hex: SyncTransport] = [:]
    @ObservationIgnored private var awaitingRounds: Task<Void, Never>?
    @ObservationIgnored private var sessions: [SHA256Hex: SyncSession] = [:]
    @ObservationIgnored private var progress: [SHA256Hex: (bytes: Int, of: Int)] = [:]
    /// The peer's free space in MB as its last CAPACITY reported it.
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var lastGeneration: Int64?
    @ObservationIgnored private var remoteFree: [SHA256Hex: Int] = [:]
    /// Daily trash retention (`maintainTrash`), started with the engine.
    @ObservationIgnored private var trashMaintenance: Task<Void, Never>?

    private final class Pairing {
        let id = UUID()
        var window: SyncPairingWindow?
        var task: Task<Void, Never>?
        /// The pairing ends at this time whatever its step (a peer that connects and then stalls cannot keep this
        /// device in pairing mode), and nothing is trusted after it.
        var expires: Date = .distantFuture
        var deadline: Task<Void, Never>?
        /// The user's answer to the code comparison or to the device approval.
        var code: CheckedContinuation<Bool, Never>?
        var transport: SyncTransport?
        /// The QR on screen, restored after a responder attempt that failed before presenting its challenge.
        var qrText: String?
        /// Code pairing: this screen looks for the other one and the lower pin dials (Kotlin twin: codeInitiator).
        var byCode = false
        /// The user was asked to compare a code or approve the device: a failure after that ends the pairing.
        var presented = false
    }

    /// Shown after re-pairing an installation that was trusted under another key: the old key and its selections are gone.
    public static func keyChangedMessage(_ name: String) -> String {
        "La identidad de «\(name)» cambió. Se reemplazó la vinculación anterior y sus selecciones."
    }

    /// Shown when the scanned QR is this device's own (its pin equals the local identity's).
    public static let selfPairingMessage = "Este código es de este mismo dispositivo. Escanealo desde el otro dispositivo."

    public init(dependencies: SyncControllerDependencies) {
        self.dependencies = dependencies
        guard dependencies.networkAllowed else { return }
        // Reading consent never creates tables: a library that never enabled sync stays untouched.
        guard let store = try? dependencies.openStore(), (try? store.isEnabled()) == true else { return }
        self.store = store
        if (try? store.consent()) == true {
            do { try startEngine() } catch { report(.transferFailed) }
        }
        refresh()
    }

    /// What the lifecycle policy allows right now (tests and diagnostics).
    public var activity: SyncActivity { engine?.activity ?? [] }

    /// The redacted diagnostics of this controller (copied out by the e2e harness).
    public var diagnosticsLines: [String] { dependencies.diagnostics.recent }

    /// Host lifecycle: macOS `applicationDidBecomeActive` / `applicationWillResignActive`, iPad `scenePhase`.
    public func setActive(_ isActive: Bool) {
        guard active != isActive else { return }
        active = isActive
        if !isActive { closePairing(.idle) }
        engine?.handle(isActive ? .foreground : .background)
        refresh()
    }

    /// Polls the adapter generation while exchange is allowed; a change becomes a debounced `durableWrite`.
    private func updatePoll() {
        let wanted = dependencies.changePollInterval > 0 && activity.contains(.exchange) && adapter != nil
        if !wanted {
            poll?.cancel()
            poll = nil
            return
        }
        guard poll == nil else { return }
        // The baseline is what the engine last exported, taken now: an edit made before the first tick (exchange
        // can start right after a round) still becomes a durableWrite instead of being taken as the baseline.
        if lastGeneration == nil {
            lastGeneration = (try? store?.generationCursor()) ?? (try? adapter?.generation())
        }
        // (Also: a poll task may first run long after it is created on a busy main actor, and seeding from its first
        // read would silently swallow every write made in between — the SyncControllerTests flake.)
        let interval = UInt64(dependencies.changePollInterval * 1e9)
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard let self, !Task.isCancelled else { return }
                guard let g = try? self.adapter?.generation() else { continue }
                if let last = self.lastGeneration, g != last {
                    self.dependencies.diagnostics.record("write", [("poll", .flag(true))])
                    self.localWrite()
                }
                self.lastGeneration = g
            }
        }
    }

    /// The network path changed (the host's path monitor, if any).
    public func networkChanged(available: Bool) { engine?.handle(.networkChanged(available: available)) }

    /// A local write settled (the host's store notification); the engine debounces a round.
    public func localWrite() {
        engine?.handle(.durableWrite)
        // An open «Qué sincronizar» draft takes the roots that write created (fix round 3).
        if state.proposals.contains(where: { !Self.isPeerProposal($0) }) { refresh() }
    }

    // MARK: SyncService

    public func perform(_ action: SyncServiceAction) async {
        switch action {
        case .setEnabled(let on): setEnabled(on)
        case .setPaused(let paused):
            do { try engine?.setPaused(paused) } catch { report(.transferFailed) }
            refresh()
        case .syncNow(let peer):
            let target = peer ?? (state.paused && pins.all.count == 1 ? pins.all.first : nil)
            engine?.handle(.manualSync(peer: target))
            refresh()
        case .startPairing(let method): startPairing(method)
        case .confirmCode(let matches):
            if let c = pairing?.code {
                pairing?.code = nil
                c.resume(returning: matches)
            }
        case .cancelPairing: closePairing(.idle)
        case .toggleSelection(let peer, let item, let incoming): toggle(peer: peer, item: item, incoming: incoming)
        case .approveSelection(let peer): approve(peer: peer)
        case .cancelSelection(let peer): reject(peer: peer)
        case .revokeAll(let peer): revoke(peer: peer)
        case .forget(let peer): forget(peer: peer)
        case .resolveReview(let id, let choice): resolve(review: id, choice: choice)
        case .restore(let doc): restore(doc: doc)
        case .dismissError(let id):
            state.errors.removeAll { $0.id == id }
            state.detached.removeAll { $0.id == id }
        case .editSelection(let peer): edit(peer: peer)
        case .cancelSync(let peer): sessions[peer]?.cancel()
        case .setDuplicateLink(let peer, let remote, let link):
            guard let i = state.proposals.firstIndex(where: { $0.peer == peer }),
                  state.proposals[i].duplicates.contains(where: { $0.remote == remote }) else { return }
            if link { state.proposals[i].linked.insert(remote) } else { state.proposals[i].linked.remove(remote) }
        }
    }

    // MARK: Consent

    private func setEnabled(_ on: Bool) {
        guard dependencies.networkAllowed else { return }
        do {
            if on {
                if store == nil { store = try dependencies.openStore() }
                if engine == nil { try startEngine() }
                try engine?.setConsent(true)
            } else {
                closePairing(.idle)
                try engine?.setConsent(false)
            }
        } catch {
            report(.transferFailed)
        }
        refresh()
    }

    /// Loads the identity (created on first consent), the adapter and the lifecycle engine. Opens nothing: the engine
    /// starts discovery and the listener only once consent and foreground allow it.
    private func startEngine() throws {
        guard let store else { return }
        let settings = SyncStoreLifecycleSettings(store: store)
        // `enable()` creates the engine tables (idempotent); this runs only on the consent path.
        if try !store.isEnabled() { try store.enable() }
        let identity = try dependencies.identity.loadOrCreate(app: dependencies.app)
        let connector = dependencies.makeConnector(identity)
        adapter = try? dependencies.makeAdapter(store)
        pins.set(try store.peers().map(\.pin))
        let runner = SyncControllerRunner(controller: self)
        let pins = self.pins
        let engine = try SyncLifecycleEngine(configuration: dependencies.lifecycle, localPin: identity.pin, settings: settings,
                                             trustedPins: { pins.all }, discovery: dependencies.discovery,
                                             connector: connector, runner: runner, clock: dependencies.scheduler,
                                             diagnostics: dependencies.diagnostics)
        engine.onUntrustedConnection = { [weak self] transport in
            Task { @MainActor in self?.incomingPairing(transport) }
        }
        engine.onChange = { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        self.identity = identity
        self.connector = connector
        self.engine = engine
        if let hint = dependencies.peerEndpoint {
            for pin in pins.all { engine.remember(endpoint: hint, for: pin) }
        }
        if active { engine.handle(.foreground) }
        trashMaintenance?.cancel()
        trashMaintenance = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.maintainTrash()
                try? await Task.sleep(nanoseconds: 86_400 * 1_000_000_000)
            }
        }
    }

    /// PRD/RFC 30-day retention: purges the payloads of synchronized deletions whose retention ended (never while a
    /// review pins the document; the markers stay, no longer restorable). Runs off the main thread at engine start and
    /// daily after. Kotlin twin: SyncController.maintainTrash().
    func maintainTrash() async {
        guard let store, let adapter else { return }
        let now = dependencies.now
        let box = SyncUncheckedBox((store, adapter))
        await Task.detached(priority: .utility) {
            let (store, adapter) = box.value
            let pinned = (try? SyncReviewLedger(store: store, adapter: adapter, now: now).pinnedDocuments()) ?? []
            _ = try? SyncTrashLedger(store: store, adapter: adapter, now: now).maintenance(pinned: pinned)
        }.value
        refresh()
    }

    // MARK: State

    /// Rebuilds the device list and consent from the store and the engine.
    func refresh() {
        var s = state
        let lifecycle = engine?.state
        if let lifecycle, lifecycle.consent {
            s.consent = lifecycle.networkPermission == false ? .permissionDenied : .on
        } else {
            s.consent = .off
        }
        s.paused = lifecycle?.paused ?? false
        // Paired devices stay listed while sync is off (the tables exist once consent was given).
        if let store, engine != nil {
            let peers = (try? store.peers()) ?? []
            let names = SyncDisplayNames.names(peers)
            let roots = (try? adapter?.roots()) ?? []
            s.devices = peers.map { device($0, store: store, name: names[$0.pin], roots: roots) }
            for i in s.proposals.indices where !Self.isPeerProposal(s.proposals[i]) {
                let merged = Self.mergeRoots(s.proposals[i].outgoing, roots: roots)
                if merged != s.proposals[i].outgoing { s.proposals[i].outgoing = merged }
            }
            (s.reviews, s.trash, s.synced) = ledgers(store: store, peers: peers, names: names)
            s.outOfSelection = adapter.flatMap { try? SyncOutOfSelection.compute(store: store, adapter: $0) } ?? [:]
        } else {
            s.devices = []
            (s.reviews, s.trash, s.synced) = ([], [], [])
            s.outOfSelection = [:]
        }
        if s != state { state = s }
        updatePoll()
    }

    private func device(_ peer: SyncPeer, store: SyncStore, name: String? = nil, roots: [SyncRoot]? = nil) -> SyncDeviceSummary {
        let grant = try? store.grant(peer: peer.pin)
        var docs: [WireUUID] = []
        if let grant, grant.state == .active, let adapter {
            docs = (try? adapter.documents(in: grant.outgoing + grant.incoming)) ?? []
        }
        let documents = docs.count
        let roots = roots ?? ((try? adapter?.roots()) ?? [])
        let active = grant?.state == .active ? grant : nil
        let live = (try? store.grants(peer: peer.pin)) ?? []
        let pendingGrant = live.last { $0.state == .proposed }
        let approvedHere = live.contains { $0.state == .approvedLocally }
        let waitingDocs = active == nil ? [] : Self.pendingSet(docs, peer: peer.pin, store: store, adapter: adapter)
        let lines = docs.compactMap { doc -> SyncDocumentLine? in
            // Containers (folders, the library) are listed by the scope line, not as documents; a folder that is also a
            // document (a Lienzo board with sub-boards) is listed, or its state vanished once it gained a child.
            if let r = roots.first(where: { $0.id == doc }), !r.listsAsDocument { return nil }
            let title = roots.first { $0.id == doc }?.title ?? ((try? adapter?.title(doc: doc)) ?? nil) ?? "Documento"
            return SyncDocumentLine(id: doc, title: title, pending: waitingDocs.contains(doc),
                                    inReview: Self.reviewed(peer: peer.pin, store: store).contains(doc))
        }
        let status: SyncDeviceSummary.Status
        if let p = progress[peer.pin] {
            status = .syncing(bytes: p.bytes, of: p.of)
        } else if engine?.state.networkPermission == false {
            // Without Local Network access the peer can never connect: not «En la red local», and the device page
            // carries the Ajustes hint (fix round 2).
            status = .error(SyncUserError(id: SyncIDs.label("permission-denied:" + peer.pin.string), code: .permissionDenied,
                                          peer: peer.pin))
        } else if engine?.hasKeyChanged(peer: peer.pin) == true {
            status = .error(SyncUserError(id: SyncIDs.label("key-changed:" + peer.pin.string), code: .keyChanged, peer: peer.pin))
        } else if let error = state.errors.last(where: { $0.peer == peer.pin }) {
            status = .error(error)
        } else {
            switch grant?.state {
            case nil, .revoked: status = .noSelection
            case .proposed, .approvedLocally: status = .awaitingApproval
            case .active:
                // Never claim a device is current (PRD «First use» 4): off the network it is «Sin conexión» with its
                // last contact; with changes it has not acknowledged, or before the first contact, it is pending.
                let waiting = waitingDocs.count
                if engine?.isUnreachable(peer: peer.pin) == true {
                    status = .unreachable
                } else if waiting > 0 || peer.lastContact == nil {
                    status = .pending(documents: waiting > 0 ? waiting : documents)
                } else {
                    status = .upToDate
                }
            }
        }
        return SyncDeviceSummary(pin: peer.pin, name: name ?? peer.name, platform: peer.platform, status: status,
                                 lastContact: peer.lastContact, documents: documents,
                                 scope: scopeItems(active.map { $0.outgoing + $0.incoming } ?? [], roots: roots),
                                 proposed: scopeItems(pendingGrant?.outgoing ?? [], roots: roots), synchronized: lines,
                                 approvedHere: approvedHere)
    }

    /// Granted roots as selection items, named and typed from the local tree when present.
    private func scopeItems(_ granted: [SyncMessage.SubscribeRoot], roots: [SyncRoot]) -> [SyncSelectionItem] {
        var seen = Set<WireUUID>()
        return granted.filter { seen.insert($0.id).inserted }.map { g in
            if let r = roots.first(where: { $0.id == g.id }) {
                return SyncSelectionItem(id: r.id, kind: r.kind, title: r.title, parent: nil, bytes: r.bytes, selected: true)
            }
            let title = ((try? adapter?.title(doc: g.id)) ?? nil) ?? "Documento"
            return SyncSelectionItem(id: g.id, kind: g.recursive ? .folder : .document, title: title, parent: nil, bytes: 0,
                                     selected: true)
        }
    }

    /// «Revisar versiones», the synchronized «Papelera» and the documents inside some active selection (the
    /// subtree-deletion warning), read from the engine ledgers. Kotlin twin: SyncController.snapshot().
    private func ledgers(store: SyncStore, peers: [SyncPeer], names: [SHA256Hex: String])
        -> ([SyncReviewItem], [SyncTrashItem], Set<WireUUID>) {
        guard let adapter else { return ([], [], []) }
        var authors: [WireUUID: String] = [:]
        for p in peers { authors[p.installation] = names[p.pin] ?? p.name }
        let title = { (doc: WireUUID) in ((try? adapter.title(doc: doc)) ?? nil) ?? "Documento" }
        let reviews = ((try? store.reviews()) ?? []).filter { $0.state != .resolved }.map { v in
            let preview = try? adapter.reviewPreview(v)
            return SyncReviewItem(id: v.id, doc: v.doc, title: preview.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? title(v.doc),
                                  peerName: names[v.peer] ?? "Otro dispositivo", waiting: v.state == .waiting,
                                  localSummary: preview?.localSummary ?? "", remoteSummary: preview?.remoteSummary ?? "",
                                  localEditedAt: preview?.localEditedAt, remoteEditedAt: preview?.remoteEditedAt,
                                  peer: v.peer)
        }
        let ledger = SyncTrashLedger(store: store, adapter: adapter, now: dependencies.now)
        // Expired payloads are not restorable even before the maintenance pass marks them (never listed at 0 days).
        let now = dependencies.now()
        let trash = ((try? ledger.trashed()) ?? []).filter { $0.restorable && now < $0.expiresAt }.map { m in
            // The deletion revision's author: a paired device's installation, or this one (nil).
            let author = (try? store.revision(doc: m.doc, rev: m.deletion))??.author
            return SyncTrashItem(doc: m.doc, title: title(m.doc), deletedBy: author.flatMap { authors[$0] },
                                 receivedAt: m.receivedAt, expiresAt: m.expiresAt, affected: m.affected.count)
        }
        var synced = Set<WireUUID>()
        for p in peers {
            guard let grant = try? store.grant(peer: p.pin), grant.state == .active else { continue }
            let roots = grant.outgoing + grant.incoming
            synced.formUnion(roots.map(\.id))
            synced.formUnion((try? adapter.documents(in: roots)) ?? [])
        }
        return (reviews, trash, synced)
    }

    private func resolve(review id: WireUUID, choice: SyncReviewChoice) {
        guard let store, let adapter, let review = try? store.review(id: id) else { return report(.transferFailed) }
        do {
            _ = try SyncReviewLedger(store: store, adapter: adapter, now: dependencies.now)
                .resolve(id: id, choice: choice, visibility: SyncVisibility(documents: [review.doc]))
            onCommitted?([review.doc])
            engine?.handle(.durableWrite)
        } catch {
            report(.transferFailed, peer: review.peer)
        }
        refresh()
    }

    private func restore(doc: WireUUID) {
        guard let store, let adapter else { return report(.transferFailed) }
        let ledger = SyncTrashLedger(store: store, adapter: adapter, now: dependencies.now)
        do {
            _ = try ledger.restore(doc: doc, visibility: SyncVisibility(documents: [doc]))
            onCommitted?([doc])
            engine?.handle(.durableWrite)
        } catch let e as SyncAdapterError where e == Self.restoreGone {
            // The adapter no longer holds the document (deleted for good here before the sync retention ended): nothing
            // can come back, so its row goes and the notice says why instead of blaming the transfer (review fix 3).
            let title = state.trash.first { $0.doc == doc }?.title ?? "El documento"
            if var marker = try? ledger.marker(doc: doc) {
                marker.restorable = false
                try? store.saveTrashMarker(marker)
            }
            report(.transferFailed, message: SyncController.goneMessage(title))
        } catch {
            report(.transferFailed)
        }
        refresh()
    }

    /// What an adapter throws from `restore(doc:)` when the document is no longer held here (both apps' adapters).
    static let restoreGone = SyncAdapterError(.invalidObject, "restore.doc")

    /// The notice for a restore of a document already deleted for good on this device.
    static func goneMessage(_ title: String) -> String {
        "«\(title)» ya se eliminó definitivamente en este dispositivo. No se puede restaurar."
    }

    /// Documents of the pair whose current local head the peer has not acknowledged, plus local edits not exported yet.
    static func pendingDocuments(_ docs: [WireUUID], peer: SHA256Hex, store: SyncStore, adapter: SyncAdapter?) -> Int {
        pendingSet(docs, peer: peer, store: store, adapter: adapter).count
    }

    static func pendingSet(_ docs: [WireUUID], peer: SHA256Hex, store: SyncStore, adapter: SyncAdapter?) -> Set<WireUUID> {
        guard !docs.isEmpty else { return [] }
        let reviewed = reviewed(peer: peer, store: store)
        var waiting = Set<WireUUID>()
        if let adapter, let cursor = try? store.generationCursor(), let feed = try? adapter.changes(since: cursor) {
            waiting.formUnion(Set(feed.documents).intersection(docs))
        }
        for doc in docs where !waiting.contains(doc) {
            guard let head = (try? store.heads(doc: doc))?.first?.rev else { continue }
            if (try? store.acknowledgedHead(peer: peer, doc: doc)) ?? nil != head { waiting.insert(doc) }
        }
        // A document in an open review waits on the user, not on the next encounter (fix round 2).
        return waiting.subtracting(reviewed)
    }

    /// Documents with an open «Revisar versiones» against `peer`.
    static func reviewed(peer: SHA256Hex, store: SyncStore) -> Set<WireUUID> {
        Set(((try? store.reviews()) ?? []).filter { $0.peer == peer && $0.state != .resolved }.map(\.doc))
    }

    private func report(_ code: SyncUserError.Code, peer: SHA256Hex? = nil, message: String? = nil,
                        document: String? = nil) {
        state.errors.removeAll { $0.code == code && $0.peer == peer }
        state.errors.append(SyncUserError(code: code, peer: peer, message: message, document: document))
    }

    // MARK: Pairing

    private func startPairing(_ method: SyncPairingMethod) {
        closePairing(.idle)
        guard let engine, let identity, let store, engine.state.consent, active else {
            state.pairing = .failed(SyncUserError(code: state.consent == .permissionDenied ? .permissionDenied : .peerNotFound))
            return
        }
        // Local Network access denied (macOS/iPadOS privacy): no listener, so no QR or code window, and a scanner that
        // dials out could never be reached back. Say what fixes it («Permití la red local en Ajustes…») instead of
        // blaming the network or waiting forever (fix round 2).
        if engine.state.networkPermission == false {
            state.pairing = .failed(SyncUserError(code: .permissionDenied))
            return
        }
        let run = Pairing()
        pairing = run
        let expires: Date
        if case .scannedQR(let payload) = method, let e = payload.expires {
            expires = min(e, dependencies.now().addingTimeInterval(SyncPairingWindow.duration))
        } else {
            expires = dependencies.now().addingTimeInterval(SyncPairingWindow.duration)
        }
        run.expires = expires
        run.deadline = Task { [weak self] in
            let wait = max(0, expires.timeIntervalSince(self?.dependencies.now() ?? expires))
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            guard !Task.isCancelled, let self, self.pairing === run else { return }
            self.closePairing(.failed(SyncUserError(code: .pairingExpired)))
        }
        switch method {
        case .showQR:
            let window = SyncPairingWindow(app: dependencies.app, allowsCode: false, now: dependencies.now)
            run.window = window
            run.expires = min(run.expires, window.expires)
            engine.setPairing(true)
            state.pairing = .connecting(peerName: nil)
            run.task = Task { [weak self] in
                guard let self else { return }
                var port: UInt16?
                for _ in 0..<100 {
                    port = engine.listeningPort
                    if port != nil || Task.isCancelled { break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                guard self.pairing === run else { return }
                // The listener never started because Local Network access was denied meanwhile.
                if port == nil, engine.state.networkPermission == false {
                    return self.closePairing(.failed(SyncUserError(code: .permissionDenied)))
                }
                guard let port, let endpoint = self.dependencies.qrEndpoint(port),
                      let text = try? SyncPairingURI.encode(SyncPairingPayload(app: self.dependencies.app, endpoint: endpoint,
                                                                               pin: identity.pin, challenge: window.challenge,
                                                                               expires: window.expires)) else {
                    return self.closePairing(.failed(SyncUserError(code: .networkIsolated)))
                }
                self.dependencies.diagnostics.record("pairing", [("qr", .flag(true))])
                run.qrText = text
                self.state.pairing = .showingQR(qrText: text, expiresAt: window.expires)
                try? await Task.sleep(nanoseconds: UInt64(max(0, window.expires.timeIntervalSince(self.dependencies.now())) * 1e9))
                // A scanner connecting cancels this task (incomingPairing): the wake-up is not an expiry. Without this
                // check the cancelled sleep closed the window before the new pairing task left «showingQR», and the
                // scanner got PAIR_ERROR(EXPIRED).
                guard !Task.isCancelled else { return }
                if self.pairing === run, case .showingQR = self.state.pairing {
                    self.closePairing(.failed(SyncUserError(code: .pairingExpired)))
                }
            }
        case .scannedQR(let payload):
            // The scanning side dials out to the QR's pinned key; it opens no pairing window, so it never accepts
            // untrusted keys and never lifts the pause.
            if payload.pin == identity.pin {
                return closePairing(.failed(SyncUserError(code: .pairingRejected, message: Self.selfPairingMessage)))
            }
            state.pairing = .connecting(peerName: nil)
            let connector = self.connector
            run.task = Task { [weak self] in
                var transport: SyncTransport?
                var used: SyncEndpoint?
                for endpoint in [payload.endpoint] + payload.alternateEndpoints where transport == nil {
                    transport = try? await connector?.connect(to: endpoint, pin: payload.pin)
                    if transport != nil { used = endpoint }
                }
                guard let self, self.pairing === run else { transport?.close(); return }
                guard let transport else { return self.closePairing(.failed(SyncUserError(code: .peerNotFound))) }
                // The endpoint that answered is remembered for rounds (Kotlin twin: `pair(…, used, …)`).
                await self.pair(run, over: transport, method: .scannedQR(payload), store: store, identity: identity,
                                endpoint: used)
            }
        case .code:
            // Code (SAS) pairing (Carlos, 2026-12-17: released without active-interception tests; REVIEW.md records
            // the accepted risk). Both screens open a window that admits code attempts; the lower pin dials the other,
            // the higher one waits for it. The SAS binds both pins and the transcript, and each user confirms the code.
            guard dependencies.codePairing else {
                return closePairing(.failed(SyncUserError(code: .pairingRejected,
                                                          message: "Usá el código QR para vincular este dispositivo.")))
            }
            let window = SyncPairingWindow(app: dependencies.app, allowsCode: true, now: dependencies.now)
            run.window = window
            run.byCode = true
            run.expires = min(run.expires, window.expires)
            engine.setPairing(true)
            state.pairing = .connecting(peerName: nil)
            run.task = Task { [weak self] in
                await self?.codeInitiator(run, window: window, store: store, identity: identity)
            }
        }
    }

    /// Code pairing: dials each discovered service with a connection that learns its key; pairs as the initiator with
    /// the first untrusted device whose pin is higher than this one's. Kotlin twin: `codeInitiator`.
    private func codeInitiator(_ run: Pairing, window: SyncPairingWindow, store: SyncStore, identity: SyncLocalIdentity) async {
        var tried = Set<SyncEndpoint>()
        // A device that refused the connection may open its code screen later (the users rarely tap at the same
        // moment): try it again, at most once a second, until the window closes.
        var retryAt: [SyncEndpoint: Date] = [:]
        while pairing === run, window.isOpen, !Task.isCancelled {
            for service in engine?.discoveredServices ?? [] where !tried.contains(service.endpoint) {
                if let at = retryAt[service.endpoint], at > dependencies.now() { continue }
                // A device answering as responder right now: try again once that attempt is over.
                guard run.transport == nil, let connector else { break }
                guard let t = try? await dependencies.codeConnect(connector, service.endpoint) else {
                    retryAt[service.endpoint] = dependencies.now().addingTimeInterval(1)
                    continue
                }
                tried.insert(service.endpoint)
                guard pairing === run, !Task.isCancelled else { t.close(); return }
                guard run.transport == nil else {
                    t.close()
                    tried.remove(service.endpoint)
                    break
                }
                let trusted = ((try? store.peer(pin: t.peerPin)) ?? nil) != nil
                if t.peerPin == identity.pin || trusted || identity.pin > t.peerPin {
                    t.close()
                    continue
                }
                await pair(run, over: t, method: .code, store: store, identity: identity, endpoint: service.endpoint)
                // Paired, failed or closed; or the attempt dropped before a code was shown and the search goes on.
                guard pairing === run, !run.presented else { return }
                tried.remove(service.endpoint)
                break
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func incomingPairing(_ transport: SyncTransport) {
        guard let run = pairing, run.window != nil, run.transport == nil, let store, let identity else {
            return transport.close()
        }
        if run.byCode {
            // The code initiator keeps looking: this connection may be the other screen probing for the lower pin.
            Task { [weak self] in await self?.pair(run, over: transport, method: .showQR, store: store, identity: identity) }
            return
        }
        run.task?.cancel()
        run.task = Task { [weak self] in
            await self?.pair(run, over: transport, method: .showQR, store: store, identity: identity)
        }
    }

    private func pair(_ run: Pairing, over transport: SyncTransport, method: SyncPairingMethod, store: SyncStore,
                      identity: SyncLocalIdentity, endpoint: SyncEndpoint? = nil) async {
        guard pairing === run, run.transport == nil else { return transport.close() }
        run.transport = transport
        state.pairing = .connecting(peerName: nil)
        do {
            let session = SyncPairingSession(app: dependencies.app, installation: try store.installation(),
                                             window: run.window, now: dependencies.now)
            let delegate = SyncControllerPairingDelegate(controller: self, run: run.id)
            let peer = try await session.pair(over: transport, method: method, local: identity,
                                              deviceName: dependencies.deviceName, platform: dependencies.platform,
                                              delegate: delegate)
            transport.close()
            guard pairing === run else { return }
            // Nothing is trusted once the pairing expired, even if the last frames arrived in time.
            guard dependencies.now() < run.expires else { throw SyncPairingError.expired }
            // The same installation under a new key replaces the old pin and its grants in one transaction, and the
            // user is told (RFC «Never accept a changed key silently»).
            let replaced = try store.peers().filter { $0.installation == peer.installation && $0.pin != peer.pin }.map(\.pin)
            try store.transaction {
                for old in replaced { try store.forget(pin: old) }
                try store.trust(peer)
            }
            // A round already running under a replaced key ends now (security round 1; Kotlin disconnects too).
            for old in replaced { dropLive(peer: old) }
            if !replaced.isEmpty {
                state.errors.removeAll { $0.peer.map(replaced.contains) == true }
                state.errors.append(SyncUserError(code: .keyChanged, peer: peer.pin, message: Self.keyChangedMessage(peer.name)))
                dependencies.diagnostics.record("pairing", [("keyChanged", .peer(peer.pin))])
            }
            pins.set(try store.peers().map(\.pin))
            if let known = endpoint ?? dependencies.peerEndpoint { engine?.remember(endpoint: known, for: peer.pin) }
            dependencies.diagnostics.record("pairing", [("paired", .peer(peer.pin))])
            refresh()
            let summary = device(peer, store: store)
            closePairing(.paired(summary))
            // One proposer per new pair (WIRE.md «Session engine»): the pairing responder (it showed the QR; in code
            // pairing the higher pin, which the other screen dials) chooses what to sync; the initiator waits for that
            // proposal and then approves or rejects it as a whole.
            if Self.proposesAfterPairing(method) {
                edit(peer: peer.pin)
            } else {
                state.awaitingProposal.insert(peer.pin)
                updateAwaitingRounds()
            }
        } catch {
            transport.close()
            guard pairing === run else { return }
            // One bad connection (a wrong challenge, another app, a protocol error before the QR challenge was
            // presented) never ends the user's pairing: only this transport closes, the failure counts, and the QR
            // stays up until the window closes (three failures, expiry, cancel).
            if case .showQR = method, !run.presented, let w = run.window, w.closed == nil, !w.isChallengeSpent, let text = run.qrText {
                run.transport = nil
                state.pairing = .showingQR(qrText: text, expiresAt: w.expires)
                return
            }
            // Code pairing: a probe from the other screen (it closes once it sees it holds the higher pin) or a
            // connection that dropped before either user saw a code keeps looking until the window closes.
            if run.byCode, !run.presented, let w = run.window, w.isOpen, dependencies.now() < run.expires {
                if run.transport === transport { run.transport = nil }
                state.pairing = .connecting(peerName: nil)
                return
            }
            let code: SyncUserError.Code = switch error as? SyncPairingError {
            case .expired?: .pairingExpired
            case .codeMismatch?: .codeMismatch
            case .incompatible?: .incompatibleVersion
            default: .pairingRejected
            }
            closePairing(.failed(SyncUserError(code: code)))
        }
    }

    /// Whether this side of a pairing proposes the first selection: the responder (`.showQR`, used for both the QR
    /// screen and the dialed code screen). The initiator (`.scannedQR`, `.code`) waits. Kotlin twin: same name.
    nonisolated static func proposesAfterPairing(_ method: SyncPairingMethod) -> Bool {
        if case .showQR = method { return true }
        return false
    }

    /// While waiting for a peer's first proposal, asks for a round every `awaitingRoundInterval` (never while paused or
    /// in the background) so the proposal arrives even when the proposer cannot find this device.
    private func updateAwaitingRounds() {
        let interval = dependencies.awaitingRoundInterval
        guard interval > 0, !state.awaitingProposal.isEmpty else {
            awaitingRounds?.cancel()
            awaitingRounds = nil
            return
        }
        guard awaitingRounds == nil else { return }
        awaitingRounds = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1e9))
                guard let self, !Task.isCancelled else { return }
                if self.state.awaitingProposal.isEmpty { self.awaitingRounds = nil; return }
                guard self.active, self.engine?.state.paused == false else { continue }
                for peer in self.state.awaitingProposal.sorted() where self.sessions[peer] == nil {
                    self.engine?.handle(.manualSync(peer: peer))
                }
            }
        }
    }

    fileprivate func confirmCode(_ code: SyncSASCode, peerName: String, run: UUID) async -> Bool {
        guard let p = pairing, p.id == run else { return false }
        p.presented = true
        state.pairing = .comparingCode(code: code, peerName: peerName)
        return await withCheckedContinuation { c in p.code = c }
    }

    /// Each screen asks its user to approve the other device (RFC «Connection lifecycle» 3, WIRE «Pairing» step 3):
    /// showing or scanning the QR is not an approval. The answer comes through `.confirmCode`; cancelling, leaving
    /// the screen or the pairing deadline answers no.
    fileprivate func approvePairing(peerName: String, platform: SyncPlatform, run: UUID) async -> Bool {
        guard let p = pairing, p.id == run else { return false }
        p.presented = true
        state.pairing = .approvingPeer(peerName: peerName, platform: platform)
        let approved = await withCheckedContinuation { c in p.code = c }
        if approved, pairing === p { state.pairing = .awaitingPeer(peerName: peerName) }
        return approved
    }

    private func closePairing(_ next: SyncPairingState) {
        if let run = pairing {
            pairing = nil
            run.window?.cancel()
            run.task?.cancel()
            run.deadline?.cancel()
            run.code?.resume(returning: false)
            run.code = nil
            run.transport?.close()
            engine?.setPairing(false)
        }
        state.pairing = next
    }

    // MARK: Selection

    /// The adapter's roots as selectable items, the library root included («Toda la biblioteca · Incluye contenido
    /// nuevo»). An item is ticked when it, or a recursive ancestor, is granted.
    private func items(_ roots: [SyncRoot], selected: Set<WireUUID>) -> [SyncSelectionItem] {
        let parents = Dictionary(roots.map { ($0.id, $0.parent) }, uniquingKeysWith: { a, _ in a })
        func covered(_ id: WireUUID) -> Bool {
            var next: WireUUID? = id
            var seen = Set<WireUUID>()
            while let n = next, seen.insert(n).inserted {
                if selected.contains(n) { return true }
                next = parents[n] ?? nil
            }
            return false
        }
        return roots.map {
            SyncSelectionItem(id: $0.id, kind: $0.kind, title: $0.title, parent: $0.parent, bytes: $0.bytes,
                              selected: covered($0.id))
        }
    }

    /// Selected items not covered by a selected ancestor: what a grant names (a library or folder covers its subtree).
    static func grantedRoots(_ items: [SyncSelectionItem]) -> [SyncSelectionItem] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return items.filter { item in
            guard item.selected else { return false }
            var next = item.parent
            var seen = Set<WireUUID>()
            while let p = next, seen.insert(p).inserted, let parent = byID[p] {
                if parent.selected { return false }
                next = parent.parent
            }
            return true
        }
    }

    /// Bytes a selection covers: each granted root with everything under it, once. A peer's offer has no tree; its
    /// items carry the sizes ROOTS disclosed.
    /// `inSync`: documents both devices already hold at the same head count 0 (only the grant's delta transfers, PRD
    /// «Before the first transfer»). A container the peer disclosed keeps its whole size (its contents are unknown).
    static func selectionBytes(_ items: [SyncSelectionItem], inSync: @escaping (WireUUID) -> Bool = { _ in false }) -> Int {
        let own = { (i: SyncSelectionItem) in i.kind == .document && inSync(i.id) ? 0 : i.bytes }
        let sizes = SyncRoot.subtreeBytes(items.map {
            SyncRoot(id: $0.id, kind: $0.kind, title: $0.title, parent: $0.parent, bytes: own($0))
        })
        return grantedRoots(items).reduce(0) { $0 + (sizes[$1.id] ?? own($1)) }
    }

    /// True for a document whose local head this peer already holds (its acknowledged head equals ours).
    static func inSync(store: SyncStore?, peer: SHA256Hex) -> (WireUUID) -> Bool {
        { doc in
            guard let store, let head = try? store.heads(doc: doc).first,
                  let ack = try? store.acknowledgedHead(peer: peer, doc: doc) else { return false }
            return head.rev == ack
        }
    }

    private func capacity(_ p: SyncProposalState) -> (SyncCapacitySummary, SyncCapacitySummary) {
        let up = { (bytes: Int) in SyncCapacityEstimate.megabytesUp(bytes) }
        let held = Self.inSync(store: store, peer: p.peer)
        let down = Self.selectionBytes(p.incoming, inSync: held)
        let sent = Self.selectionBytes(p.outgoing, inSync: held)
        // Peak: the staged download plus its final copy plus the safety reserve (the session refines it per plan).
        let reserve = SyncDefaultCapacityEstimator.defaultSafetyReserveBytes
        let free = (try? dependencies.freeSpace.freeBytes()) ?? 0
        let localPeak = SyncCapacityEstimate.selectionPeak(downloadBytes: down, reserveBytes: reserve)
        let local = SyncCapacitySummary(deviceName: "Este dispositivo", downloadMB: up(down), peakMB: up(localPeak),
                                        freeMB: SyncCapacityEstimate.megabytesDown(free), ready: localPeak <= free)
        // The peer checks its own space when it approves and again before every transfer (capacity phase); until a
        // session reports it, its free figure is unknown (nil, «se comprueba al conectar»), never a placeholder.
        let remotePeak = SyncCapacityEstimate.selectionPeak(downloadBytes: sent, reserveBytes: reserve)
        let remoteFreeMB = remoteFree[p.peer]
        let remote = SyncCapacitySummary(deviceName: p.peerName, downloadMB: up(sent), peakMB: up(remotePeak),
                                         freeMB: remoteFreeMB, ready: remoteFreeMB.map { up(remotePeak) <= $0 } ?? true)
        return (local, remote)
    }

    /// The peer's proposal awaiting this user's answer (read-only), as opposed to this device's own draft.
    static func isPeerProposal(_ p: SyncProposalState) -> Bool { p.approvedRemotely && !p.approvedLocally }

    /// A selection action that changed nothing, with why (diagnostics only; the screen shows the state that refused it).
    private func selectionRefused(_ peer: SHA256Hex, _ reason: String) {
        dependencies.diagnostics.record("selection", [("peer", .peer(peer)), ("refused", .code(reason))])
    }

    /// An open draft is not a snapshot: folders and documents created while it is open (the agent CLI, MCP, another
    /// window) join it, unticked unless a ticked folder covers them, and deleted ones leave it; the user's ticks stay.
    static func mergeRoots(_ draft: [SyncSelectionItem], roots: [SyncRoot]) -> [SyncSelectionItem] {
        guard !roots.isEmpty else { return draft }
        let byID = Dictionary(draft.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let parents = Dictionary(roots.map { ($0.id, $0.parent) }, uniquingKeysWith: { a, _ in a })
        func covered(_ id: WireUUID) -> Bool {
            var next = parents[id] ?? nil
            var seen = Set<WireUUID>()
            while let n = next, seen.insert(n).inserted {
                if let d = byID[n] { return d.selected }
                next = parents[n] ?? nil
            }
            return false
        }
        return roots.map { r in
            if var d = byID[r.id] {
                (d.title, d.parent, d.bytes) = (r.title, r.parent, r.bytes)
                return d
            }
            return SyncSelectionItem(id: r.id, kind: r.kind, title: r.title, parent: r.parent, bytes: r.bytes,
                                     selected: covered(r.id))
        }
    }

    private func setProposal(_ p: SyncProposalState) {
        var p = p
        (p.local, p.remote) = capacity(p)
        if let i = state.proposals.firstIndex(where: { $0.peer == p.peer }) { state.proposals[i] = p } else { state.proposals.append(p) }
    }

    private func edit(peer: SHA256Hex) {
        // The peer's proposal on screen is answered first («Aprobar» / «Rechazar»); a draft already open is kept.
        guard decisions[peer] == nil, offers[peer] == nil else { return selectionRefused(peer, "peerProposal") }
        guard let store, let peerRow = try? store.peer(pin: peer) else { return selectionRefused(peer, "unknownPeer") }
        // «Elegir desde este dispositivo»: the user stops waiting and proposes from here (concurrent proposals are
        // serialized by the lower pin).
        if state.awaitingProposal.remove(peer) != nil { updateAwaitingRounds() }
        let grant = (try? store.grants(peer: peer))?.last { $0.state != .revoked }
        let outgoing = Set(grant?.outgoing.map(\.id) ?? [])
        let roots = (try? adapter?.roots()) ?? []
        let incoming = (grant?.incoming ?? []).map { root in
            SyncSelectionItem(id: root.id, kind: root.recursive ? .folder : .document,
                              title: (try? adapter?.title(doc: root.id)) ?? nil ?? "Documento", parent: nil, bytes: 0,
                              selected: true)
        }
        setProposal(SyncProposalState(peer: peer, peerName: peerRow.name, outgoing: items(roots, selected: outgoing),
                                      incoming: incoming, local: nil, remote: nil,
                                      approvedLocally: grant?.state == .approvedLocally, approvedRemotely: false))
    }

    private func toggle(peer: SHA256Hex, item: WireUUID, incoming: Bool) {
        // A proposal from the peer is approved or declined as a whole (both screens confirm the exact selection); this
        // device's own draft always takes the tick, whatever round runs meanwhile (fix round 3: a tick was dropped
        // silently while a round triggered by a write was in flight).
        guard var p = state.proposals.first(where: { $0.peer == peer }) else { return selectionRefused(peer, "noDraft") }
        guard !Self.isPeerProposal(p) else { return selectionRefused(peer, "peerProposal") }
        if incoming {
            if let i = p.incoming.firstIndex(where: { $0.id == item }) { p.incoming[i].selected.toggle() }
        } else if let i = p.outgoing.firstIndex(where: { $0.id == item }) {
            p.outgoing[i].selected.toggle()
        }
        setProposal(p)
    }

    private func approve(peer: SHA256Hex) {
        guard let p = state.proposals.first(where: { $0.peer == peer }), p.canApprove || !(p.incoming + p.outgoing).contains(where: \.selected) else { return }
        if let offer = offers.removeValue(forKey: peer) {
            // «Vincular»: the local document takes the offered ID with a parentless revision, so the round that follows
            // finds two histories and opens «Revisar versiones» (never a silent merge). The rest stay separate.
            if let store, let adapter {
                for c in p.duplicates where p.linked.contains(c.remote) {
                    do { try SyncDuplicates.link(c, store: store, adapter: adapter) } catch { report(.transferFailed, peer: peer) }
                }
            }
            state.proposals.removeAll { $0.peer == peer }
            if let decision = decisions.removeValue(forKey: peer) {
                decision.resume(returning: true)
            } else if let store {
                // The round that showed it ended unanswered: keep the approval (the engine reuses an approved epoch
                // without asking again) and ask for a round now.
                do {
                    let active = try store.grants(peer: peer).first { $0.state == .active }
                    try store.saveGrant(SyncGrant(peer: peer, epoch: offer.epoch, outgoing: active?.outgoing ?? [],
                                                  incoming: Self.offeredRoots(offer), state: .approvedLocally,
                                                  updatedAt: dependencies.now()))
                } catch {
                    report(.transferFailed, peer: peer)
                }
                engine?.handle(.manualSync(peer: peer))
            }
            refresh()
            return
        }
        guard let store else { return }
        let roots = { (items: [SyncSelectionItem]) in
            Self.grantedRoots(items).map { SyncMessage.SubscribeRoot(id: $0.id, recursive: $0.kind != .document) }
                .sorted { $0.id < $1.id }
        }
        let outgoing = roots(p.outgoing), incoming = roots(p.incoming)
        let current = (try? store.grants(peer: peer))?.first { $0.state == .active }
        // By coverage, as the peer's engine judges it: a folder narrowed to some of its documents is a narrowing too
        // (F-148), not an expansion that waits for approval while the peer keeps the whole folder.
        let narrows = current.map { cur in
            adapter.flatMap { try? SyncScopeCoverage.narrows(outgoing: outgoing, incoming: incoming, from: cur, adapter: $0) }
                ?? (Set(outgoing.map(\.id)).isSubset(of: Set(cur.outgoing.map(\.id)))
                    && Set(incoming.map(\.id)).isSubset(of: Set(cur.incoming.map(\.id))))
        } ?? false
        do {
            if outgoing.isEmpty && incoming.isEmpty {
                revoke(peer: peer)
            } else if current != nil && narrows {
                // Narrowing takes effect immediately, without remote approval (RFC «Bilateral grants»).
                try store.saveGrant(SyncGrant(peer: peer, epoch: .random(), outgoing: outgoing, incoming: incoming,
                                              state: .active, updatedAt: dependencies.now()))
            } else {
                try store.saveGrant(SyncGrant(peer: peer, epoch: .random(), outgoing: outgoing, incoming: incoming,
                                              state: .proposed, updatedAt: dependencies.now()))
            }
        } catch {
            report(.transferFailed, peer: peer)
        }
        state.proposals.removeAll { $0.peer == peer }
        refresh()
        engine?.handle(.manualSync(peer: peer))
    }

    /// The roots a proposal offers, in the order the proposer sent them (SUBSCRIBE lists them in ROOTS order).
    static func offeredRoots(_ p: SyncScopeProposal) -> [SyncMessage.SubscribeRoot] {
        p.incoming.map { SyncMessage.SubscribeRoot(id: $0.id, recursive: p.recursive[$0.id] ?? ($0.kind != .document)) }
    }

    /// «Rechazar» a peer's proposal, or «Cancelar» a draft. A proposal whose round already ended is declined when the
    /// peer proposes it again (a round is asked for now so the proposer learns it soon).
    private func reject(peer: SHA256Hex) {
        state.proposals.removeAll { $0.peer == peer }
        guard let offer = offers.removeValue(forKey: peer) else { return }
        if let decision = decisions.removeValue(forKey: peer) {
            decision.resume(returning: false)
        } else {
            declined.insert(offer.epoch)
            engine?.handle(.manualSync(peer: peer))
        }
        refresh()
    }

    /// «Dejar de sincronizar todo» (and approving an empty selection): revokes every live grant with the peer in one
    /// transaction (the active epoch and any pending proposal), stops the running round and, unless paused, runs a
    /// round so the peer receives SCOPE(revoke) now (RFC «Bilateral grants»: revoking takes effect immediately).
    private func revoke(peer: SHA256Hex) {
        guard let store else { return }
        let live = ((try? store.grants(peer: peer)) ?? []).filter { $0.state != .revoked }
        guard !live.isEmpty else { return }
        let now = dependencies.now()
        do {
            try store.transaction {
                for var g in live {
                    g.state = .revoked
                    g.updatedAt = now
                    try store.saveGrant(g)
                }
            }
        } catch {
            report(.transferFailed, peer: peer)
        }
        sessions[peer]?.cancel()
        refresh()
        if engine?.state.paused == false { engine?.handle(.manualSync(peer: peer)) }
    }

    private func forget(peer: SHA256Hex) {
        dropLive(peer: peer)
        state.errors.removeAll { $0.peer == peer }
        do {
            try store?.forget(pin: peer)
            pins.set(try store?.peers().map(\.pin) ?? [])
        } catch {
            report(.transferFailed)
        }
        refresh()
    }

    /// Ends whatever runs under `peer`'s key: its round, its open connections and any pending decision.
    private func dropLive(peer: SHA256Hex) {
        sessions[peer]?.cancel()
        (connector as? SyncDisconnectingConnector)?.disconnect(pin: peer)
        decisions.removeValue(forKey: peer)?.resume(returning: false)
        offers.removeValue(forKey: peer)
        state.awaitingProposal.remove(peer)
        state.proposals.removeAll { $0.peer == peer }
    }

    // MARK: Rounds (called by SyncControllerRunner)

    func sessionContext(peer: SHA256Hex, trigger: SyncRoundTrigger) throws -> SyncSessionContext {
        guard let store, let adapter, let identity else { throw SyncNotImplemented("adapter (\(dependencies.app))") }
        try FileManager.default.createDirectory(at: dependencies.stagingDirectory, withIntermediateDirectories: true)
        let configuration = SyncSessionConfiguration(app: dependencies.app, adapterVersion: adapter.adapterVersion,
                                                     features: dependencies.features, manual: trigger == .manual,
                                                     localPin: identity.pin)
        return SyncSessionContext(configuration: configuration, store: store, adapter: adapter,
                                  estimator: dependencies.estimator, freeSpace: dependencies.freeSpace,
                                  hooks: SyncControllerHooks(controller: self, peer: peer),
                                  stagingDirectory: dependencies.stagingDirectory)
    }

    func sessionStarted(peer: SHA256Hex, session: SyncSession, transport: SyncTransport? = nil) {
        sessions[peer] = session
        transports[peer] = transport
        state.errors.removeAll { $0.peer == peer && $0.code != .accessRevoked }
    }

    func sessionEnded(peer: SHA256Hex, summary: SyncSessionSummary) {
        let last = sessions[peer]?.trace.last
        sessions[peer] = nil
        transports[peer] = nil
        progress[peer] = nil
        // `sync session peer=… end=… sent=n received=n bytesIn=n bytesOut=n [state=…]`: the document (binary) bytes of
        // the session, which the e2e harness reads to check that a repeat moves nothing; a session that did not end
        // done also names the protocol state it stopped in (a code, never an ID), so a failing pair can be diagnosed.
        dependencies.diagnostics.record("session", Self.sessionFields(peer: peer, summary: summary, last: last))
        switch summary.end {
        case .done:
            try? store?.recordContact(pin: peer, at: dependencies.now())
        case .cancelled, .timedOut, .transport:
            break
        case .error(let code):
            report(Self.userError(code), peer: peer)
        }
        let committed = summary.received.filter { $0.value == .committed }.map(\.key)
        if !committed.isEmpty { onCommitted?(committed.sorted()) }
        refresh()
    }

    /// The fields of the `sync session` diagnostics line. Kotlin twin: `SyncController.sessionFields`.
    static func sessionFields(peer: SHA256Hex, summary: SyncSessionSummary,
                              last: SyncSessionState?) -> [(String, SyncDiagnosticValue)] {
        var fields: [(String, SyncDiagnosticValue)] = [
            ("peer", .peer(peer)), ("end", .code(endCode(summary.end))),
            ("sent", .count(summary.sent.count)), ("received", .count(summary.received.count)),
            ("bytesIn", .count(summary.bytesIn)), ("bytesOut", .count(summary.bytesOut)),
        ]
        if summary.end != .done, let last { fields.append(("state", .code(last.rawValue))) }
        return fields
    }

    static func endCode(_ end: SyncSessionSummary.End) -> String {
        switch end {
        case .done: "done"
        case .cancelled: "cancelled"
        case .timedOut: "timedOut"
        case .error(let code): "error." + code.rawValue
        case .transport: "transport"
        }
    }

    func sessionEvent(peer: SHA256Hex, _ event: SyncSessionEvent) {
        switch event {
        case .transferred(_, let bytes, let of):
            progress[peer] = (bytes, of)
            refresh()
        case .capacity(let local, let remote):
            remoteFree[peer] = remote.freeMB
            // A round that cannot transfer for lack of space says so on both devices instead of staying «pendiente».
            if !local.ready {
                report(.noSpace, peer: peer)
            } else if !remote.ready {
                let name = ((try? store?.peer(pin: peer)) ?? nil)?.name ?? "el otro dispositivo"
                report(.noSpace, peer: peer, message: "Sin espacio en \(name). Reducí la selección o liberá espacio en \(name).")
            }
            refresh()
        case .outcome(_, let doc, .incoming, .committed):
            onCommitted?([doc])
            // A scope exit: the document left the pair's selection on the other device; the copy here stays, detached.
            if let store, (try? store.heads(doc: doc))?.first?.kind == .exit, !state.detached.contains(where: { $0.doc == doc }) {
                let name = ((try? store.peer(pin: peer)) ?? nil)?.name ?? "Otro dispositivo"
                let title = ((try? adapter?.title(doc: doc)) ?? nil) ?? "Documento"
                state.detached.append(SyncDetachedItem(id: .random(), doc: doc, title: title, peerName: name))
            }
            refresh()
        case .outcome(_, let doc, let direction, .rejected(let code)) where code == .unsupportedType || code == .noSpace:
            // A plan the peer (or this device) refused per document: the round still ends DONE, so the device would
            // otherwise read «Al día» while that document stays blocked. Name the document (PRD «Compatibility»);
            // the next round clears it at its start and reports it again while it stays blocked.
            let title = ((try? adapter?.title(doc: doc)) ?? nil)
            var message: String?
            if code == .noSpace, direction == .outgoing {
                let name = ((try? store?.peer(pin: peer)) ?? nil)?.name ?? "el otro dispositivo"
                message = "Sin espacio en \(name). Reducí la selección o liberá espacio en \(name)."
            }
            report(Self.userError(code), peer: peer, message: message, document: title)
            refresh()
        case .error(let code, _):
            report(Self.userError(code), peer: peer)
            refresh()
        case .reviewOpened:
            // «Revisar versiones»: a divergent round stored the peer's branch; the snapshot reads the review ledger.
            refresh()
        case .scopeChanged(let epoch, .revoke):
            // Only the peer's statement revokes inside a round (a local «Quitar acceso» writes the store directly):
            // say so instead of silently falling back to «Elegí contenido». A dropped proposal has no row left.
            let name = state.devices.first { $0.pin == peer }?.name ?? "El otro dispositivo"
            let revoked = ((try? store?.grants(peer: peer)) ?? []).contains { $0.epoch == epoch && $0.state == .revoked }
            report(.accessRevoked, message: revoked ? Self.remoteRevoked(name) : Self.remoteDeclined(name))
            refresh()
        default:
            break
        }
    }

    static let alsoHere = "también en este dispositivo: se sincroniza en ambos sentidos"

    /// What the peer offers, as this user approves it. A root whose ID also names something on this device is shown
    /// with the local title and kind (approving it shares this device's copy too, RFC «Bilateral grants»): the peer's
    /// title is never trusted for local content, and the library always reads «Toda la biblioteca». nil when a
    /// declared kind differs from the local one. Kotlin twin: `SyncController.incomingItems`.
    static func incomingItems(_ entries: [SyncMessage.RootEntry], local: [SyncRoot]) -> [SyncSelectionItem]? {
        var out: [SyncSelectionItem] = []
        for e in entries {
            guard let l = local.first(where: { $0.id == e.id }) else {
                out.append(SyncSelectionItem(id: e.id, kind: e.kind, title: e.title, parent: nil, bytes: e.bytes ?? 0,
                                             selected: true))
                continue
            }
            guard l.kind == e.kind else { return nil }
            let title = l.kind == .library ? "Toda la biblioteca" : "\(l.title) (\(alsoHere))"
            out.append(SyncSelectionItem(id: e.id, kind: l.kind, title: title, parent: nil, bytes: e.bytes ?? 0,
                                         selected: true))
        }
        return out
    }

    static func remoteRevoked(_ name: String) -> String { "\(name) quitó el acceso. Las copias locales se conservan." }
    static func remoteDeclined(_ name: String) -> String {
        "\(name) no aprobó la selección. Si le falta espacio, elegí menos contenido."
    }

    static func userError(_ code: SyncErrorCode) -> SyncUserError.Code {
        switch code {
        case .incompatible: .incompatibleVersion
        case .unauthorized: .accessRevoked
        case .unsupportedType: .unsupportedType
        case .noSpace: .noSpace
        case .staleBase, .invalidObject, .protocolViolation: .transferFailed
        }
    }

    /// The peer proposed a selection: show it and wait for «Aprobar» or «Cancelar» on this screen.
    func decide(_ proposal: SyncScopeProposal) async -> Bool {
        guard let store, let peer = try? store.peer(pin: proposal.peer) else { return false }
        if declined.contains(proposal.epoch) { return false }
        let item = { (e: SyncMessage.RootEntry) in
            // ROOTS discloses each root's size, so this device checks its own space before approving (PRD «Before the
            // first transfer»): a download that does not fit keeps «Sin espacio» and cannot be approved.
            SyncSelectionItem(id: e.id, kind: e.kind, title: e.title, parent: nil, bytes: e.bytes ?? 0, selected: true)
        }
        let localRoots = (try? adapter?.roots()) ?? []
        // The engine already rejects a kind that differs from the local root (PROTOCOL); never show one either.
        guard let incoming = Self.incomingItems(proposal.incoming, local: localRoots) else { return false }
        // Only a proposal that is shown is parked in `offers` (fix round 3: one that could not be shown stayed there,
        // and every tick and «Editar» of the draft on screen was refused).
        decisions.removeValue(forKey: proposal.peer)?.resume(returning: false)
        offers[proposal.peer] = proposal
        if state.awaitingProposal.remove(proposal.peer) != nil { updateAwaitingRounds() }
        // PRD «Existing libraries»: preview look-alikes before linking; they stay separate unless the user links them.
        let duplicates = SyncDuplicates.suspected(local: localRoots, remote: proposal.incoming)
        setProposal(SyncProposalState(peer: proposal.peer, peerName: peer.name, outgoing: proposal.outgoing.map(item),
                                      incoming: incoming, local: nil, remote: nil,
                                      approvedLocally: false, approvedRemotely: true, duplicates: duplicates))
        refresh()
        let wait = dependencies.decisionTimeout
        let timeout = Task { [weak self] in
            // Before the session's idle timer (120 s) fires, end the round without declining: the proposal stays on
            // screen (parked in `offers`) and the user's later answer is kept for the next round.
            try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1e9))
            guard !Task.isCancelled, let self else { return }
            self.dependencies.diagnostics.record("decision", [("peer", .peer(proposal.peer)), ("parked", .flag(true))])
            // Closing first: the round's «no» below can no longer reach the peer, so nothing is declined.
            self.transports[proposal.peer]?.close()
            self.decisions.removeValue(forKey: proposal.peer)?.resume(returning: false)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { decisions[proposal.peer] = $0 }
    }
}

/// Bridges the pairing session's delegate calls to the controller's UI state.
final class SyncControllerPairingDelegate: SyncPairingDelegate, @unchecked Sendable {
    weak var controller: SyncController?
    let run: UUID

    init(controller: SyncController, run: UUID) {
        self.controller = controller
        self.run = run
    }

    func confirm(code: SyncSASCode, peerName: String) async -> Bool {
        await controller?.confirmCode(code, peerName: peerName, run: run) ?? false
    }

    func approve(peerName: String, platform: SyncPlatform) async -> Bool {
        await controller?.approvePairing(peerName: peerName, platform: platform, run: run) ?? false
    }
}

/// Runs one session per round for the lifecycle engine.
final class SyncControllerRunner: SyncRoundRunner, @unchecked Sendable {
    struct RoundFailed: Error {}
    weak var controller: SyncController?

    init(controller: SyncController) { self.controller = controller }

    func runRound(peer: SHA256Hex, transport: SyncTransport, trigger: SyncRoundTrigger) async throws {
        guard let controller else { throw RoundFailed() }
        let context = try await controller.sessionContext(peer: peer, trigger: trigger)
        let session = SyncSession(context: context)
        await controller.sessionStarted(peer: peer, session: session, transport: transport)
        let summary = await session.run(over: transport)
        await controller.sessionEnded(peer: peer, summary: summary)
        // A cancelled round (the user's «Cancelar», the peer's CANCEL or a revocation) is no failure to retry with
        // backoff: its changes wait for the next trigger (review round 3).
        if summary.end != .done && summary.end != .cancelled { throw RoundFailed() }
    }
}

final class SyncControllerHooks: SyncSessionHooks, @unchecked Sendable {
    weak var controller: SyncController?
    let peer: SHA256Hex

    init(controller: SyncController, peer: SHA256Hex) {
        self.controller = controller
        self.peer = peer
    }

    func decide(_ proposal: SyncScopeProposal) async -> Bool {
        await controller?.decide(proposal) ?? false
    }

    func event(_ event: SyncSessionEvent) {
        let peer = self.peer
        Task { @MainActor [weak controller] in controller?.sessionEvent(peer: peer, event) }
    }
}

/// Carries the host's store and adapter into a detached task (they are already used from round tasks off the main
/// thread; the engine's capture lock serializes the writes).
private struct SyncUncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
