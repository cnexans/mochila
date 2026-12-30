import Foundation
import LienzoCore
import MochilaSyncCore

/// Lienzo record payloads (WIRE.md «Manifest and records», Lienzo decisions). Every payload is canonical JSON with
/// sorted keys, no whitespace and integers only, so Swift and Kotlin produce the same bytes from the same rows:
///
/// - Reals (coordinates, sizes, `sortIndex`, `createdAt` in seconds since 1970) are the 16 lowercase hex digits of the
///   IEEE-754 binary64 bits; -0 is written as 0 and non-finite values never occur (they decode as invalid).
/// - IDs are logical UUIDs. A target outside the receiver's visibility is the unavailable target
///   `00000000-0000-0000-0000-000000000000` (`linkedItemId` is then omitted); `lienzo://b/<id>[#<id>]` deep links in
///   note text are rewritten the same way.
/// - Excluded: `kind` (the type ID carries it), `boardId` (the manifest root owns every record), `version`,
///   `updatedAt`, `updatedBy`, `deleted`, `permission` (local), the derived x/y of a card inside a column (null), links
///   and FTS rows.
public enum LienzoSyncCodec {
    public static let unavailable = WireUUID("00000000-0000-0000-0000-000000000000")!

    public static let rootKeys = ["createdAt", "id", "parentId", "title"]
    public static let itemKeys = ["color", "content", "createdAt", "h", "id", "parentItemId", "sortIndex", "w", "x", "y", "z"]
    public static let connectionKeys = ["color", "createdAt", "fromId", "id", "label", "style", "toId"]
    /// Present only when the connection has them: a connection without a shape encodes as it did before shapes existed.
    public static let optionalConnectionKeys = ["points", "shape"]
    /// Content fields by name; all strings except `titleEdited` (bool). `fontSize` is a real (hex string, as above).
    public static let contentKeys = ["assetId", "channel", "contentType", "fontSize", "icon", "iconAssetId", "imageAssetId", "imageURL", "linkedBoardId",
                                     "linkedItemId", "look", "siteName", "summary", "text", "title", "titleEdited", "url", "videoId"]
    public static let assetContentKeys = ["assetId", "iconAssetId", "imageAssetId"]

    // MARK: Reals

