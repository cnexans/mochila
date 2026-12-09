import XCTest
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import LienzoCore

/// Review round 6 of link previews: PDF decompression bombs, AWS WAF challenges, private networks by DNS resolution,
/// cards deleted (or retitled) while their preview loads, and multi-card fills written as each preview resolves.
final class ReviewRound6CoreTests: LienzoTestCase {
    static let budget = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("conformance/http/budget", isDirectory: true)

    func previewer(_ t: HTTPTransport) -> LinkPreviewer { LinkPreviewer(isEnabled: true, transport: t) }

    /// Physical footprint of this process, in bytes (what jetsam counts on iOS).
    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    // MARK: PDF decompression bombs (high)

    /// Finding: a 1 MB PDF whose ToUnicode CMap inflates to 1 GB took GBs of memory and seconds (CoreGraphics decodes
    /// whole streams; the render decodes every font's CMap again). Streams are now checked against `PDFBudget` from
    /// their /Length and filters before anything decodes them.
    func testPDFBombsReadFastAndSmall() throws {
        for (name, firstLine, title) in [("cmap-bomba", "Hola bomba", nil), ("contenido-doble", nil, "Informe doble"),
                                         ("formulario", "Portada", nil), ("imagen-enorme", "Imagen enorme", nil)] as [(String, String?, String?)] {
            let data = try Data(contentsOf: Self.budget.appendingPathComponent(name + ".pdf"))
            let before = Self.footprint()
            let start = Date()
            let info = try XCTUnwrap(PreviewImaging.pdf(data), name)
            let elapsed = Date().timeIntervalSince(start)
            let grown = Self.footprint() - before
            XCTAssertLessThan(elapsed, 2, name)
            XCTAssertLessThan(grown, 200 << 20, "\(name) grew \(grown >> 20) MB")
            XCTAssertNil(info.image, "\(name): a page past the budget is not rendered")
            XCTAssertEqual(info.firstLine, firstLine, name)
            XCTAssertEqual(info.title, title, name)
        }
    }

    /// Ordinary PDFs (CMaps within the budget, an indirect /Length) still render and read their text.
    func testPDFsWithinTheBudgetStillRender() throws {
        for (name, firstLine) in [("cmaps", "UA"), ("cmap-indirecta", "Ñandú"), ("sample", "Sample PDF")] {
            let info = try XCTUnwrap(PreviewImaging.pdf(try Data(contentsOf: Self.budget.appendingPathComponent(name + ".pdf"))))
            XCTAssertNotNil(info.image, name)
            XCTAssertEqual(info.firstLine, firstLine, name)
        }
    }

    func testWorstCaseBudget() {
        XCTAssertEqual(PDFBudget.worstCase(length: 1000, filters: []), 1000)
        XCTAssertEqual(PDFBudget.worstCase(length: 1000, filters: ["FlateDecode"]), 1_032_000)
        XCTAssertEqual(PDFBudget.worstCase(length: 1000, filters: ["ASCII85Decode", "FlateDecode"]), 4_128_000)
        XCTAssertNil(PDFBudget.worstCase(length: 1000, filters: ["JBIG2Decode"]), "unknown expansion")
        XCTAssertNil(PDFBudget.worstCase(length: nil, filters: []))
        XCTAssertEqual(PDFBudget.worstCase(length: Int.max / 2, filters: ["LZWDecode"]), Int.max, "saturates")
    }

    // MARK: PDF title equal to the file name (low)

    /// Finding: `sample.pdf` with Info /Title "sample" was titled "sample" instead of its first line.
    func testPDFTitleThatIsOnlyTheFileNameLosesToTheFirstLine() async throws {
        XCTAssertNil(PreviewImaging.usablePDFTitle("sample", url: "https://x.test/docs/sample.pdf"))
        XCTAssertNil(PreviewImaging.usablePDFTitle("  Informe_Final ", url: "https://x.test/Informe_Final.PDF?dl=1"))
        XCTAssertEqual(PreviewImaging.usablePDFTitle("sample", url: "https://x.test/otro.pdf"), "sample")
        XCTAssertEqual(PreviewImaging.usablePDFTitle("Informe anual", url: "https://x.test/informe-anual.pdf"), "Informe anual")
        let t = StubTransport()
        t.on("https://x.test/sample.pdf", type: "application/pdf",
             body: try Data(contentsOf: Self.budget.appendingPathComponent("sample.pdf")))
        let p = await previewer(t).preview("https://x.test/sample.pdf")
        XCTAssertEqual(p?.title, "Sample PDF")
    }

