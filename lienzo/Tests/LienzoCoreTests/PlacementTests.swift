import XCTest
@testable import LienzoCore

final class PlacementTests: LienzoTestCase {
    func testFindSlotBasics() {
        XCTAssertTrue(Geometry.findSlot(w: 220, h: 100, occupied: []) == (0, 0))
        let occupied = [Rect(x: 0, y: 0, w: 220, h: 100)]
        let p = Geometry.findSlot(w: 220, h: 100, occupied: occupied)
        XCTAssertEqual(p.x, 260); XCTAssertEqual(p.y, 0)
        let near = Geometry.findSlot(w: 100, h: 100, occupied: occupied, near: occupied[0], direction: .right)
        XCTAssertEqual(near.x, 280); XCTAssertEqual(near.y, 0)
        let below = Geometry.findSlot(w: 100, h: 100, occupied: occupied, near: occupied[0], direction: .below)
        XCTAssertEqual(below.x, 0); XCTAssertEqual(below.y, 160)
    }

    func testNearScansPastObstacles() {
        let anchor = Rect(x: 0, y: 0, w: 200, h: 100)
        let blocker = Rect(x: 260, y: -20, w: 200, h: 300)
        let p = Geometry.findSlot(w: 200, h: 100, occupied: [anchor, blocker], near: anchor, direction: .right)
        XCTAssertEqual(p.x, 260)
        XCTAssertGreaterThanOrEqual(p.y, blocker.maxY + Geometry.padding)
        let r = Rect(x: p.x, y: p.y, w: 200, h: 100)
        XCTAssertFalse(r.inset(by: Geometry.padding).intersects(blocker))
        let below = Geometry.findSlot(w: 200, h: 100, occupied: [anchor, Rect(x: -10, y: 150, w: 300, h: 80)], near: anchor, direction: .below)
        XCTAssertGreaterThanOrEqual(below.x, 290 + Geometry.padding)
    }

    func testAutoPlacementNeverOverlaps() throws {
        let board = try makeBoard("Many")
        try store.write(actor: user) { w in
            for i in 0..<60 {
                if i % 7 == 0 {
                    try w.addLink(to: board.id, url: "https://example.com/\(i)",
                                  metadata: LinkMetadata(url: "https://example.com/\(i)", title: "L\(i)", imageURL: "https://x/i.png"))
                } else {
                    try w.addNote(to: board.id, text: String(repeating: "texto largo ", count: i % 9 + 1))
                }
            }
        }
        let frames = Array(Geometry.frames(of: try store.items(in: board.id)).values)
        XCTAssertEqual(frames.count, 60)
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].intersects(frames[j]), "cards \(i) and \(j) overlap: \(frames[i]) \(frames[j])")
            }
        }
        // Rows stay within max(1400, bbox width).
        let bbox = Rect.boundingBox(frames)!
        XCTAssertLessThanOrEqual(bbox.w, 1400 + 260)
    }

    func testNearPlacementOfManyCardsDoesNotOverlap() throws {
        let board = try makeBoard("Near")
        let anchor = try note(board.id, "anchor")
        try store.write(actor: user) { w in
            for i in 0..<15 {
                try w.addNote(to: board.id, text: "n\(i)", placement: .near(itemId: anchor.id, direction: i % 2 == 0 ? .right : .below))
            }
        }
        let frames = Array(Geometry.frames(of: try store.items(in: board.id)).values)
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].inset(by: Geometry.padding - 0.01).intersects(frames[j]))
            }
        }
    }

    func testNearRequiresSameBoard() throws {
        let a = try makeBoard("A")
        let b = try makeBoard("B")
        let anchor = try note(a.id, "x")
        assertLienzoError(.invalid) {
            try self.store.write(actor: self.user) { try $0.addNote(to: b.id, text: "y", placement: .near(itemId: anchor.id, direction: .right)) }
        }
    }
}
