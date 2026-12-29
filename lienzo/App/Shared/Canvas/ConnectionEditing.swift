import LienzoCore
import SwiftUI

/// A bend being dragged on the selected connection. `route` (world coordinates) is the arrow when the drag
/// started: every step is computed from it, so the result only depends on where the pointer is.
struct ConnectionBendState: Equatable {
    var connectionId: String
    var route: ConnectionRoute
    var kind: ConnectionRoute.Handle.Kind
    var index: Int
    /// Current shape and bend points (as stored); nil until the pointer moves.
    var shape: ConnectionShape
    var points: [ConnectionPoint]?
}

// Qualified: AppKit brings MacTypes' own `Rect`.
extension LienzoCore.Rect {
    init(_ r: CGRect) { self.init(x: Double(r.minX), y: Double(r.minY), w: Double(r.width), h: Double(r.height)) }
}

extension CGPoint {
    init(_ p: ConnectionPoint) { self.init(x: p.x, y: p.y) }
}

extension CGRect {
    init(_ r: LienzoCore.Rect) { self.init(x: r.x, y: r.y, width: r.w, height: r.h) }
}

// MARK: - Model

extension AppModel {
    /// How close (screen points) a bend point must be to its neighbour's row or column to align with it.
    static let bendSnap: CGFloat = 8

    /// Route of a connection as displayed now: card frames and bend adjusted by an in-progress drag. In world
    /// coordinates, or in screen coordinates when `viewport` is given. An arrow without a shape is straight.
    func connectionRoute(_ connection: Connection, in viewport: Viewport? = nil) -> ConnectionRoute? {
        guard var from = displayFrame(connection.fromId), var to = displayFrame(connection.toId) else { return nil }
        var shape = connection.shape ?? .straight
        var points = connection.points
        if let bend = canvas.bend, bend.connectionId == connection.id {
            shape = bend.shape
            points = bend.points
        }
        var scale: CGFloat = 1
        if let viewport {
            from = viewport.toScreen(from)
            to = viewport.toScreen(to)
            scale = viewport.scale
        }
        return ConnectionRoute.between(LienzoCore.Rect(from), LienzoCore.Rect(to), shape: shape, points: points,
                                       gap: Double(ConnectionGeometry.gap), scale: Double(scale),
                                       fromLook: document.item(connection.fromId)?.look, toLook: document.item(connection.toId)?.look)
    }

    /// `location` is a canvas (screen) point.
    func bendDragChanged(_ connectionId: String, _ kind: ConnectionRoute.Handle.Kind, _ index: Int, location: CGPoint) {
        if canvas.isMultiTouch || canvas.cancelledGestureId == connectionId { return }
        // A drag whose handle vanished mid-gesture never got its onEnded: start over for this one.
        if let stale = canvas.bend, stale.connectionId != connectionId || stale.kind != kind || stale.index != index { canvas.bend = nil }
        if canvas.bend == nil {
            guard let connection = document.connectionsById[connectionId] else { return }
            endTextFocus()
            commitEditing()
            commitLabelEditing()
            guard let route = connectionRoute(connection) else { return }
            canvas.bend = ConnectionBendState(connectionId: connectionId, route: route, kind: kind, index: index,
                                              shape: connection.shape ?? .straight, points: connection.points)
        }
        guard var bend = canvas.bend else { return }
        let pointer = canvas.viewport.toWorld(location)
        let result = bend.route.dragging(kind, index, toX: Double(pointer.x), y: Double(pointer.y),
                                         snap: Double(Self.bendSnap / max(canvas.viewport.scale, 0.01)))
        bend.shape = result.shape
        bend.points = result.points
        canvas.bend = bend
    }

    func bendDragEnded(_ connectionId: String, _ kind: ConnectionRoute.Handle.Kind, _ index: Int, location: CGPoint) {
        if canvas.isMultiTouch { return }
        if canvas.cancelledGestureId == connectionId {
            canvas.cancelledGestureId = nil
            return
        }
        bendDragChanged(connectionId, kind, index, location: location)
        guard let bend = canvas.bend, bend.connectionId == connectionId else { return }
        defer { canvas.bend = nil }
        guard document.connectionsById[connectionId] != nil else { return }
        setBend(connectionId, shape: bend.shape, points: bend.points, title: "Doblar flecha")
    }

