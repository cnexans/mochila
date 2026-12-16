import Foundation
import XCTest
@testable import MochilaSyncCore

/// The shared conformance corpus (sync/conformance), also run by the Kotlin :core tests.
enum Corpus {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance")

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(path))
    }

    /// Corpus files are read with the engine's own strict reader.
    static func json(_ path: String) throws -> SyncJSON {
        try StrictJSON.parse(data(path))
    }
}

extension SyncJSON {
    subscript(_ key: String) -> SyncJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        if case .int(let i) = self { return i }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var arrayValue: [SyncJSON]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var membersValue: [SyncJSONMember]? {
        if case .object(let members) = self { return members }
        return nil
    }
}

func hexBytes(_ hex: String) -> [UInt8] {
    precondition(hex.count % 2 == 0, "odd hex length")
    var out: [UInt8] = []
    out.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

func hexString(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}
