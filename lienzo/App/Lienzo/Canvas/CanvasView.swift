import LienzoCore
import SwiftUI

/// The infinite canvas of the current board.
///
/// Layers, back to front: dotted background, background hit area (marquee, click, double-click),
/// connection arrows, cards (only those intersecting the viewport + margin), connection labels,
/// marquee rectangle, handles of the selected connection, inline editors, zoom control. Pan/zoom/keyboard come from
/// `CanvasEventMonitor`.
struct CanvasView: View {
    @Environment(AppModel.self) private var app
    @State private var isDropTargeted = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                // Reads the viewport itself: this body does not depend on it.
                DotGridLayer()
                // Background hit area, cards and connection labels (hosted in world coordinates, CA6).
                MacCanvasContent()
                PendingCardsLayer()
                VideoPlayerLayer()
                MarqueeOverlay()
                ConnectionHandlesLayer()
                InlineEditorsLayer()
                EmptyBoardHint()
                EmptyBoardTemplates()
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .coordinateSpace(name: CanvasSpace.name)
            .clipped()
            .background(CanvasEventMonitor(app: app))
            // Files, images, URLs, text, `.lienzo` archives and boards dragged from the sidebar.
            .onDrop(of: PasteboardReader.dropTypes, isTargeted: $isDropTargeted) { providers, location in
                app.handleDrop(providers: providers, at: location)
            }
            .overlay { if isDropTargeted { DropHighlight() } }
            .onAppear { updateSize(geometry.size) }
            .onChange(of: geometry.size) { _, size in updateSize(size) }
        }
        .overlay(alignment: .bottomLeading) { ZoomControl().padding(12) }
        .overlay(alignment: .bottomTrailing) { MinimapView().padding(12) }
        .overlay(alignment: .top) { ConnectionFormBar().padding(.top, 10) }
        .overlay(alignment: .topLeading) { if RenderLatencyProbe.isEnabled { RenderLatencyProbeView() } }
        .environment(\.openURL, OpenURLAction { url in
            app.openNoteLink(url) ? .handled : .systemAction
        })
        // The accessibility element is the canvas area itself: the background below extends under the
        // floating sidebar and the toolbar (macOS 26) and must not widen the element's frame.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lienzo")
        .accessibilityIdentifier(AccessibilityID.canvas)
        .background(Theme.canvasBackground)
    }

    private func updateSize(_ size: CGSize) {
        guard app.canvas.canvasSize != size else { return }
        app.canvas.canvasSize = size
        app.applyPendingViewport()
    }
}

/// Transparent area under the cards: click deselects (or selects a connection), double-click
/// creates a note, drag draws a selection marquee. It lives in the hosted world content
/// (`WorldContainerView`), under the cards, so SwiftUI decides between a card and the background.
struct CanvasBackgroundHitArea: View {
    @Environment(AppModel.self) private var app
    @Environment(\.canvasPoint) private var canvasPoint

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(CanvasSpace.name))
                    .onChanged { app.marqueeChanged(start: canvasPoint($0.startLocation), current: canvasPoint($0.location)) }
                    .onEnded { _ in app.marqueeEnded() }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 2, coordinateSpace: .named(CanvasSpace.name))
                    .onEnded { app.backgroundDoubleTapped(at: canvasPoint($0.location)) }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 1, coordinateSpace: .named(CanvasSpace.name))
                    .onEnded { app.backgroundTapped(at: canvasPoint($0.location)) }
            )
            .accessibilityHidden(true)
    }
}
