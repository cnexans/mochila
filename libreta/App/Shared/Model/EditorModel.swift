import CoreGraphics
import Foundation
import LibretaCore
import Observation

/// The canvas a model drives (AppKit on macOS, UIKit on iPad). Called on the main thread after the model changed.
protocol EditorCanvas: AnyObject {
    /// The page list or page sizes changed (add, delete, move, paper size): lay the pages out again.
    func pagesDidChange()
    /// Elements of a page changed: render it again.
    func pageContentDidChange(_ pageId: String)
    /// Selection (ids or bounds) changed.
    func selectionDidChange()
    /// Bring page `index` into view.
    func scroll(toPage index: Int, animated: Bool)
}

/// The lasso selection: ids on one page, in z order, and their bounds.
struct Selection: Equatable {
    var pageId: String
    var ids: [String]
    var bounds: Rect
    var geometry: SelectionGeometry { SelectionGeometry(bounds: bounds) }
}

/// A text box being typed (a new one has no element yet).
struct TextEditSession: Equatable {
    var elementId: String?
    var pageId: String
    var data: TextData
    /// Caret position to start with (UTF-16 offset), nil = end.
    var caret: Int?
}

/// Lasso → «Convertir a texto»: what was recognized, editable before it replaces the ink.
struct InkConversion: Identifiable, Equatable {
    let id = UUID()
    var pageId: String
    var strokeIds: [String]
    var text: String
    var recognizing: Bool
}

/// An image being cropped («Recortar»).
struct CropTarget: Identifiable, Equatable {
    var pageId: String
    var elementId: String
    var id: String { elementId }
}

/// Scope of «Cambiar papel».
/// What «Cambiar papel» asks for, from the sheet's choices: for one page or the selected pages only what differs
/// from the page's paper; for the whole notebook every choice (pages may differ from each other). The margin line
/// exists on ruled papers only (`PaperChoice.allowsMargin`): other templates store it off.
enum PaperChoice {
    static func allowsMargin(_ template: PaperTemplate) -> Bool { PaperGeometry.ruleSpacing(template) != nil }

    static func change(from p: PaperSpec, template: PaperTemplate, color: PaperColor, size: PaperSize,
                       orientation: PaperOrientation, margin: Bool, scope: PaperScope) -> PaperChange {
        let margin = margin && allowsMargin(template)
        if scope == .all {
            return PaperChange(template: template, color: color, size: size, orientation: orientation, margin: margin)
        }
        return PaperChange(template: template != p.template ? template : nil, color: color != p.color ? color : nil,
                           size: size != p.size ? size : nil, orientation: orientation != p.orientation ? orientation : nil,
                           margin: margin != p.margin ? margin : nil)
    }
}

enum PaperScope: String, CaseIterable, Identifiable {
    case page, selected, all
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .page: return "Esta página"
        case .selected: return "Páginas seleccionadas"
        case .all: return "Toda la libreta"
        }
    }
}

/// One open notebook: pages, element cache, undo log, selection and every editing action (each user gesture is one
/// operation of the core's `OperationLog`, persisted immediately). Platform-neutral: the macOS and iPad canvases
/// translate input into these calls (docs/APP_NOTES.md "Editor model").
@MainActor
@Observable
final class EditorModel {
    let store: LibretaStore
    let tools: ToolState
    @ObservationIgnored let log: OperationLog
    @ObservationIgnored let render: RenderService
    @ObservationIgnored weak var canvas: EditorCanvas?

    private(set) var notebook: Notebook
    private(set) var pages: [Page] = []
    private(set) var layout = PageLayout()
    /// Page shown by «Página n de N» (0-based).
    var currentPageIndex = 0 { didSet { if currentPageIndex != oldValue { pageChanged() } } }
    var zoom: Double = 1
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var undoLabel = "Deshacer"
    private(set) var redoLabel = "Rehacer"
    private(set) var selection: Selection?
    var textSession: TextEditSession? { didSet { unsavedStateChanged() } }
    var message: UserMessage?
    /// Sheets the canvas opens.
    var conversion: InkConversion?
    var cropTarget: CropTarget?
    var paperSheetPageId: String?
    /// «Cambiar portada» from the thumbnails' «Portada» tile.
    var coverSheetShown = false
    /// Bumped when a page's content changes (thumbnails observe it).
    private(set) var pageVersions: [String: Int] = [:]
    /// Thumbnails sidebar: shown, and the pages selected there (multi-select for move / delete / paper).
    var thumbnailsVisible = true
    var selectedPageIds: Set<String> = []
    /// While a pointer gesture runs (canvas) — selection menus hide.
    var gestureActive = false { didSet { unsavedStateChanged() } }
    /// Told whether the editor holds state not yet in the store (a text session or a running gesture), so personal
    /// sync defers applying received changes to this notebook (SyncAppHost.probe).
    @ObservationIgnored var onUnsavedStateChange: ((Bool) -> Void)?
    var hasUnsavedState: Bool { textSession != nil || gestureActive }
    private func unsavedStateChanged() { onUnsavedStateChange?(hasUnsavedState) }
    /// Where each page thumbnail is on screen (window points, y down), and the visible part of the thumbnails
    /// column, reported by the sidebar (Mac) / rail (iPad): a selection dragged over a thumbnail drops onto that page.
    @ObservationIgnored var thumbnailFrames: [String: CGRect] = [:]
    @ObservationIgnored var thumbnailArea: CGRect = .zero
    /// The thumbnail a dragged selection is over (highlighted; dropping moves the selection to that page).
    var selectionDropPageId: String?

    @ObservationIgnored private var elementCache: [String: [Element]] = [:]
    @ObservationIgnored private var lastDataVersion: Int?
    @ObservationIgnored private var openedMarkTask: DispatchWorkItem?

