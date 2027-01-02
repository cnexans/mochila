import LienzoCore
import SwiftUI
import XCTest

/// The template bank in the app (docs/SPEC.md «Templates»): the gallery's lists and using a template.
@MainActor
final class TemplateUITests: XCTestCase {
    private var harness: AppHarness!
    private var app: AppModel { harness.app }

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness(canvasSize: CGSize(width: 1400, height: 1000))
        harness.open(try harness.makeBoard())
        app.templateLanguage = .es
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    func testTheGalleryListsTheFeaturedOnesFirstAndASearchWinsOverTheCategory() {
        let categories = TemplateGallery.categories
        XCTAssertEqual(categories.first?.id, TemplateGallery.featured)
        XCTAssertEqual(categories.first?.count, Templates.featured.count)
        XCTAssertEqual(categories.dropFirst().map(\.count).reduce(0, +), Templates.all.count)
        XCTAssertEqual(TemplateGallery.found(query: " ", category: "retros"), Templates.inCategory("retros"))
        XCTAssertEqual(TemplateGallery.found(query: "mapa mental", category: "retros").map(\.id), ["mind-map"])
        XCTAssertEqual(TemplateGallery.heading(query: "mapa mental", category: "retros", count: 1), "1 resultado")
        XCTAssertEqual(TemplateGallery.heading(query: "", category: "planning", count: 7), "Planificación")
    }

    func testTheLanguageFollowsTheDeviceUntilThePersonChooses() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lienzo-templates-\(UUID().uuidString)"))
        XCTAssertEqual(AppModel.storedTemplateLanguage(defaults: defaults, preferred: ["en-US"]), .en)
        XCTAssertEqual(AppModel.storedTemplateLanguage(defaults: defaults, preferred: ["es-AR", "en"]), .es)
        XCTAssertEqual(AppModel.storedTemplateLanguage(defaults: defaults, preferred: ["fr-FR"]), .es)
        defaults.set("en", forKey: AppModel.templateLanguageDefaultsKey)
        XCTAssertEqual(AppModel.storedTemplateLanguage(defaults: defaults, preferred: ["es-AR"]), .en)
    }

    func testATemplateFillsTheBoardAndOneUndoEmptiesIt() throws {
        app.showsTemplates = true
        app.useTemplate(try Templates.required("retro-4ls"), onNewBoard: false)
        XCTAssertFalse(app.showsTemplates)
        XCTAssertEqual(app.document.items.filter { $0.kind == .column }.map(\.content.title), ["Me gustó", "Aprendí", "Me faltó", "Deseé"])
        XCTAssertEqual(app.document.items.count, 11)
        XCTAssertEqual(app.statusMessage?.text, "Plantilla «4 L's» añadida")
        app.undo()
        XCTAssertTrue(app.document.items.isEmpty)
    }

    func testATemplateLandsBelowTheCardsOfTheBoardInTheChosenLanguage() throws {
        let board = try XCTUnwrap(app.document.board)
        let mine = try harness.addNote("Mía", on: board, at: CGPoint(x: 300, y: 200))
        app.reloadCurrentBoard()
        app.templateLanguage = .en
        app.useTemplate(try Templates.required("mind-map"), onNewBoard: false)
        let added = app.document.items.filter { $0.id != mine.id }
        XCTAssertEqual(added.count, 13)
        XCTAssertTrue(added.contains { $0.content.text == "Main idea" })
        XCTAssertEqual(app.document.item(mine.id)?.y, mine.y)
        XCTAssertTrue(added.allSatisfy { $0.y > mine.y })
    }

    func testATemplateOnANewBoardOpensItWithATitleNoOtherBoardHas() throws {
        let first = try XCTUnwrap(app.navigation.currentBoardId)
        let preset = try Templates.required("kanban")
        app.useTemplate(preset, onNewBoard: true)
        let second = try XCTUnwrap(app.navigation.currentBoardId)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(app.document.board?.title, "Kanban")
        XCTAssertFalse(app.document.items.isEmpty)
        XCTAssertTrue(try harness.store.items(in: first).isEmpty)
        app.useTemplate(preset, onNewBoard: true)
        XCTAssertEqual(app.document.board?.title, "Kanban 2")
    }
}
