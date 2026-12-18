import Foundation
import XCTest
@testable import MochilaSyncCore

/// A connected pair whose send suspends once `capacity` frames wait unread (a full socket buffer).
final class BoundedPipe: SyncTransport, @unchecked Sendable {
    let role: SyncRole
    let peerPin: SHA256Hex
    private let capacity: Int
    private let lock = NSLock()
    private var buffer: [SyncFrame] = []
    private var closed = false
    private var reader: CheckedContinuation<SyncFrame?, Never>?
    private var writers: [CheckedContinuation<Void, Never>] = []
    private weak var other: BoundedPipe?

    private init(role: SyncRole, peerPin: SHA256Hex, capacity: Int) {
        self.role = role
        self.peerPin = peerPin
        self.capacity = capacity
    }

    static func pair(initiatorPin: SHA256Hex, responderPin: SHA256Hex, capacity: Int) -> (BoundedPipe, BoundedPipe) {
        let a = BoundedPipe(role: .initiator, peerPin: responderPin, capacity: capacity)
        let b = BoundedPipe(role: .responder, peerPin: initiatorPin, capacity: capacity)
        a.other = b
        b.other = a
        return (a, b)
    }

    func send(_ frame: SyncFrame) async throws {
        guard let other else { throw SyncTransportError.closed }
        try await other.enqueue(frame)
    }

    private enum Step { case done, wait, closed }

    private func enqueue(_ frame: SyncFrame) async throws {
        while true {
            var handoff: CheckedContinuation<SyncFrame?, Never>?
            let step: Step = lock.withLock {
                if closed { return .closed }
                if let r = reader { reader = nil; handoff = r; return .done }
                if buffer.count < capacity { buffer.append(frame); return .done }
                return .wait
            }
            switch step {
            case .closed: throw SyncTransportError.closed
            case .done: handoff?.resume(returning: frame); return
            case .wait:
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let now: Bool = lock.withLock {
                        if closed || buffer.count < capacity { return true }
                        writers.append(c)
                        return false
                    }
                    if now { c.resume() }
                }
            }
        }
    }

    func receive() async throws -> SyncFrame? {
        await withCheckedContinuation { (c: CheckedContinuation<SyncFrame?, Never>) in
            let (ready, value, writer): (Bool, SyncFrame?, CheckedContinuation<Void, Never>?) = lock.withLock {
                if !buffer.isEmpty {
                    let f = buffer.removeFirst()
                    return (true, f, writers.isEmpty ? nil : writers.removeFirst())
                }
                if closed { return (true, nil, nil) }
                reader = c
                return (false, nil, nil)
            }
            writer?.resume()
            if ready { c.resume(returning: value) }
        }
    }

    private func shut() {
        let (r, w): (CheckedContinuation<SyncFrame?, Never>?, [CheckedContinuation<Void, Never>]) = lock.withLock {
            closed = true
            defer { reader = nil; writers = [] }
            return (reader, writers)
        }
        r?.resume(returning: nil)
        w.forEach { $0.resume() }
    }

    func close() {
        shut()
        other?.shut()
    }
}

/// Kotlin twin: `OutboxTest`.
final class OutboxTests: XCTestCase {
    var root: URL!
    var a: TestPeer!
    var b: TestPeer!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)")
        a = try TestPeer("a", root: root)
        b = try TestPeer("b", root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func fill(_ p: TestPeer, docs: Int, notes: Int) throws {
        try p.sql.transaction {
            for d in 0..<docs {
                let doc = p.doc(p.name + String(d))
                try p.adapter.createDoc(doc, title: "d\(d)")
                for n in 0..<notes { try p.adapter.setNote(doc, note: SyncIDs.label("note:\(p.name):\(d):\(n)"), text: "t\(n)") }
            }
        }
    }

    /// Both sides send more PLAN and OBJECTS pages than the read-ahead plus the transport buffer hold. Before the
    /// outbox both engines blocked in send and the round never ended (no timeout covered a blocked write).
    /// The watchdog only catches a deadlock: the round takes seconds (it took about a minute while every object
    /// rescanned all pending rows), so 120 s leaves room for a loaded machine.
    func testBothSidesWithLongPlanListsStillConverge() async throws {
        try Sessions.grantAll(a, b)
        try fill(a, docs: 4, notes: 600)
        try fill(b, docs: 4, notes: 600)
        let (ta, tb) = BoundedPipe.pair(initiatorPin: a.pin, responderPin: b.pin, capacity: 2)
        let sa = a.session(), sb = b.session()
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 120_000_000_000)
            sa.cancel(); sb.cancel(); ta.close()
        }
        async let ra = sa.run(over: ta)
        async let rb = sb.run(over: tb)
        let (x, y) = await (ra, rb)
        watchdog.cancel()
        XCTAssertEqual(x.end, .done)
        XCTAssertEqual(y.end, .done)
        for d in 0..<4 {
            XCTAssertEqual(try b.store.heads(doc: a.doc("a\(d)")).first?.rev, try a.store.heads(doc: a.doc("a\(d)")).first?.rev)
            XCTAssertEqual(try a.store.heads(doc: b.doc("b\(d)")).first?.rev, try b.store.heads(doc: b.doc("b\(d)")).first?.rev)
        }
    }

    /// A write the peer never takes ends the wait at the idle timeout instead of hanging; posting never blocks.
    func testAStalledWriteTimesOutAndPostingNeverBlocks() async throws {
        let (ta, tb) = BoundedPipe.pair(initiatorPin: a.pin, responderPin: b.pin, capacity: 1)
        let clock = SyncManualClock()
        let outbox = SyncOutbox(transport: ta)
        let frame = try SyncFrame(kind: .binary, body: Data(count: 16))
        for _ in 0..<100 { try outbox.post(frame) }
        let last = try outbox.post(frame)
        let waiting = Task { () -> Error? in
            do { try await outbox.flush(through: last, clock: clock, timeout: 120); return nil } catch { return error }
        }
        while clock.sleeperCount == 0 { await Task.yield() }
        clock.advance(seconds: 120)
        let error = await waiting.value
        XCTAssertEqual(error as? SyncTransportError, .timedOut)
        ta.close()
        tb.close()
    }
}
