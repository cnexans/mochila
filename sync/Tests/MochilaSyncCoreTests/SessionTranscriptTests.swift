import Foundation
import XCTest
@testable import MochilaSyncCore

/// The shared session transcripts (conformance/sessions/*.json), also run by the Kotlin SessionTranscriptTest.
///
/// Each file holds a `setup` (operations on two fake-app installations "a" and "b", including earlier engine-to-engine
/// sessions) and, for each role, the frames that side sent in the recorded session (a is the initiator), how its
/// session ended, its plan outcomes and its final heads. Each role is checked alone: the engine plays that role
/// against the other role's recorded frames, and must send exactly the recorded frames (JSON compared after parsing,
/// binary bodies byte for byte), end the same way and reach the same heads.
///
/// `MOCHILA_WRITE_SESSIONS=1 swift test --filter SessionTranscriptTests` fills in the recorded part from the Swift
/// engine; the setups are written by hand.
final class SessionTranscriptTests: XCTestCase {
    static let directory = Corpus.root.appendingPathComponent("sessions")

    static func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    struct RoleResult: Equatable {
        var sent: [SyncJSON]
        var end: String
        var outcomes: SyncJSON
        var heads: SyncJSON

        var json: SyncJSON {
            .object([.init("end", .string(end)), .init("heads", heads), .init("outcomes", outcomes), .init("sent", .array(sent))])
        }
    }

    func testEveryTranscriptPassesInBothRoles() async throws {
        let write = ProcessInfo.processInfo.environment["MOCHILA_WRITE_SESSIONS"] == "1"
        let files = try Self.files()
        XCTAssertGreaterThanOrEqual(files.count, 12)
        for file in files {
            let name = file.lastPathComponent
            var doc = try StrictJSON.parse(Data(contentsOf: file))
            let setup = try XCTUnwrap(doc["setup"]?.arrayValue, name)
            if write {
                let live = try await Self.live(setup)
                let a = try await Self.replay(role: "a", setup: setup, peerFrames: live.b)
                let b = try await Self.replay(role: "b", setup: setup, peerFrames: live.a)
                guard case .object(var members) = doc else { return XCTFail(name) }
                members.removeAll { $0.key == "a" || $0.key == "b" }
                members.append(.init("a", a.json))
                members.append(.init("b", b.json))
                doc = .object(members)
                try CanonicalJSON.encode(doc).write(to: file)
            }
            for (role, other) in [("a", "b"), ("b", "a")] {
                let expected = try XCTUnwrap(doc[role], "\(name) \(role)")
                let peerFrames = try XCTUnwrap(doc[other]?["sent"]?.arrayValue).map(Self.frame)
                let got = try await Self.replay(role: role, setup: setup, peerFrames: peerFrames)
                XCTAssertEqual(got.end, expected["end"]?.stringValue, "\(name) \(role) end")
                XCTAssertEqual(try Self.canonical(got.outcomes), try Self.canonical(expected["outcomes"]), "\(name) \(role) outcomes")
                XCTAssertEqual(try Self.canonical(got.heads), try Self.canonical(expected["heads"]), "\(name) \(role) heads")
                let want = try XCTUnwrap(expected["sent"]?.arrayValue)
                XCTAssertEqual(got.sent.count, want.count, "\(name) \(role) frame count")
                for (i, (g, w)) in zip(got.sent, want).enumerated() where try Self.canonical(g) != Self.canonical(w) {
                    XCTFail("\(name) \(role) frame \(i): got \(String(decoding: try CanonicalJSON.encode(g), as: UTF8.self))")
                    break
                }
            }
        }
    }

    /// Members keep their wire order in SyncJSON; transcripts compare the canonical form.
    static func canonical(_ value: SyncJSON?) throws -> String {
        guard let value else { return "<missing>" }
        return String(decoding: try CanonicalJSON.encode(value), as: UTF8.self)
    }

    // Frames

    static func json(_ frame: SyncFrame) throws -> SyncJSON {
        switch frame.kind {
        case .json: .object([.init("json", try StrictJSON.parse(frame.body))])
        case .binary: .object([.init("binary", .string(frame.body.base64EncodedString()))])
        }
    }

    static func frame(_ json: SyncJSON) throws -> SyncFrame {
        if let value = json["json"] { return try SyncFrame(kind: .json, body: CanonicalJSON.encode(value)) }
        let text = try XCTUnwrap(json["binary"]?.stringValue)
        return try SyncFrame(kind: .binary, body: XCTUnwrap(Data(base64Encoded: text)))
    }

    // Setup

