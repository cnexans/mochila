import LibretaCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// What the drawing input is doing (one touch: the Pencil, a finger while fingers draw, a trackpad / mouse drag, or a
/// finger grabbing the selection).
enum CanvasGesture {
    case none
    case ink(InkGesture)
    case erase(pageIndex: Int, path: [Point])
    case lasso(pageIndex: Int, points: [Point], start: Point, moved: Bool)
    case selection(SelectionDrag)
    /// The text tool: a box is created (or edited) where the touch ends without moving.
    case textTap(pageIndex: Int, start: Point, moved: Bool)
}

struct InkGesture {
    var pageIndex: Int
    var style: StrokeStyle
    var wet: WetStroke
    var seed: UInt64
    var fitted: FittedShape?
    var shapeStart: Point
    var kind: TouchKind
}

struct SelectionDrag {
    var pageIndex: Int
    var hit: SelectionGeometry.Hit
    var start: Point
    var transform: AffineTransform = .identity
    var targetIndex: Int
    var moved = false
}

/// One-touch recognizer of the drawing input. It begins on touch down (no delay: wet ink shows on the next frame),
/// reads every coalesced and predicted touch, and cancels itself when a second finger arrives during a finger
/// gesture (two fingers pan and zoom; the stroke is discarded). While it follows the Pencil, other contacts (the
/// resting palm, a stray finger) are left alone and never cancel the stroke (`PalmGuard`). It never blocks other
/// recognizers.
final class InkGestureRecognizer: UIGestureRecognizer {
    weak var canvas: PadCanvasView?
    private(set) var tracked: UITouch?

    /// What the recognizer does with touches that land (`tracked`: the touch it follows, nil = none).
    enum Arrival: Equatable {
        /// Start following this touch.
        case track(UITouch)
        /// Leave them alone: the Pencil keeps drawing (a resting palm or a stray finger never cancels its stroke).
        case ignore
        /// Stop: a second contact during a finger (or pointer) gesture means pan / zoom; the stroke is discarded.
        case cancel
        /// Several fingers at once: not a drawing gesture.
        case fail
    }

    static func arrival(tracked: UITouch?, touches: Set<UITouch>) -> Arrival {
        if let tracked {
            let others = touches.filter { $0 !== tracked }
            if others.isEmpty || tracked.type == .pencil { return .ignore }
            return .cancel
        }
        if touches.count == 1, let t = touches.first { return .track(t) }
        // The palm landed with the Pencil: follow the Pencil.
        if let pencil = touches.first(where: { $0.type == .pencil }) { return .track(pencil) }
        return .fail
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        switch Self.arrival(tracked: tracked, touches: touches) {
        case .track(let touch):
            tracked = touch
            canvas?.inputBegan(touch, event: event)
            state = .began
        case .ignore:
            return
        case .cancel:
            canvas?.inputCancelled()
            state = (state == .began || state == .changed) ? .cancelled : .failed
        case .fail:
            state = .failed
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        canvas?.inputMoved(t, event: event)
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        canvas?.inputEnded(t, event: event)
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let t = tracked, touches.contains(t) else { return }
        canvas?.inputCancelled()
        state = .cancelled
    }

    override func reset() {
        tracked = nil
        super.reset()
    }
}

extension PadCanvasView: UIGestureRecognizerDelegate {
    // MARK: Recognizers

