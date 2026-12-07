import LienzoCore
import SwiftUI
import WebKit

/// Screen-space overlay hosting the inline YouTube player of `CanvasModel.playingVideoId` over the
/// thumbnail area of its card. AppKit views (WKWebView) cannot live inside the scaled card, so the
/// player follows the card's displayed frame (drag, zoom, pan) from here.
struct VideoPlayerLayer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let id = app.canvas.playingVideoId, let item = app.document.item(id), item.kind == .video,
               let videoId = item.content.videoId ?? item.content.url.flatMap(YouTube.videoId(from:)),
               let frame = app.displayFrame(id) {
                let viewport = app.canvas.viewport
                let screen = viewport.toScreen(frame)
                let height = max(0, screen.height - VideoCardView.footerHeight * viewport.scale)
                let radius = Theme.cardRadius * viewport.scale
                InlineVideoPlayer(itemId: id, videoId: videoId)
                    .frame(width: screen.width, height: height)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous))
                    .offset(x: screen.minX, y: screen.minY)
                    .id(id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Player chrome: the web view, a close button, "Abrir en YouTube", and a fallback when the video
/// cannot be embedded (owner disabled embedding, network error, …).
private struct InlineVideoPlayer: View {
    @Environment(AppModel.self) private var app
    let itemId: String
    let videoId: String
    @State private var failure: YouTubeEmbed.Failure?
    @State private var state: YouTubeEmbed.PlayerState = .loading
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            YouTubePlayerWebView(videoId: videoId) { failure = $0 }
            if let failure {
                fallback(failure)
            }
            if PlayerStateProbe.isEnabled {
                PlayerStateProbe(text: failure.map { "error:\($0.code)" } ?? state.rawValue)
            }
            HStack(spacing: 6) {
                Button { app.openItemExternally(itemId) } label: {
                    Label("Abrir en YouTube", systemImage: "arrow.up.right.square")
                        .labelStyle(.iconOnly)
                }
                .help("Abrir en YouTube")
                .accessibilityLabel("Abrir en YouTube")
                .accessibilityIdentifier(AccessibilityID.videoPlayerOpenYouTube)
                Button { app.closeVideo() } label: {
                    Label("Cerrar reproductor", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .help("Cerrar el reproductor")
                .accessibilityLabel("Cerrar reproductor")
                .accessibilityIdentifier(AccessibilityID.videoPlayerClose)
            }
            .buttonStyle(PlayerChromeButtonStyle())
            .padding(6)
            .opacity(hovering || failure != nil ? 1 : 0.001)
        }
        .background(Color.black)
        .onHover { hovering = $0 }
        .onReceive(NotificationCenter.default.publisher(for: YouTubeEmbed.stateDidChange)) { note in
            // One player at a time; the page names its video, so a late message of a closed player is ignored.
            guard note.object as? String == videoId, let next = note.userInfo?["state"] as? YouTubeEmbed.PlayerState else { return }
            if next == .playing || state != .playing { state = next }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reproductor de YouTube")
        .accessibilityIdentifier(AccessibilityID.videoPlayer(itemId))
    }

    private func fallback(_ failure: YouTubeEmbed.Failure) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "play.slash")
                .font(.system(size: 26))
            Text(failure.message)
                .font(.system(size: 12, weight: .medium))
                .multilineTextAlignment(.center)
            Button("Abrir en YouTube") { app.openItemExternally(itemId) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .foregroundStyle(.white)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.85))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.videoPlayerFallback)
    }
}

/// UI-test probe of the inline player (`LIENZO_EXPOSE_TIMINGS=1` only, like `AgentShownAtProbe`): an invisible text
/// `loading`, `ready`, `playing` or `error:<code>` (YouTube error code, -1 = page / network failure), so CA2 can prove
/// the video plays instead of only seeing the web view. Users never get it.
private struct PlayerStateProbe: View {
    let text: String

    static let isEnabled = ProcessInfo.processInfo.environment["LIENZO_EXPOSE_TIMINGS"] == "1"

    var body: some View {
        Text(text)
            .font(.system(size: 1))
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityIdentifier(AccessibilityID.videoPlayerState)
    }
}

private struct PlayerChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(.black.opacity(configuration.isPressed ? 0.8 : 0.6)))
            .contentShape(Circle())
    }
}

/// HTML and policies of the embedded YouTube player.
enum YouTubeEmbed {
    /// Origin the player page is loaded from. YouTube requires a referrer / origin for embeds
    /// (error 153 without one); the page is loaded with `loadHTMLString(_:baseURL:)`, so this host is
    /// never contacted.
    static let origin = "https://dev.lienzo.app"
    static var baseURL: URL { URL(string: origin + "/")! }

    /// Progress of the player page, posted by the page (`ready` from `onReady`, `playing` from `onStateChange`).
    enum PlayerState: String, Equatable {
        case loading, ready, playing
    }

    /// Posted on the main queue for every state message of a player page: `object` = video id,
    /// `userInfo["state"]` = `PlayerState`. Errors go to the coordinator's `onFailure` instead.
    static let stateDidChange = Notification.Name("dev.lienzo.youtubePlayerState")

    /// Why the player could not show the video.
    struct Failure: Equatable {
        var code: Int

