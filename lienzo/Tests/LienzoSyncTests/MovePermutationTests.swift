import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// PRD «Board move» (RFC «Lienzo moves across grants»): the parts of a board move (child, old parent, new parent) are
/// separate revisions with `group` null (accepted exception, REVIEW.md), so a receiver may get them in any order and
/// across rounds. For all four visibility rows («Both», «Source only», «Destination only» and «Neither»: the child has
/// its own grant and moves between two hidden parents), every permutation, delivered in one round or split by an
/// interruption at every point, keeps the receiver's tree consistent (no board with two ownership cards, no card for a
/// board placed elsewhere once the parts are in) and ends in the same tree, with no title, ID or path of a hidden
/// parent. Kotlin twin: `MovePermutationTest`.
final class MovePermutationTests: XCTestCase {
    let author = WireUUID("22222222-2222-4222-8222-222222222222")!

    enum Row: String, CaseIterable {
        case both, sourceOnly, destinationOnly, neither

        /// Boards of A the receiver must never learn about: the hidden destination, and the source in «Neither».
        var hidden: [String] { self == .neither ? ["P", "H"] : ["H"] }
    }

    /// A (sender) and B (receiver) after a first sync of A's visible boards, and the parts of A's move of C.
    struct World {
        let a: Replica, b: Replica
        let ids: [String: WireUUID] // title -> logical ID on A
        let parts: [SyncExportedRevision]
    }