    /// Drops the drag in progress; the rest of the gesture is ignored.
    func cancelBendDrag() {
        guard let bend = canvas.bend else { return }
        canvas.cancelledGestureId = bend.connectionId
        canvas.bend = nil
    }

    func removeBendPoint(_ connectionId: String, at index: Int) {
        guard let connection = document.connectionsById[connectionId], let route = connectionRoute(connection),
              route.vertices.indices.contains(index) else { return }
        let result = route.removingVertex(index)
        setBend(connectionId, shape: result.shape, points: result.points, title: "Quitar punto de la flecha")
    }

    /// Gives the arrow a form, without the bends it had.
    func setConnectionForm(_ connectionId: String, _ preset: ConnectionPreset) {
        guard let connection = document.connectionsById[connectionId],
              let from = displayFrame(connection.fromId), let to = displayFrame(connection.toId) else { return }
        setBend(connectionId, shape: preset.shape, points: ConnectionRoute.presetPoints(preset, from: LienzoCore.Rect(from), to: LienzoCore.Rect(to)),
                title: "Cambiar forma de la flecha")
    }

    /// «Ordenar flechas»: bends the arrows of the board so they go around the cards without crossing each other.
    /// Cards stay where they are; one undo step.
    func tidyConnections() {
        endTextFocus()
        commitEditing()
        commitLabelEditing()
        cancelBendDrag()
        if canvas.nudge != nil { flushNudge() }
        let layout = document.layout
        let bends = ConnectionRouter.tidy(frames: layout.frames.mapValues { LienzoCore.Rect($0) }, columnOf: layout.columnOf,
                                          looks: Dictionary(uniqueKeysWithValues: document.items.compactMap { i in i.look.map { (i.id, $0) } }),
                                          connections: Array(document.connectionsById.values).sorted { $0.id < $1.id })
        guard !bends.isEmpty else {
            show("Las flechas ya están ordenadas")
            return
        }
        perform("Ordenar flechas") { w in
            for (id, bend) in bends.sorted(by: { $0.key < $1.key }) {
                try w.updateConnection(id, ConnectionPatch(shape: .some(bend.shape), points: .some(bend.points)))
            }
        }
    }

    private func setBend(_ connectionId: String, shape: ConnectionShape, points: [ConnectionPoint]?, title: String) {
        perform(title) { try $0.updateConnection(connectionId, ConnectionPatch(shape: .some(shape), points: .some(points))) }
    }
}

// MARK: - Handles

/// Draggable points of the selected connection, in screen space above the cards: a filled dot on each bend point
/// (double-click removes it) and a small dot on each stretch, which bends the arrow when dragged.
struct ConnectionHandlesLayer: View {
    @Environment(AppModel.self) private var app

    #if os(iOS)
    static let hitSize: CGFloat = 36
    #else
    static let hitSize: CGFloat = 20
    #endif
    /// Stretches shorter than this on screen have no handle of their own.
    static let minStretch: CGFloat = 44

