import Foundation

// Value types shared by the frozen wave-1 interfaces (sync/CONTRACTS.md). Kotlin twin: android/core/.../SyncModel.kt.
// Times are local wall-clock values for display only (RFC «Identity, scope and persistence»); ordering never uses them.

/// Thrown by a compile-only stub until the owning track lands its implementation (CONTRACTS.md names the owner).
public struct SyncNotImplemented: Error, Equatable, Sendable, CustomStringConvertible {
    public let what: String
    public init(_ what: String) { self.what = what }
    public var description: String { "not implemented: \(what)" }
}

/// The platform a peer reported while pairing. Display only.
public enum SyncPlatform: String, CaseIterable, Sendable {
    case mac, ipad, iphone, android, other
}

/// A paired installation of the same app. It is identified by its pinned key; the installation UUID is a stable
/// handle for mappings and receipts. `name` is shown in the UI and never written to diagnostics.
public struct SyncPeer: Equatable, Sendable {
    /// SHA-256 of the peer's DER SubjectPublicKeyInfo, as pinned at pairing.
    public var pin: SHA256Hex
    public var installation: WireUUID
    public var name: String
    public var platform: SyncPlatform
    public var pairedAt: Date
    /// The last authenticated encounter that finished (DONE in both directions), if any.
    public var lastContact: Date?

    public init(pin: SHA256Hex, installation: WireUUID, name: String, platform: SyncPlatform, pairedAt: Date,
                lastContact: Date? = nil) {
        self.pin = pin
        self.installation = installation
        self.name = name
        self.platform = platform
        self.pairedAt = pairedAt
        self.lastContact = lastContact
    }
}

/// Lifecycle of a bilateral grant (RFC «Bilateral grants»): bound to one immutable proposal and a fresh epoch.
public enum SyncGrantState: String, CaseIterable, Sendable {
    /// Proposed by one side; neither approval is complete.
    case proposed
    /// This device approved; waiting for the peer.
    case approvedLocally
    /// Both approved and both saw `active`; inventory may run.
    case active
    /// Narrowed or revoked locally; the peer is told at the next authenticated encounter.
    case revoked
}

/// One selection for one pair: the deduplicated union of both sides' approved roots under one epoch.
public struct SyncGrant: Equatable, Sendable {
    public var peer: SHA256Hex
    public var epoch: WireUUID
    /// Roots this device offers (outgoing) and the roots the peer offers (incoming), as SUBSCRIBE roots.
    public var outgoing: [SyncMessage.SubscribeRoot]
    public var incoming: [SyncMessage.SubscribeRoot]
    public var state: SyncGrantState
    public var updatedAt: Date

    public init(peer: SHA256Hex, epoch: WireUUID, outgoing: [SyncMessage.SubscribeRoot],
                incoming: [SyncMessage.SubscribeRoot], state: SyncGrantState, updatedAt: Date) {
        self.peer = peer
        self.epoch = epoch
        self.outgoing = outgoing
        self.incoming = incoming
        self.state = state
        self.updatedAt = updatedAt
    }
}

/// One revision this store holds for a document: enough to answer HISTORY and to classify heads.
public struct SyncStoredRevision: Equatable, Sendable {
    public var doc: WireUUID
    public var rev: WireUUID
    public var parents: [WireUUID]
    public var digest: SHA256Hex
    public var kind: SyncHeadKind
    public var author: WireUUID

    public init(doc: WireUUID, rev: WireUUID, parents: [WireUUID], digest: SHA256Hex, kind: SyncHeadKind,
                author: WireUUID) {
        self.doc = doc
        self.rev = rev
        self.parents = parents
        self.digest = digest
        self.kind = kind
        self.author = author
    }

    public var record: SyncRevisionRecord { SyncRevisionRecord(rev: rev, parents: parents, digest: digest) }
    public var ref: SyncRevisionRef { SyncRevisionRef(rev: rev, digest: digest) }
}

/// The durable outcome of one plan (RFC «Incremental transfer and recovery»): replay returns it unchanged.
public enum SyncReceiptOutcome: Equatable, Sendable {
    case committed
    case stored
    case conflict(heads: [WireUUID])
    case rejected(SyncErrorCode)
}

