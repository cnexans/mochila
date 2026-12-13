import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI
import WebKit

/// The reader (mockups Reader / ReaderCalco): top bar, tool row, page area, scrubber; the Índice side panel on the
/// left, the notes panel on the right or the calco over the page.
struct ReaderScreen: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    let cache: PageImageCache?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    init(reader: ReaderModel) {
        self.reader = reader
        notes = reader.notes
        cache = reader.pdf != nil ? PageImageCache(url: reader.library.location.bookURL(fileName: reader.book.fileName)) : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if !reader.chromeHidden && !notes.expanded {
                ReaderTopBar(reader: reader).transition(.move(edge: .top).combined(with: .opacity))
                ToolRow(reader: reader, notes: notes).transition(.move(edge: .top).combined(with: .opacity))
            }
            GeometryReader { geo in
                if notesBelow(geo.size) {
                    // Portrait iPad and compact widths: the notes panel takes the bottom half (35–70 %, resizable).
                    VStack(spacing: 0) {
                        if !notes.expanded {
                            HStack(spacing: 0) {
                                sidePanel
                                pageArea
                            }
                        }
                        if notes.visible && notes.mode == .panel {
                            PanelResizer(notes: notes, total: geo.size.height, vertical: true)
                            NotesPanel(reader: reader, notes: notes, below: true, allowSplit: NotesModel.supportsPortraitSplit(geo.size) && !compact)
                                .frame(height: notes.expanded ? nil : notes.panelHeight(total: geo.size.height))
                                .transition(notesTransition(.bottom))
                        }
                    }
                } else {
                    HStack(spacing: 0) {
                        if !notes.expanded {
                            sidePanel
                            pageArea
                        }
                        if notes.visible && notes.mode == .panel {
                            PanelResizer(notes: notes, total: geo.size.width)
                            NotesPanel(reader: reader, notes: notes, allowSplit: NotesModel.supportsPortraitSplit(geo.size) && !compact)
                                .frame(width: notes.expanded ? nil : notes.panelWidth(total: geo.size.width))
                                .transition(notesTransition(.trailing))
                        }
                    }
                }
            }
            if !reader.chromeHidden && !notes.expanded {
                Scrubber(reader: reader, cache: cache).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Theme.ground)
        .overlay(alignment: .bottom) {
            if let b = app.libraryModel.banner {
                // Keep feedback over the book so the sheet stays unobstructed.
                GeometryReader { g in
                    let inset = bannerInsets(g.size)
                    BannerView(text: b.text, actionTitle: b.actionTitle, action: { app.libraryModel.performBannerAction() },
                               dismiss: { app.libraryModel.dismissBanner() })
                        .frame(maxWidth: max(g.size.width - inset.trailing - 24, 200))
                        .padding(.bottom, inset.bottom)
                        .frame(width: max(g.size.width - inset.trailing, 1), height: g.size.height, alignment: .bottom)
                }
            }
        }
        .animation(.easeInOut(duration: 0.22), value: reader.panelVisible)
        .animation(notesAnimation, value: notes.expanded)
        .animation(notesAnimation, value: notes.visible)
        .animation(notesAnimation, value: notes.mode)
        .animation(notesAnimation, value: notes.portraitSideBySide)
        .animation(.easeInOut(duration: 0.2), value: reader.chromeHidden)
        .sheet(isPresented: $reader.showGoTo) { GoToSheet(reader: reader) }
        .sheet(isPresented: Binding(get: { compact && reader.panelVisible }, set: { if !$0 { reader.panelVisible = false } })) {
            SidePanel(reader: reader, cache: cache, asSheet: true).narrowWindowForTests()
                #if os(iOS)
                .presentationDragIndicator(.visible)
                #endif
        }
        .alert("Lecturas", isPresented: Binding(get: { reader.message != nil }, set: { if !$0 { reader.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(reader.message ?? "") }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.reader)
    }

    private var compact: Bool {
        #if os(iOS)
        return sizeClass == .compact
        #else
        return false
        #endif
    }

    /// Where the banner may go: the page area, above the scrubber (and above the notes panel when it is below).
    private func bannerInsets(_ size: CGSize) -> (trailing: CGFloat, bottom: CGFloat) {
        let panel = notes.visible && notes.mode == .panel
        if panel && notesBelow(size) { return (0, 64 + notes.panelHeight(total: size.height)) }
        if panel { return (notes.panelWidth(total: size.width), 64) }
        return (0, 64)
    }

    private var notesAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.36, bounce: 0.06)
    }

    private func notesTransition(_ edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    private func notesBelow(_ size: CGSize) -> Bool {
        #if os(iOS)
        if compact { return true }
        if NotesModel.supportsPortraitSplit(size) && notes.portraitSideBySide && !reader.panelVisible { return false }
        return size.height > size.width
        #else
        return false
        #endif
    }

    /// The Índice panel on the left (300 pt); on compact widths a full-height sheet instead (D23).
    @ViewBuilder private var sidePanel: some View {
        if reader.panelVisible && !compact {
            SidePanel(reader: reader, cache: cache)
                .frame(width: 300)
                .transition(.move(edge: .leading))
            Rectangle().fill(Theme.border).frame(width: 1)
        }
    }

    @ViewBuilder private var pageArea: some View {
        ZStack(alignment: .bottom) {
            if let cache {
                PDFPagesArea(reader: reader, notes: notes, cache: cache)
            } else if let epub = reader.epub {
                EPUBArea(reader: reader, epub: epub, notes: notes)
            }
            if let t = reader.backTarget {
                Button { reader.goBack() } label: {
                    Text("‹ Volver a \(reader.pageLabel(t))").font(AppFont.ui(13, .semibold)).foregroundStyle(Color.white)
                        .padding(.horizontal, 16).frame(height: 34)
                        .background(Capsule().fill(Color(hex: 0x1D1D1F).opacity(0.86)))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 14)
                .accessibilityIdentifier(AXID.readerBackPill)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        #if os(iOS)
        .overlayPreferenceValue(StickyAnchorKey.self) { anchors in
            StickyCardOverlay(reader: reader, anchors: anchors)
                .animation(.easeOut(duration: 0.15), value: reader.openSticky)
        }
        #endif
    }
}

/// Drag handle between the page and the notes panel (resizes it; remembered).
struct PanelResizer: View {
    @ObservedObject var notes: NotesModel
    let total: CGFloat
    /// The panel is below the page (iPad portrait): the border is horizontal and drags vertically.
    var vertical = false
    @State private var start: CGFloat?

    var body: some View {
        Capsule().fill(Theme.text2.opacity(0.6))
            .frame(width: vertical ? 48 : 5, height: vertical ? 5 : 48)
            .frame(maxWidth: vertical ? .infinity : nil, maxHeight: vertical ? nil : .infinity)
            .frame(width: vertical ? nil : 22, height: vertical ? 22 : nil)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
                .onChanged { v in
                    guard !notes.expanded else { return }
                    if start == nil { start = extent }
                    resize((start ?? extent) - axis(v.translation))
                }
                .onEnded { v in
                    defer { start = nil }
                    let delta = -axis(v.translation)
                    let predicted = -axis(v.predictedEndTranslation)
                    if notes.expanded {
                        if delta < -32 { notes.expanded = false }
                    } else if delta > 32 && ((start ?? extent) + delta >= total * 0.78 || predicted > total * 0.55) {
                        if let start { resize(start) }
                        notes.expanded = true
                    }
                })
            .onTapGesture { notes.expanded.toggle() }
            .accessibilityElement()
            .accessibilityLabel(notes.expanded ? "Volver al panel" : "Notas en pantalla completa")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { notes.expanded.toggle() }
            .accessibilityAdjustableAction { d in
                if notes.expanded { notes.expanded = d == .increment }
                else { resize(extent + (d == .increment ? 40 : -40)) }
            }
    }

    private var extent: CGFloat { vertical ? notes.panelHeight(total: total) : notes.panelWidth(total: total) }
    private func axis(_ size: CGSize) -> CGFloat { vertical ? size.height : size.width }
    private func resize(_ size: CGFloat) {
        if vertical { notes.setPanelHeight(size, total: total) }
        else { notes.setPanelWidth(size, total: total) }
    }
}

// MARK: PDF pages

/// Page by page (single or spread, the interactive turn) or continuous scroll; zoom 100–800 %.
struct PDFPagesArea: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    let cache: PageImageCache
    @State private var pinchBase: CGFloat?
    @StateObject private var turner = PageTurner()
    @AppStorage(PageTurnStyle.defaultsKey, store: AppDefaults.store) private var turnStyleRaw = PageTurnStyle.slide.rawValue
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.displayScale) private var displayScale

    /// The zoomed content's frame in the viewport space (paged mode), for zooming about a point.
    @State private var contentFrame: CGRect = .zero

    var body: some View {
        GeometryReader { geo in
            let area = geo.size
            let spread = reader.twoPages && area.width >= 860 && area.width >= 1.2 * area.height && !continuous
            Group {
                if continuous {
                    continuousView(area)
                } else {
                    pagedView(area)
                }
            }
            .frame(width: area.width, height: area.height)
            .contentShape(Rectangle())
            // A resize can put the same finger over a margin or a different page.
            // Both recognizers request the same final state, never two toggles.
            .simultaneousGesture(SpatialTapGesture().onEnded { _ in
                if reader.chromeHidden && notes.visible && notes.mode == .panel && reader.openSticky == nil {
                    reader.tapToggleChrome(showOnly: true)
                }
            })
            .coordinateSpace(name: ZoomViewport.space)
            .environment(\.zoomViewportSize, area)
            .environment(\.pageTurner, continuous ? nil : turner)
            .onAppear { reader.spreadActive = spread }
            .onChange(of: spread) { _, v in reader.spreadActive = v }
            #if os(macOS)
            .gesture(MagnifyGesture().onChanged { v in
                if pinchBase == nil { pinchBase = reader.zoom }
                reader.zoomAnchor = v.startLocation
                reader.zoom = min(8, max(1, (pinchBase ?? 1) * v.magnification))
            }.onEnded { _ in pinchBase = nil })
            #endif
        }
    }

    /// Keeps the content point under the zoom's anchor (pinch centre, double-click point; else the viewport's centre)
    /// where it was: `ScrollViewProxy.scrollTo(_:anchor:)` puts the content's point at fraction u where the viewport's
    /// point at fraction u is, so u = (c·W′ − v) / (W′ − V) on each axis (c = the anchor's fraction of the content).
    private func anchorZoom(from old: CGFloat, to new: CGFloat, area: CGSize, proxy: ScrollViewProxy) {
        guard new > 1.01, old > 0, contentFrame.width > 0, contentFrame.height > 0 else { reader.zoomAnchor = nil; return }
        let v = reader.zoomAnchor ?? CGPoint(x: area.width / 2, y: area.height / 2)
        let c = CGPoint(x: (v.x - contentFrame.minX) / contentFrame.width, y: (v.y - contentFrame.minY) / contentFrame.height)
        let k = new / old
        let w2 = contentFrame.width * k, h2 = contentFrame.height * k
        func u(_ c: CGFloat, _ size: CGFloat, _ v: CGFloat, _ view: CGFloat) -> CGFloat {
            size - view > 1 ? min(max((c * size - v) / (size - view), 0), 1) : 0.5
        }
        let anchor = UnitPoint(x: u(c.x, w2, v.x, area.width), y: u(c.y, h2, v.y, area.height))
        DispatchQueue.main.async { proxy.scrollTo(Self.zoomContentId, anchor: anchor) }
    }

    static let zoomContentId = "zoom-content"

    private var continuous: Bool { reader.continuous && !(notes.visible && notes.mode == .calco) }

    private func fitSize(_ pages: [Int], in area: CGSize) -> [CGSize] {
        Self.fittedSizes(pages.map { reader.pageSize($0) }, in: area,
                         leadingBlank: reader.spreadActive && pages == [1], zoom: reader.zoom)
    }

    static let gutter: CGFloat = 2

    static func fittedSizes(_ sizes: [CGSize], in area: CGSize, leadingBlank: Bool, zoom: CGFloat) -> [CGSize] {
        // The blank facing the cover takes up as much space as the cover itself.
        let blankWidth = leadingBlank ? (sizes.first?.width ?? 0) : 0
        let totalWidth = sizes.reduce(blankWidth) { $0 + $1.width }
        let gaps = max(0, sizes.count + (leadingBlank ? 1 : 0) - 1)
        let available = max(1, area.width - 48 - CGFloat(gaps) * gutter)
        let height = sizes.map(\.height).max() ?? 1
        let scale = min(available / max(1, totalWidth), max(1, area.height - 48) / max(1, height)) * zoom
        return sizes.map { CGSize(width: max(1, floor($0.width * scale)), height: max(1, floor($0.height * scale))) }
    }

    /// The pages of one spread side by side (page 1 alone on the right in a spread).
    private func spreadView(_ pages: [Int], area: CGSize, current: Bool) -> some View {
        let sizes = fitSize(pages, in: area)
        return HStack(spacing: Self.gutter) {
            if reader.spreadActive && pages == [1] {
                // Page 1 alone on the right.
                Color.clear.frame(width: sizes[0].width, height: sizes[0].height)
            }
            ForEach(Array(pages.enumerated()), id: \.element) { i, p in
                ZStack {
                    PDFPageView(reader: reader, cache: cache, page: p, size: sizes[i], paged: true, interactive: current)
                    if notes.visible && notes.mode == .calco && notes.calcoPage == p {
                        CalcoOverlay(reader: reader, notes: notes, pageSize: reader.pageSize(p), shown: sizes[i])
                    }
                }
            }
        }
        .background(GeometryReader { g in
            if current {
                Color.clear
                    .onAppear { contentFrame = g.frame(in: .named(ZoomViewport.space)) }
                    .onChange(of: g.frame(in: .named(ZoomViewport.space))) { _, f in contentFrame = f }
            }
        })
    }

    /// Page by page. At 100 % the interactive turner (the page follows the drag; docs/APP_NOTES.md «Turning pages»):
    /// the neighbouring spreads sit one page width away and slide in with it. Zoomed in, the spread pans in a scroll view.
    @ViewBuilder private func pagedView(_ area: CGSize) -> some View {
        let pages = reader.visiblePages
        let sizes = fitSize(pages, in: area)
        let zoomed = reader.zoom > 1.01
        ScrollViewReader { proxy in
            Group {
                if zoomed {
                    ScrollView([.horizontal, .vertical]) { spreadView(pages, area: area, current: true).padding(24).id(Self.zoomContentId) }
                } else if turnStyle == .curl {
                    #if os(iOS)
                    CurlPager(reader: reader, size: area) { p in spreadView(p, area: area, current: true) }
                    #endif
                } else {
                    TurnPager(turner: turner, size: area, previous: reader.previousSpread, current: pages, next: reader.nextSpread) { p, current in
                        spreadView(p, area: area, current: current)
                    }
                }
            }
            .onChange(of: reader.zoom) { old, new in anchorZoom(from: old, to: new, area: area, proxy: proxy) }
        }
        .horizontalScroll { dx, ended in
            guard reader.zoom <= 1.01, turnStyle == .slide else { return }
            if ended { turner.scrollEnded() } else { turner.scrollChanged(dx) }
        }
        .onAppear {
            configureTurner(area: area, zoomed: zoomed)
            prefetch(pages, width: sizes.first?.width ?? 600)
        }
        .onChange(of: area) { _, a in configureTurner(area: a, zoomed: reader.zoom > 1.01) }
        .onChange(of: zoomed) { _, z in configureTurner(area: area, zoomed: z) }
        .onChange(of: reader.page) { _, _ in prefetch(reader.visiblePages, width: sizes.first?.width ?? 600) }
        .onDisappear { if reader.turner === turner { reader.turner = nil } }
    }

    private var turnStyle: PageTurnStyle {
        #if os(iOS)
        return turnStyleRaw == PageTurnStyle.curl.rawValue && !AppEnvironment.forcedReduceMotion && !systemReduceMotion ? .curl : .slide
        #else
        return .slide
        #endif
    }

    /// The turner serves page-by-page mode at 100 %; zoomed in (drags pan) and in the curl the model turns directly.
    private func configureTurner(area: CGSize, zoomed: Bool) {
        turner.width = area.width + Self.pageGap
        turner.reduceMotion = AppEnvironment.forcedReduceMotion || systemReduceMotion
        turner.canNext = { [weak reader] in reader?.canTurnNext ?? false }
        turner.canPrevious = { [weak reader] in reader?.canTurnPrevious ?? false }
        turner.perform = { [weak reader] dir in reader?.performTurn(dir) }
        reader.turner = zoomed || turnStyle == .curl ? nil : turner
    }

    /// Between a page and its sliding neighbour.
    static let pageGap: CGFloat = 24

    private func prefetch(_ pages: [Int], width: CGFloat) {
        guard let first = pages.first, let last = pages.last else { return }
        let around = [first - 2, first - 1, last + 1, last + 2].filter { $0 >= 1 && $0 <= reader.pageCount }
        cache.prefetch(pages: around, pixelWidth: Int(width * max(displayScale, 1)), dark: reader.darkPages)
    }

    private func continuousView(_ area: CGSize) -> some View {
        let width = max(200, (area.width - 48) * reader.zoom)
        return ScrollViewReader { proxy in
            ScrollView(reader.zoom > 1.01 ? [.vertical, .horizontal] : [.vertical]) {
                LazyVStack(spacing: 16) {
                    ForEach(1...max(reader.pageCount, 1), id: \.self) { p in
                        let ps = reader.pageSize(p)
                        let size = CGSize(width: width.rounded(), height: (width * ps.height / ps.width).rounded())
                        PDFPageView(reader: reader, cache: cache, page: p, size: size, paged: false)
                            .id(p)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: PageFramesKey.self, value: [p: g.frame(in: .named("strip"))])
                            })
                    }
                }
                .padding(24)
            }
            .coordinateSpace(name: "strip")
            .onPreferenceChange(PageFramesKey.self) { frames in
                // Progress = the page at the viewport's top third.
                let mark = area.height / 3
                if let p = frames.filter({ $0.value.minY <= mark && $0.value.maxY >= mark }).keys.min() { reader.scrolled(to: p) }
            }
            .onAppear { proxy.scrollTo(reader.page, anchor: .top) }
            .onChange(of: reader.jumpToken) { _, _ in
                if let j = reader.jumpRequest {
                    proxy.scrollTo(j.page, anchor: UnitPoint(x: 0.5, y: CGFloat(max(0, (j.y ?? 0) - 0.1))))
                }
            }
        }
    }
}

