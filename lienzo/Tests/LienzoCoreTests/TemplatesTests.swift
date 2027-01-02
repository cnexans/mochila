import XCTest
@testable import LienzoCore

/// The template bank (docs/SPEC.md «Templates»). Twin of TemplatesTest.kt and web/tests/core/templates.test.ts.
final class TemplatesTests: LienzoTestCase {
    private func overlaps(_ a: Rect, _ b: Rect) -> Bool { a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h }

    private func code(_ body: () throws -> Void) -> String {
        do { try body() } catch let e as LienzoError { return e.code.rawValue } catch { return "other" }
        return "none"
    }

    func testEveryTemplateHasBothLanguagesOfTheSameShape() throws {
        let categories = Set(Templates.categories.map(\.id))
        XCTAssertGreaterThanOrEqual(Templates.all.count, 27)
        XCTAssertEqual(Set(Templates.all.map(\.id)).count, Templates.all.count)
        for t in Templates.all {
            XCTAssertTrue(categories.contains(t.category), t.id)
            let es = try Templates.archive(t.id, .es), en = try Templates.archive(t.id, .en)
            XCTAssertEqual(es.boards.first { $0.id == es.root }?.title, t.title.es, t.id)
            XCTAssertEqual(en.boards.first { $0.id == en.root }?.title, t.title.en, t.id)
            // The two languages differ in words only.
            func shape(_ a: LienzoArchive) -> [String] {
                a.items.map { "\($0.id) \($0.kind.rawValue) \($0.x) \($0.y) \($0.w) \($0.color?.rawValue ?? "-") \($0.parentItemId ?? "-")" }
            }
            XCTAssertEqual(shape(es), shape(en), t.id)
            XCTAssertEqual(es.connections.map { "\($0.fromId)>\($0.toId)" }, en.connections.map { "\($0.fromId)>\($0.toId)" }, t.id)
            XCTAssertFalse(es.items.isEmpty, t.id)
            XCTAssertTrue(es.assets.isEmpty, t.id)
        }
    }

    func testNoTemplateDrawsOneCardOverAnother() throws {
        for t in Templates.all {
            let archive = try Templates.archive(t.id, .es)
            for b in archive.boards {
                let frames = Geometry.frames(of: archive.items.filter { $0.boardId == b.id }).sorted { $0.key < $1.key }
                for i in frames.indices {
                    for j in frames.indices where j > i {
                        XCTAssertFalse(overlaps(frames[i].value, frames[j].value), "\(t.id): \(frames[i].key) over \(frames[j].key)")
                    }
                }
            }
        }
    }

    func testSearchIgnoresCaseAndAccentsAndReadsBothLanguages() {
        XCTAssertEqual(Templates.search("").count, Templates.all.count)
        XCTAssertTrue(Templates.search("RETRO").map(\.category).contains("retros"))
        XCTAssertEqual(Templates.search("planificacion sprint").map(\.id), ["sprint-planning"])
        XCTAssertEqual(Templates.search("mind map").map(\.id), ["mind-map"])
        XCTAssertEqual(Templates.search("arbol").map(\.id), ["problem-tree"])
        XCTAssertTrue(Templates.search("no existe tal cosa").isEmpty)
        XCTAssertGreaterThanOrEqual(Templates.featured.count, 5)
        XCTAssertEqual(TemplateLanguage(rawValue: "en"), .en)
        XCTAssertNil(TemplateLanguage(rawValue: "fr"))
    }

    func testAPreviewPlacesEveryCardInsideTheUnitSquare() throws {
        for t in Templates.all {
            let p = try Templates.preview(t.id)
            XCTAssertGreaterThan(p.aspect, 0, t.id)
            XCTAssertFalse(p.shapes.isEmpty, t.id)
            for s in p.shapes {
                XCTAssertTrue(s.x >= -1e-9 && s.y >= -1e-9 && s.x + s.w <= 1 + 1e-9 && s.y + s.h <= 1 + 1e-9, t.id)
            }
        }
        XCTAssertEqual(try Templates.preview("retro-4ls").shapes.filter { $0.kind == .column }.count, 4)
    }

    func testATemplateOnANewBoardIsOneUndo() throws {
        let write = try store.write(actor: user) { try $0.useTemplate("retro-4ls", language: .en, target: .new()) }
        let use = write.value
        XCTAssertTrue(use.createdBoard)
        XCTAssertEqual(try store.board(use.boardId)?.title, "4 Ls")
        let items = try store.items(in: use.boardId)
        XCTAssertEqual(items.filter { $0.kind == .column }.map(\.content.title), ["Liked", "Learned", "Lacked", "Longed for"])
        XCTAssertEqual(items.filter { $0.parentItemId != nil }.count, 7)
        XCTAssertTrue(items.allSatisfy { $0.updatedBy == user })
        let batch = try XCTUnwrap(write.batch)
        try store.write(actor: user) { _ = try $0.undoBatch(batch.id) }
        XCTAssertNil(try store.board(use.boardId))
        XCTAssertEqual(try store.integrityCheck(), "ok")
    }

