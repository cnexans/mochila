import Foundation

/// Every v1 control message type (RFC «Session protocol v1», WIRE.md). Closed: an unknown `type` is rejected.
public enum SyncMessageType: String, CaseIterable, Sendable {
    case hello = "HELLO"
    case roots = "ROOTS"
    case subscribe = "SUBSCRIBE"
    case scope = "SCOPE"
    case heads = "HEADS"
    case history = "HISTORY"
    case wantHistory = "WANT_HISTORY"
    case plan = "PLAN"
    case objects = "OBJECTS"
    case planned = "PLANNED"
    case capacity = "CAPACITY"
    case want = "WANT"
    case data = "DATA"
    case end = "END"
    case committed = "COMMITTED"
    case conflict = "CONFLICT"
    case wantBranch = "WANT_BRANCH"
    case stored = "STORED"
    case error = "ERROR"
    case cancel = "CANCEL"
    case done = "DONE"

    /// Fields after `type`, in the order encoders emit them (the RFC signature order). All are required.
    public var fields: [String] {
        switch self {
        case .hello: ["v", "app", "adapter", "features", "types", "maxBytes"]
        case .roots: ["entries", "last"]
        case .subscribe: ["epoch", "roots", "last"]
        case .scope: ["epoch", "state"]
        case .heads: ["entries", "last"]
        case .history: ["doc", "rev", "parents", "digest"]
        case .wantHistory: ["doc", "rev"]
        case .plan: ["id", "doc", "base", "head", "epoch", "manifestHash", "bytes", "requiredTypes", "mode"]
        case .objects: ["id", "entries", "last"]
        case .planned: ["epoch"]
        case .capacity: ["epoch", "downloadMB", "peakMB", "freeMB", "ready"]
        case .want: ["hash", "offset"]
        case .data: ["hash", "offset", "length"]
        case .end: ["hash"]
        case .committed: ["id", "doc", "head", "manifestHash"]
        case .conflict: ["id", "heads"]
        case .wantBranch: ["doc", "rev"]
        case .stored: ["id", "doc", "head", "manifestHash"]
        case .error: ["code", "id"]
        case .cancel: ["id"]
        case .done: ["epoch"]
        }
    }

    /// The paginated lists (WIRE «Session and grants»): pages accumulate until `last` is true.
    public var isPaginated: Bool {
        switch self {
        case .roots, .subscribe, .heads, .objects: true
        case .hello, .scope, .history, .wantHistory, .plan, .planned, .capacity, .want, .data, .end, .committed,
             .conflict, .wantBranch, .stored, .error, .cancel, .done: false
        }
    }
}

public enum SyncRootKind: String, CaseIterable, Sendable {
    case library, folder, document
}

public enum SyncScopeState: String, CaseIterable, Sendable {
    case propose, approve, active, revoke
}

public enum SyncHeadKind: String, CaseIterable, Sendable {
    case update, delete, restore, move, exit
}

public enum SyncPlanMode: String, CaseIterable, Sendable {
    case apply, review
}

/// ERROR codes (WIRE «Planning and receipts»). Closed in v1.
public enum SyncErrorCode: String, CaseIterable, Sendable {
    case incompatible = "INCOMPATIBLE"
    case unauthorized = "UNAUTHORIZED"
    case unsupportedType = "UNSUPPORTED_TYPE"
    case noSpace = "NO_SPACE"
    case staleBase = "STALE_BASE"
    case invalidObject = "INVALID_OBJECT"
    /// Malformed frame or message, or an illegal transition.
    case protocolViolation = "PROTOCOL"

    /// Session-wide codes close the connection; the others stop only the identified plan or move group.
    public var closesSession: Bool {
        switch self {
        case .incompatible, .unauthorized, .protocolViolation: true
        case .unsupportedType, .noSpace, .staleBase, .invalidObject: false
        }
    }
}

