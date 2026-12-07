import Foundation

/// An image ready for the asset store: a preview image, a site icon or a rendered PDF page.
public struct PreviewImage: Hashable, Sendable {
    public var data: Data
    public var mime: String
    public var width: Int
    public var height: Int
    /// Where the bytes came from (image URL, or the PDF a page was rendered from).
    public var sourceURL: String
    /// File name for the asset (last path segment of `sourceURL`).
    public var originalName: String?
    /// True when the bytes were produced here (downscaled image, rendered PDF page): they are not the
    /// downloaded bytes and differ between platforms.
    public var reencoded: Bool

    public init(data: Data, mime: String, width: Int, height: Int, sourceURL: String, originalName: String?, reencoded: Bool) {
        self.data = data; self.mime = mime; self.width = width; self.height = height
        self.sourceURL = sourceURL; self.originalName = originalName; self.reencoded = reencoded
    }
}

/// Which step of the resolution chain produced a preview.
public enum LinkPreviewSource: String, Codable, Hashable, Sendable {
    /// YouTube oEmbed + thumbnail.
    case youtube
    /// HTML page metadata.
    case html
    /// A PDF (metadata title / first text line, page 1 rendered).
    case pdf
    /// arXiv abs page metadata (+ page 1 of the paper).
    case arxiv
    /// Another kind of file (an image, a zip…): title from the URL.
    case file
    /// Nothing could be read (network error, bot wall): title derived from the URL.
    case derived
}

/// Everything a link card needs, resolved off the main thread by `LinkPreviewer.preview(_:)`.
/// Store it with `LienzoStore.importPreviewAssets` + `Writer.applyLinkPreview`, or let
/// `LienzoStore.fillLinkPreview` do both.
public struct LinkPreview: Hashable, Sendable {
    /// Normalized URL that was asked for (the card keeps it as its `url`).
    public var url: String
    /// URL the page was finally read from (after redirects and meta refreshes).
    public var finalURL: String?
    /// `.video` for YouTube, else `.link`.
    public var kind: ItemKind
    public var source: LinkPreviewSource
    public var title: String?
    public var summary: String?
    public var siteName: String?
    /// URL of the preview image (og:image, YouTube thumbnail); nil for rendered PDF pages.
    public var imageURL: String?
    /// The first image the page (or video) declares, whether or not it could be downloaded. `image == nil` with a
    /// declared image means the download failed or was unusable: a refresh then keeps the card's stored image
    /// instead of clearing it (`LinkPreviewMode.refresh`).
    public var declaredImageURL: String?
    /// Mime type of the page (`text/html`, `application/pdf`, …).
    public var contentType: String?
    /// YouTube channel.
    public var channel: String?
    public var videoId: String?
    /// Preview image (downloaded, ≤ 1200 px, or the rendered first page of a PDF).
    public var image: PreviewImage?
    /// Site icon, only looked for when there is no preview image.
    public var icon: PreviewImage?

    public init(url: String, kind: ItemKind = .link, source: LinkPreviewSource) {
        self.url = url; self.kind = kind; self.source = source
    }

    /// True when something was read from the network (anything but `.derived`).
    public var didFetch: Bool { source != .derived }

    /// The text part.
    public var metadata: LinkMetadata {
        LinkMetadata(url: url, title: title, summary: summary, imageURL: imageURL, siteName: siteName, videoId: videoId,
                     channel: channel, contentType: contentType)
    }
}

/// Resolves link previews (docs/SPEC.md "Link previews"; algorithm in docs/CORE_API.md § Link previews).
///
/// Never throws: whatever fails, `preview` returns the best it could get (at worst a title derived from the
/// URL). Returns nil only when disabled (`LIENZO_NO_NETWORK=1`, `isEnabled = false`) or for URLs that are not
/// http(s). Requests go through `transport` (the network, or recorded fixtures in tests); every request has an
/// 8 s timeout. Never call it inside a `write`.
public struct LinkPreviewer: Sendable {
    /// Default `User-Agent` (honest, browser-compatible).
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Lienzo/\(LienzoVersion.current)"
    /// Desktop browser `User-Agent` for the one retry after a blocked or failed page load.
    public static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    public static let acceptHTML = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    public static let acceptImage = "image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8,*/*;q=0.5"
    public static let acceptJSON = "application/json,*/*;q=0.5"
    public static let acceptLanguage = "es-ES,es;q=0.9,en;q=0.8"

