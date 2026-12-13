import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI
import UIKit

/// The wet ink a tool gesture draws on the surface while it moves (LibretaCore's renderer, so it looks exactly like
/// the stored stroke). `scale` = surface points per page (or sheet) point.
struct WetInkSpec: Equatable {
    var style: LibretaCore.StrokeStyle
    var scale: CGFloat
}

/// What the hovering Pencil shows before it touches (iPad Pro hover).
enum HoverPreview: Equatable {
    /// A dot of the ink's color and width (diameter in surface points).
    case dot(color: String, diameter: CGFloat)
    /// The eraser's circle.
    case ring(diameter: CGFloat)
    /// A text caret (Resaltar texto, Texto).
    case caret(color: String, height: CGFloat)
    /// A sticky note about to be placed.
    case sticky(color: String)
}

/// The UIKit input surface of a page, a sheet or a sticky note on iPad: it follows one contact at a time with every
/// coalesced and predicted touch, applies palm rejection (`TouchRouter`), draws the wet ink and the hover preview,
/// recognizes pinches, and configures enclosing scroll views so the Pencil never scrolls while it writes.
final class TouchSurfaceView: UIView, UIGestureRecognizerDelegate {
    var router = TouchRouter(policy: SurfacePolicy(handTool: true))
    var wet: WetInkSpec?
    var hover: HoverPreview?
    var onEvent: ((SurfaceEvent) -> Void)?
    var onPinch: ((CGFloat, UIGestureRecognizer.State) -> Void)?
    /// The stroke being drawn (tool role with `wet`).
    private var stroke: WetStroke?
    private var hoverPoint: CGPoint?
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextId = 1
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    private lazy var hoverRecognizer = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        contentMode = .redraw
        // An input layer, not content: VoiceOver reads the page (or sheet) under it (review round 2's audit found it
        // as an unnamed element over every page).
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.delegate = self
        addGestureRecognizer(pinch)
        addGestureRecognizer(hoverRecognizer)
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Configuration

    func configure(policy: SurfacePolicy, wet: WetInkSpec?, hover: HoverPreview?) {
        router.policy = policy
        self.wet = wet
        if self.hover != hover { self.hover = hover; setNeedsDisplay() }
        configureScrollViews()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        configureScrollViews()
    }

    /// Enclosing scroll views: no delayed content touches (the wet ink starts on the first frame); the Pencil pans
    /// them only under Mano; one finger pans unless it annotates.
    func configureScrollViews() {
        var v = superview
        let pencilPans = router.policy.handTool
        var types: [UITouch.TouchType] = [.direct, .indirectPointer]
        if pencilPans { types.append(.pencil) }
        // UI tests: fingers stand for the Pencil, so they must not scroll either.
        if PadTestHooks.touchKind == .pencil, !pencilPans { types.removeAll { $0 == .direct } }
        while let s = v {
            if let scroll = s as? UIScrollView {
                scroll.delaysContentTouches = false
                scroll.panGestureRecognizer.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
                scroll.panGestureRecognizer.minimumNumberOfTouches = router.policy.scrollTouchesRequired
            }
            v = s.superview
        }
    }

    // MARK: Touches

    private func id(_ t: UITouch) -> Int {
        let key = ObjectIdentifier(t)
        if let i = ids[key] { return i }
        let i = nextId
        nextId += 1
        ids[key] = i
        return i
    }

    /// Where this view was in the window when each touch began: a page that slides with the finger (the interactive
    /// turn) keeps reporting the touch in the coordinates it had then, so the drag's translation is the finger's.
    private var beganOrigin: [ObjectIdentifier: CGPoint] = [:]

