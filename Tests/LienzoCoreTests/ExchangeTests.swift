import XCTest
@testable import LienzoCore

final class ExchangeTests: LienzoTestCase {
    func testMarkdownRenderIncludesIdsAndStructure() throws {
        let b = try makeBoard("Proyecto")
        let child = try makeBoard("Detalle", parent: b.id)
        let col = try store.write(actor: user) { try $0.addColumn(to: b.id, title: "Pendiente", placement: .at(x: 0, y: 0)) }.value
        let a = try store.write(actor: user) { try $0.addNote(to: b.id, text: "Tarea A\nmás detalle", columnId: col.id) }.value
        let n = try note(b.id, "Idea suelta", at: (600, 0), color: .yellow)
        try store.write(actor: user) { try $0.connect(from: n.id, to: a.id, label: "bloquea") }
        _ = try note(child.id, "Contenido hijo")
        let md = try store.renderMarkdown(boardId: b.id)
        XCTAssertTrue(md.hasPrefix("# Proyecto"))
        XCTAssertTrue(md.contains("`\(b.id)`"))
        XCTAssertTrue(md.contains("## Column: Pendiente `\(col.id)`"))
        XCTAssertTrue(md.contains("**Tarea A** `\(a.id)`"))
        XCTAssertTrue(md.contains("  > más detalle"))
        XCTAssertTrue(md.contains("(yellow)"))
        XCTAssertTrue(md.contains("\"bloquea\""))
        XCTAssertTrue(md.contains("▸ sub-board · 1 cards · /Proyecto/Detalle"))
        XCTAssertFalse(md.contains("Contenido hijo"))
        let deep = try store.renderMarkdown(boardId: b.id, depth: 1)
        XCTAssertTrue(deep.contains("## Detalle"))
        XCTAssertTrue(deep.contains("Contenido hijo"))
    }