    func make(_ row: Row) throws -> World {
        let a = try Replica(), b = try Replica()
        var scope: Set<WireUUID> = []
        a.adapter.scope = { scope }
        // B's grant with A covers the same boards (a board move keeps its ownership card's ID across boards).
        b.adapter.pairScope = { _ in scope }
        let boards = try a.store.write(actor: Actor.user) { w -> [String: String] in
            var out: [String: String] = [:]
            for t in ["P", "Q", "H"] {
                out[t] = try w.createBoard(title: t).board.id
                _ = try w.addNote(to: out[t]!, text: "en \(t)")
            }
            out["C"] = try w.createBoard(title: "C", parentId: out[row == .destinationOnly ? "H" : "P"]!).board.id
            _ = try w.addNote(to: out["C"]!, text: "en C")
            return out
        }.value
        var ids: [String: WireUUID] = [:]
        for (t, local) in boards { ids[t] = try a.adapter.ids.logicalOrCreate(.board, local) }
        func docs(_ titles: [String]) -> Set<WireUUID> { Set(titles.map { ids[$0]! }) }
        let (before, after, destination): ([String], [String], String) = switch row {
        case .both: (["P", "Q", "C"], ["P", "Q", "C"], "Q")
        case .sourceOnly: (["P", "C"], ["P"], "H")
        case .destinationOnly: (["Q"], ["Q", "C"], "Q")
        case .neither: (["C"], ["C"], "H")
        }
        scope = docs(before)
        _ = try a.adapter.changes(since: 0) // records the scope
        var heads: [WireUUID: WireUUID] = [:]
        func export(_ doc: WireUUID) throws -> SyncExportedRevision {
            let r = try a.adapter.export(doc: doc, rev: .random(), parents: heads[doc].map { [$0] } ?? [], author: author,
                                         visibility: SyncVisibility(documents: [doc]))
            heads[doc] = r.manifest.rev
            return r
        }
        // First sync, parents first.
        for t in ["P", "Q", "C"] where before.contains(t) {
            XCTAssertEqual(try b.apply(try export(ids[t]!), from: a.adapter), .applied)
        }
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(boards["C"]!, toParent: boards[destination]!) }
        scope = docs(after)
        _ = try a.adapter.changes(since: 0) // the grant scope changed: C leaves it (source only) or enters it
        let changed: [String] = switch row {
        case .both: ["C", "P", "Q"]
        case .sourceOnly: ["C", "P"]
        case .destinationOnly: ["C", "Q"]
        case .neither: ["C"]
        }
        let parts = try changed.map { try export(ids[$0]!) }
        if row == .sourceOnly { XCTAssertEqual(parts[0].manifest.kind, .exit) }
        return World(a: a, b: b, ids: ids, parts: parts)
    }

    /// Live board cards on B by owner board title -> target local IDs.
    func cards(_ b: Replica) throws -> [(owner: Board, target: String)] {
        var out: [(Board, String)] = []
        for board in try b.store.boards() {
            for i in try b.store.items(in: board.id) where i.kind == .board {
                if let t = i.content.linkedBoardId { out.append((board, t)) }
            }
        }
        return out
    }

    func check(_ w: World, _ row: Row, final: Bool, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let b = w.b
        XCTAssertEqual(try b.store.integrityCheck(), "ok", label, file: file, line: line)
        let live = try b.store.boards()
        let byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        let owned = try cards(b)
        // Single ownership: no board has two live ownership cards.
        let counts = Dictionary(grouping: owned, by: \.target).mapValues(\.count)
        XCTAssertTrue(counts.values.allSatisfy { $0 <= 1 }, "\(label): two cards for one board \(counts)", file: file, line: line)
        // No hidden parent: neither its title nor its logical or local ID nor a path through it.
        for t in row.hidden {
            XCTAssertFalse(live.contains { $0.title == t }, "\(label): \(t) on B", file: file, line: line)
            let hidden = [w.ids[t]!.string, try XCTUnwrap(w.a.adapter.ids.local(.board, w.ids[t]!))]
            for board in live {
                XCTAssertFalse(hidden.contains(board.parentId ?? ""), "\(label): \(t) as a parent", file: file, line: line)
                for i in try b.store.items(in: board.id) {
                    let text = [i.content.text, i.content.linkedBoardId, i.content.title].compactMap { $0 }.joined(separator: " ")
                    for h in hidden { XCTAssertFalse(text.contains(h), "\(label): \(h) in \(board.title)", file: file, line: line) }
                }
            }
            XCTAssertNil(try b.adapter.ids.local(.board, w.ids[t]!), "\(label): \(t) was mapped on B", file: file, line: line)
        }
        guard final else { return }
        // No orphan card: every ownership card names a live board placed under the card's board.
        for (owner, target) in owned {
            XCTAssertEqual(byID[target]?.parentId, owner.id, "\(label): card in \(owner.title) for a board placed elsewhere",
                           file: file, line: line)
        }
        func local(_ t: String) throws -> String? { try b.adapter.ids.local(.board, w.ids[t]!) }
        let c = try XCTUnwrap(try local("C"), label, file: file, line: line)
        XCTAssertNotNil(byID[c], "\(label): C is live", file: file, line: line)
        XCTAssertTrue(try b.store.items(in: c).contains { $0.content.text == "en C" }, label, file: file, line: line)
        switch row {
        case .both, .destinationOnly:
            XCTAssertEqual(byID[c]?.parentId, try local("Q"), "\(label): C under Q", file: file, line: line)
            XCTAssertEqual(owned.filter { $0.target == c }.map(\.owner.title), ["Q"], label, file: file, line: line)
        case .sourceOnly, .neither:
            XCTAssertNil(byID[c]?.parentId, "\(label): C detached to the root", file: file, line: line)
            XCTAssertEqual(owned.filter { $0.target == c }.count, 0, label, file: file, line: line)
        }
        if row == .both || row == .sourceOnly {
            let p = try XCTUnwrap(try local("P"), label, file: file, line: line)
            XCTAssertEqual(try b.store.items(in: p).filter { $0.kind == .board }.count, 0, "\(label): P lost its card", file: file, line: line)
        }
    }

    static func permutations<T>(_ xs: [T]) -> [[T]] {
        guard xs.count > 1 else { return [xs] }
        return xs.indices.flatMap { i -> [[T]] in
            var rest = xs
            let x = rest.remove(at: i)
            return permutations(rest).map { [x] + $0 }
        }
    }

    func testEveryOrderAndInterruptionConverges() throws {
        for row in Row.allCases {
            let n = try make(row).parts.count
            for order in Self.permutations(Array(0..<n)) {
                for split in 0..<n { // 0: one round; k: the round is interrupted after k parts, the rest arrive later
                    let w = try make(row)
                    let label = "\(row.rawValue) order \(order) split \(split)"
                    // The sender's records never name a hidden parent either.
                    for part in w.parts {
                        let blobs = [part.manifestBytes] + Array(part.records.values)
                        for t in row.hidden {
                            let hidden = [w.ids[t]!.string, try XCTUnwrap(w.a.adapter.ids.local(.board, w.ids[t]!))]
                            XCTAssertFalse(blobs.contains { b in hidden.contains { String(decoding: b, as: UTF8.self).contains($0) } }, label)
                        }
                    }
                    for (k, i) in order.enumerated() {
                        if split > 0, k == split { try check(w, row, final: false, label + " interrupted") }
                        XCTAssertEqual(try w.b.apply(w.parts[i], from: w.a.adapter), .applied, label)
                    }
                    try check(w, row, final: true, label)
                    // A replay of every part (a retry after the interruption) changes nothing.
                    let g = try w.b.store.syncGeneration()
                    for part in w.parts { XCTAssertEqual(try w.b.apply(part, from: w.a.adapter), .applied, label) }
                    try check(w, row, final: true, label + " replayed")
                    XCTAssertEqual(try w.b.store.syncGeneration(), g, label)
                }
            }
        }
    }
}
