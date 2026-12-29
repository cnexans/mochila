import Foundation

/// «Ordenar flechas»: bends arrows so they go around the cards and cross each other as little as possible. Cards
/// never move. Pure: the result is stored like any hand-made bend (`Connection.shape` and `points`), so every app
/// draws it without knowing about this type.
public enum ConnectionRouter {
    public struct Bend: Equatable, Sendable {
        public var shape: ConnectionShape
        public var points: [ConnectionPoint]?
    }

    typealias Point = ConnectionPoint

    /// Free space kept around the cards.
    private static let clearance = 10.0
    private static let bendCost = 40.0
    private static let crossingCost = 800.0
    /// Two arrows closer than this on parallel lines read as one.
    private static let sameLine = 6.0
    /// Cards this close to being aligned are joined by a straight arrow rather than by one with a tiny step.
    private static let aligned = 24.0
    /// Turning this close to the target squeezes the arrowhead between two cards.
    private static let shortEnd = 30.0
    private static let shortEndCost = 200.0

    /// New bends by connection id, only for the arrows that change. An arrow is rerouted when it passes behind a card
    /// or crosses another one; so are the automatic arrows leaving the same card, so a fan keeps one look. Arrows
    /// without problems, bent by hand or not, stay as they are. `columnOf`: column of each card inside one.
    /// `looks`: look of each note that has one (arrows touch the outline of a shape).
    public static func tidy(frames: [String: Rect], columnOf: [String: String], looks: [String: ElementLook] = [:],
                            connections: [Connection]) -> [String: Bend] {
        var lines: [String: [Point]] = [:]
        for c in connections {
            guard let from = frames[c.fromId], let to = frames[c.toId],
                  let route = ConnectionRoute.between(from, to, shape: c.shape ?? .straight, points: c.points,
                                                        fromLook: looks[c.fromId], toLook: looks[c.toId]) else { continue }
            lines[c.id] = route.line
        }
        let drawn = connections.filter { lines[$0.id] != nil }
        func obstacles(_ c: Connection) -> [Rect] {
            // Neither the ends nor the columns that hold them; a column hides its own cards.
            let own = Set([c.fromId, c.toId, columnOf[c.fromId], columnOf[c.toId]].compactMap { $0 })
            return frames.filter { id, _ in
                if own.contains(id) { return false }
                guard let column = columnOf[id] else { return true }
                return own.contains(column)
            }.sorted { $0.key < $1.key }.map(\.value)
        }
        let blocks = Dictionary(uniqueKeysWithValues: drawn.map { ($0.id, obstacles($0)) })
        func problems(_ c: Connection, _ line: [Point], against others: [Connection]) -> (hits: Int, crossings: Int) {
            let hits = blocks[c.id]!.filter { hitsCard(line, $0) }.count
            return (hits, others.reduce(0) { $0 + ($1.id == c.id ? 0 : crossings(line, lines[$1.id]!)) })
        }

        let bad = drawn.filter { problems($0, lines[$0.id]!, against: drawn) != (0, 0) }
        guard !bad.isEmpty else { return [:] }
        let badIds = Set(bad.map(\.id)), fans = Set(bad.map(\.fromId))
        func distance(_ c: Connection) -> Double { dist(center(frames[c.fromId]!), center(frames[c.toId]!)) }
        let pending = drawn.filter { badIds.contains($0.id) || (fans.contains($0.fromId) && $0.points == nil) }
            .map { (connection: $0, distance: distance($0)) }
            .sorted { ($0.distance, $0.connection.id) < ($1.distance, $1.connection.id) }.map(\.connection)
        let pendingIds = Set(pending.map(\.id))
        var placed = drawn.filter { !pendingIds.contains($0.id) }
        var result: [String: Bend] = [:]
        for c in pending {
            let from = frames[c.fromId]!, to = frames[c.toId]!
            let others = placed.map { (line: lines[$0.id]!, related: $0.fromId == c.fromId || $0.toId == c.toId) }
            let a = center(from), b = center(to)
            var vertices: [Point]?
            if min(abs(a.x - b.x), abs(a.y - b.y)) < aligned, let straight = ConnectionRoute.between(from, to, shape: .straight, fromLook: looks[c.fromId], toLook: looks[c.toId]),
               problems(c, straight.line, against: placed) == (0, 0) {
                vertices = []
            }
            if let vertices = vertices ?? path(from: from, to: to, around: blocks[c.id]!, others: others), vertices.count <= ConnectionPoint.maxCount {
                let mid = Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                let points = vertices.map { Point(x: $0.x - mid.x, y: $0.y - mid.y) }
                let bend = vertices.isEmpty ? Bend(shape: .straight, points: nil) : Bend(shape: .elbow, points: points)
                if let route = ConnectionRoute.between(from, to, shape: bend.shape, points: bend.points,
                                                       fromLook: looks[c.fromId], toLook: looks[c.toId]) {
                    let before = problems(c, lines[c.id]!, against: placed), after = problems(c, route.line, against: placed)
                    if (after.hits, after.crossings) <= (before.hits, before.crossings) {
                        lines[c.id] = route.line
                        if bend.shape != (c.shape ?? .straight) || bend.points != c.points { result[c.id] = bend }
                    }
                }
            }
            placed.append(c)
        }
        return result
    }

