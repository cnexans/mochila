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

    // MARK: Text elements with their own size

    func testTextScaleRules() throws {
        XCTAssertNil(try TextScale.validated(18))
        XCTAssertEqual(try TextScale.validated(48.04), 48)
        XCTAssertThrowsError(try TextScale.validated(7.9)) { XCTAssertEqual(($0 as? LienzoError)?.code, .invalid) }
        XCTAssertThrowsError(try TextScale.validated(.infinity))
        XCTAssertEqual(TextScale.sanitized(9000, look: "text"), 400)
        XCTAssertNil(TextScale.sanitized(48, look: "sticky"))
        // The corner keeps the wrapping: width and letters grow together.
        let r = TextScale.scaled(width: 260, height: 36, fontSize: nil, toWidth: 520, toHeight: 40)
        XCTAssertEqual(r.width, 520)
        XCTAssertEqual(r.fontSize, 36)
        // Never below the smallest size, never wider than the limit.
        XCTAssertEqual(TextScale.scaled(width: 260, height: 36, fontSize: nil, toWidth: 1, toHeight: 1).fontSize, 8)
        XCTAssertEqual(TextScale.scaled(width: 260, height: 36, fontSize: nil, toWidth: 1e6, toHeight: 1).width, TextScale.maxWidth)
        // Letters, lines and padding of the estimate scale with the size.
        var big = Item(boardId: "b", kind: .note, w: 520, content: try ElementPreset.required("text").content(text: "Una línea"))
        let small = Item(boardId: "b", kind: .note, w: 260, content: big.content).estimatedHeight
        big.content.fontSize = 36
        XCTAssertEqual(big.fontScale, 2)
        XCTAssertEqual(big.estimatedHeight, small * 2, accuracy: 1)
        var sticky = big
        sticky.content.look = "sticky"
        XCTAssertEqual(sticky.fontScale, 1, "only text elements have a size")
    }

    func testWriterKeepsTheSizeOnlyOnTextElements() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-text-size-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        let (board, heading) = try store.write(actor: Actor.user) { w -> (String, Item) in
            let b = try w.createBoard(title: "T").board
            var content = try ElementPreset.required("text").content(text: "# Título")
            content.fontSize = 36
            return (b.id, try w.addItem(to: b.id, NewItem(kind: .note, content: content, w: 520)))
        }.value
        XCTAssertEqual(heading.content.fontSize, 36)
        // A new size scales the width (and a stored height) with it, unless the patch sets them.
        var patch = ItemPatch(h: .some(100))
        patch.fontSize = .some(72)
        let bigger = try store.write(actor: Actor.user) { try $0.editItem(heading.id, patch) }.value
        XCTAssertEqual(bigger.w, 1040)
        XCTAssertEqual(bigger.h, 100)
        patch = ItemPatch(w: 300)
        patch.fontSize = .some(nil)
        let reset = try store.write(actor: Actor.user) { try $0.editItem(heading.id, patch) }.value
        XCTAssertNil(reset.content.fontSize)
        XCTAssertEqual(reset.w, 300)
        // Becoming another element drops the size; a size on any other card is refused.
        patch = ItemPatch()
        patch.fontSize = .some(40)
        _ = try store.write(actor: Actor.user) { try $0.editItem(heading.id, patch) }
        var turn = ItemPatch()
        turn.element = try ElementPreset.required("sticky")
        let sticky = try store.write(actor: Actor.user) { try $0.editItem(heading.id, turn) }.value
        XCTAssertNil(sticky.content.fontSize)
        XCTAssertThrowsError(try store.write(actor: Actor.user) { try $0.editItem(heading.id, patch) }) {
            XCTAssertEqual(($0 as? LienzoError)?.code, .invalid)
        }
        var plain = ItemContent.note("x")
        plain.fontSize = 30
        XCTAssertThrowsError(try store.write(actor: Actor.user) { try $0.addItem(to: board, NewItem(kind: .note, content: plain)) })
    }
}