struct PageFramesKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// The current spread and its neighbours, one page width apart, moved by the turner's offset. Only the current one
/// takes input and is in the accessibility tree.
struct TurnPager<Content: View>: View {
    @ObservedObject var turner: PageTurner
    let size: CGSize
    let previous: [Int]?
    let current: [Int]
    let next: [Int]?
    @ViewBuilder var content: (_ pages: [Int], _ current: Bool) -> Content

    private struct Slot: Identifiable {
        let pages: [Int]
        let position: Int
        var id: Int { pages.first ?? 0 }
    }

    var body: some View {
        // The neighbours exist only while the page moves (their bitmaps are prefetched, so they draw at once): at rest
        // the reader holds just the shown spread (VoiceOver and the UI tests see only it).
        let moving = turner.offset != 0
        let slots = [moving ? previous.map { Slot(pages: $0, position: -1) } : nil, Slot(pages: current, position: 0),
                     moving ? next.map { Slot(pages: $0, position: 1) } : nil].compactMap { $0 }
        ZStack {
            ForEach(slots) { slot in
                let x = turner.offset + CGFloat(slot.position) * turner.width
                content(slot.pages, slot.position == 0)
                    .frame(width: size.width, height: size.height)
                    .offset(x: x)
                    // Off-screen neighbours are not drawn (their bitmaps stay cached).
                    .opacity(abs(x) < size.width + 1 ? 1 : 0)
                    .allowsHitTesting(slot.position == 0)
                    .accessibilityHidden(slot.position != 0)
                    .zIndex(slot.position == 0 ? 1 : 0)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .modifier(TurnCatcher(turner: turner, width: size.width))
    }
}

// MARK: EPUB

struct EPUBArea: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var epub: EPUBReaderModel
    @ObservedObject var notes: NotesModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// The interactive turn (docs/APP_NOTES.md «Turning pages»): within a chapter the web view scrolls with the drag
    /// (the next screen page is the next CSS column); across a chapter boundary the whole page slides and the
    /// neighbouring chapter's first (or last) page, rendered ahead by `neighbours`, slides in beside it.
    @StateObject private var turner = PageTurner()
    @StateObject private var neighbours = EPUBNeighbourRenderer()

    var body: some View {
        GeometryReader { geo in
            let spread = reader.twoPages && geo.size.width >= 860 && geo.size.width >= 1.2 * geo.size.height
            let pageW = spread ? min(geo.size.width - 48, 1280) : min(geo.size.width - 48, 760)
            let size = CGSize(width: pageW.rounded(), height: (geo.size.height - 32).rounded())
            let x = turner.offset
            // Within the chapter the text scrolls (web view); towards another chapter the whole page moves.
            let inChapter = x < 0 ? epub.screenPage + 1 < epub.screenPages : epub.screenPage > 0
            let shift = x == 0 || inChapter ? 0 : x
            let dir = x < 0 ? 1 : -1
            ZStack {
                if shift != 0, let image = neighbours.image(from: epub.spine, dir: dir) {
                    pageFrame(size) {
                        Image(platformImage: image).resizable().frame(width: size.width, height: size.height)
                    }
                    .offset(x: shift + CGFloat(dir) * turner.width)
                    .accessibilityHidden(true)
                }
                pageFrame(size, host: true) {
                    ZStack {
                        EPUBWebViewHost(model: epub, size: size, columns: spread ? 2 : 1)
                            .frame(width: size.width, height: size.height)
                        if let cover = neighbours.cover {
                            // The page a cross-chapter turn landed on, until the web view has laid its chapter out.
                            ZStack {
                                epub.settings.background
                                Image(platformImage: cover).resizable()
                            }
                            .frame(width: size.width, height: size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                        EPUBOverlay(reader: reader, epub: epub, size: size, turner: turner)
                            .frame(width: size.width, height: size.height)
                        if notes.visible && notes.mode == .calco {
                            CalcoOverlay(reader: reader, notes: notes, pageSize: CGSize(width: NotesNotebook.epubSize.width, height: NotesNotebook.epubSize.height),
                                         shown: size)
                        }
                        if epub.loading && neighbours.cover == nil { ProgressView().controlSize(.small) }
                    }
                }
                .offset(x: shift)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .modifier(TurnCatcher(turner: turner, width: geo.size.width))
            .onAppear {
                reader.spreadActive = spread
                if epub.settings.systemDark != (colorScheme == .dark) { epub.settings.systemDark = colorScheme == .dark }
                configureTurner(width: size.width)
                prepareNeighbours(size: size, columns: spread ? 2 : 1)
            }
            .onChange(of: size) { _, s in configureTurner(width: s.width); prepareNeighbours(size: s, columns: spread ? 2 : 1) }
            .onChange(of: epub.loading) { _, loading in
                guard !loading else { return }
                prepareNeighbours(size: size, columns: spread ? 2 : 1)
                // The web view has the chapter: the cover goes after its next paint.
                if neighbours.cover != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { if !epub.loading { neighbours.cover = nil } }
                }
            }
            .onChange(of: epub.settings) { _, _ in prepareNeighbours(size: size, columns: spread ? 2 : 1) }
            .onChange(of: spread) { _, v in reader.spreadActive = v }
            .onChange(of: colorScheme) { _, v in epub.settings.systemDark = v == .dark }
            .onDisappear {
                if reader.turner === turner { reader.turner = nil }
                neighbours.stop()
            }
        }
    }

    /// A page: the hidden neighbour renderer at the bottom (WebKit paints only web views on screen; the opaque
    /// background covers it), the theme's background, the content; rounded, with the page shadow.
    private func pageFrame<C: View>(_ size: CGSize, host: Bool = false, @ViewBuilder _ content: () -> C) -> some View {
        ZStack {
            if host {
                EPUBNeighbourHost(renderer: neighbours, model: epub)
                    .frame(width: size.width, height: size.height)
                    .accessibilityHidden(true)
            }
            epub.settings.background
            content()
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }

    private func prepareNeighbours(size: CGSize, columns: Int) {
        guard !epub.loading else { return }
        neighbours.prepare(spine: epub.spine, size: size, columns: columns)
    }

    private func configureTurner(width: CGFloat) {
        turner.width = width
        turner.reduceMotion = AppEnvironment.forcedReduceMotion || systemReduceMotion
        turner.canNext = { [weak reader] in reader?.canTurnNext ?? false }
        turner.canPrevious = { [weak reader] in reader?.canTurnPrevious ?? false }
        turner.hasNeighbour = { [weak epub, weak neighbours] dir in
            guard let epub, !epub.loading else { return false }
            let inChapter = dir > 0 ? epub.screenPage + 1 < epub.screenPages : epub.screenPage > 0
            if inChapter { return true }
            return neighbours?.image(from: epub.spine, dir: dir) != nil
        }
        turner.perform = { [weak reader, weak epub, weak neighbours] dir in
            guard let reader, let epub else { return }
            let inChapter = dir > 0 ? epub.screenPage + 1 < epub.screenPages : epub.screenPage > 0
            if inChapter {
                epub.controller?.turnStarted(to: epub.screenPage + dir); epub.clearOverlayForTurn()
            } else if let image = neighbours?.image(from: epub.spine, dir: dir) {
                // The slid-in snapshot stays where it landed until the chapter is laid out.
                neighbours?.cover = image
                epub.clearOverlayForTurn()
            }
            reader.performTurn(dir)
        }
        turner.onOffset = { [weak epub] x in
            guard let epub, let c = epub.controller else { return }
            let inChapter = x < 0 ? epub.screenPage + 1 < epub.screenPages : x > 0 ? epub.screenPage > 0 : true
            c.setTurnOffset(inChapter ? x : 0)
        }
        reader.turner = turner
    }
}

/// The native layer over the EPUB web view: highlights, hits, sticky icons, selection preview, and every input.
struct EPUBOverlay: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var epub: EPUBReaderModel
    let size: CGSize
    @ObservedObject var turner: PageTurner
    @State private var start: EPUBPoint?
    @State private var startBlock: (path: [Int], rect: CGRect)?
    @State private var live: [CGPoint] = []
    @State private var menuPoint: CGPoint = .zero
    @State private var linkCopy: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                let dark = epub.settings.resolvedTheme == "dark"
                var hl = ctx
                if !dark { hl.blendMode = .multiply }
                let markers = epub.shownMarkers
                if !markers.isEmpty {
                    hl.withCGContext { cg in
                        for (m, block) in markers { InkItems.renderer.draw(EPUBMarkerInk.items(m, block: block), in: cg) }
                    }
                }
                for item in epub.overlay {
                    switch item.kind {
                    case .highlight(_, let c):
                        for r in item.rects { hl.fill(Path(r), with: .color((Color(hexString: c.highlightHex) ?? .yellow).opacity(dark ? 0.35 : 0.45))) }
                    case .hit(let current):
                        for r in item.rects {
                            ctx.fill(Path(r), with: .color(Color(hex: 0xF5A623).opacity(current ? 0.45 : 0.25)))
                            ctx.stroke(Path(r), with: .color(Color(hex: 0xE07B00)), lineWidth: current ? 2 : 1)
                        }
                    default: break
                    }
                }
                for r in epub.selectionRects {
                    hl.fill(Path(r), with: .color((Color(hexString: reader.highlightColor.highlightHex) ?? .yellow).opacity(0.45)))
                }
                if reader.markerEraser, reader.effectiveTool == .marker {
                    if let p = live.last {
                        ctx.stroke(Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)), with: .color(Theme.accent), lineWidth: 1)
                    }
                } else if live.count > 1 {
                    var p = Path(); p.addLines(live)
                    hl.stroke(p, with: .color((Color(hexString: reader.markerColor.highlightHex) ?? .yellow).opacity(0.45)),
                              style: StrokeStyle(lineWidth: reader.markerWidth, lineCap: .square, lineJoin: .round))
                }
            }
            .allowsHitTesting(false)
            .offset(x: turnShift)
            #if os(iOS)
            epubSurface
            #endif
            ForEach(epub.overlay) { item in
                if case .sticky(let id, _) = item.kind, let r = item.rects.first, let note = reader.stickies.first(where: { $0.id == id }) {
                    StickyIcon(note: note, open: Binding(get: { reader.openSticky == id }, set: { if !$0 { reader.closeSticky() } }), reader: reader)
                        .position(x: size.width - 27 + turnShift, y: r.midY)
                        .onTapGesture { reader.openSticky = id }
                }
            }
            Color.clear.frame(width: 1, height: 1).offset(x: menuPoint.x, y: menuPoint.y)
                .popover(isPresented: Binding(get: { reader.highlightMenu != nil }, set: { if !$0 { reader.highlightMenu = nil } })) {
                    if let id = reader.highlightMenu, let h = reader.highlights.first(where: { $0.id == id }) { HighlightMenu(reader: reader, highlight: h) }
                }
                .popover(isPresented: Binding(get: { linkCopy != nil }, set: { if !$0 { linkCopy = nil } })) {
                    LinkPopover(url: linkCopy ?? "") { reader.app.services.copyText(linkCopy ?? ""); linkCopy = nil }
                }
        }
        .contentShape(Rectangle())
        #if os(macOS)
        .gesture(DragGesture(minimumDistance: 0).onChanged { changed(PointerDrag($0)) }.onEnded { ended(PointerDrag($0)) })
        #endif
        .horizontalScroll { dx, ended in
            if ended { turner.scrollEnded() } else { turner.scrollChanged(dx) }
        }
        .cursorForTool(reader.effectiveTool)
        .accessibilityElement(children: .contain)
    }

    /// The drawn annotations move with the text while a turn slides within the chapter (the page itself moves at a
    /// chapter's end, overlay included).
    private var turnShift: CGFloat {
        let x = turner.offset
        guard x != 0 else { return 0 }
        let inChapter = x < 0 ? epub.screenPage + 1 < epub.screenPages : epub.screenPage > 0
        return inChapter ? x : 0
    }

    private func changed(_ v: PointerDrag) {
        guard let c = epub.controller else { return }
        switch v.navigates ? .hand : reader.effectiveTool {
        case .hand:
            if !v.isTapLike { turner.dragChanged(translation: v.translation.width) }
        case .highlight:
            if start == nil {
                start = EPUBPoint(path: [], offset: -1)
                c.hit(v.start) { p, _, _ in start = p }
            }
            guard let s = start, s.offset >= 0 else { return }
            c.hit(v.location) { p, _, _ in if let p { epub.previewSelection(from: s, to: p) } }
        case .marker:
            if live.isEmpty, !reader.markerEraser {
                c.hit(v.start) { _, b, _ in startBlock = b }
            }
            live.append(v.location)
        default: break
        }
    }

    private func ended(_ v: PointerDrag) {
        let isTap = v.isTap
        guard let c = epub.controller else { return }
        let tool = v.navigates ? .hand : reader.effectiveTool
        defer { if tool != .highlight { start = nil } }
        switch tool {
        case .hand:
            if isTap {
                turner.dragCancelled()
                tap(v.location, c, navigating: true)
            } else {
                turner.dragEnded(translation: v.translation.width, velocity: v.velocity.width)
            }
        case .highlight:
            if isTap { start = nil; epub.selectionRects = []; tap(v.location, c); return }
            let s = start
            c.hit(v.location) { p, _, _ in
                if let s, s.offset >= 0, let p { epub.highlight(from: s, to: p) }
                start = nil
                epub.selectionRects = []
            }
        case .marker:
            let pts = live
            live = []
            if reader.markerEraser {
                epub.eraseMarkers(path: pts + [v.location])
                return
            }
            guard let b = startBlock, b.rect.width > 0 else { return }
            let k = 1000 / b.rect.width
            epub.addMarker(block: b.path, blockWidth: Double(b.rect.width),
                           points: pts.map { StrokePoint(x: Double(($0.x - b.rect.minX) * k * 100).rounded() / 100,
                                                         y: Double(($0.y - b.rect.minY) * k * 100).rounded() / 100) })
            startBlock = nil
        case .sticky:
            guard isTap else { return }
            c.hit(v.location) { p, _, _ in if let p { epub.addSticky(at: p) } }
        }
    }

    private func tap(_ loc: CGPoint, _ c: EPUBWebController, navigating: Bool = false) {
        // A highlight under the tap opens its menu.
        for item in epub.overlay {
            if case .highlight(let id, _) = item.kind, item.rects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(loc) }) {
                menuPoint = loc
                reader.highlightMenu = id
                return
            }
        }
        if reader.effectiveTool == .hand || navigating {
            c.hit(loc) { _, _, link in
                if let link, !link.isEmpty, link != "about:blank" {
                    let base = epub.epub.spine[safe: epub.spine]?.path ?? ""
                    if let loc = epub.epub.resolve(href: link, base: base) { epub.go(to: loc, jump: true); return }
                    if link.hasPrefix("http") || link.hasPrefix("mailto:") { menuPoint = loc; linkCopy = link; return }
                }
                edgeTap(loc)
            }
        } else {
            edgeTap(loc)
        }
    }

    private func edgeTap(_ loc: CGPoint) {
        let fx = loc.x / size.width
        if fx < 0.18 { reader.previous() } else if fx > 0.82 { reader.next() } else {
            reader.tapToggleChrome()
        }
    }

    #if os(iOS)
    /// The iPad's input over the EPUB (as on PDF pages: the Pencil uses the tool, the finger navigates).
    private var epubSurface: some View {
        let tool = reader.effectiveTool
        return TouchSurface(policy: SurfacePolicy(handTool: tool == .hand, fingerAnnotates: PadSettings.fingerAnnotates),
                            hover: tool == .hand ? nil : .dot(color: reader.markerColor.highlightHex, diameter: 8),
                            onEvent: { e in
                                switch e {
                                case .began(let d), .changed(let d): changed(PointerDrag(d))
                                case .ended(let d):
                                    if d.role == .navigate && d.tapCount == 2 { reader.doubleTapZoom(); return }
                                    var p = PointerDrag(d)
                                    p.wetInk = false
                                    ended(p)
                                case .cancelled:
                                    start = nil; startBlock = nil; live = []; epub.selectionRects = []
                                    turner.dragCancelled()
                                case .multiTap(let n):
                                    if n == 2 { reader.undo() } else { reader.redo() }
                                }
                            })
            .accessibilityHidden(true)
    }
    #endif
}

