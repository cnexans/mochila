import CoreGraphics
import Foundation
import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// The book tools (docs/SPEC.md «Tools»).
enum ReaderTool: String, CaseIterable, Identifiable {
    case hand, highlight, marker, sticky
    var id: String { rawValue }

    var label: String {
        switch self {
        case .hand: return "Mano"
        case .highlight: return "Resaltar texto"
        case .marker: return "Marcador libre"
        case .sticky: return "Nota adhesiva"
        }
    }

    var symbol: String {
        switch self {
        case .hand: return "hand.raised"
        case .highlight: return "highlighter"
        case .marker: return "scribble.variable"
        case .sticky: return "note.text"
        }
    }

    var hint: String {
        switch self {
        case .hand:
            #if os(macOS)
            return "Mano: el mouse y el trackpad pasan páginas y abren notas, nunca rayan"
            #else
            return "Mano: el Pencil pasa páginas y abre notas, nunca raya"
            #endif
        case .highlight: return "Arrastrá sobre el texto para resaltarlo"
        case .marker: return "Marcador libre: trazos translúcidos sobre la página"
        case .sticky:
            #if os(macOS)
            return "Hacé clic en la página para pegar una nota"
            #else
            return "Tocá la página para pegar una nota"
            #endif
        }
    }

    /// The hint when the tool row is short of room (iPad portrait, narrow windows).
    var shortHint: String {
        switch self {
        case .hand:
            #if os(macOS)
            return "Pasa páginas, nunca raya"
            #else
            return "El Pencil pasa páginas"
            #endif
        case .highlight: return "Arrastrá sobre el texto"
        case .marker: return "Trazos translúcidos"
        case .sticky:
            #if os(macOS)
            return "Clic para pegar una nota"
            #else
            return "Tocá para pegar una nota"
            #endif
        }
    }
}

enum ReaderPanelTab: String, CaseIterable, Identifiable {
    case indice, marcadores, resaltados, notas
    var id: String { rawValue }
}

/// What the overlay draws for one PDF page: precomputed in page space (points, y down).
struct PageAnnotations {
    var highlights: [Highlight] = []
    var markers: [MarkerStroke] = []
    var stickies: [StickyNote] = []
    var bookmarked = false
}

/// The open book (docs/SPEC.md «Reader»): position, mode, zoom, the active tool, the book's annotations by page, the
/// in-book search, progress saving (D21) and undo (N1). The platform canvas (Mac `PDFReaderView`) renders from it.
@MainActor
final class ReaderModel: ObservableObject {
    unowned let app: AppModel
    let library: Library
    let bookId: String
    @Published private(set) var book: Book
    let pdf: PDFBook?
    let epub: EPUBReaderModel?
    let outline: [OutlineEntry]
    let flatOutline: [OutlineEntry]
    private let session: AnnotationSession
    let notes: NotesModel
    private let defaults = AppDefaults.store

    // Position.
    @Published private(set) var page: Int = 1
    /// The page the user last touched in a spread (notes reference, bookmarks).
    @Published var focusedPage: Int = 1
    @Published var spreadActive = false
    @Published var continuous: Bool { didSet { defaults.set(continuous, forKey: "reader.continuous") } }
    @Published var twoPages: Bool { didSet { defaults.set(twoPages, forKey: "reader.twoPages") } }
    @Published var darkPages: Bool { didSet { defaults.set(darkPages, forKey: "reader.darkPages") } }
    /// 1 = fit; 1…8.
    @Published var zoom: CGFloat = 1
    /// Where the next zoom change is centred, in the page area's coordinates (pinch centre, double-click point); nil =
    /// the area's centre (⌘+ / ⌘−). The page area reads and clears it.
    var zoomAnchor: CGPoint?
    /// Animation direction of the last page change (−1, 0, 1) for the slide.
    private(set) var lastTurn = 0
    /// A jump the canvas should perform (continuous: scroll to the page; with an optional y fraction / hit).
    @Published private(set) var jumpRequest: (page: Int, y: Double?, token: Int)?
    @Published private(set) var jumpToken = 0
    var lastTurnDirection: Int { lastTurn }