    // MARK: Search

    /// Bend points of the cheapest right-angled path between two cards (A* over the free lines between cards), leaving
    /// and arriving at the middle of a side. Nil when there is no way around.
    private static func path(from: Rect, to: Rect, around cards: [Rect], others: [(line: [Point], related: Bool)]) -> [Point]? {
        let start = center(from), goal = center(to)
        let source = from.inset(by: clearance), target = to.inset(by: clearance)
        let all = cards + [from, to]
        let (xs, xCost) = lanes(all.flatMap { [$0.x, $0.maxX] }, through: [start.x, goal.x])
        let (ys, yCost) = lanes(all.flatMap { [$0.y, $0.maxY] }, through: [start.y, goal.y])
        let nx = xs.count, ny = ys.count
        // Steps to the right of (and below) each crossing of two lanes that run over a card.
        var blockedRight = [Bool](repeating: false, count: nx * ny), blockedDown = blockedRight
        for card in cards {
            let r = card.inset(by: clearance)
            let insideX = xs.indices.filter { xs[$0] > r.x && xs[$0] < r.maxX }, insideY = ys.indices.filter { ys[$0] > r.y && ys[$0] < r.maxY }
            let stepsX = (0..<(nx - 1)).filter { xs[$0] < r.maxX && xs[$0 + 1] > r.x }, stepsY = (0..<(ny - 1)).filter { ys[$0] < r.maxY && ys[$0 + 1] > r.y }
            for y in insideY { for x in stepsX { blockedRight[y * nx + x] = true } }
            for x in insideX { for y in stepsY { blockedDown[y * nx + x] = true } }
        }
        func contains(_ r: Rect, _ p: Point) -> Bool { p.x > r.x && p.x < r.maxX && p.y > r.y && p.y < r.maxY }
        func crosses(_ a: Point, _ b: Point, _ r: Rect) -> Bool {
            min(a.x, b.x) < r.maxX && max(a.x, b.x) > r.x && min(a.y, b.y) < r.maxY && max(a.y, b.y) > r.y
        }
        let segments = others.flatMap { o in zip(o.line, o.line.dropFirst()).map { (a: $0, b: $1, related: o.related) } }
        // Arrows that touch each lane, looked up the first time the search uses it.
        var rows = [[Along]?](repeating: nil, count: ny), columns = [[Along]?](repeating: nil, count: nx)
        func onLane(horizontal: Bool, _ i: Int) -> [Along] {
            if let known = horizontal ? rows[i] : columns[i] { return known }
            let found = segments.compactMap { s in
                horizontal ? Along(s.a.x, s.a.y, s.b.x, s.b.y, lane: ys[i], related: s.related) : Along(s.a.y, s.a.x, s.b.y, s.b.x, lane: xs[i], related: s.related)
            }
            if horizontal { rows[i] = found } else { columns[i] = found }
            return found
        }

        let steps = [(1, 0), (0, 1), (-1, 0), (0, -1)]
        let startNode = ys.firstIndex(of: start.y)! * nx + xs.firstIndex(of: start.x)!
        let goalNode = ys.firstIndex(of: goal.y)! * nx + xs.firstIndex(of: goal.x)!
        // State: crossing of two lanes × direction of arrival.
        var best = [Double](repeating: .infinity, count: nx * ny * 4)
        var previous = [Int](repeating: -1, count: nx * ny * 4)
        var done = [Bool](repeating: false, count: nx * ny * 4)
        var queue = Heap()
        // Following a sibling costs half, so nothing is cheaper than half the distance left.
        func ahead(_ p: Point) -> Double { (abs(p.x - goal.x) + abs(p.y - goal.y)) / 2 }
        for d in 0..<4 { best[startNode * 4 + d] = 0; queue.push(ahead(start), startNode * 4 + d) }
        while let state = queue.pop() {
            if done[state] { continue }
            done[state] = true
            let node = state / 4, direction = state % 4, xi = node % nx, yi = node / nx
            if node == goalNode {
                var nodes: [Point] = []
                var s = state
                while s >= 0 {
                    nodes.append(Point(x: xs[(s / 4) % nx], y: ys[s / 4 / nx]))
                    s = previous[s]
                }
                nodes.reverse()
                return (1..<max(nodes.count - 1, 1)).filter { i in
                    let (a, b, c) = (nodes[i - 1], nodes[i], nodes[i + 1])
                    return !((a.x == b.x && b.x == c.x) || (a.y == b.y && b.y == c.y))
                }.map { nodes[$0] }
            }
            let p = Point(x: xs[xi], y: ys[yi])
            // Straight out of the source and straight into the target.
            let mustGoOn = contains(source, p) || contains(target, p)
            for d in 0..<4 where d == direction || (!mustGoOn && (d + 2) % 4 != direction) {
                let x = xi + steps[d].0, y = yi + steps[d].1
                guard x >= 0, x < nx, y >= 0, y < ny else { continue }
                let next = y * nx + x
                if done[next * 4 + d] { continue }
                if d % 2 == 0 ? blockedRight[min(node, next)] : blockedDown[min(node, next)] { continue }
                let q = Point(x: xs[x], y: ys[y])
                if !contains(source, p), crosses(p, q, source) { continue }
                if !contains(target, p), crosses(p, q, target) {
                    guard d % 2 == 0 ? (p.y == goal.y && (goal.x > p.x) == (d == 0)) : (p.x == goal.x && (goal.y > p.y) == (d == 1)) else { continue }
                }
                var cost = best[state] + (d % 2 == 0 ? stepCost(p.x, q.x, onLane(horizontal: true, yi)) : stepCost(p.y, q.y, onLane(horizontal: false, xi)))
                if d != direction, d % 2 == 0 ? p.y == goal.y : p.x == goal.x {
                    let end = d % 2 == 0 ? abs(goal.x - p.x) - to.w / 2 : abs(goal.y - p.y) - to.h / 2
                    if end < shortEnd { cost += shortEndCost }
                }
                if d != direction { cost += bendCost + (d % 2 == 0 ? xCost[xi] : yCost[yi]) }
                if cost < best[next * 4 + d] {
                    best[next * 4 + d] = cost
                    previous[next * 4 + d] = state
                    queue.push(cost + ahead(q), next * 4 + d)
                }
            }
        }
        return nil
    }