    // MARK: AWS WAF challenge (medium)

    /// Finding: IMDb (AWS WAF) answers 202 with an empty <title> and `<noscript><h1>JavaScript is disabled</h1>`: the card
    /// was titled "JavaScript is disabled".
    func testAWSWAFChallengeIsABotWall() async throws {
        let challenge = Data("""
            <html><head><title></title><script src="https://x.awswaf.test/challenge.js"></script></head>
            <body><noscript><h1>JavaScript is disabled</h1>verify that you're not a robot</noscript></body></html>
            """.utf8)
        let t = StubTransport()
        t.responses[.init(url: "https://www.imdb.test/title/tt0111161/", ua: nil)] =
            HTTPResponse(status: 202, headers: ["content-type": "text/html", "x-amzn-waf-action": "challenge"], body: challenge)
        let p = try await XCTUnwrapAsync(await previewer(t).preview("https://www.imdb.test/title/tt0111161/"))
        XCTAssertEqual(p.source, .derived)
        XCTAssertNotEqual(p.title, "JavaScript is disabled")
        XCTAssertTrue(t.requests.contains { $0.userAgent == .browser }, "retried as a browser first")

        // Without the header: a 202 without title is a challenge too.
        let t2 = StubTransport()
        t2.responses[.init(url: "https://waf.test/", ua: nil)] = HTTPResponse(status: 202, headers: ["content-type": "text/html"],
            body: Data("<html><body><noscript><h1>JavaScript is disabled</h1></noscript></body></html>".utf8))
        let p2 = await previewer(t2).preview("https://waf.test/")
        XCTAssertEqual(p2?.source, .derived)
    }

    func testH1InsideNoscriptIsNeverTheTitle() {
        let meta = HTMLMetadata.parse(html: "<body><noscript><h1>JavaScript is disabled</h1></noscript><h1>Real</h1></body>", baseURL: nil)
        XCTAssertEqual(meta.title, "Real")
        XCTAssertNil(HTMLMetadata.parse(html: "<body><noscript><h1>Activa JavaScript</h1></noscript></body>", baseURL: nil).title)
    }

    // MARK: Site-name titles and numeric ids (low)

    func testSiteNameTitleLosesToThePathAndNumericIdsAreKept() async throws {
        let t = StubTransport()
        t.on("https://www.reddit.test/r/programming/", html: "<html><head><title>Reddit</title></head></html>")
        t.on("https://www.reddit.test/", html: "<html><head><title>Reddit</title></head></html>")
        let sub = await previewer(t).preview("https://www.reddit.test/r/programming/")
        XCTAssertEqual(sub?.title, "Programming · reddit.test")
        let home = await previewer(t).preview("https://www.reddit.test/")
        XCTAssertEqual(home?.title, "Reddit", "nothing better on the home page")
        XCTAssertEqual(URLTools.readableTitle("https://stackoverflow.com/questions/11227809"), "Questions 11227809 · stackoverflow.com")
    }

    // MARK: Private networks by resolution (medium)

    /// A transport whose resolver answers from a table and records what it was asked.
    final class ResolvingTransport: HTTPTransport, @unchecked Sendable {
        let inner = StubTransport()
        let table: [String: [[UInt8]]]
        private let log = LockedList()
        var asked: [String] { log.values }
        init(_ table: [String: [[UInt8]]]) { self.table = table }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { try await inner.send(request) }
        func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? {
            log.append(host)
            return table[host]
        }
    }