/// A v1 control message. Exhaustive: adding a type without handling it everywhere fails to compile.
public enum SyncMessage: Equatable, Sendable {
    case hello(Hello)
    case roots(Roots)
    case subscribe(Subscribe)
    case scope(Scope)
    case heads(Heads)
    case history(History)
    case wantHistory(DocRevision)
    case plan(Plan)
    case objects(Objects)
    case planned(epoch: WireUUID)
    case capacity(Capacity)
    case want(Want)
    case data(DataHeader)
    case end(hash: SHA256Hex)
    case committed(Receipt)
    case conflict(Conflict)
    case wantBranch(DocRevision)
    case stored(Receipt)
    case error(ErrorReport)
    case cancel(id: WireUUID)
    case done(epoch: WireUUID)

    public struct Hello: Equatable, Sendable {
        public var v: Int
        public var app: String
        public var adapter: Int
        public var features: [String]
        public var types: [String]
        public var maxBytes: Int

        public init(v: Int, app: String, adapter: Int, features: [String], types: [String], maxBytes: Int) {
            self.v = v
            self.app = app
            self.adapter = adapter
            self.features = features
            self.types = types
            self.maxBytes = maxBytes
        }
    }

    public struct RootEntry: Equatable, Sendable {
        public var id: WireUUID
        public var kind: SyncRootKind
        public var title: String
        /// Optional: the exact bytes this device would send for the root (documents and assets it covers), so the
        /// approving device can check its space before approving (PRD «Before the first transfer»). Absent when unknown.
        public var bytes: Int?

        public init(id: WireUUID, kind: SyncRootKind, title: String, bytes: Int? = nil) {
            self.id = id
            self.kind = kind
            self.title = title
            self.bytes = bytes
        }
    }

    public struct Roots: Equatable, Sendable {
        public var entries: [RootEntry]
        public var last: Bool

        public init(entries: [RootEntry], last: Bool) {
            self.entries = entries
            self.last = last
        }
    }

    public struct SubscribeRoot: Equatable, Sendable {
        public var id: WireUUID
        public var recursive: Bool

        public init(id: WireUUID, recursive: Bool) {
            self.id = id
            self.recursive = recursive
        }
    }

    public struct Subscribe: Equatable, Sendable {
        public var epoch: WireUUID
        public var roots: [SubscribeRoot]
        public var last: Bool

        public init(epoch: WireUUID, roots: [SubscribeRoot], last: Bool) {
            self.epoch = epoch
            self.roots = roots
            self.last = last
        }
    }

    public struct Scope: Equatable, Sendable {
        public var epoch: WireUUID
        public var state: SyncScopeState

        public init(epoch: WireUUID, state: SyncScopeState) {
            self.epoch = epoch
            self.state = state
        }
    }

    public struct HeadEntry: Equatable, Sendable {
        public var doc: WireUUID
        public var rev: WireUUID
        public var kind: SyncHeadKind
        public var digest: SHA256Hex

        public init(doc: WireUUID, rev: WireUUID, kind: SyncHeadKind, digest: SHA256Hex) {
            self.doc = doc
            self.rev = rev
            self.kind = kind
            self.digest = digest
        }
    }

    public struct Heads: Equatable, Sendable {
        public var entries: [HeadEntry]
        public var last: Bool

        public init(entries: [HeadEntry], last: Bool) {
            self.entries = entries
            self.last = last
        }
    }

    public struct History: Equatable, Sendable {
        public var doc: WireUUID
        public var rev: WireUUID
        /// Zero (root revision) to two (merge) parents.
        public var parents: [WireUUID]
        public var digest: SHA256Hex

        public init(doc: WireUUID, rev: WireUUID, parents: [WireUUID], digest: SHA256Hex) {
            self.doc = doc
            self.rev = rev
            self.parents = parents
            self.digest = digest
        }
    }

    /// WANT_HISTORY and WANT_BRANCH.
    public struct DocRevision: Equatable, Sendable {
        public var doc: WireUUID
        public var rev: WireUUID

        public init(doc: WireUUID, rev: WireUUID) {
            self.doc = doc
            self.rev = rev
        }
    }

    public struct Plan: Equatable, Sendable {
        public var id: WireUUID
        public var doc: WireUUID
        /// Expected destination head; nil for content new to the receiver.
        public var base: WireUUID?
        public var head: WireUUID
        public var epoch: WireUUID
        public var manifestHash: SHA256Hex
        /// Manifest length in bytes.
        public var bytes: Int
        /// Every type the resulting document requires, sorted by UTF-8 bytes, without duplicates.
        public var requiredTypes: [String]
        public var mode: SyncPlanMode

