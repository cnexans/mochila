import LienzoCore
import SwiftUI

/// Connections, visible cards and connection labels for the current viewport, transformed by SwiftUI (the
/// iPad canvas and offscreen snapshots; the Mac canvas hosts `WorldContent` in an AppKit view instead, see
/// `WorldHostView`).
///
/// Cards and connection labels are laid out in world coordinates (`WorldContent`) inside one container that
/// the viewport transform (scale + offset) is applied to as a whole, so a pan or zoom step changes one
/// transform. What is rendered (`CanvasModel.cardRender`) changes only when the visible area leaves the
/// rendered rectangle, and card bodies are not re-evaluated by panning or zooming (CA6).
struct CanvasContentLayers: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let viewport = app.canvas.viewport
        ZStack(alignment: .topLeading) {
            ConnectionsOverlay()
            WorldContent()
                .geometryGroup()
                .scaleEffect(viewport.scale, anchor: .topLeading)
                .offset(x: viewport.offset.x, y: viewport.offset.y)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(CanvasHoverTracking(app: app))
    }
}

/// Connection arrows (and the dashed preview while connecting) in screen space, for the current viewport.
struct ConnectionsOverlay: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let viewport = app.canvas.viewport
        ConnectionsLayer(connections: drawnConnections(viewport: viewport, size: app.canvas.canvasSize),
                         preview: connectPreview(viewport: viewport), scale: viewport.scale)
            .equatable()
    }

    /// Margin (screen points) around the canvas within which arrows are drawn.
    static let margin: CGFloat = 120

    private func drawnConnections(viewport: Viewport, size: CGSize) -> [DrawnConnection] {
        let screen = CGRect(origin: .zero, size: size).insetBy(dx: -Self.margin, dy: -Self.margin)
        let selected = app.canvas.selectedConnectionId
        var result: [DrawnConnection] = []
        for connection in app.document.connections {
            guard let route = app.connectionRoute(connection, in: viewport), Self.box(of: route).intersects(screen) else { continue }
            result.append(DrawnConnection(id: connection.id, route: route, color: connection.color, style: connection.style,
                                          label: connection.label, isSelected: connection.id == selected))
        }
        return result
    }

    /// Bounding box of an arrow; never empty (horizontal and vertical arrows have no height or width).
    static func box(of route: ConnectionRoute) -> CGRect { CGRect(route.bounds).insetBy(dx: -1, dy: -1) }

    private func connectPreview(viewport: Viewport) -> ConnectionGeometry.Segment? {
        guard let state = app.canvas.connectDrag, let from = app.displayFrame(state.fromId) else { return nil }
        let rect = viewport.toScreen(from)
        let start = CGPoint(x: rect.maxX, y: rect.midY)
        if let target = state.targetId, let targetFrame = app.displayFrame(target),
           let segment = ConnectionGeometry.segment(from: rect, to: viewport.toScreen(targetFrame)) {
            return segment
        }
        return ConnectionGeometry.Segment(start: start, end: state.pointer)
    }
}

/// The cards and connection labels of `CanvasModel.cardRender`, in world coordinates (a card at world
/// (x, y) is drawn at (x, y) of this view). It reads neither the viewport nor the exact zoom.
struct WorldContent: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let render = app.canvas.cardRender
        ZStack(alignment: .topLeading) {
            CanvasCardsLayer(cullRect: render.cullRect, lod: render.lod, mediaScale: render.mediaScale)
                .equatable()
            ConnectionLabelsLayer(labels: connectionLabels(in: render.cullRect), editingId: app.canvas.labelEditing?.connectionId,
                                  showsText: !render.lod, canvas: app.canvas)
                .equatable()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Label chips (and accessibility targets) of the connections whose arrow or cards intersect `cullRect`,
    /// halfway along each arrow in world coordinates (the zoom only moves the gaps at both ends).
    private func connectionLabels(in cullRect: CGRect) -> [ConnectionLabel] {
        guard !cullRect.isNull else { return [] }
        let selected = app.canvas.selectedConnectionId
        var result: [ConnectionLabel] = []
        for connection in app.document.connections {
            guard let from = app.displayFrame(connection.fromId), let to = app.displayFrame(connection.toId),
                  let route = app.connectionRoute(connection),
                  from.union(to).union(ConnectionsOverlay.box(of: route)).intersects(cullRect) else { continue }
            result.append(ConnectionLabel(id: connection.id, midpoint: CGPoint(route.midpoint), label: connection.label,
                                          isSelected: connection.id == selected))
        }
        return result
    }
}

