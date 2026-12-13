import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The screen pages beyond the current chapter, rendered ahead of time so a turn across a chapter boundary slides like
/// any other (review round 3; docs/APP_NOTES.md «Turning pages»). The reader's web view holds one spine item; its
/// neighbouring screen page within the chapter is the next CSS column, but the first page of the next chapter (or the
/// last page of the previous one) is in no web view. This renderer keeps a second, hidden web view with the reader's
/// configuration and settings, lays the neighbouring item out at the page's size, and keeps a snapshot of the page that
/// would show: the next item's first page and the previous item's last page. The page area slides the snapshot in with
/// the drag; once the turn lands it stays over the page until the reader's web view has laid the new chapter out
/// (`cover`), so the hand-off is invisible.
@MainActor
final class EPUBNeighbourRenderer: NSObject, ObservableObject, WKNavigationDelegate {
    /// The snapshot shown over the page while the reader's web view loads the chapter a turn landed in.
    @Published var cover: PlatformImage?
    /// Bumped when a snapshot is ready (the page area redraws a neighbour that is already moving).
    @Published private(set) var revision = 0

    private(set) var webView: WKWebView?
    private weak var model: EPUBReaderModel?
    private var handler: EPUBSchemeHandler?
    private struct Key: Hashable { let spine: Int; let last: Bool }
    private var images: [Key: PlatformImage] = [:]
    /// The layout the snapshots were made for (page size, columns, text settings); a change drops them.
    private var signature = ""
    private var size: CGSize = .zero
    private var columns = 1
    private var queue: [Key] = []
    private var current: Key?
    private var token = 0
    private var ready = false

    /// Whether a snapshot of the neighbour in `dir` (+1 = the next item's first page, −1 = the previous item's last
    /// page) of spine item `spine` is ready.
    func image(from spine: Int, dir: Int) -> PlatformImage? {
        images[Key(spine: spine + dir, last: dir < 0)]
    }

    /// The hidden web view (the page area hosts it under its background, so WebKit paints it).
    func attach(model: EPUBReaderModel) -> WKWebView {
        if let webView { return webView }
        self.model = model
        let h = EPUBSchemeHandler(book: model.epub)
        handler = h
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), configuration: EPUBWebController.configuration(handler: h))
        w.navigationDelegate = self
        EPUBWebController.prepare(w)
        #if os(iOS)
        w.isUserInteractionEnabled = false
        w.accessibilityElementsHidden = true
        #else
        w.setAccessibilityElement(false)
        #endif
        webView = w
        EPUBWebController.withRuleList { [weak self] list in
            guard let self, let w = self.webView else { return }
            if let list { w.configuration.userContentController.add(list) }
            self.ready = true
            self.next()
        }
        return w
    }

    /// The reader settled in spine item `spine`: makes sure both of its neighbours are (or will be) rendered for the
    /// current layout. Older snapshots are dropped, except those of the items around `spine`.
    func prepare(spine: Int, size: CGSize, columns: Int) {
        guard let model, size.width > 50, size.height > 50 else { return }
        let s = model.settings
        let sig = "\(Int(size.width))x\(Int(size.height))/\(columns)/\(s.fontSize)/\(s.serif)/\(s.resolvedTheme)"
        if sig != signature {
            signature = sig
            images = [:]
            queue = []
            token += 1
            current = nil
        }
        self.size = size
        self.columns = columns
        let wanted = [Key(spine: spine + 1, last: false), Key(spine: spine - 1, last: true)]
            .filter { $0.spine >= 0 && $0.spine < model.spineCount }
        images = images.filter { k, _ in abs(k.spine - spine) <= 1 }
        queue = wanted.filter { images[$0] == nil && $0 != current }
        if current == nil { next() }
    }

    /// Stops rendering (the reader closes or the area goes away).
    func stop() {
        queue = []
        token += 1
        current = nil
        webView?.stopLoading()
    }

    private func next() {
        guard ready, current == nil, let model, let webView, !queue.isEmpty else { return }
        let key = queue.removeFirst()
        guard let url = EPUBWebController.url(model: model, spine: key.spine) else { next(); return }
        current = key
        token += 1
        webView.frame = CGRect(origin: webView.frame.origin, size: size)
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.request.url?.scheme == EPUBWebController.scheme, action.navigationType == .other { decisionHandler(.allow) } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(nil) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let model, let key = current else { return }
        let t = token
        let settings = EPUBWebController.layoutSettings(model: model, size: size, columns: columns)
        let js = """
        for (var i = 0; i < 30 && Math.abs(window.innerWidth - s.width) > 1; i++) {
          await new Promise(function (r) { setTimeout(r, 16); });
        }
        var r = await window.LecturasPaginator.setup(s);
        var n = window.LecturasPaginator.pages();
        window.LecturasPaginator.goTo(last ? n - 1 : 0);
        return n;
        """
        webView.callAsyncJavaScript(js, arguments: ["s": settings, "last": key.last], in: nil, in: EPUBWebController.world) { [weak self] result in
            guard let self, t == self.token else { return }
            guard case .success = result else { self.finish(nil); return }
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = true
            webView.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, t == self.token else { return }
                self.finish(image)
            }
        }
    }

    private func finish(_ image: PlatformImage?) {
        if let key = current, let image {
            images[key] = image
            revision += 1
        }
        current = nil
        next()
    }
}

#if os(macOS)
typealias PlatformImage = NSImage

extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}

/// Hosts the renderer's web view (never hit-testable, out of the accessibility tree).
struct EPUBNeighbourHost: NSViewRepresentable {
    let renderer: EPUBNeighbourRenderer
    let model: EPUBReaderModel

    func makeNSView(context: Context) -> NeighbourContainer { NeighbourContainer(webView: renderer.attach(model: model)) }
    func updateNSView(_ v: NeighbourContainer, context: Context) {}

    final class NeighbourContainer: NSView {
        init(webView: WKWebView) {
            super.init(frame: .zero)
            addSubview(webView)
            setAccessibilityElement(false)
            setAccessibilityChildren([])
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityChildren() -> [Any]? { [] }
    }
}
#else
typealias PlatformImage = UIImage

extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}

/// Hosts the renderer's web view (never hit-testable, out of the accessibility tree).
struct EPUBNeighbourHost: UIViewRepresentable {
    let renderer: EPUBNeighbourRenderer
    let model: EPUBReaderModel

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.accessibilityElementsHidden = true
        v.addSubview(renderer.attach(model: model))
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {}
}
#endif
