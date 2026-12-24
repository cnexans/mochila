import Foundation

/// Partial update of a connection; `.some(nil)` clears a value.
public struct ConnectionPatch: Sendable {
    public var label: String??
    public var color: ItemColor??
    public var style: ConnectionStyle??
    /// Changing the shape without `points` drops the bend points of the previous shape.
    public var shape: ConnectionShape??
    public var points: [ConnectionPoint]??
    public init(label: String?? = nil, color: ItemColor?? = nil, style: ConnectionStyle?? = nil,
                shape: ConnectionShape?? = nil, points: [ConnectionPoint]?? = nil) {
        self.label = label; self.color = color; self.style = style
        self.shape = shape; self.points = points
    }
}

extension Connection {
    /// Bend points belong to the shape they were drawn for.
    mutating func setShape(_ new: ConnectionShape?) {
        guard new != shape else { return }
        shape = new
        points = nil
    }
}

extension Writer {
    /// Connects two cards of the same board. If a live connection from -> to already exists it is
    /// updated with the given label/color/style/shape (when non-nil) and returned.
    @discardableResult
    public func connect(from fromId: String, to toId: String, label: String? = nil, color: ItemColor? = nil,
                        style: ConnectionStyle? = nil, shape: ConnectionShape? = nil) throws -> Connection {
        let from = try store.requireItem(fromId)
        let to = try store.requireItem(toId)
        guard from.id != to.id else { throw LienzoError(.invalid, "cannot connect a card to itself") }
        guard from.boardId == to.boardId else {
            throw LienzoError(.invalid, "connections must join cards of the same board", hint: "use a ref card (`lienzo link`) to point across boards")
        }
        let cleanLabel = label.flatMap { $0.isEmpty ? nil : $0 }
        if let existing = try store.connections(of: from.id).first(where: { $0.fromId == from.id && $0.toId == to.id }) {
            var n = existing
            if let cleanLabel { n.label = cleanLabel }
            if let color { n.color = color }
            if let style { n.style = style }
            if let shape { n.setShape(shape) }
            return try commit(connection: n, before: existing)
        }
        let c = Connection(boardId: from.boardId, fromId: from.id, toId: to.id, label: cleanLabel, color: color,
                           style: style, shape: shape, updatedBy: actor)
        return try commit(connection: c, before: nil)
    }

    /// Updates label/color/style/shape/points of a connection.
    @discardableResult
    public func updateConnection(_ id: String, _ patch: ConnectionPatch) throws -> Connection {
        guard let before = try store.connection(id) else { throw LienzoError.notFound("connection", id) }
        var c = before
        if let l = patch.label { c.label = l.flatMap { $0.isEmpty ? nil : $0 } }
        if let col = patch.color { c.color = col }
        if let s = patch.style { c.style = s }
        if let s = patch.shape { c.setShape(s) }
        if let p = patch.points { c.points = p }
        return try commit(connection: c, before: before)
    }

    /// Deletes a connection by id.
    @discardableResult
    public func disconnect(_ id: String) throws -> Connection {
        guard let c = try store.connection(id) else { throw LienzoError.notFound("connection", id) }
        try deleteConnection(c)
        return c
    }

    /// Deletes the connections between two cards (from -> to; if none, to -> from).
    /// Throws `not_found` when they are not connected.
    @discardableResult
    public func disconnect(from fromId: String, to toId: String) throws -> [Connection] {
        let all = try store.connections(of: fromId)
        var matches = all.filter { $0.fromId == fromId && $0.toId == toId }
        if matches.isEmpty { matches = all.filter { $0.fromId == toId && $0.toId == fromId } }
        guard !matches.isEmpty else { throw LienzoError(.notFound, "no connection between \(fromId) and \(toId)") }
        for c in matches { try deleteConnection(c) }
        return matches
    }
}