public struct SyncStoredReceipt: Equatable, Sendable {
    public var plan: WireUUID
    public var peer: SHA256Hex
    public var doc: WireUUID
    public var head: WireUUID
    public var manifestHash: SHA256Hex
    public var outcome: SyncReceiptOutcome
    public var at: Date

    public init(plan: WireUUID, peer: SHA256Hex, doc: WireUUID, head: WireUUID, manifestHash: SHA256Hex,
                outcome: SyncReceiptOutcome, at: Date) {
        self.plan = plan
        self.peer = peer
        self.doc = doc
        self.head = head
        self.manifestHash = manifestHash
        self.outcome = outcome
        self.at = at
    }
}

/// A partially received object: resumable only for the same digest and a verified prefix (RFC).
public struct SyncPendingTransfer: Equatable, Sendable {
    public var plan: WireUUID
    public var peer: SHA256Hex
    public var hash: SHA256Hex
    public var bytes: Int
    /// Length of the verified prefix already in staging.
    public var received: Int

    public init(plan: WireUUID, peer: SHA256Hex, hash: SHA256Hex, bytes: Int, received: Int) {
        self.plan = plan
        self.peer = peer
        self.hash = hash
        self.bytes = bytes
        self.received = received
    }
}

/// A durable review keyed by document and the unordered head pair (RFC «Durable review»).
public struct SyncReviewRecord: Equatable, Sendable {
    public enum State: String, CaseIterable, Sendable {
        /// One input is not durable yet: the UI shows «Esperando la otra versión» and disables resolution.
        case waiting
        /// Both inputs are durable; resolution works offline.
        case ready
        case resolved
    }

    public var id: WireUUID
    public var doc: WireUUID
    public var localHead: WireUUID
    public var remoteHead: WireUUID
    public var peer: SHA256Hex
    public var state: State
    public var openedAt: Date

    public init(id: WireUUID, doc: WireUUID, localHead: WireUUID, remoteHead: WireUUID, peer: SHA256Hex, state: State,
                openedAt: Date) {
        self.id = id
        self.doc = doc
        self.localHead = localHead
        self.remoteHead = remoteHead
        self.peer = peer
        self.state = state
        self.openedAt = openedAt
    }
}

/// How a review is resolved (PRD «Revisar versiones»). Every choice archives both inputs first.
public enum SyncReviewChoice: String, CaseIterable, Sendable {
    case keepLocal, keepRemote, keepBoth
}

/// A deletion received or made locally: payloads restorable for 30 days from local receipt; the compact marker stays
/// after expiry to prevent resurrection (RFC «Deletion and restore»).
public struct SyncTrashMarker: Equatable, Sendable {
    public static let retention: TimeInterval = 30 * 24 * 60 * 60

    public var doc: WireUUID
    public var deletion: WireUUID
    public var affected: [WireUUID]
    public var receivedAt: Date
    /// False once the payload expired; the marker itself is kept.
    public var restorable: Bool

    public init(doc: WireUUID, deletion: WireUUID, affected: [WireUUID], receivedAt: Date, restorable: Bool) {
        self.doc = doc
        self.deletion = deletion
        self.affected = affected
        self.receivedAt = receivedAt
        self.restorable = restorable
    }

    public var expiresAt: Date { receivedAt.addingTimeInterval(Self.retention) }
}

/// Names of paired devices as the UI shows them. Devices can share a name (every iPad advertises «iPad»), so repeats
/// get «(2)», «(3)» in pairing order; the pin, never the name, identifies a device. Kotlin twin: `SyncDisplayNames`.
public enum SyncDisplayNames {
    public static func names(_ peers: [SyncPeer]) -> [SHA256Hex: String] {
        var out: [SHA256Hex: String] = [:]
        for group in Dictionary(grouping: peers, by: \.name).values {
            let ordered = group.sorted { ($0.pairedAt, $0.pin.string) < ($1.pairedAt, $1.pin.string) }
            for (i, p) in ordered.enumerated() { out[p.pin] = i == 0 ? p.name : "\(p.name) (\(i + 1))" }
        }
        return out
    }
}
