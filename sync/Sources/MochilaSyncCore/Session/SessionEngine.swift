import Foundation

/// Where the engine is while it waits for the peer, and which control messages it accepts there (the explicit
/// transition table of M04). ERROR is accepted everywhere; SCOPE after selection only as `revoke` for the session
/// epoch; binary frames only while fetching, between DATA and END. Anything else is answered with ERROR(PROTOCOL)
/// and the connection closes. Kotlin twin: `SyncSessionState`.
public enum SyncSessionState: String, CaseIterable, Sendable {
    case hello, statement, approval, heads, history, plans, capacity, serving, fetching, done

    public var accepted: Set<SyncMessageType> {
        switch self {
        case .hello: [.hello, .error]
        case .statement: [.roots, .subscribe, .scope, .error]
        case .approval: [.scope, .error]
        case .heads: [.heads, .scope, .error]
        case .history: [.history, .wantHistory, .plan, .objects, .planned, .scope, .error]
        case .plans: [.wantHistory, .plan, .objects, .planned, .scope, .error]
        case .capacity: [.capacity, .scope, .error]
        case .serving: [.want, .committed, .stored, .conflict, .cancel, .scope, .error]
        case .fetching: [.data, .end, .cancel, .scope, .error]
        case .done: [.done, .scope, .error]
        }
    }

    /// States after selection, where SCOPE(revoke) for the session epoch stops the round.
    var afterSelect: Bool { ![.hello, .statement, .approval].contains(self) }
}

/// The session engine (RFC «Session protocol v1», WIRE.md). One instance runs one session over one transport. Both
/// sides run the same code; the TLS initiator's inventory and plans go first. Kotlin twin: `SyncSession` in Session.kt.
public final class SyncSession: SyncSessionEngine {
    public let context: SyncSessionContext
    let clock: SyncClock
    let ids: () -> WireUUID
    private let mailbox = SyncMailbox()
    /// The state of every receive, in order (diagnostics and the transition-table tests).
    public private(set) var trace: [SyncSessionState] = []

    public init(context: SyncSessionContext, clock: SyncClock = SyncSystemClock(),
                ids: @escaping () -> WireUUID = WireUUID.random) {
        self.context = context
        self.clock = clock
        self.ids = ids
    }

    public func run(over transport: SyncTransport) async -> SyncSessionSummary {
        let outbox = SyncOutbox(transport: transport)
        let runner = SessionRunner(session: self, transport: transport, mailbox: mailbox, outbox: outbox)
        let reader = Task { [mailbox] in
            do {
                while let frame = try await transport.receive() { await mailbox.push(.frame(frame)) }
                await mailbox.push(.end)
            } catch {
                await mailbox.push(.failure(error))
            }
        }
        let summary = await runner.run()
        trace = runner.trace
        switch summary.end {
        case .timedOut, .transport: break
        default:
            // The last frames (DONE, ERROR, CANCEL) reach the peer before the connection closes.
            try? await outbox.flush(clock: clock, timeout: context.configuration.idleTimeout)
        }
        transport.close()
        mailbox.cancel()
        reader.cancel()
        return summary
    }

    public func cancel() { mailbox.cancel() }
}

/// Why a session stops early. Internal control flow only.
enum SessionStop: Error {
    case send(SyncErrorCode)
    case remote(SyncErrorCode)
    case transport(SyncTransportError)
    case timedOut
    case cancelled
    case revoked
}

private struct Statement {
    var approved: WireUUID?
    var proposal: (epoch: WireUUID, roots: [SyncMessage.SubscribeRoot], entries: [SyncMessage.RootEntry])?
    var active: (epoch: WireUUID, roots: [SyncMessage.SubscribeRoot])?
    var revoked: WireUUID?
}

private struct IncomingPlan {
    var plan: SyncMessage.Plan
    var objects: [SyncMessage.ObjectEntry]
}

private enum Incoming {
    case message(SyncMessage)
    case binary(Data)
}

final class SessionRunner {
    let session: SyncSession
    let transport: SyncTransport
    let mailbox: SyncMailbox
    let outbox: SyncOutbox
    var trace: [SyncSessionState] = []

    var ctx: SyncSessionContext { session.context }
    var store: SyncStore { ctx.store }
    var adapter: SyncAdapter { ctx.adapter }
    var config: SyncSessionConfiguration { ctx.configuration }
    var peer: SHA256Hex { transport.peerPin }

    var epoch: WireUUID?
    var admission: SyncTypeAdmission?
    var scopeDocs: Set<WireUUID> = []
    /// The agreed effective roots, for admitting documents this device does not hold yet.
    var scopeRoots: [SyncMessage.SubscribeRoot] = []
    /// The peer's HELLO maxBytes: no plan offers it a larger object.
    var peerMaxBytes = Int.max
    var myHeads: [WireUUID: SyncStoredRevision] = [:]
    var theirHeads: [WireUUID: SyncMessage.HeadEntry] = [:]
    var relation: [WireUUID: SyncRevisionRelation] = [:]
    var learned: [WireUUID: [SyncRevisionRecord]] = [:]
    /// WANT_HISTORY requests awaiting an answer: rev -> doc.
    var outstanding: [WireUUID: WireUUID] = [:]
    /// Revisions the peer answered as not held (ERROR(INVALID_OBJECT, rev)); classification treats them as unknown.
    var unavailable: Set<WireUUID> = []
    private var peerPlans: [IncomingPlan] = []
    private var openPlan: IncomingPlan?
    /// Peer plans for documents held here outside this peer's scope: answered ERROR(INVALID_OBJECT, plan) without
    /// fetching anything, and left out of the capacity estimate.
    private var outOfScope: Set<WireUUID> = []
    var peerPlanned = false
    /// True once select() activated a grant in this round.
    var activated = false
    /// Set when the statements named different active epochs with no pending activation (a narrowing by one side).
    /// The two verdicts may then differ; `finish` reconciles them instead of failing the round.
    var realigned = false
    var inFlight: WireUUID?
    var sent: [WireUUID: SyncReceiptOutcome] = [:]
    var received: [WireUUID: SyncReceiptOutcome] = [:]
    var bytesIn = 0
    var bytesOut = 0
    var staging: SyncFileStaging?
    /// Documents an apply of this round changed as a side effect (a parent losing the card of a child deleted here),
    /// with the generation right after that apply. A later plan for such a document is not stale because of it.
    var sideEffects: [WireUUID: Int64] = [:]

    init(session: SyncSession, transport: SyncTransport, mailbox: SyncMailbox, outbox: SyncOutbox) {
        self.session = session
        self.transport = transport
        self.mailbox = mailbox
        self.outbox = outbox
    }

    func event(_ e: SyncSessionEvent) { ctx.hooks.event(e) }

    func summary(_ end: SyncSessionSummary.End) -> SyncSessionSummary {
        SyncSessionSummary(end: end, sent: sent, received: received, bytesIn: bytesIn, bytesOut: bytesOut)
    }

    func run() async -> SyncSessionSummary {
        let s = await runBody()
        discardIfNoGrant()
        return s
    }

    /// RFC «CANCEL(id) discards uncommitted work»: once this peer has no active grant (revoked here, by the peer's
    /// SCOPE(revoke) or by the host between rounds), its pending transfer rows and staged files hold bytes of a
    /// selection that is no longer authorized. They are dropped at the end of every round with that peer, whatever
    /// way the round ended (a revoke mid-transfer stops it before the transfer phase's own sweep).
    private func discardIfNoGrant() {
        guard let staging, let grants = try? store.grants(peer: peer), !grants.contains(where: { $0.state == .active }) else {
            return
        }
        for t in (try? store.pendingTransfers(peer: peer)) ?? [] {
            try? store.removePendingTransfer(plan: t.plan, hash: t.hash)
            staging.remove(t.hash)
        }
        staging.removeOrphans(keeping: [])
    }

    private func runBody() async -> SyncSessionSummary {
        do {
            try await body()
            return summary(.done)
        } catch let stop as SessionStop {
            switch stop {
            case .send(let code):
                event(.error(code, plan: nil))
                try? await send(.error(SyncMessage.ErrorReport(code: code, id: nil)))
                return summary(.error(code))
            case .remote(let code):
                event(.error(code, plan: nil))
                return summary(.error(code))
            case .transport(let e): return summary(.transport(e))
            case .timedOut: return summary(.timedOut)
            case .cancelled:
                if let plan = inFlight { try? await send(.cancel(id: plan)) }
                return summary(.cancelled)
            case .revoked: return summary(.cancelled)
            }
        } catch let e as SyncTransportError {
            return summary(.transport(e))
        } catch {
            // A local store or adapter failure: stop without blaming the peer.
            return summary(.transport(.failed(reason: "local")))
        }
    }

    // MARK: Frames

    /// Queues a control message without waiting for the write (`SyncOutbox`): the engine goes on reading, so two
    /// peers that both send long lists never block each other.
    func send(_ message: SyncMessage) async throws {
        let frame: SyncFrame
        do { frame = try SyncMessageCodec.frame(message) } catch { throw SessionStop.send(.protocolViolation) }
        do { try outbox.post(frame) } catch let e as SyncTransportError { throw SessionStop.transport(e) }
    }

    /// Binary frames wait for their write (and everything queued before them): an object streams from disk only as
    /// fast as the peer reads it. A write stalled for the idle timeout ends the round.
    func sendBinary(_ data: Data) async throws {
        do {
            let seq = try outbox.post(try SyncFrame(kind: .binary, body: data))
            try await outbox.flush(through: seq, clock: session.clock, timeout: config.idleTimeout)
        } catch SyncTransportError.timedOut {
            throw SessionStop.timedOut
        } catch let e as SyncTransportError {
            throw SessionStop.transport(e)
        }
        bytesOut += data.count
    }

