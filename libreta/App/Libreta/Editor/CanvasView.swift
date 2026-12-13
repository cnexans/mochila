import AppKit
import LibretaCore
import QuartzCore
import SwiftUI

/// SwiftUI wrapper of the AppKit canvas.
struct CanvasRepresentable: NSViewRepresentable {
    let model: EditorModel
    let app: AppModel

    func makeNSView(context: Context) -> CanvasHostView {
        let host = CanvasHostView(model: model, app: app)
        return host
    }

    func updateNSView(_ view: CanvasHostView, context: Context) {
        if view.model !== model { view.attach(model) }
        view.documentView.toolChanged()
    }
}

/// Clip view that centers the pages horizontally when they are narrower than the window.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width {
            r.origin.x = (doc.frame.width - r.width) / 2
        }
        return r
    }
}

/// The scroll view: continuous vertical scroll, trackpad pinch and ⌘-scroll zoom (25–800 %).
final class CanvasScrollView: NSScrollView {
    weak var canvas: CanvasDocumentView?

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.phase == [] || event.phase == .changed || event.momentumPhase == [] {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
            guard delta != 0, let doc = documentView else { return }
            let point = doc.convert(event.locationInWindow, from: nil)
            let target = ZoomSteps.clamp(Double(magnification) * (1 + Double(delta)))
            setMagnification(CGFloat(target), centeredAt: point)
            canvas?.magnificationChanged(final: true)
            return
        }
        super.scrollWheel(with: event)
    }
}

/// Hosts the scroll view, the floating selection menu and the frame probe.
final class CanvasHostView: NSView {
    private(set) var model: EditorModel
    let app: AppModel
    let scrollView = CanvasScrollView()
    let documentView: CanvasDocumentView
    private var menuHost: NSHostingView<SelectionMenuView>?
    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var interacting = 0

