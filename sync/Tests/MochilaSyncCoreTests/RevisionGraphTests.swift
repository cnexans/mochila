import Foundation
import XCTest
@testable import MochilaSyncCore

final class RevisionGraphTests: XCTestCase {
    /// Corpus labels: a revision label is a UUID derived from SHA-256("rev:" + label), a digest label SHA-256 of
    /// "manifest:" + label (see graph/scenarios.json).
    static func rev(_ label: String) -> WireUUID {
        let h = Array(SHA256Hex.digest(of: Array("rev:\(label)".utf8)).string.utf8.prefix(32))
        func part(_ range: Range<Int>) -> String { String(decoding: h[range], as: UTF8.self) }
        return WireUUID("\(part(0..<8))-\(part(8..<12))-\(part(12..<16))-\(part(16..<20))-\(part(20..<32))")!
    }

    static func digest(_ label: String) -> SHA256Hex { SHA256Hex.digest(of: Array("manifest:\(label)".utf8)) }

    private func head(_ value: SyncJSON?) throws -> SyncRevisionRef {
        if let label = value?.stringValue { return SyncRevisionRef(rev: Self.rev(label), digest: Self.digest(label)) }
        let pair = try XCTUnwrap(value?.arrayValue).compactMap(\.stringValue)
        return SyncRevisionRef(rev: Self.rev(pair[0]), digest: Self.digest(pair[1]))
    }

    private func records(_ scenario: SyncJSON) throws -> [SyncRevisionRecord] {
        var out: [SyncRevisionRecord] = []
        for item in try XCTUnwrap(scenario["records"]?.arrayValue) {
            let parts = try XCTUnwrap(item.arrayValue)
            let label = try XCTUnwrap(parts[0].stringValue)
            let parents = try XCTUnwrap(parts[1].arrayValue).compactMap(\.stringValue).map(Self.rev)
            let digest = parts.count > 2 ? try XCTUnwrap(parts[2].stringValue) : label
            out.append(SyncRevisionRecord(rev: Self.rev(label), parents: parents, digest: Self.digest(digest)))
        }
        for chain in scenario["chains"]?.arrayValue ?? [] {
            let prefix = try XCTUnwrap(chain["prefix"]?.stringValue)
            let count = try XCTUnwrap(chain["count"]?.intValue)
            var previous = chain["parent"]?.stringValue
            for k in 1...count {
                let label = "\(prefix)\(k)"
                out.append(SyncRevisionRecord(rev: Self.rev(label), parents: previous.map { [Self.rev($0)] } ?? [],
                                              digest: Self.digest(label)))
                previous = label
            }
        }
        return out
    }

    private func expected(_ value: SyncJSON?) throws -> SyncRevisionRelation {
        let relation = try XCTUnwrap(value?["relation"]?.stringValue)
        let reason = value?["reason"]?.stringValue ?? ""
        switch relation {
        case "same": return .same
        case "ancestor": return .ancestor
        case "descendant": return .descendant
        case "divergent": return .divergent(base: Self.rev(try XCTUnwrap(value?["base"]?.stringValue)))
        case "unknown_base": return .unknownBase(try XCTUnwrap(.init(rawValue: reason)))
        case "abort": return .abort(try XCTUnwrap(.init(rawValue: reason)))
        case "needs_history":
            return .needsHistory(try XCTUnwrap(value?["missing"]?.arrayValue).compactMap(\.stringValue).map(Self.rev).sorted())
        default:
            throw XCTSkip("unknown relation \(relation)")
        }
    }

    /// Every scenario classifies as expected, and the corpus covers every relation and reason.
    func test_corpusScenarios() throws {
        let doc = try Corpus.json("graph/scenarios.json")
        XCTAssertEqual(doc["budget"]?.intValue, SyncRevisionGraph.maxRevisionsPerRound)
        var seen = Set<String>()
        for scenario in try XCTUnwrap(doc["scenarios"]?.arrayValue) {
            let name = try XCTUnwrap(scenario["name"]?.stringValue)
            let result = SyncRevisionGraph.classify(local: try head(scenario["local"]), remote: try head(scenario["remote"]),
                                                    records: try records(scenario))
            XCTAssertEqual(result, try expected(scenario["expect"]), name)
            let expect = scenario["expect"]
            seen.insert([expect?["relation"]?.stringValue, expect?["reason"]?.stringValue].compactMap { $0 }
                .joined(separator: ":"))
        }
        var every: Set<String> = ["same", "ancestor", "descendant", "divergent", "needs_history"]
        every.formUnion(SyncRevisionRelation.UnknownBase.allCases.map { "unknown_base:\($0.rawValue)" })
        every.formUnion(SyncRevisionRelation.Abort.allCases.map { "abort:\($0.rawValue)" })
        XCTAssertEqual(seen, every)
    }

    /// Record order never changes the answer (shuffled with a fixed seed).
    func test_recordOrderDoesNotMatter() throws {
        let doc = try Corpus.json("graph/scenarios.json")
        var generator = SplitMix(seed: 42)
        for scenario in try XCTUnwrap(doc["scenarios"]?.arrayValue) where scenario["chains"] == nil {
            let name = try XCTUnwrap(scenario["name"]?.stringValue)
            let local = try head(scenario["local"]), remote = try head(scenario["remote"])
            let recs = try records(scenario)
            let base = SyncRevisionGraph.classify(local: local, remote: remote, records: recs)
            for _ in 0..<5 {
                XCTAssertEqual(SyncRevisionGraph.classify(local: local, remote: remote,
                                                          records: recs.shuffled(using: &generator)), base, name)
            }
        }
    }

    func test_labelDerivation() {
        XCTAssertTrue(SyncWire.isUUID(Self.rev("r1").string))
        XCTAssertNotEqual(Self.rev("r1"), Self.rev("r2"))
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
