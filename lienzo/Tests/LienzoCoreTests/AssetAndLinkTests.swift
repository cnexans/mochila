import XCTest
@testable import LienzoCore

final class AssetTests: LienzoTestCase {
    func testImportDedupesBySha256() throws {
        let png = pngData(width: 64, height: 32)
        let a1 = try store.importAsset(data: png, originalName: "one.png")
        let a2 = try store.importAsset(data: png, originalName: "two.png")
        XCTAssertEqual(a1.id, a2.id)
        XCTAssertEqual(a1.id, AssetInspector.sha256(png))
        XCTAssertEqual(a1.id.count, 64)
        XCTAssertEqual(a1.mime, "image/png")
        XCTAssertEqual(a1.width, 64)
        XCTAssertEqual(a1.height, 32)
        XCTAssertEqual(a1.size, png.count)
        XCTAssertEqual(a2.originalName, "one.png", "first import wins")
        XCTAssertEqual(try store.assets().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("assets/\(a1.id)").path))
        XCTAssertEqual(try store.assetData(a1.id), png)
    }

    func testImportFromFileAndMime() throws {
        let file = home.appendingPathComponent("photo.png")
        try pngData(width: 5, height: 5).write(to: file)
        let a = try store.importAsset(fileURL: file)
        XCTAssertEqual(a.originalName, "photo.png")
        XCTAssertEqual(AssetInspector.mimeType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        XCTAssertEqual(AssetInspector.mimeType(of: Data("GIF89a".utf8)), "image/gif")
        XCTAssertEqual(AssetInspector.mimeType(of: Data("hello".utf8), fileName: "a.md"), "text/markdown")
        XCTAssertEqual(AssetInspector.mimeType(of: Data([1, 2, 3])), "application/octet-stream")
        XCTAssertNil(AssetInspector.imageSize(of: Data("nope".utf8)))
        assertLienzoError(.io) { _ = try self.store.importAsset(fileURL: self.home.appendingPathComponent("missing.png")) }
        assertLienzoError(.invalid) { _ = try self.store.importAsset(data: Data()) }
    }

    func testImportFromFileURLViaRemoteEntryPoint() async throws {
        let file = home.appendingPathComponent("local.png")
        try pngData(width: 8, height: 4).write(to: file)
        let a = try await store.importAsset(remoteURL: file)
        XCTAssertEqual(a.width, 8)
    }
}

final class LinkMetadataTests: XCTestCase {
    func testYouTubeIdForms() {
        let id = "dQw4w9WgXcQ"
        let forms = [
            "https://www.youtube.com/watch?v=\(id)",
            "https://youtube.com/watch?v=\(id)&t=42s",
            "http://m.youtube.com/watch?feature=share&v=\(id)",
            "https://music.youtube.com/watch?v=\(id)&list=x",
            "youtube.com/watch?v=\(id)",
            "https://youtu.be/\(id)",
            "https://youtu.be/\(id)?si=abc",
            "https://www.youtube.com/shorts/\(id)",
            "https://www.youtube.com/embed/\(id)?autoplay=1",
            "https://www.youtube-nocookie.com/embed/\(id)",
            "https://www.youtube.com/live/\(id)?feature=share",
            "https://www.youtube.com/v/\(id)",
        ]
        for f in forms { XCTAssertEqual(YouTube.videoId(from: f), id, f) }
        for bad in ["https://vimeo.com/123", "https://www.youtube.com/channel/UCabc", "https://youtu.be/short",
                    "https://www.youtube.com/watch?v=", "https://example.com/watch?v=\(id)", "not a url"] {
            XCTAssertNil(YouTube.videoId(from: bad), bad)
        }
        XCTAssertEqual(YouTube.embedURL(id), "https://www.youtube-nocookie.com/embed/\(id)")
    }

    func testURLNormalization() {
        XCTAssertEqual(URLTools.normalize("example.com"), "https://example.com")
        XCTAssertEqual(URLTools.normalize("  http://a.b/c  "), "http://a.b/c")
        XCTAssertNil(URLTools.normalize("hello world"))
        XCTAssertNil(URLTools.normalize("nodot"))
        XCTAssertTrue(URLTools.looksLikeURL("github.com/apple"))
        XCTAssertFalse(URLTools.looksLikeURL("just text"))
        XCTAssertFalse(URLTools.looksLikeURL("v1.2"))
    }

