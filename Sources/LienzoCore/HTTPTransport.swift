import Foundation

// MARK: - Requests and responses

/// Which User-Agent a request sends (`LinkPreviewer`): the honest default, or a desktop browser's for the
/// one retry after a bot-blocked or failed page load. Recorded fixtures match on it.
public enum UserAgentKind: String, Codable, Hashable, Sendable {
    case `default`, browser

    /// `User-Agent` header value.
    public var header: String {
        switch self {
        case .default: return LinkPreviewer.userAgent
        case .browser: return LinkPreviewer.browserUserAgent
        }
    }
}

/// One GET request made by the link previewer. Transports never follow redirects: the previewer does
/// (so every hop is visible to fixtures and identical on every platform).
public struct HTTPRequest: Hashable, Sendable {
    /// Absolute http(s) URL, exactly as requested (fixtures match it verbatim).
    public var url: String
    public var userAgent: UserAgentKind
    /// `Accept` header value.
    public var accept: String
    /// Body bytes kept at most; longer bodies are cut and flagged `truncated`.
    public var maxBytes: Int
    /// Whole-request timeout in seconds.
    public var timeout: TimeInterval
    /// False when the host must not resolve to a private network address (`NetworkAddress.isPrivate(address:)`):
    /// network transports check the addresses the host resolves to, and the one they connected to, and fail with
    /// `blocked` (the previewer sets it to false unless the user's own URL is on a private network).
    public var allowPrivateNetwork: Bool

    public init(url: String, userAgent: UserAgentKind = .default, accept: String = LinkPreviewer.acceptHTML,
                maxBytes: Int, timeout: TimeInterval, allowPrivateNetwork: Bool = true) {
        self.url = url; self.userAgent = userAgent; self.accept = accept; self.maxBytes = maxBytes; self.timeout = timeout
        self.allowPrivateNetwork = allowPrivateNetwork
    }

    /// Request headers (besides `Host`): User-Agent, Accept, Accept-Language.
    public var headers: [String: String] {
        ["User-Agent": userAgent.header, "Accept": accept, "Accept-Language": LinkPreviewer.acceptLanguage]
    }
}

/// Response of one hop (no redirect following).
public struct HTTPResponse: Hashable, Sendable {
    public var status: Int
    /// Header names lowercased.
    public var headers: [String: String]
    /// Body, at most `maxBytes` of the request.
    public var body: Data
    /// True when the body was longer than `maxBytes` (and was cut).
    public var truncated: Bool

    public init(status: Int, headers: [String: String] = [:], body: Data = Data(), truncated: Bool = false) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
        self.truncated = truncated
    }

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// Mime type of `Content-Type` (lowercased, parameters dropped), nil when absent.
    public var mimeType: String? {
        guard let ct = header("content-type") else { return nil }
        let mime = ct.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return mime.isEmpty ? nil : mime
    }

    /// `charset` parameter of `Content-Type` (lowercased, quotes removed).
    public var charset: String? {
        guard let ct = header("content-type") else { return nil }
        return HTMLCharset.charsetParameter(ct)
    }
}

/// Error of a transport (network failure, timeout, missing fixture). The previewer treats every error as a
/// failed hop; `kind` tells it which ones are not worth a retry.
public struct HTTPTransportError: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// Anything else (TLS, a reset connection, a missing fixture…).
        case other
        /// No connection could be made: DNS failure, connection refused, no route, connect timeout. The previewer
        /// asks that origin nothing more (no browser retry, no favicon).
        case unreachable
        /// Connected, but no complete answer in time (or the preview's deadline passed).
        case timeout
        /// A private network address the request was not allowed to reach (`HTTPRequest.allowPrivateNetwork`).
        case blocked
    }
    public var message: String
    public var kind: Kind
    public init(_ message: String, kind: Kind = .other) { self.message = message; self.kind = kind }
    public var description: String { message }
}