    private func receive(_ state: SyncSessionState, binary: Bool = false) async throws -> Incoming {
        trace.append(state)
        var item: SyncMailbox.Item
        repeat {
            // The idle timer only expires while nothing moves either way: a long list of this side's own frames
            // still being written (the peer is reading them) is not idleness.
            let mark = outbox.progress
            item = await mailbox.next(clock: session.clock, timeout: config.idleTimeout)
            if case .timeout = item, outbox.backlogged, outbox.progress != mark { continue }
            break
        } while true
        switch item {
        case .frame(let frame):
            if frame.kind == .binary {
                guard binary else { throw SessionStop.send(.protocolViolation) }
                bytesIn += frame.body.count
                return .binary(frame.body)
            }
            guard let message = try? SyncMessageCodec.decode(frame.body) else { throw SessionStop.send(.protocolViolation) }
            // Inside DATA..END only END, ERROR, CANCEL and SCOPE(revoke) may interrupt the binary frames.
            guard state.accepted.contains(message.type),
                  !(binary && ![.end, .error, .cancel, .scope].contains(message.type)) else {
                throw SessionStop.send(.protocolViolation)
            }
            switch message {
            case .error(let report) where report.code.closesSession || report.id == nil:
                throw SessionStop.remote(report.code)
            case .scope(let s) where state.afterSelect:
                guard s.state == .revoke, s.epoch == epoch else { throw SessionStop.send(.protocolViolation) }
                try revokeLocally(s.epoch)
                throw SessionStop.revoked
            default:
                return .message(message)
            }
        case .end: throw SessionStop.transport(.closed)
        case .failure(let e):
            if e is SyncFrameError { throw SessionStop.send(.protocolViolation) }
            throw SessionStop.transport((e as? SyncTransportError) ?? .failed(reason: "receive"))
        case .timeout: throw SessionStop.timedOut
        case .cancelled: throw SessionStop.cancelled
        }
    }

    private func message(_ state: SyncSessionState) async throws -> SyncMessage {
        guard case .message(let m) = try await receive(state) else { throw SessionStop.send(.protocolViolation) }
        return m
    }

    // MARK: Flow

    private func body() async throws {
        try startup()
        event(.phase(.negotiate))
        try await negotiate()
        event(.phase(.select))
        guard try await select(), let epoch else {
            try await finish(epoch ?? SyncIDs.none)
            return
        }
        // A grant that activated in this round widens what exports may show (adapters disclose only active scopes):
        // capture again so the adapter can re-export what the new scope changes before heads are compared.
        if activated { try captureLocalChanges() }
        event(.phase(.compare))
        try await compare()
        event(.phase(.plan))
        let mine = try await planOutgoing()
        try await send(.planned(epoch: epoch))
        while !peerPlanned { try await handlePlanning(try await message(.plans)) }
        event(.phase(.capacity))
        try await capacity()
        // WIRE «Capacity estimate» 4: each receiver admits the peer's plans in offer order while its running estimate
        // stays ready and answers the rest ERROR(NO_SPACE, plan), so one document too large for this device never
        // blocks the others (in either direction); the deferred ones wait for a later round.
        event(.phase(.transfer))
        let queue: [(SyncMessage.Plan, Bool)] = transport.role == .initiator
            ? mine.map { ($0.plan, true) } + peerPlans.map { ($0.plan, false) }
            : peerPlans.map { ($0.plan, false) } + mine.map { ($0.plan, true) }
        for (plan, outgoing) in queue {
            if outgoing {
                try await serve(mine.first { $0.plan.id == plan.id }!)
            } else if deferred.contains(plan.id) {
                try await send(.error(SyncMessage.ErrorReport(code: .noSpace, id: plan.id)))
                event(.error(.noSpace, plan: plan.id))
                outcome(plan, .incoming, .rejected(.noSpace))
            } else {
                try await fetch(peerPlans.first { $0.plan.id == plan.id }!)
            }
        }
        try dropStalePending()
        try await finish(epoch)
    }

    /// After a full transfer phase: pending rows (and their staged files) whose hash no plan of this round still
    /// needs belong to superseded plans and would otherwise stay on disk forever. Rows a rejected plan still names
    /// are kept so its retry resumes.
    private func dropStalePending() throws {
        let needed = Set(peerPlans.flatMap { $0.objects.map(\.hash) })
        for t in try store.pendingTransfers(peer: peer) where !needed.contains(t.hash) {
            try store.removePendingTransfer(plan: t.plan, hash: t.hash)
            staging?.remove(t.hash)
        }
    }

    private func finish(_ epoch: WireUUID) async throws {
        event(.phase(.finish))
        try await send(.done(epoch: epoch))
        guard case .done(let e) = try await message(.done) else { throw SessionStop.send(.protocolViolation) }
        if e != epoch {
            // Only a narrowing judged differently by the two sides may end with different epochs (each judges coverage
            // over its own documents). Both then revoke, so the pair agrees on «no active selection» in this same
            // round instead of one side keeping an epoch the other dropped.
            guard realigned else { throw SessionStop.send(.protocolViolation) }
            if epoch != SyncIDs.none { try revokeLocally(epoch) }
        }
        try store.recordContact(pin: peer, at: session.clock.now())
    }

    private func startup() throws {
        // One subdirectory per peer: a session's orphan sweep never touches another peer's open files.
        let staging = try SyncFileStaging(directory: ctx.stagingDirectory.appendingPathComponent(String(peer.string.prefix(16))))
        staging.removeOrphans(keeping: Set(try store.pendingTransfers(peer: peer).map(\.hash)))
        self.staging = staging
        try captureLocalChanges()
    }

    /// Exports every document changed since the cursor as a new local revision, unless its content equals the head
    /// (an applied remote revision comes back unchanged and must not echo).
    func captureLocalChanges() throws {
        // Rounds with different peers run at once; two captures of the same change would each export a sibling
        // revision of the same head, and the device would then abandon one that a peer already received.
        try Self.captureLock.withLock { try captureUnlocked() }
    }

    /// Process-wide: every store in this process captures one at a time (capture is short and local).
    static let captureLock = NSLock()

    private func captureUnlocked() throws {
        let feed = try adapter.changes(since: try store.generationCursor())
        let author = try store.installation()
        for doc in feed.documents { _ = try capture(doc, author: author) }
        try store.setGenerationCursor(feed.generation)
    }

    /// Exports `doc` and saves it as a new head unless its content equals the current head. True when it saved one.
    /// `converged`: the incoming revision about to apply. A local change whose content already equals it (the side
    /// effect of applying another document of this round, such as a parent losing the card of a child deleted here)
    /// is not a concurrent edit: nothing is captured and the incoming revision applies as a fast-forward.
    private func capture(_ doc: WireUUID, author: WireUUID, converged: SyncManifest? = nil) throws -> Bool {
        let head = try store.heads(doc: doc).first
        let exported = try adapter.export(doc: doc, rev: session.ids(), parents: head.map { [$0.rev] } ?? [],
                                          author: author, visibility: SyncVisibility(documents: [doc]))
        let m = exported.manifest
        if let c = converged, c.kind == m.kind, c.root == m.root, c.records == m.records, c.affected == m.affected,
           c.group == m.group {
            return false
        }
        if let head, let bytes = try store.manifest(digest: head.digest),
           let old = try? SyncManifestCodec.decode(bytes, expecting: nil),
           old.kind == m.kind, old.root == m.root, old.records == m.records, old.affected == m.affected,
           old.group == m.group {
            return false
        }
        if head == nil && (m.kind == .delete || m.kind == .exit) { return false }
        try store.transaction {
            try store.saveRevision(SyncStoredRevision(doc: doc, rev: m.rev, parents: m.parents, digest: exported.digest,
                                                      kind: m.kind, author: author))
            try store.saveManifest(exported.manifestBytes, digest: exported.digest)
            try store.setHead(doc: doc, rev: m.rev)
        }
        return true
    }

    /// A document this device does not hold yet may be received only when the agreed roots could contain it: listed
    /// itself, or below a recursive root (a Lienzo board selected with its future children may still be a leaf here).
    /// The adapter then judges the validated manifest (`admitsNew`).
    private func couldAdmitNew(_ doc: WireUUID) throws -> Bool {
        scopeRoots.contains { $0.id == doc || $0.recursive }
    }

    private func negotiate() async throws {
        let types = adapter.supportedTypes
        try await send(.hello(SyncMessage.Hello(v: 1, app: config.app, adapter: config.adapterVersion,
                                                features: config.features, types: types, maxBytes: config.maxObjectBytes)))
        guard case .hello(let hello) = try await message(.hello) else { throw SessionStop.send(.protocolViolation) }
        guard hello.v == 1, hello.app == config.app, hello.adapter == config.adapterVersion,
              let admission = try? SyncTypeAdmission(app: config.app, local: types, remote: hello.types) else {
            throw SessionStop.send(.incompatible)
        }
        self.admission = admission
        peerMaxBytes = hello.maxBytes
        guard try store.peer(pin: peer) != nil else { throw SessionStop.send(.unauthorized) }
    }

    // MARK: Select

    private static let pageSize = 200
    /// Default cap on entries one list may accumulate from the peer (OBJECTS of a plan, HEADS, ROOTS, SUBSCRIBE); more
    /// is PROTOCOL before anything else is allocated for it (WIRE «Session engine» 10). The live limits are
    /// `SyncSessionConfiguration.maxPeerEntries` and `maxPeerPlans`.
    static let maxListEntries = SyncSessionConfiguration.defaultMaxPeerEntries

