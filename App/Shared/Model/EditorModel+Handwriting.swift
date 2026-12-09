import Foundation
import LibretaCore

/// «Escritura a texto» edits (docs/SPEC.md "Escritura a texto"): each one is a single undo step that restores the
/// ink (or the words) exactly.
extension EditorModel {
    /// Replaces handwriting by a text box placed where it was written: left edge of the ink, first baseline on the
    /// ink's baseline (snapped to the rules on ruled paper), font size from the ink's x-height
    /// (`HandwritingLayout.placement`). The text goes in as «Texto simple» so recognized characters such as `*`,
    /// `#`, `1.` or `$` show as written. `keepInk`: «Mantener tinta y añadir texto debajo» — the ink stays and the
    /// box goes under it. Returns the new text element's id.
    @discardableResult
    func replaceInkWithText(pageId: String, strokeIds: [String], text: String, keepInk: Bool,
                            lines knownLines: [HandwritingLayout.Line]? = nil) -> String? {
        let strokes = elements(pageId).filter { strokeIds.contains($0.id) }
        guard let page = page(pageId), let first = strokes.first?.bounds, !text.isEmpty else { return nil }
        let bounds = strokes.dropFirst().reduce(first) { $0.union($1.bounds) }
        let lines = knownLines ?? HandwritingLayout.lines(strokes)
        let place = HandwritingLayout.placement(lines, paper: page.paper)
            ?? (x: bounds.minX, baseline: bounds.maxY, size: 14)
        let ink = PaperPalette.colors(for: page.paper.color).defaultInk.hexRGB + "FF"
        var data = TextData(frame: Rect(x: place.x, y: 0, w: 120, h: place.size * 1.4), markdown: text, mode: .plain,
                            size: place.size, color: ink)
        let natural = CoreTextBoxDrawer.naturalWidth(text, like: data) + 4
        data.frame.x = min(max(0, place.x), max(0, page.paper.width - 60))
        data.frame.w = min(max(natural, bounds.w, 60), max(60, page.paper.width - data.frame.x - 4))
        if keepInk {
            data.frame.y = bounds.maxY + 6
        } else {
            data.frame.y = place.baseline - CoreTextBoxDrawer.firstBaselineOffset(data)
        }
        data.frame.y = min(max(0, data.frame.y), max(0, page.paper.height - data.size * 1.4))
        data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
        do {
            let (added, _) = try log.perform(.editText) { () throws -> [Element] in
                if !keepInk { try store.removeElements(strokes.map(\.id)) }
                return try store.addElements([.text(data)], pageId: pageId)
            }
            refreshAfterExternalWrite(pageId: pageId)
            if let id = added.first?.id {
                if keepInk { setSelection(pageId: pageId, ids: [id]) }
                return id
            }
        } catch {
            message = .error(error, context: "No se pudo convertir la escritura")
        }
        return nil
    }

    /// Writing into an existing text box with «Escritura a texto»: the recognized text is inserted at `index`
    /// (UTF-16 offset; nil = the end) with a space (or the line break) between it and the neighbouring text, and the
    /// ink is removed. In a Markdown box the text is escaped so it shows as written. One undo step.
    @discardableResult
    func insertHandwriting(pageId: String, strokeIds: [String], text: String, into textId: String, at index: Int?) -> Bool {
        guard let e = element(textId, pageId: pageId), case .text(var data) = e.content, !text.isEmpty else { return false }
        let ns = data.markdown as NSString
        let at = min(max(0, index ?? ns.length), ns.length)
        var piece = data.mode == .plain ? text : HandwritingLayout.escapingMarkdown(text)
        let before = at > 0 ? ns.character(at: at - 1) : nil
        let after = at < ns.length ? ns.character(at: at) : nil
        let isGap: (unichar?) -> Bool = { c in c == nil || c == 0x20 || c == 0x0A }
        if !isGap(before) { piece = " " + piece }
        if !isGap(after) { piece += " " }
        data.markdown = ns.replacingCharacters(in: NSRange(location: at, length: 0), with: piece)
        data = MathTypesetter.refreshIfNeeded(data)
        data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
        var updated = e
        updated.content = .text(data)
        do {
            _ = try log.perform(.editText) { () throws -> Void in
                try store.removeElements(strokeIds)
                _ = try store.updateElements([updated])
            }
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
    /// closest to the point when the box's characters can be laid out, else the end.
    func handwritingTarget(pageId: String, at point: Point) -> (textId: String, index: Int?)? {
        for e in elements(pageId).reversed() {
            guard case .text(let data) = e.content, data.frame.outsetBy(4).contains(point) else { continue }
            guard let boxes = CoreTextBoxDrawer.characterBoxes(data), !boxes.isEmpty else { return (e.id, nil) }
            // The line under the point, then the closest boundary on it.
            let line = boxes.min { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) }!
            let onLine = boxes.filter { abs($0.rect.midY - line.rect.midY) < 0.5 }
            var best = (index: NSMaxRange(onLine.last!.range), distance: abs(onLine.last!.rect.maxX - point.x))
            for c in onLine where abs(c.rect.minX - point.x) < best.distance {
                best = (c.range.location, abs(c.rect.minX - point.x))
            }
            return (e.id, best.index)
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
