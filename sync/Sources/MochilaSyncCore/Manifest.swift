import Foundation

/// The negotiated protocol, app and adapter versions a manifest must carry (the HELLO triple).
public struct SyncProtocolID: Equatable, Hashable, Sendable {
    public var v: Int
    public var app: String
    public var adapter: Int

    public init(v: Int = 1, app: String, adapter: Int = 1) {
        self.v = v
        self.app = app
        self.adapter = adapter
    }
}

/// A binary asset referenced by a record, by content (WIRE.md «Manifest and records»). Never a file path.
public struct SyncAssetRef: Equatable, Sendable {
    public var hash: SHA256Hex
    public var bytes: Int
    public var mime: String

    public init(hash: SHA256Hex, bytes: Int, mime: String) {
        self.hash = hash
        self.bytes = bytes
        self.mime = mime
    }
}

/// One logical record of a revision: its payload is the immutable object `hash` of length `bytes`.
public struct SyncRecordDescriptor: Equatable, Sendable {
    public var id: WireUUID
    public var type: String
    public var hash: SHA256Hex
    public var bytes: Int
    /// Records of the same manifest this one requires, ascending.
    public var refs: [WireUUID]
    /// Ascending by hash.
    public var assets: [SyncAssetRef]

    public init(id: WireUUID, type: String, hash: SHA256Hex, bytes: Int, refs: [WireUUID], assets: [SyncAssetRef]) {
        self.id = id
        self.type = type
        self.hash = hash
        self.bytes = bytes
        self.refs = refs
        self.assets = assets
    }
}

/// The move group a revision belongs to (RFC «Lienzo moves across grants»).
public struct SyncMoveGroup: Equatable, Sendable {
    public var id: WireUUID
    /// Visible member documents, ascending; includes the manifest's own document.
    public var members: [WireUUID]

    public init(id: WireUUID, members: [WireUUID]) {
        self.id = id
        self.members = members
    }
}

/// An immutable revision manifest (WIRE.md «Manifest and records»). Its canonical bytes are what HEADS and HISTORY
/// digest and what PLAN binds through `manifestHash`.
public struct SyncManifest: Equatable, Sendable {
    public var v: Int
    public var adapter: Int
    public var app: String
    public var doc: WireUUID
    public var rev: WireUUID
    public var author: WireUUID
    public var parents: [WireUUID]
    public var kind: SyncHeadKind
    public var root: WireUUID?
    public var records: [SyncRecordDescriptor]
    public var affected: [WireUUID]
    public var group: SyncMoveGroup?

    public init(v: Int = 1, adapter: Int = 1, app: String, doc: WireUUID, rev: WireUUID, author: WireUUID,
                parents: [WireUUID], kind: SyncHeadKind, root: WireUUID?, records: [SyncRecordDescriptor],
                affected: [WireUUID], group: SyncMoveGroup?) {
        self.v = v
        self.adapter = adapter
        self.app = app
        self.doc = doc
        self.rev = rev
        self.author = author
        self.parents = parents
        self.kind = kind
        self.root = root
        self.records = records
        self.affected = affected
        self.group = group
    }

    public var protocolID: SyncProtocolID { SyncProtocolID(v: v, app: app, adapter: adapter) }

    /// The type IDs the records use, deduplicated and ascending by UTF-8 bytes: what PLAN `requiredTypes` must list.
    public var requiredTypes: [String] {
        var seen = Set<[UInt8]>()
        return records.map(\.type).filter { seen.insert(Array($0.utf8)).inserted }.sorted(by: SyncWire.precedes)
    }
}

/// Why a manifest was rejected. `path` names fields and indexes only, never values, so it is safe to log.
public struct SyncManifestError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        case invalidUTF8 = "invalid_utf8"
        case invalidJSON = "invalid_json"
        case duplicateKey = "duplicate_key"
        case notObject = "not_object"
        case unexpectedField = "unexpected_field"
        case missingField = "missing_field"
        case wrongType = "wrong_type"
        case invalidValue = "invalid_value"
        case duplicateID = "duplicate_id"
        case unsorted
        /// A ref or the root names a record missing from the manifest.
        case missingRef = "missing_ref"
        /// One hash is listed with two different lengths.
        case inconsistentSize = "inconsistent_size"
        /// Otherwise valid, but the bytes are not canonical JSON.
        case notCanonical = "not_canonical"
    }

    public let code: Code
    public let path: String

    public init(_ code: Code, _ path: String = "") {
        self.code = code
        self.path = path
    }

    public var description: String { path.isEmpty ? code.rawValue : "\(code.rawValue) at \(path)" }
}

