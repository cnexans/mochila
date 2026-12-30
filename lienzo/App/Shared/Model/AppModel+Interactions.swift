import Foundation
import LienzoCore

/// Pointer interactions on the canvas: selection, drag-move, marquee, connect, resize, zoom/pan.
/// Locations are canvas (screen) points; translations are screen points.
extension AppModel {
    // MARK: - Frames

    /// Frame (world) of a card as currently displayed: layout frame adjusted by an in-progress
    /// drag or resize.
    func displayFrame(_ id: String) -> CGRect? {
        let layout = document.layout
        guard var frame = layout.frame(of: id) else { return nil }
        if let drag = canvas.drag {
            if let start = drag.startFrames[id] {
                frame = start.offsetBy(dx: drag.translation.width, dy: drag.translation.height)
            } else if let column = layout.columnOf[id], drag.startFrames[column] != nil {
                frame = frame.offsetBy(dx: drag.translation.width, dy: drag.translation.height)
            }
        }
        if let nudge = canvas.nudge, nudge.ids.contains(id) || layout.columnOf[id].map(nudge.ids.contains) == true {
            frame = frame.offsetBy(dx: nudge.offset.width, dy: nudge.offset.height)
        }
        if let resize = canvas.resize {
            if resize.id == id {
                frame.size.width = resize.width
                if resize.mode == .wrap, let x = resize.x { frame.origin.x = x }
                if let item = document.item(id) {
                    if item.kind == .image, let h = item.h, item.w > 0 {
                        // Images keep their aspect ratio (the core does the same on save).
                        frame.size.height = CGFloat(h) * resize.width / CGFloat(item.w)
                    } else if let fixed = CardMetrics.fixedHeight(of: item, width: resize.width) {
                        frame.size.height = fixed
                    }
                }
            } else if layout.columnOf[id] == resize.id {
                frame.size.width = max(40, resize.width - CanvasLayout.columnInset * 2)
            }
        }
        return frame
    }


    // MARK: - Clicks

    /// A click on a card; `link` is the link of the note under the click, opened unless the click
    /// extends the selection (⇧ / ⌘) or is taken by the connect tool.
    func cardTapped(_ id: String, link: URL? = nil) {
        if canvas.editing?.itemId == id { return }
        endTextFocus()
        commitEditing()
        commitLabelEditing()
        if cardTapInterceptor?(id) == true { return }
        if isShiftHeld || isCommandHeld {
            canvas.toggleSelection(id)
        } else {
            canvas.select(id)
            if let link { openNoteLink(link) }
        }
    }

    func cardDoubleTapped(_ id: String) {
        guard canvas.editing?.itemId != id else { return }
        canvas.select(id)
        openItem(id)
    }

    /// Pointer over the canvas content at `point` (canvas points), or nil when it left. Updates
    /// `CanvasModel.hoveredCardId`: the topmost card under the pointer; off every card, the hovered card is
    /// kept while the pointer is on the connect dot that sticks out of its right edge.
    func canvasHovered(at point: CGPoint?) {
        var id: String?
        if let point {
            let world = canvas.viewport.toWorld(point)
            id = document.layout.topmostItem(at: world)
            let reach = Self.connectDotReach / max(canvas.viewport.scale, 0.01)
            if id == nil, let current = canvas.hoveredCardId, let frame = displayFrame(current),
               CGRect(x: frame.minX, y: frame.minY, width: frame.width + reach, height: frame.height).contains(world) {
                id = current
            }
        }
        if canvas.hoveredCardId != id { canvas.hoveredCardId = id }
    }

    /// How far (screen points) the connect dot sticks out of a card's right edge.
    static let connectDotReach: CGFloat = 28

    func backgroundTapped(at point: CGPoint) {
        endTextFocus()
        commitEditing()
        commitLabelEditing()
        if let connection = connection(near: point) {
            canvas.selectConnection(connection)
        } else {
            canvas.clearSelection()
        }
    }

    /// Double-click on empty space: new note at that point (or label editing on a connection).
    func backgroundDoubleTapped(at point: CGPoint) {
        if let connection = connection(near: point) {
            startLabelEditing(connection)
            return
        }
        createNote(at: canvas.viewport.toWorld(point))
    }

    func connectionTapped(_ id: String) {
        endTextFocus()
        commitEditing()
        if canvas.labelEditing?.connectionId != id { commitLabelEditing() }
        canvas.selectConnection(id)
    }