    /// Body cap of a page load (HTML or PDF).
    public static let maxPageBytes = 20 * 1024 * 1024
    /// Body cap of a preview image or icon.
    public static let maxImageBytes = 5 * 1024 * 1024
    /// Body cap of the YouTube oEmbed JSON.
    public static let maxJSONBytes = 256 * 1024
    /// HTTP redirects followed per request.
    public static let maxRedirects = 10
    /// `<meta http-equiv="refresh">` hops followed per page load.
    public static let maxRefreshes = 3
    /// Icon candidates tried at most.
    public static let maxIconAttempts = 4
    /// Preview image candidates (og:image, twitter:image, image_src, article image) tried at most.
    public static let maxImageAttempts = 3
    /// Lowercased markers of bot walls / captcha pages (only checked on pages without `og:title`/`og:image`).
    public static let botWallMarkers = [
        "validatecaptcha", "captcha-delivery.com", "cf-chl-", "challenges.cloudflare.com", "px-captcha",
        "_incapsula_resource", "are you a robot", "robot check", "verify you are human", "unusual traffic",
        "automated access", "awswaf", "challenge.js", "not a robot",
    ]
    /// Response header of an AWS WAF challenge (`x-amzn-waf-action: challenge`): the page is a bot wall whatever it says.
    public static let wafActionHeader = "x-amzn-waf-action"

    /// Per-request timeout in seconds.
    public var timeout: TimeInterval
    /// Budget of a whole `preview` call in seconds: a request is never started past it, and the last ones get only
    /// what is left of it.
    public var totalTimeout: TimeInterval
    public var isEnabled: Bool
    /// Bytes of HTML parsed (from the start of the page).
    public var maxBytes: Int
    public var transport: HTTPTransport

    /// - `transport`: nil = from the environment: `LIENZO_HTTP_FIXTURES=<dir>` replays recorded responses
    ///   (`FixtureTransport`, enabled even with `LIENZO_NO_NETWORK=1`), `LIENZO_HTTP_RECORD=<dir>` records the
    ///   live responses there, else the network (`URLSessionTransport`).
    /// - `isEnabled`: nil = an explicit transport or `LIENZO_HTTP_FIXTURES` enable it; else `NetworkPolicy.isEnabled`.
    public init(timeout: TimeInterval = 8, isEnabled: Bool? = nil, maxBytes: Int = 1_000_000, transport: HTTPTransport? = nil,
                totalTimeout: TimeInterval = 20) {
        self.timeout = timeout
        self.totalTimeout = totalTimeout
        self.maxBytes = maxBytes
        if let transport {
            self.transport = transport
            self.isEnabled = isEnabled ?? true
        } else if let dir = NetworkPolicy.fixturesDirectory(), let fixtures = try? FixtureTransport(directory: dir) {
            self.transport = fixtures
            self.isEnabled = isEnabled ?? true
        } else if let dir = NetworkPolicy.recordDirectory() {
            self.transport = RecordingTransport(directory: dir)
            self.isEnabled = isEnabled ?? NetworkPolicy.isEnabled
        } else {
            self.transport = URLSessionTransport()
            self.isEnabled = isEnabled ?? NetworkPolicy.isEnabled
        }
    }

    /// Text metadata only; nil when disabled or when nothing could be read (`preview` would be `.derived`).
    public func fetch(_ urlString: String) async -> LinkMetadata? {
        guard let p = await preview(urlString), p.didFetch else { return nil }
        return p.metadata
    }

