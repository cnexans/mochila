import CoreGraphics
import Foundation
import LibretaCore

/// Background rasterization for one library: page bitmaps for the editor, covers and thumbnails for the library.
/// Work runs on a serial queue that owns the element-items cache and the asset cache; requests with the same key
/// replace older pending ones (only the latest is rendered), and results come back on the main queue. Every
/// completion is called exactly once: with nil when the request was superseded (callers keep what they show).
final class RenderService: @unchecked Sendable {
    let store: LibretaStore
    private let queue: DispatchQueue
    private let cache = ElementItemsCache()
    private var assets: StoreDisplayListAssets
    private lazy var renderer = CGDisplayListRenderer(assets: assets, textDrawer: CoreTextBoxDrawer())
    private let tokenLock = NSLock()
    private var tokens: [String: Int] = [:]
    private var nextToken = 0

    init(store: LibretaStore, label: String = "dev.libreta.render", qos: DispatchQoS = .userInitiated) {
        self.store = store
        queue = DispatchQueue(label: label, qos: qos)
        assets = StoreDisplayListAssets(store: store)
    }

    // MARK: Coalescing

    private func claim(_ key: String) -> Int {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        nextToken += 1
        tokens[key] = nextToken
        return nextToken
    }

    private func isCurrent(_ key: String, _ token: Int) -> Bool {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        return tokens[key] == token
    }

    /// Drops pending work for `key` (results of already running work are discarded too).
    func cancel(_ key: String) {
        tokenLock.lock()
        tokens[key] = -1
        tokenLock.unlock()
    }

    // MARK: Pages

    struct PageRequest {
        var page: Page
        var elements: [Element]
        var excluded: Set<String> = []
        /// Page points; nil = whole page.
        var rect: Rect?
        var scale: Double
    }

    /// Renders a page (or part of it). `key` identifies the slot the result goes to (e.g. "base.<pageId>").
    func render(_ request: PageRequest, key: String, completion: @escaping (CGImage?) -> Void) {
        let token = claim(key)
        queue.async { [weak self] in
            guard let self, self.isCurrent(key, token) else { DispatchQueue.main.async { completion(nil) }; return }
            let list = PageScene.displayList(page: request.page, elements: request.elements, cache: self.cache,
                                             excluded: request.excluded, visibleRect: request.rect)
            let image = PageRasterizer.render(list, rect: request.rect, scale: request.scale, renderer: self.renderer)
            DispatchQueue.main.async { completion(self.isCurrent(key, token) ? image : nil) }
        }
    }

    /// Synchronous render on the caller's thread (tests, export of a selection as PNG): uses a private cache.
    static func renderNow(page: Page, elements: [Element], store: LibretaStore?, scale: Double, rect: Rect? = nil,
                          excluded: Set<String> = []) -> CGImage? {
        let cache = ElementItemsCache()
        let renderer = CGDisplayListRenderer(assets: store.map { StoreDisplayListAssets(store: $0) }, textDrawer: CoreTextBoxDrawer())
        let list = PageScene.displayList(page: page, elements: elements, cache: cache, excluded: excluded, visibleRect: rect)
        return PageRasterizer.render(list, rect: rect, scale: scale, renderer: renderer)
    }

    /// Renders only `elements` (transparent), cropped to `rect` (page points).
    func renderElements(_ elements: [Element], pageSize: Size, rect: Rect, scale: Double, key: String,
                        completion: @escaping (CGImage?) -> Void) {
        let token = claim(key)
        queue.async { [weak self] in
            guard let self, self.isCurrent(key, token) else { DispatchQueue.main.async { completion(nil) }; return }
            let list = PageScene.elementsList(size: pageSize, elements: elements, cache: self.cache)
            let image = PageRasterizer.render(list, rect: rect, scale: scale, renderer: self.renderer, opaque: false)
            DispatchQueue.main.async { completion(self.isCurrent(key, token) ? image : nil) }
        }
    }

    /// Element items computed on the render queue (warm-up after loading a page).
    func prepare(_ elements: [Element]) {
        queue.async { [weak self] in
            guard let self else { return }
            for e in elements { _ = self.cache.items(for: e) }
        }
    }

    func forget(_ ids: [String]) {
        queue.async { [weak self] in self?.cache.forget(ids) }
    }

    /// Forgets decoded assets (after an import replaced files, or on memory pressure).
    func resetAssets() {
        queue.async { [weak self] in
            guard let self else { return }
            self.assets = StoreDisplayListAssets(store: self.store)
            self.renderer = CGDisplayListRenderer(assets: self.assets, textDrawer: CoreTextBoxDrawer())
        }
    }

    // MARK: Covers and thumbnails