        public init(id: WireUUID, doc: WireUUID, base: WireUUID?, head: WireUUID, epoch: WireUUID,
                    manifestHash: SHA256Hex, bytes: Int, requiredTypes: [String], mode: SyncPlanMode) {
            self.id = id
            self.doc = doc
            self.base = base
            self.head = head
            self.epoch = epoch
            self.manifestHash = manifestHash
            self.bytes = bytes
            self.requiredTypes = requiredTypes
            self.mode = mode
        }
    }

    public struct ObjectEntry: Equatable, Sendable {
        public var hash: SHA256Hex
        public var bytes: Int

        public init(hash: SHA256Hex, bytes: Int) {
            self.hash = hash
            self.bytes = bytes
        }
    }

    public struct Objects: Equatable, Sendable {
        /// The PLAN this inventory belongs to.
        public var id: WireUUID
        public var entries: [ObjectEntry]
        public var last: Bool

        public init(id: WireUUID, entries: [ObjectEntry], last: Bool) {
            self.id = id
            self.entries = entries
            self.last = last
        }
    }

    public struct Capacity: Equatable, Sendable {
        public var epoch: WireUUID
        /// Decimal megabytes (10^6 bytes), costs rounded up and free space rounded down.
        public var downloadMB: Int
        public var peakMB: Int
        public var freeMB: Int
        public var ready: Bool

        public init(epoch: WireUUID, downloadMB: Int, peakMB: Int, freeMB: Int, ready: Bool) {
            self.epoch = epoch
            self.downloadMB = downloadMB
            self.peakMB = peakMB
            self.freeMB = freeMB
            self.ready = ready
        }
    }

    public struct Want: Equatable, Sendable {
        public var hash: SHA256Hex
        public var offset: Int

        public init(hash: SHA256Hex, offset: Int) {
            self.hash = hash
            self.offset = offset
        }
    }

    /// DATA: the exact remaining length that the following binary frames carry before END.
    public struct DataHeader: Equatable, Sendable {
        public var hash: SHA256Hex
        public var offset: Int
        public var length: Int

        public init(hash: SHA256Hex, offset: Int, length: Int) {
            self.hash = hash
            self.offset = offset
            self.length = length
        }
    }

    /// COMMITTED and STORED.
    public struct Receipt: Equatable, Sendable {
        public var id: WireUUID
        public var doc: WireUUID
        public var head: WireUUID
        public var manifestHash: SHA256Hex

        public init(id: WireUUID, doc: WireUUID, head: WireUUID, manifestHash: SHA256Hex) {
            self.id = id
            self.doc = doc
            self.head = head
            self.manifestHash = manifestHash
        }
    }

    public struct Conflict: Equatable, Sendable {
        public var id: WireUUID
        /// Exactly two distinct divergent revisions.
        public var heads: [WireUUID]

        public init(id: WireUUID, heads: [WireUUID]) {
            self.id = id
            self.heads = heads
        }
    }

    public struct ErrorReport: Equatable, Sendable {
        public var code: SyncErrorCode
        /// The affected operation (plan or move group), nil for session failures.
        public var id: WireUUID?

        public init(code: SyncErrorCode, id: WireUUID?) {
            self.code = code
            self.id = id
        }
    }

    public var type: SyncMessageType {
        switch self {
        case .hello: .hello
        case .roots: .roots
        case .subscribe: .subscribe
        case .scope: .scope
        case .heads: .heads
        case .history: .history
        case .wantHistory: .wantHistory
        case .plan: .plan
        case .objects: .objects
        case .planned: .planned
        case .capacity: .capacity
        case .want: .want
        case .data: .data
        case .end: .end
        case .committed: .committed
        case .conflict: .conflict
        case .wantBranch: .wantBranch
        case .stored: .stored
        case .error: .error
        case .cancel: .cancel
        case .done: .done
        }
    }
}

