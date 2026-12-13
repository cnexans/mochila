import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// Parsed marker / sticky strokes as LibretaCore display items (cached by id; strokes never change in place).
enum InkItems {
    nonisolated(unsafe) private static var cache: [String: [DisplayItem]] = [:]
    private static let lock = NSLock()

    static func items(id: String, style: JSONValue, blob: Data) -> [DisplayItem] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[id] { return c }
        guard let content = try? ElementContent(kind: .stroke, data: style, strokeBlob: blob), let bounds = try? content.bounds() else { return [] }
        let e = Element(id: id, pageId: "overlay", zKey: "a0", content: content, bounds: bounds, createdAt: 0, updatedAt: 0)
        let items = PageRenderer.items(for: e).items
        if cache.count > 4000 { cache.removeAll() }
        cache[id] = items
        return items
    }

    static let renderer = CGDisplayListRenderer(assets: nil)
}

/// Draws a page's annotations in page space (docs/SPEC.md «Tools» rendering order: highlights and marker strokes
/// (multiply), search hits, selection preview). Sticky icons are views (they are buttons).
enum PageOverlayPainter {
    static func draw(_ ctx: GraphicsContext, scale: CGFloat, annotations a: PageAnnotations, hits: [(InBookHit, Bool)],
                     selection: [[Double]], selectionColor: AnnotationColor, livePoints: [CGPoint], liveColor: AnnotationColor?,
                     liveWidth: Double, dark: Bool) {
        var c = ctx
        c.scaleBy(x: scale, y: scale)
        let alpha = dark ? 0.35 : 0.45
        var hl = c
        if !dark { hl.blendMode = .multiply }
        for h in a.highlights {
            let color = Color(hexString: h.color.highlightHex) ?? .yellow
            switch h.anchor {
            case .pdfText(_, _, _, _, _, _, let quads):
                for q in quads { hl.fill(quadPath(q), with: .color(color.opacity(alpha))) }
                if !h.note.isEmpty, let q = quads.last, q.count == 8 {
                    let x = max(q[2], q[4]) + 2, y = min(q[5], q[7]) - 2
                    hl.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(color))
                }
            case .pdfRect(_, let r) where r.count == 4:
                hl.fill(Path(CGRect(x: r[0], y: r[1], width: r[2], height: r[3])), with: .color(color.opacity(alpha)))
            default: break
            }
        }
        if !a.markers.isEmpty {
            hl.withCGContext { cg in
                for m in a.markers { InkItems.renderer.draw(InkItems.items(id: m.id, style: m.style, blob: m.stroke), in: cg) }
            }
        }
        for (hit, current) in hits {
            for q in hit.quads {
                let p = quadPath(q)
                c.fill(p, with: .color(Color(hex: 0xF5A623).opacity(current ? 0.45 : 0.25)))
                c.stroke(p, with: .color(Color(hex: current ? 0xE07B00 : 0xF0A030)), lineWidth: (current ? 2 : 1.2) / scale)
            }
        }
        if !selection.isEmpty {
            let color = Color(hexString: selectionColor.highlightHex) ?? .yellow
            for q in selection { hl.fill(quadPath(q), with: .color(color.opacity(alpha))) }
        }
        if livePoints.count > 0, let liveColor {
            var path = Path()
            path.addLines(livePoints)
            if livePoints.count == 1 { path.addLine(to: CGPoint(x: livePoints[0].x + 0.1, y: livePoints[0].y)) }
            hl.stroke(path, with: .color((Color(hexString: liveColor.highlightHex) ?? .yellow).opacity(0.45)),
                      style: StrokeStyle(lineWidth: liveWidth, lineCap: .square, lineJoin: .round))
        }
    }

    static func quadPath(_ q: [Double]) -> Path {
        var p = Path()
        guard q.count == 8 else { return p }
        p.move(to: CGPoint(x: q[0], y: q[1]))
        p.addLine(to: CGPoint(x: q[2], y: q[3]))
        p.addLine(to: CGPoint(x: q[4], y: q[5]))
        p.addLine(to: CGPoint(x: q[6], y: q[7]))
        p.closeSubpath()
        return p
    }

    static func contains(_ q: [Double], _ pt: CGPoint) -> Bool {
        quadPath(q).boundingRect.insetBy(dx: -2, dy: -2).contains(pt)
    }
}