/// Performs one HTTP GET without following redirects. Injected into `LinkPreviewer` so tests replay recorded
/// responses (`FixtureTransport`) instead of reaching the network.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Addresses (4 or 16 bytes) `host` resolves to, within `timeout` seconds; nil when unknown (no answer, a transport
    /// that cannot tell). The previewer asks it once per preview, for the host of the user's own URL: when one of its
    /// addresses is private (an intranet or Tailscale name), the whole preview may reach the private network.
    func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]?
}

extension HTTPTransport {
    public func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? { nil }
}

// MARK: - URLSession

/// The real network: one ephemeral `URLSession` data task per hop, redirects returned (not followed), no cookies,
/// no cache, whole request bounded by `timeout`.
///
/// The body is collected by a delegate and the task is cancelled as soon as more than `maxBytes` arrive. URLSession
/// inflates compressed bodies by itself, so a tiny gzip "bomb" could take gigabytes before any cap is seen:
/// requests send `Accept-Encoding: identity`, and a response that is compressed anyway is refused when its headers
/// arrive, unless it is gzip/deflate with a `Content-Length` of at most `maxBytes / 1032` (deflate's largest
/// expansion), whose decoded size therefore fits the cap. (CFNetwork may already have inflated the compressed bytes
/// that came in the same read as the headers, ~128 KB → ~130 MB at worst, released right after.)
///
/// With `allowPrivateNetwork == false` the host's addresses are resolved first (`getaddrinfo`) and the request is
/// refused (`blocked`) when one is private; after the transfer, the address actually connected to is checked
/// again (`URLSessionTaskMetrics.remoteAddress`), so a DNS answer that changed in between (rebinding) never hands
/// a private server's response to the caller.
///
/// Through a proxy (the system's HTTP/HTTPS/SOCKS settings or a PAC file: ClashX, Surge, Proxyman, a corporate
/// 10.x proxy), the address connected to is the proxy's, often on loopback or the LAN, and the origin's name may
/// not resolve locally at all (proxy-only networks). So when a proxy applies to the URL
/// (`CFNetworkCopyProxiesForURL` names one; a PAC file counts) both the local lookup and the post-connect check
/// are skipped (`URLSessionTaskMetrics.isProxyConnection` cannot tell: it stays false for plain-HTTP proxying):
/// the proxy resolves the origin, as on Android, where OkHttp hands proxied calls to the proxy without asking its
/// `Dns`.
/// Private literals (`127.0.0.1`, `localhost`, `*.local`…) are still refused before anything is sent.
public struct URLSessionTransport: HTTPTransport {
    /// An HTTP proxy used instead of the system settings (tests); nil = the system's proxy settings.
    let httpProxy: HTTPProxy?

    struct HTTPProxy: Sendable {
        var host: String
        var port: Int
    }

    public init() { httpProxy = nil }

