import XCTest
@testable import LienzoCore

final class LayoutTests: LienzoTestCase {
    private func assertNoOverlap(_ board: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let frames = Array(Geometry.frames(of: try store.items(in: board)).values)
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].intersects(frames[j]), "overlap \(frames[i]) \(frames[j])", file: file, line: line)
            }
        }
    }

    func testGridLayoutFixesOverlaps() throws {
        let b = try makeBoard("G")
        try store.write(actor: user) { w in
            for i in 0..<12 { try w.addNote(to: b.id, text: "n\(i)", placement: .at(x: 0, y: 0)) }
        }
        let moved = try store.write(actor: user) { try $0.autoLayout(board: b.id, mode: .grid) }.value
        XCTAssertEqual(moved.count, 12)
        try assertNoOverlap(b.id)
        let ys = Set(try store.items(in: b.id).map(\.y))
        XCTAssertGreaterThan(ys.count, 1, "wraps into several rows")
    }

    func testTreeLayoutIsLayered() throws {
        let b = try makeBoard("T")
        let ids = try store.write(actor: user) { w -> [String] in
            let r = try w.addNote(to: b.id, text: "root", placement: .at(x: 0, y: 0))
            let c1 = try w.addNote(to: b.id, text: "c1", placement: .at(x: 0, y: 0))
            let c2 = try w.addNote(to: b.id, text: "c2", placement: .at(x: 0, y: 0))
            let g = try w.addNote(to: b.id, text: "g", placement: .at(x: 0, y: 0))
            try w.connect(from: r.id, to: c1.id)
            try w.connect(from: r.id, to: c2.id)
            try w.connect(from: c2.id, to: g.id)
            return [r.id, c1.id, c2.id, g.id]
        }.value
        try store.write(actor: user) { try $0.autoLayout(board: b.id, mode: .tree) }
        let items = Dictionary(uniqueKeysWithValues: try store.items(in: b.id).map { ($0.id, $0) })
        let r = items[ids[0]]!, c1 = items[ids[1]]!, c2 = items[ids[2]]!, g = items[ids[3]]!
        XCTAssertLessThan(r.x, c1.x)
        XCTAssertEqual(c1.x, c2.x)
        XCTAssertLessThan(c2.x, g.x)
        XCTAssertTrue(r.y >= min(c1.y, c2.y) && r.y <= max(c1.y, c2.y), "parent centered on children")
        try assertNoOverlap(b.id)
    }

    func testClusterGroupsByColor() throws {
        let b = try makeBoard("C")
        try store.write(actor: user) { w in
            for i in 0..<9 {
                let color: ItemColor? = [ItemColor.yellow, .red, nil][i % 3]
                try w.addNote(to: b.id, text: "n\(i)", color: color, placement: .at(x: 0, y: 0))
            }
        }
        try store.write(actor: user) { try $0.autoLayout(board: b.id, mode: .cluster) }
        try assertNoOverlap(b.id)
        let items = try store.items(in: b.id)
        let maxYellowX = items.filter { $0.color == .yellow }.map { $0.x + $0.w }.max()!
        let minRedX = items.filter { $0.color == .red }.map(\.x).min()!
        XCTAssertLessThan(maxYellowX, minRedX, "groups are side by side")
    }

    func testLayoutSubsetAvoidsOtherCards() throws {
        let b = try makeBoard("S")
        let fixed = try note(b.id, "fixed", at: (0, 0))
        let subset = try store.write(actor: user) { w in
            try (0..<4).map { i in try w.addNote(to: b.id, text: "s\(i)", placement: .at(x: 10, y: 10)).id }
        }.value
        try store.write(actor: user) { try $0.autoLayout(board: b.id, mode: .grid, itemIds: subset) }
        XCTAssertEqual(try store.item(fixed.id)?.x, 0, "cards outside the subset do not move")
        try assertNoOverlap(b.id)
    }

    func testLayoutEngineGridWraps() {
        let nodes = (0..<10).map { LayoutEngine.Node(id: "\($0)", w: 300, h: 100) }
        let pos = LayoutEngine.grid(nodes, rowWidth: 1000)
        XCTAssertEqual(pos["0"]!.y, 0)
        XCTAssertEqual(pos["3"]!.x, 0)
        XCTAssertEqual(pos["3"]!.y, 140)
    }
}
