import Foundation
import LienzoCore
import XCTest

/// Link previews through the CLI and MCP, replayed from the recorded HTTP fixtures of conformance/http/<case>/
/// (`LIENZO_HTTP_FIXTURES`; never the network).
final class LinkPreviewCLITests: CLITestCase {
    static let conformance = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance/http")

    static let githubURL = "https://github.com/apple/swift-argument-parser"
    static let githubTitle = "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift"
    static let githubImage = "0594394b54d9b44f39cfef1c882acfcec1a1530d33e87054938a77bf7cdbbb78"

    func fixtures(_ name: String) -> [String: String] {
        ["LIENZO_HTTP_FIXTURES": Self.conformance.appendingPathComponent(name).path]
    }

    func test_addLink_fetchesPreview_intoTheSameBatch() throws {
        makeBoard("Enlaces")
        let r = okArgs(["add", "link", "Enlaces", Self.githubURL], env: fixtures("github"))
        XCTAssertEqual(r["status"]?.stringValue, "applied")
        let c = try XCTUnwrap(r["item"]?["content"])
        XCTAssertEqual(c["title"]?.stringValue, Self.githubTitle)
        XCTAssertEqual(c["siteName"]?.stringValue, "GitHub")
        XCTAssertEqual(c["contentType"]?.stringValue, "text/html")
        XCTAssertEqual(c["summary"]?.stringValue, "Straightforward, type-safe argument parsing for Swift - apple/swift-argument-parser")
        XCTAssertEqual(c["imageAssetId"]?.stringValue, Self.githubImage)
        XCTAssertTrue(c["imageURL"]?.stringValue?.hasPrefix("https://opengraph.githubassets.com/") ?? false)
        XCTAssertEqual(r["title"]?.stringValue, Self.githubTitle)
        let bytes = try Data(contentsOf: home.appendingPathComponent("assets/\(Self.githubImage)"))
        XCTAssertEqual(AssetInspector.sha256(bytes), Self.githubImage, "preview image stored in the asset store")

        // Card and preview are ONE batch: one undo removes both.
        let batch = try XCTUnwrap(r["batch"]?.stringValue)
        let latest = try XCTUnwrap(ok("activity", "--board", "Enlaces").array.first)
        XCTAssertEqual(latest["batch"]?["id"]?.stringValue, batch)
        XCTAssertEqual(latest["changes"]?.array.map { $0["op"]?.stringValue ?? "" }, ["create", "update"])
        let undone = ok("undo", batch)
        XCTAssertEqual(undone["undoneStatus"]?.stringValue, "undone")
        XCTAssertTrue(items("Enlaces").isEmpty)
    }

    func test_addLink_userTitleIsKept_andYouTubeBecomesVideo() throws {
        makeBoard("Enlaces")
        let titled = okArgs(["add", "link", "Enlaces", Self.githubURL, "--title", "Mi parser"], env: fixtures("github"))
        XCTAssertEqual(titled["item"]?["content"]?["title"]?.stringValue, "Mi parser")
        XCTAssertEqual(titled["item"]?["content"]?["siteName"]?.stringValue, "GitHub")
        XCTAssertNotNil(titled["item"]?["content"]?["imageAssetId"]?.stringValue)

        let video = okArgs(["add", "link", "Enlaces", "https://youtu.be/jNQXAC9IVRw"], env: fixtures("youtube"))
        XCTAssertEqual(video["item"]?["kind"]?.stringValue, "video")
        let c = try XCTUnwrap(video["item"]?["content"])
        XCTAssertEqual(c["title"]?.stringValue, "Me at the zoo")
        XCTAssertEqual(c["channel"]?.stringValue, "jawed")
        XCTAssertEqual(c["imageURL"]?.stringValue, "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg")
        XCTAssertEqual(c["imageAssetId"]?.stringValue, "8cc043f4fa59fb6492c18072c8621bbbb2e1a25dff6b508823a6a229fdc1c8b2")
    }

    func test_addLink_derivedTitle_whenThePageIsUnreachable() throws {
        makeBoard("Enlaces")
        let r = okArgs(["add", "link", "Enlaces", "https://www.amazon.com/Apple-MacBook-13-inch-256GB-Storage/dp/B08N5WRWNW"],
                       env: fixtures("amazon"))
        let c = try XCTUnwrap(r["item"]?["content"])
        XCTAssertEqual(c["title"]?.stringValue, "Apple MacBook 13 inch 256GB Storage · amazon.com")
        XCTAssertEqual(c["siteName"]?.stringValue, "www.amazon.com")
        XCTAssertNotNil(c["iconAssetId"]?.stringValue, "favicon.ico fetched with the browser user agent")
        XCTAssertNil(c["imageAssetId"])
    }

