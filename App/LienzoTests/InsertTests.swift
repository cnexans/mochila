import AppKit
import ImageIO
import LienzoCore
import UniformTypeIdentifiers
import XCTest

/// PNG bytes of a solid `width × height` image.
func makePNG(width: Int, height: Int, gray: CGFloat = 0.5) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: gray, green: gray * 0.8, blue: 1 - gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = context.makeImage()!
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// Paste, drop and import of files, images, URLs, text and `.lienzo` archives.
@MainActor
final class InsertTests: XCTestCase {
    private var harness: AppHarness!
    private var files: URL!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
        // Never touch the network in tests.
        harness.app.linkPreviewer = LinkPreviewer(isEnabled: false)
        files = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-insert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        harness.tearDown()
        try? FileManager.default.removeItem(at: files)
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    private func writeImage(_ name: String, width: Int = 400, height: Int = 300, gray: CGFloat = 0.5) throws -> URL {
        let url = files.appendingPathComponent(name)
        try makePNG(width: width, height: height, gray: gray).write(to: url)
        return url
    }

    // MARK: Classification

    func testClassifyText() {
        XCTAssertEqual(InsertPayload.classify(text: "  https://example.com/a  "), [.url("https://example.com/a")])
        XCTAssertEqual(InsertPayload.classify(text: "example.com"), [.url("https://example.com")])
        XCTAssertEqual(InsertPayload.classify(text: "lienzo://b/abcdefghij"), [.url("lienzo://b/abcdefghij")])
        XCTAssertEqual(InsertPayload.classify(text: "https://a.com\nhttps://youtu.be/dQw4w9WgXcQ\n"),
                       [.url("https://a.com"), .url("https://youtu.be/dQw4w9WgXcQ")])
        XCTAssertEqual(InsertPayload.classify(text: "Idea suelta\nhttps://a.com"), [.text("Idea suelta\nhttps://a.com")])
        XCTAssertEqual(InsertPayload.classify(text: "   \n "), [])
        // Only image URLs are downloaded before their card is written; links appear at once.
        XCTAssertFalse(InsertPayload.url("https://a.com").needsNetwork)
        XCTAssertFalse(InsertPayload.url("https://youtu.be/dQw4w9WgXcQ").needsNetwork)
        XCTAssertTrue(InsertPayload.url("https://cdn.example.com/foto.jpg").needsNetwork)
        XCTAssertFalse(InsertPayload.url("lienzo://b/abcdefghij").needsNetwork)
        XCTAssertTrue(AppModel.looksLikeImageURL("https://cdn.example.com/foto.JPG"))
        XCTAssertFalse(AppModel.looksLikeImageURL("https://example.com/articulo"))
    }

    func testPasteboardReaderPrefersFilesThenTextThenImages() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("lienzo.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("Hola mundo", forType: .string)
        XCTAssertEqual(PasteboardReader.payloads(from: pasteboard), [.text("Hola mundo")])

        pasteboard.clearContents()
        let png = makePNG(width: 8, height: 8)
        pasteboard.setData(png, forType: .png)
        XCTAssertEqual(PasteboardReader.payloads(from: pasteboard), [.imageData(png, name: nil)])

        let file = try writeImage("copiada.png")
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        XCTAssertEqual(PasteboardReader.payloads(from: pasteboard), [.file(file)])
    }

    // MARK: Insertion

