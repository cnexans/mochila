import LibretaCore
import Observation
import QuartzCore
import SwiftUI
import UIKit

/// UI state the UIKit canvas shares with the SwiftUI editor around it (selection menu position, hover chip, palettes
/// requested by the Pencil, sheets opened by keyboard shortcuts).
@MainActor
@Observable
final class PadEditorState {
    /// The selection box in the canvas view's coordinates (the floating menu goes above it); nil = no menu.
    var selectionRect: CGRect?
    /// Palettes requested by a Pencil double tap / squeeze.
    var showColors = false
    var showWidth = false
    var showToolPalette = false
    /// ⌘F, ⌥⌘N.
    var searchShown = false
    var addPageShown = false
    /// Where the last Pencil squeeze happened (canvas coordinates), for the tool palette.
    var paletteAnchor: CGPoint?
    @ObservationIgnored weak var canvas: PadCanvasView?
}

/// SwiftUI wrapper of the UIKit canvas.
struct PadCanvasRepresentable: UIViewRepresentable {
    let model: EditorModel
    let app: AppModel
    let settings: PadSettings
    let state: PadEditorState

    func makeUIView(context: Context) -> PadCanvasView {
        let view = PadCanvasView(model: model, app: app, settings: settings, state: state)
        state.canvas = view
        return view
    }

    func updateUIView(_ view: PadCanvasView, context: Context) {
        if view.model !== model { view.attach(model) }
        state.canvas = view
        view.toolChanged()
        view.applyTouchPolicy()
    }

    static func dismantleUIView(_ view: PadCanvasView, coordinator: ()) {
        view.tearDown()
    }
}

/// The scroll view of the pages: pinch zoom (25–800 %), one-finger pan (two fingers while fingers draw), keyboard
/// focus for the hardware shortcuts. A stroke in progress keeps the one-finger pan from starting.
final class CanvasScrollView: UIScrollView {
    weak var canvas: PadCanvasView?

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === panGestureRecognizer, let canvas, canvas.inputActive, recognizer.numberOfTouches < 2 {
            return false
        }
        // Palm rejection: the hand resting while the Pencil writes neither scrolls nor zooms the page under it.
        if recognizer === panGestureRecognizer || recognizer === pinchGestureRecognizer, let canvas,
           canvas.palm.pencilBusy(at: ProcessInfo.processInfo.systemUptime) {
            return false
        }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    override var canBecomeFirstResponder: Bool { true }

    // Space held on a hardware keyboard: «Mano» until released (key commands only report presses).
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let canvas, presses.contains(where: Self.isPlainSpace) {
            canvas.spaceKey(down: true)
            let rest = presses.filter { !Self.isPlainSpace($0) }
            if !rest.isEmpty { super.pressesBegan(rest, with: event) }
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: Self.isSpace) { canvas?.spaceKey(down: false) }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: Self.isSpace) { canvas?.spaceKey(down: false) }
        super.pressesCancelled(presses, with: event)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { canvas?.spaceKey(down: false) }
        return resigned
    }

    private static func isSpace(_ press: UIPress) -> Bool { press.key?.keyCode == .keyboardSpacebar }

    private static func isPlainSpace(_ press: UIPress) -> Bool {
        guard let key = press.key, key.keyCode == .keyboardSpacebar else { return false }
        return key.modifierFlags.intersection([.command, .alternate, .control, .shift]).isEmpty
    }

    override var keyCommands: [UIKeyCommand]? { canvas?.canvasKeyCommands }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        canvas?.canPerform(action) ?? super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) { canvas?.copySelection() }
    override func cut(_ sender: Any?) { canvas?.cutSelection() }
    override func paste(_ sender: Any?) { canvas?.paste() }
    override func delete(_ sender: Any?) { canvas?.model.deleteSelection() }
    override func selectAll(_ sender: Any?) { canvas?.model.selectAll() }
}

/// The iPad canvas (docs/APP_NOTES.md "Canvas (iPad)"): pages stacked vertically (`PageLayout`) inside a zooming
/// scroll view, one `PadPageView` per page near the visible area only, input for every tool (Pencil, finger in
/// «Dibujar con el dedo», trackpad/mouse), keyboard shortcuts, pasteboard, drag & drop.
final class PadCanvasView: UIView {
    private(set) var model: EditorModel
    let app: AppModel
    let settings: PadSettings
    let state: PadEditorState
    let scrollView = CanvasScrollView()
    let documentView = UIView()