/// Why a control message was rejected. `path` names fields and indexes only, never values, so it is safe to log.
public struct SyncMessageError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        case invalidUTF8 = "invalid_utf8"
        case invalidJSON = "invalid_json"
        case duplicateKey = "duplicate_key"
        case notObject = "not_object"
        case missingType = "missing_type"
        case unknownType = "unknown_type"
        case unexpectedField = "unexpected_field"
        case missingField = "missing_field"
        case wrongType = "wrong_type"
        case invalidValue = "invalid_value"
        case duplicateID = "duplicate_id"
        case unsorted
        /// Encoding only: the message does not fit one JSON frame.
        case tooLarge = "too_large"
    }

    public let code: Code
    public let path: String

    public init(_ code: Code, _ path: String = "") {
        self.code = code
        self.path = path
    }

    public var description: String { path.isEmpty ? code.rawValue : "\(code.rawValue) at \(path)" }
}

/// Decodes and encodes control messages. Decoding checks, in order: UTF-8, JSON syntax and duplicate keys, a top-level
/// object, `type`, unexpected fields, missing fields, then each field in signature order. Must stay in step with
/// Messages.kt so both reject the same input with the same code.
public enum SyncMessageCodec {
    public static func decode(_ body: Data) throws -> SyncMessage {
        try decode([UInt8](body))
    }

    public static func decode(_ body: [UInt8]) throws -> SyncMessage {
        let json: SyncJSON
        do {
            json = try StrictJSON.parse(body)
        } catch let error as StrictJSONError {
            switch error.code {
            case .invalidUTF8: throw SyncMessageError(.invalidUTF8)
            case .invalidJSON: throw SyncMessageError(.invalidJSON)
            case .duplicateKey: throw SyncMessageError(.duplicateKey)
            }
        }
        guard case .object(let members) = json else { throw SyncMessageError(.notObject) }
        guard let typeValue = members.first(where: { SyncWire.same($0.key, "type") })?.value else {
            throw SyncMessageError(.missingType)
        }
        guard case .string(let typeName) = typeValue else { throw SyncMessageError(.wrongType, "type") }
        guard let type = SyncMessageType.allCases.first(where: { SyncWire.same($0.rawValue, typeName) }) else {
            throw SyncMessageError(.unknownType)
        }
        let f = try Fields(json, path: type.rawValue, expected: type.fields, alsoAllowed: ["type"])
        switch type {
        case .hello:
            let hello = SyncMessage.Hello(
                v: try f.positiveCount("v"),
                app: try f.string("app") { SyncWire.isAppID($0) },
                adapter: try f.positiveCount("adapter"),
                features: try f.strings("features") { SyncWire.isFeature($0) },
                types: try f.strings("types") { SyncWire.isTypeID($0) },
                maxBytes: try f.positiveCount("maxBytes"))
            return .hello(hello)
        case .roots:
            let entries = try f.objects("entries", fields: ["id", "kind", "title"], optional: ["bytes"]) { e in
                SyncMessage.RootEntry(id: try e.uuid("id"), kind: try e.enumeration("kind"), title: try e.string("title"),
                                      bytes: e.has("bytes") ? try e.count("bytes") : nil)
            }
            try unique(entries.map(\.id), f.path("entries"))
            return .roots(SyncMessage.Roots(entries: entries, last: try f.bool("last")))
        case .subscribe:
            let epoch = try f.uuid("epoch")
            let roots = try f.objects("roots", fields: ["id", "recursive"]) { e in
                SyncMessage.SubscribeRoot(id: try e.uuid("id"), recursive: try e.bool("recursive"))
            }
            try unique(roots.map(\.id), f.path("roots"))
            return .subscribe(SyncMessage.Subscribe(epoch: epoch, roots: roots, last: try f.bool("last")))
        case .scope:
            return .scope(SyncMessage.Scope(epoch: try f.uuid("epoch"), state: try f.enumeration("state")))
        case .heads:
            let entries = try f.objects("entries", fields: ["doc", "rev", "kind", "digest"]) { e in
                SyncMessage.HeadEntry(doc: try e.uuid("doc"), rev: try e.uuid("rev"), kind: try e.enumeration("kind"),
                                      digest: try e.sha256("digest"))
            }
            try unique(entries.map { $0.doc.string + "/" + $0.rev.string }, f.path("entries"))
            return .heads(SyncMessage.Heads(entries: entries, last: try f.bool("last")))
        case .history:
            let doc = try f.uuid("doc")
            let rev = try f.uuid("rev")
            let parents = try f.uuids("parents", maxCount: 2)
            return .history(SyncMessage.History(doc: doc, rev: rev, parents: parents, digest: try f.sha256("digest")))
        case .wantHistory:
            return .wantHistory(SyncMessage.DocRevision(doc: try f.uuid("doc"), rev: try f.uuid("rev")))
        case .plan:
            let plan = SyncMessage.Plan(
                id: try f.uuid("id"),
                doc: try f.uuid("doc"),
                base: try f.nullableUUID("base"),
                head: try f.uuid("head"),
                epoch: try f.uuid("epoch"),
                manifestHash: try f.sha256("manifestHash"),
                bytes: try f.count("bytes"),
                requiredTypes: try f.strings("requiredTypes", sorted: true) { SyncWire.isTypeID($0) },
                mode: try f.enumeration("mode"))
            return .plan(plan)
        case .objects:
            let id = try f.uuid("id")
            let entries = try f.objects("entries", fields: ["hash", "bytes"]) { e in
                SyncMessage.ObjectEntry(hash: try e.sha256("hash"), bytes: try e.count("bytes"))
            }
            try unique(entries.map(\.hash), f.path("entries"))
            return .objects(SyncMessage.Objects(id: id, entries: entries, last: try f.bool("last")))
        case .planned:
            return .planned(epoch: try f.uuid("epoch"))
        case .capacity:
            let capacity = SyncMessage.Capacity(
                epoch: try f.uuid("epoch"),
                downloadMB: try f.count("downloadMB"),
                peakMB: try f.count("peakMB"),
                freeMB: try f.count("freeMB"),
                ready: try f.bool("ready"))
            return .capacity(capacity)
        case .want:
            return .want(SyncMessage.Want(hash: try f.sha256("hash"), offset: try f.count("offset")))
        case .data:
            return .data(SyncMessage.DataHeader(hash: try f.sha256("hash"), offset: try f.count("offset"),
                                                length: try f.count("length")))
        case .end:
            return .end(hash: try f.sha256("hash"))
        case .committed:
            return .committed(try receipt(f))
        case .conflict:
            let id = try f.uuid("id")
            return .conflict(SyncMessage.Conflict(id: id, heads: try f.uuids("heads", minCount: 2, maxCount: 2)))
        case .wantBranch:
            return .wantBranch(SyncMessage.DocRevision(doc: try f.uuid("doc"), rev: try f.uuid("rev")))
        case .stored:
            return .stored(try receipt(f))
        case .error:
            return .error(SyncMessage.ErrorReport(code: try f.enumeration("code"), id: try f.nullableUUID("id")))
        case .cancel:
            return .cancel(id: try f.uuid("id"))
        case .done:
            return .done(epoch: try f.uuid("epoch"))
        }
    }

