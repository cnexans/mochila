import Foundation
import LienzoCore
import XCTest

/// tree / ls / cat / neighbors / backlinks / path / mv on a 3-level hierarchy with ref cards and wiki links.
final class NavigationTests: CLITestCase {
    struct Fixture {
        var root = "", mid = "", leaf = ""
        var hub = "", spoke = "", target = "", other = "", refCard = "", midCard = "", leafCard = ""
    }

    /// /Root (Hub → Spoke, Hub mentions [[Leaf#Target]]) › /Root/Mid (ref card → Leaf#Target) › /Root/Mid/Leaf (Target → Other).
    func buildFixture() -> Fixture {
        var f = Fixture()
        f.root = makeBoard("Root")
        let mid = ok("board", "new", "Mid", "--parent", "/Root")
        f.mid = mid["board"]?["id"]?.stringValue ?? ""
        f.midCard = mid["card"]?["id"]?.stringValue ?? ""
        let leaf = ok("board", "new", "Leaf", "--parent", "/Root/Mid")
        f.leaf = leaf["board"]?["id"]?.stringValue ?? ""
        f.leafCard = leaf["card"]?["id"]?.stringValue ?? ""
        f.target = makeNote("/Root/Mid/Leaf", "Target")
        f.other = makeNote("/Root/Mid/Leaf", "Other")
        ok("connect", f.target, f.other, "--label", "details")
        f.hub = makeNote("/Root", "Hub\nsee [[Leaf#Target]] for details")
        f.spoke = makeNote("/Root", "Spoke")
        ok("connect", f.hub, f.spoke, "--label", "relates")
        f.refCard = ok("link", "/Root/Mid", "--to", "/Root/Mid/Leaf#Target")["item"]?["id"]?.stringValue ?? ""
        return f
    }

    func test_CA10_tree_showsHierarchyCountsAndRefLeaves() {
        let f = buildFixture()
        let roots = ok("tree").array
        XCTAssertEqual(roots.count, 1)
        let root = roots[0]
        XCTAssertEqual(root["id"]?.stringValue, f.root)
        XCTAssertEqual(root["itemCount"]?.int, 3) // Hub, Spoke, Mid card
        let mid = root["children"]?.array.first
        XCTAssertEqual(mid?["path"]?.stringValue, "/Root/Mid")
        XCTAssertEqual(mid?["refs"]?.array.count, 1)
        XCTAssertEqual(mid?["refs"]?.array.first?["targetItemId"]?.stringValue, f.target)
        XCTAssertTrue(mid?["refs"]?.array.first?["targetPath"]?.stringValue?.hasPrefix("/Root/Mid/Leaf") == true)
        XCTAssertEqual(mid?["children"]?.array.first?["id"]?.stringValue, f.leaf)
        XCTAssertEqual(mid?["children"]?.array.first?["itemCount"]?.int, 2)

        let shallow = ok("tree", "/Root", "--depth", "0").array.first
        XCTAssertEqual(shallow?["children"]?.array.count, 0)
        XCTAssertEqual(shallow?["truncated"]?.boolValue, true)
        XCTAssertEqual(ok("tree", "/Root/Mid").array.first?["id"]?.stringValue, f.mid)

        let text = run(["tree", "--format", "text"]).stdoutText
        XCTAssertTrue(text.contains("└── Mid"))
        XCTAssertTrue(text.contains("↗"))
    }

    func test_CA10_lsAndCat_matchCoreQueries() {
        let f = buildFixture()
        let ls = ok("ls", "/Root")
        XCTAssertEqual(ls["board"]?["path"]?.stringValue, "/Root")
        let rows = ls["items"]?.array ?? []
        XCTAssertEqual(Set(rows.compactMap { $0["id"]?.stringValue }), [f.hub, f.spoke, f.midCard])
        let hub = rows.first { $0["id"]?.stringValue == f.hub }
        XCTAssertEqual(hub?["title"]?.stringValue, "Hub")
        XCTAssertEqual(hub?["outConnections"]?.int, 1)
        XCTAssertEqual(rows.first { $0["id"]?.stringValue == f.midCard }?["linkedBoardId"]?.stringValue, f.mid)

        let cat = ok("cat", f.target)
        XCTAssertEqual(cat["boardPath"]?.stringValue, "/Root/Mid/Leaf")
        XCTAssertEqual(cat["title"]?.stringValue, "Target")
        XCTAssertEqual(cat["deepLink"]?.stringValue, "lienzo://b/\(f.leaf)#\(f.target)")
        let neighborIds = Set(cat["neighbors"]?.array.compactMap { $0["node"]?["id"]?.stringValue } ?? [])
        XCTAssertTrue(neighborIds.isSuperset(of: [f.other, f.hub, f.refCard]), "connection, wiki and ref neighbors: \(neighborIds)")
    }

