import CoreText
import WebKit
import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore

/// Generated covers drawn like the core lays them out (CA11, D53), the Libreta launcher's test seam (D42), the EPUB
/// sandbox (CA9, CA15, D51) and the static no-network checks (CA9). Compiled into both LecturasTests (macOS) and
/// LecturasPadTests (iPadOS; review round 3: CA9, CA11 and CA15 were checked on the Mac only); the Mac launcher test and
/// the Mac entitlements are macOS-only, the iPad gets its Info.plist check.
@MainActor
final class PlatformTests: XCTestCase {
    // MARK: CA11 — generated covers

    func test_CA11_drawnLinesMatchTheCoreLayout() throws {
        FontRegistry.registerBundledFonts()
        let cases: [(String, String)] = [
            ("Apuntes de Análisis Matemático II", "María Fernanda López"),
            ("Introduction to Algorithms", "Thomas H. Cormen, Charles E. Leiserson, Ronald L. Rivest, Clifford Stein"),
            ("Física", "Sears, Zemansky"),
            ("Una historia muy larga de títulos que no entran en ninguna portada de libro por más que se intente", ""),
            ("Ñandú: año uno", "Íñigo Muñoz"),
        ]
        for (title, author) in cases {
            for variant in CoverLayout.Variant.allCases {
                let layout = CoverLayout.make(title: title, author: author, showAuthor: true, colorId: nil, variant: variant)
                var blocks = [layout.title]
                if let a = layout.author { blocks.append(a) }
                for block in blocks {
                    let font = CoverRenderer.font(named: block.font, size: CGFloat(block.size))
                    XCTAssertEqual(CTFontCopyPostScriptName(font) as String, block.font, "the bundled font is registered")
                    for line in block.lines {
                        let measured = CoverRenderer.measuredWidth(line, block: block)
                        XCTAssertEqual(measured, line.width, accuracy: 1.0, "«\(line.text)» (\(variant.rawValue))")
                        XCTAssertEqual(line.clusters.first?.x ?? line.x, line.x, accuracy: 0.01)
                    }
                }
            }
        }
    }

