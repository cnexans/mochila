import XCTest
import Foundation
@testable import LienzoCore

/// Regressions of the stage 1 review: wiki links follow renames, Spanish placeholders, the read-only
/// hint, stored positions of column cards, image-only asset imports and the order of imported archives.
final class ReviewRound1CoreTests: LienzoTestCase {
    private func text(_ id: String) throws -> String? { try store.requireItem(id).content.text }

    private func wikiTargets(_ itemId: String) throws -> [String] {
        try store.outgoingLinks(fromItem: itemId).filter { $0.kind == .wiki }.map(\.targetBoardId)
    }

    // MARK: Wiki links follow renames

    func testRenamingABoardRewritesWikiLinksInTheSameBatchAndUndoRestoresThem() throws {
        let home = try makeBoard("Inicio")
        let roadmap = try makeBoard("Roadmap")
        let other = try makeBoard("Otro")
        let linking = try note(home.id, "Ver [[Roadmap]], [[Roadmap|el plan]] y [[Otro]]")
        let byId = try note(home.id, "Por id [[\(roadmap.id)]]")

        let rename = try store.write(actor: user) { try $0.renameBoard(roadmap.id, title: "Hoja de ruta") }
        XCTAssertEqual(try text(linking.id), "Ver [[Hoja de ruta]], [[Hoja de ruta|el plan]] y [[Otro]]")
        XCTAssertEqual(try text(byId.id), "Por id [[\(roadmap.id)]]", "links by id still resolve: untouched")
        XCTAssertEqual(Set(try wikiTargets(linking.id)), [roadmap.id, other.id])
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(linking.id)).isEmpty)

        // One batch: one undo restores the title and the note.
        let batch = try XCTUnwrap(rename.batch)
        let report = try store.write(actor: user) { try $0.undoBatch(batch.id) }.value
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertEqual(try store.requireBoard(roadmap.id).title, "Roadmap")
        XCTAssertEqual(try text(linking.id), "Ver [[Roadmap]], [[Roadmap|el plan]] y [[Otro]]")
    }

    func testPathLinksFollowRenamedAncestorsAndReadOnlyNotesFollowToo() throws {
        let product = try makeBoard("Producto")
        let roadmap = try makeBoard("Roadmap", parent: product.id)
        let archive = try makeBoard("Archivo")
        let pathNote = try note(archive.id, "Ver [[/Producto/Roadmap]]")
        try store.write(actor: user) { try $0.setPermission(archive.id, .readonly) }

        try store.write(actor: agent) { try $0.renameBoard(product.id, title: "Plataforma") }
        XCTAssertEqual(try text(pathNote.id), "Ver [[/Plataforma/Roadmap]]")
        XCTAssertEqual(try wikiTargets(pathNote.id), [roadmap.id])
    }

    func testRetitlingACardRewritesCardLinksAndAmbiguousTitlesFallBackToIdsWithAlias() throws {
        let home = try makeBoard("Inicio")
        let plan = try makeBoard("Plan")
        let card = try note(plan.id, "Hitos\nQ1 y Q2")
        let link = try note(home.id, "Detalle en [[Plan#Hitos]]")

        try store.write(actor: user) { _ = try $0.editItem(card.id, ItemPatch(text: "Metas\nQ1 y Q2")) }
        XCTAssertEqual(try text(link.id), "Detalle en [[Plan#Metas]]")
        XCTAssertEqual(try store.outgoingLinks(fromItem: link.id).first { $0.kind == .wiki }?.targetItemId, card.id)

        // A title shared with another root board still resolves to the link's previous target.
        _ = try makeBoard("Duplicado")
        try store.write(actor: user) { try $0.renameBoard(plan.id, title: "Duplicado") }
        XCTAssertEqual(try text(link.id), "Detalle en [[Duplicado#Metas]]")
        XCTAssertEqual(try wikiTargets(link.id), [plan.id])

        // A title that cannot be written inside `[[…]]` falls back to the id, with the title as alias.
        try store.write(actor: user) { try $0.renameBoard(plan.id, title: "Plan]]B") }
        let rewritten = try XCTUnwrap(try text(link.id))
        XCTAssertTrue(rewritten.hasPrefix("Detalle en [[\(plan.id)#Metas"), rewritten)
        XCTAssertEqual(try wikiTargets(link.id), [plan.id])
        XCTAssertEqual(try store.outgoingLinks(fromItem: link.id).first { $0.kind == .wiki }?.targetItemId, card.id)
    }

    func testEditingTheLinkingNoteItselfIsNotRewritten() throws {
        let roadmap = try makeBoard("Roadmap")
        let n = try note(roadmap.id, "Yo [[Roadmap]]")
        // Changing a card's own text never rewrites that text behind the writer's back.
        try store.write(actor: user) { _ = try $0.editItem(n.id, ItemPatch(text: "Ahora [[Roadmap]] y más")) }
        XCTAssertEqual(try text(n.id), "Ahora [[Roadmap]] y más")
    }

    // MARK: Spanish placeholders and hints

    func testPlaceholdersAreSpanish() throws {
        XCTAssertEqual(Writer.sanitizeTitle(" \n\t "), "Sin título")
        var archive = try store.exportArchive(boardId: try makeBoard("Origen").id)
        archive.boards[0].title = "  "
        let imported = try store.write(actor: user) { try $0.importArchive(archive, parentId: nil) }.value
        XCTAssertEqual(try store.requireBoard(imported.rootBoardId).title, "Sin título")
        let home = try makeBoard("Inicio")
        let empty = try store.write(actor: user) {
            try $0.addItem(to: home.id, NewItem(kind: .note, content: ItemContent(text: "")))
        }.value
        XCTAssertEqual(try store.displayTitle(of: empty), "Nota sin título")
        // Untitled columns only come from crafted archives: the fallback is read from the value.
        var column = empty
        column.kind = .column
        column.content = ItemContent()
        XCTAssertEqual(try store.displayTitle(of: column), "Columna")
    }

    func testReadOnlyErrorPointsAtTheSpanishPermissionsMenu() throws {
        let board = try makeBoard("Privado")
        try store.write(actor: user) { try $0.setPermission(board.id, .readonly) }
        do {
            _ = try note(board.id, "hola", actor: agent)
            XCTFail("expected readonly")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .readonly)
            XCTAssertTrue(e.hint?.contains("Actividad ▸ Permisos") ?? false, e.hint ?? "no hint")
        }
    }

    // MARK: Column cards keep stored positions in step

    func testCardsInAColumnFollowItWhenItMovesWithoutBreakingUndoOfTheirBatch() throws {
        let board = try makeBoard("Columnas")
        let column = try store.write(actor: user) { try $0.addColumn(to: board.id, title: "Hacer", placement: .at(x: 0, y: 0)) }.value
        let added = try store.write(actor: agent) { w -> [Item] in
            [try w.addItem(to: board.id, NewItem(kind: .note, content: ItemContent(text: "uno"), columnId: column.id)),
             try w.addItem(to: board.id, NewItem(kind: .note, content: ItemContent(text: "dos"), columnId: column.id))]
        }
        func positions() throws -> [(id: String, x: Double, y: Double)] {
            Geometry.columnChildPositions(column: try store.requireItem(column.id), children: try store.columnChildren(column.id))
        }
        func stored() throws -> [String: (Double, Double)] {
            Dictionary(uniqueKeysWithValues: try store.columnChildren(column.id).map { ($0.id, ($0.x, $0.y)) })
        }

        try store.write(actor: user) { _ = try $0.moveItems([column.id], to: .to(x: 2000, y: 1500)) }
        let s = try stored()
        for p in try positions() {
            XCTAssertEqual(s[p.id]?.0, p.x)
            XCTAssertEqual(s[p.id]?.1, p.y)
        }
        XCTAssertEqual(s[added.value[0].id]?.0 ?? 0, 2000 + 12, accuracy: 0.001)

        // A taller first card pushes the second one down in the stored values too.
        try store.write(actor: user) { _ = try $0.editItem(added.value[0].id, ItemPatch(h: .some(300))) }
        let after = try stored()
        for p in try positions() { XCTAssertEqual(after[p.id]?.1, p.y) }

        // The positions are derived data: the agent batch that added the cards still undoes cleanly.
        let report = try store.write(actor: user) { try $0.undoBatch(added.batch!.id) }.value
        XCTAssertTrue(report.conflicts.contains { $0.entityId == added.value[0].id }, "the resized card was modified later")
        XCTAssertFalse(report.conflicts.contains { $0.entityId == added.value[1].id }, "moving the column is not a conflict")
        XCTAssertNil(try store.item(added.value[1].id))
    }

    // MARK: Image-only imports leave no orphan asset

    func testRequireImageRejectsOtherFilesBeforeStoringThem() throws {
        let pdf = Data("%PDF-1.4\n%âãÏÓ\n1 0 obj << >> endobj\n".utf8)
        assertLienzoError(.invalid) { _ = try self.store.importAsset(data: pdf, originalName: "informe.pdf", requireImage: true) }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: store.location.assetsURL.path)) ?? []
        XCTAssertTrue(files.filter { !$0.hasPrefix(".") }.isEmpty, "nothing stored: \(files)")
        XCTAssertNil(try store.asset(AssetInspector.sha256(pdf)))

        // The bytes decide, not the name nor a declared mime.
        assertLienzoError(.invalid) { _ = try self.store.importAsset(data: Data("texto".utf8), originalName: "foto.png", requireImage: true) }
        assertLienzoError(.invalid) {
            _ = try self.store.importAsset(data: Data("texto".utf8), originalName: "x", mime: "image/png", requireImage: true)
        }
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\"/>".utf8)
        XCTAssertEqual(try store.importAsset(data: svg, originalName: "icono", requireImage: true).mime, "image/svg+xml")
        let png = pngData(width: 4, height: 3)
        let asset = try store.importAsset(data: png, originalName: "a.png", requireImage: true)
        XCTAssertEqual(asset.mime, "image/png")
        // Without the flag (attachments, archives) any file is still accepted.
        XCTAssertEqual(try store.importAsset(data: pdf, originalName: "informe.pdf").mime, "application/pdf")
    }

    func testPlanImagePathThatIsNotAnImageFailsWithoutStoringIt() throws {
        let board = try makeBoard("Imágenes")
        let file = home.appendingPathComponent("notas.txt")
        try Data("solo texto".utf8).write(to: file)
        let plan = Plan(ops: [.object(["op": .string("add"), "kind": .string("image"), "path": .string(file.path)])])
        XCTAssertThrowsError(try store.write(actor: agent) { try $0.apply(plan, boardId: board.id) })
        XCTAssertNil(try store.asset(AssetInspector.sha256(Data("solo texto".utf8))))
    }

    // MARK: Imported archives keep their order

    func testImportedArchiveKeepsCreationOrderOfBoardsCardsAndConnections() throws {
        let root = try makeBoard("Origen")
        var titles: [String] = []
        for k in 0..<12 {
            titles.append("Sub \(k)")
            try makeBoard("Sub \(k)", parent: root.id)
        }
        let cards = try (0..<12).map { try note(root.id, "Nota \($0)", at: (Double($0) * 300, 0)) }
        var connections: [String] = []
        for k in 0..<6 {
            connections.append(try store.write(actor: user) {
                try $0.connect(from: cards[k].id, to: cards[k + 6].id, label: "c\(k)")
            }.value.id)
        }
        let archive = try store.exportArchive(boardId: root.id, withChildren: true)
        let result = try store.write(actor: user) { try $0.importArchive(archive, parentId: nil) }.value

        // `children` lists by title; creation order is the archive's (it used to follow the random new ids).
        XCTAssertEqual(try store.children(of: result.rootBoardId).sorted { $0.createdAt < $1.createdAt }.map(\.title), titles)
        let items = try store.items(in: result.rootBoardId).filter { $0.kind == .note }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        XCTAssertEqual(items.map { $0.content.text ?? "" }, (0..<12).map { "Nota \($0)" })
        XCTAssertEqual(try store.connections(in: result.rootBoardId).map { $0.label ?? "" }, (0..<6).map { "c\($0)" })
    }
}
