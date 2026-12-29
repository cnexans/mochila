import LienzoCore
import SwiftUI

/// Sidebar "Mapa de tableros": the board hierarchy as a small tree graph (child edges solid,
/// references between boards dashed). The current board is highlighted; click a node to open it.
struct BoardMapView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("sidebar.boardMap.expanded") private var expanded = true
    @State private var graph = BoardGraph.empty
    @State private var hovered: String?

    static let height: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("Mapa de tableros")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if expanded, let hovered, let node = graph.node(hovered) {
                        Text(node.title)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 120, alignment: .trailing)
                    }
                }
                .foregroundStyle(Theme.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Ocultar mapa de tableros" : "Mostrar mapa de tableros")
            .accessibilityIdentifier(AccessibilityID.sidebarBoardMapToggle)
            if expanded {
                GeometryReader { geometry in
                    let placement = BoardMapPlacement(graph: graph, size: geometry.size)
                    ZStack(alignment: .topLeading) {
                        BoardMapCanvas(graph: graph, placement: placement, currentId: app.navigation.currentBoardId, hoveredId: hovered)
                            .equatable()
                        ForEach(graph.nodes) { node in
                            let point = placement.point(for: node)
                            Button { app.navigate(to: node.id) } label: {
                                Color.clear.frame(width: 16, height: 16).contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help(node.title)
                            .onHover { inside in
                                if inside { hovered = node.id } else if hovered == node.id { hovered = nil }
                            }
                            .accessibilityLabel(node.title)
                            .accessibilityAddTraits(node.id == app.navigation.currentBoardId ? [.isSelected] : [])
                            .accessibilityIdentifier(AccessibilityID.sidebarBoardMapNode(node.id))
                            .position(point)
                        }
                    }
                }
                .frame(height: Self.height)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.canvasBackground))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.5))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Mapa de tableros")
                .accessibilityIdentifier(AccessibilityID.sidebarBoardMap)
            }
        }
        .task(id: app.library.revision) {
            // Debounced: an agent applying many batches in a row rebuilds the graph once. The very
            // first load is immediate.
            if !graph.nodes.isEmpty {
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { return }
            }
            let store = app.store
            if let loaded = try? await AppModel.background({ try BoardGraph.load(from: store) }), !Task.isCancelled, loaded != graph {
                graph = loaded
            }
        }
    }
}

/// Maps layout units of a `BoardGraph` to points in a view of `size`.
struct BoardMapPlacement: Equatable {
    var origin: CGPoint
    var unit: CGSize

    static let padding: CGFloat = 14
    static let maxUnit = CGSize(width: 34, height: 30)

    init(graph: BoardGraph, size: CGSize) {
        let extent = graph.extent
        let availableW = max(1, size.width - Self.padding * 2)
        let availableH = max(1, size.height - Self.padding * 2)
        let ux = extent.width > 0 ? min(Self.maxUnit.width, availableW / extent.width) : 0
        let uy = extent.height > 0 ? min(Self.maxUnit.height, availableH / extent.height) : 0
        unit = CGSize(width: ux, height: uy)
        origin = CGPoint(x: (size.width - extent.width * ux) / 2, y: (size.height - extent.height * uy) / 2)
    }

    func point(for node: BoardGraph.Node) -> CGPoint {
        CGPoint(x: origin.x + node.position.x * unit.width, y: origin.y + node.position.y * unit.height)
    }
}

private struct BoardMapCanvas: View, Equatable {
    let graph: BoardGraph
    let placement: BoardMapPlacement
    let currentId: String?
    let hoveredId: String?

    var body: some View {
        Canvas { context, size in
            var points: [String: CGPoint] = [:]
            for node in graph.nodes { points[node.id] = placement.point(for: node) }
            for edge in graph.edges {
                guard let a = points[edge.from], let b = points[edge.to] else { continue }
                var path = Path()
                path.move(to: a)
                switch edge.kind {
                case .child:
                    path.addLine(to: b)
                    context.stroke(path, with: .color(Theme.connection.opacity(0.7)), lineWidth: 1)
                case .ref:
                    let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    let dx = b.x - a.x, dy = b.y - a.y
                    let length = max(1, hypot(dx, dy))
                    let bend = min(18, length * 0.25)
                    let control = CGPoint(x: mid.x - dy / length * bend, y: mid.y + dx / length * bend)
                    path.addQuadCurve(to: b, control: control)
                    context.stroke(path, with: .color(Theme.reference.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            }
            for node in graph.nodes {
                guard let p = points[node.id] else { continue }
                let isCurrent = node.id == currentId
                let isHovered = node.id == hoveredId
                let radius: CGFloat = isCurrent ? 5.5 : (node.depth == 0 ? 4.5 : 3.5)
                let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(isCurrent ? Theme.selection : Theme.minimapCard))
                if isCurrent || isHovered {
                    context.stroke(Path(ellipseIn: rect.insetBy(dx: -2.5, dy: -2.5)),
                                   with: .color(Theme.selection.opacity(isCurrent ? 0.45 : 0.3)), lineWidth: 1.5)
                }
            }
            // Only the current board is named: neighbours are closer than their names are long. The pointed one
            // shows its name in the header.
            if let node = graph.nodes.first(where: { $0.id == currentId }), let p = points[node.id] {
                func label(_ title: String) -> GraphicsContext.ResolvedText {
                    context.resolve(Text(title).font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.selection))
                }
                let room = size.width - 12
                var title = node.title
                var text = label(title)
                while !title.isEmpty, text.measure(in: CGSize(width: 10_000, height: 100)).width > room {
                    title.removeLast()
                    text = label(title + "…")
                }
                // Whole inside the map, even for a board next to its border.
                let half = text.measure(in: CGSize(width: 10_000, height: 100)).width / 2
                let x = min(max(p.x, half + 6), size.width - half - 6)
                context.draw(text, at: CGPoint(x: x, y: p.y + 11), anchor: .top)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
