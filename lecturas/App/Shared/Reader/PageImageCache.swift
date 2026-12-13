import CoreGraphics
import CoreImage
import Foundation
import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// Renders PDF pages to bitmaps off the main thread (docs/SPEC.md «Reader»: neighbours ±2 pre-rendered) with its own
/// `CGPDFDocument` (CoreGraphics documents are not shared across threads), caching by page and width bucket. «Página
/// oscura» (D24) inverts with the hue rotated 180°.
final class PageImageCache: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.lecturas.render", qos: .userInitiated)
    private let document: CGPDFDocument?
    private let cache = NSCache<NSString, CGImage>()
    private var inFlight: [String: [(CGImage?) -> Void]] = [:]
    private let lock = NSLock()
    private static let ciContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    init(url: URL) {
        document = CGPDFDocument(url as CFURL)
        cache.totalCostLimit = 360 * 1024 * 1024
    }

    /// Width buckets keep re-renders few while resizing / zooming. Whole-page bitmaps stop at `maxWholePage` pixels
    /// wide (≈ 26 MB for a letter page): past it, zoom shows that bitmap under a sharp tile of just the visible region
    /// (`renderRegion`, `PageBitmap`). Review round 1: whole pages up to 6000 px took ≈ 190 MB each and 2 GB at 800 %.
    static let maxWholePage = 2700

    static func bucket(_ px: Int) -> Int {
        let steps = [160, 240, 360, 480, 640, 800, 1000, 1200, 1500, 1800, 2200, maxWholePage]
        return steps.first { $0 >= px } ?? maxWholePage
    }

    private func key(_ page: Int, _ w: Int, _ dark: Bool) -> String { "\(page)-\(w)-\(dark ? 1 : 0)" }

    func cached(page: Int, pixelWidth: Int, dark: Bool) -> CGImage? {
        cache.object(forKey: key(page, Self.bucket(pixelWidth), dark) as NSString)
    }

    /// The best cached image of a page (any width), for an instant placeholder.
    func anyCached(page: Int, dark: Bool) -> CGImage? {
        for w in [1200, 1000, 800, 1500, 640, 1800, 480, 2200, 360, 240, 160] {
            if let i = cache.object(forKey: key(page, w, dark) as NSString) { return i }
        }
        return nil
    }

    /// Renders (or returns) page `page` at about `pixelWidth`; `done` on the main queue.
    func image(page: Int, pixelWidth: Int, dark: Bool, done: @escaping (CGImage?) -> Void) {
        let w = Self.bucket(pixelWidth)
        let k = key(page, w, dark)
        if let i = cache.object(forKey: k as NSString) { done(i); return }
        lock.lock()
        if inFlight[k] != nil { inFlight[k]!.append(done); lock.unlock(); return }
        inFlight[k] = [done]
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            let img = self.render(page: page, width: w, dark: dark)
            if let img { self.cache.setObject(img, forKey: k as NSString, cost: img.bytesPerRow * img.height) }
            self.lock.lock()
            let waiters = self.inFlight.removeValue(forKey: k) ?? []
            self.lock.unlock()
            DispatchQueue.main.async { waiters.forEach { $0(img) } }
        }
    }

    func prefetch(pages: [Int], pixelWidth: Int, dark: Bool) {
        for p in pages { image(page: p, pixelWidth: pixelWidth, dark: dark) { _ in } }
    }

    /// Synchronous render (thumbnails, tests).
    func render(page: Int, width: Int, dark: Bool) -> CGImage? {
        guard let doc = document, let p = doc.page(at: page) else { return nil }
        let box = p.getBoxRect(.cropBox)
        let rot = ((Int(p.rotationAngle) % 360) + 360) % 360
        let pw = rot == 90 || rot == 270 ? box.height : box.width
        let ph = rot == 90 || rot == 270 ? box.width : box.height
        guard pw > 0, ph > 0 else { return nil }
        let h = max(1, Int((CGFloat(width) * ph / pw).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: h))
        // y-down context for LibretaCore's page drawing.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.setShouldSmoothFonts(false)
        CGDisplayListRenderer.drawPDFPage(p, in: Rect(x: 0, y: 0, w: Double(width), h: Double(h)), context: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return dark ? Self.darken(img) : img
    }

    /// Renders `region` (pixels, y down) of page `page` drawn `pageWidth` pixels wide: the zoomed page's visible part,
    /// at full resolution whatever the zoom. `done` on the main queue; a newer request for the same `slot` replaces an
    /// older one still waiting (scrolling asks often).
    func region(page: Int, pageWidth: Int, region: CGRect, dark: Bool, slot: String, done: @escaping (CGImage?) -> Void) {
        lock.lock()
        let token = (regionTokens[slot] ?? 0) + 1
        regionTokens[slot] = token
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stale = self.regionTokens[slot] != token
            self.lock.unlock()
            let img = stale ? nil : self.renderRegion(page: page, pageWidth: pageWidth, region: region, dark: dark)
            DispatchQueue.main.async { if !stale { done(img) } }
        }
    }
    private var regionTokens: [String: Int] = [:]

    /// Synchronous region render (see `region`).
    func renderRegion(page: Int, pageWidth: Int, region: CGRect, dark: Bool) -> CGImage? {
        guard let doc = document, let p = doc.page(at: page) else { return nil }
        let box = p.getBoxRect(.cropBox)
        let rot = ((Int(p.rotationAngle) % 360) + 360) % 360
        let pw = rot == 90 || rot == 270 ? box.height : box.width
        let ph = rot == 90 || rot == 270 ? box.width : box.height
        guard pw > 0, ph > 0, pageWidth > 0 else { return nil }
        let fullH = CGFloat(pageWidth) * ph / pw
        let r = region.integral.intersection(CGRect(x: 0, y: 0, width: CGFloat(pageWidth), height: fullH))
        guard r.width >= 1, r.height >= 1, r.width * r.height <= 40_000_000 else { return nil }
        guard let ctx = CGContext(data: nil, width: Int(r.width), height: Int(r.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: r.width, height: r.height))
        // y-down, with the region's top-left at the origin.
        ctx.translateBy(x: 0, y: r.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        ctx.interpolationQuality = .high
        ctx.setShouldSmoothFonts(false)
        CGDisplayListRenderer.drawPDFPage(p, in: Rect(x: 0, y: 0, w: Double(pageWidth), h: Double(fullH)), context: ctx)
        guard let img = ctx.makeImage() else { return nil }
        return dark ? Self.darken(img) : img
    }

    static func darken(_ img: CGImage) -> CGImage? {
        let ci = CIImage(cgImage: img)
        guard let inv = CIFilter(name: "CIColorInvert") else { return img }
        inv.setValue(ci, forKey: kCIInputImageKey)
        guard let hue = CIFilter(name: "CIHueAdjust") else { return img }
        hue.setValue(inv.outputImage, forKey: kCIInputImageKey)
        hue.setValue(Double.pi, forKey: kCIInputAngleKey)
        guard let out = hue.outputImage else { return img }
        return ciContext.createCGImage(out, from: ci.extent)
    }

    func removeAll() { cache.removeAllObjects() }
}

