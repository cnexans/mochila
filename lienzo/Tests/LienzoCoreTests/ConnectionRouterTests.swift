import XCTest
@testable import LienzoCore

final class ConnectionRouterTests: XCTestCase {
    private func arrow(_ from: String, _ to: String, shape: ConnectionShape? = nil, points: [ConnectionPoint]? = nil) -> Connection {
        Connection(id: "\(from)-\(to)", boardId: "b", fromId: from, toId: to, shape: shape, points: points)
    }

    /// Lines after applying the result.
    private func lines(_ frames: [String: Rect], _ connections: [Connection], _ bends: [String: ConnectionRouter.Bend]) -> [String: [ConnectionPoint]] {
        Dictionary(uniqueKeysWithValues: connections.map { c in
            let bend = bends[c.id]
            let route = ConnectionRoute.between(frames[c.fromId]!, frames[c.toId]!, shape: bend?.shape ?? c.shape ?? .straight,
                                                points: bend == nil ? c.points : bend?.points)
            return (c.id, route!.line)
        })
    }

    private func assertClean(_ frames: [String: Rect], _ connections: [Connection], _ bends: [String: ConnectionRouter.Bend],
                             file: StaticString = #filePath, line: UInt = #line) {
        let drawn = lines(frames, connections, bends)
        for (i, c) in connections.enumerated() {
            for (id, card) in frames where id != c.fromId && id != c.toId {
                XCTAssertFalse(ConnectionRouter.hitsCard(drawn[c.id]!, card), "\(c.id) passes behind \(id)", file: file, line: line)
            }
            for o in connections[(i + 1)...] {
                XCTAssertEqual(ConnectionRouter.crossings(drawn[c.id]!, drawn[o.id]!), 0, "\(c.id) crosses \(o.id)", file: file, line: line)
            }
        }
    }

    /// One card pointing at a stack of six: the outer arrows used to pass behind the inner cards.
    func testFanGoesAroundTheStack() {
        var frames = ["root": Rect(x: 0, y: 460, w: 220, h: 70)]
        for i in 0..<6 { frames["k\(i)"] = Rect(x: 320, y: Double(i) * 178, w: 220, h: 120) }
        let arrows = (0..<6).map { arrow("root", "k\($0)") }
        let bends = ConnectionRouter.tidy(frames: frames, columnOf: [:], connections: arrows)
        assertClean(frames, arrows, bends)
        XCTAssertEqual(bends.count, 6, "the whole fan takes the same look")
        // Tidying again changes nothing.
        let after = arrows.map { arrow($0.fromId, $0.toId, shape: bends[$0.id]?.shape, points: bends[$0.id]?.points) }
        XCTAssertEqual(ConnectionRouter.tidy(frames: frames, columnOf: [:], connections: after), [:])
    }

    func testCrossingArrowsAreSeparated() {
        let frames = ["a": Rect(x: 0, y: 0, w: 100, h: 60), "b": Rect(x: 0, y: 300, w: 100, h: 60),
                      "c": Rect(x: 400, y: 0, w: 100, h: 60), "d": Rect(x: 400, y: 300, w: 100, h: 60)]
        let arrows = [arrow("a", "d"), arrow("b", "c")]
        assertClean(frames, arrows, ConnectionRouter.tidy(frames: frames, columnOf: [:], connections: arrows))
    }

    func testArrowsWithoutProblemsStay() {
        let frames = ["a": Rect(x: 0, y: 0, w: 100, h: 60), "b": Rect(x: 400, y: 200, w: 100, h: 60),
                      "wall": Rect(x: 1000, y: 100, w: 100, h: 60), "c": Rect(x: 800, y: 100, w: 100, h: 60), "d": Rect(x: 1200, y: 100, w: 100, h: 60)]
        let bent = arrow("a", "b", shape: .curved, points: [ConnectionPoint(x: 0, y: -80)])
        let bends = ConnectionRouter.tidy(frames: frames, columnOf: [:], connections: [bent, arrow("c", "d")])
        XCTAssertEqual(Set(bends.keys), ["c-d"])
        assertClean(frames, [bent, arrow("c", "d")], bends)
    }

    /// Cards almost in line get a straight arrow, not one with a tiny step; arrowheads are not squeezed between cards.
    func testNoTinyStepsNorSqueezedArrowheads() throws {
        var frames = ["root": Rect(x: 0, y: 260, w: 220, h: 140)]
        for i in 0..<5 { frames["k\(i)"] = Rect(x: 320, y: Double(i) * 130 + 10, w: 260, h: 90) }
        let arrows = (0..<5).map { arrow("root", "k\($0)") }
        let bends = ConnectionRouter.tidy(frames: frames, columnOf: [:], connections: arrows)
        assertClean(frames, arrows, bends)
        XCTAssertNil(bends["root-k2"], "its card is 15 off: straight")
        for (id, line) in lines(frames, arrows, bends) {
            let end = line[line.count - 1]
            XCTAssertEqual(end.x, 320, accuracy: 10, "\(id) arrives at the near side")
        }
    }

    /// An arrow may enter the column that holds its target, but not pass over the other cards in it.
    func testColumns() {
        let frames = ["a": Rect(x: 0, y: 0, w: 100, h: 60), "col": Rect(x: 300, y: 0, w: 240, h: 500),
                      "x": Rect(x: 310, y: 50, w: 220, h: 200), "y": Rect(x: 310, y: 280, w: 220, h: 200)]
        let c = arrow("a", "y")
        let bends = ConnectionRouter.tidy(frames: frames, columnOf: ["x": "col", "y": "col"], connections: [c])
        XCTAssertFalse(ConnectionRouter.hitsCard(lines(frames, [c], bends)[c.id]!, frames["x"]!))
    }
}