/// One PDF page with its overlay and the tools' input (docs/SPEC.md «Tools»). `size` is the page's on-screen size.
struct PDFPageView: View {
    @ObservedObject var reader: ReaderModel
    let cache: PageImageCache
    let page: Int
    let size: CGSize
    /// Paged mode: edge taps turn pages and drags swipe.
    var paged: Bool
    /// False for the turner's neighbouring pages: drawn, but without input.
    var interactive = true
    @Environment(\.pageTurner) private var turner
    #if os(macOS)
    /// The turner's offset when the drag began: the page moves under the mouse, so the drag's local translation is
    /// corrected by how far the page moved since.
    @State private var turnStartOffset: CGFloat?
    #endif
    @State private var dragStart: CGPoint?
    @State private var selection: [[Double]] = []
    @State private var selectionRange: Range<Int>?
    @State private var live: [CGPoint] = []
    @State private var erasePath: [(x: Double, y: Double)] = []
    @State private var rectStart: CGPoint?
    @State private var menuPoint: CGPoint = .zero
    @State private var movingSticky: (id: String, offset: CGSize)?
    @State private var linkCopy: String?
    @State private var hoverRibbon = false

    private var scale: CGFloat { size.width / max(reader.pageSize(page).width, 1) }

    var body: some View {
        let ann = reader.annotations(on: page)
        let hits = reader.hits(on: page)
        ZStack(alignment: .topLeading) {
            PageBitmap(cache: cache, page: page, size: size, dark: reader.darkPages)
                .accessibilityLabel("Página \(reader.pageLabel(page).dropFirst(3))")
                .accessibilityIdentifier(AXID.readerPage(page))
            #if os(iOS)
            if interactive { pageSurface }
            #endif
            Canvas { ctx, _ in
                PageOverlayPainter.draw(ctx, scale: scale, annotations: ann, hits: hits, selection: selection,
                                        selectionColor: reader.highlightColor, livePoints: live,
                                        liveColor: reader.effectiveTool == .marker && !reader.markerEraser ? reader.markerColor : nil,
                                        liveWidth: reader.markerWidth, dark: reader.darkPages)
                if let s = rectStart, let last = live.last {
                    let r = CGRect(x: min(s.x, last.x), y: min(s.y, last.y), width: abs(last.x - s.x), height: abs(last.y - s.y))
                    var c = ctx
                    c.scaleBy(x: scale, y: scale)
                    c.fill(Path(r), with: .color((Color(hexString: reader.highlightColor.highlightHex) ?? .yellow).opacity(0.4)))
                }
                if reader.effectiveTool == .marker && reader.markerEraser, let p = live.last {
                    var c = ctx
                    c.scaleBy(x: scale, y: scale)
                    c.stroke(Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)), with: .color(Theme.accent), lineWidth: 1 / scale)
                }
            }
            .id(reader.annotationRevision)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            stickyIcons(ann)
            ribbon(ann.bookmarked)
            Color.clear.frame(width: 1, height: 1).offset(x: menuPoint.x, y: menuPoint.y)
                .popover(isPresented: Binding(get: { reader.highlightMenu.map { id in ann.highlights.contains { $0.id == id } } ?? false },
                                              set: { if !$0 { reader.highlightMenu = nil } })) {
                    if let id = reader.highlightMenu, let h = ann.highlights.first(where: { $0.id == id }) {
                        HighlightMenu(reader: reader, highlight: h)
                    }
                }
                .popover(isPresented: Binding(get: { linkCopy != nil }, set: { if !$0 { linkCopy = nil } })) {
                    LinkPopover(url: linkCopy ?? "") { reader.app.services.copyText(linkCopy ?? ""); linkCopy = nil }
                }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        #if os(macOS)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { changed(PointerDrag($0)) }.onEnded { ended(PointerDrag($0)) })
        .onTapGesture(count: 2, coordinateSpace: .named(ZoomViewport.space)) { loc in
            if reader.effectiveTool == .hand { reader.toggleZoom(at: loc) }
        }
        #endif
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .cursorForTool(reader.effectiveTool)
    }

    // MARK: Pieces

    private func stickyIcons(_ ann: PageAnnotations) -> some View {
        let ps = reader.pageSize(page)
        let centers = StickyLayout.iconCenters(ann.stickies, pageWidth: ps.width, pageHeight: ps.height)
        return ForEach(ann.stickies, id: \.id) { s in
            if let c = centers[s.id] {
                let moving = movingSticky?.id == s.id ? movingSticky!.offset : .zero
                StickyIcon(note: s, open: Binding(get: { reader.openSticky == s.id }, set: { if !$0 { reader.closeSticky() } }), reader: reader)
                    .position(x: c.x * scale + moving.width, y: c.y * scale + moving.height)
                    .gesture(DragGesture(minimumDistance: 4)
                        .onChanged { v in movingSticky = (s.id, v.translation) }
                        .onEnded { v in
                            movingSticky = nil
                            let np = CGPoint(x: c.x + v.translation.width / scale, y: c.y + v.translation.height / scale)
                            reader.moveSticky(s.id, to: np)
                        })
                    .simultaneousGesture(TapGesture().onEnded { reader.openSticky = s.id })
            }
        }
    }

    /// The unbookmarked ribbon at rest: hidden on the Mac (it shows on hover); on touch screens, which have no hover, a
    /// faint outline while the bars are shown so the corner tap can be found (RFC «toque en la cinta de la esquina»).
    static func idleRibbonOpacity(chromeShown: Bool) -> Double {
        #if os(iOS)
        return chromeShown ? 0.18 : 0
        #else
        return 0
        #endif
    }

    private func ribbon(_ on: Bool) -> some View {
        Button { reader.focusedPage = page; reader.toggleBookmark() } label: {
            Image(systemName: on ? "bookmark.fill" : "bookmark")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(on ? Theme.accent : Color.black.opacity(hoverRibbon ? 0.35 : Self.idleRibbonOpacity(chromeShown: !reader.chromeHidden)))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoverRibbon = $0 }
        .offset(x: size.width - 48, y: -4)
        .accessibilityLabel(on ? "Quitar marcador" : "Marcar página")
        .accessibilityIdentifier(AXID.readerRibbon(page))
    }

    // MARK: Input

    private func pagePoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / scale, y: p.y / scale) }

    private func changed(_ v: PointerDrag) {
        let p = pagePoint(v.location)
        if dragStart == nil {
            dragStart = v.start
            reader.focusedPage = page
        }
        switch v.navigates ? .hand : reader.effectiveTool {
        case .hand:
            if let t = turnerForDrag {
                let motion = navigationDrag(v, t)
                if !motion.isTapLike || t.isDragging { t.dragChanged(translation: motion.translation.width) }
            }
        case .sticky:
            break
        case .highlight:
            guard let text = reader.positionedText(page), !text.isEmpty else {
                rectStart = rectStart ?? pagePoint(v.start)
                live = [p]
                return
            }
            let s = pagePoint(v.start)
            if let r = TextSelection.range(in: text, from: (s.x, s.y), to: (p.x, p.y)) {
                selectionRange = r
                selection = TextSelection.lineQuads(in: text, range: r)
            }
        case .marker:
            if reader.markerEraser {
                erasePath.append((p.x, p.y))
                live = [p]
            } else if !v.wetInk {
                live.append(p)
            }
        }
    }

    private func ended(_ v: PointerDrag) {
        defer {
            dragStart = nil; selection = []; selectionRange = nil; live = []; erasePath = []; rectStart = nil
        }
        let p = pagePoint(v.location)
        let isTap = v.isTap
        switch v.navigates ? .hand : reader.effectiveTool {
        case .hand:
            let motion = turnerForDrag.map { navigationDrag(v, $0) } ?? v
            if motion.isTap {
                turnerForDrag?.dragCancelled()
                tap(at: p, view: v.location)
            } else if let t = turnerForDrag {
                t.dragEnded(translation: motion.translation.width, velocity: v.velocity.width)
            } else if paged, reader.zoom <= 1.01 {
                let dx = v.translation.width
                let fling = (v.predictedEndTranslation.width - dx)
                if abs(dx) >= 40 || abs(fling) > 150 {
                    if dx < 0 { reader.next() } else { reader.previous() }
                }
            }
            #if os(macOS)
            turnStartOffset = nil
            #endif
        case .highlight:
            if isTap {
                tap(at: p, view: v.location)
            } else if let r = selectionRange {
                reader.addHighlight(page: page, range: r)
            } else if let s = rectStart {
                let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
                if r.width > 4 && r.height > 4 { reader.addRectHighlight(page: page, rect: r) }
            }
        case .marker:
            if reader.markerEraser {
                erasePath.append((p.x, p.y))
                reader.eraseMarkers(page: page, path: erasePath)
            } else if let ink = v.ink, !ink.isEmpty {
                reader.addMarker(page: page, points: ink)
            } else {
                var pts = live
                if pts.isEmpty { pts = [p] }
                reader.addMarker(page: page, points: pts.map { StrokePoint(x: Double(($0.x * 100).rounded() / 100), y: Double(($0.y * 100).rounded() / 100)) })
            }
        case .sticky:
            if isTap {
                if hitExisting(at: p, view: v.location) { return }
                reader.addSticky(page: page, at: p)
            }
        }
    }

    /// The turner takes this page's navigating drags (page-by-page at 100 %).
    private var turnerForDrag: PageTurner? {
        guard paged, interactive, reader.zoom <= 1.01, let t = turner, reader.turner === t else { return nil }
        return t
    }

    /// The drag's horizontal translation in a frame that does not move with the page (iPad: the touch surface already
    /// reports it so; Mac: the local translation plus how far the page moved since the drag began).
    private func navigationDrag(_ v: PointerDrag, _ t: PageTurner) -> PointerDrag {
        #if os(macOS)
        if turnStartOffset == nil { turnStartOffset = t.offset }
        return v.compensatingPageMotion(t.offset - (turnStartOffset ?? t.offset))
        #else
        return v
        #endif
    }

    /// Opens what is under a tap: a highlight's menu, a link; else edge taps turn and the centre toggles the chrome.
    private func tap(at p: CGPoint, view: CGPoint) {
        // With the panel open, hiding the bars can move a link, highlight or
        // spread boundary under the same finger. Give recovery priority.
        if reader.chromeHidden && reader.notes.visible && reader.notes.mode == .panel {
            reader.tapToggleChrome(showOnly: true)
            return
        }
        if hitExisting(at: p, view: view) { return }
        if reader.effectiveTool == .hand {
            for link in reader.links(page) where link.rect.count == 4 {
                let r = CGRect(x: link.rect[0], y: link.rect[1], width: link.rect[2], height: link.rect[3])
                if r.contains(p) {
                    switch link.target {
                    case .page(let n, _, let y): reader.jump(to: n, y: y.map { $0 / Double(reader.pageSize(n).height) })
                    case .uri(let u): menuPoint = view; linkCopy = u
                    case .unsupported: break
                    }
                    return
                }
            }
        }
        guard paged else {
            reader.tapToggleChrome()
            return
        }
        let fx = view.x / size.width
        if reader.spreadActive && reader.visiblePages.count == 2 {
            // In a spread the outer 18 % of each side turns.
            let isLeft = reader.visiblePages.first == page
            if isLeft && fx < 0.18 { reader.previous(); return }
            if !isLeft && fx > 0.82 { reader.next(); return }
        } else {
            if fx < 0.18 { reader.previous(); return }
            if fx > 0.82 { reader.next(); return }
        }
        reader.tapToggleChrome()
    }

    #if os(iOS)
    /// The iPad's input (docs/APP_NOTES.md «iPad»): the Pencil does what the tool says, the finger navigates (D29:
    /// unless «Anotar con el dedo»), palms are ignored (D28), two / three-finger taps undo / redo (D30).
    private var pageSurface: some View {
        let tool = reader.effectiveTool
        let wet = markerWet
        return TouchSurface(policy: SurfacePolicy(handTool: tool == .hand, fingerAnnotates: PadSettings.fingerAnnotates),
                            wet: wet, hover: hoverPreview(tool),
                            onEvent: { handle($0, wet: wet) },
                            onPinch: { m, state in reader.pinch(m, ended: state == .ended || state == .cancelled || state == .failed) })
            .accessibilityHidden(true)
    }

    private var markerWet: WetInkSpec? {
        guard reader.effectiveTool == .marker, !reader.markerEraser,
              let style = try? Annotations.markerStyle(color: reader.markerColor, width: reader.markerWidth) else { return nil }
        return WetInkSpec(style: style, scale: scale)
    }

    private func hoverPreview(_ tool: ReaderTool) -> HoverPreview? {
        switch tool {
        case .hand: return nil
        case .highlight: return .caret(color: reader.highlightColor.highlightHex, height: max(12, 12 * scale))
        case .marker:
            return reader.markerEraser ? .ring(diameter: 16 * scale) : .dot(color: reader.markerColor.highlightHex, diameter: reader.markerWidth * scale)
        case .sticky: return .sticky(color: reader.stickyColor.stickyIconHex)
        }
    }

    private func handle(_ e: SurfaceEvent, wet: WetInkSpec?) {
        switch e {
        case .began(let d), .changed(let d):
            changed(PointerDrag(d))
        case .ended(let d):
            if d.role == .navigate && d.tapCount == 2 {
                dragStart = nil
                reader.doubleTapZoom()
                return
            }
            var p = PointerDrag(d)
            if d.role == .tool, wet != nil { p.ink = TouchSurfaceView.inkPoints(d, wet: wet) }
            ended(p)
        case .cancelled:
            dragStart = nil; selection = []; selectionRange = nil; live = []; erasePath = []; rectStart = nil
            turner?.dragCancelled()
        case .multiTap(let n):
            if n == 2 { reader.undo() } else { reader.redo() }
        }
    }
    #endif

    private func hitExisting(at p: CGPoint, view: CGPoint) -> Bool {
        let ann = reader.annotations(on: page)
        for h in ann.highlights {
            var hit = false
            switch h.anchor {
            case .pdfText(_, _, _, _, _, _, let quads): hit = quads.contains { PageOverlayPainter.contains($0, p) }
            case .pdfRect(_, let r) where r.count == 4: hit = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).contains(p)
            default: break
            }
            if hit {
                menuPoint = view
                reader.highlightMenu = h.id
                return true
            }
        }
        return false
    }
}