/// The reader's zoom viewport: its coordinate space (the page area) and size, so a zoomed page can work out which part
/// of it is on screen.
enum ZoomViewport {
    static let space = "lecturas.zoomViewport"
}

private struct ZoomViewportSizeKey: EnvironmentKey {
    static let defaultValue: CGSize? = nil
}

extension EnvironmentValues {
    /// The size of the `ZoomViewport.space` coordinate space (nil outside the reader's page area).
    var zoomViewportSize: CGSize? {
        get { self[ZoomViewportSizeKey.self] }
        set { self[ZoomViewportSizeKey.self] = newValue }
    }
}

/// A PDF page bitmap that loads at the size it is shown (keeps the previous image while a sharper one renders). Past
/// `PageImageCache.maxWholePage` pixels (zoomed in) the whole-page bitmap stays at that width and the visible region is
/// drawn on top at full resolution, re-rendered when scrolling settles.
struct PageBitmap: View {
    let cache: PageImageCache
    let page: Int
    let size: CGSize
    var dark: Bool
    /// Thumbnails do not count as the reader's first page on screen (perf marks).
    var thumbnail = false
    @Environment(\.displayScale) private var scale
    @Environment(\.zoomViewportSize) private var viewport
    @State private var image: CGImage?
    @State private var shownPage = 0
    /// The sharp tile: its image and where it goes (view points of this page).
    @State private var tile: (image: CGImage, rect: CGRect, page: Int, width: CGFloat)?
    @State private var tileWork: DispatchWorkItem?

