package dev.lienzo.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** An image ready for the asset store: a preview image, a site icon or a rendered PDF page. */
class PreviewImage(
    val data: ByteArray,
    val mime: String,
    val width: Int,
    val height: Int,
    /** Where the bytes came from (image URL, or the PDF a page was rendered from). */
    val sourceURL: String,
    /** File name for the asset (last path segment of [sourceURL]). */
    val originalName: String?,
    /**
     * True when the bytes were produced here (downscaled image, rendered PDF page): they are not the downloaded bytes
     * and differ between platforms.
     */
    val reencoded: Boolean,
)

/** Which step of the resolution chain produced a preview. */
enum class LinkPreviewSource(override val raw: String) : RawEnum {
    /** YouTube oEmbed + thumbnail. */
    YOUTUBE("youtube"),
    /** HTML page metadata. */
    HTML("html"),
    /** A PDF (metadata title / first text line, page 1 rendered). */
    PDF("pdf"),
    /** arXiv abs page metadata (+ page 1 of the paper). */
    ARXIV("arxiv"),
    /** Another kind of file (an image, a zip…): title from the URL. */
    FILE("file"),
    /** Nothing could be read (network error, bot wall): title derived from the URL. */
    DERIVED("derived"),
}

/**
 * Everything a link card needs, resolved off the main thread by [LinkPreviewer.preview]. Store it with
 * [LienzoStore.writeLinkPreview], or let [LienzoStore.fillLinkPreview] resolve and write it.
 */
class LinkPreview(
    /** Normalized URL that was asked for (the card keeps it as its `url`). */
    val url: String,
    /** `VIDEO` for YouTube, else `LINK`. */
    val kind: ItemKind = ItemKind.LINK,
    val source: LinkPreviewSource,
) {
    /** URL the page was finally read from (after redirects and meta refreshes). */
    var finalURL: String? = null
    var title: String? = null
    var summary: String? = null
    var siteName: String? = null
    /** URL of the stored preview image (og:image, YouTube thumbnail); null for rendered PDF pages. */
    var imageURL: String? = null
    /**
     * The first image the page (or video) declares, whether or not it could be downloaded. `image == null` with a
     * declared image means the download failed or was unusable: a refresh then keeps the card's stored image.
     */
    var declaredImageURL: String? = null
    /** Mime type of the page (`text/html`, `application/pdf`, …). */
    var contentType: String? = null
    /** YouTube channel. */
    var channel: String? = null
    var videoId: String? = null
    /** Preview image (downloaded, ≤ 1200 px, or the rendered first page of a PDF). */
    var image: PreviewImage? = null
    /** Site icon, only looked for when there is no preview image. */
    var icon: PreviewImage? = null

    /** True when something was read from the network (anything but `DERIVED`). */
    val didFetch: Boolean get() = source != LinkPreviewSource.DERIVED

    /** The text part. */
    val metadata: LinkMetadata
        get() = LinkMetadata(url, title, summary, imageURL, siteName, videoId, channel, contentType)
}

/**
 * Resolves link previews (docs/SPEC.md "Link previews"; algorithm in docs/CORE_API.md § 15). Port of LienzoCore's
 * `LinkPreviewer`: same chain, requests, limits and results.
 *
 * Never throws: whatever fails, [preview] returns the best it could get (at worst a title derived from the URL).
 * Returns null only when disabled (`LIENZO_NO_NETWORK=1`, `isEnabled = false`) or for URLs that are not http(s).
 * Requests go through [transport] (the network, or recorded fixtures in tests); every request has an 8 s timeout and the
 * whole call a 20 s budget ([totalTimeout]).
 * Never call it inside a `write`.
 *
 * - `transport`: null = from the environment: `LIENZO_HTTP_FIXTURES=<dir>` replays recorded responses
 *   ([FixtureTransport], enabled even with `LIENZO_NO_NETWORK=1`), `LIENZO_HTTP_RECORD=<dir>` records the live
 *   responses there, else the network ([OkHttpTransport]).
 * - `isEnabled`: null = an explicit transport or `LIENZO_HTTP_FIXTURES` enable it; else [NetworkPolicy.isEnabled].
 */
