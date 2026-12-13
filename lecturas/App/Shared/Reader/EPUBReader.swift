import Foundation
import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI
import WebKit

/// EPUB text settings («Aa», docs/SPEC.md «EPUB»).
struct EPUBSettings: Equatable {
    static let sizes: [Int] = [14, 16, 18, 20, 22, 26, 30]
    var sizeIndex = 2
    var serif = true
    /// «white», «sepia», «dark», or «auto» until the reader picks one in «Aa»: the system appearance (Oscuro in dark
    /// mode, Blanco otherwise), like Apple Books.
    var theme = "auto"
    /// The system appearance (set by the EPUB area; not saved).
    var systemDark = false

    var fontSize: Int { Self.sizes[min(max(sizeIndex, 0), Self.sizes.count - 1)] }

    /// The background the page uses.
    var resolvedTheme: String { theme == "auto" ? (systemDark ? "dark" : "white") : theme }

    static func load() -> EPUBSettings {
        let d = AppDefaults.store
        var s = EPUBSettings()
        if d.object(forKey: "epub.size") != nil { s.sizeIndex = d.integer(forKey: "epub.size") }
        if d.object(forKey: "epub.serif") != nil { s.serif = d.bool(forKey: "epub.serif") }
        s.theme = d.string(forKey: "epub.theme") ?? "auto"
        return s
    }

    func save() {
        let d = AppDefaults.store
        d.set(sizeIndex, forKey: "epub.size"); d.set(serif, forKey: "epub.serif")
        if theme == "auto" { d.removeObject(forKey: "epub.theme") } else { d.set(theme, forKey: "epub.theme") }
    }

    var background: Color {
        switch resolvedTheme {
        case "sepia": return Color(hex: 0xF4ECD8)
        case "dark": return Color(hex: 0x1E1E20)
        default: return Color.white
        }
    }
}

/// One rect drawn over the EPUB page (CSS px = points, viewport coordinates).
struct EPUBOverlayItem: Identifiable {
    /// `marker`: one Marcador libre stroke; `rects` holds its block's rect on the screen page.
    enum Kind { case highlight(String, AnnotationColor), hit(current: Bool), sticky(String, AnnotationColor), selection, marker(String) }
    let id = UUID()
    var rects: [CGRect]
    var kind: Kind
}

/// Marcador libre strokes on EPUB pages (docs/SPEC.md «Tools»): stored relative to their block's top-left in CSS px ×
/// (1000 ÷ block width), drawn by mapping them onto the block's rect on the current screen page (positions scale with
/// the block, the nib keeps its width), with LibretaCore's highlighter renderer like on PDF pages.
enum EPUBMarkerInk {
    nonisolated(unsafe) private static var cache: [String: [DisplayItem]] = [:]
    private static let lock = NSLock()

    /// Stored (block) space → screen page space for a block shown at `block`.
    static func transform(block: CGRect) -> LibretaCore.AffineTransform {
        let s = Double(block.width) / 1000
        return LibretaCore.AffineTransform(a: s, b: 0, c: 0, d: s, tx: Double(block.minX), ty: Double(block.minY))
    }

    /// The stroke as an element in screen page space (nil when it can't be parsed).
    static func element(_ m: MarkerStroke, block: CGRect) -> Element? {
        guard block.width > 0, let content = try? ElementContent(kind: .stroke, data: m.style, strokeBlob: m.stroke),
              let bounds = try? content.bounds() else { return nil }
        let e = Element(id: m.id, pageId: "epub-marker", zKey: "a0", content: content, bounds: bounds, createdAt: 0, updatedAt: 0)
        return (try? Lasso.transform([e], by: transform(block: block), scaleWidths: false))?.first
    }

    static func items(_ m: MarkerStroke, block: CGRect) -> [DisplayItem] {
        let key = "\(m.id)|\(block.minX)|\(block.minY)|\(block.width)"
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        guard let e = element(m, block: block) else { return [] }
        let items = PageRenderer.items(for: e).items
        if cache.count > 2000 { cache.removeAll() }
        cache[key] = items
        return items
    }

    /// Ids of the strokes (with their blocks' rects) an eraser path in screen page space touches (whole strokes,
    /// LibretaCore's stroke eraser with the PDF marker eraser's radius).
    static func erased(path: [CGPoint], strokes: [(MarkerStroke, CGRect)]) -> [String] {
        let elements = strokes.compactMap { element($0.0, block: $0.1) }
        guard !elements.isEmpty, !path.isEmpty else { return [] }
        let r = try? Eraser.erase(path: path.map { Point(Double($0.x), Double($0.y)) }, radius: Annotations.markerEraserRadius,
                                  mode: .stroke, elements: elements)
        return r?.removedIds ?? []
    }
}

