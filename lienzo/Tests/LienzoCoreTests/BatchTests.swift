import XCTest
@testable import LienzoCore

final class BatchTests: LienzoTestCase {
    func testChangeLogRecordsBeforeAndAfter() throws {
        let b = try makeBoard("B")
        let n = try note(b.id, "v1")
        let r = try store.write(actor: agent, intent: "edit") { try $0.editItem(n.id, ItemPatch(text: "v2")) }
        let changes = try store.changes(inBatch: r.batch!.id)
        XCTAssertEqual(changes.count, 1)
        let c = changes[0]
        XCTAssertEqual(c.entity, .item)
        XCTAssertEqual(c.op, .update)
        XCTAssertEqual(c.actor, agent)
        XCTAssertEqual(c.boardId, b.id)
        XCTAssertEqual(c.before?["content"]?["text"]?.stringValue, "v1")
        XCTAssertEqual(c.after?["content"]?["text"]?.stringValue, "v2")
        XCTAssertEqual(c.afterVersion, 2)
        let decoded = try c.after!.decode(Item.self)
        XCTAssertEqual(decoded.content.text, "v2")
        XCTAssertEqual(decoded.updatedBy, agent)

        let del = try store.write(actor: user) { try $0.delete([n.id]) }
        XCTAssertEqual(try store.changes(inBatch: del.batch!.id).first?.op, .delete)

        let since = try store.changes(since: c.seq)
        XCTAssertEqual(since.map(\.op), [.delete])
        XCTAssertEqual(try store.latestSeq(), since.last?.seq)
        XCTAssertEqual(try store.changes(since: 0, boardId: b.id).count, 4) // board, note create, update, delete
    }

