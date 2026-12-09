import XCTest
import Foundation
@testable import LienzoCore

/// A one-route HTTP server on 127.0.0.1 (POSIX sockets, no network): every connection gets `response` (raw bytes),
/// or nothing at all when `stall` (the connection stays open until the server stops).
final class LocalHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let response: Data
    private let stall: Bool
    private let lock = NSLock()
    private var _connections = 0
    private var open: [Int32] = []
    private var stopped = false
    var connections: Int { lock.lock(); defer { lock.unlock() }; return _connections }

    init(response: Data, stall: Bool = false) throws {
        self.response = response
        self.stall = stall
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(sock, 8) == 0 else { close(sock); throw HTTPTransportError("cannot listen") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) }
        }
        fd = sock
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in serve() }
    }

    /// A response with `headers` and `body` (Content-Length added unless `chunked`).
    static func response(status: String = "200 OK", headers: [String: String], body: Data, chunked: Bool = false) -> Data {
        var head = "HTTP/1.1 \(status)\r\nConnection: close\r\n"
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
        var out = Data()
        if chunked {
            head += "Transfer-Encoding: chunked\r\n\r\n"
            out.append(Data(head.utf8))
            var offset = 0
            while offset < body.count {
                let n = min(16_384, body.count - offset)
                out.append(Data((String(n, radix: 16) + "\r\n").utf8))
                out.append(body.subdata(in: offset..<(offset + n)))
                out.append(Data("\r\n".utf8))
                offset += n
            }
            out.append(Data("0\r\n\r\n".utf8))
        } else {
            head += "Content-Length: \(body.count)\r\n\r\n"
            out.append(Data(head.utf8))
            out.append(body)
        }
        return out
    }

    private func serve() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            lock.lock()
            _connections += 1
            if stopped { lock.unlock(); close(client); return }
            open.append(client)
            lock.unlock()
            Thread.detachNewThread { [self] in handle(client) }
        }
    }

    private func handle(_ client: Int32) {
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !request.contains(Data("\r\n\r\n".utf8)) {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { return }
            request.append(contentsOf: buffer[0..<n])
        }
        if stall { return }
        response.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(client, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
        shutdown(client, SHUT_WR)
    }

    func stop() {
        lock.lock()
        stopped = true
        let clients = open
        open = []
        lock.unlock()
        for c in clients { close(c) }
        shutdown(fd, SHUT_RDWR)
        close(fd)
    }
}

/// Review round 5 (core): link-preview transport safety (compressed bodies, private networks, timeouts), the whole-
/// preview deadline, and the app configuration that lets previews read http:// pages.
final class ReviewRound5CoreTests: XCTestCase {
    func request(_ url: String, maxBytes: Int = 1_000_000, timeout: TimeInterval = 5, allowPrivate: Bool = true) -> HTTPRequest {
        HTTPRequest(url: url, userAgent: .default, accept: "*/*", maxBytes: maxBytes, timeout: timeout, allowPrivateNetwork: allowPrivate)
    }

    func kind(of body: () async throws -> HTTPResponse) async -> HTTPTransportError.Kind? {
        do { _ = try await body(); return nil } catch let e as HTTPTransportError { return e.kind } catch { return .other }
    }

