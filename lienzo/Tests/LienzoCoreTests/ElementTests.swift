import XCTest
@testable import LienzoCore

final class ElementTests: XCTestCase {
    func testCatalogueIsConsistent() {
        XCTAssertEqual(ElementPreset.all.first?.id, "note")
        for e in ElementPreset.all {
            if let icon = e.icon { XCTAssertNotNil(ElementIcon.path(icon), icon) }
            XCTAssertTrue(ElementPreset.groups.contains { $0.id == e.group })
            // A card finds its entry back from what it stores.
            XCTAssertEqual(Item(boardId: "b", kind: .note, content: e.content(text: "")).element?.id, e.id)
        }
        XCTAssertTrue(Set(ElementLook.allCases).isSubset(of: Set(ElementPreset.all.compactMap(\.look))), "every look can be created")
    }

    func testOutlinesStayInsideTheirBox() {
        for look in ElementLook.allCases {
            for (w, h) in [(200.0, 90.0), (60.0, 300.0), (400.0, 40.0)] {
                let p = look.paths(width: w, height: h)
                for c in p.outline.commands + (p.detail?.commands ?? []) {
                    XCTAssertEqual(c.values.count, ["M": 2, "L": 2, "C": 6, "Z": 0][c.op])
                    for (i, v) in c.values.enumerated() {
                        XCTAssertTrue(v >= -0.001 && v <= (i % 2 == 0 ? w : h) + 0.001, "\(look) \(w)x\(h): \(c)")
                    }
                }
            }
        }
    }

    func testArrowsTouchTheOutlineOfAShape() throws {
        let from = Rect(x: 0, y: 0, w: 200, h: 100), to = Rect(x: 400, y: 300, w: 200, h: 100)
        let box = try XCTUnwrap(ConnectionRoute.between(from, to, shape: .straight))
        let diamond = try XCTUnwrap(ConnectionRoute.between(from, to, shape: .straight, gap: 0, fromLook: .diamond, toLook: .diamond))
        XCTAssertGreaterThan(diamond.length, box.length)
        let s = diamond.start
        XCTAssertEqual(abs(s.x - 100) / 100 + abs(s.y - 50) / 50, 1, accuracy: 1e-6)
    }

    /// A look from a later version is drawn as a plain note and survives an edit of the text.
    func testUnknownLookIsKept() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-elements-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        let item = try store.write(actor: Actor.user) { w -> Item in
            let b = try w.createBoard(title: "T").board
            var content = ItemContent.note("a")
            content.look = "octopus"
            return try w.addItem(to: b.id, NewItem(kind: .note, content: content))
        }.value
        XCTAssertNil(item.look)
        XCTAssertEqual(item.estimatedHeight, Item(boardId: "b", kind: .note, content: .note("a")).estimatedHeight)
        try store.write(actor: Actor.user) { try $0.editItem(item.id, ItemPatch(text: "b")) }
        XCTAssertEqual(try store.item(item.id)?.content.look, "octopus")
    }
}
