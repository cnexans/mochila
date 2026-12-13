import Foundation
import LecturasCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// The sheet tools (docs/SPEC.md «Notes» Sheet tools; LibretaCore ink). `hand` is the calco's Mano (moves the sheet).
enum SheetTool: String, CaseIterable, Identifiable {
    case hand, ballpoint, pencil, highlighter, eraser, lasso, text
    var id: String { rawValue }

    var label: String {
        switch self {
        case .hand: return "Mano"
        case .ballpoint: return "Bolígrafo"
        case .pencil: return "Lápiz"
        case .highlighter: return "Resaltador"
        case .eraser: return "Goma"
        case .lasso: return "Lazo"
        case .text: return "Texto"
        }
    }

    var symbol: String {
        switch self {
        case .hand: return "hand.raised"
        case .ballpoint: return "pencil.tip"
        case .pencil: return "pencil"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .lasso: return "lasso"
        case .text: return "textformat"
        }
    }

    var ink: InkTool? {
        switch self {
        case .ballpoint: return .ballpoint
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        default: return nil
        }
    }
}

/// The book's notes (docs/SPEC.md «Notes», D34–D38): which sheet is current (or a ghost), Panel or Calco, the sheet
/// tool, and the writes through LibretaCore's operation log (`scope: .elementsOnly`).
@MainActor
final class NotesModel: ObservableObject {
    enum Mode: String { case panel, calco }

    static let inkColors: [(name: String, hex: String)] = [
        ("Negro", "#1C1C1E"), ("Azul tinta", "#1F2A44"), ("Azul", "#2B59C3"), ("Rojo", "#C8352E"), ("Verde", "#2E7D4F"), ("Amarillo", "#F4C842"),
    ]

    let library: Library
    let book: Book
    weak var reader: ReaderModel?
    private let defaults = AppDefaults.store
    private var log: OperationLog?

    @Published var visible = false
    @Published var expanded = false
    @Published var portraitSideBySide = false {
        didSet { defaults.set(portraitSideBySide, forKey: "notes.portraitSideBySide") }
    }

    static func supportsPortraitSplit(_ size: CGSize) -> Bool {
        size.width >= 700 && size.height > size.width
    }
    @Published var mode: Mode { didSet { if mode != .panel { expanded = false }; defaults.set(mode.rawValue, forKey: "notes.mode") } }
    @Published private(set) var current: Sheet?
    /// The ghost's reference (nil current): a sheet is created on the first stroke or text box (D34).
    @Published private(set) var ghost: SheetReference?
    private var ghostLetter = false
    @Published private(set) var ghostPaper: PaperSpec?
    @Published private(set) var sheets: [Sheet] = []
    @Published private(set) var elements: [Element] = []
    @Published private(set) var displayList: DisplayList?
    @Published private(set) var caption = ""
    @Published private(set) var revision = 0
    @Published var tool: SheetTool {
        didSet {
            if tool != .hand { defaults.set(tool.rawValue, forKey: "notes.tool") }
            if oldValue != tool { previousTool = oldValue }
            if tool != .lasso { clearSelection() }
        }
    }
    /// The Lazo's selection on the current sheet (element ids in z order) and its bounds (sheet points).
    @Published private(set) var selection: [String] = []
    @Published private(set) var selectionBounds: CGRect?
    /// The sheet tool before the current one (Pencil double tap / squeeze on the sheet or the calco row, D33, D35).
    @Published private(set) var previousTool: SheetTool = .eraser
    @Published var color: String { didSet { defaults.set(color, forKey: "notes.color") } }
    @Published var calcoOpacity: Double { didSet { defaults.set(calcoOpacity, forKey: "notes.opacity") } }
    @Published var calcoHidden = false
    /// A stroke is being drawn on the sheet: the calco chip fades so it never hides the page's running head while
    /// writing (review round 3).
    @Published var inking = false
    /// Which tool set the pen last touched (D33): ⌘Z and the Pencil's double tap act on it.
    enum InputTarget { case book, sheet }
    @Published var lastInput: InputTarget = .book
    /// The calco is over the page: the tool row is the calco row (D35).
    var calcoActive: Bool { visible && mode == .calco }
    @Published var message: String?
    private var panelFraction: Double { didSet { defaults.set(panelFraction, forKey: "notes.panel") } }
    /// The panel's share of the height when it is below the page (iPad portrait, compact widths): 35–70 %.
    private var panelHeightFraction: Double { didSet { defaults.set(panelHeightFraction, forKey: "notes.panelBelow") } }