/// The EPUB half of the reader: the spine item and screen page shown, the locator / progression / chapter, the overlay
/// geometry from the paginator, the tools' EPUB writes.
@MainActor
final class EPUBReaderModel: ObservableObject {
    weak var reader: ReaderModel?
    let library: Library
    let book: Book
    let epub: EPUBBook
    let outline: [OutlineEntry]
    @Published var settings = EPUBSettings.load() { didSet { settings.save(); controller?.relayout() } }
    @Published private(set) var spine = 0
    @Published private(set) var screenPage = 0
    @Published private(set) var screenPages = 1
    @Published private(set) var locator: Locator?
    @Published private(set) var progression: Double = 0
    @Published private(set) var chapterTitle: String?
    @Published private(set) var overlay: [EPUBOverlayItem] = []
    @Published var selectionRects: [CGRect] = []
    @Published private(set) var loading = true
    /// The paginator's controller (set by the platform view).
    weak var controller: EPUBWebController?
    /// Where to go once the spine item is laid out.
    var pendingTarget: PendingTarget = .page(0)
    var markerPreview: [CGPoint] = []

    enum PendingTarget { case page(Int), last, point(EPUBPoint), offset(Int) }

    init(library: Library, book: Book, prepared: EPUBBook? = nil) throws {
        self.library = library
        self.book = book
        epub = try prepared ?? EPUBBook(library: library, bookId: book.id)
        outline = epub.outline()
    }

    var spineCount: Int { epub.spine.count }
    var atEnd: Bool { spine >= spineCount - 1 && screenPage >= screenPages - 1 }

    var locationLabel: String {
        let short = chapterTitle.map { Format.chapterLabel($0).short }
        return Format.epubPosition(chapterShort: short, progression: progression)
    }

    func start(at locator: Locator?) {
        if case .epub(let s, let path, let offset, _)? = locator, s >= 0, s < spineCount {
            spine = s
            pendingTarget = .point(EPUBPoint(path: path, offset: offset))
        } else {
            spine = 0
            pendingTarget = .page(0)
        }
    }

    // MARK: Navigation

    func next() {
        if screenPage + 1 < screenPages {
            controller?.goTo(page: screenPage + 1, direction: 1)
        } else if spine + 1 < spineCount {
            load(spine: spine + 1, target: .page(0), direction: 1)
        }
    }

    func previous() {
        if screenPage > 0 {
            controller?.goTo(page: screenPage - 1, direction: -1)
        } else if spine > 0 {
            load(spine: spine - 1, target: .last, direction: -1)
        }
    }

    func load(spine s: Int, target: PendingTarget, direction: Int = 0) {
        spine = min(max(s, 0), max(spineCount - 1, 0))
        pendingTarget = target
        loading = true
        firstOffset = nil
        controller?.loadSpine(direction: direction)
    }

    /// TOC entries, bookmarks, links, search hits.
    func go(to locator: Locator, jump: Bool) {
        guard case .epub(let s, let path, let offset, _) = locator else { return }
        if s == spine, let c = controller, !loading {
            c.goTo(point: EPUBPoint(path: path, offset: offset))
        } else {
            load(spine: s, target: .point(EPUBPoint(path: path, offset: offset)))
        }
    }

    func goTo(pdfPage: Int) {}

    /// «Ir a…»: a percentage.
    func goTo(_ input: String) -> Bool {
        guard let pct = GoToPage.percent(input) else { return false }
        let letters = epub.letterCounts()
        let total = letters.reduce(0, +)
        guard total > 0 else { return false }
        var target = Int((Double(total) * pct / 100).rounded())
        for (i, n) in letters.enumerated() {
            if target <= n || i == letters.count - 1 {
                // The body offset of the `target`-th letter of item i.
                let d = epub.document(i)
                var seen = 0, off = 0
                for (k, u) in d.textMap.text.unicodeScalars.enumerated() where u.properties.isAlphabetic {
                    seen += 1
                    if seen >= target { off = k; break }
                }
                _ = off
                let utf16 = d.textMap.text.unicodeScalars.prefix(off).reduce(0) { $0 + $1.utf16.count }
                load(spine: i, target: .offset(utf16))
                return true
            }
            target -= n
        }
        return false
    }

    /// The paginator settled on a screen page: update locator, progression, chapter, overlays.
    /// The chapter text offset at the top of the shown page (a relayout goes back to it).
    private(set) var firstOffset: Int?