    func test_noFetch_thenRefresh() throws {
        makeBoard("Enlaces")
        let placeholder = okArgs(["add", "link", "Enlaces", "https://www.elmundo.es", "--no-fetch"], env: fixtures("elmundo"))
        let id = try XCTUnwrap(placeholder["item"]?["id"]?.stringValue)
        let pc = try XCTUnwrap(placeholder["item"]?["content"])
        XCTAssertEqual(pc["url"]?.stringValue, "https://www.elmundo.es")
        XCTAssertEqual(pc["siteName"]?.stringValue, "www.elmundo.es", "placeholder: host as site name")
        XCTAssertNil(pc["title"])
        XCTAssertNil(pc["imageAssetId"])

        // Network disabled and no fixtures: refresh refuses instead of pretending.
        fails(["refresh", id], code: "network", exit: 1)

        let refreshed = okArgs(["refresh", id, "--intent", "Actualizar"], env: fixtures("elmundo"))
        XCTAssertEqual(refreshed["updated"]?.boolValue, true)
        XCTAssertEqual(refreshed["source"]?.stringValue, "html")
        let c = try XCTUnwrap(refreshed["item"]?["content"])
        XCTAssertEqual(c["title"]?.stringValue, "EL MUNDO - Diario online líder de información en español")
        XCTAssertEqual(c["siteName"]?.stringValue, "El Mundo")
        XCTAssertNotNil(c["imageAssetId"]?.stringValue)
        let batches = ok("activity", "--board", "Enlaces").array
        XCTAssertEqual(batches.first?["batch"]?["intent"]?.stringValue, "Actualizar")

        let again = okArgs(["refresh", id], env: fixtures("elmundo"))
        XCTAssertEqual(again["updated"]?.boolValue, false)
        XCTAssertEqual(again["changes"]?.int, 0)

        // A note cannot be refreshed.
        let note = makeNote("Enlaces", "nota")
        fails(["refresh", note], code: "invalid", exit: 2, env: fixtures("elmundo"))
    }

    /// A refresh replaces the fetched fields edited by hand but keeps a typed title (review round 7); clearing the title
    /// lets the page's title back. An offline refresh changes nothing.
    func test_refresh_replacesManualEdits_butKeepsATypedTitle_andAnOfflineRefreshKeepsThem() throws {
        makeBoard("Enlaces")
        let r = okArgs(["add", "link", "Enlaces", Self.githubURL], env: fixtures("github"))
        let id = try XCTUnwrap(r["item"]?["id"]?.stringValue)
        ok("edit", id, "--title", "A mano", "--summary", "resumen a mano")
        // Fixtures without the page: the preview is derived, so nothing is lost.
        let offline = okArgs(["refresh", id], env: fixtures("crafted"))
        XCTAssertEqual(offline["updated"]?.boolValue, false)
        XCTAssertEqual(offline["source"]?.stringValue, "derived")
        XCTAssertEqual(offline["item"]?["content"]?["title"]?.stringValue, "A mano")
        let online = okArgs(["refresh", id], env: fixtures("github"))
        XCTAssertEqual(online["updated"]?.boolValue, true)
        XCTAssertEqual(online["item"]?["content"]?["title"]?.stringValue, "A mano")
        XCTAssertNotEqual(online["item"]?["content"]?["summary"]?.stringValue, "resumen a mano")
        ok("edit", id, "--title", "")
        let cleared = okArgs(["refresh", id], env: fixtures("github"))
        XCTAssertEqual(cleared["item"]?["content"]?["title"]?.stringValue, Self.githubTitle)
    }

    func test_apply_fillsCreatedLinksInTheSameBatch() throws {
        makeBoard("Plan")
        let plan = #"[{"op":"add","kind":"link","url":"https://youtu.be/jNQXAC9IVRw","ref":"v"},{"op":"add","text":"nota"}]"#
        let r = okArgs(["apply", "Plan", "--file", "-"], stdin: Data(plan.utf8), env: fixtures("youtube"))
        XCTAssertEqual(r["status"]?.stringValue, "applied")
        let all = items("Plan")
        let video = try XCTUnwrap(all.first { $0["kind"]?.stringValue == "video" })
        XCTAssertEqual(video["title"]?.stringValue, "Me at the zoo")
        let latest = try XCTUnwrap(ok("activity", "--board", "Plan").array.first)
        XCTAssertEqual(latest["batch"]?["id"]?.stringValue, r["batch"]?.stringValue, "the fill went into the plan's batch")
        XCTAssertEqual(latest["changes"]?.array.count, 3, "2 creates + 1 preview update")
    }