    /// Sends every request through the HTTP proxy at `host:port` (http and https URLs), ignoring the system settings.
    init(httpProxyHost host: String, port: Int) { httpProxy = HTTPProxy(host: host, port: port) }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard let url = URL(string: request.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw HTTPTransportError("unsupported URL: \(request.url)")
        }
        // Behind a proxy the proxy resolves the origin (the name may not even resolve here) and the address
        // connected to is the proxy's.
        let viaProxy = !request.allowPrivateNetwork && (httpProxy != nil || Self.systemProxyApplies(to: url))
        if !request.allowPrivateNetwork {
            if NetworkAddress.isPrivateHost(host) {
                throw HTTPTransportError("private network address refused: \(host)", kind: .blocked)
            }
            if !viaProxy { try await Self.checkResolvedAddresses(host) }
        }
        let config = URLSessionConfiguration.ephemeral
        if let httpProxy {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": httpProxy.host, "HTTPPort": httpProxy.port,
                "HTTPSEnable": 1, "HTTPSProxy": httpProxy.host, "HTTPSPort": httpProxy.port,
            ]
        }
        config.timeoutIntervalForRequest = request.timeout
        config.timeoutIntervalForResource = request.timeout
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        let collector = Collector(maxBytes: request.maxBytes, allowPrivateNetwork: request.allowPrivateNetwork, viaProxy: viaProxy,
                                  timeout: request.timeout)
        let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var r = URLRequest(url: url, timeoutInterval: request.timeout)
        for (k, v) in request.headers { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: r)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HTTPResponse, Error>) in
                collector.start(task, continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// `getaddrinfo` off the cooperative pool, given up after `timeout` (the lookup itself finishes in the background).
    public func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<[[UInt8]]?, Never>?
            init(_ c: CheckedContinuation<[[UInt8]]?, Never>) { continuation = c }
            func resume(_ value: [[UInt8]]?) {
                lock.lock(); let c = continuation; continuation = nil; lock.unlock()
                c?.resume(returning: value)
            }
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<[[UInt8]]?, Never>) in
            let once = Once(continuation)
            DispatchQueue.global(qos: .utility).async { once.resume(Self.resolve(host)) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, timeout)) { once.resume(nil) }
        }
    }

    /// Resolves `host` (off the cooperative pool) and throws `blocked` when an address is private, `unreachable`
    /// when the name does not resolve.
    static func checkResolvedAddresses(_ host: String) async throws {
        let addresses: [[UInt8]]? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: resolve(host)) }
        }
        guard let addresses, !addresses.isEmpty else {
            throw HTTPTransportError("cannot resolve \(host)", kind: .unreachable)
        }
        if addresses.contains(where: NetworkAddress.isPrivate(address:)) {
            throw HTTPTransportError("\(host) resolves to a private network address", kind: .blocked)
        }
    }

    /// Raw addresses (4 or 16 bytes) of `host`, nil when it does not resolve.
    static func resolve(_ host: String) -> [[UInt8]]? {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(first) }
        var out: [[UInt8]] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let n = node {
            if let addr = n.pointee.ai_addr {
                if n.pointee.ai_family == AF_INET {
                    addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                        var a = sin.pointee.sin_addr
                        out.append(withUnsafeBytes(of: &a) { Array($0) })
                    }
                } else if n.pointee.ai_family == AF_INET6 {
                    addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { sin6 in
                        var a = sin6.pointee.sin6_addr
                        out.append(withUnsafeBytes(of: &a) { Array($0) })
                    }
                }
            }
            node = n.pointee.ai_next
        }
        return out
    }

    /// True when the system's proxy settings route `url` through a proxy (HTTP, HTTPS, SOCKS, or a PAC file that
    /// may), false for a direct connection.
    static func systemProxyApplies(to url: URL) -> Bool {
        #if canImport(CFNetwork)
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return false }
        let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]] ?? []
        return proxyApplies(proxies)
        #else
        return false
        #endif
    }

    /// True when a `CFNetworkCopyProxiesForURL` answer names anything other than a direct connection
    /// (`kCFProxyTypeNone`). A PAC entry counts: it may pick a proxy.
    static func proxyApplies(_ proxies: [[String: Any]]) -> Bool {
        #if canImport(CFNetwork)
        let typeKey = kCFProxyTypeKey as String, direct = kCFProxyTypeNone as String
        #else
        let typeKey = "kCFProxyTypeKey", direct = "kCFProxyTypeNone"
        #endif
        return proxies.contains { ($0[typeKey] as? String ?? direct) != direct }
    }

    /// True when a finished transaction must be refused: it reached a private address directly although the request
    /// was not allowed to. Through a proxy the address is the proxy's (the proxy resolved the origin).
    static func refusesConnection(remoteAddress: String?, viaProxy: Bool, allowPrivateNetwork: Bool) -> Bool {
        guard !allowPrivateNetwork, !viaProxy, let remoteAddress, let bytes = addressBytes(remoteAddress) else { return false }
        return NetworkAddress.isPrivate(address: bytes)
    }

    /// True when the body is not compressed (`Content-Encoding` absent or `identity`), or is gzip/deflate small
    /// enough (`Content-Length` ≤ `maxBytes / 1032`) that it cannot inflate past `maxBytes`.
    static func isSafeEncoding(_ http: HTTPURLResponse, maxBytes: Int) -> Bool {
        let encoding = (http.value(forHTTPHeaderField: "Content-Encoding") ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if encoding.isEmpty || encoding == "identity" { return true }
        guard ["gzip", "x-gzip", "deflate"].contains(encoding),
              let length = http.value(forHTTPHeaderField: "Content-Length").flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) })
        else { return false }
        return length <= maxBytes / 1032
    }

    /// Address text of `URLSessionTaskMetrics` (`93.184.216.34`, `2606:2800::1`, possibly with a zone) as bytes.
    static func addressBytes(_ text: String) -> [UInt8]? {
        var t = text
        if t.hasPrefix("["), t.hasSuffix("]") { t = String(t.dropFirst().dropLast()) }
        if let zone = t.firstIndex(of: "%") { t = String(t[..<zone]) }
        if t.contains(":") { return NetworkAddress.parseIPv6(t) }
        let parts = t.split(separator: ".")
        guard parts.count == 4 else { return nil }
        let bytes = parts.compactMap { UInt8($0) }
        return bytes.count == 4 ? bytes : nil
    }

    /// Collects one task's response: headers, body up to `maxBytes`, metrics; resumes the continuation once.
    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let maxBytes: Int
        let allowPrivateNetwork: Bool
        /// A proxy applies to the request (`URLSessionTransport.send`).
        let viaProxy: Bool
        let timeout: TimeInterval
        private let lock = NSLock()
        private var continuation: CheckedContinuation<HTTPResponse, Error>?
        private var response: HTTPURLResponse?
        private var body = Data()
        private var truncated = false
        private var isRedirect = false
        private var timedOut = false
        private var refused: HTTPTransportError?
        private var metrics: URLSessionTaskMetrics?
        private var timer: DispatchWorkItem?

        init(maxBytes: Int, allowPrivateNetwork: Bool, viaProxy: Bool, timeout: TimeInterval) {
            self.maxBytes = maxBytes; self.allowPrivateNetwork = allowPrivateNetwork; self.viaProxy = viaProxy; self.timeout = timeout
        }

        func start(_ task: URLSessionDataTask, _ continuation: CheckedContinuation<HTTPResponse, Error>) {
            lock.lock()
            self.continuation = continuation
            // URLSession's own timeouts cover idle and resource time; this also bounds a slow trickle.
            let item = DispatchWorkItem { [weak self, weak task] in
                guard let self else { return }
                self.lock.lock(); self.timedOut = true; self.lock.unlock()
                task?.cancel()
            }
            timer = item
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + max(0.1, timeout) + 0.25, execute: item)
            task.resume()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            lock.lock()
            let http = response as? HTTPURLResponse
            self.response = http
            // Redirect bodies are not needed.
            let redirect = (300..<400).contains(http?.statusCode ?? 0)
            isRedirect = redirect
            if !redirect, let http, !URLSessionTransport.isSafeEncoding(http, maxBytes: maxBytes) {
                refused = HTTPTransportError("compressed response refused (\(http.value(forHTTPHeaderField: "Content-Encoding") ?? "?"))")
            }
            let cancel = redirect || refused != nil
            lock.unlock()
            completionHandler(cancel ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard !truncated else { lock.unlock(); return }
            let room = maxBytes - body.count
            if data.count > room {
                body.append(data.prefix(max(0, room)))
                truncated = true
                lock.unlock()
                dataTask.cancel()
                return
            }
            body.append(data)
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            lock.lock(); self.metrics = metrics; lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            timer?.cancel()
            let result: Result<HTTPResponse, Error>
            let transaction = metrics?.transactionMetrics.last
            if let refused {
                result = .failure(refused)
            } else if let address = transaction?.remoteAddress,
                      URLSessionTransport.refusesConnection(remoteAddress: address,
                                                            viaProxy: viaProxy || transaction?.isProxyConnection == true,
                                                            allowPrivateNetwork: allowPrivateNetwork) {
                result = .failure(HTTPTransportError("connected to a private network address (\(address))", kind: .blocked))
            } else if let http = response, error == nil || truncated || isRedirect {
                var headers: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
                }
                result = .success(HTTPResponse(status: http.statusCode, headers: headers, body: isRedirect ? Data() : body,
                                               truncated: truncated))
            } else {
                let connected = transaction?.connectEndDate != nil || transaction?.isReusedConnection == true || response != nil
                result = .failure(Self.mapError(error, timedOut: timedOut, connected: connected, timeout: timeout))
            }
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }

        static func mapError(_ error: Error?, timedOut: Bool, connected: Bool, timeout: TimeInterval) -> HTTPTransportError {
            let code = (error as? URLError)?.code
            switch code {
            case .cannotFindHost?, .cannotConnectToHost?, .dnsLookupFailed?, .notConnectedToInternet?, .internationalRoamingOff?,
                 .dataNotAllowed?:
                return HTTPTransportError(error?.localizedDescription ?? "unreachable", kind: .unreachable)
            case .timedOut?:
                return HTTPTransportError("timed out after \(Int(timeout)) s", kind: connected ? .timeout : .unreachable)
            default:
                if timedOut { return HTTPTransportError("timed out after \(Int(timeout)) s", kind: connected ? .timeout : .unreachable) }
                return HTTPTransportError(error?.localizedDescription ?? "no response")
            }
        }
    }
}