    /// Compact JSON with `type` first and the other fields in signature order. Refuses a message that does not fit a
    /// JSON frame or that this codec would itself reject, so nothing invalid is ever sent.
    public static func encode(_ message: SyncMessage) throws -> Data {
        let data = SyncJSONWriter.encode(json(message))
        guard data.count <= SyncFrameLimits.maxJSONBody else {
            throw SyncMessageError(.tooLarge, message.type.rawValue)
        }
        guard try decode(data) == message else { throw SyncMessageError(.invalidValue, message.type.rawValue) }
        return data
    }

    public static func frame(_ message: SyncMessage) throws -> SyncFrame {
        try SyncFrame(kind: .json, body: encode(message))
    }

    static func json(_ message: SyncMessage) -> SyncJSON {
        func uuid(_ v: WireUUID) -> SyncJSON { .string(v.string) }
        func sha(_ v: SHA256Hex) -> SyncJSON { .string(v.string) }
        func strings(_ v: [String]) -> SyncJSON { .array(v.map { .string($0) }) }
        let values: [SyncJSON]
        switch message {
        case .hello(let m):
            values = [.int(m.v), .string(m.app), .int(m.adapter), strings(m.features), strings(m.types), .int(m.maxBytes)]
        case .roots(let m):
            values = [.array(m.entries.map { e in
                .object([SyncJSONMember("id", uuid(e.id)), SyncJSONMember("kind", .string(e.kind.rawValue)),
                         SyncJSONMember("title", .string(e.title))] + (e.bytes.map { [SyncJSONMember("bytes", .int($0))] } ?? []))
            }), .bool(m.last)]
        case .subscribe(let m):
            values = [uuid(m.epoch), .array(m.roots.map { r in
                .object([SyncJSONMember("id", uuid(r.id)), SyncJSONMember("recursive", .bool(r.recursive))])
            }), .bool(m.last)]
        case .scope(let m):
            values = [uuid(m.epoch), .string(m.state.rawValue)]
        case .heads(let m):
            values = [.array(m.entries.map { e in
                .object([SyncJSONMember("doc", uuid(e.doc)), SyncJSONMember("rev", uuid(e.rev)),
                         SyncJSONMember("kind", .string(e.kind.rawValue)), SyncJSONMember("digest", sha(e.digest))])
            }), .bool(m.last)]
        case .history(let m):
            values = [uuid(m.doc), uuid(m.rev), .array(m.parents.map(uuid)), sha(m.digest)]
        case .wantHistory(let m), .wantBranch(let m):
            values = [uuid(m.doc), uuid(m.rev)]
        case .plan(let m):
            values = [uuid(m.id), uuid(m.doc), m.base.map(uuid) ?? .null, uuid(m.head), uuid(m.epoch),
                      sha(m.manifestHash), .int(m.bytes), strings(m.requiredTypes), .string(m.mode.rawValue)]
        case .objects(let m):
            values = [uuid(m.id), .array(m.entries.map { e in
                .object([SyncJSONMember("hash", sha(e.hash)), SyncJSONMember("bytes", .int(e.bytes))])
            }), .bool(m.last)]
        case .planned(let epoch), .done(let epoch):
            values = [uuid(epoch)]
        case .capacity(let m):
            values = [uuid(m.epoch), .int(m.downloadMB), .int(m.peakMB), .int(m.freeMB), .bool(m.ready)]
        case .want(let m):
            values = [sha(m.hash), .int(m.offset)]
        case .data(let m):
            values = [sha(m.hash), .int(m.offset), .int(m.length)]
        case .end(let hash):
            values = [sha(hash)]
        case .committed(let m), .stored(let m):
            values = [uuid(m.id), uuid(m.doc), uuid(m.head), sha(m.manifestHash)]
        case .conflict(let m):
            values = [uuid(m.id), .array(m.heads.map(uuid))]
        case .error(let m):
            values = [.string(m.code.rawValue), m.id.map(uuid) ?? .null]
        case .cancel(let id):
            values = [uuid(id)]
        }
        let type = message.type
        precondition(values.count == type.fields.count, "field table out of step for \(type.rawValue)")
        return .object([SyncJSONMember("type", .string(type.rawValue))]
            + zip(type.fields, values).map { SyncJSONMember($0, $1) })
    }