    func testArchiveRoundTripRemapsIds() throws {
        let src = try makeBoard("Source")
        let sub = try makeBoard("Sub", parent: src.id)
        let outside = try makeBoard("Outside")
        let png = pngData(width: 30, height: 60)
        let asset = try store.importAsset(data: png, originalName: "tall.png")
        let ids = try store.write(actor: user) { w -> [String] in
            let col = try w.addColumn(to: src.id, title: "Col")
            let inCol = try w.addNote(to: src.id, text: "in column", columnId: col.id)
            let img = try w.addImage(to: src.id, assetId: asset.id)
            let a = try w.addNote(to: src.id, text: "A [[Sub]]")
            try w.connect(from: a.id, to: img.id, label: "see")
            let subNote = try w.addNote(to: sub.id, text: "deep")
            let internalRef = try w.addRef(to: src.id, targetBoardId: sub.id, targetItemId: subNote.id)
            let externalRef = try w.addRef(to: src.id, targetBoardId: outside.id)
            return [col.id, inCol.id, img.id, a.id, subNote.id, internalRef.id, externalRef.id]
        }.value
        let data = try store.export(boardId: src.id, format: .lienzo, withChildren: true)
        let archive = try LienzoArchive.decode(data)
        XCTAssertEqual(archive.root, src.id)
        XCTAssertEqual(archive.boards.count, 2)
        XCTAssertEqual(archive.assets.count, 1)
        XCTAssertNotNil(archive.assets[0].data)
        XCTAssertNil(archive.boards.first { $0.id == src.id }?.parentId)

        // Import into a fresh library.
        let otherHome = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: otherHome) }
        let other = try LienzoStore(home: otherHome)
        other.postsNotifications = false
        let dest = try other.write(actor: user) { try $0.createBoard(title: "Destino") }.value.board
        let result = try other.write(actor: agent) { try $0.importArchive(archive, parentId: dest.id, linkFrom: dest.id) }.value
        XCTAssertNotEqual(result.rootBoardId, src.id)
        XCTAssertEqual(result.boardCount, 2)
        XCTAssertEqual(result.assetCount, 1)
        XCTAssertEqual(result.connectionCount, 1)
        for old in ids { XCTAssertNotEqual(result.idMap[old], old) }
        let newRoot = try XCTUnwrap(other.board(result.rootBoardId))
        XCTAssertEqual(newRoot.parentId, dest.id)
        XCTAssertEqual(try other.path(of: newRoot.id), "/Destino/Source")
        // Asset copied with the same sha id.
        XCTAssertNotNil(try other.asset(asset.id))
        XCTAssertEqual(try other.assetData(asset.id), png)
        // Column membership, refs and connections remapped.
        let newInCol = try XCTUnwrap(other.item(result.idMap[ids[1]]!))
        XCTAssertEqual(newInCol.parentItemId, result.idMap[ids[0]])
        let newRef = try XCTUnwrap(other.item(result.idMap[ids[5]]!))
        XCTAssertEqual(newRef.content.linkedItemId, result.idMap[ids[4]])
        XCTAssertEqual(newRef.content.linkedBoardId, result.idMap[sub.id])
        let conns = try other.connections(in: newRoot.id)
        XCTAssertEqual(conns.first?.fromId, result.idMap[ids[3]])
        // External ref became a note because the target does not exist in this library.
        let ext = try XCTUnwrap(other.item(result.idMap[ids[6]]!))
        XCTAssertEqual(ext.kind, .note)
        XCTAssertEqual(ext.content.text, "↗ Outside")
        // Board card for the imported sub-board exists in the imported root; wiki link re-resolves.
        let subId = result.idMap[sub.id]!
        XCTAssertTrue(try other.items(in: newRoot.id).contains { $0.kind == .board && $0.content.linkedBoardId == subId })
        let newA = result.idMap[ids[3]]!
        XCTAssertEqual(try other.outgoingLinks(fromItem: newA).filter { $0.kind == .wiki }.first?.targetBoardId, subId)
        // Card in parent + ref card on linkFrom board.
        XCTAssertNotNil(result.rootCardId)
        let refCard = try XCTUnwrap(other.item(result.refCardId!))
        XCTAssertEqual(refCard.kind, .ref)
        XCTAssertEqual(refCard.content.linkedBoardId, newRoot.id)
        // Importing twice creates independent copies.
        let again = try other.write(actor: user) { try $0.importArchive(archive, parentId: nil) }.value
        XCTAssertNotEqual(again.rootBoardId, result.rootBoardId)
        XCTAssertEqual(try other.integrityCheck(), "ok")
    }

    func testJSONExportHasNoAssetData() throws {
        let b = try makeBoard("B")
        let asset = try store.importAsset(data: pngData(width: 10, height: 10), originalName: "x.png")
        try store.write(actor: user) { try $0.addImage(to: b.id, assetId: asset.id) }
        let json = try store.export(boardId: b.id, format: .json)
        let archive = try LienzoArchive.decode(json)
        XCTAssertEqual(archive.assets.count, 1)
        XCTAssertNil(archive.assets[0].data)
        let md = String(decoding: try store.export(boardId: b.id, format: .md), as: UTF8.self)
        XCTAssertTrue(md.contains("image 10×10"))
        assertLienzoError(.invalid) { _ = try LienzoArchive.decode(Data("{\"format\":\"other\"}".utf8)) }
    }

    func testMarkdownOutlineParsing() {
        let md = """
        Intro paragraph

        # Plan
        ## Goals
        - Grow
          - Users
          - Revenue
        - [ ] Hire
        Some detail for hire
        ## Risks
        1. Churn
        ```
        - not a bullet
        ```
        """
        let forest = MarkdownOutline.parse(md)
        XCTAssertEqual(forest.map(\.text), ["Intro paragraph", "Plan"])
        let plan = forest[1]
        XCTAssertEqual(plan.children.map(\.text), ["Goals", "Risks"])
        XCTAssertEqual(plan.children[0].children.map(\.text), ["Grow", "- [ ] Hire"])
        XCTAssertEqual(plan.children[0].children[0].children.map(\.text), ["Users", "Revenue"])
        XCTAssertEqual(plan.children[0].children[1].body, ["Some detail for hire"])
        XCTAssertEqual(plan.children[1].children.map(\.text), ["Churn"])
        XCTAssertTrue(plan.children[1].children[0].body.contains("- not a bullet"))
        XCTAssertEqual(MarkdownOutline.title(of: md), "Plan")
        let sections = MarkdownOutline.sections(md)
        XCTAssertEqual(sections.first, "Intro paragraph")
        XCTAssertTrue(sections.contains { $0.hasPrefix("## Goals") && $0.contains("Revenue") })
    }

    func testImportMarkdownMindmapAndNotes() throws {
        let md = "# Estrategia\n## Producto\n- Calidad\n- Velocidad\n## Mercado\n- España\n"
        let r = try store.write(actor: agent, intent: "import") { try $0.importMarkdown(md, boardId: nil, mode: .mindmap) }
        let result = r.value
        XCTAssertTrue(result.createdBoard)
        XCTAssertEqual(try store.board(result.boardId)?.title, "Estrategia")
        XCTAssertEqual(result.itemIds.count, 6)
        XCTAssertEqual(result.connectionIds.count, 5)
        let items = try store.items(in: result.boardId)
        let frames = Array(Geometry.frames(of: items).values)
        for i in 0..<frames.count { for j in (i + 1)..<frames.count { XCTAssertFalse(frames[i].intersects(frames[j])) } }
        let root = items.first { $0.content.text == "Estrategia" }!
        XCTAssertEqual(root.color, .yellow)
        XCTAssertTrue(items.filter { $0.id != root.id }.allSatisfy { $0.x > root.x })
        XCTAssertEqual(r.changeCount, 1 + 6 + 5, "each card created in place (no extra moves)")

        let b = try makeBoard("Notas")
        _ = try note(b.id, "existing", at: (0, 0))
        let notes = try store.write(actor: user) {
            try $0.importMarkdown("intro\n\n# A\ntext a\n# B\ntext b", boardId: b.id, mode: .notes)
        }.value
        XCTAssertFalse(notes.createdBoard)
        XCTAssertEqual(notes.itemIds.count, 3)
        XCTAssertTrue(try notes.itemIds.allSatisfy { try store.requireItem($0).y > 0 }, "placed below existing content")
        assertLienzoError(.invalid) { try self.store.write(actor: self.user) { try $0.importMarkdown("   ", boardId: b.id, mode: .notes) } }
    }
}