/// Decodes, validates and encodes manifests. Checks run in a fixed order so Swift and Kotlin report the same first
/// failure: JSON, the member sets, each field in table order, the expected protocol, the cross-field rules and finally
/// canonical form (WIRE.md «Manifest and records»). Must stay in step with Manifest.kt.
public enum SyncManifestCodec {
    /// Table order of the manifest fields (encoders emit them sorted, as canonical JSON requires).
    public static let fields = ["v", "adapter", "app", "doc", "rev", "author", "parents", "kind", "root", "records",
                                "affected", "group"]
    static let recordFields = ["id", "type", "hash", "bytes", "refs", "assets"]
    static let assetFields = ["hash", "bytes", "mime"]
    static let groupFields = ["id", "members"]

    /// Decodes `bytes` as a manifest for the session `expecting` (nil skips that comparison).
    public static func decode(_ bytes: Data, expecting: SyncProtocolID?) throws -> SyncManifest {
        try decode([UInt8](bytes), expecting: expecting)
    }

    public static func decode(_ bytes: [UInt8], expecting: SyncProtocolID?) throws -> SyncManifest {
        let json: SyncJSON
        do {
            json = try StrictJSON.parse(bytes)
        } catch let error as StrictJSONError {
            switch error.code {
            case .invalidUTF8: throw SyncManifestError(.invalidUTF8)
            case .invalidJSON: throw SyncManifestError(.invalidJSON)
            case .duplicateKey: throw SyncManifestError(.duplicateKey)
            }
        }
        guard case .object = json else { throw SyncManifestError(.notObject) }
        let manifest = try mapped { try structure(json) }
        try validate(manifest, expecting: expecting)
        guard CanonicalJSON.isCanonical(bytes) else { throw SyncManifestError(.notCanonical, "manifest") }
        return manifest
    }

    /// Canonical bytes of a valid manifest. Refuses one that `decode` would reject.
    public static func encode(_ manifest: SyncManifest) throws -> Data {
        let data = try CanonicalJSON.encode(json(manifest))
        guard try decode(data, expecting: manifest.protocolID) == manifest else {
            throw SyncManifestError(.invalidValue, "manifest")
        }
        return data
    }

    // MARK: Structure

