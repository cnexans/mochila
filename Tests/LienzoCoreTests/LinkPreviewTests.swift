import XCTest
import Foundation
@testable import LienzoCore

/// In-memory transport: `url` (+ optional user agent) → response. Unknown URLs fail like a dead host.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Key: Hashable { var url: String; var ua: UserAgentKind? }
    var responses: [Key: HTTPResponse] = [:]
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    var requests: [HTTPRequest] { lock.lock(); defer { lock.unlock() }; return _requests }

    func on(_ url: String, ua: UserAgentKind? = nil, status: Int = 200, type: String? = nil, location: String? = nil, body: Data = Data()) {
        var headers: [String: String] = [:]
        if let type { headers["content-type"] = type }
        if let location { headers["location"] = location }
        responses[Key(url: url, ua: ua)] = HTTPResponse(status: status, headers: headers, body: body)
    }

    func on(_ url: String, html: String, type: String = "text/html; charset=utf-8") {
        on(url, type: type, body: Data(html.utf8))
    }

    private func log(_ r: HTTPRequest) { lock.lock(); _requests.append(r); lock.unlock() }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        log(request)
        guard var r = responses[Key(url: request.url, ua: request.userAgent)] ?? responses[Key(url: request.url, ua: nil)] else {
            throw HTTPTransportError("no route to \(request.url)")
        }
        if r.body.count > request.maxBytes { r.body = r.body.prefix(request.maxBytes); r.truncated = true }
        return r
    }
}

final class LinkPreviewTests: LienzoTestCase {
    func previewer(_ t: StubTransport) -> LinkPreviewer { LinkPreviewer(isEnabled: true, transport: t) }

    func page(title: String, image: String? = nil, extra: String = "") -> String {
        "<html><head><meta property=\"og:title\" content=\"\(title)\">"
            + (image.map { "<meta property=\"og:image\" content=\"\($0)\">" } ?? "") + extra + "</head><body></body></html>"
    }

    // MARK: create → fill as one undo step

    func test_fillContinuingTheCreationBatch_isOneUndoStep() async throws {
        let b = try makeBoard("Enlaces")
        let t = StubTransport()
        t.on("https://ex.com/a", html: page(title: "Página A", image: "/i.png"))
        t.on("https://ex.com/i.png", type: "image/png", body: pngData(width: 400, height: 300))

        let created = try store.write(actor: user, intent: "Pegar enlace") { try $0.addLink(to: b.id, url: "https://ex.com/a") }
        let batch = try XCTUnwrap(created.batch)
        XCTAssertNil(created.value.content.title)

        let outcome = try await store.fillLinkPreview(itemId: created.value.id, actor: user, continuing: batch.id, using: previewer(t))
        XCTAssertEqual(outcome.batch?.id, batch.id)
        XCTAssertNil(outcome.skipped)
        let item = try XCTUnwrap(outcome.item)
        XCTAssertEqual(item.content.title, "Página A")
        XCTAssertEqual(item.content.imageURL, "https://ex.com/i.png")
        let asset = try XCTUnwrap(try store.asset(try XCTUnwrap(item.content.imageAssetId)))
        XCTAssertEqual(asset.width, 400)

        XCTAssertEqual(try store.batches(boardId: b.id).filter { $0.id == batch.id }.count, 1)
        XCTAssertEqual(try store.changes(inBatch: batch.id).count, 2, "create + preview, same batch")
        XCTAssertEqual(try store.batch(batch.id)?.intent, "Pegar enlace", "continuing keeps the batch's intent")

        try store.write(actor: user) { try $0.undoBatch(batch.id) }
        XCTAssertNil(try store.item(created.value.id), "one undo removes card and preview")

        // Undone meanwhile: the late preview is dropped instead of resurrecting anything.
        let late = try store.writeLinkPreview(itemId: created.value.id, preview: try XCTUnwrap(outcome.preview), actor: user,
                                              continuing: batch.id)
        XCTAssertEqual(late.skipped, "batch_undone")
        XCTAssertEqual(late.changeCount, 0)
    }