    func settled(page: Int, pages: Int, first: EPUBPoint?) {
        loading = false
        screenPage = page
        screenPages = max(pages, 1)
        let doc = epub.document(spine)
        let g = first.flatMap { doc.textMap.offset(of: $0) } ?? 0
        firstOffset = first == nil ? nil : g
        let loc = epub.locator(spine: spine, bodyOffset: g)
        locator = loc
        if case .epub(_, _, _, let p) = loc { progression = atEnd ? 1 : p }
        chapterTitle = BookOutline.chapter(outline, at: loc)?.title
        reader?.scheduleSave()
        reader?.checkFinished(sequential: true)
        reader?.notes.readerPageChanged()
        refreshOverlay()
    }

    func annotationsChanged() { refreshOverlay() }

    /// A slide within the chapter is about to land on the neighbouring screen page: the drawn annotations of this page
    /// go (they would show on the next one until the paginator reports its rects).
    func clearOverlayForTurn() {
        overlay = []
        selectionRects = []
    }

    /// Asks the paginator for the rects of this item's highlights, search hits and sticky notes on the screen page.
    func refreshOverlay() {
        guard let reader, let c = controller, !loading else { return }
        var requests: [(EPUBOverlayItem.Kind, EPUBPoint, EPUBPoint)] = []
        for h in reader.highlights {
            if case let .epub(s, a, b, _, _, _) = h.anchor, s == spine { requests.append((.highlight(h.id, h.color), a, b)) }
        }
        for (i, h) in reader.hits.enumerated() where h.unit == spine {
            if let a = h.start, let b = h.end { requests.append((.hit(current: i == reader.currentHit), a, b)) }
        }
        var stickies: [(StickyNote, EPUBPoint)] = []
        for s in reader.stickies where s.anchor["kind"]?.stringValue == "epub" && s.anchor["spine"]?.intValue == spine {
            let path = s.anchor["path"]?.arrayValue?.compactMap(\.intValue) ?? []
            stickies.append((s, EPUBPoint(path: path, offset: s.anchor["offset"]?.intValue ?? 0)))
        }
        let markers = markersOfSpine.map { ($0.id, $0.anchor["block"]?.arrayValue?.compactMap(\.intValue) ?? []) }
        c.overlayRects(requests: requests, stickies: stickies, markers: markers) { [weak self] items in self?.overlay = items }
    }

    /// The Marcador libre strokes of the spine item shown.
    var markersOfSpine: [MarkerStroke] {
        (reader?.markers ?? []).filter { $0.anchor["kind"]?.stringValue == "epub" && $0.anchor["spine"]?.intValue == spine }
    }