    /// Saturating sum of announced object lengths: a hostile total never traps or wraps.
    static func total(_ objects: [SyncMessage.ObjectEntry]) -> Int {
        objects.reduce(0) { SyncDefaultCapacityEstimator.add($0, $1.bytes) }
    }

    private func pages<T>(_ list: [T]) -> [[T]] {
        guard !list.isEmpty else { return [[]] }
        return stride(from: 0, to: list.count, by: Self.pageSize).map { Array(list[$0..<min(list.count, $0 + Self.pageSize)]) }
    }

    /// Pages of at most `pageSize` entries whose message also fits the JSON frame limit: a page that does not fit is
    /// split in halves (a single entry keeps its own page). Long titles or many entries never make a list unsendable.
    private func pages<T>(_ list: [T], as make: ([T], Bool) -> SyncMessage) -> [[T]] {
        var out: [[T]] = []
        func add(_ page: [T]) {
            if page.count <= 1 || (try? SyncMessageCodec.frame(make(page, false))) != nil { return out.append(page) }
            let mid = page.count / 2
            add(Array(page[..<mid]))
            add(Array(page[mid...]))
        }
        pages(list).forEach(add)
        return out
    }

    /// ROOTS titles are display-only: at most this many UTF-8 bytes go on the wire (cut at a scalar boundary).
    static let maxTitleBytes = 512

    static func displayTitle(_ title: String) -> String {
        guard title.utf8.count > maxTitleBytes else { return title }
        var out = String.UnicodeScalarView()
        var n = 0
        for scalar in title.unicodeScalars {
            n += String(scalar).utf8.count
            if n > maxTitleBytes { break }
            out.append(scalar)
        }
        return String(out)
    }

    static func effective(_ g: SyncGrant) -> [SyncMessage.SubscribeRoot] {
        var byID: [WireUUID: Bool] = [:]
        for r in g.outgoing + g.incoming { byID[r.id] = (byID[r.id] ?? false) || r.recursive }
        return byID.keys.sorted().map { SyncMessage.SubscribeRoot(id: $0, recursive: byID[$0]!) }
    }

    private func entries(_ roots: [SyncMessage.SubscribeRoot]) throws -> [SyncMessage.RootEntry] {
        let all = try adapter.roots()
        let sizes = SyncRoot.subtreeBytes(all)
        return roots.compactMap { r in
            all.first { $0.id == r.id }.map { SyncMessage.RootEntry(id: $0.id, kind: $0.kind, title: Self.displayTitle($0.title),
                                                       bytes: sizes[$0.id].flatMap { $0 > 0 ? $0 : nil }) }
        }
    }

    private func sendStatement(_ grants: [SyncGrant]) async throws {
        if let a = grants.last(where: { $0.state == .approvedLocally }) {
            try await send(.scope(SyncMessage.Scope(epoch: a.epoch, state: .approve)))
        }
        if let p = grants.last(where: { $0.state == .proposed }) {
            let list = try entries(p.outgoing)
            let ids = Set(list.map(\.id))
            let roots = p.outgoing.filter { ids.contains($0.id) }
            proposedRoots[p.epoch] = roots
            let rootPages = pages(list) { .roots(SyncMessage.Roots(entries: $0, last: $1)) }
            for (i, page) in rootPages.enumerated() {
                try await send(.roots(SyncMessage.Roots(entries: page, last: i == rootPages.count - 1)))
            }
            let subPages = pages(roots) { .subscribe(SyncMessage.Subscribe(epoch: p.epoch, roots: $0, last: $1)) }
            for (i, page) in subPages.enumerated() {
                try await send(.subscribe(SyncMessage.Subscribe(epoch: p.epoch, roots: page, last: i == subPages.count - 1)))
            }
            try await send(.scope(SyncMessage.Scope(epoch: p.epoch, state: .propose)))
        }
        if let a = grants.first(where: { $0.state == .active }) {
            let roots = Self.effective(a)
            let subPages = pages(roots) { .subscribe(SyncMessage.Subscribe(epoch: a.epoch, roots: $0, last: $1)) }
            for (i, page) in subPages.enumerated() {
                try await send(.subscribe(SyncMessage.Subscribe(epoch: a.epoch, roots: page, last: i == subPages.count - 1)))
            }
            try await send(.scope(SyncMessage.Scope(epoch: a.epoch, state: .active)))
        } else {
            let revoked = grants.last(where: { $0.state == .revoked })?.epoch ?? SyncIDs.none
            try await send(.scope(SyncMessage.Scope(epoch: revoked, state: .revoke)))
        }
    }

    private func readStatement() async throws -> Statement {
        var st = Statement()
        var rootEntries: [SyncMessage.RootEntry] = []
        var rootsDone = false
        var sub: (epoch: WireUUID, roots: [SyncMessage.SubscribeRoot])?
        var subDone = false
        let bad = SessionStop.send(.protocolViolation)
        while true {
            switch try await message(.statement) {
            case .roots(let r):
                guard !rootsDone, sub == nil, st.proposal == nil, st.active == nil,
                      rootEntries.count + r.entries.count <= config.maxPeerEntries else { throw bad }
                rootEntries += r.entries
                rootsDone = r.last
            case .subscribe(let s):
                guard !subDone, sub == nil || sub!.epoch == s.epoch,
                      (sub?.roots.count ?? 0) + s.roots.count <= config.maxPeerEntries else { throw bad }
                sub = (s.epoch, (sub?.roots ?? []) + s.roots)
                subDone = s.last
                guard Set(sub!.roots.map(\.id)).count == sub!.roots.count else { throw bad }
            case .scope(let s):
                switch s.state {
                case .approve:
                    guard st.approved == nil, st.proposal == nil, sub == nil, !rootsDone else { throw bad }
                    st.approved = s.epoch
                case .propose:
                    guard st.proposal == nil, rootsDone, subDone, let proposed = sub, proposed.epoch == s.epoch,
                          Set(proposed.roots.map(\.id)) == Set(rootEntries.map(\.id)),
                          rootEntries.count == proposed.roots.count
                    else { throw bad }
                    for e in rootEntries where e.kind != .document {
                        guard proposed.roots.first(where: { $0.id == e.id })?.recursive == true else { throw bad }
                    }
                    // A proposed root that names something on this device must declare its local kind: approving it
                    // shares this device's content under that ID too, so a peer cannot relabel the library or a local
                    // folder as an innocuous item (RFC «Bilateral grants»).
                    let local = try adapter.roots()
                    for e in rootEntries {
                        if let l = local.first(where: { $0.id == e.id }), l.kind != e.kind { throw bad }
                    }
                    st.proposal = (s.epoch, proposed.roots, rootEntries)
                    rootEntries = []
                    rootsDone = false
                    subDone = false
                    sub = nil
                case .active:
                    guard subDone, let sub, sub.epoch == s.epoch else { throw bad }
                    st.active = (s.epoch, sub.roots)
                    return st
                case .revoke:
                    guard sub == nil, !rootsDone || st.proposal != nil else { throw bad }
                    st.revoked = s.epoch
                    return st
                }
            default: throw bad
            }
        }
    }

    private func save(_ g: SyncGrant) throws {
        try store.saveGrant(g)
        event(.scopeChanged(epoch: g.epoch, state: g.state == .active ? .active : g.state == .revoked ? .revoke : .approve))
    }

    private func drop(_ g: SyncGrant) throws {
        if let sql = store as? SQLSyncStore {
            try sql.deleteGrant(peer: g.peer, epoch: g.epoch)
        } else {
            var r = g
            r.state = .revoked
            try store.saveGrant(r)
        }
    }

    func revokeLocally(_ e: WireUUID) throws {
        guard var g = try store.grants(peer: peer).first(where: { $0.epoch == e && $0.state == .active }) else { return }
        g.state = .revoked
        g.updatedAt = session.clock.now()
        try save(g)
    }