#if os(macOS)
struct EPUBWebViewHost: NSViewRepresentable {
    let model: EPUBReaderModel
    let size: CGSize
    let columns: Int

    func makeNSView(context: Context) -> WKWebViewContainer {
        let c = EPUBWebController(model: model)
        let v = WKWebViewContainer(controller: c)
        return v
    }

    func updateNSView(_ v: WKWebViewContainer, context: Context) { v.controller.setSize(size, columns: columns) }
}

final class WKWebViewContainer: NSView {
    let controller: EPUBWebController
    init(controller: EPUBWebController) {
        self.controller = controller
        super.init(frame: .zero)
        controller.webView.translatesAutoresizingMaskIntoConstraints = true
        controller.webView.autoresizingMask = [.width, .height]
        addSubview(controller.webView)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); controller.webView.frame = bounds }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#else
struct EPUBWebViewHost: UIViewRepresentable {
    let model: EPUBReaderModel
    let size: CGSize
    let columns: Int

    func makeUIView(context: Context) -> WKWebViewContainer { WKWebViewContainer(controller: EPUBWebController(model: model)) }
    func updateUIView(_ v: WKWebViewContainer, context: Context) { v.controller.setSize(size, columns: columns) }
}

final class WKWebViewContainer: UIView {
    let controller: EPUBWebController
    init(controller: EPUBWebController) {
        self.controller = controller
        super.init(frame: .zero)
        addSubview(controller.webView)
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); controller.webView.frame = bounds }
}
#endif
