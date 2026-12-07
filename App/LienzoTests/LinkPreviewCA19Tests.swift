import Foundation
import ImageIO
import LienzoCore
import SwiftUI
import XCTest

// CA19 (docs/SPEC.md "Link previews"): pasting a link shows image + title automatically. These logic
// tests drive the app layer (`AppModel`: paste / drop insertion, the "Enlace" sheet, "Actualizar vista
// previa", undo) with the recorded HTTP exchanges of the conformance corpus (`conformance/http/<case>/`,
// replayed by `FixtureTransport`): no live network. The file is compiled into BOTH logic test bundles
// (`LienzoTests` on macOS and `LienzoPadTests` on the iPad simulator, see App/project.yml), so the
// same cases pass on both apps.

/// Recorded HTTP cases of the conformance corpus.
enum HTTPFixtures {
    /// `conformance/http` of this repository (found from this source file; the iPad simulator shares
    /// the Mac's file system).
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // LienzoTests
        .deletingLastPathComponent()   // App
        .deletingLastPathComponent()   // repository
        .appendingPathComponent("conformance/http", isDirectory: true)

    static func directory(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }

    /// A previewer replaying the given cases (several cases: each request goes to the case that recorded it).
    static func previewer(_ cases: String...) throws -> LinkPreviewer {
        LinkPreviewer(transport: try MultiFixtureTransport(cases.map { try FixtureTransport(directory: directory($0)) }))
    }
}

/// Several fixture directories as one transport: a request is answered by the first directory that
/// recorded its URL (and user agent).
final class MultiFixtureTransport: HTTPTransport, @unchecked Sendable {
    let transports: [FixtureTransport]

    init(_ transports: [FixtureTransport]) { self.transports = transports }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let match = transports.first { t in
            t.exchanges.contains { $0.url == request.url && ($0.ua == nil || $0.ua == request.userAgent) }
        }
        guard let match else { throw HTTPTransportError("no fixture for \(request.url)") }
        return try await match.send(request)
    }
}

/// A transport that holds every request until `open()` (to look at a card while its preview loads).
final class GatedTransport: HTTPTransport, @unchecked Sendable {
    private let base: HTTPTransport
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ base: HTTPTransport) { self.base = base }

    func open() {
        lock.lock()
        isOpen = true
        let resumed = waiting
        waiting = []
        lock.unlock()
        resumed.forEach { $0.resume() }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiting.append(continuation)
                lock.unlock()
            }
        }
        return try await base.send(request)
    }
}

/// A transport answering through a closure, recording every request (in order).
final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private let answer: @Sendable (HTTPRequest) async throws -> HTTPResponse
    var requests: [HTTPRequest] { lock.withLock { _requests } }

    init(_ answer: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) { self.answer = answer }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { _requests.append(request) }
        let response = try await answer(request)
        // Like the real transports: the body is cut at maxBytes and flagged.
        if response.body.count > request.maxBytes {
            return HTTPResponse(status: response.status, headers: response.headers, body: response.body.prefix(request.maxBytes),
                                truncated: true)
        }
        return response
    }
}

/// An `AppModel` over a fresh temporary library, previews through `previewer`, and a private defaults
/// suite for the pending-preview queue. Works on macOS and iPad.
@MainActor
final class PreviewHarness {
    let home: URL
    let defaultsSuite: String
    private(set) var store: LienzoStore!
    private(set) var app: AppModel!

    init(previewer: LinkPreviewer) throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("lienzo-preview-tests-\(UUID().uuidString)", isDirectory: true)
        store = try LienzoStore(location: LibraryLocation(root: home))
        app = AppModel(library: LibraryModel(store: store))
        app.canvas.canvasSize = CGSize(width: 1200, height: 800)
        app.linkPreviewer = previewer
        defaultsSuite = "lienzo.preview-tests.\(UUID().uuidString)"
        app.previewQueue = LinkPreviewQueue(defaults: UserDefaults(suiteName: defaultsSuite)!)
    }

    func tearDown() async {
        app?.library.stop()
        weak let released = store
        app = nil
        store = nil
        // Preview tasks may hold the model for a moment: close the connections before deleting the files.
        _ = await eventually(timeout: 2) { released == nil }
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: home)
    }

    @discardableResult
    func makeBoard(_ title: String = "Enlaces") throws -> Board {
        let board = try store.write(actor: Actor.user) { try $0.createBoard(title: title) }.value.board
        app.library.refreshBoardList()
        app.open(boardId: board.id, recordHistory: true)
        return board
    }

    /// Waits until `condition` holds, letting the main actor run (async tests run as main-queue jobs, in
    /// which a nested run loop does not drain the main queue).
    func eventually(timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    /// Waits until no preview is loading.
    func waitForPreviews(file: StaticString = #filePath, line: UInt = #line) async {
        let done = await eventually { self.app.canvas.loadingPreviews.isEmpty }
        XCTAssertTrue(done, "the previews did not finish", file: file, line: line)
    }

    /// The card as stored now.
    func item(_ id: String) -> Item? { try? store.item(id) }

    /// Batches that changed `itemId` (in the change log).
    func batchIds(touching itemId: String) throws -> Set<String> {
        Set(try store.changes(since: 0, limit: 10_000).filter { $0.entityId == itemId }.map(\.batchId))
    }
}