    /// `sessionId`: the undo history's session (per window; stable across relaunches so undo survives them).
    init(store: LibretaStore, notebookId: String, tools: ToolState, render: RenderService, sessionId: String) throws {
        self.store = store
        self.tools = tools
        self.render = render
        notebook = try store.requireNotebook(notebookId)
        log = try OperationLog(store: store, notebookId: notebookId, sessionId: sessionId)
        try reloadPages()
        if let last = notebook.lastPageId, let i = pages.firstIndex(where: { $0.id == last }) { currentPageIndex = i }
        lastDataVersion = try? store.dataVersion()
        refreshUndoState()
        try? store.markOpened(notebookId, pageId: currentPage?.id)
    }

    // MARK: Pages and elements

    var currentPage: Page? { pages.indices.contains(currentPageIndex) ? pages[currentPageIndex] : pages.first }

    /// The current page for a visible area whose dominant page is `dominant`: while a text box is typed in, its page
    /// (review round 5: on iPad the canvas scrolls a box at the bottom of a page above the keyboard, and the top bar
    /// said «Página 2 de 3» while page 1 was being typed on).
    func visiblePageIndex(dominant: Int) -> Int {
        if let s = textSession, let i = pageIndex(s.pageId) { return i }
        return dominant
    }
    var pageLabel: String { "Página \(min(currentPageIndex + 1, max(pages.count, 1))) de \(pages.count)" }
    var isPDFNotebook: Bool { pages.contains { if case .pdf = $0.background { return true } else { return false } } }

    func page(_ id: String) -> Page? { pages.first { $0.id == id } }
    func pageIndex(_ id: String) -> Int? { pages.firstIndex { $0.id == id } }

    /// Elements of a page, bottom to top (loaded once, then kept in sync by the editing calls).
    func elements(_ pageId: String) -> [Element] {
        if let e = elementCache[pageId] { return e }
        let loaded = (try? store.elements(pageId: pageId)) ?? []
        elementCache[pageId] = loaded
        return loaded
    }

    func isLoaded(_ pageId: String) -> Bool { elementCache[pageId] != nil }

    func element(_ id: String, pageId: String) -> Element? { elements(pageId).first { $0.id == id } }

    private func reloadPages() throws {
        pages = try store.pages(notebookId: notebook.id)
        layout = PageLayout(sizes: pages.map(\.paper.pageSize))
        let live = Set(pages.map(\.id))
        elementCache = elementCache.filter { live.contains($0.key) }
        selectedPageIds = selectedPageIds.intersection(live)
        if currentPageIndex >= pages.count { currentPageIndex = max(0, pages.count - 1) }
    }

    private func reloadElements(_ pageId: String) {
        elementCache[pageId] = (try? store.elements(pageId: pageId)) ?? []
        pruneSelection(pageId)
        contentChanged(pageId)
    }

    /// Drops selected ids that no longer exist on a reloaded page (a conversion, an erase, another window's change),
    /// so the selection box and its menu never act on elements that are gone.
    private func pruneSelection(_ pageId: String) {
        guard let s = selection, s.pageId == pageId else { return }
        let alive = Set(elementCache[pageId]?.map(\.id) ?? [])
        let kept = s.ids.filter { alive.contains($0) }
        guard kept.count != s.ids.count else { return }
        if kept.isEmpty { clearSelection() } else { setSelection(pageId: pageId, ids: kept) }
    }

    /// After a write made outside the convenience calls (handwriting conversion): reload and refresh undo state.
    func refreshAfterExternalWrite(pageId: String) {
        reloadElements(pageId)
        refreshUndoState()
        lastDataVersion = try? store.dataVersion()
    }

    private func contentChanged(_ pageId: String) {
        pageVersions[pageId, default: 0] += 1
        canvas?.pageContentDidChange(pageId)
    }

    private func pagesChanged() {
        canvas?.pagesDidChange()
    }

