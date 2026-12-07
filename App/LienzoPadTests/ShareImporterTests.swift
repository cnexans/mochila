import LienzoCore
import UniformTypeIdentifiers
import XCTest

/// CA14 at the handler level: what the "Guardar en Lienzo" Share Extension makes of the shared
/// items (Safari page, image, text, YouTube app) and how it writes them (one batch on the chosen
/// board). The UI half of CA14 is LienzoPadUITests/ShareExtensionUITests.
final class ShareImporterTests: XCTestCase {
    private var home: URL!
    private var store: LienzoStore!
    private let offline = LinkPreviewer(timeout: 1, isEnabled: false)

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-share-tests-\(UUID().uuidString)")
        store = try LienzoStore(location: LibraryLocation(root: home))
        store.postsNotifications = false
    }

    override func tearDown() {
        store = nil // closes the database before its files are deleted
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    // MARK: Reading the shared items

    func testSafariPageBecomesALinkTitledByThePageTitle() async throws {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "Artículo interesante")
        item.attachments = [NSItemProvider(object: URL(string: "https://example.com/articulo")! as NSURL)]
        let provider = try XCTUnwrap(item.attachments?.first)
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), "\(provider.registeredTypeIdentifiers)")
        let loaded = await ShareImporter.loadURL(provider)
        XCTAssertEqual(loaded?.absoluteString, "https://example.com/articulo")
        let contents = await ShareImporter.contents(from: [item])
        XCTAssertEqual(contents, [.url("https://example.com/articulo", title: "Artículo interesante")])
        XCTAssertEqual(ShareImporter.summary(of: contents), "1 enlace")
    }

    func testImageWinsOverTheURLOfTheSameProvider() async {
        let png = makePNG()
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(png, nil)
            return nil
        }
        provider.registerObject(URL(string: "https://example.com/foto.png")! as NSURL, visibility: .all)
        provider.suggestedName = "foto.png"
        let contents = await ShareImporter.contents(from: [provider])
        XCTAssertEqual(contents, [.image(png, name: "foto.png")])
        XCTAssertEqual(ShareImporter.summary(of: contents), "1 imagen")
    }

    func testTextThatIsAYouTubeLinkBecomesAVideo() async {
        let contents = await ShareImporter.contents(from: [NSItemProvider(object: "https://youtu.be/dQw4w9WgXcQ" as NSString)])
        guard case .url(let url, nil)? = contents.first, contents.count == 1 else {
            return XCTFail("expected one URL, got \(contents)")
        }
        XCTAssertNotNil(YouTube.videoId(from: url))
        XCTAssertEqual(ShareImporter.summary(of: contents), "1 video")
    }

    func testPlainTextBecomesANoteAndDuplicatesAreDropped() async {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "Idea para el lanzamiento\ncon dos líneas")
        item.attachments = [NSItemProvider(object: "Idea para el lanzamiento\ncon dos líneas" as NSString)]
        let contents = await ShareImporter.contents(from: [item])
        XCTAssertEqual(contents, [.text("Idea para el lanzamiento\ncon dos líneas")])
    }

    /// Photos hands images over as files: they are spooled and memory-mapped (the bytes do not count
    /// against the extension's ~120 MB limit), and the spool is removable while the data stays readable.
    func testSharedImageFilesAreSpooledAndMapped() async throws {
        let png = makePNG(width: 64, height: 48)
        let file = home.appendingPathComponent("IMG_0001.png")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try png.write(to: file)
        let provider = try XCTUnwrap(NSItemProvider(contentsOf: file))
        ShareImporter.removeSpooledImages()

        let contents = await ShareImporter.contents(from: [provider])
        guard case .image(let data, _)? = contents.first, contents.count == 1 else {
            return XCTFail("expected one image, got \(contents)")
        }
        XCTAssertEqual(data, png)
        let spooled = try FileManager.default.subpathsOfDirectory(atPath: ShareImporter.spoolDirectory.path)
        XCTAssertTrue(spooled.contains { $0.hasSuffix(".png") }, "spooled copy: \(spooled)")

        ShareImporter.removeSpooledImages()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ShareImporter.spoolDirectory.path))
        XCTAssertEqual(data, png, "mapped data outlives the spooled file")
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Fotos") }.value.board
        let created = try await ShareImporter.save(contents, to: board.id, store: store, previewer: offline)
        XCTAssertEqual(created.map(\.kind), [.image])
    }

    /// Previews are ImageIO thumbnails (≤ 132 px), never a full decode of a camera photo.
    func testThumbnailsAreSmallAndKeepTheAspectRatio() throws {
        let big = makePNG(width: 2400, height: 1600)
        let thumbnail = try XCTUnwrap(ShareImporter.thumbnail(of: big))
        XCTAssertEqual(max(thumbnail.width, thumbnail.height), 132)
        XCTAssertEqual(Double(thumbnail.width) / Double(thumbnail.height), 1.5, accuracy: 0.02)
        let small = try XCTUnwrap(ShareImporter.thumbnail(of: makePNG(width: 40, height: 30)))
        XCTAssertLessThanOrEqual(max(small.width, small.height), 132)
        XCTAssertNil(ShareImporter.thumbnail(of: Data("no es una imagen".utf8)))
    }

    func testMixedContentSummary() {
        let contents: [SharedContent] = [.image(Data([1]), name: nil), .image(Data([2]), name: nil),
                                         .url("https://example.com", title: nil), .text("nota")]
        XCTAssertEqual(ShareImporter.summary(of: contents), "1 enlace, 2 imágenes y 1 nota")
        XCTAssertEqual(ShareImporter.summary(of: []), "Nada que guardar")
    }

    // MARK: Writing

    func testSaveWritesOneUserBatchWithCardsSideBySide() async throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas") }.value.board
        let existing = try store.write(actor: Actor.user) {
            try $0.addNote(to: board.id, text: "Ya estaba", placement: .at(x: 0, y: 0))
        }.value
        let png = makePNG(width: 64, height: 48)
        let created = try await ShareImporter.save(
            [.url("https://example.com/articulo", title: "Artículo"), .image(png, name: "foto.png"), .text("Pensar en esto")],
            to: board.id, store: store, previewer: offline)

        XCTAssertEqual(created.map(\.kind), [.link, .image, .note])
        let items = try store.items(in: board.id)
        XCTAssertEqual(items.count, 4)
        let link = try XCTUnwrap(items.first { $0.kind == .link })
        XCTAssertEqual(link.content.url, "https://example.com/articulo")
        XCTAssertEqual(link.content.title, "Artículo")
        let image = try XCTUnwrap(items.first { $0.kind == .image })
        let asset = try XCTUnwrap(try store.asset(XCTUnwrap(image.content.assetId)))
        XCTAssertEqual(asset.width, 64)
        XCTAssertEqual(try Data(contentsOf: store.assetURL(asset.id)), png)

        // One batch, by the user, named after the extension.
        let batchIds = Set(try store.changes(since: 0).filter { created.map(\.id).contains($0.entityId) }.map(\.batchId))
        XCTAssertEqual(batchIds.count, 1)
        let batch = try XCTUnwrap(try store.batch(XCTUnwrap(batchIds.first)))
        XCTAssertEqual(batch.actor, Actor.user)
        XCTAssertEqual(batch.intent, ShareImporter.intent)

        // No overlaps with each other or with the card that was already there.
        let frames = items.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.estimatedHeight) }
        for i in frames.indices { for j in frames.indices where i < j {
            XCTAssertFalse(frames[i].intersects(frames[j]), "cards \(i) and \(j) overlap: \(frames[i]) \(frames[j])")
        } }
        _ = existing
    }

    // MARK: Files shared as images that are not images

    /// A Photoshop file (its type conforms to public.image, like RAW / ICO / EXR from Files) shared
    /// with a Safari URL: the file is listed as not saved and the link is saved without it. Nothing
    /// is stored for the file (no orphan asset).
    func testNonImageSharedAsAnImageIsSkippedAndTheRestIsSaved() async throws {
        let contents = await ShareImporter.contents(from: [Self.urlProvider(), Self.photoshopProvider()])
        XCTAssertEqual(contents, [.url("https://example.com/articulo", title: nil), .unsupported(name: "portada.psd")])
        XCTAssertEqual(ShareImporter.summary(of: contents), "1 enlace")

        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas") }.value.board
        let created = try await ShareImporter.save(contents, to: board.id, store: store, previewer: offline)
        XCTAssertEqual(created.map(\.kind), [.link])
        XCTAssertEqual(try store.items(in: board.id).count, 1)
        XCTAssertEqual(storedAssetFiles(), [], "nothing stored for the file that is not an image")
    }

    /// Bytes that are not an image never reach the asset store, and the error names the file in Spanish.
    func testSavingNonImageBytesWritesNothing() async throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Fotos") }.value.board
        do {
            try await ShareImporter.save([.image(Data("no es una imagen".utf8), name: "portada.psd"), .text("hola")],
                                         to: board.id, store: store, previewer: offline)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(UserFacingError.message(for: error), "«portada.psd» no es una imagen")
        }
        XCTAssertEqual(try store.items(in: board.id).count, 0)
        XCTAssertEqual(storedAssetFiles(), [])
    }

    func testCoreImageAndArchiveErrorsAreSpanish() {
        XCTAssertEqual(UserFacingError.message(for: LienzoError(.invalid, "foto.raw is not an image (its content is not image data)")),
                       "«foto.raw» no es una imagen")
        XCTAssertEqual(UserFacingError.message(for: LienzoError(.invalid, "the content is not an image (application/octet-stream)")),
                       "El contenido no es una imagen")
        XCTAssertEqual(UserFacingError.message(for: LienzoError(.invalid, "empty file")), "El archivo está vacío")
        XCTAssertEqual(UserFacingError.message(for: LienzoError(.invalid, "not a valid .lienzo file: bad json")),
                       "No es un archivo .lienzo válido")
        XCTAssertEqual(UserFacingError.message(for: LienzoError(.invalid, "unsupported .lienzo version 2")),
                       "El archivo .lienzo es de una versión más nueva de Lienzo")
    }

    // MARK: Link previews (CA19 on the Share Extension)

    /// Guardar writes the card at once; the preview (image, site) lands in the share batch. The page
    /// title Safari shared stays the card's title.
    func testSharedLinkIsWrittenAtOnceAndItsPreviewJoinsTheShareBatch() async throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas") }.value.board
        let saved = try await ShareImporter.write([.url("https://github.com/apple/swift-argument-parser", title: "Swift Argument Parser"),
                                                   .url("https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                                                        title: "Rick Astley - Never Gonna Give You Up - YouTube")],
                                                  to: board.id, store: store)
        let batchId = try XCTUnwrap(saved.batchId)
        XCTAssertEqual(saved.items.map(\.kind), [.link, .video])
        XCTAssertEqual(saved.linkIds, saved.items.map(\.id))
        XCTAssertNil(saved.items[0].content.imageAssetId, "written before any network")
        XCTAssertEqual(saved.items[1].content.title, "Rick Astley - Never Gonna Give You Up", "YouTube suffix dropped")

        let suite = "lienzo-share-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = LinkPreviewQueue(defaults: defaults)
        let finished = await ShareImporter.fillPreviews(saved, store: store, previewer: try HTTPFixtures.previewer("github", "youtube"),
                                                        queue: queue, budget: 10)
        XCTAssertTrue(finished)
        let link = try XCTUnwrap(try store.item(saved.items[0].id))
        XCTAssertEqual(link.content.title, "Swift Argument Parser")
        XCTAssertEqual(link.content.siteName, "GitHub")
        XCTAssertNotNil(link.content.imageAssetId)
        let video = try XCTUnwrap(try store.item(saved.items[1].id))
        XCTAssertEqual(video.content.channel, "Rick Astley")
        XCTAssertNotNil(video.content.imageAssetId)
        let batches = Set(try store.changes(since: 0, limit: 1000).filter { saved.linkIds.contains($0.entityId) }.map(\.batchId))
        XCTAssertEqual(batches, [batchId], "cards and previews are one undo step")
        XCTAssertTrue(queue.entries(library: store.location.path).isEmpty, "nothing left for the app")
    }

    /// The sheet closes after `previewBudget` even if the page never answers; the app completes the
    /// preview later, in the share batch.
    @MainActor
    func testShareSheetClosesAfterItsBudgetAndTheAppFinishesThePreview() async throws {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas") }.value.board
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(object: URL(string: "https://github.com/apple/swift-argument-parser")! as NSURL)]
        let suite = "lienzo-share-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let never = GatedTransport(try FixtureTransport(directory: HTTPFixtures.directory("github")))
        let model = ShareModel(context: nil, inputItems: [item], location: LibraryLocation(root: home),
                               previewer: LinkPreviewer(transport: never), defaults: defaults, previewBudget: 0.3)
        await model.load()
        model.selectedBoardId = board.id
        let started = Date()
        await model.save()
        XCTAssertTrue(model.didSave)
        XCTAssertEqual(model.phase, .fetchingPreviews)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let card = try XCTUnwrap(try store.items(in: board.id).first)
        XCTAssertEqual(card.kind, .link)
        XCTAssertNil(card.content.imageAssetId)
        let entries = LinkPreviewQueue(defaults: defaults).entries(library: store.location.path)
        XCTAssertEqual(entries.map(\.itemId), [card.id], "left for the app")
        let shareBatch = try XCTUnwrap(entries.first?.batchId)

        // The app opens the same library and completes it (here with the recorded page).
        let app = AppModel(library: LibraryModel(store: store))
        app.linkPreviewer = try HTTPFixtures.previewer("github")
        app.previewQueue = LinkPreviewQueue(defaults: defaults)
        app.resumePendingLinkPreviews()
        let deadline = Date().addingTimeInterval(10)
        while !app.canvas.loadingPreviews.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let filled = try XCTUnwrap(try store.item(card.id))
        XCTAssertNotNil(filled.content.imageAssetId)
        XCTAssertEqual(Set(try store.changes(since: 0, limit: 1000).filter { $0.entityId == card.id }.map(\.batchId)), [shareBatch])
        XCTAssertTrue(LinkPreviewQueue(defaults: defaults).entries(library: store.location.path).isEmpty)
        never.open()
    }

    // MARK: The extension's sheet (ShareModel)

    /// The sheet lists the file it will not save, and a failed Guardar (here: the board was deleted
    /// meanwhile) shows a Spanish reason and leaves the sheet usable: another board, Guardar again.
    @MainActor
    func testShareSheetReportsUnsupportedFilesAndCanRetryAfterAFailedSave() async throws {
        let gone = try store.write(actor: Actor.user) { try $0.createBoard(title: "Se borrará") }.value.board
        let other = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas") }.value.board
        let item = NSExtensionItem()
        item.attachments = [Self.urlProvider(), Self.photoshopProvider()]
        let suite = "lienzo-share-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ShareModel(context: nil, inputItems: [item], location: LibraryLocation(root: home),
                               previewer: offline, defaults: defaults)
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.summary, "1 enlace")
        XCTAssertEqual(model.unsupportedNotice, "«portada.psd» no es una imagen y no se guardará.")

        model.selectedBoardId = gone.id
        _ = try store.write(actor: Actor.user) { try $0.deleteBoard(gone.id) }
        XCTAssertTrue(model.canSave)
        await model.save()
        XCTAssertFalse(model.didSave)
        XCTAssertEqual(model.phase, .ready, "the sheet stays usable")
        XCTAssertEqual(model.failureMessage, "No se pudo guardar en Lienzo: El tablero ya no existe")
        XCTAssertNil(model.selectedBoardId, "the deleted board is no longer offered")
        XCTAssertEqual(model.boards.map(\.board.id), [other.id])
        XCTAssertEqual(storedAssetFiles(), [])

        model.selectedBoardId = other.id
        XCTAssertTrue(model.canSave)
        await model.save()
        XCTAssertTrue(model.didSave)
        XCTAssertNil(model.failureMessage)
        XCTAssertEqual(try store.items(in: other.id).map(\.kind), [.link])
        XCTAssertEqual(defaults.string(forKey: PadLibrary.lastShareBoardKey), other.id)
    }

    /// Only files that are not images: nothing to save, and the sheet says why.
    @MainActor
    func testShareSheetWithOnlyUnsupportedFilesExplainsWhy() async throws {
        _ = try store.write(actor: Actor.user) { try $0.createBoard(title: "Lecturas") }.value.board
        let item = NSExtensionItem()
        item.attachments = [Self.photoshopProvider()]
        let suite = "lienzo-share-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ShareModel(context: nil, inputItems: [item], location: LibraryLocation(root: home),
                               previewer: offline, defaults: defaults)
        await model.load()
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(model.failureMessage,
                       "No hay nada que Lienzo pueda guardar en lo que compartiste. «portada.psd» no es una imagen y no se guardará.")
    }

    private static func urlProvider() -> NSItemProvider {
        NSItemProvider(object: URL(string: "https://example.com/articulo")! as NSURL)
    }

    /// `portada.psd` declared as com.adobe.photoshop-image (conforms to public.image) with bytes
    /// that are not image data.
    private static func photoshopProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: "com.adobe.photoshop-image", visibility: .all) { completion in
            completion(Data("no es una imagen de verdad".utf8), nil)
            return nil
        }
        provider.suggestedName = "portada.psd"
        return provider
    }

    private func storedAssetFiles() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("assets").path)) ?? []
    }

    func testSaveToAMissingBoardFailsWithoutWriting() async throws {
        do {
            try await ShareImporter.save([.text("hola")], to: "nonexistent", store: store, previewer: offline)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? LienzoError)?.code, .notFound)
        }
        XCTAssertTrue(try store.boardList().isEmpty)
    }
}