    init(model: EditorModel, app: AppModel) {
        self.model = model
        self.app = app
        documentView = CanvasDocumentView(model: model, app: app)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(named: "Desk")?.cgColor
        scrollView.contentView = CenteringClipView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = CGFloat(ZoomSteps.minimum)
        scrollView.maxMagnification = CGFloat(ZoomSteps.maximum)
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = documentView
        scrollView.canvas = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        documentView.host = self
        scrollView.contentView.postsBoundsChangedNotifications = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        nc.addObserver(self, selector: #selector(liveStart), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(liveEnd), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(liveStart), name: NSScrollView.willStartLiveMagnifyNotification, object: scrollView)
        nc.addObserver(self, selector: #selector(magnifyEnd), name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
        setAccessibilityElement(false)
        updateBackground()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// A new editor in this canvas: the document view drops its pages and the next layout pass scrolls to the
    /// editor's current page (`hostDidLayout`; nothing else would ask for a layout, so the old page stayed on screen).
    func attach(_ model: EditorModel) {
        self.model = model
        documentView.attach(model)
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor(srgbHex: dark ? 0x121213 : 0xE6E3DD).cgColor
    }

    override func layout() {
        super.layout()
        documentView.hostDidLayout()
        positionMenu()
    }

    @objc private func boundsChanged() {
        documentView.visibleAreaChanged()
        positionMenu()
        noteActivity()
    }

    @objc private func liveStart() { beginInteraction() }
    @objc private func liveEnd() { endInteraction(); documentView.scrollEnded() }
    @objc private func magnifyEnd() { endInteraction(); documentView.magnificationChanged(final: true) }

    // MARK: Frame probe (make perf-ui)

    /// With `LIBRETA_PERF_LOG` set, a display link runs while the view scrolls, zooms or inks and records the time
    /// between frames (a blocked main thread shows up as long intervals). Stops 0.3 s after the last activity.
    private var lastActivity: CFTimeInterval = 0

    func beginInteraction() {
        interacting += 1
        noteActivity()
    }

    func endInteraction() {
        interacting = max(0, interacting - 1)
        noteActivity()
    }

    func noteActivity() {
        guard PerfLog.isEnabled else { return }
        lastActivity = CACurrentMediaTime()
        if displayLink == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastFrame = 0
        } else if displayLink?.isPaused == true {
            lastFrame = 0
            displayLink?.isPaused = false
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        documentView.displayTick(link)
        if interacting == 0, CACurrentMediaTime() - lastActivity > 0.3 {
            link.isPaused = true
            lastFrame = 0
            PerfLog.flush()
            return
        }
        if lastFrame > 0 {
            PerfLog.record(.frames, (link.timestamp - lastFrame) * 1000)
        }
        lastFrame = link.timestamp
    }

    /// Display link used by the wet-ink latency probe while drawing.
    func inkProbe(active: Bool) {
        guard PerfLog.isEnabled else { return }
        if active { beginInteraction() } else { endInteraction() }
    }

    // MARK: Selection menu

    func selectionChanged() {
        positionMenu()
    }

    func positionMenu() {
        guard let sel = model.selection, !model.gestureActive, let rect = documentView.selectionRectInHost() else {
            menuHost?.removeFromSuperview()
            menuHost = nil
            return
        }
        let view = SelectionMenuView(model: model, app: app, host: self)
        if let menuHost {
            menuHost.rootView = view
        } else {
            let h = NSHostingView(rootView: view)
            h.setAccessibilityIdentifier(AccessibilityID.selectionMenu)
            addSubview(h)
            menuHost = h
        }
        guard let menuHost else { return }
        let size = menuHost.fittingSize
        var x = rect.midX - size.width / 2
        var y = rect.minY - size.height - 34
        if y < 8 { y = rect.maxY + 12 }
        x = min(max(8, x), bounds.width - size.width - 8)
        y = min(max(8, y), bounds.height - size.height - 8)
        menuHost.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        _ = sel
    }

    override var isFlipped: Bool { true }
}

/// The document view: pages stacked vertically (PageLayout), input handling for every tool, keyboard shortcuts,
/// pasteboard and drag & drop. Page views exist only for the pages near the visible area (a 300-page notebook
/// opens with two or three).
final class CanvasDocumentView: NSView {
    /// The canvas of the window (menu commands and the SwiftUI bars call it).
    static weak var current: CanvasDocumentView?
    private(set) var model: EditorModel
    let app: AppModel
    weak var host: CanvasHostView?
    private var pageViews: [String: PageView] = [:]
    private var gesture: Gesture = .none
    private var textEditor: TextBoxEditor?
    private var detailWork: DispatchWorkItem?
    private var holdTimer: Timer?
    /// «Escritura a texto»: pending ink, recognition, gestures over typed text.
    private(set) lazy var handwriting: HandwritingSession = makeHandwritingSession()
    private var didInitialScroll = false
    private var initialScrollFinished = false
    private var trackingArea: NSTrackingArea?
    private var pendingInkEventTime: TimeInterval?
    private var lastEraserPreview: CFTimeInterval = 0
    /// While a selection is dragged: the pointer (window coordinates) and ⇧, for the auto-scroll that moves the page
    /// under a still pointer; the page the drag started on stays loaded however far it scrolls.
    private var dragWindowPoint: CGPoint = .zero
    private var dragConstrain = false
    private var autoScrollTimer: Timer?
    private var lastAutoScroll: CFTimeInterval = 0
    private var pinnedPageId: String?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var magnification: Double { Double(enclosingScrollView?.magnification ?? 1) }
    var backing: Double { Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) }

    init(model: EditorModel, app: AppModel) {
        self.model = model
        self.app = app
        super.init(frame: NSRect(origin: .zero, size: model.layout.size))
        wantsLayer = true
        model.canvas = self
        CanvasDocumentView.current = self
        registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType(Lasso.pasteboardType)])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Páginas de \(model.notebook.title)")
        setAccessibilityIdentifier(AccessibilityID.canvas)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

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
        claimKeyboardFocus()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        claimKeyboardFocus()
        // Space released in another app never reaches us: a Space-held «Mano» ends when the window stops being key.
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    @objc private func windowResignedKey() { endTemporaryHand() }

    /// Makes the canvas the first responder as soon as a notebook is shown, so the tool shortcuts (B F P M H E L T,
    /// ← →, ⌫) work before the page was ever clicked (round 3: pressing H right after opening did nothing). Never
    /// takes the keyboard from a text field or text view that is still on screen (title, search, a text box).
    func claimKeyboardFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, Self.mayTakeFocus(from: window.firstResponder, in: window) else { return }
            window.makeFirstResponder(self)
        }
    }

    /// True when `responder` holds no typing: nothing, the window, a view that is not text, or a text view that
    /// left the window (the library's search field after the notebook replaced it).
    static func mayTakeFocus(from responder: NSResponder?, in window: NSWindow) -> Bool {
        guard let responder, responder !== window else { return true }
        guard let text = responder as? NSText else { return true }
        return text.window !== window || text.superview == nil
    }

    // MARK: Layout and visible pages

    func hostDidLayout() {
        if !didInitialScroll, let clip = enclosingScrollView?.contentView, clip.bounds.width > 10 {
            didInitialScroll = true
            // Zooming and resizing below scroll the view: keep the page to open (search result, last page read).
            let target = model.currentPageIndex
            frame.size = model.layout.size
            let page = model.currentPage?.paper.pageSize ?? Size(width: 595, height: 842)
            let fit = ZoomSteps.fitWidth(pageWidth: page.width, viewWidth: Double(enclosingScrollView!.frame.width))
            enclosingScrollView?.magnification = CGFloat(min(fit, 1.5))
            model.zoom = magnification
            model.currentPageIndex = target
            scroll(toPage: target, animated: false)
            initialScrollFinished = true
            visibleAreaChanged()
        }
    }

    private var visibleRect0: CGRect { enclosingScrollView?.documentVisibleRect ?? visibleRect }

    func visibleAreaChanged() {
        updatePageViews()
        let r = visibleRect0
        if initialScrollFinished, let d = model.layout.dominantIndex(in: r), case let i = model.visiblePageIndex(dominant: d),
           i != model.currentPageIndex, !model.gestureActive {
            model.currentPageIndex = i
        }
        scheduleDetail()
    }

    private func updatePageViews() {
        let r = visibleRect0
        guard r.height > 0 else { return }
        let near = r.insetBy(dx: 0, dy: -r.height * 0.75)
        let keep = r.insetBy(dx: 0, dy: -r.height * 2.5)
        let wanted = model.layout.visibleIndices(in: near)
        let keepRange = model.layout.visibleIndices(in: keep)
        var keepIds = Set<String>()
        for i in keepRange { keepIds.insert(model.pages[i].id) }
        if let pinned = pinnedPageId { keepIds.insert(pinned) }
        for (id, v) in pageViews where !keepIds.contains(id) {
            v.removeFromSuperview()
            pageViews[id] = nil
        }
        for i in wanted {
            let page = model.pages[i]
            let v: PageView
            if let existing = pageViews[page.id] {
                v = existing
            } else {
                v = PageView(page: page, index: i)
                v.canvas = self
                pageViews[page.id] = v
                addSubview(v, positioned: .below, relativeTo: textEditor)
            }
            v.index = i
            v.updateAccessibility(total: model.pages.count)
            if let f = model.layout.frame(i), v.frame != f { v.frame = f }
            v.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        }
        if let sel = model.selection { pageViews[sel.pageId]?.setSelection(sel.geometry) }
    }

    func pageView(at index: Int) -> PageView? {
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
        let r = visibleRect0
        for v in pageViews.values {
            let inter = v.frame.intersection(r)
            let rect = inter.isNull || inter.isEmpty ? nil
                : Rect(x: Double(inter.minX - v.frame.minX), y: Double(inter.minY - v.frame.minY), w: Double(inter.width), h: Double(inter.height))
            v.renderDetail(model: model, visible: rect, magnification: magnification, backing: backing)
        }
    }

    func scrollEnded() { scheduleDetail() }

    func magnificationChanged(final: Bool) {
        model.zoom = magnification
        for v in pageViews.values {
            v.updateEdge(magnification: magnification)
            v.renderIfNeeded(model: model, magnification: magnification, backing: backing)
            if let s = model.selection, s.pageId == v.page.id { v.setSelection(s.geometry) }
        }
        if final { scheduleDetail() }
        host?.positionMenu()
    }

    func pageDidRender(_ view: PageView) {
        if let started = app.openStartedAt, view.index == model.currentPageIndex {
            PerfLog.record(.open, (CFAbsoluteTimeGetCurrent() - started) * 1000)
            PerfLog.flush()
            app.openStartedAt = nil
        }
    }

    func displayTick(_ link: CADisplayLink) {
        if let t = pendingInkEventTime {
            PerfLog.record(.inkLatency, (link.targetTimestamp - t) * 1000)
            pendingInkEventTime = nil
        }
    }

    // MARK: Zoom

    func zoom(to z: Double, around docPoint: CGPoint? = nil) {
        guard let sv = enclosingScrollView else { return }
        host?.beginInteraction()
        let center = docPoint ?? CGPoint(x: visibleRect0.midX, y: visibleRect0.midY)
        sv.setMagnification(CGFloat(ZoomSteps.clamp(z)), centeredAt: center)
        magnificationChanged(final: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.host?.endInteraction() }
    }

    func zoomIn() { zoom(to: ZoomSteps.zoomIn(from: magnification)) }
    func zoomOut() { zoom(to: ZoomSteps.zoomOut(from: magnification)) }

    func fitWidth() {
        guard let sv = enclosingScrollView, let page = model.currentPage else { return }
        zoom(to: ZoomSteps.fitWidth(pageWidth: page.paper.width, viewWidth: Double(sv.frame.width)))
        scroll(toPage: model.currentPageIndex, animated: false)
    }

    func fitPage() {
        guard let sv = enclosingScrollView, let page = model.currentPage else { return }
        zoom(to: ZoomSteps.fitPage(pageSize: page.paper.pageSize, viewSize: sv.frame.size))
        scroll(toPage: model.currentPageIndex, animated: false)
    }

    func actualSize() { zoom(to: 1) }

    // MARK: Gestures

    private enum Gesture {
        case none
        case ink(InkGesture)
        case erase(pageIndex: Int, path: [Point])
        case lasso(pageIndex: Int, points: [Point], start: Point, moved: Bool)
        case selection(SelectionDrag)
        case pan(start: CGPoint, origin: CGPoint)
    }

    private struct InkGesture {
        var pageIndex: Int
        var style: StrokeStyle
        var stabilizer: InkStabilizer
        var startTimestamp: TimeInterval
        var seed: UInt64
        var fitted: FittedShape?
        var shapeStart: Point
        var lastTime: Double = 0
    }

    private struct SelectionDrag {
        var pageIndex: Int
        var hit: SelectionGeometry.Hit
        var start: Point
        var transform: AffineTransform = .identity
        var targetIndex: Int
        var moved = false
    }

    private func pageIndex(at docPoint: CGPoint) -> Int? { model.layout.pageIndex(at: docPoint) }

    private func pagePoint(_ docPoint: CGPoint, _ index: Int) -> Point { model.layout.pagePoint(docPoint, page: index) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let doc = convert(event.locationInWindow, from: nil)
        if model.textSession != nil {
            finishTextEditing()
            if model.tools.tool == .text { return }
        }
        // «Mano»: the drag only scrolls (no selection grab, no double-click editing, nothing created).
        if model.tools.tool.navigatesOnly {
            beginPan(event)
            return
        }
        let index = pageIndex(at: doc)
        // Double click on a text box edits it (any tool).
        if event.clickCount == 2, let i = index {
            let p = pagePoint(doc, i)
            if let e = model.tapTarget(pageId: model.pages[i].id, at: p, tolerance: 2 / magnification), case .text = e.content {
                beginTextEditing(elementId: e.id, pageIndex: i)
                return
            }
        }
        // The selection is grabbed first (move, scale, rotate), whatever the tool.
        if let sel = model.selection, let si = model.pageIndex(sel.pageId) {
            let p = pagePoint(doc, si)
            if let hit = sel.geometry.hit(p, zoom: magnification) {
                beginSelectionDrag(pageIndex: si, hit: hit, start: p)
                return
            }
        }
        if event.modifierFlags.contains(.option) || event.buttonNumber == 2 {
            beginPan(event)
            return
        }
        guard let i = index else {
            model.clearSelection()
            return
        }
        let p = pagePoint(doc, i)
        let tool = model.tools.tool
        switch tool {
        case .eraser:
            model.clearSelection()
            model.gestureActive = true
            gesture = .erase(pageIndex: i, path: [p])
            updateEraser(pageIndex: i, path: [p], final: false)
        case .lasso:
            gesture = .lasso(pageIndex: i, points: [p], start: p, moved: false)
            model.clearSelection()
        case .text:
            if let e = model.tapTarget(pageId: model.pages[i].id, at: p, tolerance: 2 / magnification), case .text = e.content {
                beginTextEditing(elementId: e.id, pageIndex: i)
            } else {
                model.clearSelection()
                model.beginNewText(pageId: model.pages[i].id, at: p)
                showTextEditor()
            }
        default:
            // A pen tap on a text box or image selects it (finishInk); anything longer inks.
            model.clearSelection()
            if tool == .handwriting { handwriting.penDown(pageId: model.pages[i].id, at: p) }
            beginInk(event: event, pageIndex: i, point: p)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let doc = convert(event.locationInWindow, from: nil)
        switch gesture {
        case .none:
            break
        case .ink(var g):
            addInkSample(&g, event: event, doc: doc)
            gesture = .ink(g)
        case .erase(let i, var path):
            path.append(pagePoint(doc, i))
            gesture = .erase(pageIndex: i, path: path)
            updateEraser(pageIndex: i, path: path, final: false)
        case .lasso(let i, var points, let start, _):
            let p = pagePoint(doc, i)
            if let last = points.last, last.distance(to: p) < 0.5 / magnification { return }
            points.append(p)
            let moved = start.distance(to: p) > 3 / magnification
            gesture = .lasso(pageIndex: i, points: points, start: start, moved: moved)
            let shape = model.tools.lassoMode == .rectangle ? Lasso.rectangle(from: start, to: p) : points
            pageView(at: i)?.setLasso(shape)
        case .selection(var d):
            dragWindowPoint = event.locationInWindow
            dragConstrain = event.modifierFlags.contains(.shift)
            updateSelectionDrag(&d, doc: doc, constrain: dragConstrain)
            gesture = .selection(d)
            if d.hit == .inside {
                updateDropTarget()
                updateAutoScroll()
            }
        case .pan(let start, let origin):
            NSCursor.closedHand.set()
            guard let clip = enclosingScrollView?.contentView else { return }
            let dx = (event.locationInWindow.x - start.x) / CGFloat(magnification)
            let dy = (event.locationInWindow.y - start.y) / CGFloat(magnification)
            clip.scroll(to: CGPoint(x: origin.x - dx, y: origin.y + dy))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let doc = convert(event.locationInWindow, from: nil)
        let g = gesture
        gesture = .none
        switch g {
        case .none:
            break
        case .pan:
            host?.endInteraction()
            scrollEnded()
            window?.invalidateCursorRects(for: self)
            if model.tools.tool.navigatesOnly { NSCursor.openHand.set() }
        case .ink(var ink):
            addInkSample(&ink, event: event, doc: doc)
            finishInk(ink)
        case .erase(let i, let path):
            model.gestureActive = false
            updateEraser(pageIndex: i, path: path, final: true)
        case .lasso(let i, let points, let start, let moved):
            pageView(at: i)?.setLasso(nil)
            let pageId = model.pages[i].id
            if !moved {
                // A click with the lasso selects what is under it (strokes included).
                if model.tapSelect(pageId: pageId, at: start, tolerance: 6 / magnification, includeStrokes: true) == nil {
                    model.clearSelection()
                }
            } else {
                let end = points.last ?? start
                let polygon = model.tools.lassoMode == .rectangle ? Lasso.rectangle(from: start, to: end) : points
                model.select(pageId: pageId, polygon: polygon)
            }
        case .selection(let d):
            finishSelectionDrag(d)
        }
    }

    /// A drag that scrolls the pages («Mano», ⌥-drag, middle button), with the closed hand while it lasts.
    private func beginPan(_ event: NSEvent) {
        gesture = .pan(start: event.locationInWindow, origin: enclosingScrollView?.contentView.bounds.origin ?? .zero)
        host?.beginInteraction()
        NSCursor.closedHand.set()
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // «Mano» never selects: no context menu over the page either.
        if model.tools.tool.navigatesOnly { return }
        let doc = convert(event.locationInWindow, from: nil)
        guard let i = pageIndex(at: doc) else { return }
        let p = pagePoint(doc, i)
        let pageId = model.pages[i].id
        if model.selection == nil || model.selection?.pageId != pageId || !(model.selection?.geometry.box.contains(p) ?? false) {
            if model.tapSelect(pageId: pageId, at: p, tolerance: 6 / magnification, includeStrokes: true) == nil {
                model.clearSelection()
            }
        }
        let menu = CanvasMenus.contextMenu(for: self, pageIndex: i, point: p)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: Ink

    private func sample(_ event: NSEvent, _ p: Point, start: TimeInterval, tool: InkTool) -> StrokePoint {
        var pressure: Double?
        var tilt = 0.0, azimuth = 0.0
        if event.subtype == .tabletPoint || event.type == .tabletPoint {
            pressure = Double(event.pressure)
            let t = event.tilt
            let mag = min(1, Double(hypot(t.x, t.y)))
            tilt = asin(mag) * 180 / .pi
            var a = atan2(-Double(t.y), Double(t.x)) * 180 / .pi
            if a < 0 { a += 360 }
            azimuth = tool == .highlighter ? Double(event.rotation).truncatingRemainder(dividingBy: 360) : a
            if azimuth < 0 { azimuth += 360 }
        }
        return StrokePoint(x: p.x, y: p.y, pressure: pressure, tilt: tilt, azimuth: azimuth,
                           time: max(0, (event.timestamp - start) * 1000))
    }

    private func beginInk(event: NSEvent, pageIndex i: Int, point p: Point) {
        let page = model.pages[i]
        guard var style = model.tools.strokeStyle(paper: page.paper.color) else { return }
        if model.tools.tool == .shapes { style.tool = .ballpoint }
        NSEvent.isMouseCoalescingEnabled = false
        model.gestureActive = true
        var g = InkGesture(pageIndex: i, style: style, stabilizer: InkStabilizer(tool: style.tool, strength: model.tools.stabilization),
                           startTimestamp: event.timestamp, seed: UInt64.random(in: 0...UInt64.max), fitted: nil, shapeStart: p)
        g.stabilizer.add(sample(event, p, start: event.timestamp, tool: style.tool))
        gesture = .ink(g)
        updateWet(g)
        host?.inkProbe(active: true)
        if model.tools.tool.snapsOnHold(shapeKind: model.tools.shapeKind) {
            holdTimer?.invalidate()
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.checkHold() }
        }
    }

    private func addInkSample(_ g: inout InkGesture, event: NSEvent, doc: CGPoint) {
        let p = pagePoint(doc, g.pageIndex)
        let s = sample(event, p, start: g.startTimestamp, tool: g.style.tool)
        g.lastTime = s.time
        if g.fitted != nil {
            // Snapped to a shape: moving again keeps the shape (released on mouse up).
            return
        }
        g.stabilizer.add(s)
        updateWet(g)
        pendingInkEventTime = event.timestamp
    }

    /// The points the wet stroke shows (and what would be stored now).
    private func wetPoints(_ g: InkGesture) -> [StrokePoint] {
        if let f = g.fitted { return f.points }
        if model.tools.tool == .shapes, let kind = model.tools.shapeKind, let last = g.stabilizer.points.last {
            return Self.explicitShape(kind, from: g.shapeStart, to: Point(last.x, last.y))?.points ?? g.stabilizer.points
        }
        if g.style.tool == .highlighter, model.tools.highlighterStraight { return InkSmoothing.straightLine(g.stabilizer.points) }
        return g.stabilizer.points
    }

    private func updateWet(_ g: InkGesture) {
        let outline = InkGeometry.outline(points: wetPoints(g), style: g.style, seed: g.seed)
        guard let path = outline.paths.first else { pageView(at: g.pageIndex)?.setWet(path: nil, paint: nil); return }
        pageView(at: g.pageIndex)?.setWet(path: CGDisplayListRenderer.cgPath(path), paint: outline.paint)
    }

    /// Draw-and-hold: still for 0.5 s after drawing → the ink becomes a clean shape.
    private func checkHold() {
        guard case .ink(var g) = gesture, g.fitted == nil else { return }
        let now = (ProcessInfo.processInfo.systemUptime - g.startTimestamp) * 1000
        let pts = g.stabilizer.points
        guard ShapeFitter.holdDetected(pts, now: now), let fit = ShapeFitter.fit(pts) else { return }
        g.fitted = fit
        gesture = .ink(g)
        updateWet(g)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    static func explicitShape(_ kind: ShapeKind, from a: Point, to b: Point) -> FittedShape? {
        let params: JSONValue
        switch kind {
        case .line:
            params = .object(["x1": .number(a.x), "y1": .number(a.y), "x2": .number(b.x), "y2": .number(b.y)])
        case .arrow:
            let len = a.distance(to: b)
            params = .object(["x1": .number(a.x), "y1": .number(a.y), "x2": .number(b.x), "y2": .number(b.y),
                              "head": .number(max(6, min(24, len * 0.2)))])
        case .rectangle:
            params = .object(["points": .array([[a.x, a.y], [b.x, a.y], [b.x, b.y], [a.x, b.y]].map { .array($0.map { JSONValue.number($0) }) })])
        case .triangle:
            params = .object(["points": .array([[(a.x + b.x) / 2, a.y], [b.x, b.y], [a.x, b.y]].map { .array($0.map { JSONValue.number($0) }) })])
        case .ellipse, .circle:
            params = .object(["cx": .number((a.x + b.x) / 2), "cy": .number((a.y + b.y) / 2), "rx": .number(abs(b.x - a.x) / 2),
                              "ry": .number(abs(b.y - a.y) / 2), "rotation": .number(0)])
        case .polygon:
            return nil
        }
        guard a.distance(to: b) >= 2 else { return nil }
        let points = ShapeFitter.points(for: kind, params: params)
        guard points.count >= 2 else { return nil }
        return FittedShape(kind: kind, params: params, points: points)
    }

    private func finishInk(_ gIn: InkGesture) {
        var g = gIn
        holdTimer?.invalidate()
        holdTimer = nil
        NSEvent.isMouseCoalescingEnabled = true
        model.gestureActive = false
        host?.inkProbe(active: false)
        let pv = pageView(at: g.pageIndex)
        var points: [StrokePoint]
        var style = g.style
        if let f = g.fitted {
            points = f.points
            style.shape = f.shape
        } else if model.tools.tool == .shapes {
            let raw = g.stabilizer.finish()
            if let kind = model.tools.shapeKind, let last = raw.last,
               let f = Self.explicitShape(kind, from: g.shapeStart, to: Point(last.x, last.y)) {
                points = f.points; style.shape = f.shape
            } else if let f = ShapeFitter.fit(raw) {
                points = f.points; style.shape = f.shape
            } else {
                points = raw
            }
        } else {
            points = g.stabilizer.finish()
            if style.tool == .highlighter, model.tools.highlighterStraight { points = InkSmoothing.straightLine(points) }
        }
        g.fitted = nil
        pv?.setWet(path: nil, paint: nil)
        let pageId = model.pages[g.pageIndex].id
        let handwritingMode = model.tools.tool == .handwriting
        // The pen is up: the «Escritura a texto» pause runs again, whatever happens to this stroke (stored, a gesture,
        // a tap); strokeAdded restarts it too.
        defer { handwriting.penUp() }
        // SPEC (Lasso): a tap on a text box or image selects it, with any tool. In «Escritura a texto» a tap is the
        // dot of an i, so it stays ink.
        if !handwritingMode, style.shape == nil,
           let target = PenTap.target(points: points, zoom: magnification, model: model, pageId: pageId) {
            model.setSelection(pageId: pageId, ids: [target])
            return
        }
        if handwritingMode, handwriting.gesture(pageId: pageId, points: points) { return }
        let added = model.addStroke(pageId: pageId, points: points, style: style)
        if let added {
            // The pending vector path uses the stored stroke's seed, so its pencil grain is the render's.
            let outline = InkGeometry.outline(points: points, style: style, seed: InkGeometry.seed(forElementId: added.id))
            if let path = outline.paths.first {
                pv?.addPending(path: CGDisplayListRenderer.cgPath(path), paint: outline.paint)
            }
            if handwritingMode { handwriting.strokeAdded(added.id, pageId: pageId) }
        }
    }

    // MARK: Eraser

    private func updateEraser(pageIndex i: Int, path: [Point], final: Bool) {
        guard let pv = pageView(at: i) else { return }
        let pageId = model.pages[i].id
        if final {
            pv.setCursor(center: nil, radius: 0)
            model.erase(pageId: pageId, path: path)
            pv.setEraserPreview(nil)
            pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
            return
        }
        pv.setCursor(center: path.last, radius: model.tools.eraserSize.radius)
        // Live preview, at most every 30 ms.
        let now = CACurrentMediaTime()
        guard now - lastEraserPreview > 0.03 else { return }
        lastEraserPreview = now
        guard let result = model.eraserPreview(pageId: pageId, path: path), !result.isEmpty else { return }
        var removed = Set(result.removedIds)
        for s in result.splits { removed.insert(s.id) }
        var preview = model.elements(pageId).filter { !removed.contains($0.id) }
        for (n, split) in result.splits.enumerated() {
            for (k, piece) in split.pieces.enumerated() {
                if let b = try? piece.bounds() {
                    preview.append(Element(id: "preview\(n)x\(k)", pageId: pageId, zKey: "zz", content: piece, bounds: b, createdAt: 0, updatedAt: 0))
                }
            }
        }
        pv.setEraserPreview(preview)
        pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard model.tools.tool == .eraser else { return }
        let doc = convert(event.locationInWindow, from: nil)
        for v in pageViews.values { v.setCursor(center: nil, radius: 0) }
        if let i = pageIndex(at: doc) {
            pageView(at: i)?.setCursor(center: pagePoint(doc, i), radius: model.tools.eraserSize.radius)
        }
    }

    override func mouseExited(with event: NSEvent) {
        for v in pageViews.values { v.setCursor(center: nil, radius: 0) }
    }

    func toolChanged() {
        if model.tools.tool != .eraser { for v in pageViews.values { v.setCursor(center: nil, radius: 0) } }
        if model.tools.tool != .handwriting { handwriting.flush() }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch model.tools.tool {
        case .hand: cursor = .openHand
        case .text: cursor = .iBeam
        case .lasso: cursor = .arrow
        default: cursor = .crosshair
        }
        addCursorRect(visibleRect, cursor: cursor)
    }

    // MARK: Selection drag

    private func beginSelectionDrag(pageIndex i: Int, hit: SelectionGeometry.Hit, start: Point) {
        guard let sel = model.selection, let pv = pageView(at: i) else { return }
        model.gestureActive = true
        pinnedPageId = pv.page.id
        host?.positionMenu()
        gesture = .selection(SelectionDrag(pageIndex: i, hit: hit, start: start, targetIndex: i))
        let els = model.selectedElements
        let rect = sel.bounds.outsetBy(max(4, els.map { e -> Double in
            if case .stroke(let s, _) = e.content { return s.width * 2 } else { return 0 }
        }.max() ?? 0))
        pv.beginPreview(image: nil, rect: rect)
        model.render.renderElements(els, page: pv.page, rect: rect, scale: max(1, magnification * backing),
                                    key: "preview.\(pv.page.id)") { [weak self, weak pv] image in
            guard let self, let pv, case .selection = self.gesture else { return }
            pv.setPreviewImage(image)
            // Only once the preview image is there, the base hides the selected elements (no blinking).
            pv.setExcluded(Set(sel.ids))
            pv.renderIfNeeded(model: self.model, magnification: self.magnification, backing: self.backing)
        }
        host?.beginInteraction()
    }

    private func updateSelectionDrag(_ d: inout SelectionDrag, doc: CGPoint, constrain: Bool) {
        guard let sel = model.selection, let pv = pageView(at: d.pageIndex) else { return }
        let p = pagePoint(doc, d.pageIndex)
        d.transform = sel.geometry.transform(for: d.hit, from: d.start, to: p, constrain: constrain)
        d.moved = d.moved || d.start.distance(to: p) > 1 / magnification
        d.targetIndex = d.hit == .inside ? (pageIndex(at: doc) ?? d.pageIndex) : d.pageIndex
        pv.movePreview(d.transform)
        pv.setSelection(sel.geometry, transform: d.transform, showHandles: false)
    }

    private func finishSelectionDrag(_ d: SelectionDrag) {
        model.gestureActive = false
        host?.endInteraction()
        stopAutoScroll()
        pinnedPageId = nil
        let dropTarget = model.selectionDropPageId
        if dropTarget != nil { model.selectionDropPageId = nil }
        guard let pv = pageView(at: d.pageIndex) else { return }
        if let target = dropTarget {
            // Dropped on a page thumbnail: the selection moves to that page (one undo step), where it was on its own.
            pv.endPreview(committed: false)
            pv.setExcluded([])
            model.dropSelection(onPage: target)
            pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
            return
        }
        guard d.moved, d.transform != .identity else {
            pv.endPreview(committed: false)
            pv.setExcluded([])
            pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
            if let s = model.selection { pv.setSelection(s.geometry) }
            host?.positionMenu()
            return
        }
        pv.endPreview(committed: true)
        pv.setExcluded([])
        if d.targetIndex != d.pageIndex, let src = model.layout.frame(d.pageIndex), let dst = model.layout.frame(d.targetIndex) {
            // Dropped on another page: page coordinates of the source → the target's.
            let shift = AffineTransform.translation(Double(src.minX - dst.minX), Double(src.minY - dst.minY))
            pv.endPreview(committed: false)
            model.moveSelection(toPage: model.pages[d.targetIndex].id, transform: d.transform.concatenating(shift))
        } else {
            model.transformSelection(d.transform)
        }
        pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
    }

    /// The page thumbnail under the pointer while the selection is dragged (highlighted in the sidebar).
    private func updateDropTarget() {
        guard let content = window?.contentView else { return }
        let p = content.convert(dragWindowPoint, from: nil)
        // SwiftUI's global space: the window's content, y down.
        let global = CGPoint(x: p.x, y: content.isFlipped ? p.y : content.bounds.height - p.y)
        let target = model.selectionDropTarget(at: global)
        if model.selectionDropPageId != target { model.selectionDropPageId = target }
    }

    /// Starts or stops scrolling while the dragged selection is near the canvas's top or bottom edge.
    private func updateAutoScroll() {
        guard autoScrollVelocity() != 0 else { stopAutoScroll(); return }
        guard autoScrollTimer == nil else { return }
        lastAutoScroll = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoScrollTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoScrollTimer = timer
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
    }

    /// Screen points per second for the pointer's place in the visible canvas (`DragAutoScroll`).
    private func autoScrollVelocity() -> Double {
        guard let clip = enclosingScrollView?.contentView else { return 0 }
        let p = clip.convert(dragWindowPoint, from: nil)
        // Only over the canvas (not over the thumbnails beside it).
        guard p.x >= clip.bounds.minX, p.x <= clip.bounds.maxX else { return 0 }
        let m = max(magnification, 0.01)
        let y = Double(p.y - clip.bounds.minY) * m
        return DragAutoScroll.velocity(y: clip.isFlipped ? y : Double(clip.bounds.height) * m - y,
                                       minY: 0, maxY: Double(clip.bounds.height) * m)
    }

    private func autoScrollTick() {
        guard case .selection(var d) = gesture, let sv = enclosingScrollView else { stopAutoScroll(); return }
        let now = CACurrentMediaTime()
        let dt = min(0.05, now - lastAutoScroll)
        lastAutoScroll = now
        let v = autoScrollVelocity()
        guard v != 0 else { stopAutoScroll(); return }
        let clip = sv.contentView
        guard bounds.height > clip.bounds.height else { stopAutoScroll(); return }
        var origin = clip.bounds.origin
        let maxY = max(0, bounds.height - clip.bounds.height)
        origin.y = min(max(0, origin.y + CGFloat(v * dt / max(magnification, 0.01))), maxY)
        guard origin.y != clip.bounds.origin.y else { return }
        clip.scroll(to: origin)
        sv.reflectScrolledClipView(clip)
        // The page moved under the pointer: the selection follows it.
        updateSelectionDrag(&d, doc: convert(dragWindowPoint, from: nil), constrain: dragConstrain)
        gesture = .selection(d)
    }

    /// The selection box in the host view's coordinates (to place the floating menu).
    func selectionRectInHost() -> NSRect? {
        guard let sel = model.selection, let i = model.pageIndex(sel.pageId), let f = model.layout.frame(i), let host else { return nil }
        let b = sel.geometry.box
        let r = NSRect(x: f.minX + b.x, y: f.minY + b.y, width: b.w, height: b.h)
        let inHost = convert(r, to: host)
        return inHost.intersects(host.bounds) ? inHost : nil
    }

    // MARK: Text editing

    private func beginTextEditing(elementId: String, pageIndex i: Int) {
        model.beginEditing(textId: elementId, pageId: model.pages[i].id)
        showTextEditor()
    }

    func showTextEditor() {
        guard let session = model.textSession, let i = model.pageIndex(session.pageId), let f = model.layout.frame(i) else { return }
        textEditor?.removeFromSuperview()
        if let id = session.elementId { pageView(at: i)?.setExcluded([id]) }
        pageView(at: i)?.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        let editor = TextBoxEditor(session: session, pageOrigin: CGPoint(x: f.minX, y: f.minY),
                                   paper: model.pages[i].paper.color) { [weak self] text in
            guard let self, self.model.textSession != nil else { return }
            self.model.textSession?.data.markdown = text
        } onFinish: { [weak self] in
            self?.finishTextEditing()
        }
        addSubview(editor)
        textEditor = editor
        editor.focus()
    }

    func finishTextEditing() {
        guard let editor = textEditor else {
            if model.textSession != nil { model.commitText() }
            return
        }
        let text = editor.text
        textEditor = nil
        editor.removeFromSuperview()
        let pageId = model.textSession?.pageId
        model.commitText(text)
        if let pageId, let i = model.pageIndex(pageId) {
            pageView(at: i)?.setExcluded([])
            pageView(at: i)?.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        }
        window?.makeFirstResponder(self)
    }

    // MARK: Handwriting → text

    private func makeHandwritingSession() -> HandwritingSession {
        let session = HandwritingSession(model: model)
        session.onRecognizing = { [weak self] pageId, rect in
            guard let self, let i = self.model.pageIndex(pageId) else { return }
            self.pageView(at: i)?.setRecognizing(rect)
        }
        return session
    }

    // MARK: Model callbacks (EditorCanvas)

    func reloadAll() {
        frame.size = model.layout.size
        updatePageViews()
    }
}

extension CanvasDocumentView: EditorCanvas {
    func pagesDidChange() {
        frame.size = model.layout.size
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
        if let s = model.textSession, let i = model.pageIndex(s.pageId), let f = model.layout.frame(i) {
            textEditor?.pageOrigin = CGPoint(x: f.minX, y: f.minY)
        }
        host?.positionMenu()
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
        host?.selectionChanged()
    }

    func scroll(toPage index: Int, animated: Bool) {
        guard let f = model.layout.frame(index), let sv = enclosingScrollView else { return }
        let clip = sv.contentView
        let target = CGPoint(x: clip.bounds.origin.x, y: max(0, f.minY - PageLayout.margin))
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.scroll(to: target)
        }
        sv.reflectScrolledClipView(clip)
        visibleAreaChanged()
    }
}

// MARK: - Keyboard, pasteboard, drag & drop

extension CanvasDocumentView: NSMenuItemValidation {
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Space held: «Mano» until it is released (docs/SPEC.md "UI"); key repeats are swallowed.
        if event.keyCode == Self.spaceKeyCode, flags.isEmpty {
            if !event.isARepeat {
                model.tools.beginTemporaryHand()
                toolChanged()
            }
            return
        }
        switch event.keyCode {
        case 53: // Esc
            if model.selection != nil { model.clearSelection(); return }
        case 51, 117: // ⌫, ⌦
            if model.selection != nil { model.deleteSelection(); return }
        case 123, 124, 125, 126: // ← → ↓ ↑
            let step = flags.contains(.shift) ? 10.0 : 1.0
            if model.selection != nil {
                switch event.keyCode {
                case 123: model.nudgeSelection(dx: -step, dy: 0)
                case 124: model.nudgeSelection(dx: step, dy: 0)
                case 125: model.nudgeSelection(dx: 0, dy: step)
                default: model.nudgeSelection(dx: 0, dy: -step)
                }
                return
            }
            if event.keyCode == 123 { model.goToPage(model.currentPageIndex - 1); return }
            if event.keyCode == 124 { model.goToPage(model.currentPageIndex + 1); return }
        default:
            break
        }
        if flags.isEmpty || flags == .shift, let chars = event.charactersIgnoringModifiers, chars.count == 1,
           let tool = EditorTool.forShortcut(chars.first!) {
            model.tools.tool = tool
            toolChanged()
            return
        }
        super.keyDown(with: event)
    }

    static let spaceKeyCode: UInt16 = 49

    override func keyUp(with event: NSEvent) {
        if event.keyCode == Self.spaceKeyCode {
            endTemporaryHand()
            return
        }
        super.keyUp(with: event)
    }

    /// Back from a Space-held «Mano» (key released, or the canvas lost the keyboard while it was held).
    func endTemporaryHand() {
        guard model.tools.heldTool != nil else { return }
        model.tools.endTemporaryHand()
        toolChanged()
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { endTemporaryHand() }
        return resigned
    }

    @objc func copy(_ sender: Any?) {
        guard let data = model.copySelectionData() else { return }
        app.platform?.writePasteboard(elements: data, png: model.selectionPNG(), text: nil)
    }

    @objc func cut(_ sender: Any?) {
        let png = model.selectionPNG()
        guard let data = model.cutSelection() else { return }
        app.platform?.writePasteboard(elements: data, png: png, text: nil)
    }

    @objc func paste(_ sender: Any?) {
        guard let contents = app.platform?.readPasteboard() else { return }
        let pageId = model.currentPage?.id
        switch contents {
        case .elements(let data): model.paste(elementsData: data, pageId: pageId)
        case .image(let data): model.insertImage(data: data, pageId: pageId, center: visibleCenter(on: model.currentPageIndex))
        case .text(let s):
            guard let pageId, let page = model.page(pageId) else { return }
            let c = visibleCenter(on: model.currentPageIndex) ?? Point(page.paper.width / 2, page.paper.height / 3)
            model.beginNewText(pageId: pageId, at: Point(c.x - 120, c.y), markdown: s)
            model.commitText()
        }
    }

    @objc func delete(_ sender: Any?) { model.deleteSelection() }

    @objc override func selectAll(_ sender: Any?) { model.selectAll() }

    @objc func undo(_ sender: Any?) { model.undo() }
    @objc func redo(_ sender: Any?) { model.redo() }

    @objc func duplicate(_ sender: Any?) { model.duplicateSelection() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)), #selector(duplicate(_:)):
            return model.selection != nil
        case #selector(undo(_:)): return model.canUndo
        case #selector(redo(_:)): return model.canRedo
        case #selector(paste(_:)): return app.platform?.readPasteboard() != nil
        default: return true
        }
    }

    /// Center of the visible part of page `index`, in its coordinates.
    func visibleCenter(on index: Int) -> Point? {
        guard let f = model.layout.frame(index) else { return nil }
        let inter = f.intersection(visibleRect0)
        guard !inter.isNull, !inter.isEmpty else { return nil }
        return Point(Double(inter.midX - f.minX), Double(inter.midY - f.minY))
    }

    // Drag & drop: images insert where dropped, PDFs insert pages, .libreta files import.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let doc = convert(sender.draggingLocation, from: nil)
        let i = pageIndex(at: doc) ?? model.currentPageIndex
        let point = model.pages.indices.contains(i) && pageIndex(at: doc) != nil ? pagePoint(doc, i) : visibleCenter(on: i)
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for url in urls {
                switch url.pathExtension.lowercased() {
                case "pdf":
                    model.insertPDF(fileURL: url, atEnd: false)
                case "libreta":
                    app.open(urls: [url])
                default:
                    if let data = try? Data(contentsOf: url) { model.insertImage(data: data, pageId: model.pages[i].id, center: point) }
                }
            }
            return true
        }
        if let data = pb.data(forType: NSPasteboard.PasteboardType(Lasso.pasteboardType)) {
            model.paste(elementsData: data, pageId: model.pages[i].id)
            return true
        }
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            model.insertImage(data: data, pageId: model.pages[i].id, center: point)
            return true
        }
        return false
    }
}
