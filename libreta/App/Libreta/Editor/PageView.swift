import AppKit
import LibretaCore
import QuartzCore

/// One page of the canvas (docs/APP_NOTES.md "Canvas"). Its bounds are the page in points (y down); the scroll
/// view's magnification scales it. Layers, bottom to top:
///
/// - `baseLayer`: the committed page (paper, background, every element) rendered off the main thread by
///   `RenderService` at the zoom's resolution (capped), kept until a newer render replaces it;
/// - `detailLayer`: at high zoom, the visible part rendered at full resolution;
/// - `pendingLayer`: strokes just committed, shown until the base render that contains them arrives (no flicker);
/// - `previewLayer`: the lasso selection while it is dragged (rendered once, moved with a layer transform);
/// - `wetLayer`: the stroke being drawn (vector, updated on every input event);
/// - `overlayLayer`: lasso path, selection box and handles, eraser cursor.
final class PageView: NSView {
    private(set) var page: Page
    var index: Int
    weak var canvas: CanvasDocumentView?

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

    /// Content version the base image shows, and the version wanted.
    private(set) var renderedVersion = -1
    private(set) var renderedScale = 0.0
    var wantedVersion = 0
    /// Elements left out of the base render (being edited, dragged or erased).
    private(set) var excluded: Set<String> = []
    /// Preview of an eraser gesture: the elements as they would be after it.
    private var previewElements: [Element]?
    private var detailRect: Rect?
    /// The last detail request (visible rect and zoom), to redo it when exclusions or previews change.
    private var detailRequest: (rect: Rect?, magnification: Double, backing: Double)?

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    init(page: Page, index: Int) {
        self.page = page
        self.index = index
        super.init(frame: NSRect(x: 0, y: 0, width: page.paper.width, height: page.paper.height))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.backgroundColor = CGDisplayListRenderer.cgColor(PaperPalette.colors(for: page.paper.color).paper)
        root.shadowColor = CGColor(gray: 0, alpha: 1)
        root.shadowOpacity = 0.14
        root.shadowRadius = 5
        root.shadowOffset = CGSize(width: 0, height: 2)
        root.masksToBounds = false
        let noAnimation: [String: CAAction] = ["contents": NSNull(), "path": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                               "transform": NSNull(), "hidden": NSNull(), "frame": NSNull(), "opacity": NSNull(),
                                               "fillColor": NSNull(), "strokeColor": NSNull(), "sublayers": NSNull()]
        for l in [baseLayer, detailLayer, pendingLayer, previewContainer, previewImageLayer, wetLayer, wetHighlighterLayer,
                  lassoLayer, selectionLayer, handlesLayer, cursorLayer] {
            l.actions = noAnimation
        }
        baseLayer.contentsGravity = .resize
        detailLayer.contentsGravity = .resize
        previewImageLayer.contentsGravity = .resize
        // Highlighter ink blends like the page's highlighter layer: multiply, normal on «Negra» paper (also while
        // drawing; `InkLayers.setWet` keeps it in step with the page).
        InkLayers.setBlend(PageRenderer.highlighterBlend(page: page), on: wetHighlighterLayer)
        previewContainer.anchorPoint = .zero
        previewContainer.addSublayer(previewImageLayer)
        lassoLayer.fillColor = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 0.06)
        lassoLayer.strokeColor = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 1)
        lassoLayer.lineDashPattern = [5, 4]
        selectionLayer.fillColor = nil
        selectionLayer.strokeColor = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 1)
        selectionLayer.lineDashPattern = [6, 4]
        handlesLayer.fillColor = CGColor(gray: 1, alpha: 1)
        handlesLayer.strokeColor = CGColor(srgbRed: 0.17, green: 0.35, blue: 0.76, alpha: 1)
        cursorLayer.fillColor = CGColor(gray: 0.5, alpha: 0.12)
        cursorLayer.strokeColor = CGColor(gray: 0.3, alpha: 0.8)
        for l in [baseLayer, detailLayer, pendingLayer, shimmerLayer, previewContainer, wetHighlighterLayer, wetLayer, lassoLayer,
                  selectionLayer, handlesLayer, cursorLayer] {
            root.addSublayer(l)
        }
        wetGrain.frame = CGRect(x: 0, y: 0, width: page.paper.width, height: page.paper.height)
        layoutLayers()
        updateEdge()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        updateAccessibility(total: 0)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func updateAccessibility(total: Int) {
        setAccessibilityLabel("Página \(index + 1) de \(max(total, index + 1))")
        setAccessibilityIdentifier(AccessibilityID.page(index + 1))
    }

    /// The page changed (paper, background, size): keep the view, re-render.
    func update(page newPage: Page) {
        let sizeChanged = newPage.paper.pageSize != page.paper.pageSize
        page = newPage
        if sizeChanged { setFrameSize(NSSize(width: page.paper.width, height: page.paper.height)) }
        layer?.backgroundColor = CGDisplayListRenderer.cgColor(PaperPalette.colors(for: page.paper.color).paper)
        layoutLayers()
        updateEdge()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateEdge()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateEdge()
    }

    /// The page's edge: a soft shadow plus a hairline border (stronger in dark mode and on «Negra» paper, where the
    /// shadow alone cannot be seen against the dark canvas). `PageEdge` decides the values (shared with iPad).
    func updateEdge(magnification: Double? = nil) {
        guard let root = layer else { return }
        // Outside a window (tests) the view's appearance would ask NSApp, which may not exist.
        let dark = window != nil && effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let edge = PageEdge.style(paper: page.paper.color, darkAppearance: dark)
        root.borderColor = edge.border
        root.borderWidth = CGFloat(0.5 / max(magnification ?? canvas?.magnification ?? 1, 0.1))
        root.shadowOpacity = Float(edge.shadowOpacity)
    }

    private func layoutLayers() {
        let b = CGRect(x: 0, y: 0, width: page.paper.width, height: page.paper.height)
        for l in [baseLayer, pendingLayer, wetLayer, wetHighlighterLayer, lassoLayer, selectionLayer, handlesLayer, cursorLayer] {
            l.frame = b
        }
        previewContainer.bounds = b
        previewContainer.position = .zero
        layer?.shadowPath = CGPath(rect: b, transform: nil)
        wetGrain.frame = b
    }

    // MARK: Rendering

    /// Pixels per point wanted for the base image at `magnification`.
    static func baseScale(magnification: Double, backing: Double, page: Page) -> Double {
        let wanted = max(0.25, magnification * backing)
        let maxScale = (PageRasterizer.maxPixels / 2 / max(page.paper.width * page.paper.height, 1)).squareRoot()
        return min(wanted, maxScale, 6)
    }

    /// Requests a base render when the content version or the wanted resolution changed.
    func renderIfNeeded(model: EditorModel, magnification: Double, backing: Double, force: Bool = false) {
        let scale = Self.baseScale(magnification: magnification, backing: backing, page: page)
        let scaleOff = renderedScale == 0 || scale > renderedScale * 1.25 || scale < renderedScale * 0.6
        guard force || renderedVersion != wantedVersion || scaleOff else { return }
        requestBase(model: model, scale: scale)
    }

    private func requestBase(model: EditorModel, scale: Double) {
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

    /// Full-resolution render of `rect` (page points) when the base image is coarser than the screen.
    func renderDetail(model: EditorModel, visible rect: Rect?, magnification: Double, backing: Double) {
        detailRequest = (rect, magnification, backing)
        let full = magnification * backing
        guard let rect, full > renderedScale * 1.15 else {
            detailLayer.contents = nil
            detailRect = nil
            return
        }
        let pageRect = Rect(x: 0, y: 0, w: page.paper.width, h: page.paper.height)
        let r = Self.intersect(rect.outsetBy(max(rect.w, rect.h) * 0.15), pageRect)
        guard r.w > 1, r.h > 1 else { detailLayer.contents = nil; return }
        var elements = previewElements ?? model.elements(page.id)
        if !excluded.isEmpty { elements = elements.filter { !excluded.contains($0.id) } }
        let request = RenderService.PageRequest(page: page, elements: elements, rect: r, scale: full)
        let version = wantedVersion
        model.render.render(request, key: "detail.\(page.id)") { [weak self] image in
            guard let self, let image, version == self.wantedVersion else { return }
            self.detailLayer.frame = CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
            self.detailLayer.contents = image
            self.detailRect = r
        }
    }

    static func intersect(_ a: Rect, _ b: Rect) -> Rect {
        let x0 = max(a.minX, b.minX), y0 = max(a.minY, b.minY), x1 = min(a.maxX, b.maxX), y1 = min(a.maxY, b.maxY)
        return Rect(x: x0, y: y0, w: max(0, x1 - x0), h: max(0, y1 - y0))
    }

    /// Content changed: the next base render must show it. The detail tile is stale now.
    func contentChanged() {
        wantedVersion += 1
        detailLayer.contents = nil
    }

    var hasBaseImage: Bool { baseLayer.contents != nil }

    private func baseDidUpdate() {
        // The committed strokes and the dragged selection are in the base image now.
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

    /// Drops rendered images (the page scrolled far away).
    func releaseImages() {
        baseLayer.contents = nil
        detailLayer.contents = nil
        renderedVersion = -1
        renderedScale = 0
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
    /// typed in, the eraser's preview), the old tile must go at once (else it shows a ghost of the selection, hides
    /// the eraser preview or doubles the text being edited) and is rendered again with the change.
    private func invalidateDetail() {
        detailLayer.contents = nil
        detailRect = nil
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

    /// Shows the stroke being drawn.
    func setWet(path: CGPath?, paint: Paint?) {
        InkLayers.setWet(path: path, paint: paint, page: page, wet: wetLayer, highlighter: wetHighlighterLayer, grain: wetGrain,
                         resolution: (canvas?.magnification ?? 1) * (canvas?.backing ?? 2))
    }

    /// Keeps a just-committed stroke visible until the base render containing it arrives.
    func addPending(path: CGPath, paint: Paint) {
        pendingLayer.addSublayer(InkLayers.pending(path: path, paint: paint, page: page, frame: bounds, contentsScale: 1,
                                                   actions: ["path": NSNull(), "contents": NSNull()],
                                                   resolution: (canvas?.magnification ?? 1) * (canvas?.backing ?? 2)))
    }

    // MARK: Lasso and selection

    func setLasso(_ points: [Point]?) {
        guard let points, points.count > 1 else { lassoLayer.path = nil; return }
        let p = CGMutablePath()
        p.addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
        p.closeSubpath()
        lassoLayer.lineWidth = 1.5 / max(canvas?.magnification ?? 1, 0.1)
        lassoLayer.lineDashPattern = [NSNumber(value: 5 / max(canvas?.magnification ?? 1, 0.1)),
                                      NSNumber(value: 4 / max(canvas?.magnification ?? 1, 0.1))]
        lassoLayer.path = p
    }

    /// Draws the selection box (optionally transformed by an ongoing drag) and its handles.
    func setSelection(_ geometry: SelectionGeometry?, transform: AffineTransform = .identity, showHandles: Bool = true) {
        guard let geometry else {
            selectionLayer.path = nil
            handlesLayer.path = nil
            return
        }
        let zoom = max(canvas?.magnification ?? 1, 0.1)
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
        let size = SelectionGeometry.handleSize / zoom
        for h in SelectionGeometry.Handle.allCases {
            let p = transform.apply(geometry.position(h, zoom: zoom))
            let r = CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)
            if h == .rotate {
                handles.addEllipse(in: r)
                let top = transform.apply(Point(b.center.x, b.minY))
                handles.move(to: CGPoint(x: top.x, y: top.y))
                handles.addLine(to: CGPoint(x: p.x, y: p.y + size / 2))
            } else {
                handles.addRoundedRect(in: r, cornerWidth: 2 / zoom, cornerHeight: 2 / zoom)
            }
        }
        handlesLayer.lineWidth = 1.5 / zoom
        handlesLayer.path = handles
    }

    private var previewAwaitingCommit = false

    /// Starts the drag preview: `image` holds the selected elements rendered for `rect` (page points).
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

    /// The gesture ended: keep the preview until the next base render (which contains the moved elements).
    func endPreview(committed: Bool) {
        if committed {
            previewAwaitingCommit = true
        } else {
            previewContainer.isHidden = true
            previewImageLayer.contents = nil
        }
    }

    // MARK: Eraser cursor

    func setCursor(center: Point?, radius: Double) {
        guard let center else { cursorLayer.path = nil; return }
        cursorLayer.lineWidth = 1 / max(canvas?.magnification ?? 1, 0.1)
        cursorLayer.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius),
                                  transform: nil)
    }
}