    func test_lienzoExport_carriesPreviewImagesAndIcons() throws {
        makeBoard("Enlaces")
        okArgs(["add", "link", "Enlaces", Self.githubURL], env: fixtures("github"))
        let wiki = okArgs(["add", "link", "Enlaces", "https://en.wikipedia.org/wiki/Local-first_software"], env: fixtures("wikipedia"))
        let icon = try XCTUnwrap(wiki["item"]?["content"]?["iconAssetId"]?.stringValue)

        let file = scratch.appendingPathComponent("enlaces.lienzo")
        ok("export", "Enlaces", "--format", "lienzo", "-o", file.path)
        let archive = try LienzoArchive.decode(Data(contentsOf: file))
        XCTAssertEqual(Set(archive.assets.map(\.id)), [Self.githubImage, icon])
        XCTAssertTrue(archive.assets.allSatisfy { $0.data != nil })

        let otherHome = home.deletingLastPathComponent().appendingPathComponent("other")
        let env = ["LIENZO_HOME": otherHome.path]
        let imported = okArgs(["import", file.path], env: env)
        XCTAssertEqual(imported["assetCount"]?.int, 2)
        for id in [Self.githubImage, icon] {
            let data = try Data(contentsOf: otherHome.appendingPathComponent("assets/\(id)"))
            XCTAssertEqual(AssetInspector.sha256(data), id)
        }
        let links = okArgs(["ls", "Enlaces"], env: env)["items"]?.array ?? []
        let ids = links.compactMap { $0["id"]?.stringValue }
        let contents = try ids.map { try XCTUnwrap(okArgs(["cat", $0], env: env)["item"]?["content"]) }
        XCTAssertEqual(Set(contents.compactMap { $0["imageAssetId"]?.stringValue ?? $0["iconAssetId"]?.stringValue }),
                       [Self.githubImage, icon])
    }

    func test_mcp_addItemsFillsPreviews_andRefreshLink() throws {
        makeBoard("Agente")
        let mcp = try MCPSession(test: self, env: fixtures("github"))
        defer { mcp.close() }
        _ = try mcp.initialize()
        let added = try mcp.callJSON("add_items", [
            "board": .string("Agente"),
            "items": .array([.object(["url": .string(Self.githubURL), "ref": .string("gh")])]),
        ])
        XCTAssertEqual(added["status"]?.stringValue, "applied")
        let id = try XCTUnwrap(added["refs"]?["gh"]?.stringValue)
        XCTAssertEqual(added["items"]?.array.first?["title"]?.stringValue, Self.githubTitle)

        ok("edit", id, "--title", "Cambiado", "--summary", "Cambiado también")
        let refreshed = try mcp.callJSON("refresh_link", ["card": .string(id), "intent": .string("Actualizar")])
        XCTAssertEqual(refreshed["updated"]?.boolValue, true)
        XCTAssertEqual(refreshed["item"]?["content"]?["title"]?.stringValue, "Cambiado", "a typed title survives a refresh")
        XCTAssertNotEqual(refreshed["item"]?["content"]?["summary"]?.stringValue, "Cambiado también")
        XCTAssertEqual(refreshed["item"]?["content"]?["imageAssetId"]?.stringValue, Self.githubImage)

        let note = try mcp.call("refresh_link", ["card": .string("Agente#nada")])
        XCTAssertTrue(note.isError)
    }

    func test_mcp_noFetch_flagLeavesPlaceholders() throws {
        makeBoard("Agente")
        let mcp = try MCPSession(test: self, args: ["--no-fetch"], env: fixtures("github"))
        defer { mcp.close() }
        _ = try mcp.initialize()
        let added = try mcp.callJSON("add_items", [
            "board": .string("Agente"),
            "items": .array([.object(["url": .string(Self.githubURL), "ref": .string("gh")])]),
        ])
        let id = try XCTUnwrap(added["refs"]?["gh"]?.stringValue)
        let card = ok("cat", id)
        XCTAssertNil(card["item"]?["content"]?["title"])
        XCTAssertNil(card["item"]?["content"]?["imageAssetId"])
        XCTAssertEqual(card["item"]?["content"]?["siteName"]?.stringValue, "github.com")
    }

    // MARK: Review round 7