    /// Exchanges scope statements and runs at most one proposal. Returns true when both sides hold the same active
    /// epoch and inventory may run; `epoch` is then set.
    private func select() async throws -> Bool {
        let grants = try store.grants(peer: peer)
        try await sendStatement(grants)
        let theirs = try await readStatement()
        let now = session.clock.now()
        var active = grants.first { $0.state == .active }
        let pending = grants.filter { $0.state == .proposed || $0.state == .approvedLocally }
        var proceed = false

        func adopt(_ p: SyncGrant) throws {
            var g = p
            g.state = .active
            g.updatedAt = now
            try save(g)
            active = g
            activated = true
        }

        if let t = theirs.active {
            if let a = active, a.epoch == t.epoch {
                proceed = true
            } else if let p = pending.last(where: { $0.epoch == t.epoch }) {
                try adopt(p)
                proceed = true
            } else if let a = active, theirs.approved == a.epoch || theirs.proposal?.epoch == a.epoch {
                proceed = true
            } else if let a = active {
                // Mismatch without a pending activation: a narrowing by one side. The list covered by the other
                // (each root listed there or inside its expansion here) wins; equal coverage picks the lower epoch;
                // otherwise nothing is agreed. This round transfers nothing either way.
                realigned = true
                let mine = Self.effective(a)
                let mineCovered = try covered(mine, by: t.roots), theirsCovered = try peerCovered(t.roots, by: mine)
                if mineCovered && (!theirsCovered || a.epoch < t.epoch) {
                    // Keep mine; the peer adopts it.
                } else if theirsCovered {
                    // Never widen: each adopted root keeps this device's recursion (a root only ever narrows).
                    try adopt(SyncGrant(peer: peer, epoch: t.epoch, outgoing: Self.narrowed(t.roots, to: mine), incoming: [],
                                        state: .active, updatedAt: now))
                    if let sql = store as? SQLSyncStore { try sql.deleteGrant(peer: peer, epoch: a.epoch) }
                } else {
                    try revokeLocally(a.epoch)
                    active = nil
                }
            }
        } else if let a = active {
            if theirs.approved == a.epoch || theirs.proposal?.epoch == a.epoch {
                proceed = true
            } else {
                try revokeLocally(a.epoch)
                active = nil
            }
        }

        // Proposals: the lower pin coordinates when both sides propose; the other proposal waits for a later round.
        let mine = pending.last { $0.state == .proposed && $0.epoch != active?.epoch }
        let other = theirs.proposal.flatMap { $0.epoch != active?.epoch ? $0 : nil }
        var runMine = mine != nil, runTheirs = other != nil
        if runMine && runTheirs {
            if let me = config.localPin { runMine = me < peer; runTheirs = !runMine } else { runMine = false; runTheirs = false }
        }
        let bad = SessionStop.send(.protocolViolation)
        if runMine, let p = mine {
            guard case .scope(let s) = try await message(.approval), s.epoch == p.epoch else { throw bad }
            if s.state == .approve {
                try await send(.scope(SyncMessage.Scope(epoch: p.epoch, state: .approve)))
                try await send(.scope(SyncMessage.Scope(epoch: p.epoch, state: .active)))
                guard case .scope(let a) = try await message(.approval), a.epoch == p.epoch, a.state == .active else { throw bad }
                try adopt(SyncGrant(peer: peer, epoch: p.epoch, outgoing: proposedRoots[p.epoch] ?? p.outgoing,
                                    incoming: active?.incoming ?? p.incoming,
                                    state: .active, updatedAt: now))
                proceed = true
            } else if s.state == .revoke {
                try drop(p)
                event(.scopeChanged(epoch: p.epoch, state: .revoke))
            } else {
                throw bad
            }
        } else if runTheirs, let p = other {
            let prior = pending.last { $0.epoch == p.epoch && $0.state == .approvedLocally }
            let approved: Bool
            if let prior, prior.incoming == p.roots {
                approved = true
            } else {
                let proposal = SyncScopeProposal(peer: peer, epoch: p.epoch, incoming: p.entries,
                                                 outgoing: try entries(active?.outgoing ?? []),
                                                 recursive: Dictionary(uniqueKeysWithValues: p.roots.map { ($0.id, $0.recursive) }))
                approved = await ctx.hooks.decide(proposal)
            }
            if approved {
                let g = SyncGrant(peer: peer, epoch: p.epoch, outgoing: active?.outgoing ?? [], incoming: p.roots,
                                  state: .approvedLocally, updatedAt: now)
                try save(g)
                try await send(.scope(SyncMessage.Scope(epoch: p.epoch, state: .approve)))
                guard case .scope(let s) = try await message(.approval), s.epoch == p.epoch else { throw bad }
                if s.state == .approve {
                    guard case .scope(let a) = try await message(.approval), a.epoch == p.epoch, a.state == .active else { throw bad }
                    try await send(.scope(SyncMessage.Scope(epoch: p.epoch, state: .active)))
                    try adopt(g)
                    proceed = true
                } else if s.state == .revoke {
                    try drop(g)
                } else {
                    throw bad
                }
            } else {
                if let prior { try drop(prior) }
                try await send(.scope(SyncMessage.Scope(epoch: p.epoch, state: .revoke)))
            }
        }
        epoch = active?.epoch
        if proceed, let active {
            scopeRoots = Self.effective(active)
            scopeDocs = Set(try adapter.documents(in: scopeRoots)).union(try deletedShared())
        }
        return proceed && active != nil
    }

    /// Documents whose local head is a deletion or a scope exit and that this peer already acknowledged a revision of.
    /// An adapter stops listing a deleted document, or one that left the shared selection (a Lienzo board moved under
    /// an unselected parent), under its roots; the deletion or exit must still be compared and sent (and the peer's
    /// revisions for it compared, not refused as outside the scope), on both sides of the pair.
    ///
    /// Review round 3: a deletion whose revision last acknowledged by this peer is an `exit` is left out. The document
    /// left the pair's scope at that exit, so deleting the detached copy (or the original under its private parent)
    /// stays local (RFC «Lienzo moves across grants», source only). The exit head itself stays in scope, so a later
    /// move back into the selection still fast-forwards from it.
    func deletedShared() throws -> Set<WireUUID> {
        let rows = try store.sql.query("""
            SELECT a.doc AS doc FROM mochila_sync_acks a JOIN mochila_sync_heads h ON h.doc = a.doc
            JOIN mochila_sync_revisions r ON r.doc = h.doc AND r.rev = h.rev
            LEFT JOIN mochila_sync_revisions k ON k.doc = a.doc AND k.rev = a.rev
            WHERE a.peer = ? AND (r.kind = 'exit' OR (r.kind = 'delete' AND (k.kind IS NULL OR k.kind != 'exit')))
            """, [.text(peer.string)])
        return Set(rows.compactMap { $0.text("doc").flatMap(WireUUID.init) })
    }

    /// A deletion or exit recorded for a document the adapter never held (WIRE «Reconciliation» 1): only the engine
    /// knows it. It is not «held outside the scope» for any peer.
    func engineOnlyDeletion(_ doc: WireUUID) throws -> Bool {
        guard let h = try store.heads(doc: doc).first, h.kind == .delete || h.kind == .exit else { return false }
        return try adapter.title(doc: doc) == nil
    }

    /// Each root of `list` is named in `other`, recursive there whenever it is recursive here (a peer can never widen
    /// a root to recursive through a narrowing), or is a non-recursive document inside `other`'s expansion here.
    /// A recursive root is never judged through this device's own documents.
    func covered(_ list: [SyncMessage.SubscribeRoot], by other: [SyncMessage.SubscribeRoot]) throws -> Bool {
        try SyncScopeCoverage.covered(list, by: other, adapter: adapter)
    }

    /// `covered` for the peer's narrowed list: a non-recursive root naming a document this device has never held
    /// (no engine head and not listed by the adapter) also counts. The peer created or received it inside the shared
    /// roots after this device's last round with it, so only the peer can judge where it lies; adopting it never
    /// widens what this device sends (it holds nothing under that root).
    func peerCovered(_ list: [SyncMessage.SubscribeRoot], by other: [SyncMessage.SubscribeRoot]) throws -> Bool {
        if try covered(list, by: other) { return true }
        let docs = Set(try adapter.documents(in: other))
        return try list.allSatisfy { r in
            if Self.coveredByName([r], by: other) || (!r.recursive && docs.contains(r.id)) { return true }
            guard !r.recursive else { return false }
            return try store.heads(doc: r.id).isEmpty && !(try adapter.documents(in: [r]).contains(r.id))
        }
    }

    static func coveredByName(_ list: [SyncMessage.SubscribeRoot], by other: [SyncMessage.SubscribeRoot]) -> Bool {
        let recursive = Dictionary(other.map { ($0.id, $0.recursive) }, uniquingKeysWith: { $0 || $1 })
        return list.allSatisfy { r in recursive[r.id].map { $0 || !r.recursive } ?? false }
    }

    /// The peer's narrowed roots with each recursive flag capped by this device's own root of the same ID.
    static func narrowed(_ theirs: [SyncMessage.SubscribeRoot], to mine: [SyncMessage.SubscribeRoot]) -> [SyncMessage.SubscribeRoot] {
        theirs.map { r in
            SyncMessage.SubscribeRoot(id: r.id, recursive: r.recursive && (mine.first { $0.id == r.id }?.recursive ?? true))
        }
    }

    /// True while the session epoch is still this device's active grant (rechecked before every blob request).
    func epochStillActive() throws -> Bool {
        try store.grants(peer: peer).contains { $0.state == .active && $0.epoch == epoch }
    }

    /// Stops the round after a local narrowing or revocation: cancels the plan in flight and tells the peer.
    func stopForLocalScopeChange() async throws -> Never {
        let grants = try store.grants(peer: peer)
        if let epoch, !grants.contains(where: { $0.state == .active }) {
            try? await send(.scope(SyncMessage.Scope(epoch: epoch, state: .revoke)))
        }
        if let plan = inFlight { try? await send(.cancel(id: plan)); inFlight = nil }
        throw SessionStop.revoked
    }

    // MARK: Compare