// MARK: - Fixtures

/// Replays recorded HTTP exchanges from a directory (`conformance/http/<case>/`):
///
/// ```
/// exchanges.json   {"description", "exchanges": [{"url", "ua"?, "status", "headers"?, "body"?, "error"?, "errorKind"?}]}
/// <body files>     raw response bodies named by "body"
/// ```
/// A request matches the first exchange with the same `url` (verbatim) whose `ua` is absent or equal to the
/// request's `UserAgentKind`. An exchange with `error` fails like a network error; a request with no matching
/// exchange fails too ("no fixture"). Bodies are cut at `maxBytes` exactly as the network transport cuts them.
/// Every request is logged (`requests`) so tests can pin the order of hops.
public final class FixtureTransport: HTTPTransport, @unchecked Sendable {
    public struct Exchange: Codable, Hashable, Sendable {
        public var url: String
        public var ua: UserAgentKind?
        public var status: Int?
        public var headers: [String: String]?
        public var body: String?
        public var error: String?
        /// `HTTPTransportError.Kind` of `error` (default `other`): `unreachable`, `timeout`, `blocked`.
        public var errorKind: HTTPTransportError.Kind?
    }

    struct File: Codable {
        var description: String?
        /// What host names resolve to (`resolveHost`): `{"nas.example.com": ["192.168.1.10"]}`; IPv4 or IPv6 text.
        var hosts: [String: [String]]?
        var exchanges: [Exchange]
    }

