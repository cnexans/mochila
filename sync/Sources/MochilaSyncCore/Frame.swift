import Foundation

/// Session frames (RFC «Session protocol v1»): a four-byte unsigned big-endian length that counts the kind byte and
/// the body, the kind byte, then the body. Must stay in step with Frame.kt.
public enum SyncFrameKind: UInt8, Sendable, CaseIterable {
    /// UTF-8 JSON control message, 1–65536 bytes.
    case json = 1
    /// Raw bytes of the currently requested object, 1–262144 bytes.
    case binary = 2

    public var maxBody: Int {
        switch self {
        case .json: SyncFrameLimits.maxJSONBody
        case .binary: SyncFrameLimits.maxBinaryBody
        }
    }
}

public enum SyncFrameLimits {
    public static let lengthBytes = 4
    public static let maxJSONBody = 65_536
    public static let maxBinaryBody = 262_144
    /// Largest value of the length field (the kind byte plus the largest body).
    public static let maxLength = maxBinaryBody + 1
}

public struct SyncFrameError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Sendable {
        case zeroLength = "zero_length"
        case oversize
        case unknownKind = "unknown_kind"
        case emptyBody = "empty_body"
        case truncated
    }

    public let code: Code
    public let detail: String

    public init(_ code: Code, _ detail: String = "") {
        self.code = code
        self.detail = detail
    }

    public static func == (a: Self, b: Self) -> Bool { a.code == b.code }

    public var description: String { detail.isEmpty ? code.rawValue : "\(code.rawValue): \(detail)" }
}

public struct SyncFrame: Equatable, Sendable {
    public let kind: SyncFrameKind
    public let body: Data

    /// Rejects bodies the receiver would reject: empty or above the kind's limit.
    public init(kind: SyncFrameKind, body: Data) throws {
        guard !body.isEmpty else { throw SyncFrameError(.emptyBody) }
        guard body.count <= kind.maxBody else { throw SyncFrameError(.oversize, "\(body.count) body bytes") }
        self.kind = kind
        self.body = body
    }

    public func encoded() -> Data {
        var out = Data(capacity: SyncFrameLimits.lengthBytes + 1 + body.count)
        let length = UInt32(body.count + 1)
        out.append(contentsOf: [UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF),
                                UInt8(length & 0xFF), kind.rawValue])
        out.append(body)
        return out
    }
}

/// Incremental frame decoder. The header is validated as soon as it arrives, so a zero, oversize or unknown-kind
/// length is rejected before any body storage is reserved, and `needed` never exceeds the largest legal body. A
/// failure is final: later input keeps failing with the same error.
public struct SyncFrameDecoder: Sendable {
    private enum State: Sendable {
        case length
        case kind(bodyLength: Int)
        case body(SyncFrameKind)
        case failed(SyncFrameError)
    }

    private var state: State = .length
    private var header: [UInt8] = []
    private var body: [UInt8] = []
    private var bodyLength = 0

    public init() {}

    /// Bytes still required to complete the current field. A transport reads at most this many before feeding again.
    public var needed: Int {
        switch state {
        case .length: SyncFrameLimits.lengthBytes - header.count
        case .kind: 1
        case .body: bodyLength - body.count
        case .failed: 0
        }
    }

    /// True between frames, where the stream may end cleanly.
    public var isAtBoundary: Bool {
        if case .length = state { return header.isEmpty }
        return false
    }

    /// Consumes `bytes` and returns every frame they complete, in order.
    public mutating func feed(_ bytes: some Collection<UInt8>) throws -> [SyncFrame] {
        var frames: [SyncFrame] = []
        var index = bytes.startIndex
        while index != bytes.endIndex {
            if case .body = state {
                // Bulk-copy body bytes; the header was validated, so `needed` is within the kind's limit.
                let take = Swift.min(needed - 1, bytes.distance(from: index, to: bytes.endIndex) - 1)
                if take > 0 {
                    let end = bytes.index(index, offsetBy: take)
                    body.append(contentsOf: bytes[index..<end])
                    index = end
                }
            }
            if let frame = try push(bytes[index]) { frames.append(frame) }
            index = bytes.index(after: index)
        }
        return frames
    }

    /// Reports a stream that ended inside a frame.
    public mutating func finish() throws {
        if case .failed(let error) = state { throw error }
        guard isAtBoundary else { throw fail(SyncFrameError(.truncated, "stream ended inside a frame")) }
    }

    private mutating func fail(_ error: SyncFrameError) -> SyncFrameError {
        state = .failed(error)
        header = []
        body = []
        return error
    }

    private mutating func push(_ b: UInt8) throws -> SyncFrame? {
        switch state {
        case .failed(let error):
            throw error
        case .length:
            header.append(b)
            guard header.count == SyncFrameLimits.lengthBytes else { return nil }
            let length = header.reduce(0) { $0 << 8 | Int($1) }
            header = []
            guard length > 0 else { throw fail(SyncFrameError(.zeroLength)) }
            guard length <= SyncFrameLimits.maxLength else { throw fail(SyncFrameError(.oversize, "length \(length)")) }
            state = .kind(bodyLength: length - 1)
            return nil
        case .kind(let length):
            guard let kind = SyncFrameKind(rawValue: b) else { throw fail(SyncFrameError(.unknownKind, "kind \(b)")) }
            guard length <= kind.maxBody else { throw fail(SyncFrameError(.oversize, "kind \(b) length \(length)")) }
            guard length > 0 else { throw fail(SyncFrameError(.emptyBody, "kind \(b)")) }
            bodyLength = length
            body.reserveCapacity(length)
            state = .body(kind)
            return nil
        case .body(let kind):
            body.append(b)
            guard body.count == bodyLength else { return nil }
            let frame = try SyncFrame(kind: kind, body: Data(body))
            body = []
            state = .length
            return frame
        }
    }

    /// Decodes a complete byte string into frames; trailing partial input is `truncated`.
    public static func decodeAll(_ bytes: some Collection<UInt8>) throws -> [SyncFrame] {
        var decoder = SyncFrameDecoder()
        let frames = try decoder.feed(bytes)
        try decoder.finish()
        return frames
    }
}

/// A blocking byte source for `SyncFrameReader`. `read(max:)` returns 1...max bytes, or none at end of stream.
public protocol SyncFrameByteSource {
    mutating func read(max: Int) throws -> [UInt8]
}

/// Pull-based reader that never asks its source for more than the decoder needs, so no request exceeds the frame
/// limits and no body is requested before its header is validated.
public struct SyncFrameReader<Source: SyncFrameByteSource> {
    public private(set) var source: Source
    private var decoder = SyncFrameDecoder()

    public init(source: Source) {
        self.source = source
    }

    /// The next frame, or nil when the stream ends cleanly between frames.
    public mutating func next() throws -> SyncFrame? {
        while true {
            let want = decoder.needed
            let chunk = try source.read(max: want)
            if chunk.isEmpty {
                try decoder.finish()
                return nil
            }
            precondition(chunk.count <= want, "SyncFrameByteSource returned more than requested")
            if let frame = try decoder.feed(chunk).first { return frame }
        }
    }
}
