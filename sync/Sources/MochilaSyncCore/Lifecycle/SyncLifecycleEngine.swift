import Foundation

// The lifecycle and consent controller (RFC «Consent and lifecycle», «Connection lifecycle» 1 and 5; PRD «Daily
// behavior» Control; REVIEW P0-4). Kotlin twin: SyncLifecycleEngine.kt.
//
// It is the only component that starts discovery, the listener or outgoing connections, and it does so only while
// `SyncLifecyclePolicy.allowed` says so: nothing before consent, nothing in the background, nothing while paused or
// without local-network permission, except one foreground encounter with the named peer for a manual request while
// paused (pause stays on). Rounds are serialized per peer; a duplicate connection keeps the one initiated by the lower
// pin; failures back off exponentially with jitter; a manual request bypasses the delay.

/// Why a round started (diagnostics and tests).
public enum SyncRoundTrigger: String, CaseIterable, Sendable {
    case foreground, discovery, reconnect, manual, durableWrite, retry, incoming
}

/// Runs one session over a verified transport (the session engine, wired by the app). Throwing counts as a failed
/// round and schedules a retry; returning counts as success. The engine closes the transport afterwards.
public protocol SyncRoundRunner: AnyObject, Sendable {
    func runRound(peer: SHA256Hex, transport: SyncTransport, trigger: SyncRoundTrigger) async throws
}

/// Where consent and pause persist. `SyncStore` has the same four methods; wrap it with `SyncStoreLifecycleSettings`.
public protocol SyncLifecycleSettings: AnyObject {
    func consent() throws -> Bool
    func setConsent(_ granted: Bool) throws
    func paused() throws -> Bool
    func setPaused(_ paused: Bool) throws
}

public final class SyncStoreLifecycleSettings: SyncLifecycleSettings {
    public let store: SyncStore
    public init(store: SyncStore) { self.store = store }
    public func consent() throws -> Bool { try store.isEnabled() ? store.consent() : false }
    public func setConsent(_ granted: Bool) throws {
        if granted { try store.enable() }
        if try store.isEnabled() { try store.setConsent(granted) }
    }
    public func paused() throws -> Bool { try store.isEnabled() ? store.paused() : false }
    public func setPaused(_ paused: Bool) throws {
        if try store.isEnabled() { try store.setPaused(paused) }
    }
}

/// Consent and pause in memory (tests, previews, the fake peers). Consent defaults to off.
public final class SyncMemoryLifecycleSettings: SyncLifecycleSettings, @unchecked Sendable {
    private let lock = NSLock()
    private var granted: Bool
    private var isPaused: Bool

    public init(consent: Bool = false, paused: Bool = false) {
        granted = consent
        isPaused = paused
    }

    public func consent() throws -> Bool { lock.withLock { granted } }
    public func setConsent(_ granted: Bool) throws { lock.withLock { self.granted = granted } }
    public func paused() throws -> Bool { lock.withLock { isPaused } }
    public func setPaused(_ paused: Bool) throws { lock.withLock { isPaused = paused } }
}

public struct SyncLifecycleConfiguration: Sendable {
    public var app: String
    /// Quiet period after the last durable write before a round starts.
    public var debounce: TimeInterval
    public var backoff: SyncBackoff
    /// 0 picks a free port. The e2e harness fixes it for emulator NAT forwarding (Debug only).
    public var listenPort: UInt16
    /// How long a manual encounter while paused waits for its peer before giving up.
    public var manualTimeout: TimeInterval
    /// A discovery event does not start a round with a peer reached successfully this recently (repeated «found» on a
    /// stable LAN); local edits and incoming rounds have their own triggers.
    public var discoveryQuiet: TimeInterval = 60

    public init(app: String, debounce: TimeInterval = 2, backoff: SyncBackoff = SyncBackoff(), listenPort: UInt16 = 0,
                manualTimeout: TimeInterval = 60) {
        self.app = app
        self.debounce = debounce
        self.backoff = backoff
        self.listenPort = listenPort
        self.manualTimeout = manualTimeout
    }
}

