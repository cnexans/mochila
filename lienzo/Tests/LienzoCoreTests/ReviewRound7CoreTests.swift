import XCTest
import Foundation
@testable import LienzoCore

/// Review round 7 of link previews: image bombs, CMap entry counts, render work, Adobe one-byte CMaps, mixed DNS answers,
/// remote image imports under the previewer's rules, re-pointed video cards, typed titles on refresh, removed YouTube
/// videos and summaries that repeat the title. (Results shared with Kotlin are pinned by conformance s19.)
final class ReviewRound7CoreTests: LienzoTestCase {
    static let round7 = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("conformance/http/round7", isDirectory: true)

    func fixture(_ name: String) throws -> Data { try Data(contentsOf: Self.round7.appendingPathComponent(name)) }
    func previewer(_ t: HTTPTransport) -> LinkPreviewer { LinkPreviewer(isEnabled: true, transport: t) }

    // MARK: Image bombs (high)

    /// Finding: a 2.4 MB one-bit PNG declaring 140000 × 140000 pixels took 37 s and a 19.6 GB footprint to "downscale".
    /// Images declaring more than `maxSourcePixels` are never decoded for a preview.
    func testImageBombIsNeverDecodedForAPreview() throws {
        let bomb = try fixture("bomba.png")
        let size = try XCTUnwrap(AssetInspector.imageSize(of: bomb))
        XCTAssertEqual(size.width * size.height, 144_000_000)
        XCTAssertFalse(PreviewImaging.fitsDecodeBudget(width: size.width, height: size.height))
        let before = ReviewRound6CoreTests.footprint()
        let start = Date()
        XCTAssertNil(PreviewImaging.downscale(bomb))
        XCTAssertNil(LinkPreviewer.previewImage(bomb, sourceURL: "https://r7.test/bomba.png"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertLessThan(ReviewRound6CoreTests.footprint() - before, 64 << 20)
        // Within the budget (8192 × 8192 = 64 Mi exactly) still decodes.
        XCTAssertTrue(PreviewImaging.fitsDecodeBudget(width: 8192, height: 8192))
        XCTAssertFalse(PreviewImaging.fitsDecodeBudget(width: 8193, height: 8192))
        XCTAssertFalse(PreviewImaging.fitsDecodeBudget(width: Int.max, height: 2))
        XCTAssertNotNil(LinkPreviewer.previewImage(pngData(width: 2400, height: 100), sourceURL: "https://a.test/x.png"))
    }

    /// The same bomb as an image card: refused before it is stored (no orphan asset); ordinary images still import.
    func testImageCardRefusesImagesPastThePixelBudget() throws {
        let bomb = try fixture("bomba.png")
        do {
            try store.importAsset(data: bomb, originalName: "bomba.png", requireImage: true)
            XCTFail("an image past maxImagePixels must be refused")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .invalid)
            XCTAssertEqual(e.message, "bomba.png is too large: 12000×12000 pixels (at most 134 megapixels)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.assetURL(AssetInspector.sha256(bomb)).path))
        XCTAssertTrue(AssetInspector.fitsImageBudget(width: 11648, height: 8736), "a 100-megapixel photo fits")
        XCTAssertNoThrow(try store.importAsset(data: pngData(width: 30, height: 20), originalName: "p.png", requireImage: true))
    }

    // MARK: CMap entries (high)

    /// Finding: a 59 KB PDF whose ToUnicode bfranges each create 65 536 entries used more than 4 GB in 20 s. A CMap now
    /// creates at most `maxCMapEntries` entries (parsing stops at the first one past it), a document `maxCMapTotalEntries`.
    func testCMapRangesStopAtTheEntryBudget() throws {
        let start = Date()
        let before = ReviewRound6CoreTests.footprint()
        let info = try XCTUnwrap(PreviewImaging.pdf(try fixture("cmap-rangos.pdf")))
        XCTAssertEqual(info.firstLine, "Hola mundo")
        XCTAssertFalse(info.renderable, "a CMap cut at its budget is hostile: no render (some renderers expand it whole)")
        XCTAssertNil(info.image)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertLessThan(ReviewRound6CoreTests.footprint() - before, 200 << 20)

        var d = PDFTextCollector.FontDecoder()
        let ranges = (1...3).map { String(format: "<%08X> <%08X> <0041>", $0 << 16, ($0 << 16) | 0xFFFF) }.joined(separator: "\n")
        let created = d.parseCMap("1 beginbfchar <41> <0042> endbfchar 3 beginbfrange \(ranges) endbfrange", composite: true)
        XCTAssertEqual(created, 1, "the first range would pass 65 536 entries: parsing stops before it")
        XCTAssertEqual(d.map.count, 1)
        XCTAssertTrue(d.cut)
        var e = PDFTextCollector.FontDecoder()
        XCTAssertEqual(e.parseCMap("1 beginbfrange <0000> <FFFF> <0041> endbfrange 1 beginbfchar <41> <0042> endbfchar",
                                   composite: true), 65_536, "a full range fits; the bfchar after it does not")
        XCTAssertTrue(e.cut)
        var whole = PDFTextCollector.FontDecoder()
        whole.parseCMap("1 beginbfrange <0000> <FFFF> <0041> endbfrange", composite: true)
        XCTAssertFalse(whole.cut, "exactly the budget is not a cut")
        var f = PDFTextCollector.FontDecoder()
        XCTAssertEqual(f.parseCMap("1 beginbfrange <00> <0F> <0041> endbfrange", composite: false, maxEntries: 10), 0,
                       "a range is taken whole or not at all")
    }

    // MARK: Render work (high)

    /// Finding: a 24–255 KB PDF within the byte budget took minutes of CPU to render (half a million full-page strokes).
    /// A page drawing more than `maxRenderOperators` operators (forms counted each time they are drawn) is not rendered;
    /// its first line is still read, fast.
    func testPagesThatDrawTooMuchAreNotRendered() throws {
        for (name, line, rendered) in [("trazos.pdf", "Hola trazos", false), ("formulario-trazos.pdf", "Formulario de trazos", false),
                                       ("dibujo.pdf", "Un dibujo", true)] {
            let start = Date()
            let info = try XCTUnwrap(PreviewImaging.pdf(try fixture(name)), name)
            XCTAssertEqual(info.firstLine, line, name)
            XCTAssertEqual(info.renderable, rendered, name)
            XCTAssertEqual(info.image != nil, rendered, name)
            XCTAssertLessThan(Date().timeIntervalSince(start), 3, name)
        }
        // `render: false` reads the text only; `renderFirstPage` draws it afterwards.
        let data = try fixture("dibujo.pdf")
        let text = try XCTUnwrap(PreviewImaging.pdf(data, render: false))
        XCTAssertNil(text.image)
        XCTAssertTrue(text.renderable)
        let page = try XCTUnwrap(PreviewImaging.renderFirstPage(data))
        XCTAssertEqual([page.width, page.height], [927, 1200])
    }

    /// A step that runs past its time is abandoned (the preview goes on without its result).
    func testDetachedWorkIsAbandonedAtItsDeadline() async {
        let start = Date()
        let late: Int? = await LinkPreviewer.detached(within: 0.2) { Thread.sleep(forTimeInterval: 2); return 1 }
        XCTAssertNil(late)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        let quick: Int? = await LinkPreviewer.detached(within: 5) { 7 }
        XCTAssertEqual(quick, 7)
    }

    // MARK: Adobe one-byte CMaps (medium)

    /// Finding: Adobe PDF Library writes `<0000> <FFFF>` as the codespace of one-byte Type 1 fonts; codes were read two
    /// bytes at a time and nothing decoded (the IPCC report fell back to its URL). Simple fonts always use one byte.
    func testSimpleFontsReadOneByteCodesWhateverTheCodespace() throws {
        let info = try XCTUnwrap(PreviewImaging.pdf(try fixture("adobe.pdf")))
        XCTAssertEqual(info.firstLine, "CLIMATE CHANGE 2023")
        var simple = PDFTextCollector.FontDecoder()
        simple.parseCMap("1 begincodespacerange <0000> <FFFF> endcodespacerange 1 beginbfrange <41> <43> <0061> endbfrange", composite: false)
        XCTAssertEqual(simple.decode(Array("ABC".utf8)), "abc")
        var composite = PDFTextCollector.FontDecoder()
        composite.parseCMap("1 begincodespacerange <0000> <FFFF> endcodespacerange 1 beginbfchar <0041> <0061> endbfchar", composite: true)
        XCTAssertEqual(composite.decode([0x00, 0x41]), "a", "a composite font keeps the codespace's width")
    }

    // MARK: Private network by DNS (medium)

    /// Finding: a public name whose DNS answer also held 127.0.0.1 unlocked loopback for the whole preview. Only a name
    /// whose every address is private is on the user's network.
    func testMixedDNSAnswerDoesNotUnlockThePrivateNetwork() async throws {
        let t = try FixtureTransport(directory: Self.round7)
        let p = try await XCTUnwrapAsync(await previewer(t).preview("https://evil.test/articulo"))
        XCTAssertNil(p.image)
        XCTAssertFalse(t.requests.contains { $0.url.contains("127.0.0.1") }, "\(t.requests.map(\.url))")
        let deadline = Date().addingTimeInterval(5)
        final class Hosts: HTTPTransport, @unchecked Sendable {
            let answer: [[UInt8]]?
            init(_ a: [[UInt8]]?) { answer = a }
            func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw HTTPTransportError("offline") }
            func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? { answer }
        }
        for (answer, expected) in [([[10, 0, 0, 5]], true), ([[10, 0, 0, 5], [100, 64, 1, 2]], true), ([[93, 184, 216, 34], [127, 0, 0, 1]], false),
                                   ([], false)] as [([[UInt8]], Bool)] {
            let on = await previewer(Hosts(answer)).isOnPrivateNetwork("https://intranet.example.com/", deadline: deadline)
            XCTAssertEqual(on, expected, "\(answer)")
        }
    }

    // MARK: Remote image imports (medium)

    /// Finding: `add image <url>` used URLSession.shared: no size cap, transparent gzip, redirects anywhere, no fixtures. It
    /// now goes through `LinkPreviewer.download`.
    func testRemoteImageImportUsesThePreviewerRules() async throws {
        let t = try FixtureTransport(directory: Self.round7)
        let asset = try await store.importAsset(remoteURL: URL(string: "https://r7.test/a.png")!, using: previewer(t), requireImage: true)
        XCTAssertEqual(asset.mime, "image/png")
        XCTAssertEqual(asset.originalName, "a.png")
        XCTAssertEqual([asset.width, asset.height], [40, 30])
        // A redirect to loopback is refused without a request.
        do {
            _ = try await store.importAsset(remoteURL: URL(string: "https://r7.test/foto-redirigida.png")!, using: previewer(t), requireImage: true)
            XCTFail("a redirect to a private address must be refused")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .network)
            XCTAssertTrue(e.message.contains("refused"), e.message)
        }
        XCTAssertFalse(t.requests.contains { $0.url.contains("127.0.0.1") })
        // Too large: cut at maxImageBytes, never read whole.
        let stub = StubTransport()
        stub.on("https://a.test/enorme.png", type: "image/png", body: Data(count: LinkPreviewer.maxImageBytes + 1))
        do {
            _ = try await store.importAsset(remoteURL: URL(string: "https://a.test/enorme.png")!, using: previewer(stub), requireImage: true)
            XCTFail("a body past maxImageBytes must fail")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .network)
            XCTAssertEqual(e.hint, "download the image and pass its file path")
        }
        XCTAssertEqual(stub.requests.first?.maxBytes, LinkPreviewer.maxImageBytes)
        XCTAssertEqual(stub.requests.first?.accept, LinkPreviewer.acceptImage)
        // Disabled previewer: a clear network error.
        do {
            _ = try await store.importAsset(remoteURL: URL(string: "https://a.test/x.png")!, using: LinkPreviewer(isEnabled: false, transport: stub))
            XCTFail("disabled")
        } catch let e as LienzoError { XCTAssertEqual(e.code, .network) }
        XCTAssertTrue(try store.assets().allSatisfy { $0.id == asset.id })
    }