    func testDroppingFiveImagesCreatesFiveNonOverlappingImageCards() async throws {
        let board = try harness.makeBoard()
        harness.open(board)
        try harness.addNote("Ya estaba aquí", on: board, at: CGPoint(x: 600, y: 120))
        var urls: [URL] = []
        for i in 0..<5 { urls.append(try writeImage("foto\(i).png", width: 400 + i * 10, height: 300, gray: CGFloat(i) / 5)) }

        let created = await app.insert(urls.map { .file($0) }, at: CGPoint(x: 100, y: 100), splitLines: false, gesture: .drop)
        XCTAssertEqual(created.count, 5)
        XCTAssertTrue(created.allSatisfy { $0.kind == .image })
        XCTAssertEqual(Set(app.canvas.selectionOrder), Set(created.map(\.id)))
        // The first card is centered horizontally on the drop point.
        XCTAssertEqual(created[0].x, (100 - ItemKind.image.defaultWidth / 2).rounded())
        // Pairwise non-overlapping (also with the note that was already there).
        let frames = app.document.items.compactMap { app.document.layout.frame(of: $0.id) }
        XCTAssertEqual(frames.count, 6)
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] { XCTAssertFalse(a.intersects(b), "\(a) overlaps \(b)") }
        }
        // Aspect ratio comes from the asset (400×300 → h = w * 0.75).
        let first = try XCTUnwrap(store.item(created[0].id))
        XCTAssertEqual(first.h ?? 0, first.w * 0.75, accuracy: 0.5)
        XCTAssertNotNil(app.document.images[first.id]?.assetURL)
        // One gesture = one batch: a single undo removes everything.
        XCTAssertEqual(app.library.undoStack.undoTitle, "Soltar 5 imágenes")
        app.undo()
        XCTAssertTrue(app.document.items.allSatisfy { $0.kind == .note })
    }

    func testPastedYouTubeURLBecomesVideoCardThatPlaysInline() async throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let created = await app.insert([.url("https://www.youtube.com/watch?v=dQw4w9WgXcQ")], at: nil, splitLines: false, gesture: .paste)
        let video = try XCTUnwrap(created.first)
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.content.videoId, "dQw4w9WgXcQ")
        XCTAssertEqual(app.library.undoStack.undoTitle, "Pegar video")
        XCTAssertEqual(LinkDisplay.videoThumbnailURL(video.content)?.absoluteString, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")

        // Double-click (or the play button) opens the inline player; deleting the card closes it.
        app.cardDoubleTapped(video.id)
        XCTAssertEqual(app.canvas.playingVideoId, video.id)
        app.closeVideo()
        app.playVideo(video.id)
        XCTAssertEqual(app.canvas.playingVideoId, video.id)
        app.delete([video.id])
        XCTAssertNil(app.canvas.playingVideoId)
    }

    func testPasteFromPasteboardCreatesCardsAtThePointer() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("lienzo.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://example.com/articulo", forType: .string)
        app.pasteFromClipboard(splitLines: false, at: CGPoint(x: 500, y: 300), pasteboard: pasteboard)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 1 })
        let link = try XCTUnwrap(app.document.items.first)
        XCTAssertEqual(link.kind, .link)
        XCTAssertEqual(link.content.url, "https://example.com/articulo")
        XCTAssertEqual(link.content.siteName, "example.com")
        XCTAssertEqual(link.x, 500 - ItemKind.link.defaultWidth / 2)
        XCTAssertEqual(link.y, 280)
        XCTAssertTrue(app.canvas.pendingCards.isEmpty)

        // ⌥⌘V: one note per line, stacked below each other.
        pasteboard.clearContents()
        pasteboard.setString("Uno\n\n  Dos  \nTres", forType: .string)
        app.pasteFromClipboard(splitLines: true, at: nil, pasteboard: pasteboard)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 4 })
        let notes = app.document.items.filter { $0.kind == .note }.sorted { $0.y < $1.y }
        XCTAssertEqual(notes.map { $0.content.text ?? "" }, ["Uno", "Dos", "Tres"])
        XCTAssertEqual(Set(notes.map(\.x)).count, 1, "notes from lines share a column")
        XCTAssertEqual(app.library.undoStack.undoTitle, "Pegar 3 notas")

        // Plain text: a single note.
        pasteboard.clearContents()
        pasteboard.setString("# Título\nCuerpo", forType: .string)
        app.pasteFromClipboard(splitLines: false, at: nil, pasteboard: pasteboard)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 5 })
        XCTAssertTrue(app.document.items.contains { $0.content.text == "# Título\nCuerpo" })
    }

    func testImageDataDeepLinksAndOtherFiles() async throws {
        let board = try harness.makeBoard("Destino")
        let other = try harness.makeBoard("Otro")
        let target = try harness.addNote("Objetivo", on: other, at: .zero)
        harness.open(board)
        let pdf = files.appendingPathComponent("informe [final].txt")
        try Data("hola".utf8).write(to: pdf)
        let created = await app.insert([
            .imageData(makePNG(width: 50, height: 100), name: "captura.png"),
            .url(target.deepLink),
            .file(pdf),
        ], at: CGPoint(x: 0, y: 0), splitLines: false, gesture: .paste)
        XCTAssertEqual(created.map(\.kind), [.image, .ref, .note])
        XCTAssertEqual(created[1].content.linkedItemId, target.id)
        XCTAssertEqual(created[2].content.text, "[informe (final).txt](\(pdf.absoluteString))")
        XCTAssertEqual(app.library.undoStack.undoTitle, "Pegar 3 tarjetas")
        let image = try XCTUnwrap(store.item(created[0].id))
        XCTAssertEqual(image.h ?? 0, image.w * 2, accuracy: 0.5)
    }

    func testDroppingLienzoArchiveImportsBoardWithImagesAndLeavesReference() async throws {
        // Source board with an image, exported as .lienzo.
        let source = try harness.makeBoard("Exportado")
        let asset = try store.importAsset(data: makePNG(width: 20, height: 10), originalName: "logo.png")
        try store.write(actor: Actor.user) { w in
            try w.addImage(to: source.id, assetId: asset.id, placement: .at(x: 0, y: 0))
            try w.addNote(to: source.id, text: "Con imagen", placement: .at(x: 300, y: 0))
        }
        let archiveURL = files.appendingPathComponent("Exportado.lienzo")
        try app.exportData(boardId: source.id, format: .lienzo, withChildren: true).write(to: archiveURL)

        let destination = try harness.makeBoard("Mapa")
        harness.open(destination)
        let created = await app.insert([.file(archiveURL)], at: CGPoint(x: 400, y: 200), splitLines: false, gesture: .drop)
        let ref = try XCTUnwrap(created.first)
        XCTAssertEqual(ref.kind, .ref)
        XCTAssertEqual(ref.boardId, destination.id)
        XCTAssertEqual(ref.x, (400 - ItemKind.ref.defaultWidth / 2).rounded())
        XCTAssertEqual(ref.y, 180)
        let importedId = try XCTUnwrap(ref.content.linkedBoardId)
        XCTAssertNotEqual(importedId, source.id)
        let imported = try store.items(in: importedId)
        XCTAssertEqual(imported.count, 2)
        let importedImage = try XCTUnwrap(imported.first { $0.kind == .image })
        XCTAssertNotNil(try store.asset(importedImage.content.assetId ?? ""))
        XCTAssertEqual(app.statusMessage?.text, "Se importó «Exportado»")
        XCTAssertNotNil(app.library.entry(importedId))
    }

    func testOpeningLienzoFileImportsIt() throws {
        let source = try harness.makeBoard("Compartido")
        try harness.addNote("Hola", on: source, at: .zero)
        let url = files.appendingPathComponent("Compartido.lienzo")
        try app.exportData(boardId: source.id, format: .lienzo, withChildren: false).write(to: url)
        let board = try harness.makeBoard("Mesa")
        harness.open(board)
        app.handleIncomingURL(url)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.contains { $0.kind == .ref } })
        XCTAssertEqual(app.library.boardList.filter { $0.board.title == "Compartido" }.count, 2)
    }

    func testInsertTitles() {
        let asset = Asset(id: "x", mime: "image/png", size: 1, originalName: nil, width: 1, height: 1)
        XCTAssertEqual(AppModel.insertTitle([.image(asset)], gesture: .drop), "Soltar imagen")
        XCTAssertEqual(AppModel.insertTitle([.note("a"), .note("b")], gesture: .paste), "Pegar 2 notas")
        XCTAssertEqual(AppModel.insertTitle([.link(url: "https://a.com")], gesture: .paste), "Pegar enlace")
        XCTAssertEqual(AppModel.insertTitle([.note("a"), .image(asset)], gesture: .paste), "Pegar 2 tarjetas")
    }

    func testLinkDisplayHelpers() {
        XCTAssertEqual(LinkDisplay.domain(of: "https://www.example.com/a?b=1"), "example.com")
        XCTAssertNil(LinkDisplay.domain(of: "nota"))
        XCTAssertEqual(LinkDisplay.title(of: ItemContent(url: "https://www.example.com/blog/"), fallback: "Enlace"), "example.com/blog")
        XCTAssertEqual(LinkDisplay.title(of: ItemContent(url: "https://a.com", title: "  Título  "), fallback: "Enlace"), "Título")
        XCTAssertNil(LinkDisplay.previewURL("javascript:alert(1)"))
        XCTAssertEqual(LinkDisplay.videoThumbnailURL(ItemContent(url: "https://youtu.be/dQw4w9WgXcQ"))?.host, "i.ytimg.com")
    }

    func testYouTubeEmbedPage() {
        let html = YouTubeEmbed.html(videoId: "dQw4w9WgXcQ")
        XCTAssertTrue(html.contains("https://www.youtube-nocookie.com"))
        XCTAssertTrue(html.contains("videoId: 'dQw4w9WgXcQ'"))
        XCTAssertTrue(html.contains("origin: '\(YouTubeEmbed.origin)'"))
        XCTAssertTrue(html.contains("strict-origin-when-cross-origin"))
        XCTAssertEqual(YouTubeEmbed.baseURL.absoluteString, YouTubeEmbed.origin + "/")
        XCTAssertTrue(YouTubeEmbed.isAllowedInPlayer(URL(string: "https://www.youtube-nocookie.com/embed/x")))
        XCTAssertTrue(YouTubeEmbed.isAllowedInPlayer(URL(string: "about:blank")))
        XCTAssertFalse(YouTubeEmbed.isAllowedInPlayer(URL(string: "https://evil.example.com/")))
        XCTAssertEqual(YouTubeEmbed.Failure(code: 150).message, "El propietario no permite reproducir este video fuera de YouTube.")
    }

    func testImagePipelineDownsamplesFiles() async throws {
        let url = try writeImage("grande.png", width: 1600, height: 800)
        let pipeline = ImagePipeline()
        let loaded = await pipeline.image(for: url, maxPixel: 512)
        let image = try XCTUnwrap(loaded)
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), 512)
        XCTAssertNotNil(pipeline.cachedImage(url, maxPixel: 256), "a larger cached bucket serves smaller requests")
        let missing = files.appendingPathComponent("no-existe.png")
        let none = await pipeline.image(for: missing, maxPixel: 256)
        XCTAssertNil(none)
        XCTAssertTrue(pipeline.hasFailed(missing))
        XCTAssertEqual(ImagePipeline.pixelSize(forPoints: 240), 512)
        XCTAssertEqual(ImagePipeline.pixelSize(forPoints: 5000), 2048)
    }
}