    // Chrome.
    @Published var chromeHidden = false
    /// Opening the side panel brings the chrome back: with the bars hidden its tabs would sit under the window's
    /// traffic lights (Mac) or the status bar (iPad).
    @Published var panelVisible = false { didSet { if panelVisible && chromeHidden { chromeHidden = false } } }
    @Published var panelTab: ReaderPanelTab = .indice
    @Published var showGoTo = false
    @Published var showSearch = false
    @Published var showTextSettings = false
    /// «‹ Volver a p. 132» (D21).
    @Published private(set) var backTarget: Int?
    private var turnsSinceJump = 0
    private var savePending = false
    private var jumpedAt: Date?

    // Tools.
    @Published var tool: ReaderTool = .hand {
        didSet {
            if tool != .hand { defaults.set(tool.rawValue, forKey: "reader.lastTool") }
            if oldValue != tool { previousTool = oldValue }
        }
    }
    /// The tool before the current one (Pencil double tap / squeeze, D19): at opening, the last non-Mano tool.
    @Published private(set) var previousTool: ReaderTool = .highlight
    /// The Pencil asked for the active tool's colors (`showColorPalette`).
    @Published var showPalette = false
    @Published var highlightColor: AnnotationColor { didSet { defaults.set(highlightColor.rawValue, forKey: "reader.highlightColor") } }
    @Published var markerColor: AnnotationColor { didSet { defaults.set(markerColor.rawValue, forKey: "reader.markerColor") } }
    @Published var markerWidth: Double { didSet { defaults.set(markerWidth, forKey: "reader.markerWidth") } }
    @Published var markerEraser = false
    @Published var stickyColor: AnnotationColor { didSet { defaults.set(stickyColor.rawValue, forKey: "reader.stickyColor") } }
    /// Space held: temporary Mano.
    @Published var temporaryHand = false
    var effectiveTool: ReaderTool { temporaryHand ? .hand : tool }

    // Annotations.
    @Published private(set) var highlights: [Highlight] = []
    @Published private(set) var markers: [MarkerStroke] = []
    @Published private(set) var stickies: [StickyNote] = []
    @Published private(set) var bookmarks: [Bookmark] = []
    /// Bumped whenever annotations change (the canvas redraws overlays).
    @Published private(set) var annotationRevision = 0
    private var byPage: [Int: PageAnnotations] = [:]
    @Published var openSticky: String? {
        didSet {
            guard openSticky != oldValue else { return }
            stickyTyping = false
            stickyExpanded = false
            commitStickyDraft()
        }
    }
    /// What is typed in the open note, not yet saved (saved when the field loses focus, on «Listo», and whenever the
    /// note closes — also by a tap outside the card — so closing never loses it).
    var stickyDraft: (id: String, text: String)?
    /// The open note shows its keyboard field. Kept here, not in the card: the card can be rebuilt while the software
    /// keyboard comes up (the page area shrinks), and it must stay in typing mode (review round 2).
    @Published var stickyTyping = false
    @Published var stickyExpanded = false
    @Published var highlightMenu: String?
    @Published var message: String?

    // Search in the book.
    @Published var searchQuery = ""
    @Published private(set) var hits: [InBookHit] = []
    @Published private(set) var currentHit: Int?
    @Published private(set) var searching = false
    @Published private(set) var searchProgress: String?
    private var searchToken = 0
    private let searchQueue = DispatchQueue(label: "dev.lecturas.inbook", qos: .userInitiated)

    private var saveWork: DispatchWorkItem?
    private var finishTimer: Timer?
    private var openedAt = Date()

