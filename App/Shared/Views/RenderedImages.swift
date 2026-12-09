import CoreGraphics
import LibretaCore
import SwiftUI

/// Rendered images kept across view updates (library covers, thumbnails), by key.
@MainActor
final class RenderedImageCache {
    static let shared = RenderedImageCache()
    private let cache = NSCache<NSString, CGImageBox>()
    init() { cache.countLimit = 600 }

    final class CGImageBox { let image: CGImage; init(_ i: CGImage) { image = i } }

    func image(_ key: String) -> CGImage? { cache.object(forKey: key as NSString)?.image }
    func store(_ image: CGImage, _ key: String) { cache.setObject(CGImageBox(image), forKey: key as NSString) }
}

/// The scale images are rendered at (2 = Retina).
enum DisplayScale {
    static var current: Double {
        #if os(macOS)
        return Double(NSScreen.main?.backingScaleFactor ?? 2)
        #else
        return Double(UITraitCollection.current.displayScale > 0 ? UITraitCollection.current.displayScale : 2)
        #endif
    }
}

/// A notebook cover rendered by the core (`CoverRenderer`), cached by notebook state.
struct NotebookCoverView: View {
    let notebook: Notebook
    let firstPage: Page?
    let width: Double
    let service: RenderService?
    @State private var image: CGImage?

    private var key: String {
        "cover|\(notebook.id)|\(notebook.updatedAt)|\(notebook.title)|\(notebook.cover.design.rawValue)|\(notebook.cover.color)|\(notebook.cover.showTitle)|\(width)"
    }

    var height: Double { CoverRenderer.coverSize(for: firstPage?.paper ?? notebook.defaultPaper, width: width).height }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: DisplayScale.current)
                    .resizable()
                    .interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(Theme.color(hex: notebook.cover.color).opacity(0.85))
            }
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(0.18), radius: 5, x: 0, y: 3)
        .task(id: key) { await load() }
    }

    private func load() async {
        if let cached = RenderedImageCache.shared.image(key) { image = cached; return }
        guard let service else { return }
        let k = key
        let rendered: CGImage? = await withCheckedContinuation { cont in
            service.renderCover(notebook, firstPage: firstPage, width: width, scale: DisplayScale.current, key: k) { cont.resume(returning: $0) }
        }
        if let rendered {
            RenderedImageCache.shared.store(rendered, k)
            image = rendered
        }
    }
}

/// A page thumbnail (search results, trash, editor sidebar).
struct PageThumbnailView: View {
    let pageId: String
    let aspect: Double
    let width: Double
    /// Changes when the page changes (forces a new render).
    let version: String
    let service: RenderService?
    var page: Page?
    var elements: [Element]?
    @State private var image: CGImage?

    private var key: String { "thumb|\(pageId)|\(version)|\(width)" }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: DisplayScale.current).resizable().interpolation(.high)
            } else {
                Rectangle().fill(Color.white.opacity(0.9))
            }
        }
        .frame(width: width, height: width * aspect)
        .task(id: key) { await load() }
    }

    private func load() async {
        if let cached = RenderedImageCache.shared.image(key) { image = cached; return }
        guard let service else { return }
        let k = key
        let rendered: CGImage? = await withCheckedContinuation { cont in
            if let page, let elements {
                service.renderThumbnail(page: page, elements: elements, width: width, scale: DisplayScale.current, key: k) { cont.resume(returning: $0) }
            } else {
                service.renderThumbnail(pageId: pageId, width: width, scale: DisplayScale.current, key: k) { cont.resume(returning: $0) }
            }
        }
        if let rendered {
            RenderedImageCache.shared.store(rendered, k)
            image = rendered
        }
    }
}

/// A small paper swatch (template pickers): the core's paper geometry.
struct PaperSwatchView: View {
    let paper: PaperSpec
    let width: Double

    var body: some View {
        let height = width * paper.height / max(paper.width, 1)
        Group {
            if let img = Self.image(paper, width: width) {
                Image(decorative: img, scale: DisplayScale.current).resizable()
            } else {
                Rectangle().fill(Color.white)
            }
        }
        .frame(width: width, height: height)
    }

    @MainActor static func image(_ paper: PaperSpec, width: Double) -> CGImage? {
        let key = "paper|\(paper.template.rawValue)|\(paper.color.rawValue)|\(paper.width)|\(paper.height)|\(paper.margin)|\(width)"
        if let c = RenderedImageCache.shared.image(key) { return c }
        guard let img = RenderService.paperPreview(paper, width: width, scale: DisplayScale.current) else { return nil }
        RenderedImageCache.shared.store(img, key)
        return img
    }
}