/// `[[` autocomplete in the note editor.
@MainActor
final class WikiAutocompleteTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    func testQueryDetection() {
        let text = "Ver [[Road"
        let match = WikiAutocomplete.query(in: text, caret: (text as NSString).length)
        XCTAssertEqual(match?.query, "Road")
        XCTAssertEqual(match?.range, NSRange(location: 4, length: 6))
        XCTAssertEqual(WikiAutocomplete.query(in: "[[", caret: 2)?.query, "")
        XCTAssertNil(WikiAutocomplete.query(in: "[[Roadmap]] y", caret: 13))
        XCTAssertNil(WikiAutocomplete.query(in: "[[a\nb", caret: 5))
        XCTAssertNil(WikiAutocomplete.query(in: "[[a|b", caret: 5))
        XCTAssertNil(WikiAutocomplete.query(in: "sin enlace", caret: 4))
        // Caret inside an earlier link that is still open.
        XCTAssertEqual(WikiAutocomplete.query(in: "[[Inv]]", caret: 5)?.query, "Inv")
    }

    func testSuggestionsRankAndOfferCreation() throws {
        let roadmap = try harness.makeBoard("Roadmap")
        try harness.makeBoard("Road trip")
        try harness.makeBoard("Mi road")
        let research = try harness.makeBoard("Investigación")
        try harness.makeBoard("Otra cosa")
        let list = app.library.boardList

        let road = WikiAutocomplete.suggestions(for: "road", in: list)
        XCTAssertEqual(road.prefix(3).map(\.id), ["board.\(roadmap.id)", "board.\(list.first { $0.board.title == "Road trip" }!.board.id)",
                                                  "board.\(list.first { $0.board.title == "Mi road" }!.board.id)"])
        XCTAssertEqual(road.last, .create("road"))
        // Accent- and case-insensitive; exact title → no "Crear".
        let accents = WikiAutocomplete.suggestions(for: "investigacion", in: list)
        XCTAssertEqual(accents, [.board(list.first { $0.board.id == research.id }!)])
        XCTAssertFalse(WikiAutocomplete.suggestions(for: "a/b", in: list).contains(.create("a/b")))
        XCTAssertEqual(WikiAutocomplete.suggestions(for: "", in: list).count, min(list.count, WikiAutocomplete.maxSuggestions))
    }

    func testChoosingSuggestionLinksBoardAndLinkOpensIt() throws {
        let home = try harness.makeBoard("Inicio")
        let roadmap = try harness.makeBoard("Roadmap")
        harness.open(home)
        app.createNote(at: CGPoint(x: 100, y: 100))
        let noteId = try XCTUnwrap(app.canvas.editing?.itemId)
        app.updateEditingText("Ver [[Road")
        app.updateWikiAutocomplete(WikiQuery(query: "Road", range: NSRange(location: 4, length: 6), caretRect: .zero))
        XCTAssertEqual(app.wikiSuggestions.first, .board(try XCTUnwrap(app.library.entry(roadmap.id))))

        // ↓ ↑ cycle, ↩ accepts.
        XCTAssertTrue(app.handleWikiEditorCommand(.down))
        XCTAssertEqual(app.canvas.wikiAutocomplete?.selectedIndex, 1)
        XCTAssertTrue(app.handleWikiEditorCommand(.up))
        XCTAssertTrue(app.handleWikiEditorCommand(.accept))
        XCTAssertNil(app.canvas.wikiAutocomplete)
        XCTAssertEqual(app.canvas.editing?.text, "Ver [[Roadmap]]")
        XCTAssertFalse(app.handleWikiEditorCommand(.down), "no popover: keys go to the text view")
        app.commitEditing()
        XCTAssertEqual(try store.item(noteId)?.content.text, "Ver [[Roadmap]]")
        // The core indexed the wiki link: the note is a backlink of Roadmap.
        let backlinks = try store.backlinks(to: .board(roadmap))
        XCTAssertTrue(backlinks.contains { $0.kind == .wiki && $0.sourceItemId == noteId })

        // Clicking the rendered link opens the board.
        let rendered = MarkdownParser.inline("Ver [[Roadmap]]")
        let url = try XCTUnwrap(rendered.runs.compactMap { $0.link }.first)
        XCTAssertTrue(app.openNoteLink(url))
        XCTAssertEqual(app.navigation.currentBoardId, roadmap.id)
    }

    func testCreateSubBoardFromSuggestion() throws {
        let home = try harness.makeBoard("Inicio")
        harness.open(home)
        app.createNote(at: CGPoint(x: 0, y: 0))
        let noteId = try XCTUnwrap(app.canvas.editing?.itemId)
        app.updateEditingText("Plan: [[Nuevo plan]]")
        // Caret right after "plan", before the auto-closed brackets.
        app.updateWikiAutocomplete(WikiQuery(query: "Nuevo plan", range: NSRange(location: 6, length: 12), caretRect: .zero))
        let suggestions = app.wikiSuggestions
        XCTAssertEqual(suggestions.last, .create("Nuevo plan"))
        app.acceptWikiSuggestion(at: suggestions.count - 1)
        XCTAssertEqual(app.canvas.editing?.text, "Plan: [[Nuevo plan]]", "the existing ]] is not duplicated")
        let child = try XCTUnwrap(app.library.boardList.first { $0.board.title == "Nuevo plan" })
        XCTAssertEqual(child.board.parentId, home.id)
        // Its board card sits to the right of the note.
        let card = try XCTUnwrap(app.document.items.first { $0.kind == .board })
        let note = try XCTUnwrap(app.document.item(noteId))
        XCTAssertGreaterThanOrEqual(card.x, note.x + note.w)
        app.commitEditing()
        XCTAssertTrue(try store.backlinks(to: .board(child.board)).contains { $0.kind == .wiki })
    }

    func testDuplicateTitlesLinkByPathAndEscapeDismisses() throws {
        let a = try harness.makeBoard("A")
        let b = try harness.makeBoard("B")
        try harness.makeBoard("Notas", parent: a.id)
        try harness.makeBoard("Notas", parent: b.id)
        harness.open(a)
        app.createNote(at: .zero)
        app.updateEditingText("[[Notas")
        app.updateWikiAutocomplete(WikiQuery(query: "Notas", range: NSRange(location: 0, length: 7), caretRect: .zero))
        XCTAssertFalse(app.wikiSuggestions.contains { if case .create = $0 { return true } else { return false } })
        // ⎋ hides the popover; it does not come back for the same [[.
        XCTAssertTrue(app.handleWikiEditorCommand(.cancel))
        XCTAssertNil(app.canvas.wikiAutocomplete)
        app.updateWikiAutocomplete(WikiQuery(query: "Notas", range: NSRange(location: 0, length: 7), caretRect: .zero))
        XCTAssertNil(app.canvas.wikiAutocomplete)
        app.updateWikiAutocomplete(nil)
        app.updateWikiAutocomplete(WikiQuery(query: "Notas", range: NSRange(location: 0, length: 7), caretRect: .zero))
        XCTAssertNotNil(app.canvas.wikiAutocomplete)
        app.acceptWikiSuggestion(at: 0)
        XCTAssertEqual(app.canvas.editing?.text, "[[/A/Notas]]")
    }
}