    func installInput() {
        inkRecognizer.canvas = self
        inkRecognizer.delegate = self
        inkRecognizer.allowedTouchTypes = [UITouch.TouchType.pencil, .direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        scrollView.addGestureRecognizer(inkRecognizer)

        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fingerTap.addTarget(self, action: #selector(handleFingerTap(_:)))
        fingerTap.allowedTouchTypes = direct
        fingerTap.delegate = self
        fingerDoubleTap.numberOfTapsRequired = 2
        fingerDoubleTap.addTarget(self, action: #selector(handleFingerDoubleTap(_:)))
        fingerDoubleTap.allowedTouchTypes = direct
        fingerDoubleTap.delegate = self
        twoFingerTap.numberOfTouchesRequired = MultiFingerTap.undo.rawValue
        twoFingerTap.addTarget(self, action: #selector(handleMultiFingerTap(_:)))
        twoFingerTap.allowedTouchTypes = direct
        twoFingerTap.delegate = self
        threeFingerTap.numberOfTouchesRequired = MultiFingerTap.redo.rawValue
        threeFingerTap.addTarget(self, action: #selector(handleMultiFingerTap(_:)))
        threeFingerTap.allowedTouchTypes = direct
        threeFingerTap.delegate = self
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))
        longPress.allowedTouchTypes = direct
        longPress.delegate = self
        hover.addTarget(self, action: #selector(handleHover(_:)))
        hover.delegate = self
        for r in [fingerTap, fingerDoubleTap, twoFingerTap, threeFingerTap, longPress, hover] as [UIGestureRecognizer] {
            scrollView.addGestureRecognizer(r)
        }
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [UITouch.TouchType.direct, .indirectPointer].map { NSNumber(value: $0.rawValue) }
        let menu = UIEditMenuInteraction(delegate: self)
        scrollView.addInteraction(menu)
        editMenu = menu
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        addInteraction(UIDropInteraction(delegate: self))
        applyTouchPolicy()
    }

    /// Fingers draw (one-finger pan off, two fingers pan) or pan (Pencil-only); with «Mano» every pointer pans.
    /// Recomputed when the setting or the tool changes.
    func applyTouchPolicy() {
        let applied = AppliedTouchPolicy(policy: settings.policy, hand: model.tools.tool.navigatesOnly)
        guard applied != lastAppliedPolicy else { return }
        lastAppliedPolicy = applied
        scrollView.panGestureRecognizer.minimumNumberOfTouches = applied.panTouchesRequired
        scrollView.panGestureRecognizer.allowedTouchTypes = applied.panTouchTypes.map { NSNumber(value: $0.rawValue) }
        fingerDoubleTap.allowedTouchTypes = applied.doubleTapTouchTypes.map { NSNumber(value: $0.rawValue) }
    }

    /// True while a drawing / lasso / eraser / selection gesture runs (the one-finger pan waits).
    var inputActive: Bool {
        if case .none = gesture { return false }
        return true
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let editor = textEditor, let v = touch.view, v.isDescendant(of: editor) { return false }
        let kind = TouchKind(touch.type)
        let hand = model.tools.tool.navigatesOnly
        if recognizer === inkRecognizer {
            if kind == .pencil {
                settings.notePencil()
                applyTouchPolicy()
            }
            // «Mano»: nothing draws, erases, lassoes, types or grabs the selection; the scroll view takes the touch.
            if hand { return false }
            // Palm rejection first: while the Pencil writes (and just after) or for a palm-sized contact, a finger
            // neither draws (also with «Dibujar con el dedo») nor grabs the selection, so it cannot cancel the stroke.
            if kind == .finger, !Self.inkAcceptsFinger(palm: palm, pencilTracked: inkRecognizer.tracked?.type == .pencil,
                                                       time: touch.timestamp, majorRadius: Double(touch.majorRadius)) {
                return false
            }
            if settings.policy.draws(kind) { return true }
            // Pencil-only: a finger still grabs the selection (move, scale, rotate).
            return selectionHit(at: touch.location(in: documentView)) != nil
        }
        if hand {
            // «Mano»: taps do nothing (no selection, no text box, no edit menu); a double tap toggles the zoom.
            if recognizer === fingerTap || recognizer === longPress { return false }
            if recognizer === fingerDoubleTap { return kind != .pointer && palmAccepts(touch) }
        }
        if recognizer === fingerTap || recognizer === fingerDoubleTap || recognizer === longPress {
            return kind == .finger && !settings.fingersDraw && palmAccepts(touch)
        }
        if recognizer === twoFingerTap || recognizer === threeFingerTap {
            return palmAccepts(touch)
        }
        return true
    }

    /// Whether the drawing input takes a finger contact: never while it follows the Pencil, during the Pencil's
    /// grace period, or when the contact is palm-sized (`PalmGuard`).
    static func inkAcceptsFinger(palm: PalmGuard, pencilTracked: Bool, time: TimeInterval, majorRadius: Double) -> Bool {
        !pencilTracked && palm.acceptsFinger(at: time, majorRadius: majorRadius)
    }

    /// Palm rejection: finger contacts during a Pencil stroke (and just after it), or palm-sized ones, are ignored.
    func palmAccepts(_ touch: UITouch) -> Bool {
        guard touch.type == .direct else { return true }
        return palm.acceptsFinger(at: touch.timestamp, majorRadius: Double(touch.majorRadius))
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if recognizer === fingerTap && other === fingerDoubleTap || recognizer === fingerDoubleTap && other === fingerTap {
            return false
        }
        return true
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        recognizer === fingerTap && other === fingerDoubleTap
    }

    // MARK: Coordinates

    func docPoint(_ touch: UITouch) -> CGPoint { touch.preciseLocation(in: documentView) }

    func pageIndex(at doc: CGPoint) -> Int? { model.layout.pageIndex(at: doc) }

    func pagePoint(_ doc: CGPoint, _ index: Int) -> Point { model.layout.pagePoint(doc, page: index) }

    func pageOrigin(_ index: Int) -> CGPoint {
        guard let f = model.layout.frame(index) else { return .zero }
        return CGPoint(x: f.minX, y: f.minY)
    }

    /// What a touch at `doc` grabs of the current selection (handles first; touch-sized tolerance).
    func selectionHit(at doc: CGPoint) -> SelectionGeometry.Hit? {
        guard let sel = model.selection, let si = model.pageIndex(sel.pageId), model.layout.frame(si) != nil else { return nil }
        let p = pagePoint(doc, si)
        let zoom = max(magnification, 0.01)
        let g = sel.geometry
        let tolerance = Self.handleTolerance / zoom
        for h in SelectionGeometry.Handle.allCases where g.position(h, zoom: zoom * Self.handleScale).distance(to: p) <= tolerance {
            return .handle(h)
        }
        return g.box.outsetBy(6 / zoom).contains(p) ? .inside : nil
    }

    // MARK: Drawing input (InkGestureRecognizer)

    func inputBegan(_ touch: UITouch, event: UIEvent?) {
        let doc = docPoint(touch)
        let kind = TouchKind(touch.type)
        if kind == .pencil { palm.pencilBegan() }
        clearHover()
        if model.textSession != nil {
            finishTextEditing()
            if model.tools.tool == .text { gesture = .none; return }
        }
        // The selection is grabbed first (move, scale, rotate), whatever the tool.
        if let sel = model.selection, let si = model.pageIndex(sel.pageId), let hit = selectionHit(at: doc) {
            beginSelectionDrag(pageIndex: si, hit: hit, start: pagePoint(doc, si))
            return
        }
        guard let i = pageIndex(at: doc) else {
            model.clearSelection()
            gesture = .none
            return
        }
        let p = pagePoint(doc, i)
        switch model.tools.tool {
        case .eraser:
            model.clearSelection()
            model.gestureActive = true
            gesture = .erase(pageIndex: i, path: [p])
            updateEraser(pageIndex: i, path: [p], final: false)
        case .lasso:
            model.clearSelection()
            gesture = .lasso(pageIndex: i, points: [p], start: p, moved: false)
        case .text:
            gesture = .textTap(pageIndex: i, start: p, moved: false)
        default:
            model.clearSelection()
            if model.tools.tool == .handwriting { handwriting.penDown(pageId: model.pages[i].id, at: p) }
            beginInk(touch: touch, event: event, kind: kind, pageIndex: i)
        }
    }

    func inputMoved(_ touch: UITouch, event: UIEvent?) {
        let doc = docPoint(touch)
        switch gesture {
        case .none:
            break
        case .ink(var g):
            addSamples(&g, touch: touch, event: event)
            gesture = .ink(g)
        case .erase(let i, var path):
            for t in coalesced(touch, event) { path.append(pagePoint(t.preciseLocation(in: documentView), i)) }
            gesture = .erase(pageIndex: i, path: path)
            updateEraser(pageIndex: i, path: path, final: false)
        case .lasso(let i, var points, let start, var moved):
            for t in coalesced(touch, event) {
                let p = pagePoint(t.preciseLocation(in: documentView), i)
                if let last = points.last, last.distance(to: p) < 0.5 / magnification { continue }
                points.append(p)
                if start.distance(to: p) > 4 / magnification { moved = true }
            }
            gesture = .lasso(pageIndex: i, points: points, start: start, moved: moved)
            let end = points.last ?? start
            pageView(at: i)?.setLasso(model.tools.lassoMode == .rectangle ? Lasso.rectangle(from: start, to: end) : points)
        case .selection(var d):
            dragPoint = touch.location(in: self)
            updateSelectionDrag(&d, doc: doc)
            gesture = .selection(d)
            if d.hit == .inside {
                let target = model.selectionDropTarget(at: touch.location(in: nil))
                if model.selectionDropPageId != target { model.selectionDropPageId = target }
                updateAutoScroll()
            }
        case .textTap(let i, let start, _):
            let moved = start.distance(to: pagePoint(doc, i)) > 8 / magnification
            gesture = .textTap(pageIndex: i, start: start, moved: moved)
        }
    }

    func inputEnded(_ touch: UITouch, event: UIEvent?) {
        let g = gesture
        gesture = .none
        if touch.type == .pencil { palm.pencilEnded(at: touch.timestamp) }
        switch g {
        case .none:
            break
        case .ink(var ink):
            addSamples(&ink, touch: touch, event: event)
            finishInk(ink)
        case .erase(let i, let path):
            model.gestureActive = false
            updateEraser(pageIndex: i, path: path, final: true)
        case .lasso(let i, let points, let start, let moved):
            pageView(at: i)?.setLasso(nil)
            let pageId = model.pages[i].id
            if !moved {
                // A tap with the lasso selects what is under it (strokes included).
                if model.tapSelect(pageId: pageId, at: start, tolerance: 10 / magnification, includeStrokes: true) == nil {
                    model.clearSelection()
                }
            } else {
                let end = points.last ?? start
                model.select(pageId: pageId, polygon: model.tools.lassoMode == .rectangle ? Lasso.rectangle(from: start, to: end) : points)
            }
        case .selection(let d):
            finishSelectionDrag(d)
        case .textTap(let i, let start, let moved):
            guard !moved else { break }
            textTap(pageIndex: i, at: start)
        }
        focusCanvas()
    }

    /// A second finger arrived (two-finger pan / zoom / tap) or the system took the touch: nothing is stored.
    func inputCancelled() {
        let g = gesture
        gesture = .none
        if palm.pencilDown { palm.pencilEnded(at: ProcessInfo.processInfo.systemUptime) }
        holdTimer?.invalidate()
        holdTimer = nil
        model.gestureActive = false
        inkDisplayLink(active: false)
        switch g {
        case .ink(let ink):
            pageView(at: ink.pageIndex)?.setWet(path: nil, paint: nil)
            handwriting.penUp() // a cancelled stroke: the pause before recognizing what is pending runs again
        case .erase(let i, _):
            pageView(at: i)?.setCursor(center: nil, radius: 0)
            pageView(at: i)?.setEraserPreview(nil)
            pageView(at: i)?.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        case .lasso(let i, _, _, _): pageView(at: i)?.setLasso(nil)
        case .selection(let d): cancelSelectionDrag(d)
        case .none, .textTap: break
        }
        updateOverlays()
    }

    /// Coalesced touches of `touch` in `event` (the touch itself when there are none).
    func coalesced(_ touch: UITouch, _ event: UIEvent?) -> [UITouch] {
        let all = event?.coalescedTouches(for: touch) ?? []
        return all.isEmpty ? [touch] : all
    }

    // MARK: Ink

    private func beginInk(touch: UITouch, event: UIEvent?, kind: TouchKind, pageIndex i: Int) {
        let page = model.pages[i]
        guard var style = model.tools.strokeStyle(paper: page.paper.color) else { return }
        if model.tools.tool == .shapes { style.tool = .ballpoint }
        model.gestureActive = true
        var g = InkGesture(pageIndex: i, style: style,
                           wet: WetStroke(tool: style.tool, strength: model.tools.stabilization, start: touch.timestamp),
                           seed: UInt64.random(in: 0...UInt64.max), fitted: nil,
                           shapeStart: pagePoint(docPoint(touch), i), kind: kind)
        addSamples(&g, touch: touch, event: event)
        gesture = .ink(g)
        inkDisplayLink(active: true)
        if model.tools.tool.snapsOnHold(shapeKind: model.tools.shapeKind) {
            holdTimer?.invalidate()
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHold() }
            }
        }
        updateOverlays()
    }

    /// Feeds the coalesced touches of the event to the stroke and shows it with the predicted touches.
    private func addSamples(_ g: inout InkGesture, touch: UITouch, event: UIEvent?) {
        guard g.fitted == nil else { return }
        let origin = pageOrigin(g.pageIndex)
        let samples = coalesced(touch, event).map { PencilSample(touch: $0, in: documentView, pageOrigin: origin) }
        let predicted = (event?.predictedTouches(for: touch) ?? []).map {
            PencilSample(touch: $0, in: documentView, pageOrigin: origin, predicted: true)
        }
        g.wet.add(samples, predicted: predicted)
        pendingInkEventTime = touch.timestamp
        updateWet(g)
    }

    /// The points the wet stroke shows (what would be stored now, plus the prediction).
    private func wetPoints(_ g: InkGesture) -> [StrokePoint] {
        if let f = g.fitted { return f.points }
        if model.tools.tool == .shapes, let kind = model.tools.shapeKind, let last = g.wet.points.last {
            return PadShapes.explicitShape(kind, from: g.shapeStart, to: Point(last.x, last.y))?.points ?? g.wet.points
        }
        if g.style.tool == .highlighter, model.tools.highlighterStraight { return InkSmoothing.straightLine(g.wet.displayPoints) }
        return g.wet.displayPoints
    }

    func updateWet(_ g: InkGesture) {
        let outline = InkGeometry.outline(points: wetPoints(g), style: g.style, seed: g.seed)
        guard let path = outline.paths.first else { pageView(at: g.pageIndex)?.setWet(path: nil, paint: nil); return }
        pageView(at: g.pageIndex)?.setWet(path: CGDisplayListRenderer.cgPath(path), paint: outline.paint)
    }

    /// Draw-and-hold: still for 0.5 s after drawing → the ink becomes a clean shape.
    private func checkHold() {
        guard case .ink(var g) = gesture, g.fitted == nil else { return }
        let now = (ProcessInfo.processInfo.systemUptime - g.wet.start) * 1000
        let pts = g.wet.points
        guard ShapeFitter.holdDetected(pts, now: now), let fit = ShapeFitter.fit(pts) else { return }
        g.fitted = fit
        gesture = .ink(g)
        updateWet(g)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func finishInk(_ gIn: InkGesture) {
        var g = gIn
        holdTimer?.invalidate()
        holdTimer = nil
        model.gestureActive = false
        inkDisplayLink(active: false)
        let pv = pageView(at: g.pageIndex)
        var points: [StrokePoint]
        var style = g.style
        if let f = g.fitted {
            points = f.points
            style.shape = f.shape
        } else if model.tools.tool == .shapes {
            let raw = g.wet.finish()
            if let kind = model.tools.shapeKind, let last = raw.last,
               let f = PadShapes.explicitShape(kind, from: g.shapeStart, to: Point(last.x, last.y)) {
                points = f.points; style.shape = f.shape
            } else if let f = ShapeFitter.fit(raw) {
                points = f.points; style.shape = f.shape
            } else {
                points = raw
            }
        } else {
            points = g.wet.finish()
            if style.tool == .highlighter, model.tools.highlighterStraight { points = InkSmoothing.straightLine(points) }
        }
        g.fitted = nil
        pv?.setWet(path: nil, paint: nil)
        let pageId = model.pages[g.pageIndex].id
        let handwritingMode = model.tools.tool == .handwriting
        defer { updateOverlays() }
        // The pen is up: the «Escritura a texto» pause runs again, whatever happens to this stroke (stored, a gesture,
        // a tap); strokeAdded restarts it too.
        defer { handwriting.penUp() }
        // SPEC (Lasso): a tap on a text box or image selects it, with any tool (as on Android). In «Escritura a
        // texto» a tap is the dot of an i, so it stays ink.
        if !handwritingMode, style.shape == nil,
           let target = PenTap.target(points: points, zoom: magnification, model: model, pageId: pageId) {
            model.setSelection(pageId: pageId, ids: [target])
            return
        }
        if handwritingMode, handwriting.gesture(pageId: pageId, points: points) { return }
        guard let added = model.addStroke(pageId: pageId, points: points, style: style) else { return }
        // The pending vector path uses the stored stroke's seed, so its pencil grain is the render's.
        let outline = InkGeometry.outline(points: points, style: style, seed: InkGeometry.seed(forElementId: added.id))
        if let path = outline.paths.first { pv?.addPending(path: CGDisplayListRenderer.cgPath(path), paint: outline.paint) }
        if handwritingMode { handwriting.strokeAdded(added.id, pageId: pageId) }
    }

    // MARK: Eraser

    func updateEraser(pageIndex i: Int, path: [Point], final: Bool) {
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
                    preview.append(Element(id: "preview\(n)x\(k)", pageId: pageId, zKey: "zz", content: piece, bounds: b,
                                           createdAt: 0, updatedAt: 0))
                }
            }
        }
        pv.setEraserPreview(preview)
        pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
    }