    /// Finding: a gzip bomb (a small compressed body that inflates to gigabytes) was inflated whole in memory. A
    /// compressed body that could inflate past `maxBytes` is now refused before it is read.
    func testCompressedBodyThatCouldInflatePastTheCapIsRefused() async throws {
        let zeros = Data(count: 64 * 1024 * 1024)
        let deflated = try (zeros as NSData).compressed(using: .zlib) as Data
        XCTAssertGreaterThan(deflated.count, 1_000_000 / 1032)
        let server = try LocalHTTPServer(response: LocalHTTPServer.response(
            headers: ["Content-Type": "text/html", "Content-Encoding": "deflate"], body: deflated))
        defer { server.stop() }
        let started = Date()
        do {
            _ = try await URLSessionTransport().send(request("http://127.0.0.1:\(server.port)/bomba"))
            XCTFail("a compressed body larger than maxBytes / 1032 must be refused")
        } catch let e as HTTPTransportError {
            XCTAssertTrue(e.message.contains("compressed response refused"), e.message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        // Without a Content-Length (chunked) the inflated size is unknown: refused too.
        let chunked = try LocalHTTPServer(response: LocalHTTPServer.response(
            headers: ["Content-Type": "text/html", "Content-Encoding": "gzip"], body: Data(repeating: 1, count: 40_000), chunked: true))
        defer { chunked.stop() }
        let k = await kind { try await URLSessionTransport().send(request("http://127.0.0.1:\(chunked.port)/x")) }
        XCTAssertEqual(k, .other)
    }

    func testSmallCompressedBodyIsInflated() async throws {
        let html = Data(String(repeating: "<p>hola</p>", count: 40).utf8)
        let deflated = try (html as NSData).compressed(using: .zlib) as Data
        XCTAssertLessThanOrEqual(deflated.count, 1_000_000 / 1032)
        let server = try LocalHTTPServer(response: LocalHTTPServer.response(
            headers: ["Content-Type": "text/html", "Content-Encoding": "deflate"], body: deflated))
        defer { server.stop() }
        let r = try await URLSessionTransport().send(request("http://127.0.0.1:\(server.port)/pequeno"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.body, html)
    }

    func testIdentityIsRequested() {
        XCTAssertTrue(URLSessionTransport.isSafeEncoding(HTTPURLResponse(url: URL(string: "https://a.test")!, statusCode: 200,
                                                                         httpVersion: nil, headerFields: [:])!, maxBytes: 10))
        let br = HTTPURLResponse(url: URL(string: "https://a.test")!, statusCode: 200, httpVersion: nil,
                                 headerFields: ["Content-Encoding": "br", "Content-Length": "5"])!
        XCTAssertFalse(URLSessionTransport.isSafeEncoding(br, maxBytes: 1_000_000))
    }

    /// Finding: no SSRF guard. A private address the request may not reach is refused without connecting.
    func testPrivateAddressIsBlockedWithoutConnecting() async throws {
        let server = try LocalHTTPServer(response: LocalHTTPServer.response(headers: [:], body: Data("secreto".utf8)))
        defer { server.stop() }
        let k = await kind { try await URLSessionTransport().send(request("http://127.0.0.1:\(server.port)/", allowPrivate: false)) }
        XCTAssertEqual(k, .blocked)
        let k2 = await kind { try await URLSessionTransport().send(request("http://localhost:\(server.port)/", allowPrivate: false)) }
        XCTAssertEqual(k2, .blocked)
        XCTAssertEqual(server.connections, 0)
        // The user's own URL on the LAN is allowed.
        let r = try await URLSessionTransport().send(request("http://127.0.0.1:\(server.port)/", allowPrivate: true))
        XCTAssertEqual(r.body, Data("secreto".utf8))
    }

    /// A page on the internet cannot make the previewer fetch the user's LAN (og:image, redirects, icons).
    func testPreviewOfPublicPageNeverRequestsPrivateAddresses() async throws {
        let t = StubTransport()
        t.on("https://pub.test/", html: """
            <html><head><meta property="og:title" content="Pública"><meta property="og:image" content="http://192.168.1.1/admin.png">
            <link rel="icon" href="http://localhost:631/icon.png"></head></html>
            """)
        t.on("https://pub.test/salto", status: 302, location: "http://10.0.0.2/interno")
        let p = await LinkPreviewer(isEnabled: true, transport: t).preview("https://pub.test/")
        XCTAssertEqual(p?.title, "Pública")
        _ = await LinkPreviewer(isEnabled: true, transport: t).preview("https://pub.test/salto")
        let hosts = t.requests.compactMap { URLComponents(string: $0.url)?.host }
        XCTAssertFalse(hosts.contains { NetworkAddress.isPrivateHost($0) }, "\(hosts)")
        XCTAssertTrue(t.requests.allSatisfy { !$0.allowPrivateNetwork })
    }

    /// Finding: an unreachable host took 24 s (page, browser retry, favicon). Connection-level failures are
    /// `unreachable` and the origin is not asked again.
    func testRefusedConnectionIsUnreachableAndNotRetried() async throws {
        let server = try LocalHTTPServer(response: Data())
        let port = server.port
        server.stop()   // nothing listens on the port any more: connection refused
        let k = await kind { try await URLSessionTransport().send(request("http://127.0.0.1:\(port)/")) }
        XCTAssertEqual(k, .unreachable)

        let t = CountingTransport { _ in throw HTTPTransportError("cannot connect", kind: .unreachable) }
        let p = await LinkPreviewer(isEnabled: true, transport: t).preview("https://caido.test/notas/plan-anual")
        XCTAssertEqual(p?.source, .derived)
        XCTAssertEqual(p?.title, "Plan anual · caido.test")
        XCTAssertEqual(t.count, 1)
    }

    func testStalledResponseIsTimeout() async throws {
        let server = try LocalHTTPServer(response: Data(), stall: true)
        defer { server.stop() }
        let started = Date()
        let k = await kind { try await URLSessionTransport().send(request("http://127.0.0.1:\(server.port)/", timeout: 1)) }
        XCTAssertEqual(k, .timeout)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    /// The whole preview has a budget: no request starts past it, and the last ones only get what is left.
    func testPreviewDeadlineBoundsEveryRequest() async throws {
        let t = CountingTransport { r in
            try await Task.sleep(nanoseconds: UInt64(min(r.timeout, 0.4) * 1e9))
            if r.url == "https://lento.test/" {
                return HTTPResponse(status: 200, headers: ["content-type": "text/html"], body: Data("""
                    <html><head><meta property="og:title" content="Lento"><meta property="og:image" content="https://lento.test/1.png">
                    <meta name="twitter:image" content="https://lento.test/2.png"><link rel="image_src" href="https://lento.test/3.png">
                    <link rel="icon" href="https://lento.test/a.png"><link rel="apple-touch-icon" href="https://lento.test/b.png"></head></html>
                    """.utf8))
            }
            throw HTTPTransportError("timed out", kind: .timeout)
        }
        let started = Date()
        let p = await LinkPreviewer(isEnabled: true, transport: t, totalTimeout: 1).preview("https://lento.test/")
        XCTAssertEqual(p?.title, "Lento")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.6)
        XCTAssertLessThan(t.count, 5)
        XCTAssertTrue(t.timeouts.allSatisfy { $0 <= 1.0 + 1e-9 })
    }

    /// Finding (high): http:// previews failed in the apps (App Transport Security, Android cleartext policy).
    func testAppsMayLoadPlainHTTP() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for target in ["Lienzo", "LienzoPad", "LienzoShare"] {
            let data = try Data(contentsOf: root.appendingPathComponent("App/\(target)/Info.plist"))
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            let ats = plist["NSAppTransportSecurity"] as? [String: Any]
            XCTAssertEqual(ats?["NSAllowsArbitraryLoads"] as? Bool, true, "\(target)/Info.plist")
        }
        let yml = try String(contentsOf: root.appendingPathComponent("App/project.yml"), encoding: .utf8)
        XCTAssertEqual(yml.components(separatedBy: "NSAllowsArbitraryLoads: true").count - 1, 3, "project.yml: one per app target")
        let manifest = try String(contentsOf: root.appendingPathComponent("android/app/src/main/AndroidManifest.xml"), encoding: .utf8)
        XCTAssertTrue(manifest.contains("android:usesCleartextTraffic=\"true\""), "AndroidManifest.xml")
    }
}

/// Transport answering through a closure; counts requests and records their timeouts.
final class CountingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    private var _timeouts: [TimeInterval] = []
    private let answer: @Sendable (HTTPRequest) async throws -> HTTPResponse
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    var timeouts: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return _timeouts }

    init(_ answer: @escaping @Sendable (HTTPRequest) async throws -> HTTPResponse) { self.answer = answer }

    private func log(_ request: HTTPRequest) { lock.lock(); _count += 1; _timeouts.append(request.timeout); lock.unlock() }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        log(request)
        return try await answer(request)
    }
}