    /// Resolves the preview of a URL (see the type documentation).
    public func preview(_ raw: String) async -> LinkPreview? {
        guard isEnabled, let url = URLTools.normalize(raw), let scheme = URL(string: url)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https", URLTools.host(of: url) != nil else { return nil }
        let deadline = Date().addingTimeInterval(totalTimeout)
        let session = Session(deadline: deadline, allowPrivateNetwork: await isOnPrivateNetwork(url, deadline: deadline))
        if let vid = YouTube.videoId(from: url) { return await youTube(url, id: vid, session) }
        if let id = ArXiv.paperId(from: url), let p = await arXiv(url, id: id, session) { return p }
        return await web(url, session)
    }

    /// True when the user's URL is itself on a private network: its host is private by its text
    /// (`NetworkAddress.isPrivateURL`), or every address it resolves to is private (`HTTPTransport.resolveHost`: an
    /// intranet name such as `wiki.empresa.com` → 10.x, a Tailscale MagicDNS name → 100.64/10). A name with a public AND
    /// a private address is not: that is what a hostile DNS server answers to serve a public page that points at the
    /// user's router or local services. Asked once, within the per-request timeout (and before `deadline`).
    /// Public so that the apps decide the same way for the requests they make themselves (an image URL pasted on the
    /// canvas): an intranet or Tailscale image URL is then downloaded into an image card, as a public one is.
    public func isOnPrivateNetwork(_ url: String, deadline: Date) async -> Bool {
        if NetworkAddress.isPrivateURL(url) { return true }
        guard let host = URLComponents(string: url)?.host, !host.isEmpty else { return false }
        let wait = min(timeout, deadline.timeIntervalSinceNow)
        guard wait > 0, let addresses = await transport.resolveHost(host, timeout: wait) else { return false }
        return !addresses.isEmpty && addresses.allSatisfy(NetworkAddress.isPrivate(address:))
    }

    // MARK: Steps