    /// Lines an arrow may follow along one axis, given the card borders on it: the middle of each gap (preferred) and
    /// one next to each border.
    private static func lanes(_ borders: [Double], through centers: [Double]) -> (at: [Double], cost: [Double]) {
        var lanes: [Double: Double] = [:]
        let sorted = Set(borders).sorted()
        for b in sorted { lanes[b - clearance - 4] = 8; lanes[b + clearance + 4] = 8 }
        for (a, b) in zip(sorted, sorted.dropFirst()) where b - a > 2 * clearance { lanes[(a + b) / 2] = 0 }
        for c in centers { lanes[c] = 0 }
        let at = lanes.keys.sorted()
        return (at, at.map { lanes[$0]! })
    }

    /// What a stretch of another arrow means for a lane: a stretch running along it (`low` < `high`) or the point
    /// where it crosses it.
    private struct Along {
        var low: Double
        var high: Double
        var crosses: Bool
        var related: Bool
        /// Exactly on the lane, not just next to it.
        var same: Bool

        /// `a0`, `b0` go along the lane and `a1`, `b1` across it. Nil when the stretch does not touch the lane.
        init?(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double, lane: Double, related: Bool) {
            self.related = related
            if abs(a1 - b1) < 0.01 {
                guard abs(a1 - lane) < sameLine else { return nil }
                (low, high, crosses, same) = (min(a0, b0), max(a0, b0), false, a1 == lane)
            } else {
                guard (a1 < lane) != (b1 < lane) else { return nil }
                let meet = a0 + (b0 - a0) * (lane - a1) / (b1 - a1)
                (low, high, crosses, same) = (meet, meet, true, false)
            }
        }
    }