    /// The marker strokes drawn on this screen page, with their blocks' rects.
    var shownMarkers: [(MarkerStroke, CGRect)] {
        guard let reader else { return [] }
        let byId = Dictionary(reader.markers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return overlay.compactMap { item in
            if case .marker(let id) = item.kind, let m = byId[id], let r = item.rects.first { return (m, r) }
            return nil
        }
    }

    /// The Marcador libre's Borrador on an EPUB page: removes the whole strokes the path (screen page points) touches.
    func eraseMarkers(path: [CGPoint]) {
        guard let reader else { return }
        let ids = EPUBMarkerInk.erased(path: path, strokes: shownMarkers)
        guard !ids.isEmpty else { return }
        let lib = library
        reader.perform(.markerErase) { try Annotations.deleteMarkerStrokes(lib, ids: ids) }
    }

    // MARK: Tools

    /// A highlight drag from `a` to `b` (paginator points) ended.
    func highlight(from a: EPUBPoint, to b: EPUBPoint) {
        guard let reader else { return }
        let doc = epub.document(spine)
        guard let r = TextSelection.epubRange(in: doc, from: a, to: b),
              let anchor = HighlightAnchor.epub(spine: spine, document: doc, range: r.range) else { return }
        let color = reader.highlightColor
        let prog = progression
        let lib = library, id = book.id
        reader.perform(.highlight) {
            try Annotations.addHighlight(lib, bookId: id, anchor: anchor, text: "", color: color, progression: prog, textMap: doc.textMap)
        }
    }

    /// Selection preview rects for a drag.
    func previewSelection(from a: EPUBPoint, to b: EPUBPoint) {
        let doc = epub.document(spine)
        guard let r = TextSelection.epubRange(in: doc, from: a, to: b) else { selectionRects = []; return }
        controller?.rects(r.start, r.end) { [weak self] rects in self?.selectionRects = rects }
    }

    func addSticky(at p: EPUBPoint) {
        guard let reader else { return }
        let doc = epub.document(spine)
        guard let g = doc.textMap.offset(of: p) else { return }
        let loc = epub.locator(spine: spine, bodyOffset: g)
        let color = reader.stickyColor
        let lib = library, id = book.id
        if let s = reader.perform(.sticky, { try Annotations.addStickyNote(lib, bookId: id, at: loc, color: color) }) {
            reader.openSticky = s.id
        }
    }

    func addMarker(block: [Int], blockWidth: Double, points: [StrokePoint]) {
        guard let reader, blockWidth > 0 else { return }
        let color = reader.markerColor, width = reader.markerWidth
        let lib = library, id = book.id, s = spine, prog = progression
        reader.perform(.marker) {
            try Annotations.addMarkerStroke(lib, bookId: id, spine: s, block: block, blockWidth: blockWidth, progression: prog,
                                            points: points, color: color, width: width)
        }
    }

    var currentBookmark: Bookmark? {
        guard let reader, case .epub(let s, _, _, let p)? = locator else { return nil }
        // A bookmark falls inside the current screen page: same item, between this page's start and the next's.
        return reader.bookmarks.first { b in
            guard case .epub(let bs, _, _, let bp) = b.locator, bs == s else { return false }
            return bp >= p - 1e-6 && (screenPage + 1 >= screenPages ? true : bp < p + pageSpan)
        }
    }

    /// Rough progression span of one screen page (for the bookmark ribbon).
    private var pageSpan: Double {
        let letters = epub.letterCounts()
        let total = max(letters.reduce(0, +), 1)
        let item = spine < letters.count ? letters[spine] : 0
        return Double(item) / Double(total) / Double(max(screenPages, 1))
    }

    func toggleBookmark() {
        guard let reader, let loc = locator else { return }
        let lib = library, id = book.id
        if let b = currentBookmark {
            reader.perform(.bookmarkDelete) { try Annotations.deleteBookmark(lib, id: b.id) }
        } else {
            reader.perform(.bookmark) { try Annotations.addBookmark(lib, bookId: id, locator: loc) }
        }
    }

    func show(hit: InBookHit) {
        if let a = hit.start { go(to: .epub(spine: hit.unit, path: a.path, offset: a.offset, progression: 0), jump: true) } else {
            load(spine: hit.unit, target: .page(0))
        }
        refreshOverlay()
    }

    /// «Enviar página actual»: the screen page as PNG with the reference band.
    func sendCurrentPage() async {
        guard let reader, let c = controller else { return }
        guard let shot = await c.snapshot() else { return }
        let label = chapterTitle.map { Format.chapterLabel($0).full } ?? ""
        let ref = LibretaPackage.referenceText(book, label: label)
        guard let composed = PageBand.compose(shot, reference: ref) else { return }
        await LibretaActions.send(app: reader.app, book: book, scope: .image(png: composed.png, width: composed.width, height: composed.height))
    }
}

/// The white 18 pt band with the reference above a page image (D41).
enum PageBand {
    static func compose(_ image: CGImage, pointSize: CGSize? = nil, scale: CGFloat = 2, reference: String) -> (png: Data, width: Double, height: Double)? {
        let wPt = pointSize?.width ?? CGFloat(image.width) / scale
        let hPt = pointSize?.height ?? CGFloat(image.height) / scale
        let band = CGFloat(LibretaPackage.bandHeight)
        var s = scale
        let longest = max(wPt, hPt + band) * s
        if longest > 4096 { s *= 4096 / longest }
        let pw = Int((wPt * s).rounded()), ph = Int(((hPt + band) * s).rounded())
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(pw), height: hPt * s))
        // Reference at (12, 4) in the band, size 9, #6B6863.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: s, y: -s)
        let font = FontRegistry.ctFont(family: "Inter Variable", size: 9)
        let attrs: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font,
                                                    .init(kCTForegroundColorAttributeName as String): CGColor(red: 0x6B / 255, green: 0x68 / 255, blue: 0x63 / 255, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: reference, attributes: attrs))
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: 12, y: 4 + 10)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        guard let out = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (data as Data, Double(wPt), Double(hPt + band))
    }
}

// MARK: - Web view

/// The sandboxed `WKWebView` paginator (docs/SPEC.md «EPUB»): a private scheme serving only the book's manifest items,
/// page JavaScript off, the paginator in its own content world, every http(s) load blocked by a content rule list, a
/// non-persistent data store. All input goes to the native overlay above it; the web view never receives clicks.
@MainActor
final class EPUBWebController: NSObject, WKNavigationDelegate {
    static let scheme = "lecturas-epub"
    static let world = WKContentWorld.world(name: "lecturas-paginator")
    private static var ruleList: WKContentRuleList?
    private static var ruleListWaiters: [() -> Void] = []
    private static var compiling = false

