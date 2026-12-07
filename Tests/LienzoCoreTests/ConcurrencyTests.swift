import XCTest
@testable import LienzoCore

final class ConcurrencyTests: LienzoTestCase {
    func testTwoStoresWriteInterleaved() throws {
        let board = try makeBoard("Shared")
        let s1 = try secondStore()
        let s2 = try secondStore()
        let perWriter = 40
        let group = DispatchGroup()
        var errors: [Error] = []
        let lock = NSLock()
        for (n, s) in [(1, s1), (2, s2)] {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                for i in 0..<perWriter {
                    do {
                        try s.write(actor: "agent:w\(n)", intent: "w\(n)-\(i)") { w in
                            let item = try w.addNote(to: board.id, text: "writer \(n) #\(i)")
                            try w.editItem(item.id, ItemPatch(color: .some(.yellow)))
                        }
                    } catch {
                        lock.lock(); errors.append(error); lock.unlock()
                    }
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 120), .success)
        XCTAssertTrue(errors.isEmpty, "errors: \(errors)")
        let items = try store.items(in: board.id)
        XCTAssertEqual(items.count, perWriter * 2)
        XCTAssertTrue(items.allSatisfy { $0.color == .yellow && $0.version == 2 })
        // Every batch has exactly its own two changes with contiguous ownership.
        let batches = try store.batches(limit: 1000).filter { $0.actor.hasPrefix("agent:w") }
        XCTAssertEqual(batches.count, perWriter * 2)
        for b in batches.prefix(10) { XCTAssertEqual(try store.changes(inBatch: b.id).count, 2) }
        let seqs = try store.changes(since: 0, limit: 10_000).map(\.seq)
        XCTAssertEqual(seqs, seqs.sorted())
        XCTAssertEqual(Set(seqs).count, seqs.count)
        XCTAssertEqual(try store.integrityCheck(), "ok")
    }

    func testSameStoreFromManyThreads() throws {
        let board = try makeBoard("Threads")
        DispatchQueue.concurrentPerform(iterations: 30) { i in
            _ = try? self.store.write(actor: "agent:t") { try $0.addNote(to: board.id, text: "t\(i)") }
            _ = try? self.store.items(in: board.id)
        }
        XCTAssertEqual(try store.items(in: board.id).count, 30)
    }

    func testReaderSeesOtherProcessCommits() throws {
        let board = try makeBoard("B")
        let other = try secondStore()
        let v0 = try store.dataVersion()
        let seq0 = try store.latestSeq()
        try other.write(actor: agent) { try $0.addNote(to: board.id, text: "from other") }
        XCTAssertNotEqual(try store.dataVersion(), v0)
        XCTAssertGreaterThan(try store.latestSeq(), seq0)
        XCTAssertEqual(try store.items(in: board.id).count, 1)
    }

    func testChangeObserverDeliversChanges() throws {
        let board = try makeBoard("Watched")
        let unrelated = try makeBoard("Unrelated")
        let observer = ChangeObserver(store: try secondStore(), boardId: board.id, pollInterval: 0.05, queue: .global()) { _ in }
        // drain() is deterministic: nothing yet.
        XCTAssertTrue(try observer.drain().isEmpty)
        try note(board.id, "one", actor: agent)
        try note(unrelated.id, "elsewhere")
        try note(board.id, "two", actor: agent)
        let drained = try observer.drain()
        XCTAssertEqual(drained.count, 2)
        XCTAssertEqual(drained.map { $0.after?["content"]?["text"]?.stringValue }, ["one", "two"])
        XCTAssertEqual(observer.lastSeq, try store.latestSeq())

        // Asynchronous delivery via polling and the in-process notification.
        let expectation = expectation(description: "changes delivered")
        expectation.assertForOverFulfill = false
        var received: [Change] = []
        let lock = NSLock()
        let live = ChangeObserver(store: try secondStore(), pollInterval: 0.05, queue: .global()) { changes in
            lock.lock(); received += changes; let n = received.count; lock.unlock()
            if n >= 3 { expectation.fulfill() }
        }
        live.start()
        defer { live.stop() }
        store.postsNotifications = true
        try store.write(actor: agent) { w in
            try w.addNote(to: board.id, text: "a")
            try w.addNote(to: board.id, text: "b")
            try w.addNote(to: board.id, text: "c")
        }
        wait(for: [expectation], timeout: 5)
        lock.lock()
        XCTAssertEqual(received.map(\.op), [.create, .create, .create])
        lock.unlock()
    }

    func testNotificationPostedAfterCommit() throws {
        let board = try makeBoard("N")
        store.postsNotifications = true
        let exp = expectation(forNotification: .lienzoLibraryChanged, object: nil) { n in
            (n.object as? String) == self.store.location.path
        }
        try note(board.id, "ping")
        wait(for: [exp], timeout: 2)
    }
}

final class PerformanceTests: LienzoTestCase {
    func testLoad500ItemBoard() throws {
        let board = try makeBoard("Big")
        try store.write(actor: user) { w in
            var previous: Item?
            for i in 0..<500 {
                let item = try w.addNote(to: board.id, text: "Card \(i)\nwith a second line of text",
                                         color: i % 5 == 0 ? .yellow : nil,
                                         placement: .at(x: Double(i % 25) * 260, y: Double(i / 25) * 160))
                if let p = previous, i % 3 == 0 { try w.connect(from: p.id, to: item.id) }
                previous = item
            }
        }
        var snapshot: BoardSnapshot?
        measure {
            snapshot = try? store.snapshot(of: board.id)
        }
        XCTAssertEqual(snapshot?.items.count, 500)
        XCTAssertGreaterThan(snapshot?.connections.count ?? 0, 100)
    }

    func testListAndRender500ItemBoard() throws {
        let board = try makeBoard("Big")
        try store.write(actor: user) { w in
            for i in 0..<500 {
                try w.addNote(to: board.id, text: "Card \(i)", placement: .at(x: Double(i % 25) * 260, y: Double(i / 25) * 160))
            }
        }
        measure {
            _ = try? store.list(board: board.id)
            _ = try? store.renderMarkdown(boardId: board.id)
        }
    }
}