    // MARK: Selection drag

    func beginSelectionDrag(pageIndex i: Int, hit: SelectionGeometry.Hit, start: Point) {
        guard let sel = model.selection, let pv = pageView(at: i) else { return }
        model.gestureActive = true
        pinnedPageId = pv.page.id
        gesture = .selection(SelectionDrag(pageIndex: i, hit: hit, start: start, targetIndex: i))
        updateOverlays()
        let els = model.selectedElements
        let rect = sel.bounds.outsetBy(max(4, els.map { e -> Double in
            if case .stroke(let s, _) = e.content { return s.width * 2 } else { return 0 }
        }.max() ?? 0))
        pv.beginPreview(image: nil, rect: rect)
        model.render.renderElements(els, page: pv.page, rect: rect, scale: max(1, magnification * backing),
                                    key: "preview.\(pv.page.id)") { [weak self, weak pv] image in
            guard let self, let pv, case .selection = self.gesture else { return }
            pv.setPreviewImage(image)
            pv.setExcluded(Set(sel.ids))
            pv.renderIfNeeded(model: self.model, magnification: self.magnification, backing: self.backing)
        }
    }

    private func updateSelectionDrag(_ d: inout SelectionDrag, doc: CGPoint) {
        guard let sel = model.selection, let pv = pageView(at: d.pageIndex) else { return }
        let p = pagePoint(doc, d.pageIndex)
        d.transform = sel.geometry.transform(for: d.hit, from: d.start, to: p, constrain: false)
        d.moved = d.moved || d.start.distance(to: p) > 2 / magnification
        d.targetIndex = d.hit == .inside ? (pageIndex(at: doc) ?? d.pageIndex) : d.pageIndex
        pv.movePreview(d.transform)
        pv.setSelection(sel.geometry, transform: d.transform, showHandles: false)
    }