    private static func mapped<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as SyncMessageError {
            throw SyncManifestError(SyncManifestError.Code(rawValue: error.code.rawValue) ?? .invalidValue, error.path)
        }
    }

    private typealias Fields = SyncMessageCodec.Fields

    private static func structure(_ json: SyncJSON) throws -> SyncManifest {
        let f = try Fields(json, path: "manifest", expected: fields)
        let v = try f.positiveCount("v")
        let adapter = try f.positiveCount("adapter")
        let app = try f.string("app") { SyncWire.isAppID($0) }
        let doc = try f.uuid("doc")
        let rev = try f.uuid("rev")
        let author = try f.uuid("author")
        let parents = try f.uuids("parents", maxCount: 2)
        let kind: SyncHeadKind = try f.enumeration("kind")
        let root = try f.nullableUUID("root")
        let records = try f.objects("records", fields: recordFields) { r in
            SyncRecordDescriptor(
                id: try r.uuid("id"),
                type: try r.string("type") { SyncWire.isTypeID($0) },
                hash: try r.sha256("hash"),
                bytes: try r.count("bytes"),
                refs: try ascendingUUIDs(r, "refs"),
                assets: try ascendingAssets(r))
        }
        try ascending(records.map(\.id.string), f.path("records"))
        let affected = try ascendingUUIDs(f, "affected")
        var group: SyncMoveGroup?
        if f.value("group") != .null {
            let g = try Fields(f.value("group"), path: f.path("group"), expected: groupFields)
            group = SyncMoveGroup(id: try g.uuid("id"), members: try ascendingUUIDs(g, "members"))
        }
        return SyncManifest(v: v, adapter: adapter, app: app, doc: doc, rev: rev, author: author, parents: parents,
                            kind: kind, root: root, records: records, affected: affected, group: group)
    }

    private static func ascendingUUIDs(_ f: Fields, _ name: String) throws -> [WireUUID] {
        let ids = try f.uuids(name, maxCount: .max)
        try ascending(ids.map(\.string), f.path(name))
        return ids
    }

    private static func ascendingAssets(_ r: Fields) throws -> [SyncAssetRef] {
        let assets = try r.objects("assets", fields: assetFields) { a in
            SyncAssetRef(hash: try a.sha256("hash"), bytes: try a.count("bytes"),
                         mime: try a.string("mime") { SyncWire.isMIME($0) })
        }
        try ascending(assets.map(\.hash.string), r.path("assets"))
        return assets
    }

    /// Duplicates first (`duplicate_id`), then strict ascending UTF-8 order (`unsorted`), at the offending index.
    private static func ascending(_ keys: [String], _ path: String) throws {
        var seen = Set<[UInt8]>()
        for (i, key) in keys.enumerated() where !seen.insert(Array(key.utf8)).inserted {
            throw SyncManifestError(.duplicateID, "\(path)[\(i)]")
        }
        for i in keys.indices.dropFirst() where !SyncWire.precedes(keys[i - 1], keys[i]) {
            throw SyncManifestError(.unsorted, "\(path)[\(i)]")
        }
    }

    // MARK: Semantics

    private static func validate(_ m: SyncManifest, expecting: SyncProtocolID?) throws {
        if let expected = expecting {
            guard m.v == expected.v else { throw SyncManifestError(.invalidValue, "manifest.v") }
            guard m.adapter == expected.adapter else { throw SyncManifestError(.invalidValue, "manifest.adapter") }
            guard SyncWire.same(m.app, expected.app) else { throw SyncManifestError(.invalidValue, "manifest.app") }
        }
        if let i = m.parents.firstIndex(of: m.rev) {
            throw SyncManifestError(.invalidValue, "manifest.parents[\(i)]")
        }
        let ids = Set(m.records.map(\.id))
        switch m.kind {
        case .delete, .exit:
            guard m.root == nil else { throw SyncManifestError(.invalidValue, "manifest.root") }
            guard m.records.isEmpty else { throw SyncManifestError(.invalidValue, "manifest.records") }
            guard !m.affected.isEmpty else { throw SyncManifestError(.invalidValue, "manifest.affected") }
        case .update, .restore, .move:
            guard let root = m.root else { throw SyncManifestError(.invalidValue, "manifest.root") }
            guard ids.contains(root) else { throw SyncManifestError(.missingRef, "manifest.root") }
            guard m.affected.isEmpty else { throw SyncManifestError(.invalidValue, "manifest.affected") }
        }
        for (i, record) in m.records.enumerated() {
            for (j, ref) in record.refs.enumerated() {
                let path = "manifest.records[\(i)].refs[\(j)]"
                guard ref != record.id else { throw SyncManifestError(.invalidValue, path) }
                guard ids.contains(ref) else { throw SyncManifestError(.missingRef, path) }
            }
        }
        switch m.kind {
        case .move:
            guard m.group != nil else { throw SyncManifestError(.invalidValue, "manifest.group") }
        case .delete, .restore:
            guard m.group == nil else { throw SyncManifestError(.invalidValue, "manifest.group") }
        case .update, .exit:
            break
        }
        if let group = m.group, !group.members.contains(m.doc) {
            throw SyncManifestError(.invalidValue, "manifest.group.members")
        }
        // Content addressing: every listing of one hash, payload or asset, must give the same length.
        var sizes: [SHA256Hex: Int] = [:]
        func note(_ hash: SHA256Hex, _ bytes: Int, _ path: String) throws {
            if let known = sizes.updateValue(bytes, forKey: hash), known != bytes {
                throw SyncManifestError(.inconsistentSize, path)
            }
        }
        for (i, record) in m.records.enumerated() {
            try note(record.hash, record.bytes, "manifest.records[\(i)].bytes")
            for (j, asset) in record.assets.enumerated() {
                try note(asset.hash, asset.bytes, "manifest.records[\(i)].assets[\(j)].bytes")
            }
        }
    }

    // MARK: Encoding

    static func json(_ m: SyncManifest) -> SyncJSON {
        func uuid(_ v: WireUUID) -> SyncJSON { .string(v.string) }
        func uuids(_ v: [WireUUID]) -> SyncJSON { .array(v.map(uuid)) }
        let records: [SyncJSON] = m.records.map { r in
            .object([
                SyncJSONMember("id", uuid(r.id)),
                SyncJSONMember("type", .string(r.type)),
                SyncJSONMember("hash", .string(r.hash.string)),
                SyncJSONMember("bytes", .int(r.bytes)),
                SyncJSONMember("refs", uuids(r.refs)),
                SyncJSONMember("assets", .array(r.assets.map { a in
                    .object([SyncJSONMember("hash", .string(a.hash.string)), SyncJSONMember("bytes", .int(a.bytes)),
                             SyncJSONMember("mime", .string(a.mime))])
                })),
            ])
        }
        let group: SyncJSON = m.group.map { g in
            .object([SyncJSONMember("id", uuid(g.id)), SyncJSONMember("members", uuids(g.members))])
        } ?? .null
        let values: [SyncJSON] = [.int(m.v), .int(m.adapter), .string(m.app), uuid(m.doc), uuid(m.rev), uuid(m.author),
                                  uuids(m.parents), .string(m.kind.rawValue), m.root.map(uuid) ?? .null,
                                  .array(records), uuids(m.affected), group]
        return .object(zip(fields, values).map { SyncJSONMember($0, $1) })
    }
}