    /// 1. YouTube: oEmbed title + channel; `maxresdefault` thumbnail, else `hqdefault`. When oEmbed gives no title
    /// (embedding disabled, private, age-restricted: 401/404, or a JSON without one) or no thumbnail downloads, the
    /// watch page is read (default agent): its Open Graph title and image fill what is missing.
    func youTube(_ url: String, id: String, _ s: Session) async -> LinkPreview {
        var p = LinkPreview(url: url, kind: .video, source: .youtube)
        p.videoId = id
        p.declaredImageURL = YouTube.thumbnailURL(id)
        if let r = try? await send(YouTube.oEmbedURL(id), .default, accept: Self.acceptJSON, maxBytes: Self.maxJSONBytes, s),
           r.status == 200, !r.truncated,
           let obj = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
            p.title = HTMLText.clean(obj["title"] as? String, max: HTMLMetadata.maxTitle)
            p.channel = HTMLText.clean(obj["author_name"] as? String, max: HTMLMetadata.maxTitle)
        }
        var tried: [String] = []
        for thumb in [YouTube.maxResThumbnailURL(id), YouTube.thumbnailURL(id)] {
            tried.append(thumb)
            if let image = await downloadImage(thumb, .default, s) { p.image = image; p.imageURL = thumb; break }
        }
        if p.title == nil || p.image == nil, let page = await load(YouTube.watchURL(id), .default, s), let meta = page.meta,
           meta.hasOpenGraph, let host = URLTools.host(of: page.finalURL), YouTube.isWatchPageHost(host) {
            if p.title == nil { p.title = meta.title }
            if p.image == nil {
                for candidate in meta.imageURLs.filter({ !tried.contains($0) }).prefix(Self.maxImageAttempts) {
                    if let image = await downloadImage(candidate, .default, s) { p.image = image; p.imageURL = candidate; break }
                }
            }
        }
        if p.imageURL == nil { p.imageURL = YouTube.thumbnailURL(id) }
        // A removed, private or invalid video (oEmbed 400/404, a watch page without Open Graph) still gets a title.
        if p.title == nil { p.title = YouTube.derivedTitle(id) }
        return p
    }

    /// 4b. arXiv: metadata of the abs page; preview = page 1 of the paper. Nil when the abs page cannot be read
    /// (the URL then goes through the generic chain).
    func arXiv(_ url: String, id: String, _ s: Session) async -> LinkPreview? {
        var ua = UserAgentKind.default
        var page = await load(ArXiv.absURL(id), ua, s)
        if page == nil || page!.isBlocked { ua = .browser; page = await load(ArXiv.absURL(id), ua, s) }
        guard let page, !page.isBlocked, let meta = page.meta else { return nil }
        var p = LinkPreview(url: url, kind: .link, source: .arxiv)
        p.finalURL = page.finalURL
        p.title = meta.citationTitle ?? meta.title ?? URLTools.readableTitle(url)
        p.summary = ArXiv.authorsSummary(meta.citationAuthors) ?? meta.summary
        p.siteName = meta.siteName ?? URLTools.host(of: page.finalURL)
        p.contentType = ArXiv.isPDF(url) ? "application/pdf" : (page.response.mimeType ?? "text/html")
        p.declaredImageURL = ArXiv.pdfURL(id)
        if let pdfPage = await load(ArXiv.pdfURL(id), ua, s), pdfPage.meta == nil, !pdfPage.response.truncated,
           let info = await Self.readPDF(pdfPage.response.body, s), let data = info.image {
            p.image = PreviewImage(data: data, mime: "image/jpeg", width: info.width, height: info.height,
                                   sourceURL: pdfPage.finalURL, originalName: Self.fileName(pdfPage.finalURL), reencoded: true)
        }
        if p.image == nil { p.icon = await firstIcon(meta.iconURLs, ua, s) }
        return p
    }

    /// 2–5. Any other URL: page load (redirects, meta refresh), one retry with a browser user agent when the
    /// load failed or hit a bot wall, then HTML / PDF / file previews, or a derived title.
    func web(_ url: String, _ s: Session) async -> LinkPreview {
        var ua = UserAgentKind.default
        let target = URLTools.resolve(url, against: nil) ?? url
        var page = await load(target, ua, s)
        if page == nil || page!.isBlocked { ua = .browser; page = await load(target, ua, s) }
        guard let page, !page.isBlocked else { return await derived(url, ua: .browser, s) }
        let body = page.response.body
        if page.meta == nil && (page.response.mimeType == "application/pdf" || body.starts(with: Array("%PDF-".utf8))) {
            return await pdf(url, page: page, ua: ua, s)
        }
        guard let meta = page.meta else { return await file(url, page: page, ua: ua, s) }
        var p = LinkPreview(url: url, kind: .link, source: .html)
        p.finalURL = page.finalURL
        p.title = Self.pageTitle(meta, finalURL: page.finalURL)
        p.summary = meta.summary
        p.siteName = meta.siteName ?? URLTools.host(of: page.finalURL)
        p.contentType = page.response.mimeType ?? "text/html"
        p.declaredImageURL = meta.imageURLs.first
        // imageURL = where the stored image came from: an image that cannot be used (SVG, too big, failed)
        // leaves no imageURL, so the card never reserves room for a picture it does not have.
        for candidate in meta.imageURLs.prefix(Self.maxImageAttempts) {
            if let image = await downloadImage(candidate, ua, s) { p.image = image; p.imageURL = candidate; break }
        }
        if p.image == nil { p.icon = await firstIcon(meta.iconURLs, ua, s) }
        return p
    }

    /// 4. PDF: metadata title (unless junk, `PreviewImaging.usablePDFTitle(_:url:)`: also the bare file name of the URL)
    /// → first text line → URL; page 1 rendered.
    func pdf(_ url: String, page: Page, ua: UserAgentKind, _ s: Session) async -> LinkPreview {
        var p = LinkPreview(url: url, kind: .link, source: .pdf)
        p.finalURL = page.finalURL
        p.siteName = URLTools.host(of: page.finalURL)
        p.contentType = "application/pdf"
        let info = page.response.truncated ? nil : await Self.readPDF(page.response.body, s)
        p.title = PreviewImaging.usablePDFTitle(info?.title, url: page.finalURL) ?? info?.firstLine ?? URLTools.readableTitle(page.finalURL)
        if let info, let data = info.image {
            p.image = PreviewImage(data: data, mime: "image/jpeg", width: info.width, height: info.height,
                                   sourceURL: page.finalURL, originalName: Self.fileName(page.finalURL), reencoded: true)
        } else if let origin = URLTools.origin(of: page.finalURL) {
            p.icon = await firstIcon([origin + "/favicon.ico"], ua, s)
        }
        return p
    }

    /// Another file type: an image is its own preview; anything else gets its file name as title.
    func file(_ url: String, page: Page, ua: UserAgentKind, _ s: Session) async -> LinkPreview {
        var p = LinkPreview(url: url, kind: .link, source: .file)
        p.finalURL = page.finalURL
        p.siteName = URLTools.host(of: page.finalURL)
        p.contentType = page.response.mimeType ?? AssetInspector.mimeType(of: page.response.body)
        p.title = URLTools.fileTitle(page.finalURL).flatMap { HTMLText.clean($0, max: HTMLMetadata.maxTitle) } ?? URLTools.readableTitle(page.finalURL)
        if !page.response.truncated, page.response.body.count <= Self.maxImageBytes,
           let image = Self.previewImage(page.response.body, sourceURL: page.finalURL) {
            p.image = image
            p.imageURL = page.finalURL
        } else if let origin = URLTools.origin(of: page.finalURL) {
            p.icon = await firstIcon([origin + "/favicon.ico"], ua, s)
        }
        return p
    }

    /// 5. Nothing readable: title from the URL, site = host, `/favicon.ico` of the origin as icon (not asked when
    /// the origin was unreachable).
    func derived(_ url: String, ua: UserAgentKind, _ s: Session) async -> LinkPreview {
        var p = LinkPreview(url: url, kind: .link, source: .derived)
        p.title = URLTools.readableTitle(url)
        p.siteName = URLTools.host(of: url)
        if let origin = URLTools.origin(of: url) { p.icon = await firstIcon([origin + "/favicon.ico"], ua, s) }
        return p
    }

    /// Parses a YouTube oEmbed JSON payload (title, `author_name`, `thumbnail_url`).
    public static func parseOEmbed(_ data: Data) -> (title: String?, author: String?, thumbnail: String?)? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["title"] as? String, obj["author_name"] as? String, obj["thumbnail_url"] as? String)
    }

    // MARK: Requests

    /// State of one `preview` call: its deadline, whether private network addresses may be fetched (only when the
    /// user's URL is on a private network itself, `isOnPrivateNetwork`), and the origins found unreachable (DNS failure, connection refused, connect
    /// timeout), which are not asked again (no browser retry, no favicon).
    final class Session: @unchecked Sendable {
        let deadline: Date
        let allowPrivateNetwork: Bool
        private let lock = NSLock()
        private var deadOrigins: Set<String> = []

        init(deadline: Date, allowPrivateNetwork: Bool) {
            self.deadline = deadline
            self.allowPrivateNetwork = allowPrivateNetwork
        }

        var remaining: TimeInterval { deadline.timeIntervalSinceNow }

        func isDead(_ origin: String) -> Bool { lock.lock(); defer { lock.unlock() }; return deadOrigins.contains(origin) }
        func markDead(_ origin: String) { lock.lock(); defer { lock.unlock() }; deadOrigins.insert(origin) }
    }

    struct Page {
        var finalURL: String
        var response: HTTPResponse
        /// Parsed metadata when the page is HTML.
        var meta: HTMLMetadata?
        /// Lowercased HTML (bot wall check).
        var isBlocked: Bool
    }

    /// One hop through the transport. Refused without a request: a private network address when the user's URL is
    /// not one (`blocked`), an origin already found unreachable, or the preview's deadline passed. The request's
    /// timeout is what is left of the deadline when that is less than `timeout`.
    func send(_ url: String, _ ua: UserAgentKind, accept: String, maxBytes: Int, _ s: Session) async throws -> HTTPResponse {
        if !s.allowPrivateNetwork && NetworkAddress.isPrivateURL(url) {
            throw HTTPTransportError("private network address refused: \(url)", kind: .blocked)
        }
        let origin = URLTools.origin(of: url) ?? url
        if s.isDead(origin) { throw HTTPTransportError("\(origin) is unreachable", kind: .unreachable) }
        let remaining = s.remaining
        guard remaining > 0.05 else { throw HTTPTransportError("preview deadline reached", kind: .timeout) }
        do {
            return try await transport.send(HTTPRequest(url: url, userAgent: ua, accept: accept, maxBytes: maxBytes,
                                                        timeout: min(timeout, remaining), allowPrivateNetwork: s.allowPrivateNetwork))
        } catch let e as HTTPTransportError {
            if e.kind == .unreachable { s.markDead(origin) }
            throw e
        }
    }

    /// GET following redirects (≤ `maxRedirects`); nil on transport errors, too many redirects or a final
    /// status outside 2xx.
    func get(_ url: String, _ ua: UserAgentKind, accept: String, maxBytes: Int, _ s: Session) async -> (url: String, response: HTTPResponse)? {
        var current = url
        var redirects = 0
        while true {
            guard let r = try? await send(current, ua, accept: accept, maxBytes: maxBytes, s) else { return nil }
            if (300...399).contains(r.status) {
                guard let location = r.header("location"), let next = URLTools.resolve(location, against: current),
                      redirects < Self.maxRedirects else { return nil }
                redirects += 1
                current = next
                continue
            }
            guard (200...299).contains(r.status) else { return nil }
            return (current, r)
        }
    }

    /// Page load: `get`, then for HTML (Content-Type `text/html` / `application/xhtml+xml`, or none and a body
    /// starting with `<`) parse the first `maxBytes` and follow a meta refresh to another URL (≤ `maxRefreshes`).
    func load(_ url: String, _ ua: UserAgentKind, _ s: Session) async -> Page? {
        var current = url
        var refreshes = 0
        while true {
            guard let (final, r) = await get(current, ua, accept: Self.acceptHTML, maxBytes: Self.maxPageBytes, s) else { return nil }
            guard Self.isHTML(r) else { return Page(finalURL: final, response: r, meta: nil, isBlocked: false) }
            let slice = r.body.prefix(maxBytes)
            let html = HTMLCharset.decode(slice, charset: HTMLCharset.detect(slice, headerCharset: r.charset))
            let meta = HTMLMetadata.parse(html: html, baseURL: final)
            if let next = meta.refreshURL, next != final, refreshes < Self.maxRefreshes {
                refreshes += 1
                current = next
                continue
            }
            return Page(finalURL: final, response: r, meta: meta, isBlocked: Self.isBotWall(r, meta: meta, html: html))
        }
    }

    /// A bot wall / challenge page instead of the content: an AWS WAF answer (`wafActionHeader`), or a page without Open
    /// Graph that contains a `botWallMarkers` marker or is a `202 Accepted` without any title (challenge pages answer
    /// 202 while a script computes a token).
    static func isBotWall(_ r: HTTPResponse, meta: HTMLMetadata, html: String) -> Bool {
        if r.header(wafActionHeader) != nil { return true }
        guard !meta.hasOpenGraph else { return false }
        if r.status == 202 && meta.title == nil { return true }
        let lower = html.lowercased()
        return botWallMarkers.contains { lower.contains($0) }
    }

    /// True when a page title only names the site (`Reddit` on `reddit.com/r/programming`): it equals, ignoring case and
    /// runs of whitespace, `og:site_name`, the host without `www.`, or the host's second-level label (`reddit`).
    public static func isSiteNameOnly(_ title: String, siteName: String?, url: String) -> Bool {
        guard var host = URLTools.host(of: url)?.lowercased() else { return false }
        if host.hasPrefix("www.") && host.count > 4 { host = String(host.dropFirst(4)) }
        var names: Set<String> = [host]
        if let siteName { names.insert(HTMLText.collapse(siteName).lowercased()) }
        let labels = host.split(separator: ".")
        if labels.count >= 2 { names.insert(String(labels[labels.count - 2])) }
        return names.contains(HTMLText.collapse(title).lowercased())
    }

    /// Title of an HTML page: its own (`HTMLMetadata.title`), unless that only names the site and the URL's path gives a
    /// title of its own (`isSiteNameOnly`: `Programming · reddit.com` beats `Reddit`); else `readableTitle`.
    static func pageTitle(_ meta: HTMLMetadata, finalURL: String) -> String {
        let derived = URLTools.readableTitle(finalURL)
        guard let title = meta.title else { return derived }
        if derived.contains(" · "), isSiteNameOnly(title, siteName: meta.siteName, url: finalURL) { return derived }
        return title
    }

    static func isHTML(_ r: HTTPResponse) -> Bool {
        if let mime = r.mimeType { return mime == "text/html" || mime == "application/xhtml+xml" }
        var body = r.body.prefix(512)
        if body.starts(with: [0xEF, 0xBB, 0xBF]) { body = body.dropFirst(3) }
        return body.first(where: { !HTMLScanner.isASCIISpace($0) }) == UInt8(ascii: "<")
    }

    /// Downloads an image (redirects followed, ≤ 5 MB, 2xx): it must be a raster image whose size can be read;
    /// longer than 1200 px it is downscaled.
    func downloadImage(_ url: String, _ ua: UserAgentKind, _ s: Session) async -> PreviewImage? {
        guard let (final, r) = await get(url, ua, accept: Self.acceptImage, maxBytes: Self.maxImageBytes, s), !r.truncated else { return nil }
        return Self.previewImage(r.body, sourceURL: final)
    }

    /// First icon candidate that downloads as an image (at most `maxIconAttempts` tried).
    func firstIcon(_ candidates: [String], _ ua: UserAgentKind, _ s: Session) async -> PreviewImage? {
        for url in candidates.prefix(Self.maxIconAttempts) {
            if let icon = await downloadImage(url, ua, s) { return icon }
        }
        return nil
    }

    /// Preview image from downloaded bytes: raster images only (not SVG), size readable and at most
    /// `PreviewImaging.maxSourcePixels` declared pixels (an image bomb is never decoded), downscaled past 1200 px.
    static func previewImage(_ data: Data, sourceURL: String) -> PreviewImage? {
        guard !data.isEmpty else { return nil }
        let mime = AssetInspector.mimeType(of: data)
        guard mime.hasPrefix("image/"), mime != "image/svg+xml", let size = AssetInspector.imageSize(of: data),
              PreviewImaging.fitsDecodeBudget(width: size.width, height: size.height) else { return nil }
        let name = fileName(sourceURL)
        if PreviewImaging.fittedSize(width: size.width, height: size.height) != nil {
            guard let small = PreviewImaging.downscale(data) else { return nil }
            return PreviewImage(data: small.data, mime: small.mime, width: small.width, height: small.height,
                                sourceURL: sourceURL, originalName: name, reencoded: true)
        }
        return PreviewImage(data: data, mime: mime, width: size.width, height: size.height, sourceURL: sourceURL,
                            originalName: name, reencoded: false)
    }

    /// Least time the PDF step gets (reading, then rendering) even when the downloads used up the preview's deadline.
    public static let minPDFTime: TimeInterval = 3

    /// The PDF step of a preview, off the cooperative pool and within the preview's deadline (at least `minPDFTime`
    /// each for reading and for rendering): the title and first line first, then page 1 rendered when it may be
    /// (`PreviewImaging.PDFInfo.renderable`). A step that runs out of time is abandoned (it finishes in the background,
    /// its result unused): no info at all, or no image.
    static func readPDF(_ data: Data, _ s: Session) async -> PreviewImaging.PDFInfo? {
        guard var info = await detached(within: max(s.remaining, minPDFTime), { PreviewImaging.pdf(data, render: false) }) else {
            return nil
        }
        if info.renderable,
           let rendered = await detached(within: max(s.remaining, minPDFTime), { PreviewImaging.renderFirstPage(data) }) {
            info.image = rendered.data; info.width = rendered.width; info.height = rendered.height
        }
        return info
    }

    /// Runs `work` on a global queue and returns its result, or nil when it takes longer than `seconds`.
    static func detached<T: Sendable>(within seconds: TimeInterval, _ work: @escaping @Sendable () -> T?) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = ResumeOnce(continuation)
            DispatchQueue.global(qos: .utility).async { once.resume(work()) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, seconds)) { once.resume(nil) }
        }
    }

    /// Last path segment of a URL, percent-decoded (nil when the path is empty).
    static func fileName(_ url: String) -> String? {
        guard let path = URLComponents(string: url)?.percentEncodedPath, let last = path.split(separator: "/").last else { return nil }
        return String(last).removingPercentEncoding ?? String(last)
    }
}

