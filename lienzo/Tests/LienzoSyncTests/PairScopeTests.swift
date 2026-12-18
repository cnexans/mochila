import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// Review round 2 (fix2-lienzo): a paired peer B, granted «Tesis» recursively, must not reach a board shared only with
/// another peer C (or no longer shared) by naming its logical ID in a received revision: a board card for it does not
/// pull the root board into B's scope (where this device would export it to B), and a card or connection whose logical
/// ID belongs to a record of that board is refused instead of moved and overwritten. Kotlin twin: `PairScopeTest`.
final class PairScopeTests: LienzoSyncTestCase {
    let rev = WireUUID("11111111-1111-4111-8111-111111111111")!
    let author = WireUUID("22222222-2222-4222-8222-222222222222")!

    /// This device: «Tesis» (shared with B) and the root «Privado» (shared only with C) holding one note. B: a copy of
    /// Tesis. Returns the logical IDs and B.
    func world() throws -> (tesis: WireUUID, privado: WireUUID, privadoLocal: String, note: String, b: Replica) {
        let (t, p, note) = try store.write(actor: Actor.user) { w -> (String, String, String) in
            let t = try w.createBoard(title: "Tesis").board.id
            _ = try w.addNote(to: t, text: "en Tesis")
            let p = try w.createBoard(title: "Privado").board.id
            return (t, p, try w.addNote(to: p, text: "secreto").id)
        }.value
        let tesis = try adapter.ids.logicalOrCreate(.board, t), privado = try adapter.ids.logicalOrCreate(.board, p)
        // B's grant: Tesis, recursive (computed the way the engine does, on every apply).
        adapter.pairScope = { [unowned self] _ in
            Set(try self.adapter.documents(in: [SyncMessage.SubscribeRoot(id: tesis, recursive: true)]))
        }
        let b = try Replica()
        b.adapter.pairScope = { _ in [tesis] }
        let first = try adapter.export(doc: tesis, rev: rev, parents: [], author: author, visibility: SyncVisibility(documents: [tesis]))
        XCTAssertEqual(try b.apply(first, from: adapter), .applied)
        return (tesis, privado, p, note, b)
    }

    func testABoardCardForARootBoardOutsideThePairScopeDoesNotAdoptIt() throws {
        let (tesis, privado, privadoLocal, note, b) = try world()
        // B learned Privado's logical ID (shared with it before, or visible through the REVIEW exception) and names it
        // with an ownership card in Tesis.
        let bTesis = try XCTUnwrap(b.adapter.ids.local(.board, tesis))
        try b.store.write(actor: Actor.user) { w in
            let fake = try w.createBoard(title: "Señuelo", parentId: bTesis).board.id
            try b.adapter.ids.map(.board, local: fake, logical: privado)
        }
        let attack = try b.export(tesis, rev: WireUUID.random(), author: author, visible: [tesis, privado])
        XCTAssertTrue(attack.records.values.contains { String(decoding: $0, as: UTF8.self).contains(privado.string) })
        XCTAssertEqual(try adapter.apply(try b.staged(attack, from: b.adapter), expectedHead: nil), .applied)

        XCTAssertNil(try store.board(privadoLocal)?.parentId, "Privado stays a root board")
        let tLocal = try XCTUnwrap(adapter.ids.local(.board, tesis))
        XCTAssertEqual(try store.items(in: tLocal).filter { $0.kind == .board }.map(\.content.linkedBoardId), [privadoLocal],
                       "the card stays a card")
        let scope = try adapter.documents(in: [SyncMessage.SubscribeRoot(id: tesis, recursive: true)])
        XCTAssertFalse(scope.contains(privado), "nothing about Privado is planned to B")
        XCTAssertEqual(try store.items(in: privadoLocal).map(\.id), [note])
        // A later round changes nothing either.
        XCTAssertEqual(try adapter.apply(try b.staged(attack, from: b.adapter), expectedHead: nil), .applied)
        XCTAssertNil(try store.board(privadoLocal)?.parentId)
    }

    func testACardNamingARecordOfABoardOutsideThePairScopeIsRefused() throws {
        let (tesis, _, privadoLocal, note, b) = try world()
        let noteLogical = try adapter.ids.logicalOrCreate(.item, note)
        let bTesis = try XCTUnwrap(b.adapter.ids.local(.board, tesis))
        try b.store.write(actor: Actor.user) { w in
            let fake = try w.addNote(to: bTesis, text: "sobrescrito").id
            try b.adapter.ids.map(.item, local: fake, logical: noteLogical)
        }
        let attack = try b.export(tesis, rev: WireUUID.random(), author: author, visible: [tesis])
        XCTAssertThrowsError(try adapter.apply(try b.staged(attack, from: b.adapter), expectedHead: nil)) { e in
            XCTAssertEqual((e as? SyncAdapterError)?.code, .invalidObject, "\(e)")
        }
        let kept = try XCTUnwrap(store.item(note))
        XCTAssertEqual(kept.boardId, privadoLocal)
        XCTAssertEqual(kept.content.text, "secreto")
        let tLocal = try XCTUnwrap(adapter.ids.local(.board, tesis))
        XCTAssertEqual(try store.items(in: tLocal).compactMap(\.content.text), ["en Tesis"], "nothing was applied")
    }

    /// Unrestricted (no pair scope): the card still adopts its detached target, as before.
    func testWithoutAPairScopeAReceivedCardStillAdoptsItsTarget() throws {
        let (tesis, privado, privadoLocal, _, b) = try world()
        adapter.pairScope = { _ in nil }
        let bTesis = try XCTUnwrap(b.adapter.ids.local(.board, tesis))
        try b.store.write(actor: Actor.user) { w in
            let child = try w.createBoard(title: "Hijo", parentId: bTesis).board.id
            try b.adapter.ids.map(.board, local: child, logical: privado)
        }
        let update = try b.export(tesis, rev: WireUUID.random(), author: author, visible: [tesis, privado])
        XCTAssertEqual(try adapter.apply(try b.staged(update, from: b.adapter), expectedHead: nil), .applied)
        XCTAssertEqual(try store.board(privadoLocal)?.parentId, try adapter.ids.local(.board, tesis))
    }
}