    /// Selection handles on iPad: drawn at 14 pt, grabbed within 22 pt (fingers), rotate handle 37 pt above the box.
    static let handleSize = 14.0
    static let handleScale = 0.7
    static let handleTolerance = 22.0

    var pageViews: [String: PadPageView] = [:]
    var gesture: CanvasGesture = .none
    var textEditor: PadTextBoxEditor?
    let inkRecognizer = InkGestureRecognizer()
    let fingerTap = UITapGestureRecognizer()
    let fingerDoubleTap = UITapGestureRecognizer()
    let twoFingerTap = UITapGestureRecognizer()
    let threeFingerTap = UITapGestureRecognizer()
    let longPress = UILongPressGestureRecognizer()
    let hover = UIHoverGestureRecognizer()
    var editMenu: UIEditMenuInteraction?
    var menuPoint: (pageIndex: Int, point: Point)?
    var holdTimer: Timer?
    /// «Escritura a texto»: pending ink, recognition, gestures over typed text.
    lazy var handwriting: HandwritingSession = makeHandwritingSession()
    /// Palm rejection while the Pencil writes.
    var palm = PalmGuard()
    var lastEraserPreview: CFTimeInterval = 0
    var pendingInkEventTime: TimeInterval?
    private var detailWork: DispatchWorkItem?
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    /// Frame probe while the canvas scrolls or zooms (only with `LIBRETA_PERF_LOG`).
    private var motionLink: CADisplayLink?
    private var lastMotion: CFTimeInterval = 0
    private var lastMotionFrame: CFTimeInterval = 0
    private var didInitialScroll = false
    private var initialScrollFinished = false
    private var keyboardInset: CGFloat = 0
    /// While a selection is dragged: the touch in this view's coordinates (the auto-scroll moves the page under a
    /// still finger), the scroll's display link, and the page the drag started on (kept loaded however far it goes).
    var dragPoint: CGPoint = .zero
    var autoScrollLink: CADisplayLink?
    var lastAutoScroll: CFTimeInterval = 0
    var pinnedPageId: String?
    var lastAppliedPolicy: AppliedTouchPolicy?

    var magnification: Double { Double(scrollView.zoomScale) }
    var backing: Double { Double(window?.screen.scale ?? traitCollection.displayScale) }

    init(model: EditorModel, app: AppModel, settings: PadSettings, state: PadEditorState) {
        self.model = model
        self.app = app
        self.settings = settings
        self.state = state
        super.init(frame: .zero)
        backgroundColor = .clear
        model.canvas = self
        scrollView.canvas = self
        scrollView.delegate = self
        scrollView.minimumZoomScale = CGFloat(ZoomSteps.minimum)
        scrollView.maximumZoomScale = CGFloat(ZoomSteps.maximum)
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.keyboardDismissMode = .none
        scrollView.delaysContentTouches = false
        scrollView.backgroundColor = .clear
        scrollView.isAccessibilityElement = false
        scrollView.accessibilityIdentifier = PadAccessibilityID.canvasInput
        scrollView.accessibilityLabel = "Páginas de \(model.notebook.title)"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        documentView.backgroundColor = .clear
        documentView.isAccessibilityElement = false
        documentView.accessibilityIdentifier = AccessibilityID.canvas
        documentView.accessibilityContainerType = .semanticGroup
        documentView.accessibilityLabel = "Páginas de \(model.notebook.title)"
        scrollView.addSubview(documentView)
        updateDocumentSize()
        installInput()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    func tearDown() {
        holdTimer?.invalidate()
        displayLink?.invalidate()
        displayLink = nil
        motionLink?.invalidate()
        motionLink = nil
        if model.textSession != nil { finishTextEditing() }
        handwriting.flush()
    }

    func attach(_ newModel: EditorModel) {
        handwriting.cancel()
        model = newModel
        handwriting.model = newModel
        model.canvas = self
        for v in pageViews.values { v.removeFromSuperview() }
        pageViews = [:]
        didInitialScroll = false
        initialScrollFinished = false
        pagesDidChange()
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.focusCanvas() }
    }

    /// Makes the canvas the target of hardware-keyboard shortcuts (unless a text field is being typed in).
    func focusCanvas() {
        guard window != nil, textEditor == nil else { return }
        if !scrollView.isFirstResponder { scrollView.becomeFirstResponder() }
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        centerContent()
        if !didInitialScroll, scrollView.bounds.width > 10 {
            didInitialScroll = true
            let target = model.currentPageIndex
            let page = model.currentPage?.paper.pageSize ?? Size(width: 595, height: 842)
            let fit = ZoomSteps.fitWidth(pageWidth: page.width, viewWidth: Double(scrollView.bounds.width))
            scrollView.zoomScale = CGFloat(min(fit, 1.5))
            updateDocumentSize()
            model.zoom = magnification
            model.currentPageIndex = target
            scroll(toPage: target, animated: false)
            initialScrollFinished = true
            magnificationChanged(final: true)
        }
        visibleAreaChanged()
    }