/// Resumes a continuation once: the first of several racing callers wins, the others are ignored.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    init(_ c: CheckedContinuation<T?, Never>) { continuation = c }
    func resume(_ value: T?) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(returning: value)
    }
}

// MARK: - Downloads outside a preview

/// A file fetched by `LinkPreviewer.download`: the URL it was finally read from (after redirects) and the response.
public struct RemoteFile: Hashable, Sendable {
    public var url: String
    public var response: HTTPResponse
}

/// Why `LinkPreviewer.download` failed.
public enum RemoteDownloadError: Error, Hashable, Sendable, CustomStringConvertible {
    /// Previews are disabled (`LIENZO_NO_NETWORK`).
    case disabled
    /// Not an http(s) URL with a host.
    case unsupported
    /// A private network address the download may not reach (the URL is not on the user's network).
    case refused
    /// The host could not be reached (DNS failure, connection refused, connect timeout).
    case unreachable
    /// No complete answer in time (8 s per request, 20 s in all).
    case timeout
    /// The body is longer than the cap.
    case tooLarge
    /// A final status outside 2xx.
    case status(Int)
    /// Too many redirects, an empty body, or another transport error.
    case failed(String)

    public var description: String {
        switch self {
        case .disabled: return "network disabled (LIENZO_NO_NETWORK)"
        case .unsupported: return "not an http(s) URL"
        case .refused: return "refused: the address is on a private network"
        case .unreachable: return "the host cannot be reached"
        case .timeout: return "timed out"
        case .tooLarge: return "the file is larger than the limit"
        case .status(let code): return "HTTP \(code)"
        case .failed(let message): return message
        }
    }
}

