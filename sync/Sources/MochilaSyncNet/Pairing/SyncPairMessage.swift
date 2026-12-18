import Foundation
import MochilaSyncCore

/// PAIR_* control messages (WIRE.md «Pairing»): the only traffic allowed on a connection whose peer is not yet
/// trusted. JSON frames like session messages, `type` first and the other fields in table order, strict decoding
/// (no duplicate, unexpected or missing fields). Twin: SyncPairMessage in :net.
public enum SyncPairMessage: Equatable, Sendable {
    case hello(v: Int, app: String, method: Method, challenge: String?)
    case peer(installation: WireUUID, name: String, platform: SyncPlatform)
    case commit(commitment: SHA256Hex)
    case nonce(String)
    case reveal(String)
    case confirm(accepted: Bool)
    case error(Code)

    public enum Method: String, Sendable {
        case qr, code
    }

    public enum Code: String, CaseIterable, Sendable {
        case expired = "EXPIRED"
        case rateLimited = "RATE_LIMITED"
        case challengeMismatch = "CHALLENGE_MISMATCH"
        case codeMismatch = "CODE_MISMATCH"
        case rejected = "REJECTED"
        case incompatible = "INCOMPATIBLE"
        case protocolViolation = "PROTOCOL"
    }

    /// Display names are 1–64 bytes of UTF-8.
    public static let maxNameBytes = 64

    public var type: String {
        switch self {
        case .hello: "PAIR_HELLO"
        case .peer: "PAIR_PEER"
        case .commit: "PAIR_COMMIT"
        case .nonce: "PAIR_NONCE"
        case .reveal: "PAIR_REVEAL"
        case .confirm: "PAIR_CONFIRM"
        case .error: "PAIR_ERROR"
        }
    }

    static let fields: [String: [String]] = [
        "PAIR_HELLO": ["v", "app", "method", "challenge"],
        "PAIR_PEER": ["installation", "name", "platform"],
        "PAIR_COMMIT": ["commitment"],
        "PAIR_NONCE": ["nonce"],
        "PAIR_REVEAL": ["nonce"],
        "PAIR_CONFIRM": ["accepted"],
        "PAIR_ERROR": ["code"],
    ]
}

public struct SyncPairMessageError: Error, Equatable, Sendable, CustomStringConvertible {
    /// invalid_json, not_object, missing_type, unknown_type, unexpected_field, missing_field, wrong_type, invalid_value
    public let code: String
    public let path: String
    public var description: String { "\(code) at \(path)" }
}

public enum SyncPairMessageCodec {
    public static func encode(_ message: SyncPairMessage) -> Data {
        var members = [SyncJSONMember("type", .string(message.type))]
        switch message {
        case let .hello(v, app, method, challenge):
            members += [SyncJSONMember("v", .int(v)), SyncJSONMember("app", .string(app)),
                        SyncJSONMember("method", .string(method.rawValue)),
                        SyncJSONMember("challenge", challenge.map { .string($0) } ?? .null)]
        case let .peer(installation, name, platform):
            members += [SyncJSONMember("installation", .string(installation.string)), SyncJSONMember("name", .string(name)),
                        SyncJSONMember("platform", .string(platform.rawValue))]
        case let .commit(commitment):
            members.append(SyncJSONMember("commitment", .string(commitment.string)))
        case let .nonce(nonce), let .reveal(nonce):
            members.append(SyncJSONMember("nonce", .string(nonce)))
        case let .confirm(accepted):
            members.append(SyncJSONMember("accepted", .bool(accepted)))
        case let .error(code):
            members.append(SyncJSONMember("code", .string(code.rawValue)))
        }
        return SyncJSONWriter.encode(.object(members))
    }

    public static func frame(_ message: SyncPairMessage) -> SyncFrame {
        // Every PAIR_* message is far below the JSON frame limit.
        try! SyncFrame(kind: .json, body: encode(message))
    }

    public static func decode(_ body: Data) throws -> SyncPairMessage {
        let json: SyncJSON
        do { json = try StrictJSON.parse(body) } catch { throw SyncPairMessageError(code: "invalid_json", path: "") }
        guard case .object(let members) = json else { throw SyncPairMessageError(code: "not_object", path: "") }
        guard let typeValue = members.first(where: { $0.key == "type" })?.value else {
            throw SyncPairMessageError(code: "missing_type", path: "type")
        }
        guard case .string(let type) = typeValue, let fields = SyncPairMessage.fields[type] else {
            throw SyncPairMessageError(code: "unknown_type", path: "type")
        }
        for member in members where member.key != "type" && !fields.contains(member.key) {
            throw SyncPairMessageError(code: "unexpected_field", path: member.key)
        }
        var values: [String: SyncJSON] = [:]
        for member in members { values[member.key] = member.value }
        for field in fields where values[field] == nil { throw SyncPairMessageError(code: "missing_field", path: field) }

        func string(_ key: String) throws -> String {
            guard case .string(let s) = values[key]! else { throw SyncPairMessageError(code: "wrong_type", path: key) }
            return s
        }
        func invalid(_ key: String) -> SyncPairMessageError { SyncPairMessageError(code: "invalid_value", path: key) }
        func hex64(_ key: String) throws -> String {
            let s = try string(key)
            guard SyncWire.isSHA256(s) else { throw invalid(key) }
            return s
        }

        switch type {
        case "PAIR_HELLO":
            guard case .int(let v) = values["v"]! else { throw SyncPairMessageError(code: "wrong_type", path: "v") }
            guard v >= 1, v <= SyncWire.maxCount else { throw invalid("v") }
            let app = try string("app")
            guard SyncWire.isAppID(app) else { throw invalid("app") }
            guard let method = SyncPairMessage.Method(rawValue: try string("method")) else { throw invalid("method") }
            var challenge: String?
            if values["challenge"]! != .null { challenge = try hex64("challenge") }
            guard (method == .qr) == (challenge != nil) else { throw invalid("challenge") }
            return .hello(v: v, app: app, method: method, challenge: challenge)
        case "PAIR_PEER":
            guard let installation = WireUUID(try string("installation")) else { throw invalid("installation") }
            let name = try string("name")
            guard !name.isEmpty, name.utf8.count <= SyncPairMessage.maxNameBytes else { throw invalid("name") }
            guard let platform = SyncPlatform(rawValue: try string("platform")) else { throw invalid("platform") }
            return .peer(installation: installation, name: name, platform: platform)
        case "PAIR_COMMIT":
            return .commit(commitment: SHA256Hex(try hex64("commitment"))!)
        case "PAIR_NONCE":
            return .nonce(try hex64("nonce"))
        case "PAIR_REVEAL":
            return .reveal(try hex64("nonce"))
        case "PAIR_CONFIRM":
            guard case .bool(let accepted) = values["accepted"]! else { throw SyncPairMessageError(code: "wrong_type", path: "accepted") }
            return .confirm(accepted: accepted)
        default:
            guard let code = SyncPairMessage.Code(rawValue: try string("code")) else { throw invalid("code") }
            return .error(code)
        }
    }
}