    private func contact(_ t: UITouch, _ event: UIEvent?) -> Contact {
        let coalesced = event?.coalescedTouches(for: t) ?? [t]
        let predicted = event?.predictedTouches(for: t) ?? []
        let origin = convert(CGPoint.zero, to: nil)
        let began = beganOrigin[ObjectIdentifier(t)] ?? origin
        beganOrigin[ObjectIdentifier(t)] = began
        let dx = origin.x - began.x, dy = origin.y - began.y
        func shifted(_ s: PencilSample) -> PencilSample { var s = s; s.x += Double(dx); s.y += Double(dy); return s }
        let loc = t.location(in: self)
        var c = Contact(id: id(t), kind: TouchKind(t.type), location: CGPoint(x: loc.x + dx, y: loc.y + dy), time: t.timestamp,
                        majorRadius: Double(t.majorRadius),
                        samples: coalesced.map { shifted(PencilSample(touch: $0, in: self)) },
                        predicted: predicted.map { shifted(PencilSample(touch: $0, in: self, predicted: true)) })
        if let kind = PadTestHooks.touchKind, c.kind == .finger {
            c.kind = kind
            c.samples = c.samples.map { var s = $0; s.kind = kind; return s }
            c.predicted = c.predicted.map { var s = $0; s.kind = kind; return s }
        }
        return c
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // The palm can land in the same event as the Pencil: the Pencil first.
        for t in touches.sorted(by: { a, _ in a.type == .pencil }) { dispatch(router.began(contact(t, event))) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches { dispatch(router.moved(contact(t, event))) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            dispatch(router.ended(contact(t, event)))
            ids[ObjectIdentifier(t)] = nil
            beganOrigin[ObjectIdentifier(t)] = nil
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            dispatch(router.cancelled(contact(t, event)))
            ids[ObjectIdentifier(t)] = nil
            beganOrigin[ObjectIdentifier(t)] = nil
        }
    }

    /// Recorded sequences (logic tests) go through the same path as real touches.
    func dispatch(_ events: [SurfaceEvent]) {
        for e in events {
            switch e {
            case .began(let d):
                hoverPoint = nil
                if d.role == .tool, let w = wet {
                    stroke = WetStroke(tool: w.style.tool, start: d.startTime, scale: Double(w.scale))
                    stroke?.add(d.samples, predicted: d.predicted)
                    setNeedsDisplay()
                }
                consumed = d.samples.count
                onEvent?(e)
            case .changed(let d):
                if stroke != nil {
                    stroke?.add(Array(d.samples.suffix(max(1, d.samples.count - consumed))), predicted: d.predicted)
                    setNeedsDisplay()
                }
                consumed = d.samples.count
                onEvent?(e)
            case .ended:
                stroke = nil
                consumed = 0
                setNeedsDisplay()
                onEvent?(e)
            case .cancelled:
                stroke = nil
                consumed = 0
                setNeedsDisplay()
                onEvent?(e)
            case .multiTap:
                onEvent?(e)
            }
        }
    }

    private var consumed = 0

    /// The stabilized points of the stroke that just ended, for the `.ended` handler (page space).
    static func inkPoints(_ d: SurfaceDrag, wet: WetInkSpec?) -> [StrokePoint] {
        guard let wet else { return [] }
        var s = WetStroke(tool: wet.style.tool, start: d.startTime, scale: Double(wet.scale))
        s.add(d.samples)
        return s.finish()
    }

    // MARK: Pinch and hover

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        if g.state == .began { dispatch(router.cancelTracked()) }
        onPinch?(g.scale, g.state)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === pinch else { return true }
        return touch.type == .direct && router.acceptsFinger(at: touch.timestamp, majorRadius: Double(touch.majorRadius)) && onPinch != nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        var pencil = false
        if #available(iOS 16.1, *) { pencil = g.zOffset > 0 }
        switch g.state {
        case .began, .changed:
            hoverPoint = pencil && !router.isTracking ? g.location(in: self) : nil
        default:
            hoverPoint = nil
        }
        setNeedsDisplay()
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        if let stroke, let wet {
            let pts = stroke.displayPoints
            if !pts.isEmpty, let content = try? ElementContent.stroke(wet.style, points: pts), let bounds = try? content.bounds() {
                let e = Element(id: "wet", pageId: "wet", zKey: "a0", content: content, bounds: bounds, createdAt: 0, updatedAt: 0)
                ctx.saveGState()
                ctx.scaleBy(x: wet.scale, y: wet.scale)
                InkItems.renderer.draw(PageRenderer.items(for: e).items, in: ctx)
                ctx.restoreGState()
            }
        }
        if let p = hoverPoint, let hover {
            ctx.saveGState()
            switch hover {
            case .dot(let hex, let d):
                ctx.setFillColor(UIColor(hex: hex).withAlphaComponent(0.55).cgColor)
                ctx.fillEllipse(in: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: max(d, 3), height: max(d, 3)))
            case .ring(let d):
                ctx.setStrokeColor(UIColor(Theme.accent).cgColor)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
            case .caret(let hex, let h):
                ctx.setFillColor(UIColor(hex: hex).cgColor)
                ctx.fill(CGRect(x: p.x - 1, y: p.y - h / 2, width: 2, height: h))
            case .sticky(let hex):
                let r = CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)
                ctx.setFillColor(UIColor(hex: hex).withAlphaComponent(0.6).cgColor)
                ctx.addPath(UIBezierPath(roundedRect: r, cornerRadius: 4).cgPath)
                ctx.fillPath()
            }
            ctx.restoreGState()
        }
    }
}

