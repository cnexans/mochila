import LibretaCore
import QuartzCore
import UIKit

/// One page of the iPad canvas (docs/APP_NOTES.md "Canvas (iPad)"). Its bounds are the page in points (y down); the
/// scroll view's zoom scales it. Layers, bottom to top (as on macOS):
///
/// - `baseLayer`: the committed page rendered off the main thread by `RenderService` at the zoom's resolution
///   (capped), kept until a newer render replaces it (no flicker);
/// - `detailLayer`: at high zoom, the visible part rendered at full screen resolution;
/// - `pendingLayer`: strokes just committed, as vector paths, until the base render that contains them arrives;
/// - `previewContainer`: the lasso selection while it is dragged (rendered once, moved with a layer transform);
/// - `wetHighlighterLayer` / `wetLayer`: the stroke being drawn (vector path of the core's outline, updated on every
///   touch event; the highlighter layer multiplies);
/// - overlays: lasso path, selection box and handles, eraser and hover cursors.
///
/// Vector layers are re-rasterized at the zoom's resolution (`updateResolution`), so ink stays crisp at 800 %.
final class PadPageView: UIView {
    private(set) var page: Page
    var index: Int
    weak var canvas: PadCanvasView?

    let baseLayer = CALayer()
    let detailLayer = CALayer()
    let pendingLayer = CALayer()
    let previewContainer = CALayer()
    let previewImageLayer = CALayer()
    let wetLayer = CAShapeLayer()
    let wetHighlighterLayer = CAShapeLayer()
    let lassoLayer = CAShapeLayer()
    let selectionLayer = CAShapeLayer()
    let handlesLayer = CAShapeLayer()
    let cursorLayer = CAShapeLayer()
    /// Shimmer over handwriting being recognized («Escritura a texto»).
    let shimmerLayer = ShimmerLayer()
    /// Pencil grain of the wet stroke (tiles made as the stroke grows).
    let wetGrain = WetGrainMask()
    /// The last detail request (visible rect and zoom), to redo it when exclusions or previews change.
    private var detailRequest: (rect: Rect?, magnification: Double, backing: Double)?

    private(set) var renderedVersion = -1
    private(set) var renderedScale = 0.0
    var wantedVersion = 0
    private(set) var excluded: Set<String> = []
    private var previewElements: [Element]?
    private var previewAwaitingCommit = false
    private var zoom: Double = 1

    private static let noAnimation: [String: CAAction] = [
        "contents": NSNull(), "path": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(),
        "hidden": NSNull(), "frame": NSNull(), "opacity": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(),
        "sublayers": NSNull(), "contentsScale": NSNull(), "lineWidth": NSNull(), "lineDashPattern": NSNull(),
    ]