/// World rectangle whose cards are rendered: the visible rect grown by the render margin, snapped outward
/// to a grid of half that margin, so panning by less than a grid step keeps exactly the same rectangle
/// (and so the same rendered cards).
enum CardCulling {
    static func rect(viewport: Viewport, canvasSize: CGSize, margin: CGFloat) -> CGRect {
        let scale = max(viewport.scale, 0.01)
        let visible = viewport.visibleWorldRect(in: canvasSize)
        // Grid step in world units: half the screen margin, rounded to a power of two so that zooming
        // around does not produce a different grid for every scale.
        let step = pow(2, (log2(max(margin / 2 / scale, 1))).rounded(.up))
        let grown = visible.insetBy(dx: -margin / 2 / scale, dy: -margin / 2 / scale)
        let minX = (grown.minX / step).rounded(.down) * step, minY = (grown.minY / step).rounded(.down) * step
        let maxX = (grown.maxX / step).rounded(.up) * step, maxY = (grown.maxY / step).rounded(.up) * step
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// The cards intersecting `cullRect`, each at its world frame and world size. The canvas applies the
/// viewport transform to the whole layer. Equatable on its inputs: it reads neither the viewport nor the
/// exact zoom, so pan and zoom steps that keep the same `cullRect` do not re-evaluate it.
struct CanvasCardsLayer: View, Equatable {
    @Environment(AppModel.self) private var app
    let cullRect: CGRect
    /// Zoomed far out (`CardRenderState.lodScale`): cards show their title only.
    let lod: Bool
    /// `CardScale.media` of the zoom.
    let mediaScale: CGFloat

    nonisolated static func == (a: CanvasCardsLayer, b: CanvasCardsLayer) -> Bool {
        a.cullRect == b.cullRect && a.lod == b.lod && a.mediaScale == b.mediaScale
    }

    /// Tiles intersecting `cullRect`, as (key, ids). Dragged cards always render on top of everything else:
    /// their tiles come last, with the dragged cards at their end (a card never leaves its tile during a
    /// gesture, which would cancel the gesture).
    private func renderedTiles() -> [(key: CardTile.Key, ids: [String])] {
        let layout = app.document.layout
        var tiles = layout.tiles(intersecting: cullRect).map { (key: $0.key, ids: $0.ids) }
        guard let drag = app.canvas.drag else { return tiles }
        func isLifted(_ id: String) -> Bool {
            drag.startFrames[id] != nil || (layout.columnOf[id].map { drag.startFrames[$0] != nil } ?? false)
        }
        let liftedTiles = layout.tiles.filter { $0.ids.contains(where: isLifted) }
        let liftedKeys = Set(liftedTiles.map(\.key))
        tiles.removeAll { liftedKeys.contains($0.key) }
        for tile in liftedTiles {
            tiles.append((key: tile.key, ids: tile.ids.filter { !isLifted($0) } + tile.ids.filter(isLifted)))
        }
        return tiles
    }

    var body: some View {
        let canvas = app.canvas
        let document = app.document
        let layout = document.layout
        let selection = canvas.selection
        let singleSelection = selection.count == 1
        let drag = canvas.drag
        let connectSource = canvas.connectDrag?.fromId
        let connectTarget = canvas.connectDrag?.targetId
        let handlesAllowed = !lod && drag == nil && canvas.resize == nil && canvas.marquee == nil
        let agentEdits = app.library.agentEdits
        let flash = canvas.flash
        let editingId = canvas.editing?.itemId
        let hidesEditedNote = canvas.editing?.mode == .noteText
        let playingId = canvas.playingVideoId
        let loadingPreviews = canvas.loadingPreviews
        // One equatable view per tile, holding one equatable view per card with no modifier around it: when
        // the culled set changes, SwiftUI compares the tiles and only visits those that changed.
        var tileViews: [CardTileView] = []
        for tile in renderedTiles() {
            var cards: [CanvasCardView] = []
            var origins: [CGPoint] = []
            for id in tile.ids {
                guard let item = document.item(id), let frame = app.displayFrame(id) else { continue }
                let inColumn = layout.columnOf[id] != nil
                cards.append(CanvasCardView(
                    item: item,
                    size: frame.size,
                    // Zoomed-out cards use the layout height (their simplified content must not
                    // resize them, or column stacks would overlap).
                    autoHeight: !lod && item.kind != .column && CardMetrics.fixedHeight(of: item, width: frame.width) == nil,
                    detail: detail(for: item, drag: drag),
                    isSelected: selection.contains(id),
                    showsResizeHandle: singleSelection && selection.contains(id) && !inColumn && !lod
                        && editingId != id && (drag == nil),
                    connectHandle: connectSource == id ? .forced
                        : (handlesAllowed && connectSource == nil && editingId != id ? .onHover : .hidden),
                    isConnectTarget: connectTarget == id,
                    isDropTarget: drag?.dropTarget?.columnId == id,
                    isLifted: drag.map { $0.startFrames[id] != nil } ?? false,
                    lodTitle: lod ? lodTitle(for: item) : nil,
                    // Only media cards depend on the zoom bucket.
                    mediaScale: item.kind == .link || item.kind == .video || item.kind == .image ? mediaScale : 1,
                    agentEdit: agentEdits[id],
                    flash: flash?.itemId == id ? flash : nil,
                    isPlayingVideo: playingId == id,
                    isLoadingPreview: loadingPreviews.contains(id),
                    // The inline note editor is drawn over the card in screen space.
                    isHidden: editingId == id && hidesEditedNote,
                    app: app
                ))
                origins.append(frame.origin)
            }
            tileViews.append(CardTileView(key: tile.key, cards: cards, origins: origins))
        }
        return ZStack(alignment: .topLeading) {
            ForEach(tileViews, id: \.key) { tile in
                tile.equatable().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func detail(for item: Item, drag: CardDragState?) -> CardDetail {
        let document = app.document
        switch item.kind {
        case .board: return .board(document.boardCards[item.id])
        case .ref: return .ref(document.refCards[item.id])
        case .image: return .image(document.images[item.id])
        case .link, .video: return .link(document.linkPreviews[item.id])
        case .column:
            let layout = document.layout
            let children = layout.childrenOf[item.id] ?? []
            var lineY: CGFloat?
            if let target = drag?.dropTarget, target.columnId == item.id, let frame = layout.frame(of: item.id),
               let y = layout.insertionLineY(inColumn: item.id, index: target.index, excluding: drag?.idSet ?? []) {
                lineY = y - frame.minY
            }
            return .column(childCount: children.count, dropLineY: lineY)
        default: return .none
        }
    }

    private func lodTitle(for item: Item) -> String {
        let document = app.document
        switch item.kind {
        case .board: return document.boardCards[item.id]?.title ?? "Tablero"
        case .ref: return document.refCards[item.id].map { $0.cardTitle ?? $0.boardTitle } ?? "Referencia"
        case .image: return document.images[item.id]?.title ?? "Imagen"
        default: return item.intrinsicTitle ?? ""
        }
    }
}

/// The cards of one `CardTile`, at their world positions. Equatable on its cards (whose own equality ignores
/// the app model), so tiles that did not change are skipped as a whole.
struct CardTileView: View, Equatable {
    let key: CardTile.Key
    let cards: [CanvasCardView]
    let origins: [CGPoint]

    var body: some View {
        WorldLayout(origins: origins) {
            ForEach(cards, id: \.item.id) { card in
                card.equatable()
            }
        }
    }
}

/// Where `WorldLayout` puts a subview: `anchor` of the subview at `point` (world coordinates).
struct WorldPlacement: LayoutValueKey, Equatable {
    static let defaultValue = WorldPlacement(point: .zero, anchor: .topLeading)

    var point: CGPoint
    var anchor: UnitPoint
}

/// Places every subview at the size it picks for itself, its top-left corner at `origins[i]` (world
/// coordinates; with no origin given, its `WorldPlacement`), and takes the size it is offered. Unlike a
/// `ZStack`, it neither measures its subviews to size itself nor asks them for alignment guides, so inserting
/// or removing a card does not lay out all the others again.
struct WorldLayout: Layout {
    var origins: [CGPoint] = []

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            let placement = index < origins.count
                ? WorldPlacement(point: origins[index], anchor: .topLeading) : subview[WorldPlacement.self]
            subview.place(at: CGPoint(x: bounds.minX + placement.point.x, y: bounds.minY + placement.point.y),
                          anchor: placement.anchor, proposal: .unspecified)
        }
    }
}

/// Inner outline shown while something is dragged over the canvas.
struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Theme.selection.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
            .padding(6)
            .overlay(alignment: .top) {
                Text("Suelta para añadir al tablero")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Theme.selection))
                    .padding(.top, 16)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Rubber-band selection rectangle.
struct MarqueeOverlay: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let rect = app.canvas.marquee?.screenRect(in: app.canvas.viewport) {
            Rectangle()
                .fill(Theme.selection.opacity(0.08))
                .overlay(Rectangle().strokeBorder(Theme.selection.opacity(0.8), lineWidth: 1))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
                .accessibilityIdentifier(AccessibilityID.marquee)
        }
    }
}