    static func peers(_ setup: [SyncJSON], root: URL) async throws -> (TestPeer, TestPeer) {
        let a = try TestPeer("a", root: root), b = try TestPeer("b", root: root)
        for op in setup {
            let name = op["op"]?.stringValue ?? ""
            let p = op["peer"]?.stringValue == "b" ? b : a
            let q = p === a ? b : a
            let doc = op["doc"]?.stringValue.map(p.doc)
            switch name {
            case "grant":
                try Sessions.grantAll(a, b, epoch: SyncIDs.label(try XCTUnwrap(op["epoch"]?.stringValue)))
            case "trust":
                try p.trust(q)
            case "propose":
                let prior = try p.activeGrant(q)
                try p.store.saveGrant(SyncGrant(peer: q.pin, epoch: SyncIDs.label(try XCTUnwrap(op["epoch"]?.stringValue)),
                                                outgoing: [.init(id: p.library, recursive: true)],
                                                incoming: prior?.incoming ?? [], state: .proposed,
                                                updatedAt: Date(timeIntervalSince1970: 0)))
            case "narrow":
                try p.store.saveGrant(SyncGrant(peer: q.pin, epoch: SyncIDs.label(try XCTUnwrap(op["epoch"]?.stringValue)),
                                                outgoing: [.init(id: try XCTUnwrap(doc), recursive: false)], incoming: [],
                                                state: .active, updatedAt: Date(timeIntervalSince1970: 1)))
            case "create":
                try p.adapter.createDoc(try XCTUnwrap(doc), title: try XCTUnwrap(op["title"]?.stringValue))
            case "note":
                try p.adapter.setNote(try XCTUnwrap(doc), note: SyncIDs.label(try XCTUnwrap(op["note"]?.stringValue)),
                                      text: try XCTUnwrap(op["text"]?.stringValue))
            case "image":
                let n = try XCTUnwrap(op["bytes"]?.intValue)
                let bytes = Data((0..<n).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
                try p.adapter.addImage(try XCTUnwrap(doc), image: SyncIDs.label(try XCTUnwrap(op["image"]?.stringValue)), bytes: bytes)
            case "delete":
                try p.adapter.deleteDoc(try XCTUnwrap(doc))
            case "types":
                p.adapter.supportedTypes = try XCTUnwrap(op["types"]?.arrayValue).compactMap(\.stringValue)
            case "approve":
                p.hooks.approve = try XCTUnwrap(op["value"]?.boolValue)
            case "adapter":
                p.adapterVersion = try XCTUnwrap(op["version"]?.intValue)
            case "sync":
                let r = await Sessions.run(a, b)
                XCTAssertEqual(r.a.end, .done, "setup sync")
                XCTAssertEqual(r.b.end, .done, "setup sync")
            case "capture":
                let (t, _) = SyncMemoryTransport.pair(initiatorPin: p.pin, responderPin: q.pin)
                t.close()
                _ = await p.session().run(over: t)
            default:
                XCTFail("unknown setup op \(name)")
            }
        }
        return (a, b)
    }

    static func live(_ setup: [SyncJSON]) async throws -> (a: [SyncFrame], b: [SyncFrame]) {
        let root = try Sessions.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, b) = try await peers(setup, root: root)
        let r = await Sessions.run(a, b)
        return (r.aSent, r.bSent)
    }

    static func replay(role: String, setup: [SyncJSON], peerFrames: [SyncFrame]) async throws -> RoleResult {
        let root = try Sessions.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, b) = try await peers(setup, root: root)
        let (ti, tr) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        let me = role == "a" ? a : b
        let (mine, theirs) = role == "a" ? (ti, tr) : (tr, ti)
        for f in peerFrames { try await theirs.send(f) }
        let log = SyncFaultTransport(mine)
        let summary = await me.session().run(over: log)
        return RoleResult(sent: try log.log.map(json), end: end(summary.end),
                          outcomes: .object([.init("received", outcomes(summary.received)), .init("sent", outcomes(summary.sent))]),
                          heads: .object(try me.store.headDocuments().sorted().map { d in
                              .init(d.string, .string(try me.store.heads(doc: d).first?.rev.string ?? ""))
                          }))
    }

    static func end(_ end: SyncSessionSummary.End) -> String {
        switch end {
        case .done: "done"
        case .cancelled: "cancelled"
        case .timedOut: "timed_out"
        case .error(let code): "error:" + code.rawValue
        case .transport: "transport"
        }
    }

    static func outcomes(_ map: [WireUUID: SyncReceiptOutcome]) -> SyncJSON {
        .array(map.map { id, o -> String in
            let text = switch o {
            case .committed: "committed"
            case .stored: "stored"
            case .conflict: "conflict"
            case .rejected(let code): "rejected:" + code.rawValue
            }
            return id.string + " " + text
        }.sorted().map { .string($0) })
    }
}
