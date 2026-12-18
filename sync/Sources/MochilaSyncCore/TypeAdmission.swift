import Foundation

/// Which peer offers a plan. The sender must have advertised every required type and the receiver must support it.
public enum SyncPlanDirection: String, CaseIterable, Sendable {
    /// The peer offers the plan and this device would apply it.
    case incoming
    /// This device offers the plan to the peer.
    case outgoing
}

/// HELLO type lists that cannot belong to one session: an ID outside the session app. Ends negotiation with
/// INCOMPATIBLE. `path` is `local[i]` or `remote[i]`.
public struct SyncTypeListError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        case crossApp = "cross_app"
    }

    public let code: Code
    public let path: String

    public var errorCode: SyncErrorCode { .incompatible }
    public var description: String { "\(code.rawValue) at \(path)" }
}

/// Why one plan is not admitted. Always reported as `ERROR(UNSUPPORTED_TYPE, plan)`; the plan's document keeps its
/// prior state and other plans continue (RFC «Mandatory type allowlist»).
public struct SyncTypeRejection: Equatable, Sendable, CustomStringConvertible {
    public enum Reason: String, CaseIterable, Sendable {
        /// The type belongs to another app's namespace.
        case crossApp = "cross_app"
        /// The sending peer never advertised the type: a false capability claim.
        case unadvertised
        /// The receiving peer does not support the type (unknown, future version or not implemented).
        case unsupported
        /// A validated record uses a type missing from `requiredTypes`.
        case undeclared
        /// `requiredTypes` lists a type no record uses.
        case overdeclared
    }

    public let reason: Reason
    /// The offending type ID. Type IDs are public vocabulary, so this is safe to log.
    public let type: String

    public init(_ reason: Reason, _ type: String) {
        self.reason = reason
        self.type = type
    }

    public var errorCode: SyncErrorCode { .unsupportedType }
    public var description: String { "\(reason.rawValue) \(type)" }
}

/// Type admission for one session (RFC «Mandatory type allowlist»). Built from both HELLO `types` lists; decides per
/// plan, first from the declared `requiredTypes` before any object is requested, then again from the validated
/// manifest records before anything is applied. Must stay in step with TypeAdmission.kt.
public struct SyncTypeAdmission: Sendable {
    public let app: String
    /// What this device advertised (only types with a working codec).
    public let local: [String]
    /// What the peer advertised.
    public let remote: [String]
    private let localSet: Set<[UInt8]>
    private let remoteSet: Set<[UInt8]>

    public init(app: String, local: [String], remote: [String]) throws {
        for (side, list) in [("local", local), ("remote", remote)] {
            if let i = list.firstIndex(where: { !Self.belongs($0, to: app) }) {
                throw SyncTypeListError(code: .crossApp, path: "\(side)[\(i)]")
            }
        }
        self.app = app
        self.local = local
        self.remote = remote
        localSet = Set(local.map { Array($0.utf8) })
        remoteSet = Set(remote.map { Array($0.utf8) })
    }

    /// Types both peers advertised, ascending by UTF-8 bytes. Only these can appear in an admitted plan.
    public var common: [String] {
        local.filter { remoteSet.contains(Array($0.utf8)) }.sorted(by: SyncWire.precedes)
    }

    /// The check before requesting objects: each declared type, in order, must be in the session app, advertised by
    /// the sender and supported by the receiver. Returns nil when admitted.
    public func checkPlan(requiredTypes: [String], direction: SyncPlanDirection) -> SyncTypeRejection? {
        let (sender, receiver) = direction == .incoming ? (remoteSet, localSet) : (localSet, remoteSet)
        for type in requiredTypes {
            if !Self.belongs(type, to: app) { return SyncTypeRejection(.crossApp, type) }
            if !sender.contains(Array(type.utf8)) { return SyncTypeRejection(.unadvertised, type) }
            if !receiver.contains(Array(type.utf8)) { return SyncTypeRejection(.unsupported, type) }
        }
        return nil
    }

    /// The check before applying: `checkPlan`, then the set recomputed from the validated records must equal the
    /// declared one. The first recomputed type that is not declared is reported before the first declared type that
    /// no record uses.
    public func checkManifest(requiredTypes: [String], manifest: SyncManifest,
                              direction: SyncPlanDirection) -> SyncTypeRejection? {
        if let rejection = checkPlan(requiredTypes: requiredTypes, direction: direction) { return rejection }
        let recomputed = manifest.requiredTypes
        let declared = Set(requiredTypes.map { Array($0.utf8) })
        let used = Set(recomputed.map { Array($0.utf8) })
        if let type = recomputed.first(where: { !declared.contains(Array($0.utf8)) }) {
            return SyncTypeRejection(.undeclared, type)
        }
        if let type = requiredTypes.first(where: { !used.contains(Array($0.utf8)) }) {
            return SyncTypeRejection(.overdeclared, type)
        }
        return nil
    }

    /// True when the type ID's namespace (the part before the first dot) is exactly `app`.
    public static func belongs(_ type: String, to app: String) -> Bool {
        let bytes = Array(type.utf8)
        let namespace = bytes.prefix { $0 != UInt8(ascii: ".") }
        return namespace.count < bytes.count && namespace.elementsEqual(app.utf8)
    }
}