extension View {
    @ViewBuilder func cursorForTool(_ tool: ReaderTool) -> some View {
        #if os(macOS)
        self.onHover { inside in
            guard inside else { NSCursor.arrow.set(); return }
            switch tool {
            case .hand: NSCursor.openHand.set()
            case .highlight: NSCursor.iBeam.set()
            case .marker, .sticky: NSCursor.crosshair.set()
            }
        }
        #else
        self
        #endif
    }
}

/// The 22 pt sticky icon (closed note) with its card popover.
struct StickyIcon: View {
    let note: StickyNote
    @Binding var open: Bool
    @ObservedObject var reader: ReaderModel

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color(hexString: note.color.stickyIconHex) ?? .yellow)
            .frame(width: 22, height: 22)
            .overlay(Image(systemName: note.strokes.isEmpty ? "text.alignleft" : "scribble").font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.55)))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .contentShape(Rectangle().inset(by: -8))
            .accessibilityElement()
            .accessibilityLabel(StickyLayout.accessibilityLabel(note))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open = true }
            .accessibilityIdentifier(AXID.stickyIcon(note.id))
            #if os(iOS)
            // iPad: the card is the page area's overlay, placed inside it (StickyCardOverlay), not a popover.
            .anchorPreference(key: StickyAnchorKey.self, value: .bounds) { open ? [note.id: $0] : [:] }
            #else
            .popover(isPresented: $open, arrowEdge: .trailing) {
                StickyCard(reader: reader, noteId: note.id)
            }
            #endif
    }
}

