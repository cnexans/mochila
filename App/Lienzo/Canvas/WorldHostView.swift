import AppKit
import LienzoCore
import SwiftUI

/// The Mac canvas's cards and connection labels (`WorldContent`), hosted in an AppKit view whose bounds
/// carry the viewport transform (CA6).
///
/// A SwiftUI transform (`scaleEffect` / `offset`) on the cards' container makes SwiftUI revisit every
/// rendered card on each pan or zoom step (their transforms and hit-testing geometry depend on it), which
/// costs time in proportion to the cards on screen. Here the world content lives in its own
/// `NSHostingView`, inside a container whose `bounds` map world points to canvas points: a pan or zoom step
/// only changes those bounds, and Core Animation moves the already rendered layers. SwiftUI only works when
/// the rendered set changes (`CanvasModel.cardRender`).
///
/// The hosted content also holds the canvas's background hit area (under the cards): an `NSHostingView`
/// claims every point it covers, so SwiftUI decides between a card and the background.
///
/// Raster scale: SwiftUI draws the content at `HostOrigin.scale` (a `scaleEffect` inside the hosting view)
/// and the container's bounds only add the ratio between the zoom and that scale. While the zoom changes
/// the ratio absorbs it (no SwiftUI work); once the viewport has been still for `rasterSettleDelay`, the
/// raster scale is set to the zoom (one SwiftUI pass): text is drawn sharp at the new zoom, and the
/// accessibility frames SwiftUI reports (which ignore an AppKit bounds scale) are exact again.
///
/// Coordinates: the hosted content's `CanvasSpace` coordinate space is (world - origin) × raster scale.
/// Card and background gestures convert it back to canvas points through the `canvasPoint` environment
/// value.
struct WorldHostView: NSViewRepresentable {
    let app: AppModel
    let viewport: Viewport

    func makeNSView(context: Context) -> WorldContainerView {
        WorldContainerView(app: app)
    }

    func updateNSView(_ view: WorldContainerView, context: Context) {
        view.apply(viewport)
    }
}

/// Container of the hosted world content; see `WorldHostView`.
final class WorldContainerView: NSView {
    private let app: AppModel
    private let host: NSHostingView<AnyView>
    private let origin = HostOrigin()
    private var viewport = Viewport()

    /// World rectangle covered by the hosting view: the rendered cards always lie inside it. It only grows
    /// (in steps of `hostStep`), so the hosted content is rarely laid out again because of it.
    private var hostRect = CGRect.null
    private static let hostStep: CGFloat = 4096