    /// Length of a step plus what it costs to cross other arrows or to run over them. Over an arrow with the same
    /// source or target it is cheaper: they share the stretch, like branches of a tree.
    private static func stepCost(_ start: Double, _ end: Double, _ arrows: [Along]) -> Double {
        let length = abs(end - start), low = min(start, end), high = max(start, end)
        var cost = length, shared = false
        for s in arrows where s.high >= low && s.low <= high {
            if s.crosses {
                // The end counts and the start does not, so a crossing on a lane counts once.
                if s.low != start { cost += crossingCost }
                continue
            }
            let overlap = min(high, s.high) - max(low, s.low)
            if overlap <= 0 { continue }
            if s.related { shared = shared || (s.same && overlap > length / 2) } else { cost += 100 + 3 * overlap }
        }
        return shared ? cost - length / 2 : cost
    }

    private struct Heap {
        private var items: [(key: Double, state: Int)] = []

        mutating func push(_ key: Double, _ state: Int) {
            items.append((key, state))
            var i = items.count - 1
            while i > 0, items[i].key < items[(i - 1) / 2].key { items.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }

        mutating func pop() -> Int? {
            guard let first = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var i = 0
                while true {
                    var child = 2 * i + 1
                    guard child < items.count else { break }
                    if child + 1 < items.count, items[child + 1].key < items[child].key { child += 1 }
                    if items[i].key <= items[child].key { break }
                    items.swapAt(i, child)
                    i = child
                }
            }
            return first.state
        }
    }

    // MARK: Geometry

    private static func center(_ r: Rect) -> Point { Point(x: r.x + r.w / 2, y: r.y + r.h / 2) }

    private static func dist(_ a: Point, _ b: Point) -> Double { ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot() }

    /// Whether a line passes behind a card (brushing its border does not count).
    static func hitsCard(_ line: [Point], _ card: Rect) -> Bool {
        let r = card.inset(by: -2)
        return zip(line, line.dropFirst()).contains { a, b in
            var low = 0.0, high = 1.0
            for (p, d, near, far) in [(a.x, b.x - a.x, r.x, r.maxX), (a.y, b.y - a.y, r.y, r.maxY)] {
                if d == 0 {
                    if p <= near || p >= far { return false }
                } else {
                    low = max(low, min((near - p) / d, (far - p) / d))
                    high = min(high, max((near - p) / d, (far - p) / d))
                }
            }
            return low < high
        }
    }

    /// How many times two lines cross. Meeting at an end or sharing a stretch is not a crossing.
    static func crossings(_ one: [Point], _ other: [Point]) -> Int {
        func side(_ a: Point, _ b: Point, _ p: Point) -> Double { (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }
        var count = 0
        for (a, b) in zip(one, one.dropFirst()) {
            for (c, d) in zip(other, other.dropFirst()) where max(a.x, b.x) >= min(c.x, d.x) && max(c.x, d.x) >= min(a.x, b.x)
                && max(a.y, b.y) >= min(c.y, d.y) && max(c.y, d.y) >= min(a.y, b.y) {
                if side(a, b, c) * side(a, b, d) < 0, side(c, d, a) * side(c, d, b) < 0 { count += 1 }
            }
        }
        return count
    }
}