    private static func receipt(_ f: Fields) throws -> SyncMessage.Receipt {
        SyncMessage.Receipt(id: try f.uuid("id"), doc: try f.uuid("doc"), head: try f.uuid("head"),
                            manifestHash: try f.sha256("manifestHash"))
    }

    private static func unique<T: Hashable>(_ values: [T], _ path: String) throws {
        var seen = Set<T>()
        for (i, v) in values.enumerated() where !seen.insert(v).inserted {
            throw SyncMessageError(.duplicateID, "\(path)[\(i)]")
        }
    }

    /// Typed access to the members of one JSON object, after checking the member set.
    struct Fields {
        let members: [SyncJSONMember]
        let prefix: String

        init(_ value: SyncJSON, path: String, expected: [String], alsoAllowed: [String] = []) throws {
            guard case .object(let members) = value else { throw SyncMessageError(.wrongType, path) }
            let allowed = expected + alsoAllowed
            for m in members where !allowed.contains(where: { SyncWire.same($0, m.key) }) {
                throw SyncMessageError(.unexpectedField, path)
            }
            for name in expected where !members.contains(where: { SyncWire.same($0.key, name) }) {
                throw SyncMessageError(.missingField, "\(path).\(name)")
            }
            self.members = members
            self.prefix = path
        }