    init(page: Page, index: Int) {
        self.page = page
        self.index = index
        super.init(frame: CGRect(x: 0, y: 0, width: page.paper.width, height: page.paper.height))
        isUserInteractionEnabled = false
        let root = layer
        root.actions = Self.noAnimation
        root.backgroundColor = CGDisplayListRenderer.cgColor(PaperPalette.colors(for: page.paper.color).paper)
        root.shadowColor = CGColor(gray: 0, alpha: 1)
        root.shadowOpacity = 0.14
        root.shadowRadius = 5
        root.shadowOffset = CGSize(width: 0, height: 2)
        root.masksToBounds = false
        for l in allLayers { l.actions = Self.noAnimation }
        baseLayer.contentsGravity = .resize
        detailLayer.contentsGravity = .resize
        previewImageLayer.contentsGravity = .resize
        // Highlighter ink blends like the page's highlighter layer: multiply, normal on «Negra» paper (also while
        // drawing; `InkLayers.setWet` keeps it in step with the page).
        InkLayers.setBlend(PageRenderer.highlighterBlend(page: page), on: wetHighlighterLayer)
        previewContainer.anchorPoint = .zero
        previewContainer.addSublayer(previewImageLayer)
        let blue = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 1)
        lassoLayer.fillColor = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 0.06)
        lassoLayer.strokeColor = blue
        selectionLayer.fillColor = nil
        selectionLayer.strokeColor = blue
        handlesLayer.fillColor = CGColor(gray: 1, alpha: 1)
        handlesLayer.strokeColor = blue
        cursorLayer.fillColor = CGColor(gray: 0.5, alpha: 0.12)
        cursorLayer.strokeColor = CGColor(gray: 0.3, alpha: 0.8)
        for l in [baseLayer, detailLayer, pendingLayer, shimmerLayer, previewContainer, wetHighlighterLayer, wetLayer, lassoLayer,
                  selectionLayer, handlesLayer, cursorLayer] {
            root.addSublayer(l)
        }
        layoutLayers()
        updateEdge()
        isAccessibilityElement = true
        accessibilityTraits = .image
        updateAccessibility(total: 0)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var allLayers: [CALayer] {
        [baseLayer, detailLayer, pendingLayer, previewContainer, previewImageLayer, wetLayer, wetHighlighterLayer,
         lassoLayer, selectionLayer, handlesLayer, cursorLayer]
    }

    private var vectorLayers: [CAShapeLayer] { [wetLayer, wetHighlighterLayer, lassoLayer, selectionLayer, handlesLayer, cursorLayer] }

    func updateAccessibility(total: Int) {
        accessibilityLabel = "Página \(index + 1) de \(max(total, index + 1))"
        accessibilityIdentifier = AccessibilityID.page(index + 1)
    }

    /// The page changed (paper, background, size): keep the view, re-render.
    func update(page newPage: Page) {
        let sizeChanged = newPage.paper.pageSize != page.paper.pageSize
        page = newPage
        if sizeChanged { bounds.size = CGSize(width: page.paper.width, height: page.paper.height) }
        layer.backgroundColor = CGDisplayListRenderer.cgColor(PaperPalette.colors(for: page.paper.color).paper)
        layoutLayers()
        updateEdge()
    }


    /// The page's edge: shadow plus a hairline border (`PageEdge`; stronger in dark mode and on «Negra» paper).
    private var observesAppearance = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !observesAppearance {
            observesAppearance = true
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PadPageView, _: UITraitCollection) in view.updateEdge() }
        }
        updateEdge()
    }

    func updateEdge() {
        // Outside a window (tests) the trait collection is not asked: it would reach for the screen.
        let dark = window != nil && traitCollection.userInterfaceStyle == .dark
        let edge = PageEdge.style(paper: page.paper.color, darkAppearance: dark)
        layer.borderColor = edge.border
        layer.borderWidth = CGFloat(0.5 / zoom)
        layer.shadowOpacity = Float(edge.shadowOpacity)
    }

    private func layoutLayers() {
        let b = CGRect(x: 0, y: 0, width: page.paper.width, height: page.paper.height)
        for l in [baseLayer, pendingLayer, wetLayer, wetHighlighterLayer, lassoLayer, selectionLayer, handlesLayer, cursorLayer] {
            l.frame = b
        }
        previewContainer.bounds = b
        previewContainer.position = .zero
        layer.shadowPath = CGPath(rect: b, transform: nil)
        wetGrain.frame = b
    }

    /// Vector layers draw at the zoom's resolution (else CAShapeLayer content is scaled up and blurs).
    func updateResolution(zoom: Double, screenScale: Double) {
        self.zoom = max(zoom, 0.01)
        let scale = CGFloat(min(max(zoom * screenScale, 1), 16))
        for l in vectorLayers + [pendingLayer] where abs(l.contentsScale - scale) > 0.01 {
            l.contentsScale = scale
        }
        for l in pendingLayer.sublayers ?? [] { l.contentsScale = scale }
        updateEdge()
    }

    // MARK: Rendering

    static func baseScale(magnification: Double, backing: Double, page: Page) -> Double {
        let wanted = max(0.25, magnification * backing)
        let maxScale = (PageRasterizer.maxPixels / 2 / max(page.paper.width * page.paper.height, 1)).squareRoot()
        return min(wanted, maxScale, 6)
    }

    func renderIfNeeded(model: EditorModel, magnification: Double, backing: Double, force: Bool = false) {
        let scale = Self.baseScale(magnification: magnification, backing: backing, page: page)
        let scaleOff = renderedScale == 0 || scale > renderedScale * 1.25 || scale < renderedScale * 0.6
        guard force || renderedVersion != wantedVersion || scaleOff else { return }
        let version = wantedVersion
        var elements = previewElements ?? model.elements(page.id)
        if !excluded.isEmpty { elements = elements.filter { !excluded.contains($0.id) } }
        let request = RenderService.PageRequest(page: page, elements: elements, scale: scale)
        model.render.render(request, key: "base.\(page.id)") { [weak self] image in
            guard let self, let image else { return }
            self.baseLayer.contents = image
            self.renderedVersion = version
            self.renderedScale = scale
            self.baseDidUpdate()
        }
    }

    func renderDetail(model: EditorModel, visible rect: Rect?, magnification: Double, backing: Double) {
        detailRequest = (rect, magnification, backing)
        let full = magnification * backing
        guard let rect, full > renderedScale * 1.15 else {
            detailLayer.contents = nil
            return
        }
        let pageRect = Rect(x: 0, y: 0, w: page.paper.width, h: page.paper.height)
        let r = Self.intersect(rect.outsetBy(max(rect.w, rect.h) * 0.15), pageRect)
        guard r.w > 1, r.h > 1 else { detailLayer.contents = nil; return }
        var elements = previewElements ?? model.elements(page.id)
        if !excluded.isEmpty { elements = elements.filter { !excluded.contains($0.id) } }
        let request = RenderService.PageRequest(page: page, elements: elements, rect: r, scale: min(full, 12))
        let version = wantedVersion
        model.render.render(request, key: "detail.\(page.id)") { [weak self] image in
            guard let self, let image, version == self.wantedVersion else { return }
            self.detailLayer.frame = CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
            self.detailLayer.contents = image
        }
    }

    static func intersect(_ a: Rect, _ b: Rect) -> Rect {
        let x0 = max(a.minX, b.minX), y0 = max(a.minY, b.minY), x1 = min(a.maxX, b.maxX), y1 = min(a.maxY, b.maxY)
        return Rect(x: x0, y: y0, w: max(0, x1 - x0), h: max(0, y1 - y0))
    }

    func contentChanged() {
        wantedVersion += 1
        detailLayer.contents = nil
    }

    var hasBaseImage: Bool { baseLayer.contents != nil }

    private func baseDidUpdate() {
        if renderedVersion == wantedVersion {
            pendingLayer.sublayers = nil
            if previewAwaitingCommit {
                previewAwaitingCommit = false
                previewContainer.isHidden = true
                previewImageLayer.contents = nil
            }
        }
        canvas?.pageDidRender(self)
    }

    // MARK: Exclusions and previews

    func setExcluded(_ ids: Set<String>) {
        guard ids != excluded else { return }
        excluded = ids
        wantedVersion += 1
        invalidateDetail()
    }

    func setEraserPreview(_ elements: [Element]?) {
        previewElements = elements
        wantedVersion += 1
        invalidateDetail()
    }

    /// The detail tile sits above the base render: when what is drawn changes (elements left out while dragged or
    /// typed in, the eraser's preview) the old tile goes at once (no ghost of the selection, no hidden eraser
    /// preview, no doubled text under the editor) and is rendered again with the change.
    private func invalidateDetail() {
        detailLayer.contents = nil
        if let model = canvas?.model, let d = detailRequest {
            renderDetail(model: model, visible: d.rect, magnification: d.magnification, backing: d.backing)
        }
    }

    /// True while a detail tile is shown (tests).
    var hasDetail: Bool { detailLayer.contents != nil }

    // MARK: Handwriting

    /// Shimmer over ink being recognized (nil hides it).
    func setRecognizing(_ rect: Rect?) { shimmerLayer.show(rect) }

    // MARK: Wet ink

    func setWet(path: CGPath?, paint: Paint?) {
        InkLayers.setWet(path: path, paint: paint, page: page, wet: wetLayer, highlighter: wetHighlighterLayer, grain: wetGrain,
                         resolution: Double(wetLayer.contentsScale))
    }

    /// True while a wet stroke is shown (tests).
    var hasWetInk: Bool { wetLayer.path != nil || wetHighlighterLayer.path != nil }

    func addPending(path: CGPath, paint: Paint) {
        pendingLayer.addSublayer(InkLayers.pending(path: path, paint: paint, page: page, frame: bounds, contentsScale: wetLayer.contentsScale,
                                                   actions: Self.noAnimation, resolution: Double(wetLayer.contentsScale)))
    }

    // MARK: Lasso and selection

    func setLasso(_ points: [Point]?) {
        guard let points, points.count > 1 else { lassoLayer.path = nil; return }
        let p = CGMutablePath()
        p.addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
        p.closeSubpath()
        lassoLayer.lineWidth = 1.5 / zoom
        lassoLayer.lineDashPattern = [NSNumber(value: 5 / zoom), NSNumber(value: 4 / zoom)]
        lassoLayer.path = p
    }

    func setSelection(_ geometry: SelectionGeometry?, transform: AffineTransform = .identity, showHandles: Bool = true) {
        guard let geometry else {
            selectionLayer.path = nil
            handlesLayer.path = nil
            return
        }
        let b = geometry.box
        let corners = [Point(b.minX, b.minY), Point(b.maxX, b.minY), Point(b.maxX, b.maxY), Point(b.minX, b.maxY)].map(transform.apply)
        let box = CGMutablePath()
        box.addLines(between: corners.map { CGPoint(x: $0.x, y: $0.y) })
        box.closeSubpath()
        selectionLayer.lineWidth = 1.5 / zoom
        selectionLayer.lineDashPattern = [NSNumber(value: 6 / zoom), NSNumber(value: 4 / zoom)]
        selectionLayer.path = box
        guard showHandles else { handlesLayer.path = nil; return }
        let handles = CGMutablePath()
        let size = PadCanvasView.handleSize / zoom
        for h in SelectionGeometry.Handle.allCases {
            let p = transform.apply(geometry.position(h, zoom: zoom * PadCanvasView.handleScale))
            let r = CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)
            if h == .rotate {
                handles.addEllipse(in: r)
                let top = transform.apply(Point(b.center.x, b.minY))
                handles.move(to: CGPoint(x: top.x, y: top.y))
                handles.addLine(to: CGPoint(x: p.x, y: p.y + size / 2))
            } else {
                handles.addRoundedRect(in: r, cornerWidth: 3 / zoom, cornerHeight: 3 / zoom)
            }
        }
        handlesLayer.lineWidth = 1.5 / zoom
        handlesLayer.path = handles
    }

    func beginPreview(image: CGImage?, rect: Rect) {
        previewAwaitingCommit = false
        previewImageLayer.frame = CGRect(x: rect.x, y: rect.y, width: rect.w, height: rect.h)
        previewImageLayer.contents = image
        previewContainer.transform = CATransform3DIdentity
        previewContainer.isHidden = false
    }

    func setPreviewImage(_ image: CGImage?) { previewImageLayer.contents = image }

    func movePreview(_ t: AffineTransform) {
        previewContainer.transform = CATransform3DMakeAffineTransform(t.cgAffineTransform)
    }

    func endPreview(committed: Bool) {
        if committed {
            previewAwaitingCommit = true
        } else {
            previewContainer.isHidden = true
            previewImageLayer.contents = nil
        }
    }

    // MARK: Cursors

    /// Eraser circle (while erasing) or the hover tip (Pencil above the screen): `fill` = the tool's color.
    func setCursor(center: Point?, radius: Double, fill: CGColor? = nil) {
        guard let center else { cursorLayer.path = nil; return }
        cursorLayer.lineWidth = 1 / zoom
        cursorLayer.fillColor = fill ?? CGColor(gray: 0.5, alpha: 0.12)
        cursorLayer.strokeColor = fill.map { $0.copy(alpha: 0.9) ?? $0 } ?? CGColor(gray: 0.3, alpha: 0.8)
        cursorLayer.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius),
                                  transform: nil)
    }

    var cursorShown: Bool { cursorLayer.path != nil }
}