public final class SyncLifecycleEngine: SyncLifecycleController, @unchecked Sendable {
    /// For simultaneous connections between the same pair, keep the one initiated by the lower pin.
    public static func keepsOutgoing(localPin: SHA256Hex, peerPin: SHA256Hex) -> Bool { localPin < peerPin }

    private final class Connection: @unchecked Sendable {
        let id: Int
        let outgoing: Bool
        var transport: SyncTransport?
        var task: Task<Void, Never>?
        var cancelled = false

        init(id: Int, outgoing: Bool) {
            self.id = id
            self.outgoing = outgoing
        }

        func cancel() {
            cancelled = true
            transport?.close()
            task?.cancel()
        }
    }

    private struct Peer {
        var connection: Connection?
        var pending: SyncRoundTrigger?
        var failures = 0
        var notBefore: TimeInterval = 0
        var retry: SyncCancellable?
        /// Whether the last round with this peer (either direction) ran; nil before the first attempt.
        var reached: Bool?
        /// When the last successful round with this peer ended (engine clock).
        var lastSuccess: TimeInterval?
        /// An endpoint known to be this peer (its advertised alias or remembered endpoint) presented another key or
        /// refused ours, and no round has succeeded since (RFC «Never accept a changed key silently»).
        var keyChanged = false
    }

    public let configuration: SyncLifecycleConfiguration
    public let localPin: SHA256Hex
    private let settings: SyncLifecycleSettings
    private let trustedPins: () -> [SHA256Hex]
    private let discovery: SyncDiscovery
    private let connector: SyncConnector
    private let runner: SyncRoundRunner
    private let clock: SyncScheduler
    private let random: SyncRandom
    public let diagnostics: SyncDiagnostics

    private let lock = NSRecursiveLock()
    private var st: SyncLifecycleState
    private var networkAvailable = true
    private var manualPeer: SHA256Hex?
    private var manualTimer: SyncCancellable?
    private var browsing = false
    private var listening = false
    private var listenGeneration = 0
    private var port: UInt16?
    /// The port the listener last bound. A listener closed by background, pause or a network change reopens on it
    /// when it is still free, so a QR shown before (its `ep` names this port) and remembered endpoints stay valid.
    private var lastPort: UInt16?
    private var alias: String?
    private var services: [String: SyncDiscoveredService] = [:]
    private var aliasPins: [String: SHA256Hex] = [:]
    private var endpoints: [SHA256Hex: SyncEndpoint] = [:]
    private var peers: [SHA256Hex: Peer] = [:]
    private var debounceTimer: SyncCancellable?
    private var nextConnection = 0

    /// Connections from keys that are not trusted, while a pairing window is open (the pairing flow takes them).
    public var onUntrustedConnection: ((SyncTransport) -> Void)? {
        get { lock.withLock { untrusted } }
        set { lock.withLock { untrusted = newValue } }
    }
    private var untrusted: ((SyncTransport) -> Void)?

    /// Called after every state or activity change, on the thread that caused it.
    public var onChange: ((SyncLifecycleState, SyncActivity) -> Void)? {
        get { lock.withLock { changed } }
        set { lock.withLock { changed = newValue } }
    }
    private var changed: ((SyncLifecycleState, SyncActivity) -> Void)?

    public init(configuration: SyncLifecycleConfiguration, localPin: SHA256Hex, settings: SyncLifecycleSettings,
                trustedPins: @escaping () -> [SHA256Hex], discovery: SyncDiscovery, connector: SyncConnector,
                runner: SyncRoundRunner, clock: SyncScheduler = SyncDispatchScheduler(), random: SyncRandom = SyncSystemRandom(),
                diagnostics: SyncDiagnostics = SyncDiagnostics()) throws {
        self.configuration = configuration
        self.localPin = localPin
        self.settings = settings
        self.trustedPins = trustedPins
        self.discovery = discovery
        self.connector = connector
        self.runner = runner
        self.clock = clock
        self.random = random
        self.diagnostics = diagnostics
        st = SyncLifecycleState(consent: try settings.consent(), paused: try settings.paused())
    }

