import Foundation
import LibretaCore

/// «Escritura a texto» edits (docs/SPEC.md "Escritura a texto"): each one is a single undo step that restores the
/// ink (or the words) exactly.
extension EditorModel {
    /// Replaces handwriting by a text box placed where it was written, with the core's geometry
    /// (`HandwritingLayout.placement` / `convertedText` / `textFrame`): left edge of the ink, first baseline on the
    /// ink's baseline (snapped to the rules on ruled paper), font size from the ink's x-height, «Texto simple» so
    /// recognized characters such as `*`, `#`, `1.` or `$` show as written. `keepInk`: «Mantener tinta y añadir texto
    /// debajo» — the ink stays and the box goes under it. One operation (`OperationLog.replaceInkWithText`: the text
    /// takes the ink's place in the z order). Returns the new text element's id.
    @discardableResult
    func replaceInkWithText(pageId: String, strokeIds: [String], text: String, keepInk: Bool,
                            lines knownLines: [HandwritingLayout.Line]? = nil) -> String? {
        let strokes = elements(pageId).filter { strokeIds.contains($0.id) }
        guard let page = page(pageId), let first = strokes.first?.bounds,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let bounds = strokes.dropFirst().reduce(first) { $0.union($1.bounds) }
        let lines = knownLines ?? HandwritingLayout.lines(strokes)
        let place = HandwritingLayout.placement(lines, paper: page.paper, inkBounds: bounds)
        var data = HandwritingLayout.convertedText(text, placement: place, paper: page.paper)
        let natural = CoreTextBoxDrawer.naturalWidth(text, like: data)
        data.frame = HandwritingLayout.textFrame(place, inkBounds: bounds, paper: page.paper, textWidth: natural,
                                                 firstBaselineOffset: CoreTextBoxDrawer.firstBaselineOffset(data), keepInk: keepInk)
        // The first baseline's offset depends on the box's width (wrapping): measure again at the final width.
        data.frame = HandwritingLayout.textFrame(place, inkBounds: bounds, paper: page.paper, textWidth: natural,
                                                 firstBaselineOffset: CoreTextBoxDrawer.firstBaselineOffset(data), keepInk: keepInk)
        data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
        // Converted from a lasso selection («Convertir a texto»): the new box takes the converted strokes' place in
        // the selection, so the selection box and its menu never stay on strokes that no longer exist.
        let selected = selection.flatMap { s in
            s.pageId == pageId && !Set(s.ids).isDisjoint(with: strokeIds) ? s.ids : nil
        }
        do {
            let added = try log.replaceInkWithText(strokes.map(\.id), text: data, pageId: pageId, keepInk: keepInk)
            refreshAfterExternalWrite(pageId: pageId)
            if keepInk {
                setSelection(pageId: pageId, ids: [added.id])
            } else if let selected {
                let converted = Set(strokes.map(\.id))
                setSelection(pageId: pageId, ids: selected.filter { !converted.contains($0) } + [added.id])
            }
            return added.id
        } catch {
            message = .error(error, context: "No se pudo convertir la escritura")
        }
        return nil
    }

    /// Writing into an existing text box with «Escritura a texto»: the recognized text is inserted at `index`
    /// (UTF-16 offset; nil = the end) with a space (or the line break) between it and the neighbouring text, and the
    /// ink is removed (`HandwritingLayout.inserting`; in a Markdown box the text is escaped so it shows as written).
    /// One operation (`OperationLog.insertHandwriting`).
    @discardableResult
    func insertHandwriting(pageId: String, strokeIds: [String], text: String, into textId: String, at index: Int?) -> Bool {
        guard let e = element(textId, pageId: pageId), case .text(var data) = e.content,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        data.markdown = HandwritingLayout.inserting(text, into: data.markdown, mode: data.mode, at: index)
        data = MathTypesetter.refreshIfNeeded(data)
        data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
        var updated = e
        updated.content = .text(data)
        do {
            try log.insertHandwriting(strokeIds, into: updated)
            refreshAfterExternalWrite(pageId: pageId)
            return true
        } catch {
            message = .error(error, context: "No se pudo añadir el texto")
            return false
        }
    }

    /// Replaces a text box's text after a handwriting gesture (scratch-out, split / join). One undo step; a box
    /// left empty is removed.
    @discardableResult
    func applyTextGesture(pageId: String, textId: String, newText: String) -> Bool {
        guard var e = element(textId, pageId: pageId), case .text(var data) = e.content, data.markdown != newText else { return false }
        do {
            if newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try log.removeElements([textId])
            } else {
                data.markdown = newText
                data = MathTypesetter.refreshIfNeeded(data)
                data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
                e.content = .text(data)
                _ = try log.updateElements([e], kind: .editText)
            }
            if selection?.ids.contains(textId) == true { clearSelection() }
            refreshAfterExternalWrite(pageId: pageId)
            return true
        } catch {
            message = .error(error, context: "No se pudo cambiar el texto")
            return false
        }
    }

    /// The text box (and the caret position in it) a handwriting stroke starting at `point` writes into: the
    /// topmost text box whose frame (grown by 4 pt) contains the point. The position is the character boundary
    /// closest to the point on the closest line (`HandwritingLayout.insertionIndex`) when the box's characters can be
    /// laid out, else the end.
    func handwritingTarget(pageId: String, at point: Point) -> (textId: String, index: Int?)? {
        for e in elements(pageId).reversed() {
            guard case .text(let data) = e.content, data.frame.outsetBy(4).contains(point) else { continue }
            guard let boxes = CoreTextBoxDrawer.characterBoxes(data) else { return (e.id, nil) }
            return (e.id, HandwritingLayout.insertionIndex(at: point, boxes: boxes))
        }
        return nil
    }

    /// Runs a handwriting gesture over typed text (scratch-out deletes words; a vertical bar splits or joins
    /// them). Returns true when typed text changed (the gesture stroke is then not kept as ink).
    @discardableResult
    func applyHandwritingGesture(_ gesture: HandwritingLayout.Gesture, pageId: String) -> Bool {
        for e in elements(pageId).reversed() {
            guard case .text(let data) = e.content, let boxes = CoreTextBoxDrawer.characterBoxes(data) else { continue }
            let newText: String?
            switch gesture {
            case .scratchOut(let r):
                guard r.intersects(data.frame) else { continue }
                newText = HandwritingLayout.scratchingOut(r, text: data.markdown, boxes: boxes)
            case .verticalBar(let x, let minY, let maxY):
                guard data.frame.outsetBy(2).contains(Point(x, (minY + maxY) / 2)) else { continue }
                newText = HandwritingLayout.splittingOrJoining(x: x, minY: minY, maxY: maxY, text: data.markdown, boxes: boxes)
            }
            if let newText, applyTextGesture(pageId: pageId, textId: e.id, newText: newText) { return true }
        }
        return false
    }
}