        func path(_ name: String) -> String { "\(prefix).\(name)" }

        func value(_ name: String) -> SyncJSON {
            members.first { SyncWire.same($0.key, name) }!.value
        }

        func string(_ name: String, valid: (String) -> Bool = { _ in true }) throws -> String {
            try Self.string(value(name), path(name), valid)
        }

        func bool(_ name: String) throws -> Bool {
            guard case .bool(let b) = value(name) else { throw SyncMessageError(.wrongType, path(name)) }
            return b
        }

        func count(_ name: String) throws -> Int {
            guard case .int(let i) = value(name) else { throw SyncMessageError(.wrongType, path(name)) }
            guard SyncWire.isCount(i) else { throw SyncMessageError(.invalidValue, path(name)) }
            return i
        }

        func positiveCount(_ name: String) throws -> Int {
            let i = try count(name)
            guard i > 0 else { throw SyncMessageError(.invalidValue, path(name)) }
            return i
        }

        func uuid(_ name: String) throws -> WireUUID {
            try Self.uuid(value(name), path(name))
        }

        func nullableUUID(_ name: String) throws -> WireUUID? {
            if case .null = value(name) { return nil }
            return try uuid(name)
        }

        func sha256(_ name: String) throws -> SHA256Hex {
            let s = try string(name)
            guard let hash = SHA256Hex(s) else { throw SyncMessageError(.invalidValue, path(name)) }
            return hash
        }

        func enumeration<E: CaseIterable & RawRepresentable>(_ name: String) throws -> E where E.RawValue == String {
            let s = try string(name)
            guard let e = E.allCases.first(where: { SyncWire.same($0.rawValue, s) }) else {
                throw SyncMessageError(.invalidValue, path(name))
            }
            return e
        }

        /// Array of strings: element types and values, then duplicates, then (optionally) ascending UTF-8 order.
        func strings(_ name: String, sorted: Bool = false, valid: (String) -> Bool) throws -> [String] {
            let items = try array(name)
            let values = try items.enumerated().map { i, item in try Self.string(item, "\(path(name))[\(i)]", valid) }
            try SyncMessageCodec.unique(values.map { Array($0.utf8) }, path(name))
            if sorted {
                for i in values.indices.dropFirst() where !SyncWire.precedes(values[i - 1], values[i]) {
                    throw SyncMessageError(.unsorted, "\(path(name))[\(i)]")
                }
            }
            return values
        }

        /// Array of UUIDs: element types and values, then the length bounds, then duplicates.
        func uuids(_ name: String, minCount: Int = 0, maxCount: Int) throws -> [WireUUID] {
            let items = try array(name)
            let values = try items.enumerated().map { i, item in try Self.uuid(item, "\(path(name))[\(i)]") }
            guard values.count >= minCount && values.count <= maxCount else {
                throw SyncMessageError(.invalidValue, path(name))
            }
            try SyncMessageCodec.unique(values, path(name))
            return values
        }

        func objects<T>(_ name: String, fields: [String], optional: [String] = [], _ decode: (Fields) throws -> T) throws -> [T] {
            try array(name).enumerated().map { i, item in
                try decode(Fields(item, path: "\(path(name))[\(i)]", expected: fields, alsoAllowed: optional))
            }
        }

        /// Whether an optional member is present.
        func has(_ name: String) -> Bool { members.contains { SyncWire.same($0.key, name) } }

        private func array(_ name: String) throws -> [SyncJSON] {
            guard case .array(let items) = value(name) else { throw SyncMessageError(.wrongType, path(name)) }
            return items
        }

        private static func string(_ value: SyncJSON, _ path: String, _ valid: (String) -> Bool) throws -> String {
            guard case .string(let s) = value else { throw SyncMessageError(.wrongType, path) }
            guard valid(s) else { throw SyncMessageError(.invalidValue, path) }
            return s
        }

        private static func uuid(_ value: SyncJSON, _ path: String) throws -> WireUUID {
            guard case .string(let s) = value else { throw SyncMessageError(.wrongType, path) }
            guard let id = WireUUID(s) else { throw SyncMessageError(.invalidValue, path) }
            return id
        }
    }
}