    // MARK: SyncLifecycleController

    public var state: SyncLifecycleState { lock.withLock { st } }

    public var activity: SyncActivity { lock.withLock { allowed() } }

    /// The bound listener port while listening.
    public var listeningPort: UInt16? { lock.withLock { port } }

    /// Services discovery currently sees (another device of this app), in alias order. Code (SAS) pairing dials the
    /// ones whose key is not trusted yet; empty while browsing is off.
    public var discoveredServices: [SyncDiscoveredService] {
        lock.withLock { services.keys.sorted().compactMap { services[$0] } }
    }

    /// The alias currently advertised (rotates on every advertise).
    public var advertisedAlias: String? { lock.withLock { alias } }

    /// Peers with a connection open or opening.
    public var connectedPeers: [SHA256Hex] { lock.withLock { peers.filter { $0.value.connection != nil }.keys.sorted() } }

    /// Consecutive failed rounds for a peer and the earliest time an automatic retry may start.
    public func backoff(peer: SHA256Hex) -> (failures: Int, notBefore: TimeInterval) {
        lock.withLock { (peers[peer]?.failures ?? 0, peers[peer]?.notBefore ?? 0) }
    }

    /// True when the last attempt to reach this peer found no endpoint presenting its key or failed, and nothing has
    /// succeeded since: the UI shows «Sin conexión» with the last contact instead of claiming it is current.
    public func isUnreachable(peer: SHA256Hex) -> Bool {
        lock.withLock { peers[peer]?.reached == false }
    }

    /// True when an endpoint known to belong to this peer failed key verification and nothing has succeeded since:
    /// the UI shows «La identidad del dispositivo cambió» instead of retrying silently.
    public func hasKeyChanged(peer: SHA256Hex) -> Bool {
        lock.withLock { peers[peer]?.keyChanged ?? false }
    }