@MainActor
final class LinkPreviewCA19Tests: XCTestCase {
    private var harness: PreviewHarness!
    /// Other libraries a test opened (torn down with the main one).
    private var others: [PreviewHarness] = []

    override func tearDown() async throws {
        await harness?.tearDown()
        harness = nil
        for other in others { await other.tearDown() }
        others = []
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }

    /// Pastes `url` on a fresh board with `cases` as the network and returns the created card (written at
    /// once, before its preview) after the preview landed.
    private func paste(_ url: String, cases: String..., file: StaticString = #filePath, line: UInt = #line) async throws -> Item {
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: try MultiFixtureTransport(
            cases.map { try FixtureTransport(directory: HTTPFixtures.directory($0)) })))
        try harness.makeBoard()
        let created = await app.insert([.url(url)], at: nil, splitLines: false, gesture: .paste)
        let card = try XCTUnwrap(created.first, "no card was created", file: file, line: line)
        await harness.waitForPreviews(file: file, line: line)
        return try XCTUnwrap(harness.item(card.id), file: file, line: line)
    }

    /// The card shows a stored preview image: an asset of this library whose file exists, drawn from
    /// the asset store (not the network).
    private func assertShowsStoredImage(_ item: Item, width: Int? = nil, height: Int? = nil,
                                        file: StaticString = #filePath, line: UInt = #line) async throws {
        let assetId = try XCTUnwrap(item.content.imageAssetId, "no stored preview image", file: file, line: line)
        let asset = try XCTUnwrap(try harness.store.asset(assetId), file: file, line: line)
        if let width { XCTAssertEqual(asset.width, width, file: file, line: line) }
        if let height { XCTAssertEqual(asset.height, height, file: file, line: line) }
        let info = try XCTUnwrap(app.document.linkPreviews[item.id], "the board does not know the preview files", file: file, line: line)
        let imageFile = try XCTUnwrap(info.imageFile, file: file, line: line)
        XCTAssertTrue(imageFile.isFileURL, file: file, line: line)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageFile.path), file: file, line: line)
        let image = await ImagePipeline.shared.image(for: imageFile, maxPixel: 512)
        XCTAssertNotNil(image, "the stored preview image does not decode", file: file, line: line)
    }

    // MARK: CA19 cases

    func test_CA19_youTubeVideoGetsTitleChannelAndStoredThumbnail() async throws {
        let video = try await paste("https://www.youtube.com/watch?v=dQw4w9WgXcQ", cases: "youtube")
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.content.title, "Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster)")
        XCTAssertEqual(video.content.channel, "Rick Astley")
        XCTAssertEqual(LinkDisplay.videoSource(video.content), "YouTube · Rick Astley")
        // maxresdefault 1280×720, stored downscaled to at most 1200 px.
        try await assertShowsStoredImage(video, width: 1200, height: 675)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Pegar video")
    }

    func test_CA19_youTubeShortFallsBackToHQThumbnail() async throws {
        let video = try await paste("https://www.youtube.com/shorts/0pBIn6zz394", cases: "youtube")
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.content.channel, "YouTube")
        XCTAssertEqual(video.content.imageURL, "https://i.ytimg.com/vi/0pBIn6zz394/hqdefault.jpg")
        try await assertShowsStoredImage(video, width: 480, height: 360)
    }

    func test_CA19_articleWithOpenGraphShowsImageTitleAndSite() async throws {
        let link = try await paste("https://github.com/apple/swift-argument-parser", cases: "github")
        XCTAssertEqual(link.kind, .link)
        XCTAssertEqual(link.content.title, "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift")
        XCTAssertEqual(link.content.siteName, "GitHub")
        XCTAssertEqual(link.content.contentType, "text/html")
        XCTAssertNotNil(link.content.summary)
        XCTAssertNil(link.content.iconAssetId, "a card with a preview image shows no site icon")
        try await assertShowsStoredImage(link, width: 1200, height: 600)
    }

    func test_CA19_pageBehindMetaRefreshAndRedirects() async throws {
        let link = try await paste("https://inkandswitch.com/local-first", cases: "inkandswitch")
        XCTAssertEqual(link.content.title, "Local-first software: You own your data, in spite of the cloud")
        XCTAssertEqual(link.content.imageURL, "https://www.inkandswitch.com/essay/local-first/cuneiform.jpg")
        XCTAssertEqual(link.content.url, "https://inkandswitch.com/local-first", "the card keeps the URL the user pasted")
        try await assertShowsStoredImage(link)
    }

    func test_CA19_arXivPDFShowsPaperTitleAuthorsAndFirstPage() async throws {
        let link = try await paste("https://arxiv.org/pdf/2306.00001", cases: "arxiv")
        XCTAssertEqual(link.content.title,
                       "TinyissimoYOLO: A Quantized, Low-Memory Footprint, TinyML Object Detection Network for Low Power Microcontrollers")
        XCTAssertEqual(link.content.summary, "Julian Moosmann, Marco Giordano, Christian Vogt, Michele Magno")
        XCTAssertEqual(link.content.siteName, "arXiv.org")
        XCTAssertEqual(link.content.contentType, "application/pdf")
        XCTAssertTrue(LinkDisplay.isPDF(link.content))
        // Page 1 rendered at 1200 px on its longer side.
        try await assertShowsStoredImage(link, width: 927, height: 1200)
    }

    func test_CA19_pageWithoutImageShowsSiteIconNextToTitle() async throws {
        let link = try await paste("https://en.wikipedia.org/wiki/Local-first_software", cases: "wikipedia")
        XCTAssertNil(link.content.imageAssetId)
        XCTAssertNil(link.content.imageURL)
        let iconId = try XCTUnwrap(link.content.iconAssetId, "no site icon was stored")
        XCTAssertEqual(try harness.store.asset(iconId)?.width, 160)
        let iconFile = try XCTUnwrap(app.document.linkPreviews[link.id]?.iconFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconFile.path))
        XCTAssertNil(app.document.linkPreviews[link.id]?.imageFile)
        let icon = await ImagePipeline.shared.image(for: iconFile, maxPixel: 256)
        XCTAssertNotNil(icon)
        XCTAssertFalse((link.content.title ?? "").isEmpty)
    }

    func test_CA19_botBlockedPageGetsDerivedTitleAndFavicon() async throws {
        let link = try await paste("https://www.amazon.com/Apple-MacBook-13-inch-256GB-Storage/dp/B08N5WRWNW", cases: "amazon")
        XCTAssertEqual(link.content.title, "Apple MacBook 13 inch 256GB Storage · amazon.com",
                       "a blocked page must not leave the bare URL as title")
        XCTAssertEqual(link.content.siteName, "www.amazon.com")
        let iconId = try XCTUnwrap(link.content.iconAssetId)
        XCTAssertEqual(try harness.store.asset(iconId)?.mime, "image/x-icon")
        XCTAssertNotNil(app.document.linkPreviews[link.id]?.iconFile)
    }

    func test_CA19_plainPDFTitleFromDocumentInfo() async throws {
        let link = try await paste("https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf", cases: "w3pdf")
        XCTAssertEqual(link.content.title, "Dummy PDF file")
        XCTAssertEqual(link.content.contentType, "application/pdf")
        try await assertShowsStoredImage(link, width: 848, height: 1200)
    }

    // MARK: Placeholder at once, preview in the same undo step

    func test_CA19_toolbarLinkAppearsAtOnceAndPreviewLandsInTheSameUndoStep() async throws {
        let gate = GatedTransport(try FixtureTransport(directory: HTTPFixtures.directory("github")))
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: gate))
        try harness.makeBoard()
        XCTAssertTrue(app.createLink(from: "github.com/apple/swift-argument-parser", kind: .link))

        // The card is on the canvas before any byte arrived: placeholder (URL, site = host), loading.
        let placeholder = try XCTUnwrap(app.document.items.first)
        XCTAssertEqual(placeholder.kind, .link)
        XCTAssertEqual(placeholder.content.url, "https://github.com/apple/swift-argument-parser")
        XCTAssertEqual(placeholder.content.siteName, "github.com")
        XCTAssertNil(placeholder.content.title)
        XCTAssertTrue(app.canvas.loadingPreviews.contains(placeholder.id))
        XCTAssertEqual(app.canvas.selection, [placeholder.id])

        gate.open()
        await harness.waitForPreviews()
        let filled = try XCTUnwrap(app.document.item(placeholder.id), "the board was not reloaded with the preview")
        XCTAssertEqual(filled.content.siteName, "GitHub")
        XCTAssertNotNil(filled.content.imageAssetId)
        XCTAssertNotNil(app.document.linkPreviews[placeholder.id]?.imageFile)

        // Card + preview = one batch = one ⌘Z.
        XCTAssertEqual(try harness.batchIds(touching: placeholder.id).count, 1)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Añadir enlace")
        app.undo()
        XCTAssertNil(app.document.item(placeholder.id))
        XCTAssertNil(harness.item(placeholder.id))
        // Redo brings the card back with its preview.
        app.redo()
        let redone = try XCTUnwrap(harness.item(placeholder.id))
        XCTAssertEqual(redone.content.title, filled.content.title)
        XCTAssertEqual(redone.content.imageAssetId, filled.content.imageAssetId)
    }

    func test_CA19_undoWhilePreviewLoadsRemovesTheCardAndThePreviewIsDropped() async throws {
        let gate = GatedTransport(try FixtureTransport(directory: HTTPFixtures.directory("github")))
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: gate))
        try harness.makeBoard()
        XCTAssertTrue(app.createLink(from: "https://github.com/apple/swift-argument-parser", kind: .link))
        let id = try XCTUnwrap(app.document.items.first?.id)
        app.undo()
        XCTAssertNil(app.document.item(id))
        let batchesBefore = try harness.store.batches(limit: 100).count

        gate.open()
        await harness.waitForPreviews()
        XCTAssertNil(harness.item(id), "a preview arriving after ⌘Z must not bring the card back")
        XCTAssertEqual(try harness.store.batches(limit: 100).count, batchesBefore, "nothing is written for an undone card")
        XCTAssertNil(app.statusMessage.flatMap { $0.style == .error ? $0 : nil }, "no error toast")
    }

    func test_CA19_pastingSeveralLinksFillsEveryPreviewInTheGestureBatch() async throws {
        harness = try PreviewHarness(previewer: try HTTPFixtures.previewer("github", "youtube", "wikipedia"))
        try harness.makeBoard()
        let created = await app.insert([.url("https://github.com/apple/swift-argument-parser"),
                                        .url("https://youtu.be/jNQXAC9IVRw"),
                                        .url("https://en.wikipedia.org/wiki/Alan_Turing")],
                                       at: CGPoint(x: 0, y: 0), splitLines: false, gesture: .paste)
        XCTAssertEqual(created.map(\.kind), [.link, .video, .link])
        await harness.waitForPreviews()
        let items = created.compactMap { harness.item($0.id) }
        XCTAssertEqual(items[0].content.siteName, "GitHub")
        XCTAssertEqual(items[1].content.title, "Me at the zoo")
        XCTAssertEqual(items[1].content.channel, "jawed")
        XCTAssertEqual(items[2].content.title, "Alan Turing - Wikipedia")
        XCTAssertTrue(items.allSatisfy { $0.content.imageAssetId != nil })
        let batches = try created.reduce(into: Set<String>()) { $0.formUnion(try harness.batchIds(touching: $1.id)) }
        XCTAssertEqual(batches.count, 1, "the three cards and their previews are one batch")
        XCTAssertEqual(app.library.undoStack.undoTitle, "Pegar 3 tarjetas")
    }

    // MARK: Actualizar vista previa

    func test_CA19_refreshPreviewReplacesItAsOneUndoableStep() async throws {
        harness = try PreviewHarness(previewer: try HTTPFixtures.previewer("github"))
        let board = try harness.makeBoard()
        let old = try harness.store.write(actor: Actor.user) {
            try $0.addLink(to: board.id, url: "https://github.com/apple/swift-argument-parser", title: "Título viejo",
                           placement: .at(x: 0, y: 0))
        }.value
        app.reloadCurrentBoard()
        app.refreshLinkPreview(old.id)
        XCTAssertTrue(app.canvas.loadingPreviews.contains(old.id))
        await harness.waitForPreviews()
        let refreshed = try XCTUnwrap(app.document.item(old.id))
        XCTAssertEqual(refreshed.content.title, "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift")
        XCTAssertNotNil(refreshed.content.imageAssetId)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Actualizar vista previa")
        XCTAssertEqual(try harness.store.batches(limit: 10).first?.intent, "Actualizar vista previa")

        app.undo()
        XCTAssertEqual(app.document.item(old.id)?.content.title, "Título viejo")
        XCTAssertNil(app.document.item(old.id)?.content.imageAssetId)
    }

    func test_CA19_refreshOfflineKeepsThePreviewAndSaysSo() throws {
        harness = try PreviewHarness(previewer: LinkPreviewer(isEnabled: false))
        let board = try harness.makeBoard()
        let link = try harness.store.write(actor: Actor.user) {
            try $0.addLink(to: board.id, url: "https://example.com/a", title: "Guardado", placement: .at(x: 0, y: 0))
        }.value
        app.reloadCurrentBoard()
        app.refreshLinkPreview(link.id)
        XCTAssertEqual(app.statusMessage?.text, "Sin conexión: no se puede actualizar la vista previa")
        XCTAssertEqual(harness.item(link.id)?.content.title, "Guardado")
        XCTAssertTrue(app.canvas.loadingPreviews.isEmpty)
    }

    /// The page still declares its image but downloading it times out: the core keeps the stored image and
    /// writes nothing new, and the app must say the image could not be downloaded, not "ya está al día".
    func test_CA19_refreshWhoseImageDownloadFailsSaysSoAndKeepsTheImage() async throws {
        let link = try await paste("https://github.com/apple/swift-argument-parser", cases: "github")
        let stored = try XCTUnwrap(link.content.imageAssetId)
        let fixtures = try FixtureTransport(directory: HTTPFixtures.directory("github"))
        let imageTimesOut = ScriptedTransport { request in
            if URLTools.host(of: request.url) == "opengraph.githubassets.com" {
                throw HTTPTransportError("timed out after 8 s", kind: .timeout)
            }
            return try await fixtures.send(request)
        }
        app.linkPreviewer = LinkPreviewer(transport: imageTimesOut)
        app.refreshLinkPreview(link.id)
        await harness.waitForPreviews()
        XCTAssertTrue(imageTimesOut.requests.contains { URLTools.host(of: $0.url) == "opengraph.githubassets.com" },
                      "the refresh must try the image again")
        XCTAssertEqual(harness.item(link.id)?.content.imageAssetId, stored, "the stored image is kept")
        let shown = await harness.eventually { self.app.statusMessage != nil }
        XCTAssertTrue(shown, "the refresh said nothing")
        XCTAssertEqual(app.statusMessage?.text, "No se pudo descargar la imagen; se mantiene la anterior")
        XCTAssertEqual(app.statusMessage?.style, .error)
    }

    func test_CA19_refreshMessages() {
        typealias R = AppModel.RefreshResult
        func message(_ results: R...) -> String? { AppModel.refreshMessage(results)?.text }
        let upToDate = R(changed: false, unread: false, imageFailed: false, hasStoredImage: true)
        XCTAssertEqual(message(upToDate), "La vista previa ya está al día")
        XCTAssertEqual(AppModel.refreshMessage([upToDate])?.style, .info)
        XCTAssertEqual(message(R(changed: false, unread: true, imageFailed: false, hasStoredImage: true)),
                       "No se pudo obtener la vista previa del enlace")
        let imageKept = R(changed: false, unread: false, imageFailed: true, hasStoredImage: true)
        XCTAssertEqual(message(imageKept), "No se pudo descargar la imagen; se mantiene la anterior")
        XCTAssertEqual(AppModel.refreshMessage([imageKept])?.style, .error)
        XCTAssertEqual(message(R(changed: true, unread: false, imageFailed: true, hasStoredImage: false)),
                       "No se pudo descargar la imagen de la vista previa", "the title changed but the image failed")
        XCTAssertNil(message(R(changed: true, unread: false, imageFailed: false, hasStoredImage: true)), "a refresh that worked needs no message")
        XCTAssertEqual(message(upToDate, imageKept), "No se pudo descargar la imagen; se mantiene la anterior", "several cards")
    }

    // MARK: Image URLs (paste / drop)

    /// An image URL whose host cannot be reached becomes a link card at once with its title from the URL:
    /// the preview does not ask the dead host again (one request in all, no favicon).
    func test_CA19_unreachableImageURLBecomesALinkWithoutAskingTheHostAgain() async throws {
        let url = "https://fotos.example.com/vacaciones/playa-del-norte.jpg"
        let dead = ScriptedTransport { request in
            throw HTTPTransportError("cannot connect to \(request.url)", kind: .unreachable)
        }
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: dead))
        try harness.makeBoard()
        let created = await app.insert([.url(url)], at: nil, splitLines: false, gesture: .paste)
        let card = try XCTUnwrap(created.first)
        XCTAssertEqual(card.kind, .link)
        await harness.waitForPreviews()
        XCTAssertEqual(dead.requests.map(\.url), [url], "the dead host was asked again")
        let filled = try XCTUnwrap(harness.item(card.id))
        XCTAssertEqual(filled.content.title, URLTools.readableTitle(url))
        XCTAssertEqual(filled.content.siteName, "fotos.example.com")
    }

    func test_CA19_imageURLDownloadKeepsToThePreviewBudget() async throws {
        // A redirect chain where every hop takes 0.3 s: with a 1 s budget the download gives up after a few hops
        // (not after 11 × the per-request timeout), and no request gets more time than is left.
        let slow = ScriptedTransport { request in
            try await Task.sleep(nanoseconds: 300_000_000)
            let n = Int(request.url.split(separator: "/").last.map { $0.filter(\.isNumber) } ?? "") ?? 0
            return HTTPResponse(status: 302, headers: ["location": "https://example.com/\(n + 1).png"])
        }
        let start = Date()
        let result = await AppModel.fetchImage("https://example.com/0.png",
                                               previewer: LinkPreviewer(timeout: 8, transport: slow, totalTimeout: 1))
        let elapsed = Date().timeIntervalSince(start)
        guard case .failed = result else { return XCTFail("expected a failed download, got \(result)") }
        XCTAssertLessThan(elapsed, 2, "the download ignored its budget")
        XCTAssertLessThanOrEqual(slow.requests.count, 4)
        XCTAssertTrue(slow.requests.allSatisfy { $0.timeout <= 1 }, "\(slow.requests.map(\.timeout))")
        let unreachable = await AppModel.fetchImage("https://fotos.example.com/a.png", previewer: LinkPreviewer(transport: ScriptedTransport { _ in
            throw HTTPTransportError("cannot resolve fotos.example.com", kind: .unreachable)
        }))
        guard case .unreachable(let origin) = unreachable else { return XCTFail("expected unreachable, got \(unreachable)") }
        XCTAssertEqual(origin, "https://fotos.example.com")
    }

    // MARK: Offline and `.lienzo`

    func test_CA19_previewsShowOfflineAfterALienzoRoundTrip() async throws {
        let link = try await paste("https://github.com/apple/swift-argument-parser", cases: "github")
        let inserted = await app.insert([.url("https://www.youtube.com/watch?v=dQw4w9WgXcQ")], at: nil, splitLines: false, gesture: .paste)
        let video = try XCTUnwrap(inserted.first)
        // No fixture for YouTube here: the derived preview (offline) still gives it a title.
        await harness.waitForPreviews()
        let boardId = try XCTUnwrap(app.navigation.currentBoardId)
        let data = try harness.store.exportArchive(boardId: boardId).encoded()

        // Another library, no network at all: the archive brings the stored images.
        let offline = try PreviewHarness(previewer: LinkPreviewer(isEnabled: false))
        others.append(offline)
        let file = offline.home.appendingPathComponent("enlaces.lienzo")
        try FileManager.default.createDirectory(at: offline.home, withIntermediateDirectories: true)
        try data.write(to: file)
        await offline.app.importArchives([file])
        let imported = offline.app.document.items
        let importedLink = try XCTUnwrap(imported.first { $0.kind == .link })
        XCTAssertNotEqual(importedLink.id, link.id)
        XCTAssertEqual(importedLink.content.title, link.content.title)
        XCTAssertEqual(importedLink.content.imageAssetId, link.content.imageAssetId, "same bytes, same asset id")
        let imageFile = try XCTUnwrap(offline.app.document.linkPreviews[importedLink.id]?.imageFile)
        XCTAssertTrue(imageFile.path.hasPrefix(offline.home.path), "the image is read from the importing library")
        XCTAssertTrue(FileManager.default.fileExists(atPath: imageFile.path))
        let decoded = await ImagePipeline.shared.image(for: imageFile, maxPixel: 256)
        XCTAssertNotNil(decoded)
        XCTAssertNotNil(imported.first { $0.kind == .video && $0.content.videoId == video.content.videoId })
    }

    // MARK: Pending previews

    func test_CA19_previewLeftPendingIsCompletedInItsBatchWhenTheAppStarts() async throws {
        harness = try PreviewHarness(previewer: try HTTPFixtures.previewer("github"))
        let board = try harness.makeBoard()
        // As the Share Extension leaves it when it closes before the page loaded: a placeholder card
        // in its batch and a queue entry.
        let written = try harness.store.write(actor: Actor.user, intent: "Guardar en Lienzo") {
            try $0.addLink(to: board.id, url: "https://github.com/apple/swift-argument-parser", placement: .at(x: 0, y: 0))
        }
        let batchId = try XCTUnwrap(written.batch?.id)
        app.previewQueue.add([written.value.id], batchId: batchId, library: app.library.libraryPath)

        app.resumePendingLinkPreviews()
        XCTAssertTrue(app.canvas.loadingPreviews.contains(written.value.id))
        await harness.waitForPreviews()
        let filled = try XCTUnwrap(harness.item(written.value.id))
        XCTAssertNotNil(filled.content.imageAssetId)
        XCTAssertEqual(try harness.batchIds(touching: filled.id), [batchId], "the preview joins the share batch")
        XCTAssertTrue(app.previewQueue.entries(library: app.library.libraryPath).isEmpty)

        // Nothing left to do the next time.
        app.resumePendingLinkPreviews()
        XCTAssertTrue(app.canvas.loadingPreviews.isEmpty)
    }

    func test_CA19_queueKeepsEntriesPerLibraryAndExpiresThem() {
        let suite = "lienzo.preview-queue.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = LinkPreviewQueue(defaults: defaults)
        let now = Date()
        queue.add(["a222222222", "b222222222"], batchId: "w222222222", library: "/lib/one", now: now)
        queue.add(["c222222222"], batchId: nil, library: "/lib/two", now: now.addingTimeInterval(-LinkPreviewQueue.maxAge - 1))
        XCTAssertEqual(queue.entries(library: "/lib/one", now: now).map(\.itemId), ["a222222222", "b222222222"])
        XCTAssertEqual(queue.entries(library: "/lib/two", now: now), [], "entries older than a day are dropped")
        queue.remove(["a222222222"], library: "/lib/one")
        XCTAssertEqual(queue.entries(library: "/lib/one", now: now).map(\.itemId), ["b222222222"])
        // Adding the same card again replaces its entry.
        queue.add(["b222222222"], batchId: "x222222222", library: "/lib/one", now: now)
        XCTAssertEqual(queue.entries(library: "/lib/one", now: now).map(\.batchId), ["x222222222"])
    }

    // MARK: Card rendering

    func test_CA19_cardStatesRender() throws {
        harness = try PreviewHarness(previewer: LinkPreviewer(isEnabled: false))
        let base = ItemContent(url: "https://arxiv.org/pdf/2306.00001", title: "TinyissimoYOLO", summary: "Julian Moosmann",
                               siteName: "arXiv.org", contentType: "application/pdf")
        XCTAssertTrue(LinkDisplay.isPDF(base))
        XCTAssertTrue(LinkDisplay.isPDF(ItemContent(url: "https://crafted.test/untitled.pdf")))
        XCTAssertFalse(LinkDisplay.isPDF(ItemContent(url: "https://example.com/pdf/guia")))
        XCTAssertFalse(LinkDisplay.isPDF(ItemContent(url: "https://example.com/a.pdf", contentType: "text/html")))
        XCTAssertEqual(LinkDisplay.videoSource(ItemContent(channel: "jawed")), "YouTube · jawed")
        XCTAssertEqual(LinkDisplay.videoSource(ItemContent()), "YouTube")
        let states: [(LinkCardView, String)] = [
            (LinkCardView(itemId: "i222222222", content: base, preview: nil, width: 280, scale: 1, isLoading: true), "loading"),
            (LinkCardView(itemId: "i222222222", content: base, preview: nil, width: 280, scale: 1), "pdf-no-image"),
            (LinkCardView(itemId: "i222222222", content: ItemContent(url: "https://www.amazon.com/x", title: "Apple MacBook · amazon.com"),
                          preview: LinkPreviewInfo(imageFile: nil, iconFile: nil), width: 280, scale: 1), "derived"),
        ]
        for (view, name) in states {
            let renderer = ImageRenderer(content: view.frame(width: 280).environment(app))
            renderer.scale = 2
            #if os(macOS)
            XCTAssertNotNil(renderer.nsImage, "rendering \(name) failed")
            #else
            XCTAssertNotNil(renderer.uiImage, "rendering \(name) failed")
            #endif
        }
    }
}