    public static func hex(_ d: Double) -> String {
        let v = (d == 0 || !d.isFinite) ? 0.0 : d
        let s = String(v.bitPattern, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    public static func real(_ s: String) -> Double? {
        guard s.utf8.count == 16, s.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let bits = UInt64(s, radix: 16) else { return nil }
        let d = Double(bitPattern: bits)
        guard d.isFinite, !(d == 0 && d.sign == .minus) else { return nil }
        return d
    }

    // MARK: Encoding

    static func obj(_ members: [(String, SyncJSON)]) -> SyncJSON {
        .object(members.map { SyncJSONMember($0.0, $0.1) })
    }

    static func str(_ s: String?) -> SyncJSON { s.map(SyncJSON.string) ?? .null }

    static func encode(_ v: SyncJSON) -> Data {
        // Built from distinct keys only: canonical encoding cannot fail.
        (try? CanonicalJSON.encode(v)) ?? Data()
    }

    public static func rootPayload(id: WireUUID, title: String, parentId: WireUUID?, createdAt: Double) -> Data {
        encode(obj([("createdAt", .string(hex(createdAt))), ("id", .string(id.string)),
                    ("parentId", str(parentId?.string)), ("title", .string(title))]))
    }

    public static func itemPayload(id: WireUUID, item: Item, parentItemId: WireUUID?, content: [(String, SyncJSON)]) -> Data {
        let inColumn = parentItemId != nil
        return encode(obj([
            ("color", str(item.color?.rawValue)),
            ("content", obj(content)),
            ("createdAt", .string(hex(item.createdAt.timeIntervalSince1970))),
            ("h", str(item.h.map(hex))),
            ("id", .string(id.string)),
            ("parentItemId", str(parentItemId?.string)),
            ("sortIndex", .string(hex(item.sortIndex))),
            ("w", .string(hex(item.w))),
            ("x", inColumn ? .null : .string(hex(item.x))),
            ("y", inColumn ? .null : .string(hex(item.y))),
            ("z", .int(item.z)),
        ]))
    }

    public static func connectionPayload(id: WireUUID, connection c: Connection, from: WireUUID, to: WireUUID) -> Data {
        var members: [(String, SyncJSON)] = [
            ("color", str(c.color?.rawValue)),
            ("createdAt", .string(hex(c.createdAt.timeIntervalSince1970))),
            ("fromId", .string(from.string)),
            ("id", .string(id.string)),
            ("label", str(c.label)),
            ("style", str(c.style?.rawValue)),
            ("toId", .string(to.string)),
        ]
        if let shape = c.shape { members.append(("shape", .string(shape.rawValue))) }
        if let points = c.points, !points.isEmpty {
            members.append(("points", .array(points.flatMap { [.string(hex($0.x)), .string(hex($0.y))] })))
        }
        return encode(obj(members))
    }

    /// Rewrites `lienzo://b/<board>[#<item>]` links with `map` (unknown IDs are left unchanged). IDs are runs of
    /// `[0-9a-z-]`, which covers native IDs and logical UUIDs.
    public static func rewriteDeepLinks(_ text: String, _ map: (_ board: String, _ item: String?) throws -> (String, String?)) rethrows -> String {
        let marker = "lienzo://b/"
        guard text.contains(marker) else { return text }
        func isID(_ c: Character) -> Bool { c.isASCII && (c.isLowercase || c.isNumber || c == "-") }
        var out = ""
        var rest = Substring(text)
        while let r = rest.range(of: marker) {
            out += rest[..<r.upperBound]
            rest = rest[r.upperBound...]
            let board = rest.prefix(while: isID)
            rest = rest.dropFirst(board.count)
            var item: Substring?
            if rest.first == "#" {
                let i = rest.dropFirst().prefix(while: isID)
                if !i.isEmpty { item = i; rest = rest.dropFirst(1 + i.count) }
            }
            if board.isEmpty {
                if let item { out += "#" + item }
                continue
            }
            let (b, i) = try map(String(board), item.map(String.init))
            out += b
            if let i { out += "#" + i }
        }
        return out + rest
    }

    // MARK: Decoding

    /// A decoded logical record, before IDs are translated back to local ones.
    public enum Record: Equatable {
        case root(Root)
        case item(ItemRecord)
        case connection(ConnectionRecord)
    }

    public struct Root: Equatable {
        public var id: WireUUID
        public var title: String
        public var parentId: WireUUID?
        public var createdAt: Double
    }

    public struct ItemRecord: Equatable {
        public var id: WireUUID
        public var kind: ItemKind
        public var x: Double?
        public var y: Double?
        public var w: Double
        public var h: Double?
        public var z: Int
        public var color: ItemColor?
        public var parentItemId: WireUUID?
        public var sortIndex: Double
        public var createdAt: Double
        /// Logical content: strings (IDs logical) and `titleEdited`.
        public var content: [String: SyncJSON]
    }

    public struct ConnectionRecord: Equatable {
        public var id: WireUUID
        public var fromId: WireUUID
        public var toId: WireUUID
        public var label: String?
        public var color: ItemColor?
        public var style: ConnectionStyle?
        public var shape: ConnectionShape?
        public var points: [ConnectionPoint]?
        public var createdAt: Double
    }

    /// Strictly decodes one payload of `type` (exact key set, types, IDs). Errors name the field, never values.
    public static func decode(_ data: Data, type: String, path: String) throws -> Record {
        func fail(_ field: String) -> SyncAdapterError { SyncAdapterError(.invalidObject, path + (field.isEmpty ? "" : "." + field)) }
        guard CanonicalJSON.isCanonical(Array(data)), let parsed = try? StrictJSON.parse(data), case .object(let members) = parsed else {
            throw fail("")
        }
        var m: [String: SyncJSON] = [:]
        for member in members { m[member.key] = member.value }
        func keys(_ expected: [String]) throws {
            guard Set(m.keys) == Set(expected) else { throw fail("keys") }
        }
        func uuid(_ k: String) throws -> WireUUID {
            guard case .string(let s)? = m[k], let u = WireUUID(s) else { throw fail(k) }
            return u
        }
        func optUUID(_ k: String) throws -> WireUUID? {
            if case .null? = m[k] { return nil }
            return try uuid(k)
        }
        func real(_ k: String) throws -> Double {
            guard case .string(let s)? = m[k], let d = Self.real(s) else { throw fail(k) }
            return d
        }
        func optReal(_ k: String) throws -> Double? {
            if case .null? = m[k] { return nil }
            return try real(k)
        }
        func string(_ k: String) throws -> String {
            guard case .string(let s)? = m[k] else { throw fail(k) }
            return s
        }
        func optString(_ k: String) throws -> String? {
            if case .null? = m[k] { return nil }
            return try string(k)
        }
        func color(_ k: String) throws -> ItemColor? {
            guard let s = try optString(k) else { return nil }
            guard let c = ItemColor(rawValue: s) else { throw fail(k) }
            return c
        }
        /// Bend points as x, y, x, y… reals; nil when absent, never empty.
        func points(_ k: String) throws -> [ConnectionPoint]? {
            guard let value = m[k] else { return nil }
            guard case .array(let a) = value, !a.isEmpty, a.count % 2 == 0, a.count <= 2 * ConnectionPoint.maxCount else { throw fail(k) }
            let reals = try a.map { v -> Double in
                guard case .string(let s) = v, let d = Self.real(s), abs(d) <= Geometry.maxCoordinate else { throw fail(k) }
                return d
            }
            return stride(from: 0, to: reals.count, by: 2).map { ConnectionPoint(x: reals[$0], y: reals[$0 + 1]) }
        }
        if let s = SyncStructuralType.fromSyncTypeID(type) {
            switch s {
            case .root:
                try keys(rootKeys)
                return .root(Root(id: try uuid("id"), title: try string("title"), parentId: try optUUID("parentId"),
                                  createdAt: try real("createdAt")))
            case .connection:
                try keys(connectionKeys + optionalConnectionKeys.filter { m[$0] != nil })
                var style: ConnectionStyle?
                if let raw = try optString("style") {
                    guard let st = ConnectionStyle(rawValue: raw) else { throw fail("style") }
                    style = st
                }
                var shape: ConnectionShape?
                if m["shape"] != nil {
                    guard let sh = ConnectionShape(rawValue: try string("shape")) else { throw fail("shape") }
                    shape = sh
                }
                return .connection(ConnectionRecord(id: try uuid("id"), fromId: try uuid("fromId"), toId: try uuid("toId"),
                                                    label: try optString("label"), color: try color("color"), style: style,
                                                    shape: shape, points: try points("points"), createdAt: try real("createdAt")))
            }
        }
        guard let kind = ItemKind.fromSyncTypeID(type) else { throw SyncAdapterError(.unsupportedType, path + ".type") }
        try keys(itemKeys)
        guard case .object(let contentMembers)? = m["content"] else { throw fail("content") }
        var content: [String: SyncJSON] = [:]
        for member in contentMembers {
            guard contentKeys.contains(member.key) else { throw fail("content") }
            switch (member.key, member.value) {
            case ("titleEdited", .bool): break
            case ("titleEdited", _): throw fail("content.titleEdited")
            case ("linkedBoardId", .string(let s)), ("linkedItemId", .string(let s)):
                guard WireUUID(s) != nil else { throw fail("content." + member.key) }
            case (let k, .string(let s)) where assetContentKeys.contains(k):
                guard SHA256Hex(s) != nil else { throw fail("content." + k) }
            case ("fontSize", .string(let s)):
                guard let v = LienzoSyncCodec.real(s), v > 0 else { throw fail("content.fontSize") }
            case (_, .string): break
            default: throw fail("content." + member.key)
            }
            content[member.key] = member.value
        }
        // Only `lienzo.note.v2` and `v3` carry a look, and always one; only `v3` carries a font size, and always one.
        let element = type == ItemKind.elementSyncTypeID || type == ItemKind.scaledTextSyncTypeID
        guard (content["look"] != nil) == element else { throw fail("content.look") }
        guard (content["fontSize"] != nil) == (type == ItemKind.scaledTextSyncTypeID) else { throw fail("content.fontSize") }
        guard content["icon"] == nil || content["look"] != nil else { throw fail("content.icon") }
        guard case .int(let z)? = m["z"] else { throw fail("z") }
        let parent = try optUUID("parentItemId")
        let x = try optReal("x"), y = try optReal("y")
        // A card in a column has derived x/y (null); a free card has both.
        guard (parent == nil) == (x != nil), (x == nil) == (y == nil) else { throw fail("x") }
        return .item(ItemRecord(id: try uuid("id"), kind: kind, x: x, y: y, w: try real("w"), h: try optReal("h"), z: z,
                                color: try color("color"), parentItemId: parent, sortIndex: try real("sortIndex"),
                                createdAt: try real("createdAt"), content: content))
    }
}
