import Foundation
import MochilaSyncCore

/// The shared conformance corpus (sync/conformance), also run by the Kotlin :net tests.
enum Corpus {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance")

    static func json(_ path: String) throws -> SyncJSON {
        try StrictJSON.parse(Data(contentsOf: root.appendingPathComponent(path)))
    }
}

extension SyncJSON {
    subscript(_ key: String) -> SyncJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    var string: String? { if case .string(let s) = self { s } else { nil } }
    var int: Int? { if case .int(let i) = self { i } else { nil } }
    var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    var array: [SyncJSON] { if case .array(let items) = self { items } else { [] } }
}

func hex(_ s: String) -> Data {
    var out = Data()
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

func hexString(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