    private func compare() async throws {
        for doc in scopeDocs { if let h = try store.heads(doc: doc).first { myHeads[doc] = h } }
        let list = myHeads.keys.sorted().map { d -> SyncMessage.HeadEntry in
            let h = myHeads[d]!
            return SyncMessage.HeadEntry(doc: d, rev: h.rev, kind: h.kind, digest: h.digest)
        }
        let headPages = pages(list) { .heads(SyncMessage.Heads(entries: $0, last: $1)) }
        for (i, page) in headPages.enumerated() {
            try await send(.heads(SyncMessage.Heads(entries: page, last: i == headPages.count - 1)))
        }
        var done = false
        var count = 0
        while !done {
            guard case .heads(let h) = try await message(.heads) else { throw SessionStop.send(.protocolViolation) }
            count += h.entries.count
            guard count <= config.maxPeerEntries else { throw SessionStop.send(.protocolViolation) }
            for e in h.entries where theirHeads[e.doc] == nil {
                // A document this device holds outside the scope is ignored: never compared, sent or accepted.
                if !scopeDocs.contains(e.doc), try !store.heads(doc: e.doc).isEmpty {
                    // Review round 3: a deletion this device recorded without ever holding the document (relayed by a
                    // third device) is no held document. The peer advertises it inside the agreed roots, so it holds
                    // that revision: recorded as acknowledged, the deletion joins this pair's scope from the next round
                    // and is offered as a fast-forward instead of the peer's copy being refused every round.
                    if try couldAdmitNew(e.doc), try engineOnlyDeletion(e.doc) {
                        try store.setAcknowledgedHead(peer: peer, doc: e.doc, rev: e.rev)
                    }
                    continue
                }
                theirHeads[e.doc] = e
            }
            done = h.last
        }
        var open = myHeads.keys.filter { d in theirHeads[d].map { $0.rev != myHeads[d]!.rev } ?? false }.sorted()
        for d in myHeads.keys where theirHeads[d]?.rev == myHeads[d]!.rev {
            relation[d] = .same
            try store.setAcknowledgedHead(peer: peer, doc: d, rev: myHeads[d]!.rev)
        }
        while !open.isEmpty {
            var requests: [SyncMessage.DocRevision] = []
            var still: [WireUUID] = []
            for d in open {
                let local = myHeads[d]!, remote = theirHeads[d]!
                var records = try store.ancestry(doc: d, from: local.rev, budget: config.historyBudget)
                records += try store.ancestry(doc: d, from: remote.rev, budget: config.historyBudget)
                records += learned[d] ?? []
                let r = SyncRevisionGraph.classify(local: local.ref, remote: SyncRevisionRef(rev: remote.rev, digest: remote.digest),
                                                   records: records, budget: config.historyBudget)
                if case .needsHistory(let missing) = r {
                    let ask = missing.filter { !unavailable.contains($0) }
                    if ask.isEmpty {
                        // The peer does not hold the missing ancestry (a relay that received the document new):
                        // the base cannot be verified, so this document goes to review instead of failing the round.
                        relation[d] = .unknownBase(.budget)
                    } else {
                        requests += ask.map { SyncMessage.DocRevision(doc: d, rev: $0) }
                        still.append(d)
                    }
                } else {
                    relation[d] = r
                }
            }
            open = still
            guard !requests.isEmpty else { break }
            try await askHistory(requests)
        }
        try await fetchNewAncestry()
    }

    /// At most this many WANT_HISTORY requests are outstanding: replies are drained between windows, so neither side
    /// blocks in send() while the other stops reading (large first syncs).
    static let historyWindow = 64
    /// The ancestry walk of new documents asks for at most `historyBudget` times this many revisions per round.
    static let newAncestryFactor = 4

    private func askHistory(_ requests: [SyncMessage.DocRevision]) async throws {
        for r in requests {
            while outstanding.count >= Self.historyWindow { try await handlePlanning(try await message(.history)) }
            outstanding[r.rev] = r.doc
            try await send(.wantHistory(r))
        }
        while !outstanding.isEmpty { try await handlePlanning(try await message(.history)) }
    }

    /// A document this device does not hold yet arrives with its ancestry (up to the per-round bound), so this device
    /// can later answer WANT_HISTORY for it as a relay and classify a fast-forward from a peer that holds an older
    /// revision (multi-hop). Revisions the peer does not hold end the walk on that branch.
    ///
    /// Memory is bounded before allocation: only documents the agreed roots could admit are walked, and the whole walk
    /// asks for at most `historyBudget * newAncestryFactor` revisions per round, however many documents the peer
    /// advertises. Documents past the bound arrive without ancestry, as from an older relay (a later fast-forward
    /// through them may become an unknown base and a review).
    private func fetchNewAncestry() async throws {
        let cap = config.historyBudget * Self.newAncestryFactor
        var count: [WireUUID: Int] = [:]
        var frontier: [SyncMessage.DocRevision] = Array(theirHeads.keys.sorted().compactMap { d in
            guard myHeads[d] == nil, (try? store.heads(doc: d).isEmpty) == true, (try? couldAdmitNew(d)) == true else { return nil }
            return SyncMessage.DocRevision(doc: d, rev: theirHeads[d]!.rev)
        }.prefix(cap))
        var total = frontier.count
        var asked: Set<WireUUID> = Set(frontier.map(\.rev))
        for r in frontier { count[r.doc] = 1 }
        while !frontier.isEmpty {
            let before = Set(learned.values.joined().map(\.rev))
            try await askHistory(frontier)
            frontier = []
            for d in learned.keys.sorted() {
                for record in learned[d]! where !before.contains(record.rev) {
                    for parent in record.parents where count[d, default: 0] < config.historyBudget && total < cap {
                        guard asked.insert(parent).inserted,
                              try store.ancestry(doc: d, from: parent, budget: 1).isEmpty else { continue }
                        count[d, default: 0] += 1
                        total += 1
                        frontier.append(SyncMessage.DocRevision(doc: d, rev: parent))
                    }
                }
            }
        }
    }

    /// Handles what may arrive while comparing and planning: HISTORY answers, WANT_HISTORY requests and the peer's
    /// PLAN, OBJECTS and PLANNED, which are queued.
    private func handlePlanning(_ m: SyncMessage) async throws {
        let bad = SessionStop.send(.protocolViolation)
        switch m {
        case .history(let h):
            guard outstanding[h.rev] == h.doc else { throw bad }
            outstanding[h.rev] = nil
            learned[h.doc, default: []].append(SyncRevisionRecord(rev: h.rev, parents: h.parents, digest: h.digest))
        case .error(let e):
            // ERROR(INVALID_OBJECT, rev): the peer does not hold that revision (WIRE «Revision graph» 6).
            guard e.code == .invalidObject, let rev = e.id, outstanding.removeValue(forKey: rev) != nil else { throw bad }
            unavailable.insert(rev)
        case .wantHistory(let w):
            guard scopeDocs.contains(w.doc) else { throw SessionStop.send(.unauthorized) }
            guard let r = try store.ancestry(doc: w.doc, from: w.rev, budget: 1).first else {
                // A relay may hold a document without part of its ancestry: say so instead of closing the session.
                try await send(.error(SyncMessage.ErrorReport(code: .invalidObject, id: w.rev)))
                return
            }
            try await send(.history(SyncMessage.History(doc: w.doc, rev: r.rev, parents: r.parents, digest: r.digest)))
        case .plan(let p):
            guard openPlan == nil, p.epoch == epoch, p.mode == .apply || p.base != nil,
                  !peerPlans.contains(where: { $0.plan.id == p.id }), !peerPlanned,
                  peerPlans.count < config.maxPeerPlans else { throw bad }
            if !scopeDocs.contains(p.doc) {
                if try !store.heads(doc: p.doc).isEmpty {
                    // A document held here outside this peer's scope: the sender sees it inside (a move one side has
                    // not received yet, often through a third device). Refused per plan in the transfer phase, never
                    // by closing the round, which would block the rest of the shared selection on every later round.
                    outOfScope.insert(p.id)
                } else if try !couldAdmitNew(p.doc) {
                    // A new document no agreed root could contain.
                    throw SessionStop.send(.unauthorized)
                }
            }
            openPlan = IncomingPlan(plan: p, objects: [])
        case .objects(let o):
            guard var open = openPlan, open.plan.id == o.id,
                  open.objects.count + o.entries.count <= config.maxPeerEntries else { throw bad }
            open.objects += o.entries
            guard Set(open.objects.map(\.hash)).count == open.objects.count else { throw bad }
            if o.last {
                peerPlans.append(open)
                openPlan = nil
                event(.planned(plan: open.plan.id, doc: open.plan.doc, direction: .incoming, mode: open.plan.mode,
                               bytes: Self.total(open.objects)))
            } else {
                openPlan = open
            }
        case .planned(let e):
            guard e == epoch, openPlan == nil, !peerPlanned else { throw bad }
            peerPlanned = true
        default: throw bad
        }
    }

    // MARK: Plan

    struct OutgoingPlan {
        var plan: SyncMessage.Plan
        var manifest: SyncManifest
        var manifestBytes: Data
        var objects: [SyncMessage.ObjectEntry]
    }

    private func planOutgoing() async throws -> [OutgoingPlan] {
        guard let epoch else { return [] }
        let author = try store.installation()
        var out: [OutgoingPlan] = []
        for d in try Self.ordered(myHeads.keys.sorted(), by: adapter) {
            let head = myHeads[d]!
            let base = theirHeads[d]?.rev
            if base != nil {
                switch relation[d] {
                case .descendant?, .divergent?, .unknownBase?: break
                default: continue
                }
            } else if try store.acknowledgedHead(peer: peer, doc: d) != nil {
                // The peer holds this document (it acknowledged a revision) but no longer advertises it: it left the
                // peer's scope (a board moved out of the shared subtree there). The peer would refuse the plan with
                // UNAUTHORIZED and close the round, so it is not offered (RFC «Lienzo moves across grants», source only).
                continue
            }
            guard let bytes = try store.manifest(digest: head.digest),
                  let manifest = try? SyncManifestCodec.decode(bytes, expecting: nil) else { continue }
            var sizes: [SHA256Hex: Int] = [:]
            for r in manifest.records {
                sizes[r.hash] = r.bytes
                for a in r.assets { sizes[a.hash] = a.bytes }
            }
            sizes[head.digest] = nil
            let objects = [SyncMessage.ObjectEntry(hash: head.digest, bytes: bytes.count)]
                + sizes.keys.sorted().map { SyncMessage.ObjectEntry(hash: $0, bytes: sizes[$0]!) }
            // Divergence (or an unverifiable base) goes to review on both sides (RFC «Durable review»): each side
            // offers its branch as a review-mode plan, which the peer stores as the review's remote input (STORED).
            let mode: SyncPlanMode
            switch relation[d] {
            case .divergent?, .unknownBase?: mode = base == nil ? .apply : .review
            default: mode = .apply
            }
            let plan = SyncMessage.Plan(id: SyncIDs.plan(author: author, doc: d, base: base, head: head.rev, mode: mode),
                                        doc: d, base: base, head: head.rev, epoch: epoch, manifestHash: head.digest,
                                        bytes: bytes.count, requiredTypes: manifest.requiredTypes, mode: mode)
            if objects.contains(where: { $0.bytes > peerMaxBytes }) {
                // The peer announced a smaller object limit: never offer it; report it locally instead.
                outcome(plan, .outgoing, .rejected(.invalidObject))
                continue
            }
            out.append(OutgoingPlan(plan: plan, manifest: manifest, manifestBytes: bytes, objects: objects))
        }
        for p in out {
            try await send(.plan(p.plan))
            let objectPages = pages(p.objects) { .objects(SyncMessage.Objects(id: p.plan.id, entries: $0, last: $1)) }
            for (i, page) in objectPages.enumerated() {
                try await send(.objects(SyncMessage.Objects(id: p.plan.id, entries: page, last: i == objectPages.count - 1)))
            }
            try (store as? SQLSyncStore)?.savePlan(SyncStoredPlan(plan: p.plan, peer: peer, direction: .outgoing, state: "queued"))
            event(.planned(plan: p.plan.id, doc: p.plan.doc, direction: .outgoing, mode: p.plan.mode,
                           bytes: Self.total(p.objects)))
        }
        return out
    }