    init(library: Library, book: Book) {
        self.library = library
        self.book = book
        let d = AppDefaults.store
        mode = Mode(rawValue: d.string(forKey: "notes.mode") ?? "") ?? .panel
        let t = SheetTool(rawValue: d.string(forKey: "notes.tool") ?? "") ?? .ballpoint
        tool = t == .hand ? .ballpoint : t
        color = d.string(forKey: "notes.color") ?? "#1F2A44"
        calcoOpacity = d.object(forKey: "notes.opacity") as? Double ?? 0.62
        portraitSideBySide = d.bool(forKey: "notes.portraitSideBySide")
        panelFraction = d.object(forKey: "notes.panel") as? Double ?? 0.4
        panelHeightFraction = d.object(forKey: "notes.panelBelow") as? Double ?? 0.5
    }

    // MARK: Panel size

    func panelWidth(total: CGFloat) -> CGFloat {
        min(max(total * panelFraction, 320), total * 0.6)
    }

    func setPanelWidth(_ w: CGFloat, total: CGFloat) {
        panelFraction = Double(min(max(w, 320), total * 0.6) / max(total, 1))
        objectWillChange.send()
    }

    func panelHeight(total: CGFloat) -> CGFloat {
        (total * CGFloat(min(max(panelHeightFraction, 0.35), 0.7))).rounded()
    }

    func setPanelHeight(_ h: CGFloat, total: CGFloat) {
        panelHeightFraction = Double(min(max(h / max(total, 1), 0.35), 0.7))
        objectWillChange.send()
    }

    // MARK: Which sheet

    /// The reference of the current page (spreads: the focused page; EPUB: the current chapter).
    var currentReference: SheetReference? {
        guard let reader else { return nil }
        if let epub = reader.epub {
            // settled() already resolved this locator against the open book's outline.
            // Reopening the EPUB here would parse every navigation target on each view update.
            guard case .epub(let spine, _, _, let progression)? = epub.locator,
                  let title = epub.chapterTitle, !title.isEmpty else { return nil }
            return .epub(spine: spine, chapter: title, progression: progression)
        }
        return .pdf(page: reader.focusedPageInView, pageLabels: book.pageLabels)
    }

    var calcoPage: Int? { reader?.focusedPageInView }

    func toggle() {
        if visible { hide() } else { show() }
    }

    func show() {
        refresh()
        let ref = currentReference
        if let s = try? NotesNotebook.currentSheet(library, bookId: book.id, reference: ref) { select(s) } else { makeGhost(ref) }
        calcoHidden = false
        visible = true
    }

    func hide() {
        expanded = false
        leave()
        visible = false
    }

    /// Leaving the current sheet: a real sheet without elements is discarded (D34).
    func leave() {
        if let c = current { _ = try? NotesNotebook.discardIfEmpty(library, pageId: c.pageId) }
        current = nil
    }

    func select(_ s: Sheet) {
        if let c = current, c.pageId != s.pageId { _ = try? NotesNotebook.discardIfEmpty(library, pageId: c.pageId) }
        if current?.pageId != s.pageId { clearSelection() }
        current = s
        ghost = nil
        ghostPaper = nil
        openLog()
        reloadElements()
        refresh()
    }

    func makeGhost(_ ref: SheetReference?) {
        leave()
        clearSelection()
        ghost = ref
        ghostLetter = mode == .panel
        ghostPaper = try? NotesNotebook.paperSpec(library, book: book, reference: ref,
                                                 paper: mode == .calco ? .liso : .rayado, letter: ghostLetter)
        elements = []
        displayList = nil
        revision += 1
    }

    /// «+ Hoja en p. 132» / «Nueva hoja»: a ghost at the current page.
    func newSheet() { makeGhost(currentReference) }

    /// The reader's page changed: in the calco, the sheet follows the page (D35).
    func readerPageChanged() {
        guard visible, mode == .calco else { return }
        let ref = currentReference
        if let c = current, c.ref == ref?.json { return }
        if ghost != nil, ghost?.json == ref?.json { return }
        var candidate: Sheet?
        if let p = ref?.pdfPage {
            candidate = (try? NotesNotebook.sheets(library, bookId: book.id, page: p))?.max {
                NotesNotebook.lastEdited(library, pageId: $0.pageId) < NotesNotebook.lastEdited(library, pageId: $1.pageId)
            }
        } else {
            candidate = try? NotesNotebook.currentSheet(library, bookId: book.id, reference: ref)
            if candidate?.ref != ref?.json { candidate = nil }
        }
        if let candidate { select(candidate) } else { makeGhost(ref) }
    }