    /// Document view size = the layout at zoom 1; the scroll view scales it.
    func updateDocumentSize() {
        let z = scrollView.zoomScale
        let size = model.layout.size
        documentView.bounds = CGRect(origin: .zero, size: size)
        documentView.center = CGPoint(x: size.width * z / 2, y: size.height * z / 2)
        scrollView.contentSize = CGSize(width: size.width * z, height: size.height * z)
        centerContent()
    }

    /// Pages narrower than the view stay centered.
    private func centerContent() {
        let side = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let insets = UIEdgeInsets(top: 0, left: side, bottom: keyboardInset, right: side)
        if scrollView.contentInset != insets { scrollView.contentInset = insets }
    }

    /// The visible part of the document (document points).
    var visibleDocumentRect: CGRect {
        let r = scrollView.convert(scrollView.bounds, to: documentView)
        return r.intersection(CGRect(origin: .zero, size: model.layout.size)).isNull ? r : r
    }

    func visibleAreaChanged() {
        updatePageViews()
        if initialScrollFinished, let d = model.layout.dominantIndex(in: visibleDocumentRect),
           case let i = model.visiblePageIndex(dominant: d), i != model.currentPageIndex, !model.gestureActive {
            model.currentPageIndex = i
        }
        scheduleDetail()
        updateOverlays()
    }

    private func updatePageViews() {
        let r = visibleDocumentRect
        guard r.height > 0, !model.pages.isEmpty else { return }
        let near = r.insetBy(dx: 0, dy: -r.height * 0.75)
        let keep = r.insetBy(dx: 0, dy: -r.height * 2.5)
        let wanted = model.layout.visibleIndices(in: near)
        var keepIds = Set<String>()
        for i in model.layout.visibleIndices(in: keep) where model.pages.indices.contains(i) { keepIds.insert(model.pages[i].id) }
        if let pinned = pinnedPageId { keepIds.insert(pinned) }
        for (id, v) in pageViews where !keepIds.contains(id) {
            v.removeFromSuperview()
            pageViews[id] = nil
        }
        for i in wanted where model.pages.indices.contains(i) {
            let page = model.pages[i]
            let v: PadPageView
            if let existing = pageViews[page.id] {
                v = existing
            } else {
                v = PadPageView(page: page, index: i)
                v.canvas = self
                v.updateResolution(zoom: magnification, screenScale: backing)
                pageViews[page.id] = v
                documentView.addSubview(v)
            }
            v.index = i
            v.updateAccessibility(total: model.pages.count)
            if let f = model.layout.frame(i), v.frame != f { v.frame = f }
            v.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        }
        if let sel = model.selection { pageViews[sel.pageId]?.setSelection(sel.geometry) }
        documentView.accessibilityElements = model.layout.visibleIndices(in: near).compactMap { i in
            model.pages.indices.contains(i) ? pageViews[model.pages[i].id] : nil
        }
    }

    func pageView(at index: Int) -> PadPageView? {
        guard model.pages.indices.contains(index) else { return nil }
        return pageViews[model.pages[index].id]
    }

    private func scheduleDetail() {
        detailWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.renderDetails() }
        detailWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func renderDetails() {
        guard !scrollView.isZooming, !scrollView.isZoomBouncing else { return }
        let r = visibleDocumentRect
        for v in pageViews.values {
            let inter = v.frame.intersection(r)
            let rect = inter.isNull || inter.isEmpty ? nil
                : Rect(x: Double(inter.minX - v.frame.minX), y: Double(inter.minY - v.frame.minY), w: Double(inter.width), h: Double(inter.height))
            v.renderDetail(model: model, visible: rect, magnification: magnification, backing: backing)
        }
    }

    func magnificationChanged(final: Bool) {
        model.zoom = magnification
        for v in pageViews.values {
            if final { v.updateResolution(zoom: magnification, screenScale: backing) }
            v.renderIfNeeded(model: model, magnification: magnification, backing: backing)
            if let s = model.selection, s.pageId == v.page.id { v.setSelection(s.geometry) }
        }
        if final { scheduleDetail() }
        updateOverlays()
    }

