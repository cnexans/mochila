import XCTest
import Foundation
@testable import LienzoCore

/// Link previews behind a proxy (review round 3, Mac/iPad): with a system HTTP/SOCKS proxy on loopback or the LAN
/// (ClashX, Surge, Proxyman, Charles, a corporate 10.x proxy) the address URLSession connects to is the proxy's, so the
/// post-connect private-address check refused every public preview as `blocked`, and on proxy-only networks the local
/// `getaddrinfo` failed before the proxy was used. The proxy now resolves the origin, as OkHttp does on Android.
final class ProxyTransportTests: XCTestCase {
    func request(_ url: String, allowPrivate: Bool) -> HTTPRequest {
        HTTPRequest(url: url, userAgent: .default, accept: "*/*", maxBytes: 1_000_000, timeout: 5, allowPrivateNetwork: allowPrivate)
    }

    func testProxyListsThatRouteThroughAProxy() {
        let type = kCFProxyTypeKey as String
        XCTAssertFalse(URLSessionTransport.proxyApplies([]))
        XCTAssertFalse(URLSessionTransport.proxyApplies([[type: kCFProxyTypeNone as String]]))
        XCTAssertTrue(URLSessionTransport.proxyApplies([[type: kCFProxyTypeHTTP as String, kCFProxyHostNameKey as String: "127.0.0.1",
                                                         kCFProxyPortNumberKey as String: 7890]]))
        XCTAssertTrue(URLSessionTransport.proxyApplies([[type: kCFProxyTypeSOCKS as String]]))
        // A PAC file may pick a proxy: treated as proxied.
        XCTAssertTrue(URLSessionTransport.proxyApplies([[type: kCFProxyTypeAutoConfigurationURL as String]]))
        XCTAssertTrue(URLSessionTransport.proxyApplies([[type: kCFProxyTypeHTTPS as String], [type: kCFProxyTypeNone as String]]))
    }

    func testPostConnectCheckIgnoresTheProxysAddress() {
        // Direct connection to a private address with a public URL: refused (DNS rebinding).
        XCTAssertTrue(URLSessionTransport.refusesConnection(remoteAddress: "10.0.0.8", viaProxy: false, allowPrivateNetwork: false))
        XCTAssertTrue(URLSessionTransport.refusesConnection(remoteAddress: "::1", viaProxy: false, allowPrivateNetwork: false))
        // The same address as a proxy (ClashX on 127.0.0.1, a corporate proxy on 10.x): the proxy resolved the origin.
        XCTAssertFalse(URLSessionTransport.refusesConnection(remoteAddress: "127.0.0.1", viaProxy: true, allowPrivateNetwork: false))
        XCTAssertFalse(URLSessionTransport.refusesConnection(remoteAddress: "10.0.0.8", viaProxy: true, allowPrivateNetwork: false))
        XCTAssertFalse(URLSessionTransport.refusesConnection(remoteAddress: "93.184.216.34", viaProxy: false, allowPrivateNetwork: false))
        XCTAssertFalse(URLSessionTransport.refusesConnection(remoteAddress: "192.168.1.10", viaProxy: false, allowPrivateNetwork: true))
        XCTAssertFalse(URLSessionTransport.refusesConnection(remoteAddress: nil, viaProxy: false, allowPrivateNetwork: false))
    }

    /// A public page fetched through a proxy on 127.0.0.1 arrives (it used to fail `blocked` with
    /// "connected to a private network address (127.0.0.1)"). The origin's name is never resolved locally.
    func testPublicPageThroughLoopbackProxyIsNotBlocked() async throws {
        let page = Data("<html><head><title>Por el proxy</title></head></html>".utf8)
        let proxy = try LocalHTTPServer(response: LocalHTTPServer.response(headers: ["Content-Type": "text/html"], body: page))
        defer { proxy.stop() }
        let transport = URLSessionTransport(httpProxyHost: "127.0.0.1", port: Int(proxy.port))
        // `.invalid` never resolves (RFC 2606): only the proxy can answer it.
        let response = try await transport.send(request("http://pagina.invalid/articulo", allowPrivate: false))
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.body, page)
        XCTAssertEqual(proxy.connections, 1)
    }

    /// The proxy does not open the user's LAN to pages: private literals are refused before anything is sent.
    func testPrivateLiteralIsRefusedEvenWithAProxy() async throws {
        let proxy = try LocalHTTPServer(response: LocalHTTPServer.response(headers: [:], body: Data("secreto".utf8)))
        defer { proxy.stop() }
        let transport = URLSessionTransport(httpProxyHost: "127.0.0.1", port: Int(proxy.port))
        for url in ["http://192.168.1.1/admin", "http://localhost:8080/", "http://nas.local/"] {
            do {
                _ = try await transport.send(request(url, allowPrivate: false))
                XCTFail("\(url) must be refused")
            } catch let error as HTTPTransportError {
                XCTAssertEqual(error.kind, .blocked, url)
            }
        }
        XCTAssertEqual(proxy.connections, 0)
        // The user's own LAN URL still goes (through the proxy).
        let r = try await transport.send(request("http://192.168.1.1/admin", allowPrivate: true))
        XCTAssertEqual(r.body, Data("secreto".utf8))
    }
}