    /// `preparedEPUB`: the book already opened (and its outline and letter counts read) off the main thread.
    init(app: AppModel, book: Book, at locator: Locator?, search: String?, preparedEPUB: EPUBBook? = nil) throws {
        self.app = app
        library = app.library
        bookId = book.id
        self.book = book
        let d = AppDefaults.store
        continuous = d.bool(forKey: "reader.continuous")
        twoPages = d.object(forKey: "reader.twoPages") as? Bool ?? true
        darkPages = d.object(forKey: "reader.darkPages") as? Bool ?? d.bool(forKey: "settings.darkPages")
        highlightColor = AnnotationColor(rawValue: d.string(forKey: "reader.highlightColor") ?? "") ?? .yellow
        markerColor = AnnotationColor(rawValue: d.string(forKey: "reader.markerColor") ?? "") ?? .yellow
        let w = d.double(forKey: "reader.markerWidth")
        markerWidth = Annotations.markerWidths.contains(w) ? w : 18
        stickyColor = AnnotationColor(rawValue: d.string(forKey: "reader.stickyColor") ?? "") ?? .yellow
        previousTool = ReaderTool(rawValue: d.string(forKey: "reader.lastTool") ?? "").flatMap { $0 == .hand ? nil : $0 } ?? .highlight
        session = try AnnotationSession(library: app.library, bookId: book.id)
        if book.format == .pdf {
            pdf = try PDFBook(library: app.library, bookId: book.id)
            epub = nil
        } else {
            pdf = nil
            epub = try EPUBReaderModel(library: app.library, book: book, prepared: preparedEPUB)
        }
        // The EPUB's own outline (one parse of the package; BookOutline.read would open the book a second time).
        outline = epub?.outline ?? ((try? BookOutline.read(library: app.library, bookId: book.id)) ?? [])
        flatOutline = BookOutline.flatten(outline)
        notes = NotesModel(library: app.library, book: book)
        notes.reader = self
        epub?.reader = self
        reloadAnnotations()
        // Start position: the given locator, else the stored progress, else page 1.
        let start = locator ?? book.progress?.locator
        if book.format == .pdf {
            if case .pdf(let p, _)? = start { page = min(max(p, 1), max(book.pageCount, 1)) }
            focusedPage = page
        } else {
            epub?.start(at: start)
        }
        try? library.markOpened(book.id)
        if let locator, locator != book.progress?.locator {
            // Opened at a search hit: a jump (the origin is the stored progress).
            if case .pdf(let p, _)? = book.progress?.locator, p != page { backTarget = p; jumpedAt = Date(); savePending = true }
        }
        if let search, !search.isEmpty {
            searchQuery = search
            runSearch(selectFirstOn: page)
        }
        // The open measurement ends when the first page bitmap is on screen (PageBitmap → PerfMarks.pageShown).
    }

    // MARK: Geometry

    var pageCount: Int { book.pageCount }

    func pageSize(_ p: Int) -> CGSize {
        if let cached = sizeCache[p] { return cached }
        guard let pdf, p >= 1, p <= pdf.pageCount else { return CGSize(width: 612, height: 792) }
        let s = pdf.pageSize(page: p)
        let size = CGSize(width: max(s.width, 1), height: max(s.height, 1))
        sizeCache[p] = size
        return size
    }
    private var sizeCache: [Int: CGSize] = [:]

    /// The pages shown together with `p`: one page, or its spread (page 1 alone on the right, then 2–3, 4–5…).
    func spread(of p: Int) -> [Int] {
        guard spreadActive, !continuous else { return [p] }
        if p <= 1 { return [1] }
        let left = p % 2 == 0 ? p : p - 1
        return left + 1 <= pageCount ? [left, left + 1] : [left]
    }

    var visiblePages: [Int] { spread(of: page) }

    /// «p. 132 de 412» / «p. 846–847 de 1 012».
    var locationLabel: String {
        if let epub { return epub.locationLabel }
        let v = visiblePages
        if v.count == 2 { return Format.spreadOf(v[0], v[1], pageCount: pageCount, ranges: book.pageLabels) }
        return Format.pageOf(page, pageCount: pageCount, ranges: book.pageLabels)
    }

    /// The current section title (top bar), PDF: the deepest outline entry at the page.
    var sectionTitle: String? {
        if let epub { return epub.chapterTitle }
        guard !outline.isEmpty, let path = BookOutline.current(outline, at: .pdf(page: focusedPageInView, y: nil)) else { return nil }
        return BookOutline.entry(outline, at: path)?.title
    }

