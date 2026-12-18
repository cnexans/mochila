import Foundation

/// Scalar rules shared by every sync message (RFC «Session protocol v1», WIRE.md). Checks run on UTF-8 bytes so that
/// Swift's canonical string equivalence never makes two different wire values equal. Must stay in step with
/// WireValues.kt.
public enum SyncWire {
    /// Counts are nonnegative integers up to 2^53−1, the largest integer every JSON implementation represents exactly.
    public static let maxCount = 9_007_199_254_740_991
    public static let maxTypeIDLength = 64
    public static let maxAppIDLength = 32
    public static let maxFeatureLength = 64
    public static let maxMIMELength = 127

    public static func isCount(_ value: Int) -> Bool { value >= 0 && value <= maxCount }

    /// Lowercase hyphenated UUID text (8-4-4-4-12 hex digits). The version is not checked.
    public static func isUUID(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count == 36 else { return false }
        for (i, b) in bytes.enumerated() {
            if i == 8 || i == 13 || i == 18 || i == 23 {
                guard b == UInt8(ascii: "-") else { return false }
            } else {
                guard isLowerHex(b) else { return false }
            }
        }
        return true
    }

    /// Lowercase hex SHA-256 digest (64 digits).
    public static func isSHA256(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        return bytes.count == 64 && bytes.allSatisfy(isLowerHex)
    }

    /// Versioned type ID `app.name.vN`: app `[a-z][a-z0-9]*`, name `[a-z][a-z0-9_]*`, N without leading zeros.
    public static func isTypeID(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard !bytes.isEmpty, bytes.count <= maxTypeIDLength else { return false }
        let parts = bytes.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        guard isName(parts[0], allowUnderscore: false), isName(parts[1], allowUnderscore: true) else { return false }
        let version = Array(parts[2])
        guard version.count >= 2, version[0] == UInt8(ascii: "v"), version[1] != UInt8(ascii: "0") else { return false }
        return version.dropFirst().allSatisfy(isDigit)
    }

    /// HELLO `app`: `[a-z][a-z0-9]*`, at most 32 bytes. Whether it names this app is a negotiation question.
    public static func isAppID(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        return bytes.count <= maxAppIDLength && isName(bytes[...], allowUnderscore: false)
    }

    /// HELLO feature: `[a-z][a-z0-9._-]*`, at most 64 bytes. Unknown features are ignored, not rejected.
    public static func isFeature(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard let first = bytes.first, bytes.count <= maxFeatureLength, isLower(first) else { return false }
        return bytes.allSatisfy { isLower($0) || isDigit($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_")
            || $0 == UInt8(ascii: "-") }
    }

    /// Asset MIME type `type/subtype` without parameters, lowercase, at most 127 bytes. Each part starts with
    /// `[a-z0-9]` and continues with `[a-z0-9!#$&^_.+-]` (RFC 6838 restricted names).
    public static func isMIME(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard bytes.count <= maxMIMELength else { return false }
        let parts = bytes.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            guard let first = part.first, isLower(first) || isDigit(first) else { return false }
            return part.allSatisfy { isLower($0) || isDigit($0) || Array("!#$&^_.+-".utf8).contains($0) }
        }
    }

    /// Wire ordering of strings: lexicographic by UTF-8 bytes.
    public static func precedes(_ a: String, _ b: String) -> Bool {
        a.utf8.lexicographicallyPrecedes(b.utf8)
    }

    /// Byte-wise string equality (Swift's `==` applies canonical equivalence).
    public static func same(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    private static func isName(_ bytes: ArraySlice<UInt8>, allowUnderscore: Bool) -> Bool {
        guard let first = bytes.first, isLower(first) else { return false }
        return bytes.allSatisfy { isLower($0) || isDigit($0) || (allowUnderscore && $0 == UInt8(ascii: "_")) }
    }

    private static func isLower(_ b: UInt8) -> Bool { b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z") }
    private static func isDigit(_ b: UInt8) -> Bool { b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") }
    private static func isLowerHex(_ b: UInt8) -> Bool { isDigit(b) || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f")) }
}

/// A validated wire UUID (lowercase text).
public struct WireUUID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let string: String

    public init?(_ string: String) {
        guard SyncWire.isUUID(string) else { return nil }
        self.string = string
    }

    public init(_ uuid: UUID) {
        string = uuid.uuidString.lowercased()
    }

    public static func random() -> WireUUID { WireUUID(UUID()) }

    public static func < (a: Self, b: Self) -> Bool { SyncWire.precedes(a.string, b.string) }

    public var description: String { string }
}

/// A validated lowercase hex SHA-256 digest.
public struct SHA256Hex: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let string: String

    public init?(_ string: String) {
        guard SyncWire.isSHA256(string) else { return nil }
        self.string = string
    }

    public static func < (a: Self, b: Self) -> Bool { SyncWire.precedes(a.string, b.string) }

    public var description: String { string }
}