    public let directory: URL
    public let exchanges: [Exchange]
    /// `hosts` of the file (names lowercased).
    public let hosts: [String: [String]]
    private let lock = NSLock()
    private var log: [HTTPRequest] = []

    /// Loads `<directory>/exchanges.json`. Throws `not_found` / `invalid`.
    public init(directory: URL) throws {
        self.directory = directory
        let file = directory.appendingPathComponent("exchanges.json")
        let data: Data
        do { data = try Data(contentsOf: file) } catch {
            throw LienzoError(.notFound, "no HTTP fixtures at \(file.path)")
        }
        do {
            let parsed = try JSONDecoder().decode(File.self, from: data)
            exchanges = parsed.exchanges
            hosts = Dictionary((parsed.hosts ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        } catch {
            throw LienzoError(.invalid, "bad HTTP fixture file \(file.path): \(error)")
        }
    }

    /// The addresses `hosts` lists for `host`; nil when it lists none (an unknown name is not private).
    public func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? {
        guard let texts = hosts[host.lowercased()] else { return nil }
        return texts.compactMap { NetworkAddress.parseIPv6($0) ?? URLSessionTransport.addressBytes($0) }
    }

    /// Requests sent so far, in order.
    public var requests: [HTTPRequest] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    private func record(_ request: HTTPRequest) {
        lock.lock(); defer { lock.unlock() }
        log.append(request)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        record(request)
        guard let ex = exchanges.first(where: { $0.url == request.url && ($0.ua == nil || $0.ua == request.userAgent) }) else {
            throw HTTPTransportError("no fixture for \(request.url) (\(request.userAgent.rawValue) user agent)")
        }
        if let error = ex.error { throw HTTPTransportError(error, kind: ex.errorKind ?? .other) }
        var body = Data()
        if let name = ex.body {
            do { body = try Data(contentsOf: directory.appendingPathComponent(name)) } catch {
                throw HTTPTransportError("missing fixture body \(name)")
            }
        }
        let truncated = body.count > request.maxBytes
        return HTTPResponse(status: ex.status ?? 200, headers: ex.headers ?? [:], body: truncated ? body.prefix(request.maxBytes) : body,
                            truncated: truncated)
    }
}

/// Records every exchange of a wrapped transport into a fixture directory in `FixtureTransport`'s format
/// (used manually, with live network, to capture new conformance cases: `LIENZO_HTTP_RECORD=<dir>`).
/// Bodies are saved untrimmed; trim HTML to what the previewer reads before committing them.
public final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    public let base: HTTPTransport
    public let directory: URL
    private let lock = NSLock()

    public init(base: HTTPTransport = URLSessionTransport(), directory: URL) {
        self.base = base
        self.directory = directory
    }

    public func resolveHost(_ host: String, timeout: TimeInterval) async -> [[UInt8]]? {
        await base.resolveHost(host, timeout: timeout)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        do {
            let response = try await base.send(request)
            try save(request, response: response, error: nil)
            return response
        } catch {
            try? save(request, response: nil, error: "\(error)", kind: (error as? HTTPTransportError)?.kind)
            throw error
        }
    }

    private func save(_ request: HTTPRequest, response: HTTPResponse?, error: String?, kind: HTTPTransportError.Kind? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("exchanges.json")
        var existing = (try? JSONDecoder().decode(FixtureTransport.File.self, from: Data(contentsOf: file)))
            ?? FixtureTransport.File(description: nil, hosts: nil, exchanges: [])
        // A second request for the same URL and user agent replays the first recording: keep only that one.
        if existing.exchanges.contains(where: { $0.url == request.url && $0.ua == request.userAgent }) { return }
        var ex = FixtureTransport.Exchange(url: request.url, ua: request.userAgent, status: response?.status, headers: nil,
                                           body: nil, error: error, errorKind: kind == .other ? nil : kind)
        if let response {
            var headers: [String: String] = [:]
            for key in ["content-type", "location"] { if let v = response.header(key) { headers[key] = v } }
            ex.headers = headers
            if !response.body.isEmpty {
                let n = existing.exchanges.count + 1
                let ext = Self.fileExtension(mime: response.mimeType)
                let name = String(format: "%03d", n) + "." + ext
                try response.body.write(to: directory.appendingPathComponent(name))
                ex.body = name
            }
        }
        existing.exchanges.append(ex)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(existing).write(to: file)
    }

    static func fileExtension(mime: String?) -> String {
        switch mime ?? "" {
        case "text/html", "application/xhtml+xml": return "html"
        case "application/json": return "json"
        case "application/pdf": return "pdf"
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/x-icon", "image/vnd.microsoft.icon": return "ico"
        case "image/svg+xml": return "svg"
        default: return "bin"
        }
    }
}