    /// Connection whose drawn arrow passes within `tolerance` screen points of `point`.
    func connection(near point: CGPoint, tolerance: CGFloat = 6) -> String? {
        var best: (id: String, distance: CGFloat)?
        for connection in document.connections {
            guard let route = connectionRoute(connection, in: canvas.viewport) else { continue }
            let d = CGFloat(route.distance(toX: Double(point.x), y: Double(point.y)))
            if d <= tolerance, d < (best?.distance ?? .infinity) { best = (connection.id, d) }
        }
        return best?.id
    }

    // MARK: - Drag to move

    func cardDragChanged(_ id: String, translation: CGSize, location: CGPoint) {
        if canvas.isMultiTouch || canvas.cancelledGestureId == id { return }
        // A drag whose card vanished mid-gesture never got its onEnded: start over for this card.
        if let stale = canvas.drag, stale.anchorId != id { canvas.drag = nil }
        if canvas.drag == nil {
            let startScreen = CGPoint(x: location.x - translation.width, y: location.y - translation.height)
            guard beginCardDrag(id, startPointer: canvas.viewport.toWorld(startScreen)) else { return }
        }
        guard var drag = canvas.drag else { return }
        let pointer = canvas.viewport.toWorld(location)
        drag.translation = CGSize(width: pointer.x - drag.startPointer.x, height: pointer.y - drag.startPointer.y)
        drag.dropTarget = columnDropTarget(for: drag, pointer: pointer)
        canvas.drag = drag
    }

    private func beginCardDrag(_ id: String, startPointer: CGPoint) -> Bool {
        guard canvas.editing?.itemId != id, document.item(id) != nil else { return false }
        endTextFocus()
        commitEditing()
        commitLabelEditing()
        if !canvas.isSelected(id) {
            if isShiftHeld { canvas.addToSelection(id) } else { canvas.select(id) }
        }
        let layout = document.layout
        let selected = canvas.selectionOrder.filter { layout.frame(of: $0) != nil }
        let selectedSet = Set(selected)
        // Children of a dragged column move with it.
        let ids = selected.filter { id in layout.columnOf[id].map { !selectedSet.contains($0) } ?? true }
        var frames: [String: CGRect] = [:]
        for id in ids { frames[id] = layout.frame(of: id) }
        flushNudge()
        canvas.drag = CardDragState(ids: ids, startFrames: frames, anchorId: id, startPointer: startPointer)
        return true
    }

    private func columnDropTarget(for drag: CardDragState, pointer: CGPoint) -> ColumnDropTarget? {
        guard !drag.ids.contains(where: { document.item($0)?.kind == .column }) else { return nil }
        let excluded = drag.idSet
        let layout = document.layout
        guard let column = layout.topmostItem(at: pointer, excluding: excluded, accept: { [document] in
            document.item($0)?.kind == .column
        }) else { return nil }
        return ColumnDropTarget(columnId: column, index: layout.insertionIndex(inColumn: column, atY: pointer.y, excluding: excluded))
    }

    /// Persists the drag: into a column (`moveItems(.intoColumn)`) or absolute positions computed
    /// from the drag start (the local version wins over concurrent agent moves).
    func cardDragEnded(_ id: String, translation: CGSize, location: CGPoint) {
        if canvas.isMultiTouch { return }
        if canvas.cancelledGestureId == id {
            canvas.cancelledGestureId = nil
            return
        }
        cardDragChanged(id, translation: translation, location: location)
        guard let drag = canvas.drag, drag.anchorId == id else { return }
        defer { canvas.drag = nil }
        // Cards deleted (e.g. by an agent) during the drag are skipped; the others still move.
        let ids = drag.ids.filter { document.item($0) != nil }
        guard !ids.isEmpty else { return }
        if let target = drag.dropTarget {
            guard document.item(target.columnId) != nil else { return }
            let title = ids.count == 1 ? "Mover a columna" : "Mover \(ids.count) tarjetas a columna"
            perform(title) { try $0.moveItems(ids, to: .intoColumn(columnId: target.columnId, index: target.index)) }
            return
        }
        let dx = drag.translation.width, dy = drag.translation.height
        guard abs(dx) >= 0.5 || abs(dy) >= 0.5 else { return }
        perform(ids.count == 1 ? "Mover tarjeta" : "Mover \(ids.count) tarjetas") { w in
            for id in ids {
                guard let start = drag.startFrames[id] else { continue }
                try w.editItem(id, ItemPatch(x: Double((start.minX + dx).rounded()), y: Double((start.minY + dy).rounded())))
            }
        }
    }

    // MARK: - Marquee

