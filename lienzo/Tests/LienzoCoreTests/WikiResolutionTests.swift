import XCTest
@testable import LienzoCore

/// `[[wiki links]]` when several boards share a title: nearest board wins, existing links keep
/// resolving, and unresolved / ambiguous links are reported.
final class WikiResolutionTests: LienzoTestCase {
    private func wikiTargets(_ itemId: String) throws -> [String] {
        try store.outgoingLinks(fromItem: itemId).filter { $0.kind == .wiki }.map(\.targetBoardId)
    }

    func testSameTitleResolvesToNearestBoard() throws {
        let home = try makeBoard("Home")
        let roadmap = try makeBoard("Roadmap")
        let homeNote = try note(home.id, "Ver [[Roadmap]]")
        XCTAssertEqual(try wikiTargets(homeNote.id), [roadmap.id])

        // A project with its own "Roadmap" child (as after importing a .lienzo).
        let project = try makeBoard("Proyecto")
        let projectRoadmap = try makeBoard("Roadmap", parent: project.id)
        XCTAssertEqual(try wikiTargets(homeNote.id), [roadmap.id], "root siblings stay nearest for the home note")
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(homeNote.id)).isEmpty)

        let projectNote = try note(project.id, "Plan en [[Roadmap]]")
        XCTAssertEqual(try wikiTargets(projectNote.id), [projectRoadmap.id], "a child wins")
        let inside = try note(projectRoadmap.id, "Este [[Roadmap]]")
        XCTAssertEqual(try wikiTargets(inside.id), [projectRoadmap.id], "the note's own board wins")
        let deeper = try makeBoard("Sprint", parent: projectRoadmap.id)
        let deepNote = try note(deeper.id, "Volver a [[Roadmap]]")
        XCTAssertEqual(try wikiTargets(deepNote.id), [projectRoadmap.id], "the nearest ancestor wins")

        // The app's click resolution follows the same rule.
        XCTAssertEqual(try store.resolveWikiTarget("Roadmap", fromBoardId: project.id),
                       .resolved(boardId: projectRoadmap.id, itemId: nil))
        XCTAssertEqual(try store.resolveWikiTarget("Roadmap", fromBoardId: home.id),
                       .resolved(boardId: roadmap.id, itemId: nil))
    }

    func testExistingLinkKeepsResolvingAndAmbiguityIsReported() throws {
        let a = try makeBoard("A")
        let x = try makeBoard("X", parent: a.id)
        let b = try makeBoard("B")
        let plan = try makeBoard("Plan", parent: b.id)
        let existing = try note(x.id, "Detalle en [[Plan]]")
        XCTAssertEqual(try wikiTargets(existing.id), [plan.id])

        // Another far-away "Plan" appears: the existing link keeps its target.
        let c = try makeBoard("C")
        let otherPlan = try makeBoard("Plan", parent: c.id)
        XCTAssertEqual(try wikiTargets(existing.id), [plan.id])
        XCTAssertTrue(try store.wikiLinkIssues(of: try store.requireItem(existing.id)).isEmpty)

        // A new note with the same link is ambiguous (no near candidate, no previous target).
        let fresh = try note(x.id, "Otra vez [[Plan]] y [[No existe]]")
        XCTAssertEqual(try wikiTargets(fresh.id), [])
        let issues = try store.wikiLinkIssues(of: try store.requireItem(fresh.id))
        XCTAssertEqual(issues.map(\.problem), [.ambiguous, .unresolved])
        XCTAssertEqual(issues.first?.text, "[[Plan]]")
        XCTAssertEqual(Set(issues.first?.candidates?.map(\.id) ?? []), [plan.id, otherPlan.id])
        XCTAssertEqual(issues.last?.text, "[[No existe]]")

        // cat / show surface them.
        XCTAssertEqual(try store.detail(of: fresh.id).wikiIssues?.count, 2)
        XCTAssertNil(try store.detail(of: existing.id).wikiIssues)
        let md = try store.renderMarkdown(boardId: x.id, wikiIssues: true)
        XCTAssertTrue(md.contains("⚠ wiki link [[Plan]] ambiguous: "), md)
        XCTAssertTrue(md.contains("/B/Plan `\(plan.id)`"), md)
        XCTAssertTrue(md.contains("⚠ wiki link [[No existe]] unresolved"), md)
        XCTAssertFalse(try store.renderMarkdown(boardId: x.id).contains("⚠"), "exports leave issues out")
        XCTAssertEqual(try store.wikiLinkIssues(inBoard: x.id).keys.sorted(), [fresh.id])

        // A path disambiguates.
        try store.write(actor: user) { try $0.editItem(fresh.id, ItemPatch(text: "Otra vez [[/C/Plan]]")) }
        XCTAssertEqual(try wikiTargets(fresh.id), [otherPlan.id])
        XCTAssertNil(try store.detail(of: fresh.id).wikiIssues)
    }

    func testAmbiguousCardIsReported() throws {
        let board = try makeBoard("Tablero")
        _ = try note(board.id, "Riesgo")
        _ = try note(board.id, "Riesgo")
        let source = try note(board.id, "Ver [[Tablero#Riesgo]] y [[Tablero#Nada]]")
        let issues = try store.wikiLinkIssues(of: try store.requireItem(source.id))
        XCTAssertEqual(issues.map(\.problem), [.ambiguous, .unresolved])
        XCTAssertEqual(issues.first?.candidates?.count, 2)
    }
}
