import XCTest
@testable import LienzoCore

final class ResolverTests: LienzoTestCase {
    func testAllReferenceForms() throws {
        let inv = try makeBoard("Investigación")
        let q1 = try makeBoard("Lanzamiento Q1", parent: inv.id)
        let card = try note(q1.id, "## Riesgos clave\nmore")

        XCTAssertEqual(try store.resolve("/"), .root)
        XCTAssertEqual(try store.resolve("/Investigación/Lanzamiento Q1").id, q1.id)
        XCTAssertEqual(try store.resolve("/investigación/lanzamiento q1").id, q1.id, "case-insensitive")
        assertLienzoError(.notFound) { _ = try self.store.resolve("/investigacion/Lanzamiento Q1") } // accent-sensitive
        XCTAssertEqual(try store.resolve(q1.id).id, q1.id)
        XCTAssertEqual(try store.resolve(card.id).id, card.id)
        XCTAssertEqual(try store.resolve(String(card.id.prefix(6))).id, card.id)
        XCTAssertEqual(try store.resolve("Lanzamiento Q1").id, q1.id)
        XCTAssertEqual(try store.resolve("lanzamiento q1#riesgos clave").id, card.id)
        XCTAssertEqual(try store.resolve("/Investigación/Lanzamiento Q1#Riesgos clave").id, card.id)
        XCTAssertEqual(try store.resolve("\(q1.id)#\(card.id)").id, card.id)
        XCTAssertEqual(try store.resolve("lienzo://b/\(q1.id)").id, q1.id)
        XCTAssertEqual(try store.resolve("lienzo://b/\(q1.id)#\(card.id)").id, card.id)
        XCTAssertEqual(try store.resolveItem("Riesgos clave", contextBoardId: q1.id).id, card.id)
        XCTAssertNil(try store.resolveParent("/"))
        XCTAssertNil(try store.resolveParent(nil))
        XCTAssertEqual(try store.resolveParent("Investigación")?.id, inv.id)
        // A board card resolves to its board for board operations.
        let boardCard = try store.items(in: inv.id)[0]
        XCTAssertEqual(try store.resolveBoard(boardCard.id).id, q1.id)
    }

    func testErrors() throws {
        let a = try makeBoard("Same")
        let b = try makeBoard("Same")
        let c = try makeBoard("Other")
        let n1 = try note(c.id, "Dup")
        let n2 = try note(c.id, "Dup")
        do {
            _ = try store.resolve("Same")
            XCTFail("expected ambiguous")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .ambiguous)
            XCTAssertEqual(Set(e.candidates?.map(\.id) ?? []), [a.id, b.id])
            XCTAssertEqual(e.candidates?.first?.path, "/Same")
        }
        assertLienzoError(.ambiguous) { _ = try self.store.resolve("/Same") }
        assertLienzoError(.ambiguous) { _ = try self.store.resolve("Other#Dup") }
        assertLienzoError(.notFound) { _ = try self.store.resolve("Nothing") }
        assertLienzoError(.notFound) { _ = try self.store.resolve("Other#Missing") }
        assertLienzoError(.notFound) { _ = try self.store.resolve("lienzo://b/zzzzzzzzzz") }
        assertLienzoError(.invalid) { _ = try self.store.resolve("  ") }
        assertLienzoError(.invalid) { _ = try self.store.resolveItem(c.id) }
        assertLienzoError(.invalid) { _ = try self.store.resolveBoard(n1.id) }
        _ = n2
        // Deleted entities never resolve.
        try store.write(actor: user) { try $0.delete([n1.id]) }
        assertLienzoError(.notFound) { _ = try self.store.resolve(n1.id) }
        // Prefix ambiguity: craft two ids sharing a prefix.
        let fixed1 = "abcdefgh22", fixed2 = "abcdefgh33"
        try store.write(actor: user) { w in
            try w.commit(item: Item(id: fixed1, boardId: c.id, kind: .note, content: .note("p1")), before: nil)
            try w.commit(item: Item(id: fixed2, boardId: c.id, kind: .note, content: .note("p2")), before: nil)
        }
        assertLienzoError(.ambiguous) { _ = try self.store.resolve("abcdefgh") }
        XCTAssertEqual(try store.resolve("abcdefgh2").id, fixed1)
    }

    func testTitleWithHashResolvesWhole() throws {
        let b = try makeBoard("Issue #4")
        XCTAssertEqual(try store.resolve("Issue #4").id, b.id)
        let n = try note(b.id, "Card")
        XCTAssertEqual(try store.resolve("Issue #4#Card").id, n.id)
    }

    func testErrorJSONShape() throws {
        let e = LienzoError(.ambiguous, "msg", hint: "h", candidates: [Candidate(id: "x", entity: "board", title: "T", path: "/T")])
        let json = e.jsonObject
        XCTAssertEqual(json["error"]?["code"]?.stringValue, "ambiguous")
        XCTAssertEqual(json["error"]?["hint"]?.stringValue, "h")
        XCTAssertEqual(json["error"]?["candidates"]?.arrayValue?.count, 1)
        XCTAssertEqual(LienzoErrorCode.notFound.exitCode, 3)
        XCTAssertEqual(LienzoErrorCode.ambiguous.exitCode, 4)
        XCTAssertEqual(LienzoErrorCode.readonly.exitCode, 5)
        XCTAssertEqual(LienzoErrorCode.cycle.exitCode, 6)
    }
}