    /// A notebook cover at `width` points (height from the notebook's paper aspect), `scale` px/pt. `none` covers show
    /// the first page under the label.
    func renderCover(_ notebook: Notebook, firstPage: Page?, width: Double, scale: Double, key: String,
                     completion: @escaping (CGImage?) -> Void) {
        let token = claim(key)
        queue.async { [weak self] in
            guard let self, self.isCurrent(key, token) else { DispatchQueue.main.async { completion(nil) }; return }
            let image = self.coverImage(notebook, firstPage: firstPage, width: width, scale: scale)
            DispatchQueue.main.async { completion(self.isCurrent(key, token) ? image : nil) }
        }
    }

    private func coverImage(_ notebook: Notebook, firstPage: Page?, width: Double, scale: Double) -> CGImage? {
        let paper = firstPage?.paper ?? notebook.defaultPaper
        let size = CoverRenderer.coverSize(for: paper, width: width)
        var imageSize: Size?
        if notebook.cover.design == .photo, let id = notebook.cover.imageAssetId, let img = assets.image(assetId: id) {
            imageSize = Size(width: Double(img.width), height: Double(img.height))
        }
        var list = CoverRenderer.displayList(cover: notebook.cover, title: notebook.title, size: size, imageSize: imageSize)
        if notebook.cover.design == .none, let page = firstPage {
            // The first page, scaled to the cover, under the label.
            let elements = (try? store.elements(pageId: page.id)) ?? []
            let pageList = PageScene.displayList(page: page, elements: elements, cache: ElementItemsCache())
            let t = AffineTransform.scale(size.width / page.paper.width, size.height / page.paper.height)
            let scaled = DisplayListTransform.apply(t, to: pageList, size: size)
            var merged = scaled
            merged.layers[.content, default: []] += list.items
            list = merged
        }
        return PageRasterizer.render(list, scale: scale, renderer: renderer, opaque: false)
    }

    /// A page thumbnail `width` points wide.
    func renderThumbnail(pageId: String, width: Double, scale: Double, key: String, completion: @escaping (CGImage?) -> Void) {
        let token = claim(key)
        queue.async { [weak self] in
            guard let self, self.isCurrent(key, token) else { DispatchQueue.main.async { completion(nil) }; return }
            var image: CGImage?
            if let page = try? self.store.page(pageId) {
                let elements = (try? self.store.elements(pageId: pageId)) ?? []
                let list = PageScene.displayList(page: page, elements: elements, cache: self.cache)
                image = PageRasterizer.render(list, scale: scale * width / page.paper.width, renderer: self.renderer)
            }
            DispatchQueue.main.async { completion(self.isCurrent(key, token) ? image : nil) }
        }
    }

    /// Thumbnail of an in-memory page (the editor's sidebar: no database read).
    func renderThumbnail(page: Page, elements: [Element], width: Double, scale: Double, key: String,
                         completion: @escaping (CGImage?) -> Void) {
        let token = claim(key)
        queue.async { [weak self] in
            guard let self, self.isCurrent(key, token) else { DispatchQueue.main.async { completion(nil) }; return }
            let list = PageScene.displayList(page: page, elements: elements, cache: self.cache)
            let image = PageRasterizer.render(list, scale: scale * width / page.paper.width, renderer: self.renderer)
            DispatchQueue.main.async { completion(self.isCurrent(key, token) ? image : nil) }
        }
    }

    /// Paper-only preview (new-notebook sheet, paper pickers): synchronous, small.
    static func paperPreview(_ paper: PaperSpec, width: Double, scale: Double) -> CGImage? {
        var list = PaperGeometry.displayList(for: paper)
        list.size = paper.pageSize
        let renderer = CGDisplayListRenderer(assets: nil, textDrawer: nil)
        return PageRasterizer.render(list, scale: scale * width / paper.width, renderer: renderer)
    }

    /// Cover preview without a library (new-notebook sheet): synchronous.
    static func coverPreview(_ cover: CoverSpec, title: String, paper: PaperSpec, width: Double, scale: Double,
                             photo: CGImage? = nil) -> CGImage? {
        let size = CoverRenderer.coverSize(for: paper, width: width)
        let imageSize = photo.map { Size(width: Double($0.width), height: Double($0.height)) }
        let list = CoverRenderer.displayList(cover: cover, title: title, size: size, imageSize: imageSize)
        final class OneImage: DisplayListAssets {
            let image: CGImage?
            init(_ i: CGImage?) { image = i }
            func pdfPage(assetId: String, index: Int) -> CGPDFPage? { nil }
            func image(assetId: String) -> CGImage? { image }
        }
        let renderer = CGDisplayListRenderer(assets: OneImage(photo), textDrawer: CoreTextBoxDrawer())
        return PageRasterizer.render(list, scale: scale, renderer: renderer, opaque: false)
    }
}