    let model: EPUBReaderModel
    let webView: WKWebView
    private let handler: EPUBSchemeHandler
    private var size: CGSize = .zero
    private var columns = 1
    private var layoutToken = 0
    var onTurn: ((Int) -> Void)?

    init(model: EPUBReaderModel) {
        self.model = model
        handler = EPUBSchemeHandler(book: model.epub)
        webView = WKWebView(frame: .zero, configuration: Self.configuration(handler: handler))
        super.init()
        webView.navigationDelegate = self
        Self.prepare(webView)
        #if os(macOS)
        webView.setAccessibilityIdentifier(AXID.readerEPUB)
        #else
        webView.accessibilityIdentifier = AXID.readerEPUB
        #endif
        model.controller = self
        Self.withRuleList { [weak self] list in
            if let list { self?.webView.configuration.userContentController.add(list) }
            self?.ready = true
            if self?.size != .zero { self?.loadSpine(direction: 0) }
        }
    }

    private var ready = false

    /// The reader's web view configuration (also the neighbour renderer's): no page JavaScript (the paginator runs in
    /// its own content world), no persistent data, the private scheme only, no incremental rendering.
    static func configuration(handler: EPUBSchemeHandler) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        config.defaultWebpagePreferences = prefs
        #if os(macOS)
        config.preferences.isElementFullscreenEnabled = false
        #endif
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.suppressesIncrementalRendering = true
        if let js = EPUBWebController.paginatorSource {
            config.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                                                    in: Self.world))
            config.userContentController.addUserScript(WKUserScript(source: Self.layoutFixes, injectionTime: .atDocumentEnd,
                                                                    forMainFrameOnly: true, in: Self.world))
        }
        return config
    }

    /// The paginator's settings for a page of `size` (shared with the neighbour renderer, so its snapshots match).
    static func layoutSettings(model: EPUBReaderModel, size: CGSize, columns: Int) -> [String: Any] {
        let s = model.settings
        return [
            "width": Double(size.width), "height": Double(size.height), "margin": 48, "fontSize": s.fontSize,
            "typeface": s.serif ? "serif" : "sans", "theme": s.resolvedTheme, "columns": columns, "fixed": model.epub.package.fixedLayout,
            "fontBase": "\(Self.scheme)://fonts/", "lang": model.book.language,
        ]
    }

    /// The paginator's setup, once the web view's viewport has the new size: a frame change reaches the web process
    /// asynchronously, and a layout against the old viewport scrolled the last page short (review round 3: a flaky
    /// «scroll at (1132, 700): 48» right after a resize). Waits up to ~0.5 s.
    static let setupScript = """
    for (var i = 0; i < 30 && Math.abs(window.innerWidth - s.width) > 1; i++) {
      await new Promise(function (r) { setTimeout(r, 16); });
    }
    return await window.LecturasPaginator.setup(s);
    """

    /// `lecturas-epub://book/<spine item path>`.
    static func url(model: EPUBReaderModel, spine: Int) -> URL? {
        let path = model.epub.spine[safe: spine]?.path ?? ""
        let encoded = path.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return URL(string: "\(Self.scheme)://book/\(encoded)")
    }

    /// The web view's own settings: no background, no magnification, no scrolling by the user (the paginator scrolls).
    static func prepare(_ webView: WKWebView) {
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        #else
        webView.isOpaque = false
        webView.scrollView.isScrollEnabled = false
        #endif
        webView.allowsBackForwardNavigationGestures = false
    }

    /// Layout fixes on top of the shared paginator (review round 2), applied around its `setup`:
    /// - an image-only chapter (a cover) loses its wrappers' margins and fits one page, so it is not pushed into the
    ///   second column behind a blank first page; an SVG cover keeps its aspect ratio (`preserveAspectRatio` none → meet);
    /// - a chapter's trailing margin does not open an empty last page;
    /// - the scrollable width is a whole number of pages: WebKit leaves the body's right padding out of the column
    ///   overflow, so the last page of a chapter could only scroll to one margin short and showed shifted sideways
    ///   (seen after rotating). The html box is widened to `pages × width` (same columns, same breaks).
    static let layoutFixes = """
    (function () {
      'use strict';
      var P = window.LecturasPaginator;
      if (!P || P.lecturasFixes) { return; }
      P.lecturasFixes = true;
      var setup = P.setup;
      function media(b) {
        return Array.prototype.filter.call(b.querySelectorAll('img,svg,video'), function (el) {
          return !(el.parentElement && el.parentElement.closest && el.parentElement.closest('svg'));
        });
      }
      function cover(settings) {
        var b = document.body;
        if (!b || settings.fixed) { return; }
        var m = media(b);
        var only = m.length === 1 && (b.textContent || '').trim() === '';
        b.classList.toggle('lecturas-cover', only);
        var st = document.getElementById('lecturas-fixes-style');
        if (!st) {
          st = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
          st.setAttribute('id', 'lecturas-fixes-style');
          (document.head || document.documentElement).appendChild(st);
        }
        var h = Math.max(1, (settings.height || 0) - 2 * (settings.margin || 0));
        // A trailing margin must not open an empty last page.
        st.textContent = 'body>:last-child,body>:last-child>:last-child{margin-bottom:0!important;padding-bottom:0!important}' +
          (only ? 'body.lecturas-cover *{margin-top:0!important;margin-bottom:0!important;' +
          'padding-top:0!important;padding-bottom:0!important}' +
          'body.lecturas-cover img,body.lecturas-cover svg,body.lecturas-cover video{display:block!important;' +
          'margin-left:auto!important;margin-right:auto!important;max-width:100%!important;max-height:' + h + 'px!important;' +
          'object-fit:contain!important}' : '');
        if (only && m[0].tagName.toLowerCase() === 'svg') {
          [m[0]].concat(Array.prototype.slice.call(m[0].querySelectorAll('image'))).forEach(function (el) {
            if (/none/.test(el.getAttribute('preserveAspectRatio') || '')) { el.setAttribute('preserveAspectRatio', 'xMidYMid meet'); }
          });
        }
      }
      P.setup = function (settings) {
        var de = document.documentElement;
        de.style.removeProperty('width');
        cover(settings);
        return setup.call(P, settings).then(function (r) {
          if (settings.fixed || !document.body) { return r; }
          var w = settings.width;
          var sw = Math.max(de.scrollWidth, document.body.scrollWidth);
          var n = Math.max(1, Math.ceil((sw - 1) / w));
          if (sw < n * w - 0.5) {
            de.style.setProperty('width', (n * w) + 'px', 'important');
            P.goTo(r.page);
          }
          return { pages: P.pages(), page: P.page() };
        });
      };
    })();
    """

    static var paginatorSource: String? {
        let url = Bundle.main.url(forResource: "paginator", withExtension: "js")
            ?? Bundle(for: EPUBWebController.self).url(forResource: "paginator", withExtension: "js")
            ?? FontRegistry.sourceRoot.appendingPathComponent("shared/epub/paginator.js")
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Blocks every http(s) and ftp load (defense in depth: the sanitizer already rewrote remote URLs).
    static func withRuleList(_ done: @escaping (WKContentRuleList?) -> Void) {
        if let ruleList { done(ruleList); return }
        ruleListWaiters.append { done(ruleList) }
        guard !compiling else { return }
        compiling = true
        let rules = """
        [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}]
        """
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "lecturas-block-network", encodedContentRuleList: rules) { list, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ruleList = list
                    let w = ruleListWaiters
                    ruleListWaiters = []
                    w.forEach { $0() }
                }
            }
        }
    }

    // MARK: Interactive turn

    /// The screen page a slide is landing on (until the paginator settles there); nil = the model's page.
    private var turnBase: Int?

    /// Scrolls the chapter `x` points from its current screen page (the drag of the interactive turn; negative =
    /// towards the next page). The next screen page is the next CSS column, already laid out.
    func setTurnOffset(_ x: CGFloat) {
        guard webView.url != nil, size.width > 0 else { return }
        let base = CGFloat(turnBase ?? model.screenPage) * size.width
        let left = Double(max(0, base - x))
        webView.evaluateJavaScript("window.scrollTo(\(left), 0)", in: nil, in: Self.world, completionHandler: nil)
    }

    func turnStarted(to page: Int) { turnBase = page }

    // MARK: Layout

    func setSize(_ s: CGSize, columns c: Int) {
        guard s.width > 50, s.height > 50 else { return }
        let changed = abs(s.width - size.width) > 0.5 || abs(s.height - size.height) > 0.5 || c != columns
        size = s
        columns = c
        guard changed, ready else { return }
        // A new page size (rotation, Split View, the notes panel): back to the same text, not the same page number. A
        // panel that slides in or out resizes the page on every frame: the whole burst keeps the text that was first on
        // the page before it (review round 3: each intermediate layout moved the anchor to its own page's start, so
        // closing the Índice left the reader pages earlier).
        if let g = resizeAnchor ?? model.firstOffset, !model.loading {
            resizeAnchor = g
            model.pendingTarget = .offset(g)
        }
        if webView.url == nil { loadSpine(direction: 0) } else { relayout() }
    }

    /// The text offset a burst of resizes keeps on the page (cleared by any navigation).
    private var resizeAnchor: Int?

    func loadSpine(direction: Int) {
        resizeAnchor = nil
        guard ready, size != .zero else { return }
        guard let url = Self.url(model: model, spine: model.spine) else { return }
        pendingDirection = direction
        webView.load(URLRequest(url: url))
    }

    private var pendingDirection = 0

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { relayout() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Only the reader's own loads of the private scheme; links go through `hit` and the native overlay.
        if action.request.url?.scheme == Self.scheme, action.navigationType == .other { decisionHandler(.allow) } else {
            decisionHandler(.cancel)
        }
    }

    /// Runs the paginator's setup with the current size and settings, then goes to the pending target.
    func relayout() {
        guard ready, size != .zero, webView.url != nil else { return }
        layoutToken += 1
        let token = layoutToken
        let settings = Self.layoutSettings(model: model, size: size, columns: columns)
        call(Self.setupScript, ["s": settings]) { [weak self] r in
            guard let self, token == self.layoutToken else { return }
            let pages = (r as? [String: Any])?["pages"] as? Int ?? 1
            switch self.model.pendingTarget {
            case .page(let p): self.goTo(page: min(p, pages - 1), direction: 0, pages: pages)
            case .last: self.goTo(page: pages - 1, direction: 0, pages: pages)
            case .point(let pt): self.goTo(point: pt, pages: pages)
            case .offset(let g):
                let pt = self.model.epub.document(self.model.spine).textMap.point(atOffset: g)
                self.goTo(point: pt, pages: pages)
            }
        }
    }

    func goTo(point: EPUBPoint, pages: Int? = nil) {
        call("return window.LecturasPaginator.pageOf(p, o)", ["p": point.path, "o": point.offset]) { [weak self] r in
            self?.goTo(page: (r as? Int) ?? 0, direction: 0, pages: pages)
        }
    }

    func goTo(page: Int, direction: Int, pages: Int? = nil) {
        // `pages` comes with the relayouts; without it this is the reader's own navigation.
        if pages == nil { resizeAnchor = nil }
        call("return window.LecturasPaginator.goTo(p)", ["p": page]) { [weak self] r in
            guard let self else { return }
            let p = (r as? Int) ?? page
            self.onTurn?(direction != 0 ? direction : self.pendingDirection)
            self.pendingDirection = 0
            self.model.pendingTarget = .page(p)
            self.call("return {pages: window.LecturasPaginator.pages(), first: window.LecturasPaginator.firstVisible()}", [:]) { r in
                let d = r as? [String: Any]
                let n = d?["pages"] as? Int ?? pages ?? 1
                var first: EPUBPoint?
                if let f = d?["first"] as? [String: Any], let path = f["path"] as? [Int], let off = f["offset"] as? Int {
                    first = EPUBPoint(path: path, offset: off)
                }
                self.turnBase = nil
                self.model.settled(page: p, pages: n, first: first)
            }
        }
    }

    // MARK: Queries

    func hit(_ p: CGPoint, _ done: @escaping (_ point: EPUBPoint?, _ block: (path: [Int], rect: CGRect)?, _ link: String?) -> Void) {
        call("return window.LecturasPaginator.hit(x, y)", ["x": Double(p.x), "y": Double(p.y)]) { r in
            guard let d = r as? [String: Any] else { done(nil, nil, nil); return }
            var point: EPUBPoint?
            if let path = d["path"] as? [Int], let off = d["offset"] as? Int { point = EPUBPoint(path: path, offset: off) }
            var block: ([Int], CGRect)?
            if let b = d["block"] as? [String: Any], let path = b["path"] as? [Int] {
                block = (path, CGRect(x: b["x"] as? Double ?? 0, y: b["y"] as? Double ?? 0, width: b["w"] as? Double ?? 0, height: b["h"] as? Double ?? 0))
            }
            done(point, block, d["link"] as? String)
        }
    }

    func rects(_ a: EPUBPoint, _ b: EPUBPoint, _ done: @escaping ([CGRect]) -> Void) {
        call("return window.LecturasPaginator.rects(a, b, c, d)", ["a": a.path, "b": a.offset, "c": b.path, "d": b.offset]) { r in
            done(Self.rects(r))
        }
    }

    func overlayRects(requests: [(EPUBOverlayItem.Kind, EPUBPoint, EPUBPoint)], stickies: [(StickyNote, EPUBPoint)],
                      markers: [(id: String, block: [Int])] = [], _ done: @escaping ([EPUBOverlayItem]) -> Void) {
        let reqs: [[Any]] = requests.map { [$0.1.path, $0.1.offset, $0.2.path, $0.2.offset] }
        let st: [[Any]] = stickies.map { [$0.1.path, $0.1.offset] }
        let blocks: [[Int]] = markers.map(\.block)
        let js = """
        var P = window.LecturasPaginator;
        return {r: reqs.map(function (q) { return P.rects(q[0], q[1], q[2], q[3]); }),
                s: st.map(function (q) { return P.caretRect(q[0], q[1]); }),
                b: blocks.map(function (p) { return P.blockRect(p); })};
        """
        call(js, ["reqs": reqs, "st": st, "blocks": blocks]) { r in
            let d = r as? [String: Any]
            let rr = d?["r"] as? [Any] ?? []
            let ss = d?["s"] as? [Any] ?? []
            let bb = d?["b"] as? [Any] ?? []
            var items: [EPUBOverlayItem] = []
            // Marker strokes first: they are drawn under highlights' outlines and hits (docs/SPEC.md «Tools» order).
            for (i, m) in markers.enumerated() where i < bb.count {
                if let q = bb[i] as? [Double], q.count == 4, q[2] > 0 {
                    items.append(EPUBOverlayItem(rects: [CGRect(x: q[0], y: q[1], width: q[2], height: q[3])], kind: .marker(m.id)))
                }
            }
            for (i, req) in requests.enumerated() where i < rr.count {
                let rects = Self.rects(rr[i])
                if !rects.isEmpty { items.append(EPUBOverlayItem(rects: rects, kind: req.0)) }
            }
            for (i, s) in stickies.enumerated() where i < ss.count {
                if let q = ss[i] as? [Double], q.count == 4 {
                    items.append(EPUBOverlayItem(rects: [CGRect(x: q[0], y: q[1], width: q[2], height: q[3])], kind: .sticky(s.0.id, s.0.color)))
                }
            }
            done(items)
        }
    }

    func blockRect(_ path: [Int], _ done: @escaping (CGRect?) -> Void) {
        call("return window.LecturasPaginator.blockRect(p)", ["p": path]) { r in
            guard let q = r as? [Double], q.count == 4 else { done(nil); return }
            done(CGRect(x: q[0], y: q[1], width: q[2], height: q[3]))
        }
    }

    static func rects(_ r: Any?) -> [CGRect] {
        (r as? [[Double]] ?? []).compactMap { q in q.count == 4 ? CGRect(x: q[0], y: q[1], width: q[2], height: q[3]) : nil }
    }

    func snapshot() async -> CGImage? {
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        return await withCheckedContinuation { c in
            webView.takeSnapshot(with: config) { image, _ in
                #if os(macOS)
                c.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #else
                c.resume(returning: image?.cgImage)
                #endif
            }
        }
    }

    private func call(_ js: String, _ args: [String: Any], _ done: @escaping (Any?) -> Void) {
        webView.callAsyncJavaScript(js, arguments: args, in: nil, in: Self.world) { result in
            switch result {
            case .success(let v): done(v)
            case .failure: done(nil)
            }
        }
    }
}