    func pageDidRender(_ view: PadPageView) {
        if let started = app.openStartedAt, view.index == model.currentPageIndex {
            PerfLog.record(.open, (CFAbsoluteTimeGetCurrent() - started) * 1000)
            PerfLog.flush()
            app.openStartedAt = nil
        }
    }

    // MARK: Zoom

    /// Zooms to `z` keeping `docPoint` (default: the visible center) where it is.
    func zoom(to z: Double, around docPoint: CGPoint? = nil, animated: Bool = false) {
        let target = CGFloat(ZoomSteps.clamp(z))
        let center = docPoint ?? CGPoint(x: visibleDocumentRect.midX, y: visibleDocumentRect.midY)
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        scrollView.zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                   width: size.width, height: size.height), animated: animated)
        if !animated { magnificationChanged(final: true) }
    }

    func zoomIn() { zoom(to: ZoomSteps.zoomIn(from: magnification)) }
    func zoomOut() { zoom(to: ZoomSteps.zoomOut(from: magnification)) }
    func actualSize() { zoom(to: 1) }

    func fitWidth() {
        guard let page = model.currentPage else { return }
        let index = model.currentPageIndex
        zoom(to: ZoomSteps.fitWidth(pageWidth: page.paper.width, viewWidth: Double(scrollView.bounds.width)))
        scroll(toPage: index, animated: false)
    }

    func fitPage() {
        guard let page = model.currentPage else { return }
        let index = model.currentPageIndex
        zoom(to: ZoomSteps.fitPage(pageSize: page.paper.pageSize, viewSize: scrollView.bounds.size))
        scroll(toPage: index, animated: false)
    }

    // MARK: Overlays (selection menu anchor, text editor position)

    func updateOverlays() {
        state.selectionRect = model.gestureActive ? nil : selectionRectInCanvas()
        positionTextEditor()
    }

    /// The selection box in this view's coordinates (nil when off screen).
    func selectionRectInCanvas() -> CGRect? {
        guard let sel = model.selection, let i = model.pageIndex(sel.pageId), let f = model.layout.frame(i) else { return nil }
        let b = sel.geometry.box
        let r = documentView.convert(CGRect(x: f.minX + b.x, y: f.minY + b.y, width: b.w, height: b.h), to: self)
        return r.intersects(bounds) ? r : nil
    }

    // MARK: Keyboard (on-screen)

    /// The keyboard's end frame (screen coordinates; it includes the «Listo» input accessory bar) becomes the
    /// scroll view's bottom inset, and the box being typed is kept above it. The editor screen lets the canvas run
    /// under the keyboard (`ignoresSafeArea(.keyboard)`), so the canvas alone accounts for it.
    @objc private func keyboardChanged(_ note: Notification) {
        guard let window, let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let hiding = note.name == UIResponder.keyboardWillHideNotification
        let overlap = hiding ? 0 : Self.keyboardOverlap(keyboard: convert(end, from: window.screen.coordinateSpace), view: bounds)
        guard abs(overlap - keyboardInset) > 0.5 else { return }
        keyboardInset = overlap
        centerContent()
        if overlap > 0 { ensureTextEditorVisible(animated: true) }
    }

    /// Height of the view's bottom that a keyboard frame (in the view's coordinates) covers; 0 for a floating or
    /// undocked keyboard that does not reach the bottom edge.
    static func keyboardOverlap(keyboard k: CGRect, view: CGRect) -> CGFloat {
        guard !k.isEmpty, k.intersects(view), k.maxY >= view.maxY - 1 else { return 0 }
        return max(0, view.maxY - k.minY)
    }

    /// Room kept between the box being typed (with its TeX error note) and the keyboard bar.
    static let textEditorMargin: CGFloat = 16

    /// Scrolls the least needed so the text box being typed — its whole frame, including the TeX error note under
    /// it — is above the keyboard (its accessory bar included) with `textEditorMargin` to spare; a box taller than
    /// the room left keeps its top line visible.
    func ensureTextEditorVisible(animated: Bool) {
        guard let editor = textEditor else { return }
        let offset = Self.offsetKeeping(editor.frame, visible: scrollView.bounds, insets: scrollView.adjustedContentInset,
                                        contentHeight: scrollView.contentSize.height, margin: Self.textEditorMargin)
        guard abs(offset - scrollView.contentOffset.y) > 0.5 else { return }
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: offset), animated: animated)
    }

    /// The vertical content offset that shows `target` (scroll view coordinates) inside the visible band (bounds
    /// minus the insets), moving as little as possible.
    static func offsetKeeping(_ target: CGRect, visible: CGRect, insets: UIEdgeInsets, contentHeight: CGFloat,
                              margin: CGFloat) -> CGFloat {
        let top = visible.minY + insets.top, bottom = visible.maxY - insets.bottom
        var y = visible.minY
        if target.maxY + margin > bottom { y += target.maxY + margin - bottom }
        if target.minY - margin < top + (y - visible.minY) { y = target.minY - margin - insets.top }
        let minY = -insets.top, maxY = max(minY, contentHeight + insets.bottom - visible.height)
        return min(max(y, minY), maxY)
    }

    // MARK: Frame probe and 120 Hz wet ink

    /// While a stroke is drawn a display link asks for the display's highest rate (120 Hz on ProMotion), and with
    /// `LIBRETA_PERF_LOG` it records input → frame latency and frame times.
    func inkDisplayLink(active: Bool) {
        if active {
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
                link.add(to: .main, forMode: .common)
                displayLink = link
                lastFrame = 0
            }
        } else {
            displayLink?.invalidate()
            displayLink = nil
            PerfLog.flush()
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard PerfLog.isEnabled else { return }
        if let t = pendingInkEventTime {
            PerfLog.record(.inkLatency, (link.targetTimestamp - t) * 1000)
            pendingInkEventTime = nil
        }
        if lastFrame > 0 { PerfLog.record(.frames, (link.timestamp - lastFrame) * 1000) }
        lastFrame = link.timestamp
    }

    /// With `LIBRETA_PERF_LOG`: the canvas moved (scroll, zoom). A display link records the time between frames
    /// until 0.3 s after the last movement (CA12's pan/zoom budget, checked by `PerformancePadUITests`).
    func noteMotion() {
        guard PerfLog.isEnabled else { return }
        lastMotion = CACurrentMediaTime()
        if motionLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(motionTick(_:)))
            link.add(to: .main, forMode: .common)
            motionLink = link
            lastMotionFrame = 0
        }
    }

    @objc private func motionTick(_ link: CADisplayLink) {
        if CACurrentMediaTime() - lastMotion > 0.3, !scrollView.isDragging, !scrollView.isZooming, !scrollView.isDecelerating {
            link.invalidate()
            motionLink = nil
            PerfLog.flush()
            return
        }
        if lastMotionFrame > 0 { PerfLog.record(.frames, (link.timestamp - lastMotionFrame) * 1000) }
        lastMotionFrame = link.timestamp
    }

    /// Center of the visible part of page `index`, in its coordinates.
    func visibleCenter(on index: Int) -> Point? {
        guard let f = model.layout.frame(index) else { return nil }
        let inter = f.intersection(visibleDocumentRect)
        guard !inter.isNull, !inter.isEmpty else { return nil }
        return Point(Double(inter.midX - f.minX), Double(inter.midY - f.minY))
    }
}