    func testUndoRestoresBatch() throws {
        let b = try makeBoard("B")
        let keep = try note(b.id, "keep")
        let r = try store.write(actor: agent, intent: "agent batch") { w -> [Item] in
            var made: [Item] = []
            for i in 0..<20 { made.append(try w.addNote(to: b.id, text: "n\(i)")) }
            try w.connect(from: made[0].id, to: made[1].id)
            try w.editItem(keep.id, ItemPatch(text: "changed by agent"))
            return made
        }
        XCTAssertEqual(try store.items(in: b.id).count, 21)
        let report = try store.write(actor: user) { try $0.undoBatch(r.batch!.id) }
        XCTAssertTrue(report.value.conflicts.isEmpty)
        XCTAssertEqual(report.value.restored.count, 22)
        XCTAssertEqual(report.value.status, .undone)
        XCTAssertEqual(report.batch?.undoOf, r.batch!.id)
        XCTAssertEqual(try store.items(in: b.id).map(\.id), [keep.id])
        XCTAssertEqual(try store.item(keep.id)?.content.text, "keep")
        XCTAssertEqual(try store.connections(in: b.id).count, 0)
        XCTAssertEqual(try store.batch(r.batch!.id)?.status, .undone)
        // Cannot undo twice.
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.undoBatch(r.batch!.id) } }
        // Undo of the undo brings everything back.
        try store.write(actor: user) { try $0.undoBatch(report.batch!.id) }
        XCTAssertEqual(try store.items(in: b.id).count, 21)
        XCTAssertEqual(try store.item(keep.id)?.content.text, "changed by agent")
    }

    func testUndoReportsConflicts() throws {
        let b = try makeBoard("B")
        let r = try store.write(actor: agent) { w -> (Item, Item) in
            (try w.addNote(to: b.id, text: "a"), try w.addNote(to: b.id, text: "b"))
        }
        let (a, bb) = r.value
        // The user edits `a` after the agent batch.
        try store.write(actor: user) { try $0.editItem(a.id, ItemPatch(text: "user edit")) }
        let report = try store.write(actor: user) { try $0.undoBatch(r.batch!.id) }.value
        XCTAssertEqual(report.conflicts.count, 1)
        XCTAssertEqual(report.conflicts[0].entityId, a.id)
        XCTAssertEqual(report.conflicts[0].expectedVersion, 1)
        XCTAssertEqual(report.conflicts[0].currentVersion, 2)
        XCTAssertEqual(report.conflicts[0].currentUpdatedBy, user)
        XCTAssertEqual(report.restored, [EntityRef(entity: .item, id: bb.id)])
        XCTAssertNotNil(try store.item(a.id), "conflicting entity is kept")
        XCTAssertNil(try store.item(bb.id))
    }

    func testUndoBoardDeletionRestoresContent() throws {
        let root = try makeBoard("Root")
        let child = try makeBoard("Child", parent: root.id)
        let n = try note(child.id, "inside")
        let del = try store.write(actor: user) { try $0.deleteBoard(child.id) }
        XCTAssertNil(try store.board(child.id))
        try store.write(actor: user) { try $0.undoBatch(del.batch!.id) }
        XCTAssertNotNil(try store.board(child.id))
        XCTAssertNotNil(try store.item(n.id))
        XCTAssertEqual(try store.items(in: root.id).first?.content.linkedBoardId, child.id)
        XCTAssertEqual(try store.incomingLinks(toBoard: child.id).first?.kind, .child)
        XCTAssertEqual(try store.search("inside").map(\.id), [n.id])
    }

    func testActivityAndBatchQueries() throws {
        let b = try makeBoard("B")
        let other = try makeBoard("Other")
        let r1 = try store.write(actor: agent, intent: "first") { w in
            try w.addNote(to: b.id, text: "x")
            try w.addNote(to: b.id, text: "y")
        }
        let r2 = try store.write(actor: user, intent: "second") { try $0.addNote(to: other.id, text: "z") }
        let activity = try store.activity(boardId: b.id)
        XCTAssertEqual(activity.first?.batch.id, r1.batch!.id)
        XCTAssertEqual(activity.first?.counts["item.create"], 2)
        XCTAssertEqual(activity.first?.boardIds, [b.id])
        let all = try store.activity(limit: 2)
        XCTAssertEqual(all.map(\.batch.id), [r2.batch!.id, r1.batch!.id])
        XCTAssertEqual(try store.batches(actor: agent).map(\.id), [r1.batch!.id])
        XCTAssertEqual(try store.batches(boardId: other.id).map(\.id).first, r2.batch!.id)
        XCTAssertEqual(try store.resolveBatch(String(r1.batch!.id.prefix(6))).id, r1.batch!.id)
        let since = try store.activity(since: activity.first!.lastSeq)
        XCTAssertEqual(since.map(\.batch.id), [r2.batch!.id])
    }
}

final class PermissionTests: LienzoTestCase {
    func testReadonlyRejectsAgentsButNotUser() throws {
        let b = try makeBoard("Locked")
        let n = try note(b.id, "user note")
        try store.write(actor: user) { try $0.setPermission(b.id, .readonly) }
        assertLienzoError(.readonly) { try self.note(b.id, "agent note", actor: self.agent) }
        assertLienzoError(.readonly) { try self.store.write(actor: self.agent) { try $0.editItem(n.id, ItemPatch(text: "x")) } }
        assertLienzoError(.readonly) { try self.store.write(actor: self.agent) { try $0.delete([n.id]) } }
        assertLienzoError(.readonly) { try self.store.write(actor: self.agent) { try $0.renameBoard(b.id, title: "Hacked") } }
        assertLienzoError(.readonly) { try self.store.write(actor: self.agent) { try $0.setPermission(b.id, .free) } }
        assertLienzoError(.readonly) { try self.store.write(actor: self.agent) { try $0.createBoard(title: "Sub", parentId: b.id) } }
        // Applying a plan is all-or-nothing.
        let other = try makeBoard("Free")
        assertLienzoError(.readonly) {
            _ = try self.store.apply(Plan(ops: [.object(["op": .string("add"), "text": .string("ok")]),
                                               .object(["op": .string("add"), "text": .string("no"), "board": .string(b.id)])]),
                                     board: other.id, actor: self.agent)
        }
        XCTAssertEqual(try store.items(in: other.id).count, 0)
        // The user can still write.
        XCTAssertNoThrow(try note(b.id, "user again"))
        XCTAssertEqual(try store.items(in: b.id).count, 2)
    }