    /// Finding: a user URL on an intranet / LAN / Tailscale name (resolving to a private address) was refused by the
    /// SSRF guard like a public page pointing at the LAN. The previewer now resolves the host of the user's own URL once:
    /// a private answer allows the private network for that whole preview; a public (or no) answer keeps the guard.
    func testUserURLResolvingToAPrivateAddressMayReachThePrivateNetwork() async throws {
        let t = ResolvingTransport(["nas.example.com": [[192, 168, 1, 10]], "myserver.tail1234.ts.net": [[100, 101, 102, 103]],
                                    "publico.test": [[93, 184, 216, 34]]])
        t.inner.on("http://nas.example.com/", html: "<html><head><title>NAS</title><meta property=\"og:image\" content=\"http://192.168.1.10/f.png\"></head></html>")
        t.inner.on("http://192.168.1.10/f.png", type: "image/png", body: pngData(width: 200, height: 100))
        let nas = await previewer(t).preview("http://nas.example.com/")
        XCTAssertEqual(nas?.title, "NAS")
        XCTAssertNotNil(nas?.image)
        XCTAssertEqual(t.asked, ["nas.example.com"], "asked once, for the user's host only")
        XCTAssertTrue(t.inner.requests.allSatisfy(\.allowPrivateNetwork))

        t.inner.on("http://myserver.tail1234.ts.net:8080/", html: "<html><head><title>Homelab</title></head></html>")
        _ = await previewer(t).preview("http://myserver.tail1234.ts.net:8080/")
        XCTAssertTrue(t.inner.requests.last?.allowPrivateNetwork == true, "Tailscale CGNAT 100.64/10 is private")

        let t2 = ResolvingTransport(["publico.test": [[93, 184, 216, 34]]])
        t2.inner.on("https://publico.test/", html: "<html><head><title>Pública</title><meta property=\"og:image\" content=\"http://192.168.1.20/x.png\"></head></html>")
        _ = await previewer(t2).preview("https://publico.test/")
        XCTAssertFalse(t2.inner.requests.contains { $0.url.contains("192.168.1.20") })
        XCTAssertTrue(t2.inner.requests.allSatisfy { !$0.allowPrivateNetwork })

        let unknown = ResolvingTransport([:])
        unknown.inner.on("https://nadie.test/", html: "<html><head><title>X</title></head></html>")
        _ = await previewer(unknown).preview("https://nadie.test/")
        XCTAssertTrue(unknown.inner.requests.allSatisfy { !$0.allowPrivateNetwork }, "no answer: the guard stays")
    }

    // MARK: Card deleted while its preview loads (medium)

    /// Finding: deleting a link card while its preview loaded, then undoing the delete, brought back a placeholder (the
    /// late preview was dropped as `not_a_link`). Continuing the creation batch, the preview now goes into the deleted
    /// card, so undoing the delete restores it complete; undoing the creation still removes everything.
    func testPreviewOfACardDeletedWhileLoadingSurvivesUndoOfTheDelete() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        t.on("https://ex.test/a", html: "<html><head><meta property=\"og:title\" content=\"Página A\"></head></html>")
        let created = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://ex.test/a") }
        let batch = try XCTUnwrap(created.batch?.id)
        let deleted = try XCTUnwrap(try store.write(actor: user) { try $0.delete([created.value.id]) }.batch?.id)

        let outcome = try await store.fillLinkPreview(itemId: created.value.id, actor: user, continuing: batch, using: previewer(t))
        XCTAssertEqual(outcome.skipped, "deleted")
        XCTAssertNil(outcome.item)
        XCTAssertEqual(outcome.changeCount, 1)
        XCTAssertNil(try store.item(created.value.id), "still deleted")