    private func finishSelectionDrag(_ d: SelectionDrag) {
        model.gestureActive = false
        stopAutoScroll()
        pinnedPageId = nil
        let dropTarget = model.selectionDropPageId
        if dropTarget != nil { model.selectionDropPageId = nil }
        guard let pv = pageView(at: d.pageIndex) else { updateOverlays(); return }
        if let target = dropTarget {
            // Lifted over a page thumbnail: the selection moves to that page (one undo step), where it was on its own.
            pv.endPreview(committed: false)
            pv.setExcluded([])
            model.dropSelection(onPage: target)
            pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
            updateOverlays()
            return
        }
        guard d.moved, d.transform != .identity else {
            cancelSelectionDrag(d)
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
        updateOverlays()
    }

    // MARK: Auto-scroll while a selection is dragged

    /// Starts or stops scrolling while the dragged selection is near the canvas's top or bottom edge.
    func updateAutoScroll() {
        guard autoScrollVelocity() != 0 else { stopAutoScroll(); return }
        guard autoScrollLink == nil else { return }
        lastAutoScroll = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(autoScrollTick(_:)))
        link.add(to: .main, forMode: .common)
        autoScrollLink = link
    }

    func stopAutoScroll() {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
    }

    /// Points per second for the finger's place in the visible canvas (above the keyboard; `DragAutoScroll`).
    func autoScrollVelocity() -> Double {
        // Only over the canvas (not over the thumbnails rail beside it).
        guard dragPoint.x >= 0, dragPoint.x <= bounds.width else { return 0 }
        let visible = bounds.height - scrollView.adjustedContentInset.bottom
        return DragAutoScroll.velocity(y: Double(dragPoint.y), minY: 0, maxY: Double(visible))
    }

