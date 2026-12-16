import Foundation
import XCTest
@testable import MochilaSyncCore

/// Records every request so tests can assert that the reader never asks for more than the frame limits allow and
/// never asks for a body whose header was rejected.
struct RecordingSource: SyncFrameByteSource {
    let bytes: [UInt8]
    var position = 0
    var requests: [Int] = []
    var chunk = Int.max

    init(_ bytes: [UInt8], chunk: Int = .max) {
        self.bytes = bytes
        self.chunk = chunk
    }

    mutating func read(max: Int) throws -> [UInt8] {
        requests.append(max)
        let n = Swift.min(max, chunk, bytes.count - position)
        defer { position += n }
        return Array(bytes[position..<position + n])
    }
}

final class FrameTests: XCTestCase {
    private func segments(_ value: SyncJSON?) throws -> [UInt8] {
        var out: [UInt8] = []
        for segment in try XCTUnwrap(value?.arrayValue) {
            if let hex = segment["hex"]?.stringValue {
                out += hexBytes(hex)
            } else {
                let byte = hexBytes(try XCTUnwrap(segment["repeat"]?.stringValue))
                out += [UInt8](repeating: byte[0], count: try XCTUnwrap(segment["count"]?.intValue))
            }
        }
        return out
    }

    private func readAll(_ source: inout RecordingSource) throws -> [SyncFrame] {
        var reader = SyncFrameReader(source: source)
        defer { source = reader.source }
        var frames: [SyncFrame] = []
        while let frame = try reader.next() { frames.append(frame) }
        return frames
    }

    /// Length of the longest prefix made of complete valid frames.
    static func completePrefix(_ bytes: [UInt8]) -> Int {
        var decoder = SyncFrameDecoder()
        var end = 0
        for (i, b) in bytes.enumerated() {
            guard let frames = try? decoder.feed([b]) else { break }
            if !frames.isEmpty { end = i + 1 }
        }
        return end
    }

    func test_limitsMatchCorpus() throws {
        let limits = try XCTUnwrap(Corpus.json("frames.json")["limits"])
        XCTAssertEqual(limits["lengthBytes"]?.intValue, SyncFrameLimits.lengthBytes)
        XCTAssertEqual(limits["maxJsonBody"]?.intValue, SyncFrameLimits.maxJSONBody)
        XCTAssertEqual(limits["maxBinaryBody"]?.intValue, SyncFrameLimits.maxBinaryBody)
        XCTAssertEqual(limits["maxLength"]?.intValue, SyncFrameLimits.maxLength)
    }