        var message: String {
            switch code {
            case 100: return "Este video no existe o es privado."
            case 101, 150, 152, 153: return "El propietario no permite reproducir este video fuera de YouTube."
            case 2: return "El enlace del video no es válido."
            case 5: return "El reproductor no pudo reproducir este video."
            default: return "No se pudo cargar el reproductor de YouTube."
            }
        }
    }

    /// Player page: the IFrame Player API on youtube-nocookie.com. Player errors, readiness and playback
    /// are posted to the `lienzo` message handler (with the video id).
    static func html(videoId: String) -> String {
        precondition(YouTube.isValidId(videoId))
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>
        html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: #000; overflow: hidden; }
        #player { position: absolute; inset: 0; width: 100%; height: 100%; border: 0; }
        </style>
        </head>
        <body>
        <div id="player"></div>
        <script>
        function post(message) {
          message.videoId = '\(videoId)';
          try { window.webkit.messageHandlers.lienzo.postMessage(message); } catch (e) {}
        }
        var ready = false;
        function onYouTubeIframeAPIReady() {
          new YT.Player('player', {
            host: 'https://www.youtube-nocookie.com',
            videoId: '\(videoId)',
            width: '100%',
            height: '100%',
            playerVars: { autoplay: 1, playsinline: 1, rel: 0, modestbranding: 1, origin: '\(origin)' },
            events: {
              onReady: function (event) { ready = true; event.target.playVideo(); post({ event: 'ready' }); },
              onStateChange: function (event) { if (event.data === 1) { post({ event: 'playing' }); } },
              onError: function (event) { post({ event: 'error', code: event.data }); }
            }
          });
        }
        var tag = document.createElement('script');
        tag.src = 'https://www.youtube.com/iframe_api';
        tag.onerror = function () { post({ event: 'error', code: -1 }); };
        document.head.appendChild(tag);
        setTimeout(function () { if (!ready && typeof YT === 'undefined') { post({ event: 'error', code: -1 }); } }, 15000);
        </script>
        </body>
        </html>
        """
    }

    /// Hosts the player page may navigate to inside the web view (anything else opens in the browser).
    static func isAllowedInPlayer(_ url: URL?) -> Bool {
        guard let url else { return true }
        if url.scheme == "about" { return true }
        guard let host = url.host?.lowercased() else { return false }
        // The player page itself (exact host: a prefix match would accept dev.lienzo.app.evil.com).
        if url.scheme == "https", host == YouTubeEmbed.baseURL.host?.lowercased() { return true }
        let allowed = ["youtube-nocookie.com", "youtube.com", "ytimg.com", "googlevideo.com", "google.com", "gstatic.com",
                       "googleapis.com", "doubleclick.net", "ggpht.com"]
        return allowed.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

extension YouTubeEmbed {
    /// Web view configured for the player page (non-persistent website data: no cookies are kept),
    /// with `coordinator` as navigation / UI delegate and `lienzo` message handler. Each app wraps it
    /// in its own representable (`YouTubePlayerWebView`).
    @MainActor
    static func makeWebView(coordinator: YouTubePlayerCoordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        configuration.userContentController.add(WeakScriptMessageHandler(coordinator), name: "lienzo")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.underPageBackgroundColor = .black
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        webView.setAccessibilityIdentifier(AccessibilityID.videoPlayerWeb)
        #else
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.accessibilityIdentifier = AccessibilityID.videoPlayerWeb
        #endif
        return webView
    }

    /// Loads the player for `videoId`, or reports an invalid id.
    @MainActor
    static func load(videoId: String, in webView: WKWebView, onFailure: @escaping (Failure) -> Void) {
        if YouTube.isValidId(videoId) {
            webView.loadHTMLString(html(videoId: videoId), baseURL: baseURL)
        } else {
            DispatchQueue.main.async { onFailure(Failure(code: 2)) }
        }
    }

    /// Stops the player (the view may outlive its removal briefly).
    @MainActor
    static func tearDown(_ webView: WKWebView) {
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "lienzo")
        webView.loadHTMLString("", baseURL: nil)
    }
}

/// Navigation policy and player messages of the embedded YouTube player (shared by both apps'
/// `YouTubePlayerWebView`).
final class YouTubePlayerCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var onFailure: (YouTubeEmbed.Failure) -> Void

    init(onFailure: @escaping (YouTubeEmbed.Failure) -> Void) { self.onFailure = onFailure }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let event = body["event"] as? String else { return }
        switch event {
        case "error":
            let code = (body["code"] as? NSNumber)?.intValue ?? -1
            onFailure(YouTubeEmbed.Failure(code: code))
        default:
            guard let state = YouTubeEmbed.PlayerState(rawValue: event), state != .loading else { return }
            NotificationCenter.default.post(name: YouTubeEmbed.stateDidChange, object: body["videoId"] as? String,
                                            userInfo: ["state": state])
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        if isMainFrame, action.navigationType == .linkActivated || !YouTubeEmbed.isAllowedInPlayer(action.request.url) {
            if let url = action.request.url, Self.isWeb(url) { MainActor.assumeIsolated { _ = ExternalOpener.open(url) } }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    /// Links that open a new window ("Watch on YouTube", the logo) go to the browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, Self.isWeb(url) { MainActor.assumeIsolated { _ = ExternalOpener.open(url) } }
        return nil
    }

    private static func isWeb(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportNavigationError(error)
    }

    private func reportNavigationError(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
        onFailure(YouTubeEmbed.Failure(code: -1))
    }
}

/// Breaks the retain cycle WKUserContentController → handler → coordinator.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
