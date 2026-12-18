import Foundation

/// Fixed parameters of one session (one TLS connection with one trusted peer).
public struct SyncSessionConfiguration: Equatable, Sendable {
    /// 16 MiB: far above any real manifest, small enough to parse in memory.
    public static let defaultMaxManifestBytes = 16 << 20
    public var app: String
    public var adapterVersion: Int
    /// HELLO features this build implements; the session uses the intersection.
    public var features: [String]
    /// HELLO maxBytes: the largest single object this device accepts.
    public var maxObjectBytes: Int
    /// The largest manifest this device fetches: manifests are read whole into memory, unlike payloads and assets.
    public var maxManifestBytes: Int
    /// Sessions idle this long expire and retry later from persisted state (RFC: 120 s).
    public var idleTimeout: TimeInterval
    /// Per-document, per-round history bound (RFC: 4096).
    public var historyBudget: Int
    /// A manual encounter while paused: run exactly one round and stop.
    public var manual: Bool
    /// This device's own SPKI pin, which the TLS layer knows. The lower of both pins coordinates concurrent scope
    /// proposals; without it this device never wins a concurrent proposal.
    public var localPin: SHA256Hex?
    /// Limits before allocation (WIRE «Session engine» limits): the most entries the peer may send in one list (ROOTS,
    /// SUBSCRIBE, HEADS across their pages; OBJECTS of one plan). Beyond it the session ends with ERROR(PROTOCOL).
    public var maxPeerEntries: Int
    /// The most PLANs the peer may offer in one round; beyond it ERROR(PROTOCOL).
    public var maxPeerPlans: Int
    public static let defaultMaxPeerEntries = 100_000
    public static let defaultMaxPeerPlans = 10_000

    public init(app: String, adapterVersion: Int = 1, features: [String] = [], maxObjectBytes: Int = 1 << 31,
                maxManifestBytes: Int = SyncSessionConfiguration.defaultMaxManifestBytes, idleTimeout: TimeInterval = 120, historyBudget: Int = SyncRevisionGraph.maxRevisionsPerRound,
                manual: Bool = false, localPin: SHA256Hex? = nil,
                maxPeerEntries: Int = SyncSessionConfiguration.defaultMaxPeerEntries,
                maxPeerPlans: Int = SyncSessionConfiguration.defaultMaxPeerPlans) {
        self.maxPeerEntries = maxPeerEntries
        self.maxPeerPlans = maxPeerPlans
        self.app = app
        self.adapterVersion = adapterVersion
        self.features = features
        self.maxObjectBytes = maxObjectBytes
        self.maxManifestBytes = maxManifestBytes
        self.idleTimeout = idleTimeout
        self.historyBudget = historyBudget
        self.manual = manual
        self.localPin = localPin
    }
}

/// Session phases in RFC order; reported for progress and diagnostics.
public enum SyncSessionPhase: String, CaseIterable, Sendable {
    case negotiate, select, compare, plan, capacity, transfer, apply, finish
}

/// A scope proposal awaiting this device's decision (RFC «Bilateral grants»): both screens confirm the exact selection.
public struct SyncScopeProposal: Equatable, Sendable {
    public var peer: SHA256Hex
    public var epoch: WireUUID
    /// Roots the peer offers to this device, with titles from ROOTS.
    public var incoming: [SyncMessage.RootEntry]
    /// Roots this device offers to the peer.
    public var outgoing: [SyncMessage.RootEntry]
    public var recursive: [WireUUID: Bool]

    public init(peer: SHA256Hex, epoch: WireUUID, incoming: [SyncMessage.RootEntry],
                outgoing: [SyncMessage.RootEntry], recursive: [WireUUID: Bool]) {
        self.peer = peer
        self.epoch = epoch
        self.incoming = incoming
        self.outgoing = outgoing
        self.recursive = recursive
    }
}

/// Observable progress and outcomes. Hooks for plan, transfer, apply, review and delete are these events; policy
/// decisions go through `SyncSessionHooks`. Events carry IDs only, never titles or contents.
public enum SyncSessionEvent: Equatable, Sendable {
    case phase(SyncSessionPhase)
    case planned(plan: WireUUID, doc: WireUUID, direction: SyncPlanDirection, mode: SyncPlanMode, bytes: Int)
    case capacity(local: SyncCapacityEstimate, remote: SyncMessage.Capacity)
    case transferred(plan: WireUUID, bytes: Int, of: Int)
    case outcome(plan: WireUUID, doc: WireUUID, direction: SyncPlanDirection, SyncReceiptOutcome)
    case reviewOpened(review: WireUUID, doc: WireUUID)
    case trashed(doc: WireUUID)
    case scopeChanged(epoch: WireUUID, state: SyncScopeState)
    case error(SyncErrorCode, plan: WireUUID?)
}

/// Decisions the session needs from the app (UI or policy). Called off the main actor.
public protocol SyncSessionHooks: AnyObject, Sendable {
    /// Both screens approve: return true only after this device's user approved this exact proposal.
    func decide(_ proposal: SyncScopeProposal) async -> Bool
    func event(_ event: SyncSessionEvent)
}

/// How a session ended.
public struct SyncSessionSummary: Equatable, Sendable {
    public enum End: Equatable, Sendable {
        /// DONE in both directions.
        case done
        case cancelled
        case timedOut
        /// A session-level ERROR (INCOMPATIBLE, UNAUTHORIZED, PROTOCOL) sent or received.
        case error(SyncErrorCode)
        case transport(SyncTransportError)
    }

    public var end: End
    public var sent: [WireUUID: SyncReceiptOutcome]
    public var received: [WireUUID: SyncReceiptOutcome]
    public var bytesIn: Int
    public var bytesOut: Int

    public init(end: End, sent: [WireUUID: SyncReceiptOutcome] = [:], received: [WireUUID: SyncReceiptOutcome] = [:],
                bytesIn: Int = 0, bytesOut: Int = 0) {
        self.end = end
        self.sent = sent
        self.received = received
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// Everything a session engine runs against. The engine itself is transport- and app-agnostic.
public struct SyncSessionContext {
    public var configuration: SyncSessionConfiguration
    public var store: SyncStore
    public var adapter: SyncAdapter
    public var estimator: SyncCapacityEstimator
    public var freeSpace: SyncFreeSpaceProvider
    public var hooks: SyncSessionHooks
    /// Private directory for staged objects; orphans are removed on startup.
    public var stagingDirectory: URL

    public init(configuration: SyncSessionConfiguration, store: SyncStore, adapter: SyncAdapter,
                estimator: SyncCapacityEstimator, freeSpace: SyncFreeSpaceProvider, hooks: SyncSessionHooks,
                stagingDirectory: URL) {
        self.configuration = configuration
        self.store = store
        self.adapter = adapter
        self.estimator = estimator
        self.freeSpace = freeSpace
        self.hooks = hooks
        self.stagingDirectory = stagingDirectory
    }
}

/// The session state machine of RFC «Session protocol v1» and WIRE.md (owner: T2). One instance runs one session over
/// one transport; transcripts in conformance/sessions pin its frames from either side.
public protocol SyncSessionEngine: AnyObject {
    /// Runs HELLO through DONE. Never throws for protocol outcomes: they are in the summary.
    func run(over transport: SyncTransport) async -> SyncSessionSummary
    /// Sends CANCEL for uncommitted work, closes the transport and makes `run` return `.cancelled`.
    func cancel()
}