    func refresh() {
        sheets = (try? library.sheets(bookId: book.id)) ?? []
        caption = Self.caption((try? NotesNotebook.sendCaption(library, bookId: book.id)) ?? "", sheets: sheets.count)
    }

    /// The send caption; with no sheet yet it says so instead of «Todo enviado» (review round 3).
    static func caption(_ core: String, sheets: Int) -> String {
        guard sheets == 0 else { return core }
        return core.replacingOccurrences(of: "Todo enviado", with: "Sin hojas todavía")
    }

    private func openLog() {
        guard log == nil else { return }
        log = try? NotesNotebook.operationLog(library, bookId: book.id, sessionId: Self.sessionId)
    }

    #if os(macOS)
    static let sessionId = "lecturas-mac"
    #else
    static let sessionId = "lecturas-ipad"
    #endif

    func reloadElements() {
        guard let c = current, let store = try? library.notesStore() else {
            elements = []; displayList = nil; clearSelection(); revision += 1; return
        }
        elements = (try? store.elements(pageId: c.pageId)) ?? []
        displayList = try? PageRenderer.displayList(store: store, pageId: c.pageId, options: renderOptions())
        // The selection keeps the ids still on the sheet (an undo may have removed them).
        if !selection.isEmpty { setSelection(selection) }
        revision += 1
    }

    private func renderOptions(excluding ids: Set<String> = []) -> RenderOptions {
        RenderOptions(includePaper: mode == .panel, includeBackground: mode == .panel, excludedElementIds: ids)
    }

    /// The paper of a ghost (no sheet yet) in the panel, so a new sheet shows its lines before the first stroke.
    var ghostDisplayList: DisplayList? {
        guard current == nil, mode == .panel, let g = ghostPaper else { return nil }
        return DisplayList(size: g.pageSize, background: PaperPalette.colors(for: g.color).paper,
                           layers: [.paper: PaperGeometry.items(for: g)])
    }

    /// Paper size of what is shown (sheet or ghost).
    var paperSize: CGSize {
        if let d = displayList { return CGSize(width: d.size.width, height: d.size.height) }
        if let g = ghostPaper { return CGSize(width: g.width, height: g.height) }
        if let c = current, let p = try? library.notesStore().page(c.pageId) { return CGSize(width: p.paper.width, height: p.paper.height) }
        return CGSize(width: 595, height: 842)
    }

    /// The reference chip label («p. 132 · ir»).
    var referenceLabel: String? {
        if let c = current { return c.refLabel.isEmpty ? nil : c.refLabel }
        return ghost?.label
    }

    func goToReference() {
        expanded = false
        guard let reader else { return }
        let json = current?.ref ?? ghost?.json
        guard let json else { return }
        if json["kind"]?.stringValue == "pdf", let p = json["page"]?.intValue { reader.jump(to: p) } else if
            json["kind"]?.stringValue == "epub", let s = json["spine"]?.intValue {
            reader.epub?.load(spine: s, target: .page(0))
        }
    }

    // MARK: Writes

    /// The ghost becomes a real sheet (first stroke / text box).
    private func ensureSheet() throws -> Sheet {
        if let c = current { return c }
        let s = try NotesNotebook.createSheet(library, bookId: book.id, reference: ghost, paper: mode == .calco ? .liso : .rayado, letter: ghostLetter)
        current = s
        ghost = nil
        ghostPaper = nil
        openLog()
        return s
    }

    private func write(_ body: (OperationLog, String) throws -> Void) {
        lastInput = .sheet
        do {
            let s = try ensureSheet()
            guard let log else { throw LibretaError(.io, "No se pudo abrir el cuaderno de notas") }
            try body(log, s.pageId)
            try NotesNotebook.sheetDidChange(library, pageId: s.pageId)
            reloadElements()
            refresh()
        } catch {
            message = UserFacing.message(error)
        }
    }

    var inkWidth: Double {
        switch tool {
        case .pencil: return 1.6
        case .highlighter: return 14
        default: return 1.8
        }
    }