    func test_continuingAnUndoneBatch_throwsConflict_andANewIdStartsABatch() throws {
        let b = try makeBoard("B")
        let r = try store.write(actor: user) { try $0.addNote(to: b.id, text: "x") }
        let id = try XCTUnwrap(r.batch?.id)
        try store.write(actor: user) { try $0.undoBatch(id) }
        assertLienzoError(.conflict) {
            try self.store.write(actor: self.user, continuing: id) { try $0.addNote(to: b.id, text: "y") }
        }
        let fresh = IDGenerator.make()
        let w = try store.write(actor: user, continuing: fresh) { try $0.addNote(to: b.id, text: "z") }
        XCTAssertEqual(w.batch?.id, fresh)
    }

    func test_fill_keepsWhatTheCardHas_refreshReplaces_derivedNeverLoses() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        t.on("https://ex.com/a", html: page(title: "Título web", extra: "<meta name=\"description\" content=\"Resumen web\">"))
        let card = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://ex.com/a", title: "Mío") }.value
        XCTAssertEqual(card.content.siteName, "ex.com", "placeholder site name = host")

        let filled = try await store.fillLinkPreview(itemId: card.id, actor: user, using: previewer(t))
        XCTAssertEqual(filled.item?.content.title, "Mío", "fill keeps the given title")
        XCTAssertEqual(filled.item?.content.summary, "Resumen web")
        XCTAssertEqual(filled.item?.content.siteName, "ex.com", "no og:site_name: host")

        let refreshed = try await store.fillLinkPreview(itemId: card.id, actor: user, mode: .refresh, using: previewer(t))
        XCTAssertEqual(refreshed.item?.content.title, "Título web")

        // The page loses its description: refresh clears it.
        t.on("https://ex.com/a", html: page(title: "Título web"))
        let cleared = try await store.fillLinkPreview(itemId: card.id, actor: user, mode: .refresh, using: previewer(t))
        XCTAssertNil(cleared.item?.content.summary)