// MARK: - UIScrollViewDelegate

extension PadCanvasView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { documentView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        visibleAreaChanged()
        noteMotion()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        noteMotion()
        centerContent()
        model.zoom = magnification
        updatePageViews()
        updateOverlays()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        magnificationChanged(final: true)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scheduleDetail() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scheduleDetail() }
    }
}

// MARK: - EditorCanvas

extension PadCanvasView: EditorCanvas {
    func pagesDidChange() {
        updateDocumentSize()
        let live = Dictionary(uniqueKeysWithValues: model.pages.enumerated().map { ($1.id, $0) })
        for (id, v) in pageViews {
            if let i = live[id] {
                v.index = i
                v.update(page: model.pages[i])
                v.contentChanged()
                if let f = model.layout.frame(i) { v.frame = f }
            } else {
                v.removeFromSuperview()
                pageViews[id] = nil
            }
        }
        updatePageViews()
        updateOverlays()
    }

    func pageContentDidChange(_ pageId: String) {
        guard let v = pageViews[pageId] else { return }
        v.contentChanged()
        v.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        scheduleDetail()
    }

    func selectionDidChange() {
        for v in pageViews.values {
            v.setSelection(model.selection?.pageId == v.page.id ? model.selection?.geometry : nil)
        }
        updateOverlays()
    }

    func scroll(toPage index: Int, animated: Bool) {
        guard let f = model.layout.frame(index) else { return }
        let z = scrollView.zoomScale
        let maxY = max(0, scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height)
        let y = min(max(0, (f.minY - PageLayout.margin) * z), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: animated)
        visibleAreaChanged()
    }
}
