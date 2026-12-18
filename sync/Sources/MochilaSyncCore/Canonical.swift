import CryptoKit
import Foundation

/// Why a value has no canonical encoding. `path` names keys and indexes only, never values.
public struct CanonicalJSONError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        /// Two members of one object have byte-identical keys.
        case duplicateKey = "duplicate_key"
    }

    public let code: Code
    public let path: String

    public var description: String { "\(code.rawValue) at \(path)" }
}

/// Canonical JSON (WIRE.md «Canonical JSON»): object members sorted by the UTF-8 bytes of their keys, no whitespace,
/// integers only, the minimal escapes of `SyncJSONWriter`, non-ASCII as raw UTF-8 and no Unicode normalization. Two
/// implementations that agree on the value produce the same bytes, so a digest of those bytes identifies the value.
/// Must stay in step with Canonical.kt.
public enum CanonicalJSON {
    public static func encode(_ value: SyncJSON) throws -> Data {
        var out: [UInt8] = []
        try write(value, path: "$", to: &out)
        return Data(out)
    }

    /// Strictly parses `bytes` and returns their canonical encoding. Throws `StrictJSONError` for invalid JSON.
    public static func canonicalize(_ bytes: [UInt8]) throws -> Data {
        // StrictJSON already rejects duplicate keys, so the value always has a canonical form.
        try encode(StrictJSON.parse(bytes))
    }

    /// True when `bytes` are valid JSON written exactly in canonical form.
    public static func isCanonical(_ bytes: [UInt8]) -> Bool {
        guard let canonical = try? canonicalize(bytes) else { return false }
        return canonical.elementsEqual(bytes)
    }

    private static func write(_ value: SyncJSON, path: String, to out: inout [UInt8]) throws {
        switch value {
        case .null, .bool, .int, .string:
            SyncJSONWriter.write(value, to: &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (k, item) in items.enumerated() {
                if k > 0 { out.append(UInt8(ascii: ",")) }
                try write(item, path: "\(path)[\(k)]", to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let members):
            // Sort by key bytes. Swift's String comparison applies canonical equivalence, which would merge NFC and
            // NFD spellings of one key; the wire never normalizes.
            let keyed = members.map { (Array($0.key.utf8), $0) }.sorted { $0.0.lexicographicallyPrecedes($1.0) }
            out.append(UInt8(ascii: "{"))
            for (k, (key, member)) in keyed.enumerated() {
                if k > 0 {
                    guard keyed[k - 1].0 != key else {
                        throw CanonicalJSONError(code: .duplicateKey, path: "\(path)[\(k)]")
                    }
                    out.append(UInt8(ascii: ","))
                }
                SyncJSONWriter.writeString(member.key, to: &out)
                out.append(UInt8(ascii: ":"))
                try write(member.value, path: "\(path)[\(k)]", to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }
}

extension SHA256Hex {
    /// SHA-256 of exactly these bytes (WIRE.md: a digest covers the exact bytes, before any decoding).
    public static func digest(of bytes: some DataProtocol) -> SHA256Hex {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: bytes) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0F)])
        }
        return SHA256Hex(String(decoding: hex, as: UTF8.self))!
    }
}
