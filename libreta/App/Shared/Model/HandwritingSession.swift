import Foundation
import LibretaCore

/// The «Escritura a texto» mode of one canvas (Mac and iPad share it; docs/APP_NOTES.md "Escritura a texto"):
///
/// - strokes drawn in the mode wait as pending ink; 0.8 s after the pen lifts from the last one, or as soon as the pen
///   starts a new line or another region of the page (`HandwritingLayout.startsNewRegion`), the pending ink is
///   recognized. The pause runs only between strokes: `penDown` stops it and `penUp` / `strokeAdded` start it again,
///   so a long stroke (one cursive word) never has the words before it recognized under the pen (as on Android);
/// - while it is recognized the ink stays visible with a shimmer (`onRecognizing`);
/// - the result replaces the ink in place (`EditorModel.replaceInkWithText`), or is inserted into the text box the
///   writing started in (`EditorModel.insertHandwriting`); when nothing is recognized the ink stays and a notice
///   says so;
/// - a scratch-out over typed words deletes them, a vertical bar splits or joins words (`gesture(pageId:points:)`,
///   called before a finished stroke is stored).
@MainActor
final class HandwritingSession {
    weak var model: EditorModel?
    /// Shimmer over ink being recognized (page id, ink bounds) and its end (rect nil).
    var onRecognizing: (_ pageId: String, _ rect: Rect?) -> Void = { _, _ in }
    /// The recognizer (tests replace it; the app uses Vision on device).
    var recognizer: ([Element], @escaping (HandwritingRecognizer.Recognition?) -> Void) -> Void = HandwritingRecognizer.recognize
    /// Pause after the last stroke before the pending ink is recognized.
    var delay: TimeInterval = 0.8

    /// Pending stroke ids per page, in drawing order.
    private(set) var pending: [String: [String]] = [:]
    /// Where the pending ink of a page writes into (a text box under the pen when the first stroke started).
    private var targets: [String: (textId: String, index: Int?)] = [:]
    private(set) var recognizing: [String: Rect] = [:]
    private var timer: Timer?
    /// Between `penDown` and the end of that stroke (`strokeAdded` / `penUp`): the pause does not run.
    private(set) var penIsDown = false

    init(model: EditorModel?) { self.model = model }

    var hasPending: Bool { pending.values.contains { !$0.isEmpty } }

    /// The pen touches page `pageId` at `point` in the mode: recognizes what is pending elsewhere, or on this page
    /// when the pen moved to a new line or region; remembers the text box the writing starts in.
    func penDown(pageId: String, at point: Point) {
        // The pause is between strokes, never while the pen writes.
        timer?.invalidate()
        timer = nil
        penIsDown = true
        guard let model else { return }
        for (other, ids) in pending where other != pageId && !ids.isEmpty { flush(pageId: other) }
        if let ids = pending[pageId], !ids.isEmpty {
            let strokes = model.elements(pageId).filter { ids.contains($0.id) }
            if let last = HandwritingLayout.lines(strokes).max(by: { $0.baseline < $1.baseline }),
               let first = strokes.first?.bounds {
                let bounds = strokes.dropFirst().reduce(first) { $0.union($1.bounds) }
                if HandwritingLayout.startsNewRegion(pending: bounds, baseline: last.baseline, xHeight: last.xHeight, at: point) {
                    flush(pageId: pageId)
                }
            }
        }
        if pending[pageId, default: []].isEmpty {
            if let t = model.handwritingTarget(pageId: pageId, at: point) { targets[pageId] = t } else { targets[pageId] = nil }
        }
    }

    /// A finished stroke of the mode: true when it was a gesture over typed text (then it must not be stored).
    /// Gestures count only between words: while ink is pending on the page, every stroke is writing.
    func gesture(pageId: String, points: [StrokePoint]) -> Bool {
        guard let model, pending[pageId, default: []].isEmpty, let g = HandwritingLayout.gesture(points) else { return false }
        return model.applyHandwritingGesture(g, pageId: pageId)
    }

    /// A stroke of the mode was stored: it waits for the pause (which starts now, the pen being up).
    func strokeAdded(_ id: String, pageId: String) {
        pending[pageId, default: []].append(id)
        penUp()
    }

    /// The pen lifted (or the stroke was cancelled, or taken as a gesture / tap and not stored): the pause before
    /// recognizing what is pending starts again. Safe to call more than once.
    func penUp() {
        penIsDown = false
        if hasPending { schedule() } else { timer?.invalidate(); timer = nil }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                // A pen that went down after the timer was armed keeps the ink pending (penDown invalidates it; this
                // guards a fire already queued).
                guard let self, !self.penIsDown else { return }
                self.flush()
            }
        }
    }

    /// Recognizes everything pending now (the pause ended, the tool changed, the editor closes).
    func flush() {
        timer?.invalidate()
        timer = nil
        for pageId in Array(pending.keys) { flush(pageId: pageId) }
    }

    func flush(pageId: String) {
        guard let model, let ids = pending[pageId], !ids.isEmpty else { pending[pageId] = nil; return }
        pending[pageId] = nil
        let target = targets.removeValue(forKey: pageId)
        let strokes = model.elements(pageId).filter { ids.contains($0.id) }
        guard let first = strokes.first?.bounds else { return }
        let bounds = strokes.dropFirst().reduce(first) { $0.union($1.bounds) }
        let key = pageId + "#" + ids[0]
        recognizing[key] = bounds
        onRecognizing(pageId, bounds)
        recognizer(strokes) { [weak self] result in
            guard let self else { return }
            self.recognizing[key] = nil
            self.onRecognizing(pageId, self.recognizing.first(where: { $0.key.hasPrefix(pageId + "#") })?.value)
            guard let model = self.model else { return }
            // Strokes undone or erased meanwhile are left out.
            let alive = Set(model.elements(pageId).map(\.id))
            let still = ids.filter(alive.contains)
            guard !still.isEmpty else { return }
            guard let result, !result.text.isEmpty else {
                model.message = .warning("No se pudo reconocer la escritura: queda como tinta")
                return
            }
            if let target, model.element(target.textId, pageId: pageId) != nil {
                model.insertHandwriting(pageId: pageId, strokeIds: still, text: result.text, into: target.textId, at: target.index)
            } else {
                model.replaceInkWithText(pageId: pageId, strokeIds: still, text: result.text, keepInk: false,
                                         lines: still.count == ids.count ? result.lines : nil)
            }
        }
    }

    /// Drops the pending ink without recognizing it (the notebook closed under it).
    func cancel() {
        timer?.invalidate()
        timer = nil
        penIsDown = false
        pending = [:]
        targets = [:]
    }
}