    /// A sync apply (actor `sync:<peer>`) is the user's own work from another device: it never sets the
    /// "Claude conectado" presence nor hides an earlier agent batch.
    func testSyncAppliesAreNoAgentPresence() throws {
        let b = try makeBoard("Sync")
        _ = try store.write(actor: "sync:0123456789ab") { try $0.addNote(to: b.id, text: "from the iPad") }
        XCTAssertNil(try store.lastAgentBatch(within: 60))
        let mine = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "agent") }
        _ = try store.write(actor: "sync:0123456789ab") { try $0.addNote(to: b.id, text: "again") }
        XCTAssertEqual(try store.lastAgentBatch(within: 60)?.id, mine.batch?.id)
    }

    func testConfirmMarksAgentBatchesPending() throws {
        let b = try makeBoard("Confirm")
        try store.write(actor: user) { try $0.setPermission(b.id, .confirm) }
        let r = try store.write(actor: agent, intent: "propose") { try $0.addNote(to: b.id, text: "proposal") }
        XCTAssertEqual(r.batch?.status, .pending)
        XCTAssertEqual(try store.batches(status: .pending).map(\.id), [r.batch!.id])
        // Changes are written normally.
        XCTAssertEqual(try store.items(in: b.id).count, 1)
        // User batches on the same board are applied.
        XCTAssertEqual(try store.write(actor: user) { try $0.addNote(to: b.id, text: "mine") }.batch?.status, .applied)

        assertLienzoError(.readonly) { try self.store.write(actor: self.agent) { try $0.acceptBatch(r.batch!.id) } }
        XCTAssertEqual(try store.lastAgentBatch(within: 60)?.id, r.batch!.id)
        let accepted = try store.write(actor: user) { try $0.acceptBatch(r.batch!.id) }.value
        XCTAssertEqual(accepted.status, .applied)
        XCTAssertEqual(try store.batch(r.batch!.id)?.status, .applied)
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.acceptBatch(r.batch!.id) } }

        let r2 = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "bad idea") }
        let report = try store.write(actor: user) { try $0.discardBatch(r2.batch!.id) }.value
        XCTAssertEqual(report.status, .discarded)
        XCTAssertEqual(try store.batch(r2.batch!.id)?.status, .discarded)
        XCTAssertEqual(try store.items(in: b.id).map { $0.content.text }, ["proposal", "mine"])
    }

    /// Reverting unconfirmed agent work needs no confirmation: an agent discarding (or undoing) a pending
    /// batch on a `confirm` board must not leave a new pending batch behind.
    func testAgentDiscardOrUndoOfPendingBatchIsStoredApplied() throws {
        let b = try makeBoard("Confirm")
        try store.write(actor: user) { try $0.setPermission(b.id, .confirm) }
        let proposal = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "proposal") }
        XCTAssertEqual(proposal.batch?.status, .pending)

        let discard = try store.write(actor: agent) { try $0.discardBatch(proposal.batch!.id) }
        XCTAssertEqual(discard.value.status, .discarded)
        XCTAssertEqual(discard.batch?.status, .applied)
        XCTAssertEqual(try store.batch(discard.batch!.id)?.status, .applied)
        XCTAssertEqual(try store.batches(status: .pending), [])
        XCTAssertEqual(try store.items(in: b.id).count, 0)

        let second = try store.write(actor: agent) { try $0.addNote(to: b.id, text: "second") }
        let undo = try store.write(actor: agent) { try $0.undoBatch(second.batch!.id) }
        XCTAssertEqual(undo.value.status, .undone)
        XCTAssertEqual(undo.batch?.status, .applied)
        XCTAssertEqual(try store.batches(status: .pending), [])

        // Undoing APPLIED work on a confirm board is still a proposal that needs the user's confirmation.
        let mine = try store.write(actor: user) { try $0.addNote(to: b.id, text: "mine") }
        let agentUndo = try store.write(actor: agent) { try $0.undoBatch(mine.batch!.id) }
        XCTAssertEqual(agentUndo.batch?.status, .pending)
    }
}