    func pageLabel(_ p: Int) -> String { Format.pageLabel(p, ranges: book.pageLabels) }

    /// The top bar's location line: «section · location». The section is left out when the location already names it
    /// (EPUB chapters without a number: «Bran · 1 %», not «Bran · Bran · 1 %»).
    var locationLine: String { Self.locationLine(section: sectionTitle, location: locationLabel, epub: epub != nil) }

    static func locationLine(section: String?, location loc: String, epub: Bool) -> String {
        guard let section = section?.trimmingCharacters(in: .whitespacesAndNewlines), !section.isEmpty else { return loc }
        if epub {
            // EPUB: the section is the chapter the location already names in short. Name it once, in its full form, with
            // the percentage (review round 3: «Who Should Read This Book · Who Should Read This Bo… · 0 %», «Capítulo 1 ·
            // Cap. 1 · 0 %»).
            let label = Format.chapterLabel(section)
            if loc.hasPrefix(label.short + " · ") {
                return "\(Format.ellipsize(label.full, 48)) · \(loc.dropFirst(label.short.count + 3))"
            }
            if loc.hasPrefix(section + " · ") { return loc }
        }
        return "\(Format.ellipsize(section, 48)) · \(loc)"
    }

    // MARK: Navigation

    /// The page area's interactive turner (page-by-page mode, docs/APP_NOTES.md «Turning pages»): keys, edge taps and
    /// the scrubber's arrows animate through it; nil in continuous scroll and while zoomed in.
    weak var turner: PageTurner?

    func next() {
        if let t = turner { t.animateTurn(1); return }
        performTurn(1)
    }

    func previous() {
        if let t = turner { t.animateTurn(-1); return }
        performTurn(-1)
    }

    var canTurnNext: Bool {
        if let epub { return !epub.atEnd }
        return (visiblePages.last ?? page) < pageCount
    }

    var canTurnPrevious: Bool {
        if let epub { return epub.spine > 0 || epub.screenPage > 0 }
        return (visiblePages.first ?? page) > 1
    }

    /// One page (or spread) forward (1) or back (−1), at once.
    func performTurn(_ dir: Int) {
        if let epub { dir > 0 ? epub.next() : epub.previous(); return }
        if dir > 0 {
            guard let last = visiblePages.last, last < pageCount else { return }
            turn(to: last + 1, direction: 1)
        } else {
            guard let first = visiblePages.first, first > 1 else { return }
            turn(to: spread(of: first - 1).first ?? first - 1, direction: -1)
        }
    }

    /// The pages of the spread before / after the current one (the turner's neighbours), nil at the ends.
    var previousSpread: [Int]? {
        guard let first = visiblePages.first, first > 1 else { return nil }
        return spread(of: first - 1)
    }

    var nextSpread: [Int]? {
        guard let last = visiblePages.last, last < pageCount else { return nil }
        return spread(of: last + 1)
    }

    /// A sequential page turn (counts towards D21's back pill and finished rule).
    private func turn(to p: Int, direction: Int) {
        lastTurn = direction
        setPage(p, sequential: true)
    }

    /// The page the canvas shows changed by scrolling (continuous mode).
    func scrolled(to p: Int) {
        guard p != page else { return }
        lastTurn = 0
        setPage(p, sequential: true)
    }

    /// A non-sequential jump (TOC, bookmarks, hits, links, «Ir a la página», scrubber > 2 pages).
    func jump(to p: Int, y: Double? = nil) {
        if let epub { epub.goTo(pdfPage: p); return }
        let target = min(max(p, 1), max(pageCount, 1))
        let origin = page
        if abs(target - origin) > 0 || y != nil {
            if abs(target - origin) > 2 || !spread(of: origin).contains(target) {
                backTarget = origin
                turnsSinceJump = 0
                jumpedAt = Date()
                savePending = true
            }
        }
        lastTurn = target > origin ? 1 : target < origin ? -1 : 0
        setPage(target, sequential: false)
        jumpToken += 1
        jumpRequest = (target, y, jumpToken)
    }