    func test_CA11_coverImageIsDrawnWithThePaletteColor() throws {
        let layout = CoverLayout.make(title: "Apuntes", author: "Ana", showAuthor: false, colorId: nil, variant: .full)
        let image = try XCTUnwrap(CoverRenderer.image(layout, pixelWidth: 200))
        XCTAssertEqual(image.width, 200)
        XCTAssertEqual(image.height, 300)
        // A pixel of the background (right edge, middle) has the layout's background color.
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: -190, y: -150, width: 200, height: 300))
        let px = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        let hex = String(format: "#%02X%02X%02X", px[0], px[1], px[2])
        XCTAssertEqual(hex, layout.background.uppercased().prefix(7).description)
    }

    // MARK: D42 — the Mac launcher in test mode

    #if os(macOS)
    func test_D42_testModeNeverResolvesLibretaByBundleId() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("launcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pkg = tmp.appendingPathComponent("x.libreta")
        try Data("{}".utf8).write(to: pkg)

        let quiet = MacLibretaLauncher(testMode: true, environment: [:])
        XCTAssertNil(quiet.libretaURL)
        XCTAssertTrue(quiet.isAvailable)
        let ok = try await quiet.open(pkg, activate: false)
        XCTAssertTrue(ok, "without a test Libreta the hand-off is reported as done")
        XCTAssertEqual(quiet.opened.map(\.url), [pkg])

        let missing = MacLibretaLauncher(testMode: true, environment: ["LECTURAS_TEST_NO_LIBRETA": "1"])
        let missingOK = try await missing.open(pkg, activate: false)
        XCTAssertFalse(missingOK)

        let badHome = MacLibretaLauncher(testMode: true, environment: ["LECTURAS_LIBRETA_APP": "/Applications/Libreta.app",
                                                                       "LECTURAS_TEST_LIBRETA_HOME": NSHomeDirectory()])
        XCTAssertNil(badHome.testLibretaHome, "a LIBRETA_HOME outside the temporary directory is refused")
        do {
            _ = try await badHome.open(pkg, activate: false)
            XCTFail("expected a refusal")
        } catch {}
        XCTAssertNotNil(MacLibretaLauncher(testMode: true, environment: ["LECTURAS_TEST_LIBRETA_HOME": "/private/tmp/lecturas-uitests.x/libreta"]).testLibretaHome,
                        "the UI tests' /private/tmp libraries are accepted")
        XCTAssertEqual(MacLibretaLauncher(testMode: true, environment: ["LECTURAS_TEST_LIBRETA_HOME": tmp.path]).testLibretaHome,
                       tmp.resolvingSymlinksInPath().path)
    }

    #endif

    func test_D42_appUnderXCTestIsInTestMode() {
        XCTAssertTrue(AppEnvironment.isTestMode)
    }

    // MARK: CA9, CA15 — the EPUB sandbox

    func test_CA15_epubServingOnlyManifestItemsWithoutScripts() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("epub-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Fixtures.epub(at: tmp, title: "Guion", author: "X", chapters: ["Texto con <a href=\"https://example.com/x\">enlace</a>."])
        let book = try EPUBBook(url: tmp)
        let item = try XCTUnwrap(book.spine.first)
        let served = try XCTUnwrap(EPUBSchemeHandler.serve(book, item.path))
        let html = String(decoding: served.0, as: UTF8.self)
        XCTAssertEqual(served.1, "application/xhtml+xml")
        XCTAssertFalse(html.contains("<script"), "book scripts are stripped")
        XCTAssertFalse(html.contains(" href=\"https://example.com"), "remote URLs are rewritten (the original stays in data-lecturas-href)")
        XCTAssertTrue(html.contains("about:blank"))
        XCTAssertNil(EPUBSchemeHandler.serve(book, "META-INF/container.xml"), "only manifest items are served")
        XCTAssertNil(EPUBSchemeHandler.serve(book, "../../etc/passwd"))
    }

    func test_CA9_contentRuleListBlocksNetworkLoads() {
        var list: WKContentRuleList?
        var done = false
        EPUBWebController.withRuleList { list = $0; done = true }
        waitUntil("rule list") { done }
        XCTAssertNotNil(list, "the WKContentRuleList blocking http(s) is installed")
    }

    #if os(iOS)
    /// CA15 in the reader's own web view: a book's inline handler and script never run (page JavaScript is off; the
    /// paginator runs in its own content world). iPadOS only: the Mac's unhosted xctest has no NSApplication, which a
    /// WKWebView needs (the Mac app's web view runs under the guarded UI tests).
    func test_CA15_pageScriptsDoNotRunInTheReaderWebView() throws {
        var list: WKContentRuleList?
        var ready = false
        EPUBWebController.withRuleList { list = $0; ready = true }
        waitUntil("rule list") { ready }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        config.defaultWebpagePreferences = prefs
        if let list { config.userContentController.add(list) }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: config)
        let html = """
        <html><body><p id="p">texto</p>
        <img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" onload="document.body.setAttribute('data-ran','onload')">
        <img src="bad:x" onerror="document.body.setAttribute('data-ran','onerror')">
        <script>document.body.setAttribute('data-ran','script')</script></body></html>
        """
        var loaded = false
        let probe = LoadProbe { loaded = true }
        web.navigationDelegate = probe
        web.loadHTMLString(html, baseURL: nil)
        waitUntil("page loaded") { loaded }
        var ran: Any?
        var asked = false
        web.callAsyncJavaScript("return document.body.getAttribute('data-ran') || 'none'", arguments: [:], in: nil,
                                in: EPUBWebController.world) { r in
            if case .success(let v) = r { ran = v }
            asked = true
        }
        waitUntil("page queried") { asked }
        XCTAssertEqual(ran as? String, "none", "a book script ran in the reader's web view")
        withExtendedLifetime(probe) {}
    }

    private final class LoadProbe: NSObject, WKNavigationDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { done() }
    }

    func test_CA9_noATSExceptionsOnIPad() throws {
        let app = lecturasRoot.appendingPathComponent("App")
        let plist = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent("LecturasPad/Info.plist")) as? [String: Any])
        XCTAssertNil(plist["NSAppTransportSecurity"], "the iPad app declares ATS exceptions")
        XCTAssertNil(plist["NSLocalNetworkUsageDescription"], "the iPad app asks for the local network")
        let project = try String(contentsOf: app.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertFalse(project.contains("NSAppTransportSecurity"))
    }
    #else
    func test_CA9_noNetworkEntitlementsOrATSKeys() throws {
        let app = lecturasRoot.appendingPathComponent("App")
        for name in ["Lecturas/Lecturas.entitlements", "LecturasUITests/LecturasUITests.entitlements"] {
            let plist = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent(name)) as? [String: Any], name)
            XCTAssertNil(plist["com.apple.security.network.client"], name)
            XCTAssertNil(plist["com.apple.security.network.server"], name)
        }
        let project = try String(contentsOf: app.appendingPathComponent("project.yml"), encoding: .utf8)
        XCTAssertFalse(project.contains("NSAppTransportSecurity"))
        XCTAssertFalse(project.contains("network.client"))
    }
    #endif

    // MARK: Fonts

    func test_bundledFontsRegister() {
        FontRegistry.registerBundledFonts()
        for name in ["InterVariable", "STIXTwoText", "Caveat-Regular", "STIXTwoText-SemiBold", "Inter-Medium"] {
            let f = CTFontCreateWithName(name as CFString, 12, nil)
            XCTAssertEqual(CTFontCopyPostScriptName(f) as String, name)
        }
    }
}

extension PlatformTests {
    func testStoredCoversPreserveAllEdgesInPortraitSlot() {
        let slot = CGSize(width: 200, height: 300)
        for size in [CGSize(width: 927, height: 1200), CGSize(width: 500, height: 1200), slot] {
            let rect = CoverRenderer.fittedRect(image: size, slot: slot)
            XCTAssertEqual(rect.midX, 100, accuracy: 0.001)
            XCTAssertEqual(rect.midY, 150, accuracy: 0.001)
            XCTAssertLessThanOrEqual(rect.width, slot.width + 0.001)
            XCTAssertLessThanOrEqual(rect.height, slot.height + 0.001)
            XCTAssertEqual(rect.width / rect.height, size.width / size.height, accuracy: 0.001)
        }
    }
}