    func marqueeChanged(start: CGPoint, current: CGPoint) {
        if canvas.marquee == nil {
            endTextFocus()
            commitEditing()
            commitLabelEditing()
            let extend = isShiftHeld
            canvas.marquee = MarqueeState(startWorld: canvas.viewport.toWorld(start), current: current,
                                          baseSelection: extend ? canvas.selectionOrder : [])
        }
        guard var marquee = canvas.marquee else { return }
        marquee.current = current
        canvas.marquee = marquee
        let world = marquee.worldRect(in: canvas.viewport)
        canvas.setSelection(marquee.baseSelection + document.layout.ids(intersecting: world))
        if marquee.baseSelection.isEmpty, canvas.selection.isEmpty { canvas.selectedConnectionId = nil }
    }

    func marqueeEnded() {
        canvas.marquee = nil
    }

    // MARK: - Connect by dragging the right-edge dot

    func connectDragChanged(from id: String, location: CGPoint) {
        if canvas.isMultiTouch { return }
        if canvas.connectDrag == nil {
            commitEditing()
            commitLabelEditing()
        }
        let world = canvas.viewport.toWorld(location)
        let target = document.layout.topmostItem(at: world, excluding: [id])
        canvas.connectDrag = ConnectDragState(fromId: id, pointer: location, targetId: target)
    }

    func connectDragEnded(from id: String, location: CGPoint) {
        connectDragChanged(from: id, location: location)
        guard let state = canvas.connectDrag else { return }
        canvas.connectDrag = nil
        guard let target = state.targetId, target != id else { return }
        perform("Conectar tarjetas") { try $0.connect(from: id, to: target) }
    }

    func cancelConnectDrag() {
        canvas.connectDrag = nil
    }

    // MARK: - Resize

    /// `location` (canvas screen point) makes the width follow the pointer in world space even if the
    /// viewport pans or zooms during the gesture; without it the translation is scaled.
    /// Free text: the bottom-right handle scales its letters with its width (`ResizeMode.scale`); `wrap` (its
    /// left-edge handle) changes only the width it wraps at, keeping the right edge where it is.
    func resizeChanged(_ id: String, translation: CGSize, location: CGPoint? = nil, wrap: Bool = false) {
        if canvas.isMultiTouch || canvas.cancelledGestureId == id { return }
        // A resize whose card vanished mid-gesture never got its onEnded: start over.
        if let stale = canvas.resize, stale.id != id { canvas.resize = nil }
        if canvas.resize == nil {
            commitEditing()
            guard document.item(id) != nil, let frame = document.layout.frame(of: id) else { return }
            flushNudge()
            let startX = location.map { canvas.viewport.toWorld(CGPoint(x: $0.x - translation.width, y: $0.y)).x }
            canvas.resize = ResizeState(id: id, startWidth: frame.width, width: frame.width, startPointerX: startX)
            let item = document.item(id)
            if let look = item?.look, look != .text || !wrap {
                canvas.resize?.startHeight = frame.height
                canvas.resize?.startPointerY = location.map { canvas.viewport.toWorld(CGPoint(x: $0.x, y: $0.y - translation.height)).y }
            }
            if item?.look == .text {
                canvas.resize?.mode = wrap ? .wrap : .scale
                canvas.resize?.startFontSize = item?.content.fontSize
                canvas.resize?.fontSize = item?.content.fontSize
                canvas.resize?.startX = frame.minX
            }
        }
        guard var resize = canvas.resize, resize.id == id else { return }
        let delta: CGFloat
        if let startX = resize.startPointerX, let location {
            delta = canvas.viewport.toWorld(location).x - startX
        } else {
            delta = translation.width / canvas.viewport.scale
        }
        switch resize.mode {
        case .wrap:
            resize.width = min(CGFloat(TextScale.maxWidth), max(CGFloat(TextScale.minWidth), resize.startWidth - delta)).rounded()
            resize.x = resize.startX + resize.startWidth - resize.width
            canvas.resize = resize
            return
        case .scale:
            let dy: CGFloat
            if let startY = resize.startPointerY, let location {
                dy = canvas.viewport.toWorld(location).y - startY
            } else {
                dy = translation.height / canvas.viewport.scale
            }
            let w = resize.startWidth, h = max(1, resize.startHeight ?? 1)
            // The direction the pointer moved most in sets the ratio (both sides keep their proportion).
            let k = abs(delta) / w >= abs(dy) / h ? (w + delta) / w : (h + dy) / h
            let scaled = TextScale.scaled(width: Double(w), height: Double(h), fontSize: resize.startFontSize,
                                          toWidth: Double(w * k), toHeight: Double(h * k))
            resize.width = CGFloat(scaled.width)
            resize.fontSize = scaled.fontSize
            resize.factor = CGFloat(scaled.factor)
            canvas.resize = resize
            return
        case .size:
            break
        }
        let minWidth = document.item(id)?.look == nil ? CardMetrics.minWidth : CardMetrics.minElementSide
        resize.width = min(CardMetrics.maxWidth, max(minWidth, resize.startWidth + delta)).rounded()
        if let startHeight = resize.startHeight {
            let dy: CGFloat
            if let startY = resize.startPointerY, let location {
                dy = canvas.viewport.toWorld(location).y - startY
            } else {
                dy = translation.height / canvas.viewport.scale
            }
            // Untouched until the pointer moves vertically, so a sideways drag keeps the automatic height.
            if resize.height != nil || abs(dy) >= 2 {
                resize.height = min(CardMetrics.maxWidth, max(CardMetrics.minElementSide, startHeight + dy)).rounded()
            }
        }
        canvas.resize = resize
    }