    private var pixelWidth: Int { Int(size.width * max(scale, 1)) }
    private var needsTiles: Bool { !thumbnail && pixelWidth > PageImageCache.maxWholePage }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(dark ? Color(hex: 0x1E1E20) : Color.white)
            if let image, shownPage == page {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).antialiased(true)
            }
            if needsTiles, let t = tile, t.page == page, abs(t.width - size.width) < 0.5 {
                Image(decorative: t.image, scale: max(scale, 1)).resizable().interpolation(.high)
                    .frame(width: t.rect.width, height: t.rect.height)
                    .offset(x: t.rect.minX, y: t.rect.minY)
            }
        }
        .frame(width: size.width, height: size.height)
        .background {
            if needsTiles, viewport != nil {
                GeometryReader { g in
                    Color.clear
                        .onAppear { scheduleTile(g.frame(in: .named(ZoomViewport.space))) }
                        .onChange(of: g.frame(in: .named(ZoomViewport.space))) { _, f in scheduleTile(f) }
                }
            }
        }
        // One element per page (its label and identifier are set by the page view).
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .onAppear(perform: load)
        .onChange(of: page) { _, _ in load() }
        .onChange(of: size) { _, _ in load() }
        .onChange(of: dark) { _, _ in tile = nil; load() }
        .onDisappear { tileWork?.cancel(); tile = nil }
    }

    private func load() {
        let px = pixelWidth
        if !needsTiles { tile = nil }
        if let i = cache.cached(page: page, pixelWidth: px, dark: dark) { image = i; shownPage = page; shown(); return }
        if shownPage != page, let i = cache.anyCached(page: page, dark: dark) { image = i; shownPage = page }
        let p = page
        cache.image(page: p, pixelWidth: px, dark: dark) { img in
            guard p == page, let img else { return }
            image = img
            shownPage = p
            shown()
        }
    }

    private func shown() { if !thumbnail { PerfMarks.pageShown() } }

    /// The visible part of the page (its frame in the viewport space ∩ the viewport), rendered sharp once scrolling
    /// pauses (120 ms).
    private func scheduleTile(_ frame: CGRect) {
        tileWork?.cancel()
        guard needsTiles, let vp = viewport else { return }
        let visible = frame.intersection(CGRect(origin: .zero, size: vp))
        guard !visible.isNull, visible.width >= 1, visible.height >= 1 else { return }
        // In page view points, grown a little so small scrolls stay sharp.
        let local = visible.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: -64, dy: -64)
            .intersection(CGRect(origin: .zero, size: size)).integral
        if let t = tile, t.page == page, abs(t.width - size.width) < 0.5, t.rect.contains(visible.offsetBy(dx: -frame.minX, dy: -frame.minY)) {
            return
        }
        let s = max(scale, 1), p = page, w = size.width, dark = dark
        let work = DispatchWorkItem {
            let px = CGRect(x: local.minX * s, y: local.minY * s, width: local.width * s, height: local.height * s)
            cache.region(page: p, pageWidth: Int((w * s).rounded()), region: px, dark: dark, slot: "\(p)") { img in
                guard let img, p == page, abs(w - size.width) < 0.5 else { return }
                tile = (img, local, p, w)
            }
        }
        tileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
}