    private func pageChanged() {
        openedMarkTask?.cancel()
        let id = notebook.id, pageId = currentPage?.id, store = store
        let task = DispatchWorkItem { try? store.markOpened(id, pageId: pageId) }
        openedMarkTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: task)
    }

    // MARK: Running operations

    /// Runs one user action; errors become a message. Returns nil when it failed.
    @discardableResult
    private func run<T>(_ context: String? = nil, _ body: () throws -> T) -> T? {
        do {
            let v = try body()
            refreshUndoState()
            lastDataVersion = try? store.dataVersion()
            return v
        } catch {
            message = .error(error, context: context)
            refreshUndoState()
            return nil
        }
    }

    func refreshUndoState() {
        let u = try? log.undoCandidate()
        let r = try? log.redoCandidate()
        canUndo = u != nil
        canRedo = r != nil
        undoLabel = u.flatMap { $0 }.map { "Deshacer " + (OperationKind(rawValue: $0.kind)?.displayName ?? "cambio") } ?? "Deshacer"
        redoLabel = r.flatMap { $0 }.map { "Rehacer " + (OperationKind(rawValue: $0.kind)?.displayName ?? "cambio") } ?? "Rehacer"
    }

    func undo() { applyHistory { try log.undo() } }
    func redo() { applyHistory { try log.redo() } }

    private func applyHistory(_ step: () throws -> OperationRecord) {
        commitTextIfNeeded()
        do {
            let record = try step()
            afterHistory(record)
        } catch let e as LibretaError where e.code == .conflict {
            // «Nothing to undo / redo» is not worth a message. Another window, device or the CLI changed what the
            // op touched: nothing was overwritten, the op left the stack (the next undo reaches the one before);
            // say so and show that other change now.
            if Self.isHistoryConflict(e) {
                message = .warning(e.message)
                reloadIfChangedExternally()
            }
        } catch {
            message = .error(error)
        }
        refreshUndoState()
        lastDataVersion = try? store.dataVersion()
    }

    /// The undo / redo conflicts the user is told about («Otro cambio impide deshacer / rehacer»).
    static func isHistoryConflict(_ e: LibretaError) -> Bool {
        e.code == .conflict && (e.message == OperationLog.undoConflict || e.message == OperationLog.redoConflict)
    }

    /// Reloads what an undo / redo touched and keeps the selection on what still exists.
    private func afterHistory(_ record: OperationRecord) {
        var touchedPages = Set<String>()
        var pageRows = false
        for change in record.changes {
            switch change.table {
            case .pages: pageRows = true; touchedPages.insert(change.id)
            case .elements:
                for side in [change.before, change.after] {
                    if let p = side?["pageId"]?.stringValue { touchedPages.insert(p) }
                }
            }
        }
        if pageRows {
            try? reloadPages()
            pagesChanged()
        }
        for p in touchedPages where page(p) != nil { reloadElements(p) }
        if let s = selection {
            let alive = elements(s.pageId).filter { s.ids.contains($0.id) }
            if alive.isEmpty { clearSelection() } else { setSelection(pageId: s.pageId, ids: alive.map(\.id)) }
        }
    }

    // MARK: Ink

    /// Stores a finished stroke (one undo step). `shape`: a fitted shape (draw-and-hold / Formas).
    @discardableResult
    func addStroke(pageId: String, points: [StrokePoint], style: StrokeStyle) -> Element? {
        guard points.count >= 1 else { return nil }
        return run("No se pudo guardar el trazo") {
            let content = try ElementContent.stroke(style, points: points)
            let added = try log.addElements([content], pageId: pageId)
            appendCached(added, pageId: pageId)
            contentChanged(pageId)
            return added.first
        } ?? nil
    }

    /// The elements an eraser path would change (live preview while erasing; nothing is stored).
    func eraserPreview(pageId: String, path: [Point]) -> EraseResult? {
        try? Eraser.erase(path: path, radius: tools.eraserSize.radius, mode: tools.eraserMode, elements: elements(pageId))
    }

    /// Erases along `path` (one undo step for the whole gesture).
    func erase(pageId: String, path: [Point]) {
        guard !path.isEmpty else { return }
        run("No se pudo borrar") {
            let result = try Eraser.erase(path: path, radius: tools.eraserSize.radius, mode: tools.eraserMode, elements: elements(pageId))
            guard !result.isEmpty else { return }
            _ = try Eraser.apply(result, log: log, pageId: pageId)
            if let s = selection, s.pageId == pageId { clearSelection() }
            reloadElements(pageId)
        }
    }

    // MARK: Selection

    func setSelection(pageId: String, ids: [String]) {
        let set = Set(ids)
        let els = elements(pageId).filter { set.contains($0.id) }
        guard !els.isEmpty, let b = Lasso.selectionBounds(els) else { clearSelection(); return }
        selection = Selection(pageId: pageId, ids: els.map(\.id), bounds: b)
        canvas?.selectionDidChange()
    }

    func clearSelection() {
        guard selection != nil else { return }
        selection = nil
        canvas?.selectionDidChange()
    }

    var selectedElements: [Element] {
        guard let s = selection else { return [] }
        let set = Set(s.ids)
        return elements(s.pageId).filter { set.contains($0.id) }
    }

    /// Lasso (free-form or rectangle polygon) on a page.
    func select(pageId: String, polygon: [Point]) {
        let ids = (try? Lasso.select(polygon: polygon, elements: elements(pageId), filter: tools.lassoFilter)) ?? []
        if ids.isEmpty { clearSelection() } else { setSelection(pageId: pageId, ids: ids) }
    }

    /// «Seleccionar todo» on the current page.
    func selectAll(pageId: String? = nil) {
        guard let p = pageId ?? currentPage?.id else { return }
        let ids = Lasso.selectAll(elements(p), filter: tools.lassoFilter)
        if ids.isEmpty { clearSelection() } else { setSelection(pageId: p, ids: ids) }
    }

    /// Tap selection: topmost text box or image (any element when `includeStrokes`). Returns the id.
    @discardableResult
    func tapSelect(pageId: String, at point: Point, tolerance: Double, includeStrokes: Bool) -> String? {
        guard let id = try? Lasso.tapTarget(point: point, elements: elements(pageId), tolerance: tolerance,
                                            includeStrokes: includeStrokes, filter: .all) else { return nil }
        setSelection(pageId: pageId, ids: [id])
        return id
    }

    /// Topmost text box / image under a point (no selection change).
    func tapTarget(pageId: String, at point: Point, tolerance: Double = 0) -> Element? {
        guard let id = try? Lasso.tapTarget(point: point, elements: elements(pageId), tolerance: tolerance) else { return nil }
        return element(id, pageId: pageId)
    }

    var selectionHasHandwriting: Bool {
        selectedElements.contains { if case .stroke(let s, _) = $0.content { return s.tool != .highlighter } else { return false } }
    }

    /// Lasso «Convertir a texto»: recognizes the selected handwriting and opens the confirmation sheet.
    func convertSelectionToText() {
        guard let s = selection else { return }
        let strokes = selectedElements.filter { if case .stroke(let st, _) = $0.content { return st.tool != .highlighter } else { return false } }
        guard !strokes.isEmpty else { return }
        conversion = InkConversion(pageId: s.pageId, strokeIds: strokes.map(\.id), text: "", recognizing: true)
        HandwritingRecognizer.recognize(strokes) { [weak self] result in
            guard let self, self.conversion?.recognizing == true else { return }
            if let result {
                self.conversion?.text = result.text
                self.conversion?.recognizing = false
            } else {
                self.conversion = nil
                self.message = .warning("No se reconoció texto en la selección")
            }
        }
    }

    /// Applies a move / scale / rotate gesture to the selection (one undo step).
    func transformSelection(_ t: AffineTransform) {
        guard let s = selection, t != .identity else { return }
        run("No se pudo transformar la selección") {
            let moved = try Lasso.transform(selectedElements, by: t)
            let stored = try log.updateElements(moved, kind: .transform)
            replaceCached(stored, pageId: s.pageId)
            setSelection(pageId: s.pageId, ids: s.ids)
        }
    }

    /// Moves the selection onto another page (dropped there), at `offset` from where it was, on top of that page.
    func moveSelection(toPage targetId: String, transform t: AffineTransform) {
        guard let s = selection, targetId != s.pageId else { transformSelection(t); return }
        run("No se pudo mover la selección") {
            let moved = try Lasso.transform(selectedElements, by: t)
            var lastZ = elements(targetId).last?.zKey
            var relocated: [Element] = []
            for var e in moved {
                let z = try SortKey.between(lastZ, nil)
                e.pageId = targetId
                e.zKey = z
                lastZ = z
                relocated.append(e)
            }
            _ = try log.updateElements(relocated, kind: .transform)
            reloadElements(s.pageId)
            reloadElements(targetId)
            setSelection(pageId: targetId, ids: s.ids)
        }
    }

    /// The page whose thumbnail is under `point` (window points, y down) while a selection is dragged; nil over the
    /// selection's own page or outside the thumbnails.
    func selectionDropTarget(at point: CGPoint) -> String? {
        guard let s = selection, thumbnailArea.contains(point) else { return nil }
        guard let id = thumbnailFrames.first(where: { $0.value.contains(point) })?.key, id != s.pageId, page(id) != nil else { return nil }
        return id
    }

    /// Drops the selection on another page through its thumbnail (docs/SPEC.md "Lasso"): it keeps its position,
    /// moved just enough to stay on that page; one undo step; the canvas goes to that page.
    func dropSelection(onPage targetId: String) {
        guard let s = selection, targetId != s.pageId, let target = page(targetId), let i = pageIndex(targetId),
              let b = Lasso.selectionBounds(selectedElements) else { return }
        func shift(_ lo: Double, _ hi: Double, _ size: Double) -> Double {
            if hi - lo >= size { return -lo }
            if lo < 0 { return -lo }
            if hi > size { return size - hi }
            return 0
        }
        let t = AffineTransform.translation(shift(b.minX, b.maxX, target.paper.width), shift(b.minY, b.maxY, target.paper.height))
        moveSelection(toPage: targetId, transform: t)
        goToPage(i)
    }

    func nudgeSelection(dx: Double, dy: Double) { transformSelection(.translation(dx, dy)) }

    func recolorSelection(_ hex: String) {
        guard let s = selection, let c = InkPalette.normalized(hex) else { return }
        run("No se pudo cambiar el color") {
            let recolored = Lasso.recolor(selectedElements, color: c + "FF")
            let stored = try log.updateElements(recolored, kind: .recolor)
            replaceCached(stored, pageId: s.pageId)
            setSelection(pageId: s.pageId, ids: s.ids)
        }
    }

    func rewidthSelection(_ width: Double) {
        guard let s = selection else { return }
        run("No se pudo cambiar el grosor") {
            let changed = Lasso.rewidth(selectedElements, width: width)
            let stored = try log.updateElements(changed, kind: .restyle)
            replaceCached(stored, pageId: s.pageId)
            setSelection(pageId: s.pageId, ids: s.ids)
        }
    }

    func deleteSelection() {
        guard let s = selection else { return }
        run("No se pudo eliminar") {
            try log.removeElements(s.ids)
            clearSelection()
            reloadElements(s.pageId)
        }
    }

    func duplicateSelection() {
        guard let s = selection else { return }
        run("No se pudo duplicar") {
            let copies = try Lasso.duplicate(selectedElements, dx: 16, dy: 16)
            let added = try log.addElements(copies, pageId: s.pageId)
            appendCached(added, pageId: s.pageId)
            contentChanged(s.pageId)
            setSelection(pageId: s.pageId, ids: added.map(\.id))
        }
    }

    /// The selection as in-app pasteboard data (`dev.libreta.elements`).
    func copySelectionData() -> Data? {
        let els = selectedElements
        return els.isEmpty ? nil : Lasso.pasteboardData(els)
    }

    /// PNG of the selection («Captura» and the PNG flavor of copies), at 2× on a transparent background.
    func selectionPNG(scale: Double = 2) -> Data? {
        guard let s = selection, let page = page(s.pageId) else { return nil }
        let els = selectedElements
        guard !els.isEmpty, let b = Lasso.selectionBounds(els) else { return nil }
        let cache = ElementItemsCache()
        let list = PageScene.elementsList(page: page, elements: els, cache: cache)
        let renderer = CGDisplayListRenderer(assets: StoreDisplayListAssets(store: store), textDrawer: CoreTextBoxDrawer())
        guard let image = PageRasterizer.render(list, rect: b.outsetBy(2), scale: scale, renderer: renderer, opaque: false) else { return nil }
        return PageRasterizer.png(image)
    }

    func cutSelection() -> Data? {
        let data = copySelectionData()
        if data != nil { deleteSelection() }
        return data
    }

    /// Pastes `dev.libreta.elements` data onto a page (default: the current one). Elements keep their positions,
    /// shifted when they would land exactly on a copy, and are clamped onto the page. One undo step; selects them.
    func paste(elementsData data: Data, pageId: String? = nil) {
        guard let p = pageId ?? currentPage?.id, let page = page(p) else { return }
        run("No se pudo pegar") {
            var contents = try Lasso.contents(fromPasteboard: data)
            guard !contents.isEmpty else { return }
            // Shift when pasting over identical content (copy + paste on the same page).
            let existing = Set(elements(p).map(\.content))
            if contents.contains(where: { existing.contains($0) }) {
                contents = try shift(contents, dx: 16, dy: 16)
            }
            contents = try clampOntoPage(contents, page: page)
            let added = try log.addElements(contents, pageId: p)
            appendCached(added, pageId: p)
            contentChanged(p)
            setSelection(pageId: p, ids: added.map(\.id))
        }
    }

    private func shift(_ contents: [ElementContent], dx: Double, dy: Double) throws -> [ElementContent] {
        let temp = try contents.enumerated().map { i, c in
            Element(id: "tmp\(i)", pageId: "", zKey: "a0", content: c, bounds: try c.bounds(), createdAt: 0, updatedAt: 0)
        }
        return try Lasso.transform(temp, by: .translation(dx, dy)).map(\.content)
    }

    private func clampOntoPage(_ contents: [ElementContent], page: Page) throws -> [ElementContent] {
        let bounds = try contents.map { try $0.bounds() }
        guard let first = bounds.first else { return contents }
        let b = bounds.dropFirst().reduce(first) { $0.union($1) }
        var dx = 0.0, dy = 0.0
        if b.maxX > page.paper.width { dx = page.paper.width - b.maxX }
        if b.minX + dx < 0 { dx = -b.minX }
        if b.maxY > page.paper.height { dy = page.paper.height - b.maxY }
        if b.minY + dy < 0 { dy = -b.minY }
        return dx == 0 && dy == 0 ? contents : try shift(contents, dx: dx, dy: dy)
    }

    /// Adds just-stored elements to the cache (a page not loaded yet is read from the store, which has them).
    private func appendCached(_ added: [Element], pageId: String) {
        if var list = elementCache[pageId] {
            list.append(contentsOf: added)
            elementCache[pageId] = list
        } else {
            elementCache[pageId] = (try? store.elements(pageId: pageId)) ?? added
        }
    }

    private func replaceCached(_ updated: [Element], pageId: String) {
        var list = elements(pageId)
        let byId = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
        for i in list.indices { if let u = byId[list[i].id] { list[i] = u } }
        elementCache[pageId] = list
        contentChanged(pageId)
    }

    // MARK: Text

    static let defaultTextWidth = 320.0

    /// Starts typing a new text box at `point` (top-left of the box).
    func beginNewText(pageId: String, at point: Point, markdown: String = "", caret: Int? = nil) {
        commitTextIfNeeded()
        clearSelection()
        guard let page = page(pageId) else { return }
        let x = min(max(point.x, 8), max(8, page.paper.width - 80))
        let w = min(Self.defaultTextWidth, page.paper.width - x - 16)
        let ink = PaperPalette.colors(for: page.paper.color).defaultInk.hexRGB + "FF"
        let frame = Rect(x: x, y: min(max(point.y, 8), page.paper.height - 30), w: max(w, 60), h: 22)
        var data = TextData(frame: frame, markdown: markdown, color: ink)
        if tools.snapTextToRules { data.frame.y = Self.ruledTop(data, tapY: point.y, paper: page.paper) }
        textSession = TextEditSession(elementId: nil, pageId: pageId, data: data, caret: caret)
        contentChanged(pageId)
    }

    /// Ruled paper («Ajustar a los renglones», on by default): the top of a new box so that its first baseline sits
    /// on the rule under the tap — the first rule of the paper's layout (`PaperGeometry.layout`, the rules drawn and
    /// the ones converted handwriting snaps to) at or below `tapY`, at most one rule spacing below it. Above the
    /// first rule, below the last one, on other templates, or when the box would leave the page, the top stays.
    static func ruledTop(_ data: TextData, tapY: Double, paper: PaperSpec) -> Double {
        guard let mm = PaperGeometry.ruleSpacing(paper.template) else { return data.frame.y }
        let spacing = mm * PaperGeometry.pointsPerMillimeter
        let rules = PaperGeometry.layout(for: paper).lines.filter { $0.role == .rule }.map(\.from.y)
        guard let baseline = rules.filter({ $0 >= tapY - 1e-6 && $0 <= tapY + spacing + 1e-6 }).min() else {
            return data.frame.y
        }
        let top = baseline - CoreTextBoxDrawer.firstBaselineOffset(data)
        guard top >= 0, top <= paper.height - 30 else { return data.frame.y }
        return top
    }

    /// «Fórmula»: a new box with `$$ $$`, the caret between the delimiters.
    func beginFormula(pageId: String, at point: Point) {
        beginNewText(pageId: pageId, at: point, markdown: "$$  $$", caret: 3)
    }

    /// Edits an existing text box.
    func beginEditing(textId: String, pageId: String) {
        commitTextIfNeeded()
        guard let e = element(textId, pageId: pageId), case .text(let data) = e.content else { return }
        clearSelection()
        textSession = TextEditSession(elementId: textId, pageId: pageId, data: data, caret: nil)
        contentChanged(pageId)
    }

    /// Ends the text session with `markdown` (nil = keep the session's text): typesets formulas, sizes the box to
    /// its text, and stores it (add / edit-text / remove when emptied; one undo step).
    func commitText(_ markdown: String? = nil) {
        guard var session = textSession else { return }
        textSession = nil
        if let markdown { session.data.markdown = markdown }
        let trimmed = session.data.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        run("No se pudo guardar el texto") {
            if trimmed.isEmpty || trimmed == "$$  $$" || trimmed == "$$ $$" || trimmed == "$$$$" {
                if let id = session.elementId { try log.removeElements([id]) }
                reloadElements(session.pageId)
                return
            }
            var data = MathTypesetter.refreshIfNeeded(session.data)
            data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
            // A formula that does not typeset stays as its TeX source in the box, and so do the formulas past the
            // 500 a box caches: say why once the editor closes (the selection menu keeps showing it,
            // `selectionTextNotice`).
            if let notice = Self.textNotice(data) { message = .warning(notice) }
            if let id = session.elementId, var e = element(id, pageId: session.pageId) {
                guard e.content != .text(data) else { contentChanged(session.pageId); return }
                e.content = .text(data)
                _ = try log.updateElements([e], kind: .editText)
            } else {
                _ = try log.addElements([.text(data)], pageId: session.pageId)
            }
            reloadElements(session.pageId)
        }
        if textSession == nil { contentChanged(session.pageId) }
    }

    func cancelText() {
        guard let s = textSession else { return }
        textSession = nil
        contentChanged(s.pageId)
    }

    func commitTextIfNeeded() { if textSession != nil { commitText() } }

    /// «Error en la fórmula $…$: <MathJax message>».
    static func mathErrorText(_ e: MathError) -> String { "Error en la fórmula $\(e.tex)$: \(e.message)" }

    /// What a text box says about its formulas, for the selection menu and after editing: the core's notice when
    /// it has more distinct formulas than a box caches («Este cuadro tiene más de 500 fórmulas…»,
    /// `MathTypesetter.formulaNotice`), else its first TeX error («Error en la fórmula $…$: …»), else nil.
    static func textNotice(_ data: TextData) -> String? {
        guard data.mode == .markdown, data.markdown.contains("$") else { return nil }
        if let notice = MathTypesetter.formulaNotice(markdown: data.markdown) { return notice }
        return mathErrors(in: data.markdown, fontSize: data.size).first.map(mathErrorText)
    }

    /// The notice of the single selected text box (`textNotice`), for the selection menu.
    var selectionTextNotice: String? {
        let els = selectedElements
        guard els.count == 1, case .text(let data) = els[0].content else { return nil }
        return Self.textNotice(data)
    }

    /// What the text box editor shows under the box while typing: the formula-count notice and the TeX errors, one
    /// per line (`text`), and the same for VoiceOver (`accessibility`); nil when there is nothing to say.
    static func editingNotes(_ markdown: String, fontSize: Double) -> (text: String, accessibility: String)? {
        var lines: [String] = []
        var spoken: [String] = []
        if let notice = MathTypesetter.formulaNotice(markdown: markdown) { lines.append(notice); spoken.append(notice) }
        let errors = mathErrors(in: markdown, fontSize: fontSize)
        if !errors.isEmpty {
            lines += errors.map { "$\($0.tex)$: \($0.message)" }
            spoken.append("Error en la fórmula: " + errors.map(\.message).joined(separator: ", "))
        }
        return lines.isEmpty ? nil : (lines.joined(separator: "\n"), spoken.joined(separator: ". "))
    }

    /// Typesetting errors of a text (shown under the box while editing: «TeX error» message of CA7). Like the cache,
    /// only the first `Limits.maxFormulasPerText` distinct formulas are typeset (the rest show as TeX anyway).
    static func mathErrors(in markdown: String, fontSize: Double = 14) -> [MathError] {
        guard let t = try? MathTypesetter.shared() else { return [] }
        var errors: [MathError] = []
        var seen = Set<String>()
        for span in MathTypesetter.spans(in: markdown) {
            guard seen.insert((span.display ? "D" : "I") + span.tex).inserted else { continue }
            if seen.count > Limits.maxFormulasPerText { break }
            do { _ = try t.typeset(tex: span.tex, display: span.display, fontSize: fontSize) }
            catch let e as MathError { errors.append(e) }
            catch {}
        }
        return errors
    }

    /// Text style changes on a box (font, size, color, alignment, mode).
    func restyleText(_ id: String, pageId: String, _ change: (inout TextData) -> Void) {
        guard var e = element(id, pageId: pageId), case .text(var data) = e.content else { return }
        change(&data)
        data = MathTypesetter.refreshIfNeeded(data)
        data.frame.h = CoreTextBoxDrawer.fittedHeight(data)
        e.content = .text(data)
        run("No se pudo cambiar el texto") {
            let stored = try log.updateElements([e], kind: .restyle)
            replaceCached(stored, pageId: pageId)
            if selection?.ids == [id] { setSelection(pageId: pageId, ids: [id]) }
        }
    }

    // MARK: Images

    /// Imports image bytes and places the image centered at `center` (default: the current page's center), at most
    /// half the page wide. One undo step; selects it.
    @discardableResult
    func insertImage(data: Data, pageId: String? = nil, center: Point? = nil) -> Element? {
        guard let p = pageId ?? currentPage?.id, let page = page(p) else { return nil }
        return run("No se pudo insertar la imagen") {
            let asset = try store.importImage(data: data)
            let iw = Double(asset.width ?? 400), ih = Double(asset.height ?? 300)
            let maxW = page.paper.width * 0.5, maxH = page.paper.height * 0.5
            let s = min(1, maxW / max(iw, 1), maxH / max(ih, 1)) * min(1, 72.0 / 72.0)
            let w = max(24, iw * s), h = max(24, ih * s)
            let c = center ?? Point(page.paper.width / 2, page.paper.height / 2)
            let x = min(max(c.x - w / 2, 0), max(0, page.paper.width - w))
            let y = min(max(c.y - h / 2, 0), max(0, page.paper.height - h))
            let image = ImageData(frame: Rect(x: x, y: y, w: w, h: h), assetId: asset.id)
            let added = try log.addElements([.image(image)], pageId: p)
            appendCached(added, pageId: p)
            contentChanged(p)
            setSelection(pageId: p, ids: added.map(\.id))
            return added.first
        } ?? nil
    }

    /// Pixel size of an image asset.
    func imagePixelSize(_ assetId: String) -> Size? {
        guard let a = try? store.asset(assetId), let w = a.width, let h = a.height else { return nil }
        return Size(width: Double(w), height: Double(h))
    }

    /// Crops an image element to `crop` (image pixels); the frame keeps its scale (points per pixel) and its center.
    func cropImage(_ id: String, pageId: String, crop: Rect?) {
        guard var e = element(id, pageId: pageId), case .image(var img) = e.content,
              let px = imagePixelSize(img.assetId) else { return }
        let old = img.crop ?? Rect(x: 0, y: 0, w: px.width, h: px.height)
        let new = crop ?? Rect(x: 0, y: 0, w: px.width, h: px.height)
        guard new.w >= 1, new.h >= 1 else { return }
        let sx = img.frame.w / old.w, sy = img.frame.h / old.h
        let c = img.frame.center
        let w = new.w * sx, h = new.h * sy
        img.frame = Rect(x: c.x - w / 2, y: c.y - h / 2, w: w, h: h)
        let full = new.x == 0 && new.y == 0 && new.w == px.width && new.h == px.height
        img.crop = full ? nil : new
        e.content = .image(img)
        run("No se pudo recortar la imagen") {
            let stored = try log.updateElements([e], kind: .transform)
            replaceCached(stored, pageId: pageId)
            setSelection(pageId: pageId, ids: [id])
        }
    }

    /// Rotates the selection 90° clockwise about its center.
    func rotateSelection(degrees: Double = 90) {
        guard let s = selection else { return }
        transformSelection(Lasso.gestureTransform(pivot: s.bounds.center, degrees: degrees))
    }

    // MARK: Pages

    /// Adds a page after the current one (default paper: the current page's; one undo step) and returns its index.
    @discardableResult
    func addPage(after pageId: String? = nil, paper: PaperSpec? = nil) -> Int? {
        let after = pageId ?? currentPage?.id
        var spec = paper
        if spec == nil, let a = after, let pg = page(a) {
            // A PDF page's paper is blank white at the PDF's size: new pages take the notebook's default paper.
            spec = pg.background == .none ? pg.paper : notebook.defaultPaper
        }
        return run("No se pudo añadir la página") {
            let page = try log.addPage(at: after.map { .after($0) } ?? .end, paper: spec)
            try reloadPages()
            pagesChanged()
            let i = pageIndex(page.id) ?? pages.count - 1
            currentPageIndex = i
            canvas?.scroll(toPage: i, animated: true)
            return i
        } ?? nil
    }

    func duplicatePage(_ pageId: String) {
        run("No se pudo duplicar la página") {
            let page = try log.duplicatePage(pageId)
            try reloadPages()
            pagesChanged()
            if let i = pageIndex(page.id) { currentPageIndex = i }
        }
    }

    func deletePages(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        run("No se pudo eliminar la página") {
            try log.deletePages(ids)
            if let s = selection, ids.contains(s.pageId) { clearSelection() }
            try reloadPages()
            pagesChanged()
        }
    }

    /// Moves pages to just before / after another page (thumbnail drag), keeping their order.
    func movePages(_ ids: [String], to position: PagePosition) {
        guard !ids.isEmpty else { return }
        run("No se pudo mover la página") {
            try log.movePages(ids, to: position)
            try reloadPages()
            pagesChanged()
        }
    }

    /// Moves page `from` to index `to` (0-based, final position).
    /// Pages dropped in the thumbnails before `targetId` (nil = after the last page). Dragging one of several
    /// selected pages moves them all, in their order.
    func dropPages(_ ids: [String], before targetId: String?) {
        var moving = ids
        if ids.count == 1, selectedPageIds.contains(ids[0]) {
            moving = pages.map(\.id).filter { selectedPageIds.contains($0) }
        }
        let order = pages.map(\.id).filter { !moving.contains($0) }
        guard !moving.isEmpty, !order.isEmpty else { return }
        if let targetId {
            guard !moving.contains(targetId), let t = order.firstIndex(of: targetId) else { return }
            movePages(moving, to: t == 0 ? .start : .after(order[t - 1]))
        } else {
            movePages(moving, to: .after(order[order.count - 1]))
        }
        if let first = moving.first, let i = pageIndex(first) { currentPageIndex = i }
    }

    /// The thumbnails' filter: «Todas» or only «Marcadas» (bookmarked pages).
    var thumbnailsBookmarkedOnly = false

    /// The pages the thumbnails list (with their index in the notebook).
    var thumbnailPages: [(index: Int, page: Page)] {
        pages.enumerated().filter { !thumbnailsBookmarkedOnly || $0.element.bookmarked }.map { ($0.offset, $0.element) }
    }

    func movePage(from: Int, to: Int) {
        guard pages.indices.contains(from), from != to else { return }
        let id = pages[from].id
        var rest = pages.map(\.id)
        rest.remove(at: from)
        let clamped = min(max(to, 0), rest.count)
        let position: PagePosition = clamped == 0 ? .start : .after(rest[clamped - 1])
        movePages([id], to: position)
        if let i = pageIndex(id) { currentPageIndex = i }
    }

    func toggleBookmark(_ pageId: String) {
        guard let p = page(pageId) else { return }
        run { try log.setBookmarked(pageId, !p.bookmarked); try reloadPages() }
        pagesChanged()
    }

    /// «Cambiar papel» for this page, the pages selected in the sidebar, or all pages (content never moves).
    func setPaper(_ change: PaperChange, scope: PaperScope, pageId: String? = nil) {
        run("No se pudo cambiar el papel") {
            switch scope {
            case .all:
                try log.setPaperForAllPages(change)
                // New pages follow the change too.
                let paper = notebook.defaultPaper.with(template: change.template, color: change.color, size: change.size,
                                                       orientation: change.orientation, margin: change.margin)
                if paper != notebook.defaultPaper { notebook = try store.setDefaultPaper(notebook.id, paper: paper) }
            case .selected:
                let ids = pages.filter { selectedPageIds.contains($0.id) }.map(\.id)
                try log.setPaper(change, pageIds: ids.isEmpty ? [pageId ?? currentPage?.id].compactMap { $0 } : ids)
            case .page:
                guard let id = pageId ?? currentPage?.id else { return }
                try log.setPaper(change, pageIds: [id])
            }
            try reloadPages()
            pagesChanged()
            for p in pages { contentChanged(p.id) }
        }
    }

    /// «Insertar PDF» from a file (panel, Files, drag & drop): after the current page or at the end (docs/SPEC.md
    /// "PDF"). A file that cannot be read says so in the error banner instead of doing nothing.
    func insertPDF(fileURL url: URL, atEnd: Bool) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            message = Self.unreadableFile(url)
            return
        }
        insertPDF(data: data, atEnd: atEnd)
    }

    /// «No se pudo leer «nombre.pdf»» (error banner) for a file that cannot be opened.
    static func unreadableFile(_ url: URL) -> UserMessage {
        UserMessage(kind: .error, text: "No se pudo leer «\(url.lastPathComponent)»",
                    hint: "El archivo no existe, no se puede abrir o no hay permiso para leerlo.")
    }

    /// Where «Insertar PDF» puts the pages (Android's choice too: «Después de esta página» / «Al final»).
    enum PDFInsertion: CaseIterable {
        case afterCurrentPage, atEnd

        var title: String { self == .atEnd ? "Al final…" : "Después de esta página…" }
    }

    /// Inserts the pages of a PDF after the current page (or at the end). One undo step.
    func insertPDF(data: Data, atEnd: Bool) {
        let position: PagePosition = atEnd ? .end : (currentPage.map { .after($0.id) } ?? .end)
        run("No se pudo insertar el PDF") {
            let (inserted, _) = try log.perform(.addPage) { try store.insertPDFPages(data, notebookId: notebook.id, at: position) }
            try reloadPages()
            pagesChanged()
            if let first = inserted.first, let i = pageIndex(first.id) {
                currentPageIndex = i
                canvas?.scroll(toPage: i, animated: true)
            }
        }
    }

    // MARK: Notebook

    func rename(_ title: String) {
        run("No se pudo renombrar") { notebook = try store.renameNotebook(notebook.id, title: title) }
    }

    /// «Cambiar portada» applied from the editor (the «Portada» thumbnail): cover, and the title shown on it.
    func setCover(_ cover: CoverSpec, title: String) {
        run("No se pudo cambiar la portada") {
            notebook = try store.setCover(notebook.id, cover: cover)
            if title != notebook.title { notebook = try store.renameNotebook(notebook.id, title: title) }
        }
    }

    // MARK: Export

    /// PDF of the notebook, or of some pages (vector ink, selectable text, PDF backgrounds as vectors).
    func exportPDF(pageIds: [String]? = nil) throws -> Data {
        commitTextIfNeeded()
        return try PDFExporter.export(store: store, notebookId: notebook.id, pageIds: pageIds, textDrawer: CoreTextBoxDrawer())
    }

    /// Writes the notebook's `.libreta` to `url`, streamed (`exportNotebook(_:to:)`).
    func exportLibreta(to url: URL) throws {
        commitTextIfNeeded()
        try store.exportNotebook(notebook.id, to: url)
    }

    func exportPageImage(_ pageId: String, format: PageImageFormat, scale: Double = 2) throws -> Data {
        commitTextIfNeeded()
        return try PageImageExporter.export(store: store, pageId: pageId, format: format, scale: scale, textDrawer: CoreTextBoxDrawer())
    }

    /// Search inside this notebook (titles excluded): hits with page numbers.
    func search(_ query: String) -> [SearchHit] {
        ((try? store.search(query, limit: 200)) ?? []).filter { $0.notebookId == notebook.id && $0.pageId != nil }
    }

    func goToPage(_ index: Int, animated: Bool = true) {
        guard pages.indices.contains(index) else { return }
        currentPageIndex = index
        canvas?.scroll(toPage: index, animated: animated)
    }

    // MARK: External changes

    /// Reloads when another process (the CLI) changed the library. Returns true when something was reloaded.
    /// `force` reloads after writes on this connection that data_version does not see (personal sync).
    @discardableResult
    func reloadIfChangedExternally(force: Bool = false) -> Bool {
        guard textSession == nil, !gestureActive, let v = try? store.dataVersion(), force || v != lastDataVersion else { return false }
        lastDataVersion = v
        guard let nb = try? store.notebook(notebook.id), nb.deletedAt == nil else { return false }
        notebook = nb
        let before = pages
        try? reloadPages()
        if before.map(\.id) != pages.map(\.id) || before.map(\.paper) != pages.map(\.paper) { pagesChanged() }
        for id in Array(elementCache.keys) { reloadElements(id) }
        if let s = selection { setSelection(pageId: s.pageId, ids: s.ids) }
        refreshUndoState()
        return true
    }

    /// Commits pending text and records the page being read (window closing, back to the library).
    func close() {
        commitTextIfNeeded()
        openedMarkTask?.cancel()
        try? store.markOpened(notebook.id, pageId: currentPage?.id)
    }
}