extension UIColor {
    /// `#RRGGBB` or `#RRGGBBAA`.
    convenience init(hex: String) {
        let c = RGBAColor(hex: hex) ?? RGBAColor(hex: "#1D1D1F")!
        self.init(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: CGFloat(c.a) / 255)
    }
}

/// SwiftUI host of `TouchSurfaceView`.
struct TouchSurface: UIViewRepresentable {
    var policy: SurfacePolicy
    var wet: WetInkSpec? = nil
    var hover: HoverPreview? = nil
    var onEvent: (SurfaceEvent) -> Void
    var onPinch: ((CGFloat, UIGestureRecognizer.State) -> Void)? = nil

    func makeUIView(context: Context) -> TouchSurfaceView {
        let v = TouchSurfaceView()
        update(v)
        return v
    }

    func updateUIView(_ v: TouchSurfaceView, context: Context) { update(v) }

    private func update(_ v: TouchSurfaceView) {
        v.configure(policy: policy, wet: wet, hover: hover)
        v.onEvent = onEvent
        v.onPinch = onPinch
    }
}

/// The «Anotar con el dedo» setting (D29; Ajustes → Lectura).
enum PadSettings {
    static var fingerAnnotates: Bool {
        if let v = PadTestHooks.fingerAnnotates { return v }
        return AppDefaults.store.bool(forKey: "settings.fingerAnnotates")
    }
}

/// UI test hooks (Debug builds only; the simulator cannot synthesize Apple Pencil touches):
/// `LECTURAS_UI_TEST_TOUCH_KIND=pencil` makes every finger touch on the input surfaces a Pencil touch (CA4's pencil
/// drag); `LECTURAS_UI_TEST_FINGER_ANNOTATES=1|0` overrides «Anotar con el dedo».
enum PadTestHooks {
    static let touchKind: TouchKind? = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_TOUCH_KIND"].flatMap(TouchKind.init(rawValue:))
        #else
        return nil
        #endif
    }()

    static let fingerAnnotates: Bool? = {
        #if DEBUG
        switch ProcessInfo.processInfo.environment["LECTURAS_UI_TEST_FINGER_ANNOTATES"] {
        case "1": return true
        case "0": return false
        default: return nil
        }
        #else
        return nil
        #endif
    }()
}

extension PointerDrag {
    /// A surface gesture as the shared views see it.
    init(_ d: SurfaceDrag) {
        self.init(start: d.start, location: d.location, translation: d.translation, predictedEndTranslation: d.predictedEndTranslation)
        navigates = d.role == .navigate
        wetInk = d.role == .tool
        tapCount = d.tapCount
        velocity = CGSize(width: d.velocity.dx, height: d.velocity.dy)
    }
}