    /// The adapter's plan order (containers before their contents, contents' deletions before their container's), kept
    /// a permutation of `docs`: unknown IDs are dropped and anything the adapter left out follows in UUID order.
    static func ordered(_ docs: [WireUUID], by adapter: SyncAdapter) throws -> [WireUUID] {
        let all = Set(docs)
        var seen = Set<WireUUID>()
        let first = try adapter.planOrder(docs).filter { all.contains($0) && seen.insert($0).inserted }
        return first + docs.filter { !seen.contains($0) }
    }

    func heldBytes(_ hash: SHA256Hex, _ bytes: Int) -> Int {
        if (try? adapter.holds(hash)) == true { return bytes }
        if let staging, let t = try? store.pendingTransfers(peer: peer, hash: hash).first,
           staging.stagedLength(hash) >= t.received { return t.received }
        return 0
    }

    /// Incoming plans this device cannot fit now (offer order, WIRE «Capacity estimate» 4).
    var deferred: Set<WireUUID> = []
    /// The roots each proposal of this round actually sent (roots the adapter no longer lists are dropped): on
    /// approval the proposer adopts exactly these, the list the peer approved.
    var proposedRoots: [WireUUID: [SyncMessage.SubscribeRoot]] = [:]

    /// Sends the whole batch's estimate (the UI's «Sin espacio» reads it) and decides which incoming plans fit.
    private func capacity() async throws {
        guard let epoch else { return }
        let costs = peerPlans.filter { !outOfScope.contains($0.plan.id) }.map { p in
            SyncPlanCost(plan: p.plan.id, objects: p.objects,
                         apply: SyncApplyCost(scratchBytes: 0, finalCopyBytes: 0, journalBytes: Self.total(p.objects)))
        }
        var sizes: [SHA256Hex: Int] = [:]
        for p in peerPlans { for o in p.objects { sizes[o.hash] = o.bytes } }
        let free = try ctx.freeSpace.freeBytes()
        // One lookup per unique hash for the whole capacity phase (the adapter's `holds` and the pending rows are
        // database queries; the fit would otherwise repeat them per plan).
        var memo: [SHA256Hex: Int] = [:]
        let held = { (h: SHA256Hex) -> Int in
            if let v = memo[h] { return v }
            let v = self.heldBytes(h, sizes[h] ?? 0)
            memo[h] = v
            return v
        }
        let local = ctx.estimator.estimate(plans: costs, held: held, freeBytes: free)
        deferred = local.ready ? [] : Set(SyncCapacityFit.fit(plans: costs, estimator: ctx.estimator, held: held, freeBytes: free).deferred)
        try await send(.capacity(local.capacity(epoch: epoch)))
        guard case .capacity(let remote) = try await message(.capacity), remote.epoch == epoch else {
            throw SessionStop.send(.protocolViolation)
        }
        event(.capacity(local: local, remote: remote))
    }

    // MARK: Transfer as sender