/// Serves `lecturas-epub://book/<path>` (only manifest items, sanitized; `EPUBBook.serve`) and
/// `lecturas-epub://fonts/<file>` (the reader's bundled fonts); anything else is an empty 404.
final class EPUBSchemeHandler: NSObject, WKURLSchemeHandler {
    let book: EPUBBook
    static let fontFiles: Set<String> = ["STIXTwoText-Variable.ttf", "STIXTwoText-Italic-Variable.ttf", "InterVariable.ttf",
                                         "InterVariable-Italic.ttf"]

    init(book: EPUBBook) { self.book = book }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        let path = String(url.path.dropFirst()).removingPercentEncoding ?? ""
        var body: (Data, String)?
        if url.host == "book" {
            if let r = MainActor.assumeIsolated({ Self.serve(book, path) }) { body = r }
        } else if url.host == "fonts", Self.fontFiles.contains(path), let f = FontRegistry.readerFontURL(path), let d = try? Data(contentsOf: f) {
            body = (d, "font/ttf")
        }
        let (data, type) = body ?? (Data(), "text/plain")
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type, "Content-Length": "\(data.count)", "Cache-Control": "no-store",
                                                      "Content-Security-Policy": "default-src lecturas-epub: data: 'unsafe-inline'"])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    @MainActor static func serve(_ book: EPUBBook, _ path: String) -> (Data, String)? {
        guard let r = book.serve(path: path) else { return nil }
        return (r.data, r.mediaType)
    }
}