    public func handle(_ event: SyncLifecycleEvent) {
        lock.withLock {
            switch event {
            case .foreground:
                st.foreground = true
                // Recheck permission on foreground entry: a previous denial is retried by browsing again.
                if st.networkPermission == false { st.networkPermission = nil }
                diagnostics.record("lifecycle", [("event", .code("foreground"))])
                apply()
                requestRounds(.foreground)
            case .background:
                st.foreground = false
                diagnostics.record("lifecycle", [("event", .code("background"))])
                apply()
            case .networkPermission(let granted):
                st.networkPermission = granted
                diagnostics.record("lifecycle", [("event", .code("permission")), ("granted", .flag(granted))])
                apply()
                if granted { requestRounds(.reconnect) }
            case .networkChanged(let available):
                networkAvailable = available
                diagnostics.record("lifecycle", [("event", .code("network")), ("available", .flag(available))])
                if available {
                    // Restart browsing so the platform browser re-queries on the new path.
                    if browsing { browsing = false; discovery.stopBrowsing(); services.removeAll() }
                    apply()
                    requestRounds(.reconnect)
                } else {
                    apply()
                }
            case .durableWrite:
                guard allowed().contains(.exchange) else { return }
                debounceTimer?.cancel()
                debounceTimer = clock.schedule(after: configuration.debounce) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        self.debounceTimer = nil
                        self.requestRounds(.durableWrite)
                    }
                }
            case .manualSync(let peer):
                manualSync(peer)
            }
            notify()
        }
    }

    public func setConsent(_ granted: Bool) throws {
        try lock.withLock {
            try settings.setConsent(granted)
            st.consent = granted
            if !granted { endManualEncounter(apply: false); st.pairing = false }
            diagnostics.record("consent", [("granted", .flag(granted))])
            apply()
            if granted { requestRounds(.foreground) }
            notify()
        }
    }

    public func setPaused(_ paused: Bool) throws {
        try lock.withLock {
            try settings.setPaused(paused)
            st.paused = paused
            if !paused { endManualEncounter(apply: false) }
            diagnostics.record("pause", [("paused", .flag(paused))])
            apply()
            if !paused { requestRounds(.foreground) }
            notify()
        }
    }

    /// Opens or closes the pairing window (two minutes, timed by the pairing flow). While open, the device advertises
    /// and listens even when paused, and untrusted keys reach `onUntrustedConnection`; trusted peers still get no
    /// rounds while paused. Only the side showing the QR opens it (the scanning side dials out with a pinned key).
    public func setPairing(_ open: Bool) {
        lock.withLock {
            st.pairing = open
            diagnostics.record("pairing", [("open", .flag(open))])
            apply()
            notify()
        }
    }

    /// A direct endpoint for a trusted peer (from a QR code or a previous connection); bypasses multicast failure.
    public func remember(endpoint: SyncEndpoint, for pin: SHA256Hex) {
        lock.withLock { endpoints[pin] = endpoint }
    }

    // MARK: Policy application

    private func allowed() -> SyncActivity {
        networkAvailable ? SyncLifecyclePolicy.allowed(st) : []
    }

    private func notify() {
        let (cb, s, a) = (changed, st, allowed())
        cb?(s, a)
    }

    private func apply() {
        let allowed = allowed()

        if allowed.contains(.browse), !browsing {
            browsing = true
            do {
                try discovery.browse(app: configuration.app) { [weak self] event in self?.discovered(event) }
                diagnostics.record("discovery", [("browse", .flag(true))])
            } catch {
                browsing = false
                diagnostics.record("discovery", [("browse", .flag(false)), ("error", .code("start_failed"))])
            }
        } else if !allowed.contains(.browse), browsing {
            browsing = false
            discovery.stopBrowsing()
            services.removeAll()
            diagnostics.record("discovery", [("browse", .flag(false))])
        }

        if !allowed.contains(.advertise) || !allowed.contains(.listen) { stopAdvertising() }

        if allowed.contains(.listen), !listening {
            listening = true
            listenGeneration += 1
            let generation = listenGeneration
            let configured = configuration.listenPort
            let preferred = configured != 0 ? configured : (lastPort ?? 0)
            Task { [weak self, connector] in
                let isAcceptable: @Sendable (SHA256Hex) -> Bool = { [weak self] pin in self?.acceptable(pin) ?? false }
                let accept: @Sendable (SyncTransport) -> Void = { [weak self] transport in
                    guard let self else { return transport.close() }
                    self.incoming(transport, generation: generation)
                }
                do {
                    let bound: UInt16
                    do {
                        bound = try await connector.listen(port: preferred, isAcceptable: isAcceptable, accept: accept)
                    } catch where preferred != configured {
                        // The previous port is taken now: any free one.
                        bound = try await connector.listen(port: configured, isAcceptable: isAcceptable, accept: accept)
                    }
                    self?.listenStarted(generation: generation, port: bound)
                } catch {
                    self?.listenFailed(generation: generation)
                }
            }
        } else if !allowed.contains(.listen), listening {
            listening = false
            listenGeneration += 1
            port = nil
            connector.stopListening()
            diagnostics.record("listener", [("open", .flag(false))])
        }

        if allowed.contains(.advertise), allowed.contains(.listen), let port, alias == nil { startAdvertising(port: port) }

        if !allowed.contains(.exchange) { stopExchange() }
    }

    private func startAdvertising(port: UInt16) {
        let newAlias = "mochila-" + random.hex(12)
        do {
            try discovery.advertise(alias: newAlias, app: configuration.app, port: port)
            alias = newAlias
            diagnostics.record("discovery", [("advertise", .flag(true))])
        } catch {
            diagnostics.record("discovery", [("advertise", .flag(false)), ("error", .code("start_failed"))])
        }
    }

    private func stopAdvertising() {
        guard alias != nil else { return }
        alias = nil
        discovery.stopAdvertising()
        diagnostics.record("discovery", [("advertise", .flag(false))])
    }

    private func listenStarted(generation: Int, port bound: UInt16) {
        lock.withLock {
            guard generation == listenGeneration, listening else {
                // Stopped while the listener was starting: close it again.
                if !listening { connector.stopListening() }
                return
            }
            port = bound
            lastPort = bound
            diagnostics.record("listener", [("open", .flag(true))])
            apply()
            notify()
        }
    }

    private func listenFailed(generation: Int) {
        lock.withLock {
            guard generation == listenGeneration else { return }
            listening = false
            diagnostics.record("listener", [("open", .flag(false)), ("error", .code("start_failed"))])
        }
    }

    private func stopExchange() {
        debounceTimer?.cancel()
        debounceTimer = nil
        var closed = 0
        for pin in Array(peers.keys) {
            guard var p = peers[pin] else { continue }
            if let c = p.connection { c.cancel(); closed += 1 }
            p.retry?.cancel()
            peers[pin] = Peer()
        }
        if closed > 0 { diagnostics.record("exchange", [("stopped", .count(closed))]) }
    }

    // MARK: Discovery

    private func discovered(_ event: SyncDiscoveryEvent) {
        lock.withLock {
            guard browsing else { return }  // stale event after stopBrowsing
            switch event {
            case .found(let service):
                guard service.app == configuration.app, service.v == 1, service.alias != alias else { return }
                services[service.alias] = service
                diagnostics.record("discovery", [("found", .count(services.count))])
                requestRounds(.discovery)
            case .lost(let lost):
                services[lost] = nil
                aliasPins[lost] = nil
            case .failed(let denied):
                diagnostics.record("discovery", [("failed", .flag(true)), ("permission", .flag(!denied))])
                if denied {
                    st.networkPermission = false
                    apply()
                    notify()
                }
            }
        }
    }

    // MARK: Rounds

    private func manualSync(_ peer: SHA256Hex?) {
        let trusted = Set(trustedPins())
        guard st.consent, st.foreground else { return }
        if st.paused {
            guard let peer, trusted.contains(peer) else { return }
            if !st.manualEncounter {
                st.manualEncounter = true
                manualPeer = peer
                manualTimer = clock.schedule(after: configuration.manualTimeout) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        self.diagnostics.record("manual", [("timeout", .flag(true))])
                        self.endManualEncounter(apply: true)
                        self.notify()
                    }
                }
                diagnostics.record("manual", [("paused", .flag(true)), ("peer", .peer(peer))])
                apply()
            }
            requestRound(peer, .manual)
        } else {
            for pin in peer.map({ [$0] }) ?? trustedPins() where trusted.contains(pin) { requestRound(pin, .manual) }
        }
    }

    private func endManualEncounter(apply shouldApply: Bool) {
        manualTimer?.cancel()
        manualTimer = nil
        guard st.manualEncounter else { return }
        st.manualEncounter = false
        manualPeer = nil
        if shouldApply { apply() }
    }

    private func requestRounds(_ trigger: SyncRoundTrigger) {
        for pin in trustedPins() { requestRound(pin, trigger) }
    }

    private func requestRound(_ pin: SHA256Hex, _ requested: SyncRoundTrigger) {
        guard allowed().contains(.exchange) else { return }
        // An open pairing window advertises and listens while paused, but never lifts the pause for trusted peers.
        if st.paused, !(st.manualEncounter && pin == manualPeer) { return }
        // Inside a manual encounter every round with the named peer is the manual one (it bypasses backoff).
        let trigger: SyncRoundTrigger = st.manualEncounter && pin == manualPeer ? .manual : requested
        var p = peers[pin] ?? Peer()
        if requested == .discovery, trigger != .manual, let last = p.lastSuccess, clock.now - last < configuration.discoveryQuiet {
            diagnostics.record("skipped", [("peer", .peer(pin)), ("trigger", .code(requested.rawValue))])
            return
        }
        if p.connection != nil {
            if p.pending == nil || trigger == .manual { p.pending = trigger }
            peers[pin] = p
            return
        }
        if trigger != .manual, trigger != .retry, clock.now < p.notBefore {
            // Backing off: the retry timer runs the round. Make sure there is one, so a write is never left waiting
            // for an unrelated trigger. The retry itself always runs (a timer may fire a hair before `notBefore`).
            if p.retry == nil {
                p.retry = clock.schedule(after: p.notBefore - clock.now) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.requestRound(pin, .retry) }
                }
            }
            peers[pin] = p
            diagnostics.record("deferred", [("peer", .peer(pin)), ("trigger", .code(trigger.rawValue))])
            return
        }
        let candidates = candidates(for: pin)
        guard !candidates.isEmpty else { return }  // a later discovery or remembered endpoint triggers it
        let known = Set(candidates.indices.filter { i in
            candidates[i].0.map { aliasPins[$0] == pin } ?? false || candidates[i].1 == endpoints[pin]
        })
        p.retry?.cancel()
        p.retry = nil
        p.pending = nil
        nextConnection += 1
        let connection = Connection(id: nextConnection, outgoing: true)
        p.connection = connection
        peers[pin] = p
        diagnostics.record("round", [("peer", .peer(pin)), ("trigger", .code(trigger.rawValue)),
                                     ("dir", .code("out")), ("candidates", .count(candidates.count))])
        connection.task = Task { [weak self, connector, runner] in
            var transport: SyncTransport?
            var via: (String?, SyncEndpoint)?
            var reached = false, keyChanged = false
            for (i, (alias, endpoint)) in candidates.enumerated() {
                if connection.cancelled || Task.isCancelled { break }
                do {
                    transport = try await connector.connect(to: endpoint, pin: pin)
                    via = (alias, endpoint)
                    break
                } catch SyncTransportError.untrustedPeer {
                    // Another device's service is not a failure of this peer; this peer's own endpoint is.
                    if known.contains(i) { keyChanged = true }
                    continue
                } catch {
                    reached = true
                }
            }
            guard let self else { transport?.close(); return }
            guard let transport, let via else {
                if keyChanged { self.markKeyChanged(pin) }
                return self.finished(connection, pin: pin, outcome: reached || keyChanged ? .failure : .notFound)
            }
            guard self.attach(transport, to: connection, pin: pin, alias: via.0, endpoint: via.1) else {
                return transport.close()
            }
            var outcome = Outcome.success
            do { try await runner.runRound(peer: pin, transport: transport, trigger: trigger) } catch { outcome = .failure }
            transport.close()
            self.finished(connection, pin: pin, outcome: outcome)
        }
    }

    /// Known endpoints first (alias seen to belong to this pin, then a remembered endpoint), then every other
    /// discovered service that is not known to belong to another peer. TLS pinning rejects the wrong ones.
    private func candidates(for pin: SHA256Hex) -> [(String?, SyncEndpoint)] {
        var out: [(String?, SyncEndpoint)] = []
        for (alias, service) in services.sorted(by: { $0.key < $1.key }) where aliasPins[alias] == pin {
            out.append((alias, service.endpoint))
        }
        if let e = endpoints[pin], !out.contains(where: { $0.1 == e }) { out.append((nil, e)) }
        for (alias, service) in services.sorted(by: { $0.key < $1.key }) where aliasPins[alias] == nil {
            if !out.contains(where: { $0.1 == service.endpoint }) { out.append((alias, service.endpoint)) }
        }
        return out
    }

    private func attach(_ transport: SyncTransport, to connection: Connection, pin: SHA256Hex, alias: String?,
                        endpoint: SyncEndpoint) -> Bool {
        lock.withLock {
            guard !connection.cancelled, peers[pin]?.connection === connection else { return false }
            connection.transport = transport
            if let alias { aliasPins[alias] = pin }
            endpoints[pin] = endpoint
            return true
        }
    }

    private enum Outcome {
        case success, failure
        /// No candidate endpoint presented this peer's key: wait for discovery, no backoff.
        case notFound
    }

    private func markKeyChanged(_ pin: SHA256Hex) {
        lock.withLock {
            guard peers[pin]?.keyChanged == false else { return }
            peers[pin]?.keyChanged = true
            diagnostics.record("key", [("peer", .peer(pin)), ("changed", .flag(true))])
            notify()
        }
    }

    private func finished(_ connection: Connection, pin: SHA256Hex, outcome: Outcome) {
        lock.withLock {
            guard var p = peers[pin], p.connection === connection else { return }  // superseded or stopped
            p.connection = nil
            let reachChanged = p.reached != (outcome == .success)
            p.reached = outcome == .success
            switch outcome {
            case .success:
                p.failures = 0
                p.notBefore = 0
                p.lastSuccess = clock.now
                p.keyChanged = false
            case .failure:
                p.failures += 1
                let delay = configuration.backoff.delay(attempt: p.failures, unit: random.unit())
                p.notBefore = clock.now + delay
                p.retry?.cancel()
                p.retry = clock.schedule(after: delay) { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { self.requestRound(pin, .retry) }
                }
            case .notFound:
                break
            }
            let pending = p.pending
            p.pending = nil
            peers[pin] = p
            diagnostics.record("round", [("peer", .peer(pin)), ("dir", .code(connection.outgoing ? "out" : "in")),
                                         ("outcome", .code("\(outcome)")), ("failures", .count(p.failures))])
            // Only a successful round is the encounter. A failed dial is not: the peer may have kept its own doomed
            // outgoing connection (lower pin) while this side was still closed to it. Inside the encounter the backoff
            // retry redials as the manual round until it succeeds or the manual timeout ends the encounter.
            if st.manualEncounter, pin == manualPeer, outcome == .success {
                endManualEncounter(apply: true)  // one encounter; pause stays on
                notify()
            } else {
                if reachChanged { notify() }  // «Sin conexión» appears or clears
                if let pending, outcome == .success || pending == .manual { requestRound(pin, pending) }
            }
        }
    }

    // MARK: Incoming

    private func acceptable(_ pin: SHA256Hex) -> Bool {
        lock.withLock {
            guard allowed().contains(.listen) else { return false }
            return st.pairing || trustedPins().contains(pin)
        }
    }

    private func incoming(_ transport: SyncTransport, generation: Int) {
        lock.withLock {
            let pin = transport.peerPin
            guard generation == listenGeneration, listening, allowed().contains(.listen) else { return transport.close() }
            guard trustedPins().contains(pin) else {
                if st.pairing, let untrusted { untrusted(transport) } else { transport.close() }
                return
            }
            // A pairing window never opens exchange with trusted peers while paused (RFC «Consent and lifecycle»).
            guard allowed().contains(.exchange) else { return transport.close() }
            if st.paused, !(st.manualEncounter && pin == manualPeer) { return transport.close() }
            var p = peers[pin] ?? Peer()
            // Rounds are serialized per pair (RFC): a replaced round may still be inside its synchronous validate or
            // apply step, sharing the per-peer staging directory, so the new round starts only once it has ended.
            var previous: Task<Void, Never>?
            if let existing = p.connection {
                // Outgoing against incoming: the connection initiated by the lower pin wins on both devices. Two
                // incoming ones: the peer only redials once its side of the older one is gone (it paused, lost the
                // network or timed out), so the newer one replaces it instead of failing at HELLO.
                if existing.outgoing, Self.keepsOutgoing(localPin: localPin, peerPin: pin) {
                    diagnostics.record("duplicate", [("peer", .peer(pin)), ("kept", .code("out"))])
                    return transport.close()
                }
                diagnostics.record("duplicate", [("peer", .peer(pin)), ("kept", .code(existing.outgoing ? "in" : "newer"))])
                existing.cancel()
                previous = existing.task
            }
            p.retry?.cancel()
            p.retry = nil
            nextConnection += 1
            let connection = Connection(id: nextConnection, outgoing: false)
            connection.transport = transport
            p.connection = connection
            peers[pin] = p
            diagnostics.record("round", [("peer", .peer(pin)), ("trigger", .code(SyncRoundTrigger.incoming.rawValue)),
                                         ("dir", .code("in"))])
            connection.task = Task { [weak self, runner] in
                await previous?.value
                var outcome = Outcome.success
                do { try await runner.runRound(peer: pin, transport: transport, trigger: .incoming) } catch { outcome = .failure }
                transport.close()
                self?.finished(connection, pin: pin, outcome: outcome)
            }
        }
    }
}