    /// Scrubber release: ≤ 2 pages is sequential.
    func scrub(to p: Int) {
        if abs(p - page) <= 2 {
            lastTurn = p > page ? 1 : -1
            setPage(p, sequential: true)
            jumpToken += 1
            jumpRequest = (p, nil, jumpToken)
        } else {
            jump(to: p)
        }
    }

    func goBack() {
        guard let t = backTarget else { return }
        backTarget = nil
        savePending = false
        lastTurn = t > page ? 1 : -1
        setPage(t, sequential: false, saving: false)
        jumpToken += 1
        jumpRequest = (t, nil, jumpToken)
    }

    private func setPage(_ p: Int, sequential: Bool, saving: Bool = true) {
        let target = spread(of: p).first ?? p
        page = target
        // A jump focuses the page asked for (its side of the spread: TOC, search hit, «Ir a la página»); sequential
        // turns keep the focused side when it stays on screen.
        if !sequential, spread(of: target).contains(p) { focusedPage = p }
        else if !spread(of: target).contains(focusedPage) { focusedPage = target }
        if sequential, backTarget != nil {
            turnsSinceJump += 1
            savePending = false
            if turnsSinceJump >= 5 { backTarget = nil }
        }
        notes.readerPageChanged()
        PerfLog.record(.turn, 0)
        if saving { scheduleSave() }
        checkFinished(sequential: sequential)
    }

    func toggleZoom() { zoom = zoom > 1.01 ? 1 : 2 }

    /// Pencil double tap / squeeze «herramienta anterior».
    func switchToPreviousTool() {
        markerEraser = false
        tool = previousTool
    }

    /// Pencil «cambiar a goma» (docs/SPEC.md «Tools»): the eraser while in Marcador libre, else the previous tool.
    func toggleEraser() {
        if tool == .marker { markerEraser.toggle() } else { switchToPreviousTool() }
    }

    private var pinchBase: CGFloat?
    /// A pinch on the page (touch surfaces): zoom 100–800 % from where the pinch started.
    func pinch(_ magnification: CGFloat, ended: Bool) {
        if pinchBase == nil { pinchBase = zoom }
        zoom = min(8, max(1, (pinchBase ?? 1) * magnification))
        if ended {
            pinchBase = nil
            if zoom < 1.05 { zoom = 1 }
        }
    }