    func test_CA10_neighbors_crossBoardsByDepthAndDirection() {
        let f = buildFixture()
        let d1 = ok("neighbors", f.hub, "--dir", "out")
        let d1Ids = Set(d1.array.compactMap { $0["node"]?["id"]?.stringValue })
        XCTAssertTrue(d1Ids.isSuperset(of: [f.spoke, f.target]), "\(d1Ids)")
        XCTAssertFalse(d1Ids.contains(f.other))
        let viaWiki = d1.array.first { $0["node"]?["id"]?.stringValue == f.target }
        XCTAssertEqual(viaWiki?["via"]?.stringValue, "wiki")
        XCTAssertEqual(viaWiki?["direction"]?.stringValue, "out")
        XCTAssertEqual(viaWiki?["depth"]?.int, 1)

        let d2 = ok("neighbors", f.hub, "--dir", "out", "--depth", "2").array
        let other = d2.first { $0["node"]?["id"]?.stringValue == f.other }
        XCTAssertEqual(other?["depth"]?.int, 2)
        XCTAssertEqual(other?["via"]?.stringValue, "connection")
        XCTAssertEqual(other?["label"]?.stringValue, "details")

        let incoming = ok("neighbors", f.target, "--dir", "in").array
        let inIds = Set(incoming.compactMap { $0["node"]?["id"]?.stringValue })
        XCTAssertTrue(inIds.isSuperset(of: [f.hub, f.refCard]))
        XCTAssertFalse(inIds.contains(f.other))

        let fromBoard = ok("neighbors", "/Root/Mid", "--dir", "out").array
        XCTAssertTrue(fromBoard.contains { $0["node"]?["id"]?.stringValue == f.leaf && $0["via"]?.stringValue == "child" })
        fails(["neighbors", f.hub, "--depth", "0"], code: "invalid", exit: 2)
    }

    func test_CA10_backlinks_refsWikiChildAndConnections() {
        let f = buildFixture()
        let toTarget = ok("backlinks", f.target).array
        XCTAssertEqual(Set(toTarget.compactMap { $0["kind"]?.stringValue }), ["wiki", "ref"])
        let wiki = toTarget.first { $0["kind"]?.stringValue == "wiki" }
        XCTAssertEqual(wiki?["sourceItemId"]?.stringValue, f.hub)
        XCTAssertEqual(wiki?["sourceBoardPath"]?.stringValue, "/Root")
        XCTAssertTrue(wiki?["snippet"]?.stringValue?.contains("[[Leaf#Target]]") == true)

        let toLeaf = ok("backlinks", "/Root/Mid/Leaf").array
        XCTAssertTrue(toLeaf.contains { $0["kind"]?.stringValue == "child" && $0["sourceBoardId"]?.stringValue == f.mid })

        let toOther = ok("backlinks", f.other).array
        XCTAssertEqual(toOther.first?["kind"]?.stringValue, "connection")
        XCTAssertEqual(toOther.first?["sourceItemId"]?.stringValue, f.target)
    }

    func test_CA10_path_findsShortestRouteAcrossBoards() {
        let f = buildFixture()
        let steps = ok("path", f.spoke, f.other).array
        XCTAssertGreaterThanOrEqual(steps.count, 4)
        XCTAssertEqual(steps.first?["node"]?["id"]?.stringValue, f.spoke)
        XCTAssertNil(steps.first?["via"])
        XCTAssertEqual(steps.last?["node"]?["id"]?.stringValue, f.other)
        XCTAssertEqual(steps.last?["via"]?.stringValue, "connection")
        XCTAssertTrue(steps.contains { $0["node"]?["id"]?.stringValue == f.hub })

        let boards = ok("path", "/Root", "/Root/Mid/Leaf").array
        XCTAssertEqual(boards.first?["node"]?["id"]?.stringValue, f.root)
        XCTAssertEqual(boards.last?["node"]?["id"]?.stringValue, f.leaf)

        fails(["path", f.other, f.spoke, "--directed"], code: "not_found", exit: 3)
        let text = run(["path", f.spoke, f.other, "--format", "text"]).stdoutText
        XCTAssertTrue(text.contains("hops"))
    }

    func test_CA11_reparentCycleRejected_andMoveToRoot() {
        let f = buildFixture()
        let e = fails(["mv", "/Root", "--parent", "/Root/Mid/Leaf"], code: "cycle", exit: 6)
        XCTAssertFalse(e["message"]?.stringValue?.isEmpty ?? true)
        fails(["mv", "/Root/Mid", "--parent", "/Root/Mid"], code: "cycle", exit: 6)
        XCTAssertEqual(ok("tree").array.first?["children"]?.array.first?["id"]?.stringValue, f.mid, "nothing changed")

        let moved = ok("mv", "/Root/Mid/Leaf", "--parent", "/")
        XCTAssertEqual(moved["path"]?.stringValue, "/Leaf")
        XCTAssertEqual(ok("tree").array.count, 2)
        let back = ok("mv", "Leaf", "--parent", "/Root")
        XCTAssertEqual(back["path"]?.stringValue, "/Root/Leaf")
        XCTAssertTrue(items("/Root").contains { $0["linkedBoardId"]?.stringValue == f.leaf && $0["kind"]?.stringValue == "board" })
    }

    /// `cat` / `show` report wiki links that do not resolve (unresolved or ambiguous).
    func test_catAndShow_reportUnresolvedAndAmbiguousWikiLinks() throws {
        let a = makeBoard("A")
        makeBoard("Plan", parent: a)
        let b = makeBoard("B")
        makeBoard("Plan", parent: b)
        makeBoard("Home")
        let n = makeNote("Home", "Ver [[Plan]] y [[Nada]]")

        let cat = ok("cat", n)
        let issues = try XCTUnwrap(cat["wikiIssues"]?.array)
        XCTAssertEqual(issues.compactMap { $0["problem"]?.stringValue }, ["ambiguous", "unresolved"])
        XCTAssertEqual(issues.first?["candidates"]?.array.count, 2)
        let catText = run(["cat", n, "--format", "text"]).stdoutText
        XCTAssertTrue(catText.contains("⚠ wiki link [[Plan]] ambiguous: /A/Plan"), catText)

        let show = ok("show", "Home")
        XCTAssertEqual(show["wikiIssues"]?[n]?.array.count, 2)
        let md = run(["show", "Home", "--format", "md"]).stdoutText
        XCTAssertTrue(md.contains("⚠ wiki link [[Nada]] unresolved"), md)
        XCTAssertNil(ok("show", "A")["wikiIssues"], "boards without issues omit the key")
    }
}