    private func serve(_ p: OutgoingPlan) async throws {
        var authorized: Set<SHA256Hex> = [p.plan.manifestHash]
        let sizes = Dictionary(p.objects.map { ($0.hash, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        // The offset of each hash's first WANT in this plan. Each object streams once; the only second WANT is the
        // receiver's one restart from 0 after a resumed prefix failed verification (WIRE «Planning and receipts» 2).
        var wanted: [SHA256Hex: Int] = [:]
        var restarted: Set<SHA256Hex> = []
        while true {
            switch try await message(.serving) {
            case .want(let w):
                guard authorized.contains(w.hash), let size = sizes[w.hash] else { throw SessionStop.send(.unauthorized) }
                guard w.offset <= size else { throw SessionStop.send(.protocolViolation) }
                if let first = wanted[w.hash] {
                    guard first > 0, w.offset == 0, restarted.insert(w.hash).inserted else {
                        throw SessionStop.send(.protocolViolation)
                    }
                } else {
                    wanted[w.hash] = w.offset
                }
                // In flight from the WANT on: a local scope change seen here still CANCELs the plan (WIRE 6).
                inFlight = p.plan.id
                defer { inFlight = nil }
                guard try epochStillActive() else { try await stopForLocalScopeChange() }
                if w.hash == p.plan.manifestHash { authorized.formUnion(sizes.keys) }
                try await send(.data(SyncMessage.DataHeader(hash: w.hash, offset: w.offset, length: size - w.offset)))
                var offset = w.offset
                while offset < size {
                    // A local revocation stops the object mid-stream: SCOPE(revoke), then CANCEL (WIRE «Session engine» 6).
                    if offset > w.offset, try !epochStillActive() { try await stopForLocalScopeChange() }
                    let n = min(SyncFrameLimits.maxBinaryBody, size - offset)
                    let chunk = w.hash == p.plan.manifestHash
                        ? p.manifestBytes.subdata(in: offset..<offset + n)
                        : try adapter.readObject(w.hash, offset: offset, length: n)
                    guard chunk.count == n else { throw SessionStop.transport(.failed(reason: "object read")) }
                    try await sendBinary(chunk)
                    offset += n
                }
                try await send(.end(hash: w.hash))
            case .committed(let r):
                guard r.id == p.plan.id, r.doc == p.plan.doc, r.head == p.plan.head, r.manifestHash == p.plan.manifestHash else {
                    throw SessionStop.send(.protocolViolation)
                }
                try store.setAcknowledgedHead(peer: peer, doc: p.plan.doc, rev: p.plan.head)
                return outcome(p.plan, .outgoing, .committed)
            case .stored(let r):
                guard r.id == p.plan.id, r.doc == p.plan.doc, r.head == p.plan.head, r.manifestHash == p.plan.manifestHash else {
                    throw SessionStop.send(.protocolViolation)
                }
                return outcome(p.plan, .outgoing, .stored)
            case .conflict(let c):
                guard c.id == p.plan.id, c.heads.contains(p.plan.head) else { throw SessionStop.send(.protocolViolation) }
                return outcome(p.plan, .outgoing, .conflict(heads: c.heads))
            case .error(let e):
                guard e.id == p.plan.id else { throw SessionStop.send(.protocolViolation) }
                return outcome(p.plan, .outgoing, .rejected(e.code))
            case .cancel(let id):
                guard id == p.plan.id else { throw SessionStop.send(.protocolViolation) }
                throw SessionStop.cancelled
            default: throw SessionStop.send(.protocolViolation)
            }
        }
    }

    private func outcome(_ plan: SyncMessage.Plan, _ direction: SyncPlanDirection, _ o: SyncReceiptOutcome) {
        if direction == .outgoing { sent[plan.id] = o } else { received[plan.id] = o }
        try? (store as? SQLSyncStore)?.savePlan(SyncStoredPlan(plan: plan, peer: peer, direction: direction, state: {
            switch o {
            case .committed: "committed"
            case .stored: "stored"
            case .conflict: "conflict"
            case .rejected: "rejected"
            }
        }()))
        event(.outcome(plan: plan.id, doc: plan.doc, direction: direction, o))
    }

    // MARK: Transfer as receiver

    private struct PlanFailure: Error { let code: SyncErrorCode }
    /// Rolls the apply transaction back: the applied document would fall outside the session's agreed scope.
    private struct OutOfScope: Error {}
    /// Rolls the apply transaction back: the adapter declined (stale base, deferred) after possibly writing something.
    private struct NotApplied: Error {}

    private func fetch(_ ip: IncomingPlan) async throws {
        let p = ip.plan
        do {
            try await receivePlan(ip)
        } catch let f as PlanFailure {
            inFlight = nil
            try await send(.error(SyncMessage.ErrorReport(code: f.code, id: p.id)))
            event(.error(f.code, plan: p.id))
            outcome(p, .incoming, .rejected(f.code))
        }
    }

    private func reply(_ r: SyncStoredReceipt) async throws {
        let receipt = SyncMessage.Receipt(id: r.plan, doc: r.doc, head: r.head, manifestHash: r.manifestHash)
        switch r.outcome {
        case .committed: try await send(.committed(receipt))
        case .stored: try await send(.stored(receipt))
        case .conflict(let heads): try await send(.conflict(SyncMessage.Conflict(id: r.plan, heads: heads)))
        case .rejected(let code): try await send(.error(SyncMessage.ErrorReport(code: code, id: r.plan)))
        }
        outcome(SyncMessage.Plan(id: r.plan, doc: r.doc, base: nil, head: r.head, epoch: epoch ?? SyncIDs.none,
                                 manifestHash: r.manifestHash, bytes: 0, requiredTypes: [], mode: .apply), .incoming, r.outcome)
    }

    private func receivePlan(_ ip: IncomingPlan) async throws {
        let p = ip.plan
        if outOfScope.contains(p.id) { throw PlanFailure(code: .invalidObject) }
        if let r = try store.receipt(plan: p.id) {
            guard r.peer == peer, r.doc == p.doc, r.head == p.head, r.manifestHash == p.manifestHash else {
                throw PlanFailure(code: .invalidObject)
            }
            switch r.outcome {
            case .committed, .stored:
                // Replay: the stored outcome, without writing again; heads are compared again next round.
                return try await reply(r)
            case .conflict, .rejected:
                // Not final (RFC «Compare current heads again after replay»): a held deletion or a divergence is
                // decided again against this round's heads and may now apply; the new outcome replaces the receipt.
                break
            }
        }
        guard let admission else { throw SessionStop.send(.protocolViolation) }
        if admission.checkPlan(requiredTypes: p.requiredTypes, direction: .incoming) != nil {
            throw PlanFailure(code: .unsupportedType)
        }
        // The relation was classified for the advertised head: a plan for another revision would skip that check.
        guard let advertised = theirHeads[p.doc], advertised.rev == p.head, advertised.digest == p.manifestHash else {
            throw PlanFailure(code: .invalidObject)
        }
        let head = try store.heads(doc: p.doc).first
        guard head?.rev == p.base else { throw PlanFailure(code: .staleBase) }
        var review = p.mode == .review
        // A review plan is checked against this side's own relation too: the sender may lack part of the ancestry
        // (unknown base at a relay) while this side finds a fast-forward, which then applies as one instead of
        // storing a durable review between a revision and its own ancestor. Any other relation than divergence or an
        // unknown base answers CONFLICT, like an apply plan that is not a fast-forward here.
        if review, head != nil, case .ancestor? = relation[p.doc] { review = false }
        if let head {
            switch relation[p.doc] {
            case .ancestor? where !review: break
            case .divergent? where review, .unknownBase? where review: break
            default:
                let r = SyncStoredReceipt(plan: p.id, peer: peer, doc: p.doc, head: p.head, manifestHash: p.manifestHash,
                                          outcome: .conflict(heads: [head.rev, p.head]), at: session.clock.now())
                try store.saveReceipt(r)
                return try await reply(r)
            }
        }
        let sizes = Dictionary(ip.objects.map { ($0.hash, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        guard sizes[p.manifestHash] == p.bytes, p.bytes <= min(config.maxObjectBytes, config.maxManifestBytes) else {
            throw PlanFailure(code: .invalidObject)
        }
        inFlight = p.id
        try await object(p, p.manifestHash, p.bytes)
        guard let staging else { throw SessionStop.send(.protocolViolation) }
        let manifestBytes = try staging.data(p.manifestHash)
        guard let manifest = try? SyncManifestCodec.decode(manifestBytes, expecting: SyncProtocolID(app: config.app, adapter: config.adapterVersion)),
              manifest.doc == p.doc, manifest.rev == p.head else { throw PlanFailure(code: .invalidObject) }
        if admission.checkManifest(requiredTypes: p.requiredTypes, manifest: manifest, direction: .incoming) != nil {
            throw PlanFailure(code: .unsupportedType)
        }
        let known = try learned[p.doc]?.first(where: { $0.rev == p.head }) ?? store.ancestry(doc: p.doc, from: p.head, budget: 1).first
        if let h = known, h.parents != manifest.parents || h.digest != p.manifestHash {
            throw PlanFailure(code: .invalidObject)
        }
        if head == nil, !review, manifest.kind == .delete || manifest.kind == .exit {
            // WIRE «Reconciliation» 1: a deletion (or scope exit) of a document this device never held changes
            // nothing. The revision is recorded as the head (so both sides compare equal and a later restore is a
            // fast-forward), but the adapter is not called and no trash marker is written.
            let r = SyncStoredReceipt(plan: p.id, peer: peer, doc: p.doc, head: p.head, manifestHash: p.manifestHash,
                                      outcome: .committed, at: session.clock.now())
            try Self.captureLock.withLock { try store.transaction {
                if let l = learned[p.doc] { try store.saveHistory(doc: p.doc, records: l) }
                try store.saveRevision(SyncStoredRevision(doc: p.doc, rev: p.head, parents: manifest.parents,
                                                          digest: p.manifestHash, kind: manifest.kind, author: manifest.author))
                try store.saveManifest(manifestBytes, digest: p.manifestHash)
                try store.setHead(doc: p.doc, rev: p.head)
                try store.setAcknowledgedHead(peer: peer, doc: p.doc, rev: p.head)
                try store.saveReceipt(r)
                try store.removePendingTransfers(peer: peer, plan: p.id, hashes: [p.manifestHash])
            } }
            staging.remove(p.manifestHash)
            inFlight = nil
            return try await reply(r)
        }
        if head == nil, !scopeDocs.contains(p.doc), try !adapter.admitsNew(manifest, in: scopeRoots) {
            throw SessionStop.send(.unauthorized)
        }
        if let head, !review, manifest.kind == .delete, try !subtreeMayBeTrashed(manifest) {
            // Concurrent work below the deleted root: hold the whole deletion; apply nothing (reported, not applied).
            let r = SyncStoredReceipt(plan: p.id, peer: peer, doc: p.doc, head: p.head, manifestHash: p.manifestHash,
                                      outcome: .conflict(heads: [head.rev, p.head]), at: session.clock.now())
            try store.saveReceipt(r)
            inFlight = nil
            return try await reply(r)
        }
        var closure: [SHA256Hex: Int] = [:]
        for r in manifest.records {
            closure[r.hash] = r.bytes
            for a in r.assets { closure[a.hash] = a.bytes }
        }
        for (hash, bytes) in closure {
            guard sizes[hash] == bytes, bytes <= config.maxObjectBytes else { throw PlanFailure(code: .invalidObject) }
        }
        for hash in closure.keys.sorted() where try !adapter.holds(hash) && !staging.contains(hash) {
            try await object(p, hash, closure[hash]!)
        }
        let staged = SyncStagedRevision(manifest: manifest, digest: p.manifestHash, peer: peer, staging: staging)
        do { try adapter.validate(staged) } catch let e as SyncAdapterError { throw PlanFailure(code: e.code) }
        let cost = try adapter.estimateApply(manifest)
        let check = ctx.estimator.estimate(plans: [SyncPlanCost(plan: p.id, objects: [], apply: cost)], held: { _ in 0 },
                                           freeBytes: try ctx.freeSpace.freeBytes())
        guard check.ready else { throw PlanFailure(code: .noSpace) }
        guard try epochStillActive() else { try await stopForLocalScopeChange() }
        if review { return try await storeReview(p, staged, closure: Array(closure.keys)) }
        let receipt = SyncStoredReceipt(plan: p.id, peer: peer, doc: p.doc, head: p.head, manifestHash: p.manifestHash,
                                        outcome: .committed, at: session.clock.now())
        let author = try store.installation()
        // RFC «Recheck authorization at commit»: a document this device did not hold yet passed the PLAN check
        // unchecked, so after the write it must lie inside the session epoch's effective roots (a granted root, or
        // placed under one); otherwise nothing commits and the plan is rejected. Delete and exit carry no content.
        let roots = try store.grants(peer: peer).first { $0.state == .active && $0.epoch == epoch }.map(Self.effective) ?? []
        let applied: SyncApplyOutcome
        var effects: [WireUUID: Int64] = [:]
        do {
            applied = try Self.captureLock.withLock { try store.transaction {
                guard try store.heads(doc: p.doc).first?.rev == p.base else { return .staleBase }
                // RFC «Incremental transfer»: recheck the destination generation under the write lock. A local edit
                // committed since this round's capture becomes a local revision first, and the plan is stale.
                let dirty = try adapter.changes(since: try store.generationCursor()).documents
                if dirty.contains(p.doc), try !onlySideEffects(p.doc),
                   try capture(p.doc, author: author, converged: manifest) {
                    return .staleBase
                }
                // Documents a local edit already changed since the capture: an apply that touches them as well must
                // not hide that edit, so they are never recorded as side effects.
                let edited = try Set(dirty.filter { try !onlySideEffects($0) })
                let before = try adapter.generation()
                let o = try applyLocked(p, staged, manifest, manifestBytes, receipt, roots: roots)
                if o == .applied {
                    // Read the feed before the generation: reading it may itself mark documents under a new generation
                    // (a Lienzo board that re-enters the scope when this apply adopts it), and that mark is a side
                    // effect of this apply too.
                    let implied = try adapter.changes(since: before).documents
                    let after = try adapter.generation()
                    for d in implied where d != p.doc && !edited.contains(d) { effects[d] = after }
                }
                return o
            } }
        } catch is NotApplied {
            throw PlanFailure(code: .staleBase)
        } catch is OutOfScope {
            // A plan-level code, not UNAUTHORIZED (which closes the session): a legitimate document whose container
            // has not arrived yet (Libreta places it under a placeholder at the root) commits in a later round.
            throw PlanFailure(code: .invalidObject)
        } catch let e as SyncAdapterError {
            // The rollback already undid any partial write; reject this plan only.
            throw PlanFailure(code: e.code)
        }
        guard applied == .applied else { throw PlanFailure(code: .staleBase) }
        // Recorded only after the commit: a rolled-back apply (and its generation numbers) leaves no trace here.
        sideEffects.merge(effects) { _, new in new }

        for hash in closure.keys { staging.remove(hash) }
        staging.remove(p.manifestHash)
        if manifest.kind == .delete { event(.trashed(doc: p.doc)) }
        inFlight = nil
        try await reply(receipt)
    }

    /// True when every change to `doc` since the capture cursor came from applies of this round (no local edit since).
    private func onlySideEffects(_ doc: WireUUID) throws -> Bool {
        guard let g = sideEffects[doc] else { return false }
        return try !adapter.changes(since: g).documents.contains(doc)
    }

    /// A review-mode plan, checked as an apply plan: the ledger stores the remote snapshot, manifest, revision, the
    /// review (`ready`) and the STORED receipt in one transaction; heads and the acknowledged cursor do not move.
    private func storeReview(_ p: SyncMessage.Plan, _ staged: SyncStagedRevision, closure: [SHA256Hex]) async throws {
        guard let staging else { throw SessionStop.send(.protocolViolation) }
        let receipt: SyncStoredReceipt
        do {
            receipt = try Self.captureLock.withLock {
                try SyncReviewLedger(store: store, adapter: adapter, now: session.clock.now)
                    .storeRemoteInput(plan: p, revision: staged, history: learned[p.doc] ?? [])
            }
        } catch let e as SyncAdapterError {
            throw PlanFailure(code: e.code)
        } catch is SyncReconcileError {
            throw PlanFailure(code: .invalidObject)
        }
        let done = Set(closure + [p.manifestHash])
        try store.removePendingTransfers(peer: peer, plan: p.id, hashes: done)
        for hash in done { staging.remove(hash) }
        if let r = try store.reviews().first(where: { $0.doc == p.doc && $0.peer == peer && $0.remoteHead == p.head }) {
            event(.reviewOpened(review: r.id, doc: p.doc))
        }
        inFlight = nil
        try await reply(receipt)
    }

    /// RFC «Deletion and restore»: every other held document the deletion affects must itself be a fast-forward to a
    /// deletion the peer advertised; concurrent work below the deleted root (or a document the peer never saw) holds it.
    private func subtreeMayBeTrashed(_ manifest: SyncManifest) throws -> Bool {
        var held: Set<WireUUID> = [manifest.doc]
        for d in manifest.affected where try !store.heads(doc: d).isEmpty { held.insert(d) }
        let docs = SyncSubtreeCheck.deletedDocuments(manifest, held: held)
        var actions: [WireUUID: SyncReconcileAction] = [manifest.doc: .trash]
        for d in docs where d != manifest.doc {
            guard let theirs = theirHeads[d] else { continue }
            actions[d] = SyncReconciler.decide(relation: relation[d], localKind: try store.heads(doc: d).first?.kind,
                                               remoteKind: theirs.kind, marker: nil)
        }
        if case .apply = SyncSubtreeCheck.evaluate(documents: docs, actions: actions) { return true }
        return false
    }

    /// In transaction, under the capture lock: the adapter writes, then history, revision, head and receipt.
    private func applyLocked(_ p: SyncMessage.Plan, _ staged: SyncStagedRevision, _ manifest: SyncManifest,
                             _ manifestBytes: Data, _ receipt: SyncStoredReceipt,
                             roots: [SyncMessage.SubscribeRoot]) throws -> SyncApplyOutcome {
        // A deletion or exit names no root to recheck after the apply: the document must be in the pair scope captured
        // for this round, and must not have left the selection here already (local head an exit). The peer can never
        // trash or move a document that is outside the selection on this device (review round 3; RFC «Lienzo moves
        // across grants», source only; PRD «Moving out», «Recheck authorization at commit»).
        if manifest.root == nil, try !scopeDocs.contains(p.doc) || store.heads(doc: p.doc).first?.kind == .exit {
            throw OutOfScope()
        }
        // Whatever the adapter wrote before declining rolls back with the transaction (no partial publication).
        guard try adapter.apply(staged, expectedHead: p.base) == .applied else { throw NotApplied() }
        if manifest.root != nil, try !adapter.documents(in: roots).contains(p.doc) { throw OutOfScope() }
        if let l = learned[p.doc] { try store.saveHistory(doc: p.doc, records: l) }
        try store.saveRevision(SyncStoredRevision(doc: p.doc, rev: p.head, parents: manifest.parents,
                                                  digest: p.manifestHash, kind: manifest.kind, author: manifest.author))
        try store.saveManifest(manifestBytes, digest: p.manifestHash)
        try store.setHead(doc: p.doc, rev: p.head)
        try store.setAcknowledgedHead(peer: peer, doc: p.doc, rev: p.head)
        // A fast-forward past both inputs of an open review (the peer resolved it) closes that review here.
        try SyncReviewLedger(store: store, adapter: adapter, now: session.clock.now).supersede(doc: p.doc, head: p.head)
        if manifest.kind == .delete {
            // The 30-day retention counts from local receipt, by this device's clock.
            try SyncTrashLedger(store: store, adapter: adapter, now: session.clock.now)
                .recordDeletion(doc: p.doc, deletion: p.head, affected: manifest.affected)
        }
        try store.saveReceipt(receipt)
        let done = Set(staged.manifest.records.flatMap { [$0.hash] + $0.assets.map(\.hash) } + [p.manifestHash])
        try store.removePendingTransfers(peer: peer, plan: p.id, hashes: done)
        return .applied
    }

    /// Fetches one authorized object into staging and verifies it whole (streaming; nothing is held in memory).
    /// Resumes at the recorded verified prefix of the same digest when the staged file still holds it; a prefix that
    /// fails verification restarts from 0 once. The DATA header must announce exactly the missing `size - offset`
    /// bytes, so a peer can never stream more than the planned size into staging.
    private func object(_ p: SyncMessage.Plan, _ hash: SHA256Hex, _ size: Int) async throws {
        guard let staging else { throw SessionStop.send(.protocolViolation) }
        // Staging is keyed by hash, so a verified prefix is reused whichever plan fetched it.
        let prior = try store.pendingTransfers(peer: peer, hash: hash).first { $0.bytes == size }
        var offset = 0
        if let prior, prior.bytes == size, staging.stagedLength(hash) >= prior.received { offset = prior.received }
        attempts: for attempt in 0..<2 {
            guard try epochStillActive() else { try await stopForLocalScopeChange() }
            // Recheck before writing (RFC «Space reservation»): the volume may have filled since CAPACITY.
            guard try ctx.freeSpace.freeBytes() >= size - offset else { throw PlanFailure(code: .noSpace) }
            let handle = try staging.open(hash, at: offset)
            defer { try? handle.close() }
            try await send(.want(SyncMessage.Want(hash: hash, offset: offset)))
            guard case .message(let first) = try await receive(.fetching) else { throw SessionStop.send(.protocolViolation) }
            if case .error(let e) = first, e.id == p.id { throw PlanFailure(code: e.code) }
            if case .cancel = first { throw SessionStop.cancelled }
            guard case .data(let header) = first, header.hash == hash, header.offset == offset,
                  header.length == size - offset else {
                throw SessionStop.send(.protocolViolation)
            }
            var got = 0
            while true {
                switch try await receive(.fetching, binary: true) {
                case .binary(let chunk):
                    guard got + chunk.count <= header.length else { throw SessionStop.send(.protocolViolation) }
                    // A local revocation stops the object mid-stream here too: SCOPE(revoke), then CANCEL (WIRE 6).
                    if got > 0, try !epochStillActive() { try await stopForLocalScopeChange() }
                    try handle.write(contentsOf: chunk)
                    got += chunk.count
                    try store.savePendingTransfer(SyncPendingTransfer(plan: p.id, peer: peer, hash: hash, bytes: size,
                                                                      received: min(size, offset + got)))
                    event(.transferred(plan: p.id, bytes: offset + got, of: size))
                case .message(.end(let h)):
                    guard h == hash, got == header.length else { throw SessionStop.send(.protocolViolation) }
                    try handle.synchronize()
                    if offset + got == size, try staging.digest(hash) == hash {
                        staging.markVerified(hash)
                        return
                    }
                    staging.remove(hash)
                    try store.removePendingTransfers(peer: peer, plan: nil, hashes: [hash])
                    if offset == 0 || attempt == 1 { throw PlanFailure(code: .invalidObject) }
                    offset = 0
                    continue attempts
                case .message(.error(let e)) where e.id == p.id:
                    throw PlanFailure(code: e.code)
                case .message(.cancel(let id)) where id == p.id:
                    throw SessionStop.cancelled
                default:
                    throw SessionStop.send(.protocolViolation)
                }
            }
        }
        throw PlanFailure(code: .invalidObject)
    }
}

/// The engine's narrowing rule, shared with the hosts so a selection change the UI applies at once as a narrowing is
/// exactly one the peer's engine accepts as one (Kotlin twin: `SyncScopeCoverage`).
public enum SyncScopeCoverage {
    /// Each root of `list` is named in `other`, recursive there whenever it is recursive here (a root can never widen
    /// to recursive through a narrowing), or is a non-recursive document inside `other`'s expansion on this device
    /// (a shared folder narrowed to some of its documents). A recursive root is never judged through local documents.
    public static func covered(_ list: [SyncMessage.SubscribeRoot], by other: [SyncMessage.SubscribeRoot],
                               adapter: SyncAdapter) throws -> Bool {
        if SessionRunner.coveredByName(list, by: other) { return true }
        let docs = Set(try adapter.documents(in: other))
        return list.allSatisfy { SessionRunner.coveredByName([$0], by: other) || (!$0.recursive && docs.contains($0.id)) }
    }

    /// True when the new selection only narrows `grant` (both directions), so it applies at once without approval.
    public static func narrows(outgoing: [SyncMessage.SubscribeRoot], incoming: [SyncMessage.SubscribeRoot],
                               from grant: SyncGrant, adapter: SyncAdapter) throws -> Bool {
        try covered(outgoing, by: grant.outgoing, adapter: adapter) && covered(incoming, by: grant.incoming, adapter: adapter)
    }
}