    /// Finding: `edit --url` kept the old page's title, summary and image (the "Página A" preview on a card pointing at
    /// page B). The new page's preview is now fetched into the same batch, so one undo restores the card.
    func test_editURL_fetchesTheNewPreview_inTheSameBatch() throws {
        makeBoard("Enlaces")
        let r = okArgs(["add", "link", "Enlaces", "https://r7.test/pagina-a"], env: fixtures("round7"))
        let id = try XCTUnwrap(r["item"]?["id"]?.stringValue)
        XCTAssertEqual(r["item"]?["content"]?["title"]?.stringValue, "Página A")
        let edited = okArgs(["edit", id, "--url", "https://r7.test/pagina-b"], env: fixtures("round7"))
        XCTAssertEqual(edited["item"]?["content"]?["title"]?.stringValue, "Página B")
        XCTAssertEqual(edited["item"]?["content"]?["summary"]?.stringValue, "Segunda página.")
        XCTAssertNotNil(edited["item"]?["content"]?["imageAssetId"]?.stringValue)
        let latest = try XCTUnwrap(ok("activity", "--board", "Enlaces").array.first)
        XCTAssertEqual(latest["changes"]?.array.count, 2, "the edit and its preview: one batch")
        ok("undo", try XCTUnwrap(latest["batch"]?["id"]?.stringValue))
        XCTAssertEqual(ok("cat", id)["item"]?["content"]?["title"]?.stringValue, "Página A")

        // --no-fetch: the old preview is cleared and nothing is fetched.
        let bare = okArgs(["edit", id, "--url", "https://r7.test/pagina-b", "--no-fetch"], env: fixtures("round7"))
        XCTAssertNil(bare["item"]?["content"]?["title"])
        XCTAssertNil(bare["item"]?["content"]?["imageAssetId"])
    }

    /// The same for an `edit` op of `apply` and for MCP `update_items`; a video moved to another video gets its title.
    func test_applyAndMCPUpdate_fetchTheNewPreviewOfARepointedCard() throws {
        makeBoard("Plan")
        let a = okArgs(["add", "link", "Plan", "https://r7.test/pagina-a"], env: fixtures("round7"))
        let id = try XCTUnwrap(a["item"]?["id"]?.stringValue)
        let plan = #"[{"op":"edit","id":"\#(id)","url":"https://r7.test/pagina-b"},{"op":"add","text":"nota"}]"#
        let applied = okArgs(["apply", "Plan", "--file", "-"], stdin: Data(plan.utf8), env: fixtures("round7"))
        XCTAssertEqual(applied["status"]?.stringValue, "applied")
        XCTAssertEqual(ok("cat", id)["item"]?["content"]?["title"]?.stringValue, "Página B")
        XCTAssertEqual(applied["changes"]?.int, 3, "edit + note + preview")

        let v = okArgs(["add", "link", "Plan", "https://www.youtube.com/watch?v=dQw4w9WgXcQ"], env: fixtures("youtube"))
        let video = try XCTUnwrap(v["item"]?["id"]?.stringValue)
        let mcp = try MCPSession(test: self, env: fixtures("youtube"))
        defer { mcp.close() }
        _ = try mcp.initialize()
        let updated = try mcp.callJSON("update_items", ["items": .array([
            .object(["id": .string(video), "url": .string("https://youtu.be/jNQXAC9IVRw")]),
        ])])
        XCTAssertEqual(updated["items"]?.array.first?["content"]?["title"]?.stringValue, "Me at the zoo", "\(updated)")
        XCTAssertEqual(ok("cat", video)["item"]?["content"]?["channel"]?.stringValue, "jawed")
    }

    /// Finding: `add image <url>` used URLSession.shared (no fixtures, no size cap, redirects anywhere). It now goes
    /// through the previewer: recorded fixtures answer, a redirect to loopback is refused, an image bomb is refused.
    func test_addImageURL_usesThePreviewerRules() throws {
        makeBoard("Fotos")
        let image = okArgs(["add", "image", "Fotos", "https://r7.test/a.png"], env: fixtures("round7"))
        XCTAssertEqual(image["item"]?["kind"]?.stringValue, "image")
        let redirected = fails(["add", "image", "Fotos", "https://r7.test/foto-redirigida.png"], code: "network", exit: 1,
                               env: fixtures("round7"))
        XCTAssertTrue(redirected["message"]?.stringValue?.contains("refused") == true, "\(redirected)")
        let bomb = fails(["add", "image", "Fotos", "https://r7.test/bomba.png"], code: "invalid", exit: 2, env: fixtures("round7"))
        XCTAssertEqual(bomb["message"]?.stringValue, "bomba.png is too large: 12000×12000 pixels (at most 134 megapixels)")
        XCTAssertEqual(ok("ls", "Fotos")["items"]?.array.count, 1)
    }
}