        // Offline: a derived preview only fills gaps.
        t.responses.removeAll()
        let offline = try await store.fillLinkPreview(itemId: card.id, actor: user, mode: .refresh, using: previewer(t))
        XCTAssertEqual(offline.preview?.source, .derived)
        XCTAssertEqual(offline.item?.content.title, "Título web")
        XCTAssertEqual(offline.skipped, "unchanged")
    }

    func test_fill_skipsDeletedCards_otherURLs_andDisabledPreviewer() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        t.on("https://ex.com/a", html: page(title: "A"))
        let card = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://ex.com/a") }.value
        let preview = try await XCTUnwrapAsync(await previewer(t).preview("https://ex.com/a"))

        try store.write(actor: user) { try $0.editItem(card.id, ItemPatch(url: "https://ex.com/b")) }
        let moved = try store.writeLinkPreview(itemId: card.id, preview: preview, actor: user)
        XCTAssertEqual(moved.skipped, "url_changed")

        try store.write(actor: user) { try $0.delete([card.id]) }
        let gone = try store.writeLinkPreview(itemId: card.id, preview: preview, actor: user)
        XCTAssertEqual(gone.skipped, "deleted")

        let other = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://ex.com/a") }.value
        let disabled = try await store.fillLinkPreview(itemId: other.id, actor: user, using: LinkPreviewer(isEnabled: false, transport: t))
        XCTAssertEqual(disabled.skipped, "disabled")
        XCTAssertTrue(t.requests.filter { $0.url == "https://ex.com/a" }.count == 1, "a disabled previewer makes no request")
    }

    func test_fillLinkPreviews_severalCardsInOneWrite() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        for i in 0..<6 { t.on("https://ex.com/\(i)", html: page(title: "P\(i)")) }
        let created = try store.write(actor: agent, intent: "lote") { w in
            try (0..<6).map { try w.addLink(to: b.id, url: "https://ex.com/\($0)").id }
        }
        let outcomes = try await store.fillLinkPreviews(itemIds: created.value, actor: agent, continuing: created.batch?.id,
                                                        using: previewer(t))
        XCTAssertEqual(outcomes.map { $0.item?.content.title }, (0..<6).map { "P\($0)" })
        XCTAssertTrue(outcomes.allSatisfy { $0.batch?.id == created.batch?.id })
        XCTAssertEqual(try store.changes(inBatch: try XCTUnwrap(created.batch?.id)).count, 12)
    }

    func test_linkBecomesVideo_whenItsPreviewIsYouTube() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        t.on(YouTube.oEmbedURL("dQw4w9WgXcQ"), type: "application/json",
             body: Data(#"{"title":"Vídeo","author_name":"Canal"}"#.utf8))
        t.on(YouTube.thumbnailURL("dQw4w9WgXcQ"), type: "image/jpeg", body: pngData(width: 480, height: 360))
        let preview = try await XCTUnwrapAsync(await previewer(t).preview("https://youtu.be/dQw4w9WgXcQ"))
        XCTAssertEqual(preview.kind, .video)
        XCTAssertEqual(preview.imageURL, YouTube.thumbnailURL("dQw4w9WgXcQ"), "maxresdefault missing → hqdefault")
        XCTAssertEqual(t.requests.map(\.url), [YouTube.oEmbedURL("dQw4w9WgXcQ"), YouTube.maxResThumbnailURL("dQw4w9WgXcQ"),
                                               YouTube.thumbnailURL("dQw4w9WgXcQ")])
        let card = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://youtu.be/dQw4w9WgXcQ") }.value
        XCTAssertEqual(card.kind, .video)
        let out = try store.writeLinkPreview(itemId: card.id, preview: preview, actor: user)
        XCTAssertEqual(out.item?.content.title, "Vídeo")
        XCTAssertEqual(out.item?.content.channel, "Canal")
        XCTAssertNotNil(out.item?.content.imageAssetId)
    }

    // MARK: Previewer

    func test_requestsCarryUserAgentAcceptAndLanguage() async throws {
        let t = StubTransport()
        t.on("https://ex.com/", html: page(title: "Raíz"))
        _ = await previewer(t).preview("https://EX.com")
        let r = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(r.url, "https://ex.com/", "scheme/host lowercased, empty path = /")
        XCTAssertEqual(r.userAgent, .default)
        XCTAssertTrue(r.headers["User-Agent"]?.contains("Lienzo/") ?? false)
        XCTAssertEqual(r.headers["Accept"], LinkPreviewer.acceptHTML)
        XCTAssertEqual(r.headers["Accept-Language"], "es-ES,es;q=0.9,en;q=0.8")
        XCTAssertEqual(r.maxBytes, LinkPreviewer.maxPageBytes)
    }

    func test_botWall_retriesOnceWithABrowserUserAgent() async throws {
        let t = StubTransport()
        t.on("https://shop.ex.com/item", ua: .default, status: 200, type: "text/html",
             body: Data("<title>Robot Check</title><form action=\"/errors/validateCaptcha\"></form>".utf8))
        t.on("https://shop.ex.com/item", ua: .browser, status: 200, type: "text/html",
             body: Data("<title>Robot Check</title><p>automated access</p>".utf8))
        t.on("https://shop.ex.com/favicon.ico", type: "image/png", body: pngData(width: 32, height: 32))
        let p = try await XCTUnwrapAsync(await previewer(t).preview("https://shop.ex.com/item"))
        XCTAssertEqual(p.source, .derived)
        XCTAssertEqual(p.title, "Item · shop.ex.com")
        XCTAssertNotNil(p.icon)
        XCTAssertFalse(p.didFetch)
        XCTAssertEqual(t.requests.map(\.userAgent), [.default, .browser, .browser])
    }

    func test_bigImage_isDownscaledTo1200_andTooBigIsDropped() async throws {
        let t = StubTransport()
        t.on("https://ex.com/a", html: page(title: "A", image: "big.png"))
        t.on("https://ex.com/big.png", type: "image/png", body: pngData(width: 2400, height: 1200))
        let p = try await XCTUnwrapAsync(await previewer(t).preview("https://ex.com/a"))
        let image = try XCTUnwrapAsync(p.image)
        XCTAssertEqual([image.width, image.height], [1200, 600])
        XCTAssertTrue(image.reencoded)
        XCTAssertEqual(AssetInspector.imageSize(of: image.data)?.width, 1200)

        var huge = pngData(width: 10, height: 10)
        huge.append(Data(count: LinkPreviewer.maxImageBytes))
        t.on("https://ex.com/big.png", type: "image/png", body: huge)
        t.on("https://ex.com/favicon.ico", type: "image/png", body: pngData(width: 16, height: 16))
        let q = try await XCTUnwrapAsync(await previewer(t).preview("https://ex.com/a"))
        XCTAssertNil(q.image, "over 5 MB: not downloaded")
        XCTAssertNil(q.imageURL)
        XCTAssertNotNil(q.icon, "falls back to the site icon")
    }

    func test_disabledPreviewer_andNonHTTP_returnNil() async {
        let t = StubTransport()
        let off = await LinkPreviewer(isEnabled: false, transport: t).preview("https://ex.com")
        XCTAssertNil(off)
        let ftp = await previewer(t).preview("ftp://ex.com/x")
        XCTAssertNil(ftp)
        XCTAssertTrue(t.requests.isEmpty)
    }

    func test_fixtureTransport_matchesByURLAndUserAgent() async throws {
        let dir = home.appendingPathComponent("fx", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("hola".utf8).write(to: dir.appendingPathComponent("001.txt"))
        let doc = #"{"exchanges":[{"url":"https://a.test/","ua":"browser","status":200,"headers":{"content-type":"text/plain"},"body":"001.txt"},{"url":"https://a.test/x","error":"timed out"}]}"#
        try Data(doc.utf8).write(to: dir.appendingPathComponent("exchanges.json"))
        let t = try FixtureTransport(directory: dir)
        let ok = try await t.send(HTTPRequest(url: "https://a.test/", userAgent: .browser, accept: "*/*", maxBytes: 2, timeout: 1))
        XCTAssertEqual(ok.status, 200)
        XCTAssertEqual(ok.body, Data("ho".utf8))
        XCTAssertTrue(ok.truncated)
        XCTAssertEqual(ok.mimeType, "text/plain")
        do {
            _ = try await t.send(HTTPRequest(url: "https://a.test/", userAgent: .default, accept: "*/*", maxBytes: 10, timeout: 1))
            XCTFail("the exchange is only for the browser agent")
        } catch {}
        do {
            _ = try await t.send(HTTPRequest(url: "https://a.test/x", userAgent: .default, accept: "*/*", maxBytes: 10, timeout: 1))
            XCTFail("recorded error")
        } catch {}
        XCTAssertEqual(t.requests.count, 3)
    }

    // MARK: Archive

    func test_archive_carriesPreviewAssets_andImportDropsMissingOnes() throws {
        let b = try makeBoard("B")
        let image = try store.importAsset(data: pngData(width: 300, height: 200), originalName: "og.png", requireImage: true)
        let icon = try store.importAsset(data: pngData(width: 32, height: 32), originalName: "icon.png", requireImage: true)
        let link = try store.write(actor: user) { w -> Item in
            var spec = NewItem.link("https://ex.com/a", title: "A", metadata: nil, placement: .auto)
            spec.content.imageAssetId = image.id
            spec.content.iconAssetId = icon.id
            return try w.addItem(to: b.id, spec)
        }.value
        XCTAssertEqual(link.content.imageAssetId, image.id)

        let archive = try store.exportArchive(boardId: b.id, withChildren: false, includeAssetData: true)
        XCTAssertEqual(archive.assets.map(\.id), [image.id, icon.id])
        XCTAssertTrue(archive.assets.allSatisfy { $0.data != nil })

        let other = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: other) }
        let target = try LienzoStore(home: other)
        target.postsNotifications = false
        var partial = try LienzoArchive.decode(try archive.encoded())
        partial.assets.removeAll { $0.id == icon.id }
        let r = try target.write(actor: user) { try $0.importArchive(partial, parentId: nil) }.value
        let imported = try XCTUnwrap(try target.items(in: r.rootBoardId).first)
        XCTAssertEqual(imported.content.imageAssetId, image.id)
        XCTAssertNil(imported.content.iconAssetId, "icon not in the archive: dropped, not dangling")
        XCTAssertEqual(try target.assetData(image.id), try store.assetData(image.id))
    }
}

/// `XCTUnwrap` for values produced by `await` expressions.
func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