/// A card's remote `imageURL` (no stored copy: legacy cards, `--no-fetch` agent cards, imports) is drawn through
/// the link previewer's transport rules (`ImagePipeline.remoteData`): never from a private network address, at
/// most `LinkPreviewer.maxImageBytes`, redirects checked hop by hop. A `.lienzo` file or an agent's plan chooses
/// the `imageURL`, so opening a board must not send requests to the user's router or NAS.
final class RemoteCardImageTests: XCTestCase {
    /// A 4×4 PNG.
    private static let png: Data = {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }()

    func testPrivateNetworkImageURLsAreNeverRequested() async {
        let transport = ScriptedTransport { _ in HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: Self.png) }
        let pipeline = ImagePipeline(transport: transport, networkEnabled: true)
        for raw in ["http://192.168.1.1/cgi-bin/reboot.png", "http://127.0.0.1:8080/a.png", "http://[::1]/a.png", "http://nas.local/a.png",
                    "http://router/a.png", "http://169.254.169.254/latest/meta-data.png", "http://10.0.0.7/a.png"] {
            let image = await pipeline.image(for: URL(string: raw)!, maxPixel: 256)
            XCTAssertNil(image, raw)
            XCTAssertTrue(pipeline.hasFailed(URL(string: raw)!), raw)
        }
        XCTAssertTrue(transport.requests.isEmpty, "requests sent: \(transport.requests.map(\.url))")
    }

    func testRedirectToAPrivateAddressStopsBeforeTheSecondHop() async {
        let transport = ScriptedTransport { _ in
            HTTPResponse(status: 302, headers: ["location": "http://192.168.1.1/cgi-bin/reboot.png"])
        }
        let data = await ImagePipeline.remoteData("https://evil.example/pixel.png", transport: transport)
        XCTAssertNil(data)
        XCTAssertEqual(transport.requests.map(\.url), ["https://evil.example/pixel.png"])
    }

    func testPublicImageIsLoadedWithThePreviewRules() async throws {
        let transport = ScriptedTransport { request in
            if request.url.hasSuffix("/old.png") { return HTTPResponse(status: 301, headers: ["location": "/new.png"]) }
            return HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: Self.png)
        }
        let pipeline = ImagePipeline(transport: transport, networkEnabled: true)
        let image = await pipeline.image(for: URL(string: "https://cdn.example.com/old.png")!, maxPixel: 256)
        XCTAssertNotNil(image)
        XCTAssertEqual(transport.requests.map(\.url), ["https://cdn.example.com/old.png", "https://cdn.example.com/new.png"])
        for request in transport.requests {
            XCTAssertFalse(request.allowPrivateNetwork)
            XCTAssertEqual(request.maxBytes, LinkPreviewer.maxImageBytes)
            XCTAssertEqual(request.accept, LinkPreviewer.acceptImage)
            XCTAssertLessThanOrEqual(request.timeout, 8)
        }
    }

    func testOversizedImagesAndDisabledNetworkGiveNothing() async {
        let huge = ScriptedTransport { _ in
            HTTPResponse(status: 200, headers: ["content-type": "image/png"], body: Self.png + Data(count: LinkPreviewer.maxImageBytes))
        }
        let big = await ImagePipeline(transport: huge, networkEnabled: true).image(for: URL(string: "https://example.com/big.png")!, maxPixel: 256)
        XCTAssertNil(big, "an image over the 5 MB cap must not be drawn")
        XCTAssertEqual(huge.requests.first?.maxBytes, LinkPreviewer.maxImageBytes, "the body is cut at the cap, never read whole")

        let off = ScriptedTransport { _ in HTTPResponse(status: 200, body: Self.png) }
        let none = await ImagePipeline(transport: off, networkEnabled: false).image(for: URL(string: "https://example.com/a.png")!, maxPixel: 256)
        XCTAssertNil(none)
        XCTAssertTrue(off.requests.isEmpty)
    }
}