    func testANewBoardCanTakeAnotherTitleAndABadTitleIsRefused() throws {
        let use = try store.write(actor: user) { try $0.useTemplate("kanban", language: .es, target: .new(title: "  Mudanza ")) }.value
        XCTAssertEqual(try store.board(use.boardId)?.title, "Mudanza")
        XCTAssertEqual(code { try store.write(actor: user) { _ = try $0.useTemplate("kanban", language: .es, target: .new(title: "a/b")) } }, "invalid")
        XCTAssertEqual(try store.boards().count, 1)
    }

    func testATemplateOnABoardWithCardsLandsBelowThemAndMovesNothing() throws {
        let b = try makeBoard("Equipo")
        let mine = [
            try store.write(actor: user) { try $0.addNote(to: b.id, text: "Mía", placement: .at(x: 500, y: -40)) }.value.id,
            try store.write(actor: user) { try $0.addNote(to: b.id, text: "Otra", placement: .at(x: 120, y: 300)) }.value.id,
        ]
        func state(_ items: [Item]) -> [String] { items.filter { mine.contains($0.id) }.map { "\($0.id) \($0.x) \($0.y) \($0.z) \($0.version)" } }
        let before = state(try store.items(in: b.id))
        let write = try store.write(actor: user) { try $0.useTemplate("retro-start-stop-continue", language: .es, target: .board(b.id)) }
        XCTAssertFalse(write.value.createdBoard)
        XCTAssertEqual(write.value.boardId, b.id)
        XCTAssertEqual(try store.boards().count, 1)
        let after = try store.items(in: b.id)
        XCTAssertEqual(state(after), before)
        let frames = Geometry.frames(of: after)
        let old = try XCTUnwrap(Rect.boundingBox(mine.compactMap { frames[$0] }))
        let added = try XCTUnwrap(Rect.boundingBox(after.filter { !mine.contains($0.id) && $0.parentItemId == nil }.compactMap { frames[$0.id] }))
        XCTAssertEqual(added.x, old.x)
        XCTAssertEqual(added.y, old.maxY + Writer.insertGap)
        XCTAssertEqual(after.filter { $0.kind == .column }.map(\.content.title), ["Empezar", "Parar", "Seguir"])
        let topMine = after.filter { mine.contains($0.id) }.map(\.z).max() ?? 0
        XCTAssertTrue(after.filter { !mine.contains($0.id) }.allSatisfy { $0.z > topMine })
        let batch = try XCTUnwrap(write.batch)
        try store.write(actor: user) { _ = try $0.undoBatch(batch.id) }
        XCTAssertEqual(try store.items(in: b.id).map(\.id).sorted(), mine.sorted())
    }

    func testOnAnEmptyBoardItStartsAtTheOriginAndTwiceNeverOverlaps() throws {
        let b = try makeBoard("Vacío")
        try store.write(actor: user) { _ = try $0.useTemplate("mind-map", language: .es, target: .board(b.id)) }
        let first = try XCTUnwrap(Rect.boundingBox(Array(Geometry.frames(of: try store.items(in: b.id)).values)))
        XCTAssertEqual(first.x, 0)
        XCTAssertEqual(first.y, 0)
        XCTAssertEqual(try store.connections(in: b.id).count, 12)
        let ids = Set(try store.items(in: b.id).map(\.id))
        try store.write(actor: user) { _ = try $0.useTemplate("mind-map", language: .es, target: .board(b.id)) }
        let frames = Geometry.frames(of: try store.items(in: b.id)).filter { !ids.contains($0.key) }
        let second = try XCTUnwrap(Rect.boundingBox(Array(frames.values)))
        XCTAssertFalse(overlaps(first, second))
        XCTAssertEqual(try store.connections(in: b.id).count, 24)
    }

    func testSubBoardsOfATemplateHangFromTheBoardItWasPutOn() throws {
        let b = try makeBoard("2027")
        let use = try store.write(actor: user) { try $0.useTemplate("semester-hub", language: .es, target: .board(b.id)) }.value
        let children = try store.boards().filter { $0.parentId == b.id }
        XCTAssertEqual(children.map(\.title).sorted(), ["Materia 1", "Materia 2", "Materia 3", "Materia 4"])
        let cards = try store.items(in: b.id).filter { $0.kind == .board }
        XCTAssertEqual(cards.compactMap(\.content.linkedBoardId).sorted(), children.map(\.id).sorted())
        XCTAssertEqual(try store.items(in: children[0].id).filter { $0.kind == .column }.count, 4)
        XCTAssertEqual(use.result.boardCount, 4)
    }

    func testAgentsRespectThePermissionAndUnknownIdsAreRefused() throws {
        let b = try makeBoard("Cerrado")
        try store.write(actor: user) { _ = try $0.setPermission(b.id, .readonly) }
        XCTAssertEqual(code { try store.write(actor: agent) { _ = try $0.useTemplate("kanban", language: .es, target: .board(b.id)) } }, "readonly")
        XCTAssertTrue(try store.items(in: b.id).isEmpty)
        XCTAssertEqual(code { try store.write(actor: user) { _ = try $0.useTemplate("nope", language: .es, target: .new()) } }, "not_found")
        XCTAssertEqual(code { try store.write(actor: user) { _ = try $0.useTemplate("kanban", language: .es, target: .board("zzzzzzzzzz")) } }, "not_found")
    }
}