    /// The stored style of the active ink tool (nil for Mano, Goma, Texto).
    var strokeStyle: LibretaCore.StrokeStyle? {
        guard let ink = tool.ink else { return nil }
        let hex = tool == .highlighter && color == "#1F2A44" ? "#F4C842" : color
        return StrokeStyle(tool: ink, color: InkGeometry.storedColor(RGBAColor(hex: hex) ?? RGBAColor(hex: "#1F2A44")!, for: ink),
                           width: inkWidth)
    }

    /// Keep the original sticky at its anchor. The copy is a single undoable edit.
    func copyToSheet(_ note: StickyNote, text: String) {
        var ref = currentReference
        if let page = note.anchor["page"]?.intValue { ref = .pdf(page: page, pageLabels: book.pageLabels) }
        var contents: [ElementContent] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, ($1.count + 44) / 45) }
        let textHeight = text.isEmpty ? 0.0 : Double(lines) * 24 + 16
        guard textHeight <= 650 else {
            reader?.message = "El texto es demasiado largo para una hoja. La nota se conserva."
            return
        }
        if !text.isEmpty {
            contents.append(.text(TextData(frame: Rect(x: 36, y: 30, w: 540, h: textHeight),
                                           markdown: text, mode: .plain, font: .system, size: 16, color: "#1C1C1E")))
        }
        do {
            let k = min(2, (720 - textHeight) / Double(StickyLayout.canvasHeight(note)))
            for stroke in note.strokes {
                let points = try StrokeBlob.decode(stroke.stroke).points.map { point in
                    var p = point
                    p.x = 36 + p.x * k
                    p.y = 42 + textHeight + p.y * k
                    return p
                }
                contents.append(try .stroke(Annotations.stickyInkStyle(), points: points))
            }
            let sheet = try NotesNotebook.createSheet(library, bookId: book.id, reference: ref, paper: .rayado, letter: true)
            mode = .panel
            select(sheet)
            visible = true
            expanded = true
            reader?.closeSticky()
            if !contents.isEmpty {
                write { log, page in _ = try log.addElements(contents, pageId: page) }
            }
        } catch { reader?.message = UserFacing.message(error) }
    }

    func addStroke(_ points: [StrokePoint]) {
        guard let style = strokeStyle, !points.isEmpty else { return }
        write { log, pageId in _ = try log.addElements([try ElementContent.stroke(style, points: points)], pageId: pageId) }
    }

    /// Pencil «herramienta anterior» on the sheet. Outside the calco, Mano is not a sheet tool.
    func switchToPreviousTool() {
        var p = previousTool
        if p == .hand && !calcoActive { p = tool == .eraser ? .ballpoint : .eraser }
        if p == tool { p = tool == .eraser ? .ballpoint : .eraser }
        tool = p
    }

    /// Pencil «cambiar a goma» on the sheet: Goma ↔ the tool before it.
    func toggleEraser() {
        if tool == .eraser { switchToPreviousTool() } else { tool = .eraser }
    }

    func erase(_ path: [Point]) {
        guard let c = current, !elements.isEmpty else { return }
        do {
            let r = try Eraser.erase(path: path, radius: 8, mode: .stroke, elements: elements)
            guard !r.isEmpty, let log else { return }
            _ = try Eraser.apply(r, log: log, pageId: c.pageId)
            try NotesNotebook.sheetDidChange(library, pageId: c.pageId)
            reloadElements()
            refresh()
        } catch { message = UserFacing.message(error) }
    }

    func addText(_ text: String, at p: CGPoint) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let w = max(80, min(320, paperSize.width - p.x - 12))
        let data = TextData(frame: Rect(x: p.x, y: p.y, w: w, h: 40), markdown: t, mode: .plain, font: .system, size: 16,
                            color: color)
        write { log, pageId in _ = try log.addElements([.text(data)], pageId: pageId) }
    }

    var canUndo: Bool { log?.canUndo ?? false }
    var canRedo: Bool { log?.canRedo ?? false }

    // MARK: Lazo (docs/SPEC.md «Notes» Sheet tools: move, scale, Color, Copiar, Duplicar, Eliminar; LibretaCore's lasso)

    var selectedElements: [Element] {
        let ids = Set(selection)
        return elements.filter { ids.contains($0.id) }
    }

    private func setSelection(_ ids: [String]) {
        let set = Set(ids)
        let els = elements.filter { set.contains($0.id) }
        if let b = Lasso.selectionBounds(els) {
            selection = els.map(\.id)
            selectionBounds = CGRect(x: b.minX, y: b.minY, width: b.maxX - b.minX, height: b.maxY - b.minY)
        } else {
            selection = []
            selectionBounds = nil
        }
    }

    func clearSelection() {
        guard !selection.isEmpty || selectionBounds != nil else { return }
        selection = []
        selectionBounds = nil
    }

    /// A closed lasso polygon (sheet points) selects the strokes and text boxes it surrounds.
    func select(polygon: [CGPoint]) {
        let ids = (try? Lasso.select(polygon: polygon.map { Point(Double($0.x), Double($0.y)) }, elements: elements)) ?? []
        setSelection(ids)
    }

    /// What a selection drag draws: the sheet without the selection, and the selection's own items.
    func selectionPreview() -> (base: DisplayList?, items: [DisplayItem]) {
        guard let c = current, let store = try? library.notesStore() else { return (displayList, []) }
        let base = try? PageRenderer.displayList(store: store, pageId: c.pageId, options: renderOptions(excluding: Set(selection)))
        return (base, selectedElements.flatMap { PageRenderer.items(for: $0).items })
    }

    /// The selection's edits: one undo step each, through the notes log; the selection follows the elements.
    private func editSelection(_ body: (OperationLog, String) throws -> [String]) {
        guard let c = current, !selection.isEmpty, let log else { return }
        lastInput = .sheet
        do {
            let ids = try body(log, c.pageId)
            try NotesNotebook.sheetDidChange(library, pageId: c.pageId)
            reloadElements()
            setSelection(ids)
            refresh()
        } catch { message = UserFacing.message(error) }
    }

    /// Moves / scales the selection (sheet points; `scaleWidths`: strokes get thicker with the scale, like Libreta).
    func transformSelection(_ t: LibretaCore.AffineTransform) {
        guard t != .identity else { return }
        let els = selectedElements
        editSelection { log, _ in
            let moved = try Lasso.transform(els, by: t)
            return try log.updateElements(moved, kind: .transform).map(\.id)
        }
    }

    func moveSelection(by d: CGSize) {
        transformSelection(.translation(Double(d.width), Double(d.height)))
    }

    /// Scales about the selection's top-left corner (the handle is at the bottom-right).
    func scaleSelection(_ k: CGFloat) {
        guard let b = selectionBounds, k > 0, abs(k - 1) > 0.001 else { return }
        let k = Double(k), x = Double(b.minX), y = Double(b.minY)
        transformSelection(LibretaCore.AffineTransform(a: k, b: 0, c: 0, d: k, tx: x - k * x, ty: y - k * y))
    }

    func recolorSelection(_ hex: String) {
        let els = selectedElements
        editSelection { log, _ in try log.updateElements(Lasso.recolor(els, color: hex), kind: .recolor).map(\.id) }
    }

    func duplicateSelection() {
        let els = selectedElements
        editSelection { log, pageId in try log.addElements(try Lasso.duplicate(els, dx: 16, dy: 16), pageId: pageId).map(\.id) }
    }

    func deleteSelection() {
        let ids = selection
        editSelection { log, _ in try log.removeElements(ids); return [] }
    }

    /// «Copiar»: the selection on the pasteboard in Libreta's element format (`dev.libreta.elements`), so it pastes
    /// in another sheet here or in a Libreta notebook.
    func copySelection() {
        let els = selectedElements
        guard !els.isEmpty else { return }
        NotesPasteboard.write(Lasso.pasteboardData(els))
    }

    var canPaste: Bool { NotesPasteboard.hasElements }

    /// «Pegar» on the current sheet (or the ghost, which becomes a sheet): same positions, shifted 16 pt when they
    /// would land on identical elements; selects what was pasted (Lazo).
    func paste() {
        guard let data = NotesPasteboard.read() else { return }
        do {
            var contents = try Lasso.contents(fromPasteboard: data)
            guard !contents.isEmpty else { return }
            let existing = Set(elements.map(\.content))
            if contents.contains(where: { existing.contains($0) }) {
                let temp = try contents.enumerated().map { i, c in
                    Element(id: "tmp\(i)", pageId: "", zKey: "a0", content: c, bounds: try c.bounds(), createdAt: 0, updatedAt: 0)
                }
                contents = try Lasso.transform(temp, by: .translation(16, 16)).map(\.content)
            }
            var added: [String] = []
            write { log, pageId in added = try log.addElements(contents, pageId: pageId).map(\.id) }
            tool = .lasso
            setSelection(added)
        } catch { message = UserFacing.message(error) }
    }

    func undo() {
        guard let log else { return }
        do { _ = try log.undo() } catch { message = UserFacing.message(error) }
        if let c = current { try? NotesNotebook.sheetDidChange(library, pageId: c.pageId) }
        reloadElements(); refresh()
    }

    func redo() {
        guard let log else { return }
        do { _ = try log.redo() } catch { message = UserFacing.message(error) }
        if let c = current { try? NotesNotebook.sheetDidChange(library, pageId: c.pageId) }
        reloadElements(); refresh()
    }

    func setPaper(_ p: NotesNotebook.Paper) {
        guard let c = current else { return }
        do { try NotesNotebook.setPaper(library, pageId: c.pageId, paper: p); reloadElements() } catch { message = UserFacing.message(error) }
    }

    func moveCalco(by d: CGSize) {
        guard let c = current else { return }
        if let s = try? NotesNotebook.setCalcoOffset(library, pageId: c.pageId, dx: c.calcoDX + d.width, dy: c.calcoDY + d.height) {
            current = s
        }
    }

    func alignCalco() {
        guard let c = current else { return }
        if let s = try? NotesNotebook.setCalcoOffset(library, pageId: c.pageId, dx: 0, dy: 0) { current = s }
    }

    func delete(_ s: Sheet) {
        do {
            try NotesNotebook.deleteSheet(library, pageId: s.pageId)
            if current?.pageId == s.pageId { current = nil; makeGhost(currentReference) }
            refresh()
            reader?.app.libraryModel.show(.init(text: "Hoja borrada", actionTitle: "Deshacer", action: { [weak self] in
                guard let self else { return }
                try? NotesNotebook.restoreSheet(self.library, pageId: s.pageId)
                self.refresh()
            }, seconds: 8))
        } catch { message = UserFacing.message(error) }
    }

    func send(_ scope: LibretaPackage.Scope) {
        guard let reader else { return }
        if let c = current { _ = c }
        Task { await LibretaActions.send(app: reader.app, book: book, scope: scope) }
    }

    var calcoHint: String {
        #if os(macOS)
        tool == .hand ? "Mano: arrastrá para mover la hoja · las flechas y el trackpad pasan páginas"
            : "Calco: el mouse escribe en la hoja · las flechas y el trackpad pasan páginas"
        #else
        tool == .hand ? "Mano: el Pencil mueve la hoja y abre notas, nunca raya · el dedo pasa páginas"
            : "Calco: el Pencil escribe en la hoja · el dedo pasa páginas"
        #endif
    }

    /// The calco's hint when the tool row is short of room.
    var calcoShortHint: String {
        #if os(macOS)
        tool == .hand ? "Arrastrá para mover la hoja" : "El mouse escribe en la hoja"
        #else
        tool == .hand ? "El Pencil mueve la hoja" : "El Pencil escribe"
        #endif
    }

    func sendState(_ s: Sheet) -> SheetSendState { NotesNotebook.sendState(library, pageId: s.pageId) }
}

/// The pasteboard of the Lazo's «Copiar» / «Pegar» (LibretaCore's `dev.libreta.elements` payload).
enum NotesPasteboard {
    /// Logic tests use a private in-memory pasteboard (never the user's clipboard).
    nonisolated(unsafe) static var inMemory: Data??

    static func write(_ data: Data) {
        if inMemory != nil { inMemory = .some(data); return }
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: NSPasteboard.PasteboardType(Lasso.pasteboardType))
        #else
        UIPasteboard.general.setData(data, forPasteboardType: Lasso.pasteboardType)
        #endif
    }

    static func read() -> Data? {
        if let m = inMemory { return m }
        #if os(macOS)
        return NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(Lasso.pasteboardType))
        #else
        return UIPasteboard.general.data(forPasteboardType: Lasso.pasteboardType)
        #endif
    }

    static var hasElements: Bool {
        if let m = inMemory { return m != nil }
        #if os(macOS)
        return NSPasteboard.general.types?.contains(NSPasteboard.PasteboardType(Lasso.pasteboardType)) ?? false
        #else
        return UIPasteboard.general.contains(pasteboardTypes: [Lasso.pasteboardType])
        #endif
    }
}
