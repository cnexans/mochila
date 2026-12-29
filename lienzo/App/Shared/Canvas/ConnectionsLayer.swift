import LienzoCore
import SwiftUI

/// A connection resolved to screen geometry for one frame.
struct DrawnConnection: Identifiable, Equatable {
    var id: String
    /// The arrow in screen coordinates.
    var route: ConnectionRoute
    var color: ItemColor?
    var style: ConnectionStyle?
    var label: String?
    var isSelected: Bool
}

/// Draws connection arrows (and the dashed preview while connecting) in screen space.
/// Labels are separate views (`ConnectionLabelsLayer`) so they can be clicked and edited.
struct ConnectionsLayer: View, Equatable {
    let connections: [DrawnConnection]
    /// Preview line while dragging from a card's connect dot.
    let preview: ConnectionGeometry.Segment?
    let scale: CGFloat

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, _ in
            let lineWidth = max(1.2, min(2.5, 1.6 * scale))
            let arrowSize = max(6, min(14, 10 * scale))
            for connection in connections {
                let color = connection.isSelected ? Theme.selection : Theme.connectionColor(connection.color)
                let width = connection.isSelected ? lineWidth + 1 : lineWidth
                // Stop the line at the base of the arrowhead, which points along the last stretch.
                let end = connection.route.end
                let line = connection.route.trimmed(by: Double(arrowSize * 0.8))
                let base = line.last.flatMap { $0 == end ? nil : $0 } ?? connection.route.start
                var path = Path()
                path.addLines(line.map { CGPoint($0) })
                context.stroke(path, with: .color(color), style: Self.strokeStyle(connection.style, width: width))
                context.fill(ConnectionGeometry.arrowHead(tip: CGPoint(end), from: CGPoint(base), size: arrowSize), with: .color(color))
            }
            if let preview {
                var path = Path()
                path.move(to: preview.start)
                path.addLine(to: preview.end)
                context.stroke(path, with: .color(Theme.selection), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 4]))
                context.fill(Path(ellipseIn: CGRect(x: preview.end.x - 4, y: preview.end.y - 4, width: 8, height: 8)),
                             with: .color(Theme.selection))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func strokeStyle(_ style: ConnectionStyle?, width: CGFloat) -> StrokeStyle {
        switch style ?? .solid {
        case .solid: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        case .dashed: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: [8, 5])
        case .dotted: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: [1, 5])
        }
    }
}

/// A connection's label (or accessibility target) at the world midpoint of its arrow.
struct ConnectionLabel: Identifiable, Equatable {
    var id: String
    var midpoint: CGPoint
    var label: String?
    var isSelected: Bool
}

/// Clickable labels (and invisible hit targets for unlabeled connections) at connection midpoints, in
/// world coordinates: it lives in the canvas's world-space container, so panning does not touch it. Visible
/// chips keep a constant on-screen size (`ZoomReader`).
struct ConnectionLabelsLayer: View, Equatable {
    let labels: [ConnectionLabel]
    let editingId: String?
    /// False when zoomed far out: labels collapse to invisible hit targets.
    let showsText: Bool
    let canvas: CanvasModel

    nonisolated static func == (a: ConnectionLabelsLayer, b: ConnectionLabelsLayer) -> Bool {
        a.labels == b.labels && a.editingId == b.editingId && a.showsText == b.showsText
    }

    var body: some View {
        WorldLayout {
            ForEach(labels) { label in
                if label.id != editingId {
                    ConnectionLabelView(connection: label, showsText: showsText, canvas: canvas)
                        .layoutValue(key: WorldPlacement.self, value: WorldPlacement(point: label.midpoint, anchor: .center))
                }
            }
        }
    }
}

private struct ConnectionLabelView: View {
    @Environment(AppModel.self) private var app
    let connection: ConnectionLabel
    let showsText: Bool
    let canvas: CanvasModel

    /// A visible label chip is clickable. The invisible target of an unlabeled connection only
    /// exists for accessibility: it must not steal clicks from a card lying under the midpoint
    /// (background clicks already select a connection within 6 pt).
    private var hasVisibleLabel: Bool { showsText && !(connection.label ?? "").isEmpty }

    var body: some View {
        content
            .allowsHitTesting(hasVisibleLabel)
            .gesture(TapGesture().onEnded { app.connectionTapped(connection.id) })
            .simultaneousGesture(TapGesture(count: 2).onEnded { app.startLabelEditing(connection.id) })
            .contextMenu {
                Button("Editar etiqueta") { app.startLabelEditing(connection.id) }
                Menu("Forma") {
                    ForEach(ConnectionPreset.choices, id: \.self) { preset in
                        Button(preset.title) { app.setConnectionForm(connection.id, preset) }
                    }
                }
                Button("Ordenar flechas del tablero") { app.tidyConnections() }
                Button("Eliminar conexión", role: .destructive) { app.deleteConnection(connection.id) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(connection.label.map { "Conexión: \($0)" } ?? "Conexión")
            .accessibilityIdentifier(AccessibilityID.connection(connection.id))
    }

    @ViewBuilder private var content: some View {
        if showsText, let label = connection.label, !label.isEmpty {
            // The chip keeps its on-screen size; its hit area is scaled with it.
            ZoomReader(canvas: canvas) { scale in chip(label).contentShape(Rectangle()).scaleEffect(1 / scale) }
        } else {
            Color.clear.frame(width: 18, height: 18).contentShape(Rectangle())
        }
    }

    private func chip(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(connection.isSelected ? Theme.selection : Theme.secondaryText)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 180)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.canvasBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(connection.isSelected ? Theme.selection : Theme.cardBorder, lineWidth: 1)
                    )
            )
            .fixedSize()
    }
}