extension LinkPreviewer {
    /// GET of a file outside a preview (an image URL given to `add image`, an MCP image card), under the same rules as
    /// a preview's requests: the transport (no cookies or cache, `Accept-Encoding: identity`, fixtures in tests),
    /// redirects followed by hand (≤ `maxRedirects`, each hop checked again), private network addresses refused unless
    /// the URL is itself on the user's network (`isOnPrivateNetwork`), `timeout` per request within `totalTimeout`, and
    /// at most `maxBytes` read (a longer body is `tooLarge`, never read whole).
    public func download(_ url: String, accept: String = LinkPreviewer.acceptImage,
                         maxBytes: Int = LinkPreviewer.maxImageBytes) async -> Result<RemoteFile, RemoteDownloadError> {
        guard isEnabled else { return .failure(.disabled) }
        guard let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parsed.host, !host.isEmpty else { return .failure(.unsupported) }
        let deadline = Date().addingTimeInterval(totalTimeout)
        let s = Session(deadline: deadline, allowPrivateNetwork: await isOnPrivateNetwork(url, deadline: deadline))
        var current = url
        for _ in 0...Self.maxRedirects {
            let r: HTTPResponse
            do {
                r = try await send(current, .default, accept: accept, maxBytes: maxBytes, s)
            } catch let e as HTTPTransportError {
                switch e.kind {
                case .blocked: return .failure(.refused)
                case .unreachable: return .failure(.unreachable)
                case .timeout: return .failure(.timeout)
                case .other: return .failure(.failed(e.message))
                }
            } catch {
                return .failure(.failed("\(error)"))
            }
            if (300...399).contains(r.status) {
                guard let location = r.header("location"), let next = URLTools.resolve(location, against: current) else {
                    return .failure(.status(r.status))
                }
                current = next
                continue
            }
            guard (200...299).contains(r.status) else { return .failure(.status(r.status)) }
            guard !r.truncated else { return .failure(.tooLarge) }
            guard !r.body.isEmpty else { return .failure(.failed("empty response")) }
            return .success(RemoteFile(url: current, response: r))
        }
        return .failure(.failed("too many redirects"))
    }
}