    /// Every valid vector decodes (whole, byte by byte and through the reader) and re-encodes byte-identically.
    func test_validVectors() throws {
        let vectors = try XCTUnwrap(Corpus.json("frames.json")["valid"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(vectors.count, 8)
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"]?.stringValue)
            let bytes = try segments(vector["bytes"])
            let expected = try XCTUnwrap(vector["frames"]?.arrayValue).map { frame in
                try SyncFrame(kind: XCTUnwrap(SyncFrameKind(rawValue: UInt8(XCTUnwrap(frame["kind"]?.intValue)))),
                              body: Data(segments(frame["body"])))
            }
            let whole = try SyncFrameDecoder.decodeAll(bytes)
            XCTAssertEqual(whole, expected, name)
            XCTAssertEqual(whole.reduce(into: Data()) { $0.append($1.encoded()) }, Data(bytes), name)

            var decoder = SyncFrameDecoder()
            var oneByOne: [SyncFrame] = []
            for b in bytes { oneByOne += try decoder.feed([b]) }
            try decoder.finish()
            XCTAssertEqual(oneByOne, expected, name)

            for chunk in [Int.max, 1, 3, 4096] {
                var source = RecordingSource(bytes, chunk: chunk)
                XCTAssertEqual(try readAll(&source), expected, name)
                XCTAssertLessThanOrEqual(source.requests.max() ?? 0, SyncFrameLimits.maxBinaryBody, name)
            }
        }
    }

    /// Each invalid vector fails with its code; header failures happen before any body is requested.
    func test_invalidVectors() throws {
        let vectors = try XCTUnwrap(Corpus.json("frames.json")["invalid"]?.arrayValue)
        XCTAssertGreaterThanOrEqual(vectors.count, 10)
        let headerErrors: Set<String> = ["zero_length", "oversize", "unknown_kind", "empty_body"]
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"]?.stringValue)
            let code = try XCTUnwrap(vector["error"]?.stringValue)
            let bytes = try segments(vector["bytes"])
            XCTAssertThrowsError(try SyncFrameDecoder.decodeAll(bytes), name) { error in
                XCTAssertEqual((error as? SyncFrameError)?.code.rawValue, code, name)
            }

            var source = RecordingSource(bytes)
            XCTAssertThrowsError(try readAll(&source), name) { error in
                XCTAssertEqual((error as? SyncFrameError)?.code.rawValue, code, name)
            }
            XCTAssertLessThanOrEqual(source.requests.max() ?? 0, SyncFrameLimits.maxBinaryBody, name)
            if headerErrors.contains(code) {
                // The failing frame cost at most its length field and kind byte: no body was requested.
                XCTAssertLessThanOrEqual(try XCTUnwrap(source.requests.last), SyncFrameLimits.lengthBytes, name)
                let precedingFrames = try SyncFrameDecoder.decodeAll(bytes.prefix(Self.completePrefix(bytes)))
                let consumed = precedingFrames.reduce(0) { $0 + $1.encoded().count }
                XCTAssertLessThanOrEqual(source.position - consumed, SyncFrameLimits.lengthBytes + 1, name)
                XCTAssertFalse(source.requests.dropFirst(precedingFrames.count * 3).contains {
                    $0 > SyncFrameLimits.lengthBytes
                }, name)
            }

            // The decoder stays failed.
            var decoder = SyncFrameDecoder()
            _ = try? decoder.feed(bytes)
            if code != "truncated" {
                XCTAssertThrowsError(try decoder.feed(hexBytes("0000000402616263")), name)
            }
        }
    }

    func test_minimalHelloVector() throws {
        let vector = try XCTUnwrap(Corpus.json("frames.json")["valid"]?.arrayValue?.first {
            $0["name"]?.stringValue == "minimal HELLO advertising only page support"
        })
        let frames = try SyncFrameDecoder.decodeAll(segments(vector["bytes"]))
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].kind, .json)
        XCTAssertEqual(frames[0].body.count, 111)
    }

    /// Vectors marked `wire` are verbatim copies of WIRE.md «Byte vectors».
    func test_wireVectorsAreVerbatim() throws {
        let wire = try String(contentsOf: Corpus.root.appendingPathComponent(
            "../../docs/2026/12-15-sincronizacion-local/WIRE.md"), encoding: .utf8)
        let doc = try Corpus.json("frames.json")
        var count = 0
        for vector in (doc["valid"]?.arrayValue ?? []) + (doc["invalid"]?.arrayValue ?? [])
        where vector["wire"]?.boolValue == true {
            let hex = hexString(try segments(vector["bytes"]))
            XCTAssertTrue(wire.contains("`\(hex)`"), vector["name"]?.stringValue ?? "")
            count += 1
        }
        XCTAssertEqual(count, 4)
    }

    func test_encoderRejectsBodiesTheDecoderWouldReject() {
        XCTAssertThrowsError(try SyncFrame(kind: .json, body: Data())) { error in
            XCTAssertEqual((error as? SyncFrameError)?.code, .emptyBody)
        }
        XCTAssertThrowsError(try SyncFrame(kind: .json, body: Data(count: SyncFrameLimits.maxJSONBody + 1))) { error in
            XCTAssertEqual((error as? SyncFrameError)?.code, .oversize)
        }
        XCTAssertThrowsError(try SyncFrame(kind: .binary, body: Data(count: SyncFrameLimits.maxBinaryBody + 1)))
        XCTAssertNoThrow(try SyncFrame(kind: .binary, body: Data(count: SyncFrameLimits.maxBinaryBody)))
    }
}
