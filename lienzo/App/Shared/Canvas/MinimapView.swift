import LienzoCore
import SwiftUI

/// Maps between the board (world) and a minimap of a given size.
struct MinimapGeometry: Equatable {
    /// World rect shown by the minimap (content ∪ visible area, with margin).
    var world: CGRect
    var size: CGSize

    /// Fits `content` and `visible` into `size`, keeping the aspect ratio.
    init(content: CGRect?, visible: CGRect, size: CGSize) {
        var world = content.map { $0.union(visible) } ?? visible
        let margin = max(world.width, world.height) * 0.04
        world = world.insetBy(dx: -margin, dy: -margin)
        // Match the minimap aspect ratio so the scale is uniform.
        let aspect = size.width / max(size.height, 1)
        if world.width / max(world.height, 1) > aspect {
            let h = world.width / aspect
            world = CGRect(x: world.minX, y: world.midY - h / 2, width: world.width, height: h)
        } else {
            let w = world.height * aspect
            world = CGRect(x: world.midX - w / 2, y: world.minY, width: w, height: world.height)
        }
        self.world = world
        self.size = size
    }

    var scale: CGFloat { size.width / max(world.width, 1) }

    func toMinimap(_ r: CGRect) -> CGRect {
        CGRect(x: (r.minX - world.minX) * scale, y: (r.minY - world.minY) * scale, width: r.width * scale, height: r.height * scale)
    }

    func toWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: world.minX + p.x / scale, y: world.minY + p.y / scale)
    }
}

/// Bottom-right overview of the board: every card as a block (tinted with its color), the visible
/// area as a blue rectangle. Click or drag to move the viewport there.
struct MinimapView: View {
    @Environment(AppModel.self) private var app

    static let size = CGSize(width: 190, height: 124)

    /// Mapping frozen while dragging: the live mapping depends on the visible rect, which the drag
    /// itself moves, so the same pointer position would map to a different world point.
    @State private var dragGeometry: MinimapGeometry?

    var body: some View {
        let document = app.document
        let canvas = app.canvas
        if canvas.showsMinimap, !document.items.isEmpty, canvas.canvasSize.width > 420 {
            let visible = canvas.viewport.visibleWorldRect(in: canvas.canvasSize)
            let geometry = dragGeometry ?? MinimapGeometry(content: document.layout.contentBounds, visible: visible, size: Self.size)
            // The blocks are drawn by an equatable layer keyed on the layout and the mapping, so panning
            // (which only moves the viewport rectangle) does not redraw 500 blocks every frame.
            ZStack(alignment: .topLeading) {
                MinimapBlocksLayer(document: document, layoutRevision: document.layoutRevision, geometry: geometry)
                    .equatable()
                MinimapViewportRect(rect: geometry.toMinimap(visible))
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragGeometry == nil { dragGeometry = geometry }
                        app.centerViewport(on: (dragGeometry ?? geometry).toWorld(value.location))
                    }
                    .onEnded { _ in dragGeometry = nil }
            )
            .help("Mapa del tablero: haz clic para ir a esa zona")
            .accessibilityElement()
            .accessibilityLabel("Minimapa")
            .accessibilityValue("\(document.items.count) tarjetas")
            .accessibilityIdentifier(AccessibilityID.minimap)
        }
    }
}

/// Every card of the board as a block, in one Canvas pass. Equatable on the layout revision and the
/// mapping: it reads the document's layout only when one of them changes.
private struct MinimapBlocksLayer: View, Equatable {
    struct Block: Equatable {
        var rect: CGRect
        var color: ItemColor?
        var isColumn: Bool
    }

    let document: BoardDocument
    let layoutRevision: Int
    let geometry: MinimapGeometry

    nonisolated static func == (a: MinimapBlocksLayer, b: MinimapBlocksLayer) -> Bool {
        a.document === b.document && a.layoutRevision == b.layoutRevision && a.geometry == b.geometry
    }

    private func blocks() -> [Block] {
        let layout = document.layout
        var result: [Block] = []
        result.reserveCapacity(layout.drawOrder.count)
        for id in layout.drawOrder {
            guard let frame = layout.frame(of: id), let item = document.item(id) else { continue }
            result.append(.init(rect: geometry.toMinimap(frame), color: item.look == .sticky ? item.color ?? .yellow : item.color, isColumn: item.kind == .column))
        }
        return result
    }

    var body: some View {
        let blocks = blocks()
        Canvas { context, _ in
            for block in blocks {
                let rect = block.rect.width < 1.5 || block.rect.height < 1.5
                    ? CGRect(x: block.rect.minX, y: block.rect.minY, width: max(1.5, block.rect.width), height: max(1.5, block.rect.height))
                    : block.rect
                let path = Path(roundedRect: rect, cornerRadius: min(2, rect.width / 4))
                if block.isColumn {
                    context.fill(path, with: .color(Theme.columnBackground))
                    context.stroke(path, with: .color(Theme.cardBorder), lineWidth: 0.5)
                } else {
                    context.fill(path, with: .color(block.color == nil ? Theme.minimapCard : Theme.accent(block.color).opacity(0.75)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// The visible area on the minimap.
private struct MinimapViewportRect: View, Equatable {
    let rect: CGRect

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Theme.selection.opacity(0.08))
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Theme.selection, lineWidth: 1.2))
            .frame(width: max(0, rect.width), height: max(0, rect.height))
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }
}

/// Placeholders of cards being created from pasted / dropped URLs (dashed outline + spinner).
struct PendingCardsLayer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let boardId = app.navigation.currentBoardId
        let pendingCards = app.canvas.pendingCards.filter { $0.boardId == boardId }
        if !pendingCards.isEmpty {
            placeholders(pendingCards, viewport: app.canvas.viewport)
        }
    }

    private func placeholders(_ pendingCards: [PendingCard], viewport: Viewport) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(pendingCards) { pending in
                let frame = viewport.toScreen(pending.frame)
                HStack(spacing: 8) {
                    Spinner(color: Theme.selection)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Obteniendo vista previa…")
                            .font(.system(size: 12, weight: .semibold))
                        Text(pending.label)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(12)
                .frame(width: frame.width, height: frame.height, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.cardRadius * viewport.scale, style: .continuous)
                    .fill(Theme.cardBackground.opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius * viewport.scale, style: .continuous)
                    .strokeBorder(Theme.selection.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                .offset(x: frame.minX, y: frame.minY)
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityID.pendingCard)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