    /// The gzip bomb through the real transport: refused when its headers arrive (a 1 MB gzip of 1 GiB used 2.3 GB before).
    func testRemoteImageGzipBombIsRefusedFast() async throws {
        let zeros = Data(count: 64 * 1024 * 1024)
        let deflated = try (zeros as NSData).compressed(using: .zlib) as Data
        let server = try LocalHTTPServer(response: LocalHTTPServer.response(
            headers: ["Content-Type": "image/png", "Content-Encoding": "deflate"], body: deflated))
        defer { server.stop() }
        let start = Date()
        let before = ReviewRound6CoreTests.footprint()
        do {
            _ = try await store.importAsset(remoteURL: URL(string: "http://127.0.0.1:\(server.port)/foto.png")!,
                                            using: LinkPreviewer(isEnabled: true, transport: URLSessionTransport()), requireImage: true)
            XCTFail("the bomb must be refused")
        } catch let e as LienzoError {
            XCTAssertEqual(e.code, .network, e.message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertLessThan(ReviewRound6CoreTests.footprint() - before, 300 << 20)
    }

    // MARK: Card edits and refresh (medium / low)

    /// Finding: pointing a video card at another video kept the old video's title.
    func testVideoURLChangeClearsTheOldTitle() throws {
        let board = try makeBoard("V")
        let v = try store.write(actor: user) { try $0.addLink(to: board.id, url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", title: "Rick") }.value
        let moved = try store.write(actor: agent) { try $0.editItem(v.id, ItemPatch(url: "https://youtu.be/jNQXAC9IVRw")) }.value
        XCTAssertNil(moved.content.title)
        XCTAssertEqual(moved.content.videoId, "jNQXAC9IVRw")
        let named = try store.write(actor: agent) { try $0.editItem(v.id, ItemPatch(title: "Zoo", url: "https://youtu.be/dQw4w9WgXcQ")) }.value
        XCTAssertEqual(named.content.title, "Zoo", "a title in the same patch wins")
        let same = try store.write(actor: agent) { try $0.editItem(v.id, ItemPatch(url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")) }.value
        XCTAssertEqual(same.content.title, "Zoo", "the same video keeps its title")
    }

    /// Finding: "Actualizar vista previa" overwrote a title typed by hand. A typed title is marked (`titleEdited`) and kept
    /// by a refresh, which still replaces the rest; clearing it lets the page's title back.
    func testRefreshKeepsATypedTitle() async throws {
        let board = try makeBoard("R")
        let t = try FixtureTransport(directory: Self.round7)
        let card = try store.write(actor: user) { try $0.addLink(to: board.id, url: "https://r7.test/pagina-a") }
        _ = try await store.fillLinkPreview(itemId: card.value.id, actor: user, continuing: card.batch?.id, using: previewer(t))
        let typed = try store.write(actor: user) { try $0.editItem(card.value.id, ItemPatch(title: "Mío", summary: "a mano")) }.value
        XCTAssertEqual(typed.content.titleEdited, true)
        let refreshed = try await store.fillLinkPreview(itemId: card.value.id, actor: user, mode: .refresh, using: previewer(t))
        XCTAssertEqual(refreshed.item?.content.title, "Mío")
        XCTAssertEqual(refreshed.item?.content.summary, "Primera página.", "the other fields are fetched again")
        let cleared = try store.write(actor: user) { try $0.editItem(card.value.id, ItemPatch(title: "")) }.value
        XCTAssertNil(cleared.content.titleEdited)
        let again = try await store.fillLinkPreview(itemId: card.value.id, actor: user, mode: .refresh, using: previewer(t))
        XCTAssertEqual(again.item?.content.title, "Página A")
        // A new URL drops the mark with the title.
        _ = try store.write(actor: user) { try $0.editItem(card.value.id, ItemPatch(title: "Otra")) }
        let moved = try store.write(actor: user) { try $0.editItem(card.value.id, ItemPatch(url: "https://r7.test/pagina-b")) }.value
        XCTAssertNil(moved.content.title)
        XCTAssertNil(moved.content.titleEdited)
    }

    // MARK: Small ones (low)

    func testRemovedYouTubeVideoGetsADerivedTitle() async throws {
        let t = try FixtureTransport(directory: Self.round7)
        let p = try await XCTUnwrapAsync(await previewer(t).preview("https://www.youtube.com/watch?v=aaaaaaaaaaa"))
        XCTAssertEqual(p.title, "Video de YouTube · aaaaaaaaaaa")
        XCTAssertEqual(p.kind, .video)
    }

    func testSummaryEqualToTheTitleIsDropped() {
        let m = HTMLMetadata.parse(html: "<meta property=og:title content='Producto  X'><meta property=og:description content='Producto X'>", baseURL: nil)
        XCTAssertEqual(m.title, "Producto X")
        XCTAssertNil(m.summary)
        let other = HTMLMetadata.parse(html: "<title>Producto X</title><meta name=description content='Otro texto'>", baseURL: nil)
        XCTAssertEqual(other.summary, "Otro texto")
    }
}