    func resizeEnded(_ id: String, translation: CGSize, location: CGPoint? = nil, wrap: Bool = false) {
        if canvas.isMultiTouch { return }
        if canvas.cancelledGestureId == id {
            canvas.cancelledGestureId = nil
            return
        }
        resizeChanged(id, translation: translation, location: location, wrap: wrap)
        guard let resize = canvas.resize, resize.id == id else { return }
        defer { canvas.resize = nil }
        switch resize.mode {
        case .scale:
            guard abs(resize.width - resize.startWidth) >= 1, let item = document.item(id) else { return }
            var patch = ItemPatch(w: Double(resize.width))
            patch.fontSize = .some(resize.fontSize)
            // A stored height (set by an agent) grows with the letters.
            if let h = item.h { patch.h = .some(min(Geometry.maxSize, max(1, (h * Double(resize.factor)).rounded()))) }
            perform("Cambiar tamaño del texto") { try $0.editItem(id, patch) }
            return
        case .wrap:
            guard abs(resize.width - resize.startWidth) >= 1, document.item(id) != nil else { return }
            perform("Cambiar ancho del texto") { try $0.editItem(id, ItemPatch(x: Double(resize.x ?? resize.startX), w: Double(resize.width))) }
            return
        case .size:
            break
        }
        guard abs(resize.width - resize.startWidth) >= 1 || resize.height != nil, document.item(id) != nil else { return }
        var patch = ItemPatch(w: Double(resize.width))
        if let height = resize.height { patch.h = .some(Double(height)) }
        perform("Cambiar tamaño") { try $0.editItem(id, patch) }
    }

    /// Drops interaction state that refers to cards which no longer exist (deleted or moved away by
    /// an agent during a gesture: SwiftUI cancels the card's gesture without calling onEnded).
    func pruneInteractions() {
        if let drag = canvas.drag {
            if document.item(drag.anchorId) == nil {
                canvas.drag = nil
            } else {
                let live = drag.ids.filter { document.item($0) != nil }
                if live.count != drag.ids.count {
                    var pruned = drag
                    pruned.ids = live
                    pruned.startFrames = drag.startFrames.filter { live.contains($0.key) }
                    if let target = pruned.dropTarget, document.item(target.columnId) == nil { pruned.dropTarget = nil }
                    canvas.drag = pruned
                }
            }
        }
        if let resize = canvas.resize, document.item(resize.id) == nil { canvas.resize = nil }
        if let bend = canvas.bend, document.connectionsById[bend.connectionId] == nil { canvas.bend = nil }
        if let connect = canvas.connectDrag {
            if document.item(connect.fromId) == nil {
                canvas.connectDrag = nil
            } else if let target = connect.targetId, document.item(target) == nil {
                var pruned = connect
                pruned.targetId = nil
                canvas.connectDrag = pruned
            }
        }
        if let cancelled = canvas.cancelledGestureId, document.item(cancelled) == nil, document.connectionsById[cancelled] == nil { canvas.cancelledGestureId = nil }
        if let nudge = canvas.nudge {
            let live = nudge.ids.filter { document.item($0) != nil }
            if live.isEmpty {
                canvas.nudge = nil
            } else if live.count != nudge.ids.count {
                canvas.nudge = NudgeState(ids: live, offset: nudge.offset)
            }
        }
    }

    // MARK: - Zoom & pan

    func pan(by delta: CGSize) {
        RenderLatencyProbe.shared.viewportWillChange()
        canvas.viewport.pan(by: delta)
    }