    private struct Entry: Identifiable {
        var id: String
        var handle: ConnectionRoute.Handle
        var point: CGPoint
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let id = app.canvas.selectedConnectionId, app.canvas.labelEditing == nil, app.canvas.drag == nil {
                ForEach(entries(id)) { entry in
                    // The views stay (invisible) while one of them is dragged: removing it would end the gesture.
                    ConnectionHandleView(connectionId: id, handle: entry.handle, isHidden: app.canvas.bend != nil)
                        .position(entry.point)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func entries(_ id: String) -> [Entry] {
        let viewport = app.canvas.viewport
        guard let connection = app.document.connectionsById[id] else { return [] }
        let dragged = app.canvas.bend.flatMap { $0.connectionId == id ? $0.route : nil }
        guard let route = dragged ?? app.connectionRoute(connection) else { return [] }
        let hasLabel = !(connection.label ?? "").isEmpty
        return route.handles(minLength: Double(Self.minStretch / max(viewport.scale, 0.01)), avoidsLabel: hasLabel).map { handle in
            Entry(id: "\(id).\(handle.kind == .vertex ? "vertex" : "stretch").\(handle.index)", handle: handle,
                  point: viewport.toScreen(CGPoint(handle.position)))
        }
    }
}

private struct ConnectionHandleView: View {
    @Environment(AppModel.self) private var app
    let connectionId: String
    let handle: ConnectionRoute.Handle
    let isHidden: Bool

    private var isVertex: Bool { handle.kind == .vertex }

    var body: some View {
        dot
            .opacity(isHidden ? 0 : 1)
            .frame(width: ConnectionHandlesLayer.hitSize, height: ConnectionHandlesLayer.hitSize)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(CanvasSpace.name))
                    .onChanged { app.bendDragChanged(connectionId, handle.kind, handle.index, location: $0.location) }
                    .onEnded { app.bendDragEnded(connectionId, handle.kind, handle.index, location: $0.location) }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if isVertex { app.removeBendPoint(connectionId, at: handle.index) } else { app.startLabelEditing(connectionId) }
            })
            .help(isVertex ? "Arrastra para mover el punto; doble clic para quitarlo" : "Arrastra para doblar la flecha")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isVertex ? "Punto \(handle.index + 1) de la flecha" : "Doblar tramo \(handle.index + 1) de la flecha")
            .accessibilityIdentifier(AccessibilityID.connectionHandle(connectionId, vertex: isVertex, index: handle.index))
    }

    @ViewBuilder private var dot: some View {
        if isVertex {
            Circle().fill(Theme.cardBackground)
                .overlay(Circle().strokeBorder(Theme.selection, lineWidth: 2))
                .frame(width: 11, height: 11)
        } else {
            Circle().fill(Theme.selection.opacity(0.55))
                .overlay(Circle().strokeBorder(Theme.canvasBackground, lineWidth: 1))
                .frame(width: 9, height: 9)
        }
    }
}

// MARK: - Forms

extension ConnectionPreset {
    /// The forms the app offers, one per shape: every other bend is made by dragging the arrow.
    static let choices: [ConnectionPreset] = [.straight, .curveC, .elbowZ]

    var title: String {
        switch shape {
        case .straight: return "Recta"
        case .curved: return "Curva"
        case .elbow: return "Con vértices"
        }
    }
}

/// Bar shown while a connection is selected: one button per form.
struct ConnectionFormBar: View {
    @Environment(AppModel.self) private var app

    #if os(iOS)
    private let buttonSize: CGFloat = 38
    #else
    private let buttonSize: CGFloat = 26
    #endif

    var body: some View {
        if let id = app.canvas.selectedConnectionId, let connection = app.document.connectionsById[id] {
            let shape = connection.shape ?? .straight
            HStack(spacing: 2) {
                ForEach(ConnectionPreset.choices, id: \.self) { preset in
                    Button { app.setConnectionForm(id, preset) } label: {
                        ConnectionFormIcon(shape: preset.shape)
                            .stroke(preset.shape == shape ? Theme.selection : Theme.secondaryText,
                                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                            .frame(width: 16, height: 16)
                            .frame(width: buttonSize, height: buttonSize)
                            .contentShape(Rectangle())
                    }
                    .help(preset.title)
                    .accessibilityLabel(preset.title)
                    .accessibilityAddTraits(preset.shape == shape ? .isSelected : [])
                    .accessibilityIdentifier(AccessibilityID.connectionForm(preset.rawValue))
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.cardBorder, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.connectionFormBar)
        }
    }
}

/// Line drawing of a form (no SF Symbol covers them).
struct ConnectionFormIcon: Shape {
    let shape: ConnectionShape

    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        switch shape {
        case .straight:
            path.move(to: p(0.05, 0.95))
            path.addLine(to: p(0.95, 0.05))
        case .curved:
            path.move(to: p(0.05, 0.95))
            path.addCurve(to: p(0.95, 0.05), control1: p(0.05, 0.35), control2: p(0.35, 0.05))
        case .elbow:
            path.move(to: p(0, 0.9))
            path.addLine(to: p(0.5, 0.9))
            path.addLine(to: p(0.5, 0.1))
            path.addLine(to: p(1, 0.1))
        }
        return path
    }
}