    @objc func autoScrollTick(_ link: CADisplayLink) {
        guard case .selection(var d) = gesture else { stopAutoScroll(); return }
        let now = CACurrentMediaTime()
        let dt = min(0.05, now - lastAutoScroll)
        lastAutoScroll = now
        let v = autoScrollVelocity()
        guard v != 0 else { stopAutoScroll(); return }
        let inset = scrollView.adjustedContentInset
        let minY = -inset.top
        let maxY = max(minY, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        let y = min(max(minY, scrollView.contentOffset.y + CGFloat(v * dt)), maxY)
        guard y != scrollView.contentOffset.y else { return }
        scrollView.contentOffset.y = y
        // The page moved under the finger: the selection follows it.
        updateSelectionDrag(&d, doc: convert(dragPoint, to: documentView))
        gesture = .selection(d)
    }

    private func cancelSelectionDrag(_ d: SelectionDrag) {
        model.gestureActive = false
        stopAutoScroll()
        pinnedPageId = nil
        model.selectionDropPageId = nil
        guard let pv = pageView(at: d.pageIndex) else { updateOverlays(); return }
        pv.endPreview(committed: false)
        pv.setExcluded([])
        pv.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        if let s = model.selection { pv.setSelection(s.geometry) }
        updateOverlays()
    }

    // MARK: Taps

    /// Text tool: edit the box under the point, or start a new one there.
    func textTap(pageIndex i: Int, at p: Point) {
        let pageId = model.pages[i].id
        if let e = model.tapTarget(pageId: pageId, at: p, tolerance: 6 / magnification), case .text = e.content {
            beginTextEditing(elementId: e.id, pageIndex: i)
        } else {
            model.clearSelection()
            model.beginNewText(pageId: pageId, at: p)
            showTextEditor()
        }
    }

    /// A finger tap while only the Pencil draws: ends typing, selects the text box / image under it, or deselects.
    @objc func handleFingerTap(_ r: UITapGestureRecognizer) {
        guard r.state == .ended, !palm.pencilBusy(at: ProcessInfo.processInfo.systemUptime) else { return }
        let doc = r.location(in: documentView)
        if model.textSession != nil { finishTextEditing() }
        guard let i = pageIndex(at: doc) else { model.clearSelection(); return }
        let p = pagePoint(doc, i)
        if model.tools.tool == .text { textTap(pageIndex: i, at: p); return }
        if let sel = model.selection, sel.pageId == model.pages[i].id, sel.geometry.box.contains(p) { return }
        let includeStrokes = model.tools.tool == .lasso
        if model.tapSelect(pageId: model.pages[i].id, at: p, tolerance: 10 / magnification, includeStrokes: includeStrokes) == nil {
            model.clearSelection()
        }
        focusCanvas()
    }

    /// Double tap with a finger on a text box edits it; elsewhere (and always with «Mano») it toggles the zoom.
    @objc func handleFingerDoubleTap(_ r: UITapGestureRecognizer) {
        guard r.state == .ended else { return }
        let doc = r.location(in: documentView)
        if model.tools.tool.navigatesOnly {
            zoom(to: abs(magnification - 1) < 0.05 ? ZoomSteps.zoomIn(from: 1.5) : 1, around: doc, animated: true)
            return
        }
        guard let i = pageIndex(at: doc) else { return }
        if let e = model.tapTarget(pageId: model.pages[i].id, at: pagePoint(doc, i), tolerance: 6 / magnification), case .text = e.content {
            beginTextEditing(elementId: e.id, pageIndex: i)
        } else {
            zoom(to: abs(magnification - 1) < 0.05 ? ZoomSteps.zoomIn(from: 1.5) : 1, around: doc, animated: true)
        }
    }

    /// Two-finger tap = undo, three-finger tap = redo.
    @objc func handleMultiFingerTap(_ r: UITapGestureRecognizer) {
        guard r.state == .ended else { return }
        // Never undo under the Pencil: a stroke in progress (or one just finished) wins over a stray tap.
        guard !palm.pencilBusy(at: ProcessInfo.processInfo.systemUptime) else { return }
        inputCancelled()
        if r.numberOfTouchesRequired == MultiFingerTap.redo.rawValue { model.redo() } else { model.undo() }
    }

    // MARK: Text editing

    func beginTextEditing(elementId: String, pageIndex i: Int) {
        model.beginEditing(textId: elementId, pageId: model.pages[i].id)
        showTextEditor()
    }

    /// Shows the editor for the model's text session (new box, existing box, «Fórmula»).
    func showTextEditor() {
        guard let session = model.textSession, let i = model.pageIndex(session.pageId) else { return }
        textEditor?.removeFromSuperview()
        if let id = session.elementId { pageView(at: i)?.setExcluded([id]) }
        pageView(at: i)?.renderIfNeeded(model: model, magnification: magnification, backing: backing)
        let editor = PadTextBoxEditor(session: session, paper: model.pages[i].paper.color) { [weak self] text in
            guard let self, self.model.textSession != nil else { return }
            self.model.textSession?.data.markdown = text
        } onFinish: { [weak self] in
            self?.finishTextEditing()
        }
        // The box grows while typing (new lines, the TeX error note): keep it clear of the keyboard.
        editor.onGrow = { [weak self] in self?.ensureTextEditorVisible(animated: true) }
        scrollView.addSubview(editor)
        textEditor = editor
        positionTextEditor()
        editor.focus()
    }

    func positionTextEditor() {
        guard let editor = textEditor, let session = model.textSession, let i = model.pageIndex(session.pageId),
              let f = model.layout.frame(i) else { return }
        let origin = documentView.convert(CGPoint(x: f.minX, y: f.minY), to: scrollView)
        editor.layout(pageOrigin: origin, zoom: magnification)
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
        focusCanvas()
    }

    // MARK: Handwriting → text

    func makeHandwritingSession() -> HandwritingSession {
        let session = HandwritingSession(model: model)
        session.onRecognizing = { [weak self] pageId, rect in
            guard let self, let i = self.model.pageIndex(pageId) else { return }
            self.pageView(at: i)?.setRecognizing(rect)
        }
        return session
    }

    func toolChanged() {
        if model.tools.tool != .eraser { for v in pageViews.values where !v.cursorShown { v.setCursor(center: nil, radius: 0) } }
        // «Mano» shows no hover nib.
        if model.tools.tool.navigatesOnly { for v in pageViews.values where v.cursorShown { v.setCursor(center: nil, radius: 0) } }
        if model.tools.tool != .handwriting { handwriting.flush() }
        applyTouchPolicy()
    }

    /// Space on a hardware keyboard: held, «Mano» until released (docs/SPEC.md "UI").
    func spaceKey(down: Bool) {
        if down {
            model.tools.beginTemporaryHand()
        } else {
            guard model.tools.heldTool != nil else { return }
            model.tools.endTemporaryHand()
        }
        toolChanged()
    }
}

/// How the scroll view and the taps take touches, from the touch policy and the tool.
struct AppliedTouchPolicy: Equatable {
    var policy: TouchPolicy
    /// «Mano» is the tool.
    var hand: Bool

    /// One finger scrolls unless fingers draw; with «Mano» one contact of any kind scrolls.
    var panTouchesRequired: Int { hand ? 1 : policy.panTouchesRequired }

    /// The Pencil never scrolls (it draws) and a trackpad / mouse drag draws like the Mac's mouse — except with «Mano»,
    /// where the Pencil and a pointer drag pan like a finger. (A trackpad's two-finger scroll always scrolls.)
    var panTouchTypes: [UITouch.TouchType] { hand ? [.direct, .pencil, .indirectPointer] : [.direct] }

    /// The double tap (zoom toggle) also takes the Pencil with «Mano».
    var doubleTapTouchTypes: [UITouch.TouchType] { hand ? [.direct, .pencil] : [.direct] }
}

/// «Formas»: the shape the drag draws (line, arrow, rectangle, ellipse, triangle), as on macOS.
enum PadShapes {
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
}