    private var chromeWork: DispatchWorkItem?
    /// A tap in the page's centre toggles the chrome. On touch screens it waits for a possible second tap (a double
    /// tap zooms instead).
    func tapToggleChrome(showOnly: Bool = false) {
        let hidden = showOnly ? false : !chromeHidden
        #if os(iOS)
        chromeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { withAnimation(.easeInOut(duration: 0.2)) { self?.chromeHidden = hidden } }
        }
        chromeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        #else
        withAnimation(.easeInOut(duration: 0.2)) { chromeHidden = hidden }
        #endif
    }

    /// A double tap (Mano): 100 % ↔ 200 %.
    func doubleTapZoom() {
        chromeWork?.cancel()
        chromeWork = nil
        withAnimation(.easeInOut(duration: 0.2)) { toggleZoom() }
    }
    func zoomIn() { zoomAnchor = nil; zoom = min(8, (zoom * 1.25 * 100).rounded() / 100) }
    func zoomOut() { zoomAnchor = nil; zoom = max(1, (zoom / 1.25 * 100).rounded() / 100) }
    func actualSize() { zoomAnchor = nil; zoom = 1 }

    /// Mac double click (Mano) at a point of the page area: 100 % ↔ 200 % about that point.
    func toggleZoom(at point: CGPoint) {
        zoomAnchor = point
        withAnimation(.easeInOut(duration: 0.2)) { toggleZoom() }
    }

    // MARK: Progress (D21)

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveProgressNow() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func saveProgressNow() {
        saveWork?.cancel()
        // After a jump, progress is saved only after a sequential turn or 30 s there.
        if savePending, let at = jumpedAt, Date().timeIntervalSince(at) < 30 { return }
        savePending = false
        do {
            if let epub {
                guard let loc = epub.locator else { return }
                _ = try library.setProgress(bookId, locator: loc, fraction: epub.progression, chapter: epub.chapterTitle)
            } else {
                let last = visiblePages.last ?? page
                _ = try library.setProgress(bookId, locator: .pdf(page: page, y: nil),
                                            fraction: Double(last) / Double(max(pageCount, 1)), chapter: sectionTitle)
            }
            if let b = try library.book(id: bookId) { book = b }
        } catch {
            message = UserFacing.message(error)
        }
    }

    /// The last page reached by a sequential turn and visible ≥ 3 s → finished.
    func checkFinished(sequential: Bool) {
        finishTimer?.invalidate()
        guard sequential, book.progress?.finished != true else { return }
        let atEnd: Bool = epub?.atEnd ?? ((visiblePages.last ?? page) >= pageCount)
        guard atEnd else { return }
        finishTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stillAtEnd: Bool = self.epub?.atEnd ?? ((self.visiblePages.last ?? self.page) >= self.pageCount)
                if stillAtEnd { self.setFinished(true) }
            }
        }
    }

    func setFinished(_ v: Bool) {
        do {
            saveProgressNow()
            try library.setFinished(bookId, v)
            if let b = try library.book(id: bookId) { book = b }
        } catch { message = UserFacing.message(error) }
    }

    func close() {
        finishTimer?.invalidate()
        if !savePending { saveProgressNow() }
        notes.leave()
        searchToken += 1
        pdf?.cancel()
    }

    // MARK: Annotations

    func reloadAnnotations() {
        highlights = (try? library.highlights(bookId: bookId)) ?? []
        markers = (try? library.markerStrokes(bookId: bookId)) ?? []
        stickies = (try? library.stickyNotes(bookId: bookId)) ?? []
        bookmarks = (try? library.bookmarks(bookId: bookId)) ?? []
        var m: [Int: PageAnnotations] = [:]
        for h in highlights { if let p = h.anchor.page { m[p, default: .init()].highlights.append(h) } }
        for s in markers where s.anchor["kind"]?.stringValue == "pdf" {
            if let p = s.anchor["page"]?.intValue { m[p, default: .init()].markers.append(s) }
        }
        for s in stickies where s.anchor["kind"]?.stringValue == "pdf" {
            if let p = s.anchor["page"]?.intValue { m[p, default: .init()].stickies.append(s) }
        }
        for b in bookmarks { if case .pdf(let p, _) = b.locator { m[p, default: .init()].bookmarked = true } }
        byPage = m
        annotationRevision += 1
        epub?.annotationsChanged()
    }

    func annotations(on p: Int) -> PageAnnotations { byPage[p] ?? PageAnnotations() }

    var isBookmarked: Bool {
        if let epub { return epub.currentBookmark != nil }
        return annotations(on: focusedPageInView).bookmarked
    }

    var focusedPageInView: Int { visiblePages.contains(focusedPage) ? focusedPage : page }

    /// Runs one gesture's writes as an undo step, then reloads.
    @discardableResult
    func perform<T>(_ op: AnnotationOperation, _ body: () throws -> T) -> T? {
        notes.lastInput = .book
        do {
            let r = try session.perform(op, body)
            reloadAnnotations()
            return r
        } catch {
            message = UserFacing.message(error)
            reloadAnnotations()
            return nil
        }
    }

    var canUndo: Bool { session.canUndo }
    var canRedo: Bool { session.canRedo }
    var undoLabel: String { session.undoOperation.map { "Deshacer \($0.displayName)" } ?? "Deshacer" }
    var redoLabel: String { session.redoOperation.map { "Rehacer \($0.displayName)" } ?? "Rehacer" }

    func undo() {
        do { _ = try session.undo() } catch { message = UserFacing.message(error) }
        reloadAnnotations()
    }

    func redo() {
        do { _ = try session.redo() } catch { message = UserFacing.message(error) }
        reloadAnnotations()
    }

    func toggleBookmark() {
        if let epub { epub.toggleBookmark(); return }
        let p = focusedPageInView
        perform(.bookmark) { try Annotations.toggleBookmark(library, bookId: bookId, page: p) }
    }

    func addHighlight(page p: Int, range: Range<Int>) {
        let color = highlightColor
        perform(.highlight) { try Annotations.addHighlight(library, bookId: bookId, page: p, range: range, color: color) }
    }

    func addRectHighlight(page p: Int, rect: CGRect) {
        let color = highlightColor
        let r = [rect.minX, rect.minY, rect.width, rect.height].map { Double(($0 * 100).rounded() / 100) }
        perform(.highlight) {
            try Annotations.addHighlight(library, bookId: bookId, anchor: .pdfRect(page: p, rect: r), text: "", color: color)
        }
    }

    func addMarker(page p: Int, points: [StrokePoint]) {
        guard points.count >= 1 else { return }
        let color = markerColor, width = markerWidth
        perform(.marker) { try Annotations.addMarkerStroke(library, bookId: bookId, page: p, points: points, color: color, width: width) }
    }

    func eraseMarkers(page p: Int, path: [(x: Double, y: Double)]) {
        guard !annotations(on: p).markers.isEmpty else { return }
        perform(.markerErase) { try Annotations.eraseMarkerStrokes(library, bookId: bookId, page: p, path: path) }
    }

    @discardableResult
    func addSticky(page p: Int, at point: CGPoint) -> StickyNote? {
        let color = stickyColor
        let s = perform(.sticky) { try Annotations.addStickyNote(library, bookId: bookId, page: p, at: (point.x, point.y), color: color) }
        if let s { openSticky = s.id }
        return s
    }

    func updateSticky(_ id: String, text: String?, color: AnnotationColor?) {
        perform(color != nil ? .stickyColor : .stickyText) { try Annotations.updateStickyNote(library, id: id, text: text, color: color) }
    }

    func addStickyInk(_ id: String, strokes: [[StrokePoint]]) {
        perform(.stickyInk) { try Annotations.addStickyInk(library, id: id, strokes: strokes) }
    }

    func moveSticky(_ id: String, to point: CGPoint) {
        perform(.stickyMove) { try Annotations.moveStickyNote(library, id: id, to: (point.x, point.y)) }
    }

    func deleteSticky(_ id: String) {
        perform(.stickyDelete) { try Annotations.deleteStickyNote(library, id: id) }
        if openSticky == id { openSticky = nil }
    }

    func commitStickyDraft() {
        guard let d = stickyDraft else { return }
        stickyDraft = nil
        if let n = stickies.first(where: { $0.id == d.id }), n.text != d.text { updateSticky(d.id, text: d.text, color: nil) }
    }

    /// Closing a note: an empty one is deleted.
    func closeSticky() {
        guard let id = openSticky else { return }
        commitStickyDraft()
        openSticky = nil
        _ = try? Annotations.closeStickyNote(library, id: id)
        reloadAnnotations()
    }

    func recolorHighlight(_ id: String, _ c: AnnotationColor) {
        perform(.highlightColor) { try Annotations.updateHighlight(library, id: id, color: c, note: nil) }
    }

    func setHighlightNote(_ id: String, _ note: String) {
        perform(.highlightNote) { try Annotations.updateHighlight(library, id: id, color: nil, note: note) }
    }

    func deleteHighlight(_ id: String) {
        perform(.highlightDelete) { try Annotations.deleteHighlight(library, id: id) }
        highlightMenu = nil
        app.libraryModel.show(.init(text: "Resaltado borrado", actionTitle: "Deshacer", action: { [weak self] in self?.undo() }, seconds: 6))
    }

    func deleteBookmark(_ id: String) {
        perform(.bookmarkDelete) { try Annotations.deleteBookmark(library, id: id) }
    }

    func renameBookmark(_ id: String, _ name: String) {
        perform(.bookmarkRename) { try Annotations.renameBookmark(library, id: id, name: name) }
    }

    /// Positioned text of a PDF page (cached by `PDFBook`).
    func positionedText(_ p: Int) -> PositionedText? {
        guard let pdf, p >= 1, p <= pdf.pageCount else { return nil }
        return pdf.positionedText(page: p)
    }

    func links(_ p: Int) -> [ReaderLink] { pdf?.links(page: p) ?? [] }

    // MARK: Search in the book

    func runSearch(selectFirstOn startPage: Int? = nil) {
        searchToken += 1
        let token = searchToken
        // Capture the requested EPUB section before asynchronous search can move the reader.
        let startUnit = startPage.map { epub?.spine ?? $0 }
        let q = searchQuery
        hits = []
        currentHit = nil
        guard SearchQueryBuilder.searchesText(SearchQueryBuilder.terms(q)) else { searching = false; searchProgress = nil; return }
        searching = true
        let location = library.location
        let id = bookId
        searchQueue.async { [weak self] in
            let result: [InBookHit]
            do {
                let lib = try Library(location: location, maintenance: false)
                result = try InBookSearch.run(library: lib, bookId: id, query: q, progress: { d, t in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.searchToken == token else { return }
                            self.searchProgress = "Buscando… p. \(Format.number(d)) de \(Format.number(t))"
                        }
                    }
                }, isCancelled: { [weak self] in
                    DispatchQueue.main.sync { MainActor.assumeIsolated { self?.searchToken != token } }
                })
            } catch {
                result = []
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.searchToken == token else { return }
                    self.hits = result
                    self.searching = false
                    self.searchProgress = nil
                    self.annotationRevision += 1
                    self.epub?.annotationsChanged()
                    if let startUnit, !result.isEmpty {
                        let i = result.firstIndex { $0.unit >= startUnit } ?? 0
                        self.selectHit(i, jump: self.epub != nil)
                    }
                }
            }
        }
    }

    func selectHit(_ i: Int, jump: Bool = true) {
        guard hits.indices.contains(i) else { return }
        currentHit = i
        let h = hits[i]
        annotationRevision += 1
        if let epub {
            epub.show(hit: h)
            return
        }
        if jump && !visiblePages.contains(h.unit) {
            let y = h.quads.first.map { q in (q[1] + q[5]) / 2 / Double(pageSize(h.unit).height) }
            self.jump(to: h.unit, y: y)
        }
    }

    func nextHit() { guard !hits.isEmpty else { return }; selectHit(((currentHit ?? -1) + 1) % hits.count) }
    func previousHit() { guard !hits.isEmpty else { return }; selectHit(((currentHit ?? 0) - 1 + hits.count) % hits.count) }

    func hits(on p: Int) -> [(InBookHit, Bool)] {
        hits.enumerated().filter { $0.element.unit == p }.map { ($0.element, $0.offset == currentHit) }
    }

    func clearSearch() {
        searchToken += 1
        searchQuery = ""
        hits = []
        currentHit = nil
        searching = false
        annotationRevision += 1
        epub?.annotationsChanged()
    }

    /// Notes changed the sends (the caption).
    func sendsChanged() { notes.refresh() }

    /// «Enviar página actual a Libreta».
    func sendCurrentPage() {
        if let epub {
            Task { await epub.sendCurrentPage() }
            return
        }
        let p = focusedPageInView
        Task { await LibretaActions.send(app: app, book: book, scope: .page(p), pageLabel: pageLabel(p)) }
    }

    /// TOC targets.
    func open(_ target: OutlineTarget) {
        switch target {
        case .pdf(let p, _, let y):
            jump(to: p, y: y.map { $0 / Double(pageSize(p).height) })
        case .epub(let loc):
            epub?.go(to: loc, jump: true)
        }
    }

    func open(_ locator: Locator) {
        switch locator {
        case .pdf(let p, let y): jump(to: p, y: y)
        case .epub: epub?.go(to: locator, jump: true)
        }
    }

    /// «Ir a la página…» input.
    func goTo(_ input: String) -> Bool {
        if let epub { return epub.goTo(input) }
        guard let p = GoToPage.resolve(input, ranges: book.pageLabels, pageCount: pageCount) else { return false }
        jump(to: p)
        return true
    }
}