class LinkPreviewer(
    /** Per-request timeout in seconds. */
    val timeout: Double = 8.0,
    isEnabled: Boolean? = null,
    /** Bytes of HTML parsed (from the start of the page). */
    val maxBytes: Int = 1_000_000,
    transport: HttpTransport? = null,
    /**
     * Budget of a whole [preview] call in seconds: a request is never started past it, and the last ones get only what
     * is left of it.
     */
    val totalTimeout: Double = 20.0,
) {
    val transport: HttpTransport
    val isEnabled: Boolean

    init {
        val fixtures = if (transport == null) NetworkPolicy.fixturesDirectory()?.let { runCatching { FixtureTransport(it) }.getOrNull() } else null
        val record = if (transport == null && fixtures == null) NetworkPolicy.recordDirectory() else null
        when {
            transport != null -> { this.transport = transport; this.isEnabled = isEnabled ?: true }
            fixtures != null -> { this.transport = fixtures; this.isEnabled = isEnabled ?: true }
            record != null -> { this.transport = RecordingTransport(directory = record); this.isEnabled = isEnabled ?: NetworkPolicy.isEnabled }
            else -> { this.transport = OkHttpTransport(); this.isEnabled = isEnabled ?: NetworkPolicy.isEnabled }
        }
    }

    companion object {
        /** Default `User-Agent` (honest, browser-compatible; the same on every platform). */
        val USER_AGENT: String =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Lienzo/${LienzoVersion.CURRENT}"
        /** Desktop browser `User-Agent` for the one retry after a blocked or failed page load. */
        const val BROWSER_USER_AGENT =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        const val ACCEPT_HTML = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        const val ACCEPT_IMAGE = "image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8,*/*;q=0.5"
        const val ACCEPT_JSON = "application/json,*/*;q=0.5"
        const val ACCEPT_LANGUAGE = "es-ES,es;q=0.9,en;q=0.8"

        /** Body cap of a page load (HTML or PDF). */
        const val MAX_PAGE_BYTES = 20 * 1024 * 1024
        /** Body cap of a preview image or icon. */
        const val MAX_IMAGE_BYTES = 5 * 1024 * 1024
        /** Body cap of the YouTube oEmbed JSON. */
        const val MAX_JSON_BYTES = 256 * 1024
        /** HTTP redirects followed per request. */
        const val MAX_REDIRECTS = 10
        /** `<meta http-equiv="refresh">` hops followed per page load. */
        const val MAX_REFRESHES = 3
        /** Icon candidates tried at most. */
        const val MAX_ICON_ATTEMPTS = 4
        /** Preview image candidates (og:image, twitter:image, image_src, article image) tried at most. */
        const val MAX_IMAGE_ATTEMPTS = 3
        /** Lowercased markers of bot walls / captcha pages (only checked on pages without `og:title`/`og:image`). */
        val BOT_WALL_MARKERS = listOf(
            "validatecaptcha", "captcha-delivery.com", "cf-chl-", "challenges.cloudflare.com", "px-captcha",
            "_incapsula_resource", "are you a robot", "robot check", "verify you are human", "unusual traffic",
            "automated access", "awswaf", "challenge.js", "not a robot",
        )
        /** Response header of an AWS WAF challenge (`x-amzn-waf-action: challenge`): the page is a bot wall whatever it says. */
        const val WAF_ACTION_HEADER = "x-amzn-waf-action"

        /**
         * A bot wall / challenge page instead of the content: an AWS WAF answer ([WAF_ACTION_HEADER]), or a page without
         * Open Graph that contains a [BOT_WALL_MARKERS] marker or is a `202 Accepted` without any title.
         */
        internal fun isBotWall(r: HttpResponse, meta: HtmlMetadata, html: String): Boolean {
            if (r.header(WAF_ACTION_HEADER) != null) return true
            if (meta.hasOpenGraph) return false
            if (r.status == 202 && meta.title == null) return true
            val lower = swiftLowercase(html)
            return BOT_WALL_MARKERS.any { lower.contains(it) }
        }

        /**
         * True when a page title only names the site: it equals, ignoring case and runs of whitespace, `og:site_name`,
         * the host without `www.`, or the host's second-level label. Port of Swift `isSiteNameOnly`.
         */
        fun isSiteNameOnly(title: String, siteName: String?, url: String): Boolean {
            var host = URLTools.host(url)?.let { swiftLowercase(it) } ?: return false
            if (host.startsWith("www.") && host.graphemeCount() > 4) host = host.substring(4)
            val names = HashSet<String>()
            names.add(host)
            if (siteName != null) names.add(swiftLowercase(HtmlText.collapse(siteName)))
            val labels = host.split('.').filter { it.isNotEmpty() }
            if (labels.size >= 2) names.add(labels[labels.size - 2])
            return swiftLowercase(HtmlText.collapse(title)) in names
        }

        /** Title of an HTML page (port of Swift `pageTitle`). */
        internal fun pageTitle(meta: HtmlMetadata, finalURL: String): String {
            val derived = URLTools.readableTitle(finalURL)
            val title = meta.title ?: return derived
            if (derived.contains(" · ") && isSiteNameOnly(title, meta.siteName, finalURL)) return derived
            return title
        }

        /** Parses a YouTube oEmbed JSON payload (title, `author_name`, `thumbnail_url`). */
        fun parseOEmbed(data: ByteArray): LinkMetadataFetcher.OEmbed? {
            val obj = runCatching { Json.parse(data) }.getOrNull() as? JsonValue.Obj ?: return null
            fun s(k: String) = (obj[k] as? JsonValue.Str)?.value
            return LinkMetadataFetcher.OEmbed(s("title"), s("author_name"), s("thumbnail_url"))
        }

        /**
         * Preview image from downloaded bytes: raster images only (not SVG), size readable and at most
         * [PreviewImaging.MAX_SOURCE_PIXELS] declared pixels (an image bomb is never decoded), downscaled past 1200 px.
         */
        fun previewImage(data: ByteArray, sourceURL: String): PreviewImage? {
            if (data.isEmpty()) return null
            val mime = AssetInspector.mimeType(data)
            if (!mime.startsWith("image/") || mime == "image/svg+xml") return null
            val size = AssetInspector.imageSize(data) ?: return null
            if (!PreviewImaging.fitsDecodeBudget(size.first, size.second)) return null
            val name = fileName(sourceURL)
            if (PreviewImaging.fittedSize(size.first, size.second) != null) {
                val small = PreviewImaging.downscale(data) ?: return null
                return PreviewImage(small.data, small.mime, small.width, small.height, sourceURL, name, reencoded = true)
            }
            return PreviewImage(data, mime, size.first, size.second, sourceURL, name, reencoded = false)
        }

        /** Least time the PDF step gets (reading, then rendering) even when the downloads used up the preview's deadline. */
        const val MIN_PDF_TIME = 3.0

        /**
         * Runs `work` on a daemon thread and returns its result, or null when it takes longer than `seconds` (it is then
         * abandoned: it finishes in the background, its result unused) or throws.
         */
        internal fun <T> detached(seconds: Double, work: () -> T?): T? {
            val task = java.util.concurrent.FutureTask<T?> { work() }
            Thread(task, "lienzo-pdf").apply { isDaemon = true }.start()
            return try {
                task.get(maxOf(0L, (seconds * 1000).toLong()), java.util.concurrent.TimeUnit.MILLISECONDS)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                null
            } catch (e: Exception) {
                null
            }
        }

        /** Last path segment of a URL, percent-decoded (null when the path is empty). */
        fun fileName(url: String): String? {
            val path = ParsedUrl.parse(url)?.path ?: return null
            val last = swiftSplit(path) { it == '/' }.lastOrNull() ?: return null
            return URLTools.percentDecodeOrNull(last) ?: last
        }

        internal fun isHTML(r: HttpResponse): Boolean {
            r.mimeType?.let { return it == "text/html" || it == "application/xhtml+xml" }
            var i = 0
            val n = minOf(512, r.body.size)
            if (n >= 3 && (r.body[0].toInt() and 0xFF) == 0xEF && (r.body[1].toInt() and 0xFF) == 0xBB && (r.body[2].toInt() and 0xFF) == 0xBF) i = 3
            while (i < n && HtmlScanner.isAsciiSpace(r.body[i].toInt() and 0xFF)) i++
            return i < n && r.body[i] == '<'.code.toByte()
        }
    }

    /** Text metadata only; null when disabled or when nothing could be read (the preview would be `DERIVED`). */
    suspend fun fetch(urlString: String): LinkMetadata? {
        val p = preview(urlString) ?: return null
        return if (p.didFetch) p.metadata else null
    }

    /** Resolves the preview of a URL (see the class documentation). Runs on [Dispatchers.IO]. */
    suspend fun preview(raw: String): LinkPreview? = withContext(Dispatchers.IO) { previewBlocking(raw) }

    /**
     * True when the user's URL is itself on a private network: private by its host text ([NetworkAddress.isPrivateURL]),
     * or every address its host resolves to is private ([HttpTransport.resolveHost]: an intranet name, a Tailscale
     * MagicDNS name). A name with a public AND a private address is not (a hostile DNS answer). Asked once, within the
     * per-request timeout. Port of Swift `isOnPrivateNetwork`.
     */
    internal fun isOnPrivateNetwork(url: String, deadline: Long): Boolean {
        if (NetworkAddress.isPrivateURL(url)) return true
        val raw = ParsedUrl.parse(url)?.host?.takeIf { it.isNotEmpty() } ?: return false
        val host = URLTools.percentDecodeOrNull(raw) ?: raw
        val wait = minOf(timeout, (deadline - System.nanoTime()) / 1e9)
        if (wait <= 0) return false
        val addresses = runCatching { transport.resolveHost(host, wait) }.getOrNull() ?: return false
        return addresses.isNotEmpty() && addresses.all { NetworkAddress.isPrivate(it) }
    }

    /** [preview] on the calling thread (blocking network I/O: never on the main thread). */
    fun previewBlocking(raw: String): LinkPreview? {
        if (!isEnabled) return null
        val url = URLTools.normalize(raw) ?: return null
        val scheme = FoundationURL.parse(url)?.scheme?.lowercase()
        if ((scheme != "http" && scheme != "https") || URLTools.host(url) == null) return null
        val deadline = System.nanoTime() + (totalTimeout * 1e9).toLong()
        val session = Session(deadline, isOnPrivateNetwork(url, deadline))
        return try {
            YouTube.videoId(url)?.let { return youTube(url, it, session) }
            ArXiv.paperId(url)?.let { id -> arXiv(url, id, session)?.let { return it } }
            web(url, session)
        } catch (e: Throwable) {
            // Every step handles its own failures; this is the net under a bug or a platform error (a decoder running
            // out of memory, a malformed file): the card still gets a title, and its batch the other previews.
            if (e is InterruptedException) Thread.currentThread().interrupt()
            unreadable(url)
        }
    }

    /** Last resort when resolving threw: the title derived from the URL and its host, without asking the network again. */
    internal fun unreadable(url: String): LinkPreview {
        val p = LinkPreview(url, if (YouTube.videoId(url) != null) ItemKind.VIDEO else ItemKind.LINK, LinkPreviewSource.DERIVED)
        p.title = URLTools.readableTitle(url)
        p.siteName = URLTools.host(url)
        YouTube.videoId(url)?.let { p.videoId = it }
        return p
    }

    // MARK: Steps

    /**
     * 1. YouTube: oEmbed title + channel; `maxresdefault` thumbnail, else `hqdefault`. When oEmbed gives no title or no
     * thumbnail downloads, the watch page is read (default agent): its Open Graph title and image fill what is missing.
     */
    private fun youTube(url: String, id: String, s: Session): LinkPreview {
        val p = LinkPreview(url, ItemKind.VIDEO, LinkPreviewSource.YOUTUBE)
        p.videoId = id
        p.declaredImageURL = YouTube.thumbnailURL(id)
        val r = runCatching { send(YouTube.oEmbedURL(id), UserAgentKind.DEFAULT, ACCEPT_JSON, MAX_JSON_BYTES, s) }.getOrNull()
        if (r != null && r.status == 200 && !r.truncated) {
            (runCatching { Json.parse(r.body) }.getOrNull() as? JsonValue.Obj)?.let { obj ->
                p.title = HtmlText.clean((obj["title"] as? JsonValue.Str)?.value, HtmlMetadata.MAX_TITLE)
                p.channel = HtmlText.clean((obj["author_name"] as? JsonValue.Str)?.value, HtmlMetadata.MAX_TITLE)
            }
        }
        val tried = ArrayList<String>()
        for (thumb in listOf(YouTube.maxResThumbnailURL(id), YouTube.thumbnailURL(id))) {
            tried.add(thumb)
            val image = downloadImage(thumb, UserAgentKind.DEFAULT, s)
            if (image != null) { p.image = image; p.imageURL = thumb; break }
        }
        if (p.title == null || p.image == null) {
            val page = load(YouTube.watchURL(id), UserAgentKind.DEFAULT, s)
            val meta = page?.meta
            val host = page?.let { URLTools.host(it.finalURL) }
            if (meta != null && meta.hasOpenGraph && host != null && YouTube.isWatchPageHost(host)) {
                if (p.title == null) p.title = meta.title
                if (p.image == null) {
                    for (candidate in meta.imageURLs.filter { it !in tried }.take(MAX_IMAGE_ATTEMPTS)) {
                        val image = downloadImage(candidate, UserAgentKind.DEFAULT, s)
                        if (image != null) { p.image = image; p.imageURL = candidate; break }
                    }
                }
            }
        }
        if (p.imageURL == null) p.imageURL = YouTube.thumbnailURL(id)
        // A removed, private or invalid video (oEmbed 400/404, a watch page without Open Graph) still gets a title.
        if (p.title == null) p.title = YouTube.derivedTitle(id)
        return p
    }

    /**
     * 4b. arXiv: metadata of the abs page; preview = page 1 of the paper. Null when the abs page cannot be read (the
     * URL then goes through the generic chain).
     */
    private fun arXiv(url: String, id: String, s: Session): LinkPreview? {
        var ua = UserAgentKind.DEFAULT
        var page = load(ArXiv.absURL(id), ua, s)
        if (page == null || page.isBlocked) { ua = UserAgentKind.BROWSER; page = load(ArXiv.absURL(id), ua, s) }
        if (page == null || page.isBlocked) return null
        val meta = page.meta ?: return null
        val p = LinkPreview(url, ItemKind.LINK, LinkPreviewSource.ARXIV)
        p.finalURL = page.finalURL
        p.title = meta.citationTitle ?: meta.title ?: URLTools.readableTitle(url)
        p.summary = ArXiv.authorsSummary(meta.citationAuthors) ?: meta.summary
        p.siteName = meta.siteName ?: URLTools.host(page.finalURL)
        p.contentType = if (ArXiv.isPDF(url)) "application/pdf" else (page.response.mimeType ?: "text/html")
        p.declaredImageURL = ArXiv.pdfURL(id)
        val pdfPage = load(ArXiv.pdfURL(id), ua, s)
        if (pdfPage != null && pdfPage.meta == null && !pdfPage.response.truncated) {
            val info = readPdf(pdfPage.response.body, s)
            val data = info?.image
            if (info != null && data != null) {
                p.image = PreviewImage(data, "image/jpeg", info.width, info.height, pdfPage.finalURL, fileName(pdfPage.finalURL), reencoded = true)
            }
        }
        if (p.image == null) p.icon = firstIcon(meta.iconURLs, ua, s)
        return p
    }

    /**
     * 2–5. Any other URL: page load (redirects, meta refresh), one retry with a browser user agent when the load failed
     * or hit a bot wall, then HTML / PDF / file previews, or a derived title.
     */
    private fun web(url: String, s: Session): LinkPreview {
        var ua = UserAgentKind.DEFAULT
        val target = URLTools.resolve(url, null) ?: url
        var page = load(target, ua, s)
        if (page == null || page.isBlocked) { ua = UserAgentKind.BROWSER; page = load(target, ua, s) }
        if (page == null || page.isBlocked) return derived(url, UserAgentKind.BROWSER, s)
        val body = page.response.body
        if (page.meta == null && (page.response.mimeType == "application/pdf" || startsWith(body, "%PDF-"))) {
            return pdf(url, page, ua, s)
        }
        val meta = page.meta ?: return file(url, page, ua, s)
        val p = LinkPreview(url, ItemKind.LINK, LinkPreviewSource.HTML)
        p.finalURL = page.finalURL
        p.title = pageTitle(meta, page.finalURL)
        p.summary = meta.summary
        p.siteName = meta.siteName ?: URLTools.host(page.finalURL)
        p.contentType = page.response.mimeType ?: "text/html"
        p.declaredImageURL = meta.imageURLs.firstOrNull()
        // imageURL = where the stored image came from: an image that cannot be used (SVG, too big, failed) leaves no
        // imageURL, so the card never reserves room for a picture it does not have.
        for (candidate in meta.imageURLs.take(MAX_IMAGE_ATTEMPTS)) {
            val image = downloadImage(candidate, ua, s)
            if (image != null) { p.image = image; p.imageURL = candidate; break }
        }
        if (p.image == null) p.icon = firstIcon(meta.iconURLs, ua, s)
        return p
    }

    /** 4. PDF: metadata title (unless junk or the bare file name, [PreviewImaging.usablePDFTitle]) → first text line → URL; page 1 rendered. */
    private fun pdf(url: String, page: Page, ua: UserAgentKind, s: Session): LinkPreview {
        val p = LinkPreview(url, ItemKind.LINK, LinkPreviewSource.PDF)
        p.finalURL = page.finalURL
        p.siteName = URLTools.host(page.finalURL)
        p.contentType = "application/pdf"
        val info = if (page.response.truncated) null else readPdf(page.response.body, s)
        p.title = PreviewImaging.usablePDFTitle(info?.title, page.finalURL) ?: info?.firstLine ?: URLTools.readableTitle(page.finalURL)
        val data = info?.image
        if (info != null && data != null) {
            p.image = PreviewImage(data, "image/jpeg", info.width, info.height, page.finalURL, fileName(page.finalURL), reencoded = true)
        } else {
            URLTools.origin(page.finalURL)?.let { p.icon = firstIcon(listOf("$it/favicon.ico"), ua, s) }
        }
        return p
    }

    /** Another file type: an image is its own preview; anything else gets its file name as title. */
    private fun file(url: String, page: Page, ua: UserAgentKind, s: Session): LinkPreview {
        val p = LinkPreview(url, ItemKind.LINK, LinkPreviewSource.FILE)
        p.finalURL = page.finalURL
        p.siteName = URLTools.host(page.finalURL)
        p.contentType = page.response.mimeType ?: AssetInspector.mimeType(page.response.body)
        p.title = URLTools.fileTitle(page.finalURL)?.let { HtmlText.clean(it, HtmlMetadata.MAX_TITLE) } ?: URLTools.readableTitle(page.finalURL)
        val image = if (!page.response.truncated && page.response.body.size <= MAX_IMAGE_BYTES) {
            previewImage(page.response.body, page.finalURL)
        } else null
        if (image != null) {
            p.image = image
            p.imageURL = page.finalURL
        } else {
            URLTools.origin(page.finalURL)?.let { p.icon = firstIcon(listOf("$it/favicon.ico"), ua, s) }
        }
        return p
    }

    /** 5. Nothing readable: title from the URL, site = host, `/favicon.ico` of the origin (not when it was unreachable). */
    private fun derived(url: String, ua: UserAgentKind, s: Session): LinkPreview {
        val p = LinkPreview(url, ItemKind.LINK, LinkPreviewSource.DERIVED)
        p.title = URLTools.readableTitle(url)
        p.siteName = URLTools.host(url)
        URLTools.origin(url)?.let { p.icon = firstIcon(listOf("$it/favicon.ico"), ua, s) }
        return p
    }

    // MARK: Requests

    /**
     * State of one [preview] call: its deadline, whether private network addresses may be fetched (only when the user's
     * URL is on a private network itself, [isOnPrivateNetwork]), and the origins found unreachable, which are not asked
     * again.
     */
    private class Session(val deadline: Long, val allowPrivateNetwork: Boolean) {
        private val deadOrigins = HashSet<String>()
        val remaining: Double get() = (deadline - System.nanoTime()) / 1e9
        fun isDead(origin: String): Boolean = synchronized(deadOrigins) { origin in deadOrigins }
        fun markDead(origin: String) { synchronized(deadOrigins) { deadOrigins.add(origin) } }
    }

    private class Page(
        val finalURL: String,
        val response: HttpResponse,
        /** Parsed metadata when the page is HTML. */
        val meta: HtmlMetadata?,
        val isBlocked: Boolean,
    )

    private fun startsWith(b: ByteArray, prefix: String): Boolean =
        b.size >= prefix.length && prefix.indices.all { b[it].toInt() == prefix[it].code }

    /**
     * One hop through the transport. Refused without a request: a private network address when the user's URL is not
     * one (`BLOCKED`), an origin already found unreachable, or the preview's deadline passed.
     */
    private fun send(url: String, ua: UserAgentKind, accept: String, maxBytes: Int, s: Session): HttpResponse {
        if (!s.allowPrivateNetwork && NetworkAddress.isPrivateURL(url)) {
            throw HttpTransportException("private network address refused: $url", HttpErrorKind.BLOCKED)
        }
        val origin = URLTools.origin(url) ?: url
        if (s.isDead(origin)) throw HttpTransportException("$origin is unreachable", HttpErrorKind.UNREACHABLE)
        val remaining = s.remaining
        if (remaining <= 0.05) throw HttpTransportException("preview deadline reached", HttpErrorKind.TIMEOUT)
        try {
            return transport.send(HttpRequest(url, ua, accept, maxBytes, minOf(timeout, remaining), s.allowPrivateNetwork))
        } catch (e: HttpTransportException) {
            if (e.kind == HttpErrorKind.UNREACHABLE) s.markDead(origin)
            throw e
        }
    }

    /** GET following redirects (≤ [MAX_REDIRECTS]); null on transport errors, too many redirects or a non-2xx status. */
    private fun get(url: String, ua: UserAgentKind, accept: String, maxBytes: Int, s: Session): Pair<String, HttpResponse>? {
        var current = url
        var redirects = 0
        while (true) {
            val r = try {
                send(current, ua, accept, maxBytes, s)
            } catch (e: Exception) {
                return null
            }
            if (r.status in 300..399) {
                val location = r.header("location") ?: return null
                val next = URLTools.resolve(location, current) ?: return null
                if (redirects >= MAX_REDIRECTS) return null
                redirects++
                current = next
                continue
            }
            if (r.status !in 200..299) return null
            return Pair(current, r)
        }
    }

    /**
     * Page load: [get], then for HTML (Content-Type `text/html` / `application/xhtml+xml`, or none and a body starting
     * with `<`) parse the first [maxBytes] and follow a meta refresh to another URL (≤ [MAX_REFRESHES]).
     */
    private fun load(url: String, ua: UserAgentKind, s: Session): Page? {
        var current = url
        var refreshes = 0
        while (true) {
            val (final, r) = get(current, ua, ACCEPT_HTML, MAX_PAGE_BYTES, s) ?: return null
            if (!isHTML(r)) return Page(final, r, null, false)
            val slice = if (r.body.size > maxBytes) r.body.copyOf(maxBytes) else r.body
            val html = HtmlCharset.decode(slice, HtmlCharset.detect(slice, r.charset))
            val meta = HtmlMetadata.parse(html, final)
            val next = meta.refreshURL
            if (next != null && next != final && refreshes < MAX_REFRESHES) {
                refreshes++
                current = next
                continue
            }
            return Page(final, r, meta, isBotWall(r, meta, html))
        }
    }

    /** Downloads an image (redirects followed, ≤ 5 MB, 2xx): a raster image whose size reads; > 1200 px downscaled. */
    private fun downloadImage(url: String, ua: UserAgentKind, s: Session): PreviewImage? {
        val (final, r) = get(url, ua, ACCEPT_IMAGE, MAX_IMAGE_BYTES, s) ?: return null
        if (r.truncated) return null
        return previewImage(r.body, final)
    }

    /**
     * The PDF step of a preview, within the preview's deadline (at least [MIN_PDF_TIME] each for reading and for
     * rendering): the title and first line first, then page 1 rendered when it may be ([PreviewImaging.PdfInfo.renderable]).
     * A step that runs out of time is abandoned: no info at all, or no image. Port of Swift `readPDF`.
     */
    private fun readPdf(data: ByteArray, s: Session): PreviewImaging.PdfInfo? {
        val info = detached(maxOf(s.remaining, MIN_PDF_TIME)) { PreviewImaging.pdf(data, render = false) } ?: return null
        if (!info.renderable) return info
        val image = detached(maxOf(s.remaining, MIN_PDF_TIME)) { PreviewImaging.renderFirstPage(data, info) } ?: return info
        return info.withImage(image)
    }

    /** First icon candidate that downloads as an image (at most [MAX_ICON_ATTEMPTS] tried). */
    private fun firstIcon(candidates: List<String>, ua: UserAgentKind, s: Session): PreviewImage? {
        for (url in candidates.take(MAX_ICON_ATTEMPTS)) downloadImage(url, ua, s)?.let { return it }
        return null
    }
}