    init(app: AppModel) {
        self.app = app
        let origin = origin
        host = NSHostingView(rootView: AnyView(EmptyView()))
        super.init(frame: .zero)
        host.rootView = AnyView(
            HostedWorldContent(origin: origin)
                .environment(app)
                .environment(\.canvasPoint, CanvasPointConverter { [weak app, origin] point in
                    guard let app else { return point }
                    return app.canvas.viewport.toScreen(origin.world(fromHost: point))
                })
        )
        // The hosted content neither sizes the container nor depends on where it sits in the window: without
        // this, every zoom step changes the hosting view's safe area and SwiftUI lays out all the cards again.
        host.sizingOptions = []
        host.safeAreaRegions = []
        wantsLayer = true
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    // MARK: Hover

    /// The card under the pointer (`CanvasModel.hoveredCardId`) is tracked here, from AppKit mouse-moved
    /// events and after each viewport change, with the model's geometry. A SwiftUI hover region (per card or
    /// for the whole content) makes SwiftUI hit-test every rendered card on each pan / zoom step (CA6).
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(windowPoint: event.locationInWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateHover(windowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        app.canvasHovered(at: nil)
    }

    /// `windowPoint` nil: the current pointer position (after a pan or zoom under a still pointer).
    private func updateHover(windowPoint: NSPoint? = nil) {
        guard let window else { return }
        // Container coordinates are host coordinates (see `applyBounds`).
        let local = convert(windowPoint ?? window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(local) {
            app.canvasHovered(at: viewport.toScreen(origin.world(fromHost: local)))
        } else if app.canvas.hoveredCardId != nil {
            app.canvasHovered(at: nil)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyBounds()
    }

    /// After the zoom has been still this long, the content is drawn again at the zoom (see the type).
    static let rasterSettleDelay: TimeInterval = 0.3
    private var rasterSettle: DispatchWorkItem?

    func apply(_ viewport: Viewport) {
        let moved = viewport != self.viewport
        let zoomed = viewport.scale != self.viewport.scale
        self.viewport = viewport
        if origin.scale == 0 { origin.scale = max(viewport.scale, 0.01) }
        updateHostRect()
        applyBounds()
        if moved { updateHover() }
        if zoomed { scheduleRasterSettle() }
    }

    private func scheduleRasterSettle() {
        rasterSettle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let zoom = max(self.viewport.scale, 0.01)
            guard abs(zoom - self.origin.scale) > 0.0001 else { return }
            self.origin.scale = zoom
            self.layoutHost()
            self.applyBounds()
        }
        rasterSettle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rasterSettleDelay, execute: work)
    }

    /// Bounds in host coordinates: canvas point p shows world point w = (p - offset) / zoom, which the host
    /// draws at (w - origin) × raster scale.
    private func applyBounds() {
        let zoom = max(viewport.scale, 0.01)
        let raster = origin.scale > 0 ? origin.scale : zoom
        let size = frame.size
        guard size.width > 0, size.height > 0 else { return }
        let bounds = CGRect(x: (-viewport.offset.x / zoom - origin.point.x) * raster,
                            y: (-viewport.offset.y / zoom - origin.point.y) * raster,
                            width: size.width * raster / zoom, height: size.height * raster / zoom)
        if self.bounds != bounds { self.bounds = bounds }
    }

    private func layoutHost() {
        guard !hostRect.isNull else { return }
        let raster = origin.scale > 0 ? origin.scale : 1
        let frame = CGRect(x: 0, y: 0, width: hostRect.width * raster, height: hostRect.height * raster)
        if host.frame != frame { host.frame = frame }
    }

    /// Grows the hosting view so it covers the rendered rectangle and the board's cards.
    private func updateHostRect() {
        var needed = app.canvas.cardRender.cullRect
        if let content = app.document.layout.contentBounds { needed = needed.isNull ? content : needed.union(content) }
        guard !needed.isNull, hostRect.isNull || !hostRect.contains(needed) else { return }
        let step = Self.hostStep
        let grown = (hostRect.isNull ? needed : hostRect.union(needed)).insetBy(dx: -step / 2, dy: -step / 2)
        let rect = CGRect(x: (grown.minX / step).rounded(.down) * step, y: (grown.minY / step).rounded(.down) * step,
                          width: (grown.width / step).rounded(.up) * step + step, height: (grown.height / step).rounded(.up) * step + step)
        hostRect = rect
        origin.point = rect.origin
        layoutHost()
    }
}

/// Placement of the hosted content: the world point at the hosting view's top-left corner and the raster
/// scale SwiftUI draws at (0 until the first viewport).
@Observable
final class HostOrigin {
    var point: CGPoint = .zero
    var scale: CGFloat = 0

    /// World point of a point in host coordinates.
    func world(fromHost p: CGPoint) -> CGPoint {
        let s = scale > 0 ? scale : 1
        return CGPoint(x: p.x / s + point.x, y: p.y / s + point.y)
    }
}

/// The background hit area, then `WorldContent` drawn so world point w appears at (w - origin) × raster scale.
private struct HostedWorldContent: View {
    let origin: HostOrigin

    var body: some View {
        let scale = origin.scale > 0 ? origin.scale : 1
        ZStack(alignment: .topLeading) {
            CanvasBackgroundHitArea()
            WorldContent()
                .offset(x: -origin.point.x, y: -origin.point.y)
                .geometryGroup()
                .scaleEffect(scale, anchor: .topLeading)
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
            .coordinateSpace(name: CanvasSpace.name)
    }
}

/// The Mac canvas's content: connection arrows in screen space, then the hosted world content.
struct MacCanvasContent: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack(alignment: .topLeading) {
            ConnectionsOverlay()
            WorldHost()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Reads the viewport and the rendered set (so the hosting view grows with them) for `WorldHostView`.
private struct WorldHost: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let _ = app.canvas.cardRender
        WorldHostView(app: app, viewport: app.canvas.viewport)
    }
}