        let undoDelete = try XCTUnwrap(try store.write(actor: user) { try $0.undoBatch(deleted) }.batch?.id)
        XCTAssertEqual(try store.item(created.value.id)?.content.title, "Página A")
        // Redo the delete, undo it again: still complete.
        let redo = try XCTUnwrap(try store.write(actor: user) { try $0.undoBatch(undoDelete) }.batch?.id)
        try store.write(actor: user) { try $0.undoBatch(redo) }
        XCTAssertEqual(try store.item(created.value.id)?.content.title, "Página A")
        try store.write(actor: user) { try $0.undoBatch(batch) }
        XCTAssertNil(try store.item(created.value.id), "undoing the creation removes card and preview")
    }

    /// Without a batch to continue (a refresh, a fill not tied to the creation), a deleted card is left alone.
    func testDeletedCardWithoutCreationBatchIsSkipped() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        t.on("https://ex.test/a", html: "<html><head><title>A</title></head></html>")
        let card = try store.write(actor: user) { try $0.addLink(to: b.id, url: "https://ex.test/a") }.value
        try store.write(actor: user) { try $0.delete([card.id]) }
        for mode in [LinkPreviewMode.fill, .refresh] {
            let o = try await store.fillLinkPreview(itemId: card.id, actor: user, mode: mode, using: previewer(t))
            XCTAssertEqual(o.skipped, "deleted")
            XCTAssertEqual(o.changeCount, 0)
        }
        XCTAssertTrue(t.requests.isEmpty, "nothing is fetched for a deleted card")
        let many = try await store.fillLinkPreviews(itemIds: [card.id], actor: user, using: previewer(t))
        XCTAssertEqual(many.map(\.skipped), ["deleted"], "fillLinkPreviews reports deleted, not not_a_link")
    }

    // MARK: Multi-card fills written as each preview resolves (low)

    /// A transport where one URL answers only once `onWait` says so (or after 5 s).
    final class GatedTransport: HTTPTransport, @unchecked Sendable {
        let inner = StubTransport()
        let slow: String
        var onWait: (@Sendable () -> Bool)?
        init(slow: String) { self.slow = slow }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            if request.url == slow {
                let start = Date()
                while Date().timeIntervalSince(start) < 5 {
                    if onWait?() ?? false { break }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            return try await inner.send(request)
        }
    }

    /// Finding: pasting several URLs waited for the slowest preview before writing any. Each preview is now written as
    /// soon as it resolves, all in one batch.
    func testFastPreviewsAreWrittenBeforeTheSlowOneResolves() async throws {
        let b = try makeBoard("B")
        let t = GatedTransport(slow: "https://lento.test/")
        t.inner.on("https://lento.test/", html: "<html><head><title>Lenta</title></head></html>")
        t.inner.on("https://rapida.test/", html: "<html><head><title>Rápida</title></head></html>")
        let created = try store.write(actor: user, intent: "Pegar") { w in
            [try w.addLink(to: b.id, url: "https://lento.test/").id, try w.addLink(to: b.id, url: "https://rapida.test/").id]
        }
        let reader = try secondStore()
        let fastId = created.value[1]
        let sawFastFirst = LockedFlag()
        t.onWait = {
            let written = (try? reader.item(fastId))??.content.title == "Rápida"
            if written { sawFastFirst.set() }
            return written
        }
        var written: [Int] = []
        let outcomes = try await store.fillLinkPreviews(itemIds: created.value, actor: user, continuing: created.batch?.id,
                                                        using: previewer(t), onWrite: { i, _ in written.append(i) })
        XCTAssertEqual(written, [1, 0], "onWrite reports each write, in the order they happen")
        XCTAssertTrue(sawFastFirst.value, "the fast card was written while the slow preview was still loading")
        XCTAssertEqual(outcomes.map { $0.item?.content.title }, ["Lenta", "Rápida"], "outcomes in the order of the ids")
        XCTAssertTrue(outcomes.allSatisfy { $0.batch?.id == created.batch?.id }, "one undo step")
    }

    /// Without a batch to continue, the first write's batch is continued by the others: still one undo step.
    func testFillWithoutBatchIsStillOneUndoStep() async throws {
        let b = try makeBoard("B")
        let t = StubTransport()
        for i in 0..<3 { t.on("https://ex.test/\(i)", html: "<html><head><title>P\(i)</title></head></html>") }
        let ids = try store.write(actor: user) { w in try (0..<3).map { try w.addLink(to: b.id, url: "https://ex.test/\($0)").id } }.value
        let outcomes = try await store.fillLinkPreviews(itemIds: ids, actor: user, intent: "Vistas previas", using: previewer(t))
        let batches = Set(outcomes.compactMap { $0.batch?.id })
        XCTAssertEqual(batches.count, 1)
        try store.write(actor: user) { try $0.undoBatch(batches.first!) }
        XCTAssertTrue(try ids.allSatisfy { try store.item($0)?.content.title == nil })
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return _value }
    func set() { lock.lock(); _value = true; lock.unlock() }
}

final class LockedList: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return _values }
    func append(_ v: String) { lock.lock(); _values.append(v); lock.unlock() }
}