struct LinkPopover: View {
    let url: String
    var copy: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Enlace externo").font(AppFont.ui(13, .semibold))
            Text(url).font(AppFont.ui(12.5)).foregroundStyle(Theme.text2).textSelection(.enabled).lineLimit(4).frame(maxWidth: 320, alignment: .leading)
            Text("Lecturas no abre enlaces: no se conecta a internet.").font(AppFont.ui(11.5)).foregroundStyle(Theme.text2)
            Button("Copiar enlace", action: copy).buttonStyle(AccentButtonStyle(height: 32))
        }
        .padding(16)
    }
}

/// A highlight's menu: the 4 colors, «Nota», «Copiar», «Borrar».
struct HighlightMenu: View {
    @ObservedObject var reader: ReaderModel
    let highlight: Highlight
    @State private var note: String = ""
    @State private var editingNote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(AnnotationColor.allCases, id: \.self) { c in
                    Button { reader.recolorHighlight(highlight.id, c) } label: {
                        Circle().fill(Color(hexString: c.highlightHex) ?? .yellow).frame(width: 24, height: 24)
                            .overlay(Circle().strokeBorder(Theme.text, lineWidth: highlight.color == c ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(c.displayName)
                    .accessibilityAddTraits(highlight.color == c ? .isSelected : [])
                }
                Divider().frame(height: 22)
                Button { editingNote.toggle() } label: { Label("Nota", systemImage: "text.bubble") }.buttonStyle(.plain)
                Button { reader.app.services.copyText(highlight.text) } label: { Label("Copiar", systemImage: "doc.on.doc") }.buttonStyle(.plain)
                    .disabled(highlight.text.isEmpty)
                Button(role: .destructive) { reader.deleteHighlight(highlight.id) } label: { Label("Borrar", systemImage: "trash") }
                    .buttonStyle(.plain).foregroundStyle(Theme.danger)
            }
            .font(AppFont.ui(13))
            if editingNote || !highlight.note.isEmpty {
                TextField("Nota", text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...6)
                    .frame(width: 320)
                    .onSubmit { reader.setHighlightNote(highlight.id, note) }
                HStack {
                    Spacer()
                    Button("Guardar nota") { reader.setHighlightNote(highlight.id, note); editingNote = false }
                        .buttonStyle(AccentButtonStyle(height: 30))
                        .disabled(note == highlight.note)
                }
            }
        }
        .padding(14)
        .onAppear { note = highlight.note }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.highlightMenu)
    }
}
