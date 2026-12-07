import XCTest
@testable import LienzoCore

final class GraphTests: LienzoTestCase {
    var root: Board!, roadmap: Board!, research: Board!
    var idea: Item!, risk: Item!, wiki: Item!, ref: Item!, target: Item!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = try makeBoard("Home")
        roadmap = try makeBoard("Roadmap", parent: root.id)
        research = try makeBoard("Research")
        target = try note(research.id, "Paper summary")
        idea = try note(roadmap.id, "Idea", at: (0, 0))
        risk = try note(roadmap.id, "Risk", at: (400, 0))
        try store.write(actor: user) { try $0.connect(from: self.idea.id, to: self.risk.id, label: "threatens") }
        wiki = try note(root.id, "See [[Research#Paper summary]] and [[Roadmap]] and [[Nope]]")
        ref = try store.write(actor: user) { try $0.addRef(to: self.roadmap.id, targetBoardId: self.research.id) }.value
    }

    func testWikiLinkParsing() {
        let links = MarkdownText.wikiLinks(in: "a [[Board]] b [[Other#Card|alias]] [[ ]] [[x\ny]] [[unterminated [[Z]]")
        XCTAssertEqual(links.map(\.board), ["Board", "Other", "Z"])
        XCTAssertEqual(links[1].card, "Card")
        XCTAssertEqual(links[1].alias, "alias")
        XCTAssertNil(links[0].card)
        let deep = MarkdownText.deepLinks(in: "go lienzo://b/abcdefghij#kmnpqrstuv now")
        XCTAssertEqual(deep.first?.boardId, "abcdefghij")
        XCTAssertEqual(deep.first?.itemId, "kmnpqrstuv")
        XCTAssertEqual(MarkdownText.firstLineTitle("\n\n- [ ] **Buy** [milk](http://x) `now`"), "Buy milk now")
    }

    func testWikiLinksIndexedAndMaintained() throws {
        let out = try store.outgoingLinks(fromItem: wiki.id).filter { $0.kind == .wiki }
        XCTAssertEqual(Set(out.map { $0.targetItemId ?? $0.targetBoardId }), [target.id, roadmap.id])
        // Renaming the target board rewrites the link, so it keeps resolving.
        try store.write(actor: user) { try $0.renameBoard(self.roadmap.id, title: "Plan") }
        XCTAssertEqual(try store.requireItem(wiki.id).content.text, "See [[Research#Paper summary]] and [[Plan]] and [[Nope]]")
        XCTAssertEqual(Set(try store.outgoingLinks(fromItem: wiki.id).filter { $0.kind == .wiki }.map(\.targetBoardId)),
                       [research.id, roadmap.id])
        // A new board matching a dangling link gets linked.
        let nope = try makeBoard("Nope")
        XCTAssertTrue(try store.outgoingLinks(fromItem: wiki.id).contains { $0.targetBoardId == nope.id })
        // Retitling the target card rewrites the card link too.
        try store.write(actor: user) { try $0.editItem(self.target.id, ItemPatch(text: "Renamed")) }
        XCTAssertTrue(try store.outgoingLinks(fromItem: wiki.id).contains { $0.targetItemId == self.target.id })
        XCTAssertTrue(try store.requireItem(wiki.id).content.text?.contains("[[Research#Renamed]]") ?? false)
        // A link deleted from the note text is gone from the index.
        try store.write(actor: user) { try $0.editItem(self.wiki.id, ItemPatch(text: "See [[Nope]]")) }
        XCTAssertFalse(try store.outgoingLinks(fromItem: wiki.id).contains { $0.targetItemId == self.target.id })
        // Editing the note text re-indexes.
        try store.write(actor: user) { try $0.editItem(self.wiki.id, ItemPatch(text: "only lienzo://b/\(self.research.id)")) }
        let after = try store.outgoingLinks(fromItem: wiki.id)
        XCTAssertEqual(after.map(\.targetBoardId), [research.id])
    }

    func testTree() throws {
        let tree = try store.tree()
        XCTAssertEqual(tree.map(\.title), ["Home", "Research"])
        let home = tree[0]
        XCTAssertEqual(home.children.map(\.title), ["Roadmap"])
        XCTAssertEqual(home.itemCount, 2) // board card + wiki note
        let roadmapNode = home.children[0]
        XCTAssertEqual(roadmapNode.refs.map(\.targetBoardId), [research.id])
        XCTAssertEqual(roadmapNode.refs.first?.targetPath, "/Research")
        let shallow = try store.tree(from: root.id, depth: 0)
        XCTAssertEqual(shallow.count, 1)
        XCTAssertTrue(shallow[0].children.isEmpty)
        XCTAssertTrue(shallow[0].truncated)
    }

    func testList() throws {
        let col = try store.write(actor: user) { try $0.addColumn(to: self.roadmap.id, title: "Col", placement: .at(x: 0, y: 500)) }.value
        try store.write(actor: user) { try $0.moveItems([self.risk.id], to: .intoColumn(columnId: col.id, index: nil)) }
        let ls = try store.list(board: roadmap.id)
        XCTAssertEqual(ls.count, 4)
        let ideaRow = try XCTUnwrap(ls.first { $0.id == idea.id })
        XCTAssertEqual(ideaRow.outConnections, 1)
        let riskRow = try XCTUnwrap(ls.first { $0.id == risk.id })
        XCTAssertEqual(riskRow.inConnections, 1)
        XCTAssertEqual(riskRow.columnId, col.id)
        XCTAssertEqual(riskRow.columnTitle, "Col")
        XCTAssertEqual(ls.first { $0.id == col.id }?.children, [risk.id])
        // Column children follow their column in the listing.
        let colIndex = ls.firstIndex { $0.id == col.id }!
        XCTAssertEqual(ls[colIndex + 1].id, risk.id)
        XCTAssertEqual(ls.first { $0.id == ref.id }?.title, "Research")
    }

    func testDetail() throws {
        let d = try store.detail(of: idea.id)
        XCTAssertEqual(d.boardPath, "/Home/Roadmap")
        XCTAssertEqual(d.title, "Idea")
        XCTAssertEqual(d.deepLink, "lienzo://b/\(roadmap.id)#\(idea.id)")
        XCTAssertEqual(d.neighbors.map(\.node.id), [risk.id])
        XCTAssertEqual(d.neighbors.first?.label, "threatens")
        XCTAssertEqual(d.neighbors.first?.direction, .out)
    }

    func testNeighborsCrossBoards() throws {
        let hits1 = try store.neighbors(of: .board(roadmap), depth: 1, direction: .out)
        XCTAssertEqual(Set(hits1.map(\.node.id)), [idea.id, risk.id, ref.id])
        let hits2 = try store.neighbors(of: .item(ref), depth: 2, direction: .out)
        XCTAssertEqual(hits2.first?.node.id, research.id)
        XCTAssertEqual(hits2.first?.via, .ref)
        XCTAssertTrue(hits2.contains { $0.node.id == target.id && $0.depth == 2 }, "entering a board yields its items")
        let incoming = try store.neighbors(of: .board(research), depth: 1, direction: .in)
        XCTAssertEqual(incoming.map(\.node.id), [ref.id])
        let incomingToCard = try store.neighbors(of: .item(target), depth: 1, direction: .in)
        XCTAssertEqual(Set(incomingToCard.map(\.node.id)), [wiki.id, research.id])
        let both = try store.neighbors(of: .item(risk), depth: 1, direction: .both)
        XCTAssertEqual(Set(both.map(\.node.id)), [idea.id, roadmap.id])
    }

    func testBacklinks() throws {
        let toResearch = try store.backlinks(to: .board(research))
        XCTAssertEqual(Set(toResearch.map(\.kind)), [.ref])
        XCTAssertEqual(toResearch.first?.sourceBoardPath, "/Home/Roadmap")
        let toRoadmap = try store.backlinks(to: .board(roadmap))
        XCTAssertEqual(Set(toRoadmap.map(\.kind)), [.child, .wiki])
        XCTAssertTrue(toRoadmap.contains { $0.snippet?.contains("[[Roadmap]]") == true })
        let toTarget = try store.backlinks(to: .item(target))
        XCTAssertEqual(toTarget.map(\.kind), [.wiki])
        let toRisk = try store.backlinks(to: .item(risk))
        XCTAssertEqual(toRisk.map(\.kind), [.connection])
        XCTAssertEqual(toRisk.first?.snippet, "threatens")
        let info = try store.boardInfo(research.id)
        XCTAssertEqual(Set(info.backlinks.map(\.kind)), [.ref, .wiki])
        let homeInfo = try store.boardInfo(root.id)
        XCTAssertEqual(homeInfo.children.map(\.id), [roadmap.id])
        XCTAssertEqual(Set(homeInfo.linksTo.map(\.id)), [target.id, roadmap.id])
    }

    func testShortestPath() throws {
        let p = try store.shortestPath(from: .item(idea), to: .item(target))
        XCTAssertEqual(p.first?.node.id, idea.id)
        XCTAssertEqual(p.last?.node.id, target.id)
        XCTAssertNil(p.first?.via)
        // idea <-contains- roadmap <-wiki- note -wiki-> target
        XCTAssertEqual(p.map(\.node.id), [idea.id, roadmap.id, wiki.id, target.id])
        XCTAssertEqual(p.map(\.via), [nil, .contains, .wiki, .wiki])
        XCTAssertEqual(p.map(\.direction), [nil, .in, .in, .out])
        let isolated = try makeBoard("Island")
        assertLienzoError(.notFound) { _ = try self.store.shortestPath(from: .item(self.idea), to: .board(isolated)) }
        let directed = try store.shortestPath(from: .item(idea), to: .item(risk), directed: true)
        XCTAssertEqual(directed.map(\.node.id), [idea.id, risk.id])
        XCTAssertEqual(directed.last?.via, .connection)
    }
}
