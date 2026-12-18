import LienzoCore
import XCTest

/// Pasting or dropping several image URLs (review round 3, Mac/iPad): they download side by side within ONE budget
/// for the whole gesture, a dead host is asked only once, and an image on the user's own network (intranet,
/// Tailscale) becomes an image card like a public one.
@MainActor
final class ImageURLPasteTests: XCTestCase {
    private var harness: PreviewHarness!
    private var app: AppModel { harness.app }

    override func tearDown() async throws {
        await harness?.tearDown()
        harness = nil
        try await super.tearDown()
    }

    nonisolated private static let png = makePNG(width: 40, height: 30)

    nonisolated private static func image(_ request: HTTPRequest) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: png)
    }

    /// Requests in flight at once (the most seen).
    private final class InFlight: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private(set) var most = 0
        func enter() { lock.withLock { now += 1; most = max(most, now) } }
        func leave() { lock.withLock { now -= 1 } }
    }

    func test_severalImageURLsDownloadSideBySide() async throws {
        let inFlight = InFlight()
        let transport = ScriptedTransport { request in
            inFlight.enter()
            defer { inFlight.leave() }
            try await Task.sleep(nanoseconds: 600_000_000)
            return Self.image(request)
        }
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: transport))
        try harness.makeBoard()
        let urls = ["https://uno.example.com/a.png", "https://dos.example.com/b.png", "https://tres.example.com/c.png"]
        let start = Date()
        let created = await app.insert(InsertPayload.classify(text: urls.joined(separator: "\n")), at: nil, splitLines: false, gesture: .paste)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(created.map(\.kind), [.image, .image, .image], "every URL becomes an image card, in paste order")
        XCTAssertEqual(inFlight.most, 3, "the downloads ran one after another")
        XCTAssertLessThan(elapsed, 1.5, "three 0.6 s downloads took \(elapsed) s")
    }

    /// Five image URLs on hosts that trickle bytes: the gesture gives up after ONE budget (here 1 s), not one
    /// budget per URL (which made 3 URLs take 60 s behind a single placeholder), and no request gets more time
    /// than is left of it.
    func test_slowImageURLsShareOneBudgetForTheGesture() async throws {
        let transport = ScriptedTransport { request in
            try await Task.sleep(nanoseconds: UInt64(request.timeout * 1_000_000_000))
            throw HTTPTransportError("timed out", kind: .timeout)
        }
        harness = try PreviewHarness(previewer: LinkPreviewer(timeout: 8, transport: transport, totalTimeout: 1))
        try harness.makeBoard()
        let urls = (1...5).map { "https://lento\($0).example.com/foto.png" }
        let start = Date()
        let created = await app.insert(urls.map { .url($0) }, at: nil, splitLines: false, gesture: .paste)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2, "the image downloads took \(elapsed) s with a 1 s budget for the gesture")
        XCTAssertEqual(created.map(\.kind), Array(repeating: .link, count: 5), "images that did not arrive become link cards")
        XCTAssertTrue(transport.requests.allSatisfy { $0.timeout <= 1 }, "\(transport.requests.map(\.timeout))")
        await harness.waitForPreviews()
    }

    /// Three image URLs on a host that cannot be reached: it is asked once in all (by the first download to start, whichever URL it is; the
    /// other downloads and the three link previews do not ask it again), and the cards arrive at once.
    func test_unreachableHostIsAskedOnceForTheWholePaste() async throws {
        let transport = ScriptedTransport { request in
            try await Task.sleep(nanoseconds: 300_000_000)
            throw HTTPTransportError("cannot connect to \(request.url)", kind: .unreachable)
        }
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: transport))
        try harness.makeBoard()
        let urls = ["https://muerto.example.com/a.png", "https://muerto.example.com/b.png", "https://muerto.example.com/c.png"]
        let start = Date()
        let created = await app.insert(urls.map { .url($0) }, at: nil, splitLines: false, gesture: .paste)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(created.map(\.kind), [.link, .link, .link])
        XCTAssertLessThan(elapsed, 0.9, "the dead host was waited for once per URL (\(elapsed) s)")
        await harness.waitForPreviews()
        // Once in all, by whichever download starts first (the downloads run concurrently, so not always a.png).
        XCTAssertEqual(transport.requests.count, 1, "the dead host was asked again: \(transport.requests.map(\.url))")
        XCTAssertTrue(transport.requests.allSatisfy { urls.contains($0.url) }, "\(transport.requests.map(\.url))")
        for (card, url) in zip(created, urls) {
            XCTAssertEqual(harness.item(card.id)?.content.title, URLTools.readableTitle(url))
        }
    }

    /// The origin answers: the URLs waiting for the first answer then all download.
    func test_reachableOriginLetsTheOtherDownloadsGo() async throws {
        let transport = ScriptedTransport { request in
            try await Task.sleep(nanoseconds: 100_000_000)
            return Self.image(request)
        }
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: transport))
        try harness.makeBoard()
        let urls = (1...6).map { "https://fotos.example.com/\($0).png" }
        let created = await app.insert(urls.map { .url($0) }, at: nil, splitLines: false, gesture: .drop)
        XCTAssertEqual(created.map(\.kind), Array(repeating: .image, count: 6))
        XCTAssertEqual(Set(transport.requests.map(\.url)), Set(urls))
    }

    /// An image URL on the user's own network by NAME (a Tailscale MagicDNS name → 100.64/10, an intranet name →
    /// 10.x) is downloaded like a public one (it used to be refused and become a link card showing the same image
    /// as its preview). A name answering a public AND a private address keeps the guard.
    func test_imageURLOnTheUsersNetworkByNameBecomesAnImageCard() async throws {
        let transport = ResolvingTransport(hosts: [
            "nas.tailnet.ts.net": [[100, 64, 1, 2]],
            "wiki.empresa.com": [[10, 1, 2, 3]],
            "mixto.example.com": [[93, 184, 216, 34], [127, 0, 0, 1]],
        ])
        harness = try PreviewHarness(previewer: LinkPreviewer(transport: transport))
        try harness.makeBoard()
        for url in ["https://nas.tailnet.ts.net/foto.png", "https://wiki.empresa.com/diagrama.png"] {
            let created = await app.insert([.url(url)], at: nil, splitLines: false, gesture: .paste)
            XCTAssertEqual(created.map(\.kind), [.image], url)
        }
        let mixed = await app.insert([.url("https://mixto.example.com/foto.png")], at: nil, splitLines: false, gesture: .paste)
        XCTAssertEqual(mixed.map(\.kind), [.link], "a public + private answer must not open the private network")
        XCTAssertEqual(transport.requests.first { $0.url.contains("mixto") }?.allowPrivateNetwork, false)
        await harness.waitForPreviews()
    }
}

/// Resolves the listed names and, like `URLSessionTransport`, refuses (`blocked`) a request to a name that resolves
/// to a private address unless the request allows the private network; answers every other request with a PNG.
private final class ResolvingTransport: HTTPTransport, @unchecked Sendable {
    let hosts: [String: [[UInt8]]]
    private let lock = NSLock()
    private var log: [HTTPRequest] = []
    var requests: [HTTPRequest] { lock.withLock { log } }

    init(hosts: [String: [[UInt8]]]) { self.hosts = hosts }

    func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? { hosts[host] }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { log.append(request) }
        let host = URL(string: request.url)?.host ?? ""
        if !request.allowPrivateNetwork, (hosts[host] ?? []).contains(where: NetworkAddress.isPrivate(address:)) {
            throw HTTPTransportError("\(host) resolves to a private network address", kind: .blocked)
        }
        guard request.url.hasSuffix(".png") else { return HTTPResponse(status: 404) }
        return HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: makePNG(width: 40, height: 30))
    }
}
