import Foundation
import XCTest
@testable import MochilaSyncCore

final class MessageTests: XCTestCase {
    private func expected() throws -> (valid: [SyncJSONMember], invalid: [SyncJSONMember]) {
        let doc = try Corpus.json("messages/expected.json")
        return (try XCTUnwrap(doc["valid"]?.membersValue), try XCTUnwrap(doc["invalid"]?.membersValue))
    }

    private func files(_ dir: String) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: Corpus.root.appendingPathComponent(dir).path)
            .filter { $0.hasSuffix(".json") })
    }

    /// expected.json lists every fixture file and nothing else.
    func test_expectationsCoverEveryFixture() throws {
        let (valid, invalid) = try expected()
        XCTAssertEqual(Set(valid.map(\.key)), try files("messages/valid"))
        XCTAssertEqual(Set(invalid.map(\.key)), try files("messages/invalid"))
    }

    /// Every valid fixture decodes to its type and survives encode → decode; `exact` ones re-encode byte for byte.
    func test_validFixturesRoundTrip() throws {
        var seen = Set<SyncMessageType>()
        for entry in try expected().valid {
            let name = entry.key
            let body = try Corpus.data("messages/valid/\(name)")
            let message: SyncMessage
            do {
                message = try SyncMessageCodec.decode(body)
            } catch {
                XCTFail("\(name): \(error)")
                continue
            }
            XCTAssertEqual(message.type.rawValue, entry.value["type"]?.stringValue, name)
            seen.insert(message.type)
            let encoded = try SyncMessageCodec.encode(message)
            XCTAssertEqual(try SyncMessageCodec.decode(encoded), message, name)
            XCTAssertEqual(try SyncMessageCodec.encode(SyncMessageCodec.decode(encoded)), encoded, name)
            if entry.value["exact"]?.boolValue == true {
                XCTAssertEqual(String(decoding: encoded, as: UTF8.self), String(decoding: body, as: UTF8.self), name)
                XCTAssertEqual(encoded, body, name)
            }
            let frame = try SyncMessageCodec.frame(message)
            XCTAssertEqual(try SyncFrameDecoder.decodeAll(frame.encoded()), [frame], name)
        }
        XCTAssertEqual(seen, Set(SyncMessageType.allCases), "every message type has a valid fixture")
    }

    /// Every invalid fixture is rejected with its code, and the error path never echoes a value.
    func test_invalidFixturesAreRejected() throws {
        for entry in try expected().invalid {
            let name = entry.key
            let code = try XCTUnwrap(entry.value.stringValue)
            let body = try Corpus.data("messages/invalid/\(name)")
            XCTAssertThrowsError(try SyncMessageCodec.decode(body), name) { error in
                guard let error = error as? SyncMessageError else { return XCTFail("\(name): \(error)") }
                XCTAssertEqual(error.code.rawValue, code, "\(name): \(error)")
                XCTAssertNil(error.path.range(of: #"[^A-Za-z_.\[\]0-9]"#, options: .regularExpression), name)
                XCTAssertFalse(error.path.contains("52adee8b"), name)
            }
        }
    }

    /// The minimal HELLO of WIRE «Byte vectors» parses to the documented values and re-encodes to the same frame.
    func test_minimalHelloVector() throws {
        let hex = "00000070017b2274797065223a2248454c4c4f222c2276223a312c22617070223a226c696272657461222c226164617074"
            + "6572223a312c226665617475726573223a5b5d2c227479706573223a5b226c6962726574612e706167652e7631225d2c226d6178"
            + "4279746573223a313034383537367d"
        let frames = try SyncFrameDecoder.decodeAll(hexBytes(hex))
        XCTAssertEqual(frames.count, 1)
        let message = try SyncMessageCodec.decode(frames[0].body)
        XCTAssertEqual(message, .hello(SyncMessage.Hello(v: 1, app: "libreta", adapter: 1, features: [],
                                                         types: ["libreta.page.v1"], maxBytes: 1_048_576)))
        XCTAssertEqual(hexString(try SyncMessageCodec.frame(message).encoded()), hex)
    }

    /// Compile-time exhaustiveness: both switches below have no default branch, so a new message type or case fails
    /// to build until it has a sample here (and therefore an encoder and decoder round trip).
    static func sample(_ type: SyncMessageType) -> SyncMessage {
        let a = WireUUID("52adee8b-36dc-42f3-8b26-7602921dc9a4")!
        let b = WireUUID("25acdc99-4d91-425c-bf9b-417336160b21")!
        let h = SHA256Hex("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")!
        switch type {
        case .hello: return .hello(.init(v: 1, app: "lienzo", adapter: 1, features: [], types: [], maxBytes: 1))
        case .roots: return .roots(.init(entries: [.init(id: a, kind: .document, title: "t")], last: true))
        case .subscribe: return .subscribe(.init(epoch: a, roots: [.init(id: b, recursive: true)], last: false))
        case .scope: return .scope(.init(epoch: a, state: .revoke))
        case .heads: return .heads(.init(entries: [.init(doc: a, rev: b, kind: .exit, digest: h)], last: true))
        case .history: return .history(.init(doc: a, rev: b, parents: [a], digest: h))
        case .wantHistory: return .wantHistory(.init(doc: a, rev: b))
        case .plan:
            return .plan(.init(id: a, doc: b, base: nil, head: a, epoch: b, manifestHash: h, bytes: 3,
                               requiredTypes: ["lienzo.connection.v1", "lienzo.root.v1"], mode: .apply))
        case .objects: return .objects(.init(id: a, entries: [.init(hash: h, bytes: 3)], last: true))
        case .planned: return .planned(epoch: a)
        case .capacity: return .capacity(.init(epoch: a, downloadMB: 1, peakMB: 2, freeMB: 3, ready: true))
        case .want: return .want(.init(hash: h, offset: 0))
        case .data: return .data(.init(hash: h, offset: 0, length: 3))
        case .end: return .end(hash: h)
        case .committed: return .committed(.init(id: a, doc: b, head: a, manifestHash: h))
        case .conflict: return .conflict(.init(id: a, heads: [a, b]))
        case .wantBranch: return .wantBranch(.init(doc: a, rev: b))
        case .stored: return .stored(.init(id: a, doc: b, head: a, manifestHash: h))
        case .error: return .error(.init(code: .staleBase, id: a))
        case .cancel: return .cancel(id: a)
        case .done: return .done(epoch: b)
        }
    }

    static func label(_ message: SyncMessage) -> String {
        switch message {
        case .hello(let m): "HELLO v\(m.v)"
        case .roots(let m): "ROOTS \(m.entries.count)"
        case .subscribe(let m): "SUBSCRIBE \(m.roots.count)"
        case .scope(let m): "SCOPE \(m.state.rawValue)"
        case .heads(let m): "HEADS \(m.entries.count)"
        case .history(let m): "HISTORY \(m.parents.count)"
        case .wantHistory: "WANT_HISTORY"
        case .plan(let m): "PLAN \(m.mode.rawValue)"
        case .objects(let m): "OBJECTS \(m.entries.count)"
        case .planned: "PLANNED"
        case .capacity(let m): "CAPACITY \(m.ready)"
        case .want(let m): "WANT \(m.offset)"
        case .data(let m): "DATA \(m.length)"
        case .end: "END"
        case .committed: "COMMITTED"
        case .conflict: "CONFLICT"
        case .wantBranch: "WANT_BRANCH"
        case .stored: "STORED"
        case .error(let m): "ERROR \(m.code.rawValue)"
        case .cancel: "CANCEL"
        case .done: "DONE"
        }
    }

    func test_everyTypeRoundTrips() throws {
        XCTAssertEqual(SyncMessageType.allCases.count, 21)
        for type in SyncMessageType.allCases {
            let message = Self.sample(type)
            XCTAssertEqual(message.type, type)
            XCTAssertTrue(Self.label(message).hasPrefix(type.rawValue))
            XCTAssertEqual(try SyncMessageCodec.decode(SyncMessageCodec.encode(message)), message, type.rawValue)
        }
        XCTAssertEqual(SyncMessageType.allCases.filter(\.isPaginated), [.roots, .subscribe, .heads, .objects])
        for type in SyncMessageType.allCases where type.isPaginated {
            XCTAssertEqual(type.fields.last, "last", type.rawValue)
        }
    }

    /// The encoder refuses what the decoder would reject, and messages that do not fit one JSON frame.
    func test_encoderRefusesInvalidMessages() throws {
        let a = WireUUID.random()
        let h = SHA256Hex(String(repeating: "0", count: 64))!
        func code(_ message: SyncMessage) -> String? {
            do {
                _ = try SyncMessageCodec.encode(message)
                return nil
            } catch {
                return (error as? SyncMessageError)?.code.rawValue
            }
        }
        XCTAssertEqual(code(.conflict(.init(id: a, heads: [a]))), "invalid_value")
        XCTAssertEqual(code(.conflict(.init(id: a, heads: [a, a]))), "duplicate_id")
        XCTAssertEqual(code(.want(.init(hash: h, offset: SyncWire.maxCount + 1))), "invalid_value")
        XCTAssertEqual(code(.plan(.init(id: a, doc: a, base: nil, head: a, epoch: a, manifestHash: h, bytes: 0,
                                        requiredTypes: ["libreta.page.v1", "libreta.folder.v1"], mode: .apply))),
                       "unsorted")
        XCTAssertEqual(code(.hello(.init(v: 1, app: "Libreta", adapter: 1, features: [], types: [], maxBytes: 1))),
                       "invalid_value")
        let big = (0..<1200).map { _ in SyncMessage.RootEntry(id: .random(), kind: .document, title: "cuaderno") }
        XCTAssertEqual(code(.roots(.init(entries: big, last: true))), "too_large")
        XCTAssertNil(code(.roots(.init(entries: Array(big.prefix(400)), last: false))))
    }

    func test_wireValues() {
        XCTAssertNotNil(WireUUID("00000000-0000-0000-0000-000000000000"))
        XCTAssertNil(WireUUID("52ADEE8B-36dc-42f3-8b26-7602921dc9a4"))
        XCTAssertNil(WireUUID("52adee8b-36dc-42f3-8b26-7602921dc9a"))
        XCTAssertNil(WireUUID("52adee8b-36dc-42f3-8b26_7602921dc9a4"))
        XCTAssertEqual(WireUUID(UUID(uuidString: "52ADEE8B-36DC-42F3-8B26-7602921DC9A4")!).string,
                       "52adee8b-36dc-42f3-8b26-7602921dc9a4")
        XCTAssertTrue(SyncWire.isUUID(WireUUID.random().string))
        XCTAssertTrue(SyncWire.isCount(0))
        XCTAssertTrue(SyncWire.isCount(9_007_199_254_740_991))
        XCTAssertFalse(SyncWire.isCount(9_007_199_254_740_992))
        XCTAssertFalse(SyncWire.isCount(-1))
        for id in ["libreta.page.v1", "lienzo.connection.v1", "lienzo.root.v12", "a.b_c.v9"] {
            XCTAssertTrue(SyncWire.isTypeID(id), id)
        }
        for id in ["libreta.page", "libreta.page.v0", "libreta.page.v01", "Libreta.page.v1", "libreta..v1",
                   "libreta.page.v1.x", "libreta.1page.v1", "lib_reta.page.v1", ""] {
            XCTAssertFalse(SyncWire.isTypeID(id), id)
        }
        XCTAssertTrue(SyncWire.isFeature("review.v1"))
        XCTAssertFalse(SyncWire.isFeature("Review"))
        XCTAssertTrue(SyncErrorCode.incompatible.closesSession)
        XCTAssertTrue(SyncErrorCode.unauthorized.closesSession)
        XCTAssertTrue(SyncErrorCode.protocolViolation.closesSession)
        XCTAssertFalse(SyncErrorCode.noSpace.closesSession)
    }
}