    func zoom(by factor: CGFloat, around point: CGPoint? = nil) {
        RenderLatencyProbe.shared.viewportWillChange()
        canvas.viewport.zoom(by: factor, around: point ?? canvas.screenCenter)
    }

    /// Zoom steps. `point` (canvas view coordinates) is the anchor: the pointer for keyboard
    /// shortcuts when it is over the canvas, nil (= window center) for on-screen buttons.
    func zoomIn(around point: CGPoint? = nil) { zoom(by: Viewport.zoomStep, around: point) }
    func zoomOut(around point: CGPoint? = nil) { zoom(by: 1 / Viewport.zoomStep, around: point) }

    func resetZoom(around point: CGPoint? = nil) {
        canvas.viewport.zoom(to: 1, around: point ?? canvas.screenCenter)
    }

    /// Fits all cards in the window.
    func zoomToFit() {
        guard let bounds = document.layout.contentBounds else { return }
        canvas.viewport = Viewport.fitting(bounds, in: canvas.canvasSize, minFitScale: Viewport.minScale)
    }

    var zoomPercent: Int { Int((canvas.zoomScale * 100).rounded()) }

    /// Centers the viewport on a world point (minimap clicks).
    func centerViewport(on worldPoint: CGPoint) {
        canvas.viewport.center(on: worldPoint, in: canvas.canvasSize)
    }

    /// Zooms to show the given cards (fit, at most 100 %).
    func frameItems(_ ids: [String]) {
        let frames = ids.compactMap { document.layout.frame(of: $0) }
        guard let first = frames.first else { return }
        let bounds = frames.dropFirst().reduce(first) { $0.union($1) }
        canvas.viewport = Viewport.fitting(bounds, in: canvas.canvasSize, margin: 120, minFitScale: Viewport.minScale)
    }

    // MARK: - Keyboard (canvas focused, no text input)

    func returnKeyPressed() {
        guard canvas.selectionOrder.count == 1, let id = canvas.selectionOrder.first else {
            if let connection = canvas.selectedConnectionId { startLabelEditing(connection) }
            return
        }
        startEditing(id)
    }

    /// Escape: commit editors, cancel interactions (drag, resize, connect, bend), then clear the selection.
    func escapeKeyPressed() {
        if canvas.editing != nil { commitEditing(); return }
        if canvas.labelEditing != nil { commitLabelEditing(); return }
        if canvas.connectDrag != nil { cancelConnectDrag(); return }
        if canvas.bend != nil { cancelBendDrag(); return }
        if let drag = canvas.drag {
            // The mouse is still down: ignore the rest of this gesture (its onEnded included).
            canvas.cancelledGestureId = drag.anchorId
            canvas.drag = nil
            return
        }
        if let resize = canvas.resize {
            canvas.cancelledGestureId = resize.id
            canvas.resize = nil
            return
        }
        canvas.clearSelection()
    }

    /// How long the arrow keys must rest before the accumulated nudge is saved.
    static let nudgeSaveDelay: TimeInterval = 0.4

    /// Arrow keys nudge the selection by 1 pt (10 pt with shift). Repeated presses accumulate and are
    /// shown at once; they are saved as ONE batch ("Mover tarjetas") when the keys rest, or before
    /// any other write / undo / navigation.
    func nudgeSelection(dx: CGFloat, dy: CGFloat) {
        let ids = canvas.selectionOrder.filter { document.item($0) != nil && document.layout.columnOf[$0] == nil }
        guard !ids.isEmpty else { return }
        if var nudge = canvas.nudge, nudge.ids == ids {
            nudge.offset.width += dx
            nudge.offset.height += dy
            canvas.nudge = nudge
        } else {
            flushNudge()
            canvas.nudge = NudgeState(ids: ids, offset: CGSize(width: dx, height: dy))
        }
        nudgeSaveTask?.cancel()
        nudgeSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.nudgeSaveDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flushNudge()
        }
    }

    /// Saves pending arrow-key nudges (one batch).
    func flushNudge() {
        nudgeSaveTask?.cancel()
        nudgeSaveTask = nil
        guard let nudge = canvas.nudge else { return }
        canvas.nudge = nil
        let ids = nudge.ids.filter { document.item($0) != nil }
        guard !ids.isEmpty, nudge.offset != .zero else { return }
        perform("Mover tarjetas") {
            try $0.moveItems(ids, to: .by(dx: Double(nudge.offset.width), dy: Double(nudge.offset.height)))
        }
    }
}