    func testHTMLParsing() {
        let html = """
        <html><head>
        <title>  Fallback &amp; Title </title>
        <meta property="og:title" content="OG &quot;Title&quot;">
        <meta content='Desc with &#233;' name='description'>
        <meta property="og:image" content="/img/cover.png" />
        <meta property="og:site_name" content="Site">
        </head></html>
        """
        let m = LinkMetadata.parse(html: html, baseURL: URL(string: "https://example.com/post/1"))
        XCTAssertEqual(m.title, "OG \"Title\"")
        XCTAssertEqual(m.summary, "Desc with é")
        XCTAssertEqual(m.imageURL, "https://example.com/img/cover.png")
        XCTAssertEqual(m.siteName, "Site")
        let plain = LinkMetadata.parse(html: "<TITLE>Only\n title</TITLE>", baseURL: URL(string: "https://x.org"))
        XCTAssertEqual(plain.title, "Only title")
        XCTAssertEqual(plain.siteName, "x.org")
        XCTAssertEqual(LinkMetadata.decodeEntities("a &lt;b&gt; &#x41; &unknown; &"), "a <b> A &unknown; &")
        let oembed = LinkMetadataFetcher.parseOEmbed(Data(#"{"title":"Video","author_name":"Me","thumbnail_url":"https://t"}"#.utf8))
        XCTAssertEqual(oembed?.title, "Video")
        XCTAssertEqual(oembed?.author, "Me")
    }

    func testFetcherCanBeDisabled() async {
        let fetcher = LinkMetadataFetcher(timeout: 1, isEnabled: false)
        let m = await fetcher.fetch("https://example.com")
        XCTAssertNil(m)
        let invalid = await LinkMetadataFetcher(timeout: 1, isEnabled: true).fetch("not a url")
        XCTAssertNil(invalid)
    }
}

final class SearchTests: LienzoTestCase {
    func testFullTextSearch() throws {
        let b = try makeBoard("Investigación de mercado")
        let other = try makeBoard("Otro")
        let n1 = try note(b.id, "Análisis de la competencia europea")
        _ = try note(other.id, "Competencia local")
        let link = try store.write(actor: user) {
            try $0.addLink(to: b.id, url: "https://example.com/report",
                           metadata: LinkMetadata(url: "https://example.com/report", title: "Informe anual", summary: "Datos de ventas"))
        }.value
        let col = try store.write(actor: user) { try $0.addColumn(to: b.id, title: "Competidores") }.value

        let hits = try store.search("competencia")
        XCTAssertEqual(hits.filter { $0.entity == .item }.count, 2)
        XCTAssertEqual(try store.search("analisis").first?.id, n1.id, "accent-insensitive")
        XCTAssertEqual(try store.search("compet").count, 3, "prefix match: two notes + column")
        XCTAssertEqual(try store.search("competencia", boardId: b.id).map(\.id), [n1.id])
        XCTAssertEqual(try store.search("ventas").first?.id, link.id, "summary indexed")
        XCTAssertEqual(try store.search("compet", kind: .column).map(\.id), [col.id])
        let boardHits = try store.search("mercado")
        XCTAssertEqual(boardHits.first?.entity, .board)
        XCTAssertEqual(boardHits.first?.id, b.id)
        XCTAssertEqual(boardHits.first?.boardPath, "/Investigación de mercado")
        XCTAssertNotNil(hits.first { $0.id == n1.id }?.snippet)
        // Match markers never collide with [[wiki]] / markdown brackets in the text.
        let wiki = try note(b.id, "Ver [[Roadmap]] y [precios] del trimestre")
        let wikiSnippet = try XCTUnwrap(try store.search("trimestre").first { $0.id == wiki.id }?.snippet)
        XCTAssertTrue(wikiSnippet.contains("[[Roadmap]]"), wikiSnippet)
        XCTAssertTrue(wikiSnippet.contains("[precios]"), wikiSnippet)
        XCTAssertTrue(wikiSnippet.contains("\(SearchHit.matchStart)trimestre\(SearchHit.matchEnd)"), wikiSnippet)
        try store.write(actor: user) { _ = try $0.delete([wiki.id]) }
        XCTAssertTrue(try store.search("   ").isEmpty)
        XCTAssertTrue(try store.search("\"\"*").isEmpty)

        // Updates and deletes are reflected.
        try store.write(actor: user) { try $0.editItem(n1.id, ItemPatch(text: "Nuevo texto")) }
        XCTAssertTrue(try store.search("analisis").isEmpty)
        try store.write(actor: user) { try $0.delete([link.id]) }
        XCTAssertTrue(try store.search("ventas").isEmpty)
        try store.write(actor: user) { try $0.renameBoard(b.id, title: "Estudio") }
        XCTAssertTrue(try store.search("mercado").isEmpty)
        XCTAssertEqual(try store.search("estudio").first?.id, b.id)
        // Rebuilding indexes is idempotent.
        try store.rebuildIndexes()
        XCTAssertEqual(try store.search("estudio").first?.id, b.id)
        XCTAssertEqual(try store.search("nuevo").first?.id, n1.id)
    }

    func testBoardCardTitlesFollowRenames() throws {
        let parent = try makeBoard("Parent")
        let child = try makeBoard("Alpha", parent: parent.id)
        XCTAssertTrue(try store.search("alpha", kind: .board).contains { $0.entity == .item })
        try store.write(actor: user) { try $0.renameBoard(child.id, title: "Beta") }
        XCTAssertFalse(try store.search("alpha").contains { $0.entity == .item })
        XCTAssertTrue(try store.search("beta").contains { $0.entity == .item })
    }
}