/// Hint shown on an empty board.
struct EmptyBoardHint: View {
    @Environment(AppModel.self) private var app

    #if os(macOS)
    static let createHint = "Haz doble clic para crear una nota"
    #else
    static let createHint = "Toca dos veces para crear una nota"
    #endif

    var body: some View {
        if app.document.board != nil, app.document.items.isEmpty, app.canvas.editing == nil {
            VStack(spacing: 6) {
                Image(systemName: "hand.point.up.left")
                    .font(.system(size: 26))
                Text(Self.createHint)
                    .font(.system(size: 14, weight: .medium))
                Text("o usa la barra de herramientas para añadir enlaces, imágenes, columnas y tableros")
                    .font(.system(size: 12))
            }
            .foregroundStyle(Theme.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AccessibilityID.emptyBoardHint)
        }
    }
}

/// Bottom-left zoom control: −, percentage (click = 100 %), +, fit.
struct ZoomControl: View {
    @Environment(AppModel.self) private var app

    /// Minimum tappable size of each button (touch on iPad; the Mac keeps the compact control).
    #if os(iOS)
    private let hitSize: CGFloat = 34
    #else
    private let hitSize: CGFloat = 0
    #endif

    var body: some View {
        HStack(spacing: 2) {
            Button { app.zoomOut() } label: { icon("Alejar", "minus") }
                .help("Alejar (⌘−)")
                .accessibilityIdentifier(AccessibilityID.zoomOut)
            Button { app.resetZoom() } label: {
                Text("\(app.zoomPercent) %")
                    .monospacedDigit()
                    .frame(minWidth: 44, minHeight: hitSize)
                    .contentShape(Rectangle())
            }
            .help("Tamaño real (⌘0)")
            .accessibilityLabel("Zoom \(app.zoomPercent) %, tamaño real")
            .accessibilityIdentifier(AccessibilityID.zoomLabel)
            Button { app.zoomIn() } label: { icon("Acercar", "plus") }
                .help("Acercar (⌘+)")
                .accessibilityIdentifier(AccessibilityID.zoomIn)
            Divider().frame(height: 14)
            Button { app.zoomToFit() } label: { icon("Encajar todo", "arrow.up.left.and.arrow.down.right") }
                .help("Encajar todo (⇧⌘0)")
                .accessibilityIdentifier(AccessibilityID.zoomFit)
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 0.5))
    }

    private func icon(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .frame(minWidth: hitSize, minHeight: hitSize)
            .contentShape(Rectangle())
    }
}


