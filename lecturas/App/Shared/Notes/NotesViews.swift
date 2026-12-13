import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// A sheet drawn with LibretaCore's renderer (same look as Libreta) and the sheet tools' input. `scale` = points on
/// screen per sheet point. In the calco, the paper is the tint at `paperOpacity` (ink stays opaque).
struct SheetCanvas: View {
    @ObservedObject var notes: NotesModel
    let scale: CGFloat
    var paperOpacity: Double? = nil
    /// The calco: a navigating gesture (finger) ended (page turns, edge taps), a Mano drag of the pencil moves the
    /// sheet (translation in view points; `true` when it ends), a pinch zooms page and sheet together.
    var onNavigate: ((PointerDrag) -> Void)? = nil
    var onHandDrag: ((CGSize, Bool) -> Void)? = nil
    var onPinch: ((CGFloat, Bool) -> Void)? = nil
    @State private var live: [CGPoint] = []
    @State private var textPoint: CGPoint?
    @State private var text = ""
    /// A Lazo drag in progress (sheet points): drawing a lasso, or moving / scaling the selection with a preview.
    @State private var lassoDrag: LassoDrag?

    enum LassoDrag {
        case draw
        case move(start: CGPoint, base: DisplayList?, items: [DisplayItem], delta: CGSize)
        case scale(start: CGPoint, base: DisplayList?, items: [DisplayItem], factor: CGFloat)
    }

    var body: some View {
        let size = notes.paperSize
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var c = ctx
                c.scaleBy(x: scale, y: scale)
                if let o = paperOpacity {
                    c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0xFFFDF7).opacity(o)))
                }
                if let list = previewBase ?? notes.displayList ?? notes.ghostDisplayList {
                    c.withCGContext { cg in InkItems.renderer.draw(list, in: cg, fillBackground: paperOpacity == nil) }
                } else if paperOpacity == nil {
                    c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                }
                drawLasso(&c)
                if live.count > 0, notes.tool.ink != nil {
                    var p = Path(); p.addLines(live)
                    if live.count == 1 { p.addLine(to: CGPoint(x: live[0].x + 0.1, y: live[0].y)) }
                    let col = Color(hexString: notes.tool == .highlighter && notes.color == "#1F2A44" ? "#F4C842" : notes.color) ?? .black
                    c.stroke(p, with: .color(notes.tool == .highlighter ? col.opacity(0.35) : col),
                             style: StrokeStyle(lineWidth: notes.inkWidth, lineCap: .round, lineJoin: .round))
                }
                if notes.tool == .eraser, let p = live.last {
                    c.stroke(Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16)), with: .color(Theme.accent), lineWidth: 1 / scale)
                }
            }
            .id(notes.revision)
            .frame(width: size.width * scale, height: size.height * scale)
            .onChange(of: live.isEmpty) { _, empty in if notes.inking == empty { notes.inking = !empty } }
            #if os(macOS)
            if notes.tool == .lasso, let b = notes.selectionBounds, lassoDrag == nil {
                SelectionBar(notes: notes)
                    .fixedSize()
                    .alignmentGuide(.leading) { _ in -min(max(0, b.minX * scale), max(0, size.width * scale - 190)) }
                    .alignmentGuide(.top) { d in
                        let above = b.minY * scale - d.height - 8
                        return -(above >= 0 ? above : min(b.maxY * scale + 8, size.height * scale - d.height))
                    }
            }
            #endif
            if let tp = textPoint {
                TextField("Texto", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16 * scale))
                    .frame(width: 220 * scale)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent))
                    .offset(x: tp.x * scale, y: tp.y * scale)
                    .onSubmit { commitText() }
            }
        }
        .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
        .contentShape(Rectangle())
        #if os(iOS)
        .overlay { if textPoint == nil { sheetSurface } }
        // The selection's buttons above the Pencil / finger surface.
        .overlay(alignment: .topLeading) {
            if notes.tool == .lasso, let b = notes.selectionBounds, lassoDrag == nil {
                SelectionBar(notes: notes)
                    .fixedSize()
                    .alignmentGuide(.leading) { _ in -min(max(0, b.minX * scale), max(0, size.width * scale - 190)) }
                    .alignmentGuide(.top) { d in
                        let above = b.minY * scale - d.height - 8
                        return -(above >= 0 ? above : min(b.maxY * scale + 8, size.height * scale - d.height))
                    }
            }
        }
        #else
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            guard notes.tool != .hand, notes.tool != .text else { return }
            let p = CGPoint(x: v.location.x / scale, y: v.location.y / scale)
            if notes.tool == .lasso { lassoChanged(start: CGPoint(x: v.startLocation.x / scale, y: v.startLocation.y / scale), at: p); return }
            live.append(p)
        }.onEnded { v in
            let pts = live
            live = []
            switch notes.tool {
            case .text:
                commitText()
                textPoint = CGPoint(x: v.location.x / scale, y: v.location.y / scale)
            case .eraser:
                notes.erase(pts.map { Point(Double($0.x), Double($0.y)) })
            case .lasso:
                lassoEnded(at: CGPoint(x: v.location.x / scale, y: v.location.y / scale), points: pts)
            case .hand: break
            default:
                notes.addStroke(pts.map { StrokePoint(x: (Double($0.x) * 100).rounded() / 100, y: (Double($0.y) * 100).rounded() / 100) })
            }
        })
        #endif
        .cursorForSheet(notes.tool)
        .accessibilityElement()
        .accessibilityLabel("Hoja de notas")
        .accessibilityIdentifier(AXID.notesCanvas)
    }

    private func commitText() {
        if let p = textPoint, !text.isEmpty { notes.addText(text, at: p) }
        text = ""
        textPoint = nil
    }

    // MARK: Lazo

    /// The sheet under a selection drag (without the selection).
    private var previewBase: DisplayList? {
        switch lassoDrag {
        case .move(_, let base, _, _)?, .scale(_, let base, _, _)?: return base
        default: return nil
        }
    }

    /// The scale handle (bottom-right corner of the selection), in sheet points.
    private func handleRect(_ b: CGRect) -> CGRect {
        let r = 14 / scale
        return CGRect(x: b.maxX - r, y: b.maxY - r, width: 2 * r, height: 2 * r)
    }

    /// The lasso being drawn, the selection's outline and handle, and the moved / scaled selection preview.
    private func drawLasso(_ c: inout GraphicsContext) {
        guard notes.tool == .lasso else { return }
        let accent = Theme.accent
        switch lassoDrag {
        case .draw?:
            if live.count > 1 {
                var p = Path(); p.addLines(live); p.closeSubpath()
                c.fill(p, with: .color(accent.opacity(0.08)))
                c.stroke(p, with: .color(accent), style: StrokeStyle(lineWidth: 1.2 / scale, dash: [5 / scale, 4 / scale]))
            }
        case .move(_, _, let items, let d)?:
            var m = c
            m.translateBy(x: d.width, y: d.height)
            m.withCGContext { cg in InkItems.renderer.draw(items, in: cg) }
            if let b = notes.selectionBounds { outline(&c, b.offsetBy(dx: d.width, dy: d.height)) }
        case .scale(_, _, let items, let k)?:
            guard let b = notes.selectionBounds else { return }
            var m = c
            m.translateBy(x: b.minX, y: b.minY)
            m.scaleBy(x: k, y: k)
            m.translateBy(x: -b.minX, y: -b.minY)
            m.withCGContext { cg in InkItems.renderer.draw(items, in: cg) }
            outline(&c, CGRect(x: b.minX, y: b.minY, width: b.width * k, height: b.height * k))
        case nil:
            if let b = notes.selectionBounds {
                outline(&c, b)
                let h = handleRect(b)
                c.fill(Path(ellipseIn: h.insetBy(dx: 4 / scale, dy: 4 / scale)), with: .color(.white))
                c.stroke(Path(ellipseIn: h.insetBy(dx: 4 / scale, dy: 4 / scale)), with: .color(accent), lineWidth: 1.5 / scale)
            }
        }
    }

    private func outline(_ c: inout GraphicsContext, _ r: CGRect) {
        c.stroke(Path(r.insetBy(dx: -4 / scale, dy: -4 / scale)), with: .color(Theme.accent),
                 style: StrokeStyle(lineWidth: 1.2 / scale, dash: [5 / scale, 4 / scale]))
    }

    /// A Lazo drag moved (sheet points): starting on the handle scales, inside the selection moves, elsewhere draws a
    /// new lasso.
    private func lassoChanged(start: CGPoint, at p: CGPoint) {
        if lassoDrag == nil {
            if let b = notes.selectionBounds, handleRect(b).contains(start) {
                let pv = notes.selectionPreview()
                lassoDrag = .scale(start: start, base: pv.base, items: pv.items, factor: 1)
            } else if let b = notes.selectionBounds, b.insetBy(dx: -6 / scale, dy: -6 / scale).contains(start) {
                let pv = notes.selectionPreview()
                lassoDrag = .move(start: start, base: pv.base, items: pv.items, delta: .zero)
            } else {
                notes.clearSelection()
                lassoDrag = .draw
                live = [start]
            }
        }
        switch lassoDrag {
        case .draw?: live.append(p)
        case .move(let s0, let base, let items, _)?:
            lassoDrag = .move(start: s0, base: base, items: items, delta: CGSize(width: p.x - s0.x, height: p.y - s0.y))
        case .scale(let s0, let base, let items, _)?:
            guard let b = notes.selectionBounds else { return }
            let w = max(b.width, 1), h = max(b.height, 1)
            let k = max(0.1, min(10, max((b.maxX + (p.x - s0.x) - b.minX) / w, (b.maxY + (p.y - s0.y) - b.minY) / h)))
            lassoDrag = .scale(start: s0, base: base, items: items, factor: k)
        case nil: break
        }
    }

    /// The end of a Lazo drag: select what the lasso surrounds, or apply the move / scale (one undo step). A tap
    /// outside the selection clears it.
    private func lassoEnded(at p: CGPoint, points: [CGPoint]) {
        let drag = lassoDrag
        lassoDrag = nil
        switch drag {
        case .draw?:
            let poly = live + [p]
            live = []
            notes.select(polygon: poly)
        case .move(_, _, _, let d)?:
            if abs(d.width) > 0.5 || abs(d.height) > 0.5 { notes.moveSelection(by: d) }
        case .scale(_, _, _, let k)?:
            notes.scaleSelection(k)
        case nil:
            notes.clearSelection()
        }
        _ = points
    }

    #if os(iOS)
    /// The iPad's input on a sheet: the Pencil writes with the sheet tool (Libreta's ink, wet stroke drawn by the
    /// surface), the finger scrolls the panel or, on the calco, turns the book's pages.
    private var sheetSurface: some View {
        let wet = notes.strokeStyle.map { WetInkSpec(style: $0, scale: scale) }
        let hover: HoverPreview? = {
            switch notes.tool {
            case .hand, .lasso: return nil
            case .eraser: return .ring(diameter: 16 * scale)
            case .text: return .caret(color: notes.color, height: 16 * scale)
            default: return .dot(color: notes.color, diameter: max(3, notes.inkWidth * scale))
            }
        }()
        return TouchSurface(policy: SurfacePolicy(handTool: notes.tool == .hand, fingerAnnotates: PadSettings.fingerAnnotates),
                            wet: wet, hover: hover,
                            onEvent: { handleSheet($0, wet: wet) },
                            onPinch: pinchHandler)
    }

    private var pinchHandler: ((CGFloat, UIGestureRecognizer.State) -> Void)? {
        guard let onPinch else { return nil }
        return { m, state in onPinch(m, state == .ended || state == .cancelled || state == .failed) }
    }

    private func handleSheet(_ e: SurfaceEvent, wet: WetInkSpec?) {
        switch e {
        case .began(let d), .changed(let d):
            if d.role == .navigate {
                if notes.tool == .hand, d.kind != .finger { onHandDrag?(PointerDrag(d).translation, false) }
                return
            }
            if notes.tool == .lasso {
                let pd = PointerDrag(d)
                lassoChanged(start: CGPoint(x: pd.start.x / scale, y: pd.start.y / scale), at: CGPoint(x: d.location.x / scale, y: d.location.y / scale))
                return
            }
            if notes.tool == .eraser { live.append(CGPoint(x: d.location.x / scale, y: d.location.y / scale)) }
            if notes.tool.ink != nil, !notes.inking { notes.inking = true }
        case .ended(let d):
            let pts = live
            live = []
            if notes.inking { notes.inking = false }
            if d.role == .navigate {
                if notes.tool == .hand, d.kind != .finger { onHandDrag?(PointerDrag(d).translation, true) } else { onNavigate?(PointerDrag(d)) }
                return
            }
            switch notes.tool {
            case .text:
                commitText()
                textPoint = CGPoint(x: d.location.x / scale, y: d.location.y / scale)
            case .eraser:
                notes.erase((pts + [CGPoint(x: d.location.x / scale, y: d.location.y / scale)]).map { Point(Double($0.x), Double($0.y)) })
            case .lasso:
                lassoEnded(at: CGPoint(x: d.location.x / scale, y: d.location.y / scale), points: pts)
            case .hand: break
            default:
                let ink = TouchSurfaceView.inkPoints(d, wet: wet)
                if !ink.isEmpty { notes.addStroke(ink) }
            }
        case .cancelled:
            live = []
            lassoDrag = nil
            if notes.inking { notes.inking = false }
            onHandDrag?(.zero, true)
        case .multiTap(let n):
            if n == 2 { notes.undo() } else { notes.redo() }
        }
    }
    #endif
}

extension View {
    @ViewBuilder func cursorForSheet(_ tool: SheetTool) -> some View {
        #if os(macOS)
        self.onHover { inside in
            guard inside else { NSCursor.arrow.set(); return }
            switch tool {
            case .hand: NSCursor.openHand.set()
            case .text: NSCursor.iBeam.set()
            default: NSCursor.crosshair.set()
            }
        }
        #else
        self
        #endif
    }
}

/// The Lazo selection's actions (docs/SPEC.md «Notes»): Color, Copiar, Duplicar, Eliminar; move and scale are
/// drags on the selection and its corner handle.
struct SelectionBar: View {
    @ObservedObject var notes: NotesModel

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(NotesModel.inkColors, id: \.hex) { c in Button(c.name) { notes.recolorSelection(c.hex) } }
            } label: { Image(systemName: "paintpalette").frame(width: 30, height: 28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Color")
                .accessibilityLabel("Color")
                .accessibilityIdentifier(AXID.lassoColor)
            button("doc.on.doc", "Copiar", AXID.lassoCopy) { notes.copySelection() }
            button("plus.square.on.square", "Duplicar", AXID.lassoDuplicate) { notes.duplicateSelection() }
            button("trash", "Eliminar", AXID.lassoDelete) { notes.deleteSelection() }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 4).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface).shadow(color: .black.opacity(0.18), radius: 4, y: 1))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.lassoBar)
    }

    private func button(_ symbol: String, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 30, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(label)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }
}

/// The sheet tools with Libreta's colors (panel header and calco row).
struct SheetToolPicker: View {
    @ObservedObject var notes: NotesModel
    var includeHand = false
    /// The ink colours behind one swatch button (a popover) instead of inline: narrow notes panels and calco rows.
    var collapsedColors = false
    @State private var showColors = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SheetTool.allCases.filter { includeHand || $0 != .hand }) { t in
                Button { notes.tool = t } label: {
                    Image(systemName: t.symbol).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(notes.tool == t ? Theme.accentText : Theme.text)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 8).fill(notes.tool == t ? Theme.accentSoft : .clear))
                }
                .buttonStyle(.plain)
                .help(t.label)
                .accessibilityLabel(t.label)
                .accessibilityAddTraits(notes.tool == t ? .isSelected : [])
                .accessibilityIdentifier(AXID.sheetTool(t.rawValue))
            }
            if notes.tool.ink != nil || notes.tool == .text {
                Rectangle().fill(Theme.border).frame(width: 1, height: 22).padding(.horizontal, 4)
                if collapsedColors {
                    Button { showColors = true } label: {
                        Circle().fill(Color(hexString: notes.color) ?? .black).frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Theme.text.opacity(0.35), lineWidth: 1))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color de la tinta")
                    .accessibilityValue(NotesModel.inkColors.first { $0.hex == notes.color }?.name ?? "")
                    .accessibilityIdentifier(AXID.sheetColors)
                    .popover(isPresented: $showColors) {
                        HStack(spacing: 14) { colorButtons(diameter: 28) }
                            .padding(16)
                            .presentationCompactAdaptation(.popover)
                    }
                } else {
                    colorButtons(diameter: 18)
                }
            }
        }
    }

    @ViewBuilder private func colorButtons(diameter: CGFloat) -> some View {
        ForEach(NotesModel.inkColors, id: \.hex) { c in
            Button { notes.color = c.hex; showColors = false } label: {
                Circle().fill(Color(hexString: c.hex) ?? .black).frame(width: diameter, height: diameter)
                    // A hairline so dark inks stay visible on the dark tool row.
                    .overlay(Circle().strokeBorder(Theme.text.opacity(0.28), lineWidth: 1))
                    .overlay(Circle().strokeBorder(Theme.text, lineWidth: notes.color == c.hex ? 2 : 0).padding(-3))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(c.name)
            .accessibilityAddTraits(notes.color == c.hex ? .isSelected : [])
        }
    }
}

/// The notes panel (mockup Reader, right side): header with Panel/Calco, the sheet's tools, «+ Hoja en p. 132», the
/// current sheet fit to the width, «Otras hojas de este libro», and the send footer.
struct NotesPanel: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    /// Below the page (iPad portrait, narrow windows): the writing area comes first (review round 3: the header, two
    /// option rows and the send footer left ~225 of 1180 pt to write on). The send actions move to the header («Enviar»
    /// and the ··· menu, with the caption), «+ Hoja en p. 47» joins the tool row, and there is no footer.
    var below = false
    /// The panel's width: under 360 pt (Slide Over) the header drops its «Notas» title so the controls stay inside.
    @State private var panelWidth: CGFloat = 400

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: panelWidth < 360 ? 6 : 8) {
                if panelWidth >= 360 { Text("Notas").font(AppFont.ui(15, .semibold)).lineLimit(1).fixedSize() }
                Spacer(minLength: 4)
                Segmented(options: [(NotesModel.Mode.panel, "Panel"), (.calco, "Calco")], selection: Binding(get: { notes.mode }, set: { m in
                    notes.mode = m
                    notes.reloadElements()
                    if m == .calco { notes.readerPageChanged() }
                }), ids: [.panel: AXID.notesModePanel, .calco: AXID.notesModeCalco])
                .frame(width: below ? 132 : 150)
                if below {
                    sendButton
                    sheetMenu
                }
                IconButton(systemName: "xmark", label: "Cerrar notas", size: 32) { notes.hide() }
            }
            .padding(.horizontal, below ? 10 : 14).frame(height: below ? 44 : 48)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelWidth = $0 }
            Divider()
            HStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    SheetToolPicker(notes: notes).fixedSize()
                    SheetToolPicker(notes: notes, collapsedColors: true).fixedSize()
                    ScrollView(.horizontal, showsIndicators: false) { SheetToolPicker(notes: notes, collapsedColors: true) }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if below {
                    ViewThatFits(in: .horizontal) {
                        newSheetButton(full: true)
                        newSheetButton(full: false)
                    }
                }
                IconButton(systemName: "arrow.uturn.backward", label: "Deshacer en la hoja", size: 30) { notes.undo() }.disabled(!notes.canUndo)
                IconButton(systemName: "arrow.uturn.forward", label: "Rehacer en la hoja", size: 30) { notes.redo() }.disabled(!notes.canRedo)
            }
            .padding(.horizontal, 10).frame(height: 44)
            Divider()
            GeometryReader { area in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !below {
                            HStack {
                                SectionCaption(text: notes.current == nil ? "Hoja nueva" : "Hoja actual")
                                Spacer()
                                newSheetButton(full: true)
                                sheetMenu
                            }
                            .frame(height: Self.captionHeight)
                        }
                        let fit = Self.sheetFit(available: area.size, paper: notes.paperSize, whole: fitWhole,
                                                caption: below ? 0 : Self.captionHeight)
                        SheetCanvas(notes: notes, scale: fit.scale)
                            .overlay(alignment: .topLeading) { referenceChip.padding(6) }
                            .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                            .frame(maxWidth: .infinity)
                        others
                    }
                    .padding(below ? Self.padding - 4 : Self.padding)
                }
            }
            .background(Theme.ground)
            if !below {
                Divider()
                footer
            }
        }
        .background(Theme.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.notesPanel)
        .alert("Notas", isPresented: Binding(get: { notes.message != nil }, set: { if !$0 { notes.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(notes.message ?? "") }
    }

    /// «+ Hoja en p. 132» (the chapter for EPUB); the short form is an icon.
    private var newSheetTitle: String {
        // EPUB: the reference a new sheet gets (the chip's own computation, review round 3: the two named different
        // sections).
        "Hoja en \(reader.epub == nil ? reader.pageLabel(reader.focusedPageInView) : (notes.currentReference.map { Format.chapterLabel($0.label).short } ?? "este capítulo"))"
    }

    private func newSheetButton(full: Bool) -> some View {
        Button { notes.newSheet() } label: {
            Group {
                if full {
                    Text("+ \(newSheetTitle)").lineLimit(1).fixedSize()
                } else {
                    Image(systemName: "doc.badge.plus").font(.system(size: 15, weight: .medium)).frame(width: 30, height: 30)
                }
            }
            .font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Nueva \(newSheetTitle.prefix(1).lowercased() + newSheetTitle.dropFirst())")
        .accessibilityLabel("Nueva \(newSheetTitle.prefix(1).lowercased() + newSheetTitle.dropFirst())")
        .accessibilityIdentifier(AXID.notesNewSheet)
    }

    /// The compact panel's «Enviar»: the changed sheets to Libreta (the footer's main button).
    private var sendButton: some View {
        Button { notes.send(.changed) } label: {
            ViewThatFits(in: .horizontal) {
                Label("Enviar", systemImage: "paperplane").labelStyle(.titleAndIcon).lineLimit(1).fixedSize()
                Image(systemName: "paperplane")
            }
            .font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.accent)
            .padding(.horizontal, 8).frame(height: 30)
            .background(Capsule().fill(Theme.accentSoft))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .layoutPriority(-1)
        .help(notes.caption)
        .accessibilityLabel("Enviar notas a Libreta")
        .accessibilityHint(notes.caption)
        .accessibilityIdentifier(AXID.notesSend)
    }

    static let padding: CGFloat = 14
    static let captionHeight: CGFloat = 28

    /// The sheet's size in the panel (review round 2: it used a stale 360 pt width, so most of a portrait sheet could
    /// not be reached). Fit to the width (default): the whole sheet at the panel's width, scrolling down to its foot.
    /// «Ver la hoja entera»: the whole sheet in the visible area (width or height, whichever is tighter), centred.
    static func sheetFit(available: CGSize, paper: CGSize, whole: Bool, caption: CGFloat = captionHeight) -> (scale: CGFloat, size: CGSize) {
        let w = max(available.width - 2 * padding, 40)
        let pw = max(paper.width, 1), ph = max(paper.height, 1)
        var s = w / pw
        if whole {
            let h = max(available.height - 2 * padding - (caption > 0 ? caption + 12 : 0), 80)
            s = min(s, h / ph)
        }
        return (s, CGSize(width: (pw * s).rounded(.down), height: (ph * s).rounded(.down)))
    }

    @AppStorage("notes.fitWhole", store: AppDefaults.store) private var fitWhole = false

    private var referenceChip: some View {
        Group {
            if let label = notes.referenceLabel {
                Button { notes.goToReference() } label: {
                    Text("\(Format.chapterLabel(label).short) · ir").font(AppFont.ui(11, .semibold)).foregroundStyle(Theme.accentText)
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(Capsule().fill(Theme.accentSoft))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXID.notesRefChip)
            }
        }
    }

    private var sheetMenu: some View {
        Menu {
            if below {
                Section(notes.caption) {
                    Button("Enviar notas a Libreta") { notes.send(.changed) }
                    Button("Solo esta hoja") { if let c = notes.current { notes.send(.sheets([c.pageId])) } }
                        .disabled(notes.current == nil)
                }
            }
            ForEach(NotesNotebook.Paper.allCases, id: \.self) { p in Button(p.displayName) { notes.setPaper(p) } }
            Divider()
            Toggle("Ver la hoja entera", isOn: $fitWhole)
            Divider()
            Button("Pegar") { notes.paste() }.disabled(!notes.canPaste)
            if let c = notes.current {
                Divider()
                if !below { Button("Enviar a Libreta") { notes.send(.sheets([c.pageId])) } }
                Button("Borrar hoja", role: .destructive) { notes.delete(c) }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 30, height: 30).contentShape(Rectangle())
        }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Opciones de la hoja")
            .accessibilityIdentifier(AXID.notesMenu)
    }

    @ViewBuilder private var others: some View {
        let list = notes.sheets.filter { $0.pageId != notes.current?.pageId }
        if !list.isEmpty {
            SectionCaption(text: "Otras hojas de este libro", trailing: "\(notes.sheets.count)")
            ForEach(nearest(list), id: \.pageId) { s in
                Button { notes.select(s) } label: {
                    HStack {
                        Image(systemName: "doc.text").foregroundStyle(Theme.text2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.refLabel.isEmpty ? "Sin referencia" : s.refLabel).font(AppFont.ui(13, .medium)).foregroundStyle(Theme.text)
                            Text(badge(s)).font(AppFont.ui(11.5)).foregroundStyle(Theme.text2)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Enviar a Libreta") { notes.send(.sheets([s.pageId])) }
                    Button("Borrar", role: .destructive) { notes.delete(s) }
                }
            }
        }
    }

    private func nearest(_ list: [Sheet]) -> [Sheet] {
        let pos = notes.currentReference?.position ?? 0
        return Array(list.sorted { abs($0.position - pos) < abs($1.position - pos) }.prefix(3)).sorted { $0.position < $1.position }
    }

    private func badge(_ s: Sheet) -> String {
        switch notes.sendState(s) {
        case .sent: return "Enviada"
        case .changed: return "Cambiada desde el envío"
        case .never: return "Sin enviar"
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Enviar notas a Libreta") { notes.send(.changed) }
                    .buttonStyle(AccentButtonStyle(height: 34))
                    .accessibilityIdentifier(AXID.notesSend)
                Button("Solo esta hoja") { if let c = notes.current { notes.send(.sheets([c.pageId])) } }
                    .buttonStyle(BorderedButtonStyle(height: 34))
                    .disabled(notes.current == nil)
                    .accessibilityIdentifier(AXID.notesSendOne)
            }
            Text(notes.caption).font(AppFont.ui(11.5)).foregroundStyle(Theme.text2).lineLimit(2)
                .accessibilityIdentifier(AXID.notesCaption)
        }
        .padding(14)
    }
}

/// The calco over the page (D35, D36): the sheet scaled like the page, paper at the chosen opacity, dashed accent
/// border, the header chip «Calco · p. 847» with Opacidad, Panel and Ocultar calco.
struct CalcoOverlay: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    let pageSize: CGSize
    let shown: CGSize
    @State private var drag: CGSize = .zero

    var body: some View {
        if !notes.calcoHidden {
            let sheet = notes.paperSize
            // A sheet of the page's size overlays 1:1; else it is fitted to the page width.
            let s = shown.width / max(sheet.width, 1) * (abs(sheet.width - pageSize.width) < 1 ? 1 : 1)
            let offset = CGSize(width: (notes.current?.calcoDX ?? 0) * s + drag.width, height: (notes.current?.calcoDY ?? 0) * s + drag.height)
            ZStack(alignment: .topLeading) {
                #if os(iOS)
                SheetCanvas(notes: notes, scale: s, paperOpacity: notes.calcoOpacity,
                            onNavigate: { navigate($0) },
                            onHandDrag: { t, ended in
                                if ended { if t != .zero { moved(t, scale: s) }; drag = .zero } else { drag = t }
                            },
                            onPinch: { m, ended in reader.pinch(m, ended: ended) })
                    .overlay(Rectangle().strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])).allowsHitTesting(false))
                    .offset(offset)
                #else
                SheetCanvas(notes: notes, scale: s, paperOpacity: notes.calcoOpacity)
                    .overlay(Rectangle().strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                    .offset(offset)
                    .simultaneousGesture(notes.tool == .hand ? DragGesture().onChanged { v in drag = v.translation }.onEnded { v in
                        drag = .zero
                        moved(v.translation, scale: s)
                    } : nil)
                #endif
                chip.padding(8)
                    .opacity(notes.inking ? 0.12 : 1)
                    .allowsHitTesting(!notes.inking)
                    .animation(.easeOut(duration: 0.18), value: notes.inking)
            }
            .frame(width: shown.width, height: shown.height, alignment: .topLeading)
            .clipped()
        }
    }

    /// The end of a Mano drag of the sheet: the offset in page points, snapped to 0 within 8 pt (D36).
    private func moved(_ t: CGSize, scale s: CGFloat) {
        var dx = t.width / s, dy = t.height / s
        let tx = (notes.current?.calcoDX ?? 0) + dx, ty = (notes.current?.calcoDY ?? 0) + dy
        if abs(tx) < NotesNotebook.calcoSnap { dx -= tx }
        if abs(ty) < NotesNotebook.calcoSnap { dy -= ty }
        notes.moveCalco(by: CGSize(width: dx, height: dy))
    }

    /// The finger on the calco turns the book's pages (D35): swipes and edge taps; the centre toggles the chrome.
    private func navigate(_ d: PointerDrag) {
        if d.isTap {
            if d.tapCount == 2 { reader.doubleTapZoom(); return }
            let fx = d.location.x / max(shown.width, 1)
            if fx < 0.18 { reader.previous() } else if fx > 0.82 { reader.next() } else { reader.tapToggleChrome() }
        } else if reader.zoom <= 1.01, abs(d.translation.width) >= 40 || abs(d.predictedEndTranslation.width - d.translation.width) > 150 {
            if d.translation.width < 0 { reader.next() } else { reader.previous() }
        }
    }

    /// The chip on one line: without «Opacidad» and with a shorter slider when the page is narrow (review round 2: it
    /// wrapped over the running head).
    private var chip: some View {
        ViewThatFits(in: .horizontal) {
            chipContent(full: true)
            chipContent(full: false)
            // A narrow page (Slide Over): the opacity is in the ··· menu.
            chipContent(full: false, slider: false)
        }
        .frame(maxWidth: max(shown.width - 16, 120), alignment: .leading)
    }

    private func chipContent(full: Bool, slider: Bool = true) -> some View {
        HStack(spacing: 8) {
            Text("Calco · \(notes.referenceLabel ?? "sin referencia")").font(AppFont.ui(12, .semibold)).foregroundStyle(Color.white)
                .lineLimit(1).fixedSize()
                .accessibilityIdentifier(AXID.calcoChip)
            if full {
                Text("Opacidad").font(AppFont.ui(11, .medium)).foregroundStyle(Color.white.opacity(0.85)).fixedSize()
                    .accessibilityHidden(true)
            }
            if slider {
                Slider(value: $notes.calcoOpacity, in: 0.1...0.9).frame(width: full ? 90 : 64).controlSize(.mini)
                    .tint(Color.white)
                    .accessibilityLabel("Opacidad")
            }
            Button { notes.mode = .panel; notes.reloadElements() } label: {
                Text("Panel").font(AppFont.ui(11.5, .semibold)).foregroundStyle(Color.white).fixedSize()
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().strokeBorder(Color.white.opacity(0.7)))
            }
            .buttonStyle(.plain)
            .help("Volver al panel de notas")
            .accessibilityLabel("Panel")
            .accessibilityIdentifier(AXID.calcoPanel)
            Menu {
                Button("Alinear con la página") { notes.alignCalco() }
                Button("Nueva hoja") { notes.newSheet() }
                if !slider {
                    Picker("Opacidad", selection: Binding(get: { (notes.calcoOpacity * 10).rounded() / 10 }, set: { notes.calcoOpacity = $0 })) {
                        ForEach([0.3, 0.5, 0.7, 0.9], id: \.self) { v in Text("\(Int(v * 100)) %").tag(v) }
                    }
                }
                Button("Ocultar calco") { notes.hide() }
            } label: { Image(systemName: "ellipsis").foregroundStyle(Color.white) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Opciones del calco")
            Button { notes.hide() } label: { Image(systemName: "eye.slash").foregroundStyle(Color.white) }
                .buttonStyle(.plain)
                .accessibilityLabel("Ocultar calco")
                .accessibilityIdentifier(AXID.calcoHide)
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Capsule().fill(Theme.accent.opacity(0.92)))
        .fixedSize()
    }
}

/// The calco's tool row (D35): Mano, the sheet tools and colors, «Nueva hoja en p. 847». Narrower rows collapse the
/// colours into one swatch, then drop «Nueva hoja» (it stays in the calco chip's ··· menu).
struct CalcoToolRow: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    var density: ToolRow.Density = .full

    var body: some View {
        HStack(spacing: 10) {
            SheetToolPicker(notes: notes, includeHand: true, collapsedColors: density != .full)
            if density != .icons {
                Button("Nueva hoja en \(reader.epub == nil ? reader.pageLabel(reader.focusedPageInView) : "este capítulo")") { notes.newSheet() }
                    .buttonStyle(.plain).font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.accent)
                    .lineLimit(1).fixedSize()
                    .accessibilityIdentifier(AXID.calcoNewSheet)
            }
        }
    }
}

/// The left side panel: Índice, Marcadores, Resaltados, Notas · n.
struct SidePanel: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    /// The reader's page bitmaps (a PDF without an outline shows a grid of page thumbnails).
    let cache: PageImageCache?
    /// Presented as a sheet (compact width): a «Listo» row on top, since a sheet's swipe is not discoverable.
    var asSheet = false
    @State private var expanded: Set<String> = []

    init(reader: ReaderModel, cache: PageImageCache? = nil, asSheet: Bool = false) {
        self.reader = reader
        self.cache = cache
        self.asSheet = asSheet
        notes = reader.notes
    }

    private func panelTab(_ tab: ReaderPanelTab, _ title: String, _ symbol: String) -> some View {
        let on = reader.panelTab == tab
        return Button { reader.panelTab = tab } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                Text(title).font(AppFont.ui(10.5, on ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(on ? Theme.accentText : Theme.text2)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Theme.paper : Color.clear)
                .shadow(color: .black.opacity(on ? 0.1 : 0), radius: 1, y: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(AXID.panelTab(tab.rawValue))
    }

    /// The thumbnail grid replaces the outline (PDF without one).
    private var showsThumbnails: Bool { reader.panelTab == .indice && reader.outline.isEmpty && reader.pdf != nil && cache != nil }

    var body: some View {
        VStack(spacing: 0) {
            if asSheet {
                HStack {
                    Text(reader.book.title).font(AppFont.ui(13, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Listo") { reader.panelVisible = false }
                        .font(AppFont.ui(14, .semibold))
                        .frame(minWidth: Adaptive.minHit, minHeight: Adaptive.minHit)
                        .accessibilityIdentifier(AXID.panelClose)
                }
                .padding(.horizontal, 14).padding(.top, 6)
            }
            // Icon tabs with a short caption: the four fit the 300 pt panel whole (review round 2: a segmented
            // control cut them to «Marcad…», «Resalta…»).
            HStack(spacing: 2) {
                panelTab(.indice, "Índice", "list.bullet")
                panelTab(.marcadores, "Marcadores", "bookmark")
                panelTab(.resaltados, "Resaltados", "highlighter")
                panelTab(.notas, notes.sheets.isEmpty ? "Notas" : "Notas · \(notes.sheets.count)", "note.text")
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.chip))
            .padding(.horizontal, 10).padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AXID.panelTabs)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        switch reader.panelTab {
                        case .indice: toc
                        case .marcadores: bookmarksList
                        case .resaltados: highlightsList
                        case .notas: sheetsList
                        }
                    }
                    .padding(10)
                }
                .onAppear { scrollToCurrentThumbnail(proxy) }
                .onChange(of: reader.panelTab) { _, _ in scrollToCurrentThumbnail(proxy) }
            }
            if reader.panelTab == .indice && !reader.outline.isEmpty {
                Text(reader.epub == nil ? "Del esquema del PDF · tocá para saltar" : "Del índice del EPUB · tocá para saltar")
                    .font(AppFont.ui(11.5)).foregroundStyle(Theme.text2).padding(10)
            }
        }
        .background(Theme.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.sidePanel)
        .onAppear { refreshNotes() }
    }

    private func refreshNotes() { notes.refresh() }

    private var currentPath: [Int]? {
        if let e = reader.epub, let loc = e.locator { return BookOutline.current(reader.outline, at: loc) }
        return BookOutline.current(reader.outline, at: .pdf(page: reader.focusedPageInView, y: nil))
    }

    private func scrollToCurrentThumbnail(_ proxy: ScrollViewProxy) {
        guard showsThumbnails else { return }
        let p = reader.focusedPageInView
        DispatchQueue.main.async { proxy.scrollTo(Self.thumbnailId(p), anchor: .center) }
    }

    static func thumbnailId(_ page: Int) -> String { "thumb-\(page)" }

    /// Every page of the book gets a thumbnail (review round 1: a text list stopped at p. 400).
    static func thumbnailPages(pageCount: Int) -> ClosedRange<Int> { 1...max(pageCount, 1) }

    @ViewBuilder private var toc: some View {
        if reader.outline.isEmpty {
            Text("Este libro no trae índice").font(AppFont.ui(13)).foregroundStyle(Theme.text2).padding(.vertical, 8)
            if let pdf = reader.pdf, let cache {
                // Every page as a thumbnail (docs/SPEC.md «Reader» Índice: a book without an outline).
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76, maximum: 120), spacing: 10)], spacing: 12) {
                    ForEach(Self.thumbnailPages(pageCount: pdf.pageCount), id: \.self) { p in
                        PageThumbnail(reader: reader, cache: cache, page: p, current: reader.visiblePages.contains(p))
                            .id(Self.thumbnailId(p))
                    }
                }
                .padding(.top, 4)
            } else if let e = reader.epub {
                ForEach(Array(e.epub.spineSections().enumerated()), id: \.offset) { _, s in tocRow(s, path: [], current: false) }
            }
        } else {
            let cur = currentPath ?? []
            ForEach(Array(reader.outline.enumerated()), id: \.offset) { i, e in
                tocTree(e, path: [i], current: cur)
            }
        }
    }

    private func tocTree(_ e: OutlineEntry, path: [Int], current: [Int]) -> AnyView {
        let key = path.map(String.init).joined(separator: ".")
        let onBranch = current.starts(with: path)
        let open = expanded.contains(key) || onBranch
        let isSection = path.count == 1 && e.children.contains { !$0.children.isEmpty }
        return AnyView(VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if !e.children.isEmpty {
                    Button { if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) } } label: {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).frame(width: 14)
                    }.buttonStyle(.plain).foregroundStyle(Theme.text2)
                    .accessibilityLabel(open ? "Ocultar «\(e.title)»" : "Mostrar «\(e.title)»")
                    .accessibilityIdentifier(AXID.tocToggle(e.title))
                } else {
                    Spacer().frame(width: 14)
                }
                if isSection {
                    Button { if let t = e.target { reader.open(t) } } label: {
                        Text(e.title.uppercased()).font(AppFont.ui(11, .semibold)).foregroundStyle(Theme.text2).tracking(0.5).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }.buttonStyle(.plain)
                    .accessibilityLabel(e.title)
                    .accessibilityIdentifier(AXID.tocEntry(e.title))
                } else {
                    tocRow(e, path: path, current: path == current)
                }
            }
            .padding(.leading, CGFloat(path.count - 1) * 14)
            if open {
                ForEach(Array(e.children.enumerated()), id: \.offset) { j, c in tocTree(c, path: path + [j], current: current) }
            }
        })
    }

    private func tocRow(_ e: OutlineEntry, path: [Int], current: Bool) -> some View {
        Button { if let t = e.target { reader.open(t) } } label: {
            HStack {
                Text(e.title).font(AppFont.ui(13, current ? .semibold : .regular)).foregroundStyle(e.target == nil ? Theme.text2 : Theme.text)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer()
                if case .pdf(let p, _, _)? = e.target { Text(reader.pageLabel(p).replacingOccurrences(of: "p. ", with: "")).font(AppFont.ui(12)).foregroundStyle(Theme.text2) }
                if e.target == nil { Text("Sin destino").font(AppFont.ui(11)).foregroundStyle(Theme.text2) }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(current ? Theme.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(e.target == nil)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(AXID.tocEntry(e.title))
    }

    @ViewBuilder private var bookmarksList: some View {
        if reader.bookmarks.isEmpty {
            Text("Todavía no marcaste páginas. ⌘D marca la página actual.").font(AppFont.ui(13)).foregroundStyle(Theme.text2).padding(.vertical, 8)
        }
        ForEach(reader.bookmarks, id: \.id) { b in
            Button { reader.open(b.locator) } label: {
                HStack {
                    Image(systemName: "bookmark.fill").foregroundStyle(Theme.accent)
                    Text(b.name.isEmpty ? label(b.locator) : b.name).font(AppFont.ui(13)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(label(b.locator)).font(AppFont.ui(12)).foregroundStyle(Theme.text2)
                }
                .padding(8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { Button("Borrar", role: .destructive) { reader.deleteBookmark(b.id) } }
        }
    }

    @ViewBuilder private var highlightsList: some View {
        if reader.highlights.isEmpty && reader.stickies.isEmpty {
            Text("Sin resaltados ni notas adhesivas").font(AppFont.ui(13)).foregroundStyle(Theme.text2).padding(.vertical, 8)
        }
        ForEach(reader.highlights, id: \.id) { h in
            Button { open(h) } label: {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(hexString: h.color.highlightHex) ?? .yellow).frame(width: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(h.text.isEmpty ? "Zona marcada" : h.text).font(AppFont.serif(13.5, .regular)).foregroundStyle(Theme.text).lineLimit(3)
                        if !h.note.isEmpty { Text(h.note).font(AppFont.ui(12)).foregroundStyle(Theme.text2).lineLimit(2) }
                        Text(label(h.anchor)).font(AppFont.ui(11.5)).foregroundStyle(Theme.text2)
                    }
                    Spacer()
                }
                .padding(8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(h.color.displayName): \(h.text)")
            .contextMenu {
                ForEach(AnnotationColor.allCases, id: \.self) { c in Button(c.displayName) { reader.recolorHighlight(h.id, c) } }
                Button("Borrar", role: .destructive) { reader.deleteHighlight(h.id) }
            }
        }
        ForEach(reader.stickies, id: \.id) { s in
            Button {
                if let p = s.anchor["page"]?.intValue { reader.jump(to: p) }
                reader.openSticky = s.id
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(Color(hexString: s.color.stickyIconHex) ?? .yellow).frame(width: 14, height: 14)
                    Text(StickyLayout.accessibilityLabel(s)).font(AppFont.ui(13)).foregroundStyle(Theme.text).lineLimit(2)
                    Spacer()
                    if let p = s.anchor["page"]?.intValue { Text(reader.pageLabel(p)).font(AppFont.ui(12)).foregroundStyle(Theme.text2) }
                }
                .padding(8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { Button("Borrar", role: .destructive) { reader.deleteSticky(s.id) } }
        }
    }

    @ViewBuilder private var sheetsList: some View {
        if notes.sheets.isEmpty {
            Text("Todavía no hay hojas. Abrí «Notas» para escribir junto al libro.").font(AppFont.ui(13)).foregroundStyle(Theme.text2).padding(.vertical, 8)
        }
        ForEach(notes.sheets, id: \.pageId) { s in
            Button { if !notes.visible { notes.show() }; notes.select(s) } label: {
                HStack {
                    Image(systemName: "doc.text").foregroundStyle(Theme.text2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.refLabel.isEmpty ? "Sin referencia" : s.refLabel).font(AppFont.ui(13, .medium)).foregroundStyle(Theme.text)
                        Text(Format.date(s.createdAt, timeZone: .current)).font(AppFont.ui(11.5)).foregroundStyle(Theme.text2)
                    }
                    Spacer()
                    let st = notes.sendState(s)
                    Text(st == .sent ? "Enviada" : st == .changed ? "Cambiada desde el envío" : "")
                        .font(AppFont.ui(11)).foregroundStyle(st == .sent ? Color.green : Color.orange)
                }
                .padding(8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Enviar a Libreta") { notes.send(.sheets([s.pageId])) }
                Button("Borrar", role: .destructive) { notes.delete(s) }
            }
        }
        if !notes.sheets.isEmpty {
            Button("Notas como PDF…") { Task { try? await ExportActions.notesPDF(app: reader.app, book: reader.book) } }
                .buttonStyle(.plain).foregroundStyle(Theme.accent).font(AppFont.ui(12.5, .medium)).padding(.top, 8)
        }
    }

    private func label(_ loc: Locator) -> String {
        switch loc {
        case .pdf(let p, _): return reader.pageLabel(p)
        case .epub:
            return BookOutline.chapter(reader.outline, at: loc).map { Format.chapterLabel($0.title).short } ?? Format.epubPosition(chapterShort: nil, progression: loc.position / 1e6)
        }
    }

    private func label(_ a: HighlightAnchor) -> String {
        if let p = a.page { return reader.pageLabel(p) }
        if case .epub(let s, let start, _, _, _, _) = a {
            return label(.epub(spine: s, path: start.path, offset: start.offset, progression: 0))
        }
        return ""
    }

    private func open(_ h: HighlightAnchor) {
        switch h {
        case .pdfText(let p, _, _, _, _, _, let q): reader.jump(to: p, y: q.first.map { $0[1] / Double(reader.pageSize(p).height) })
        case .pdfRect(let p, _): reader.jump(to: p)
        case .epub(let s, let a, _, _, _, _): reader.epub?.go(to: .epub(spine: s, path: a.path, offset: a.offset, progression: 0), jump: true)
        }
    }

    private func open(_ h: Highlight) { open(h.anchor) }
}

/// One page of the thumbnail grid (Índice of a PDF without an outline): the page at thumbnail size, its label, the
/// pages on screen marked.
struct PageThumbnail: View {
    @ObservedObject var reader: ReaderModel
    let cache: PageImageCache
    let page: Int
    let current: Bool

    var body: some View {
        let ps = reader.pageSize(page)
        let w: CGFloat = 76
        let h = min(w * ps.height / max(ps.width, 1), 160).rounded()
        Button { reader.jump(to: page) } label: {
            VStack(spacing: 4) {
                PageBitmap(cache: cache, page: page, size: CGSize(width: w, height: h), dark: reader.darkPages, thumbnail: true)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(current ? Theme.accent : Theme.border, lineWidth: current ? 2.5 : 1))
                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                Text(reader.pageLabel(page).replacingOccurrences(of: "p. ", with: ""))
                    .font(AppFont.ui(11, current ? .semibold : .regular))
                    .foregroundStyle(current ? Theme.accentText : Theme.text2)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Página \(reader.pageLabel(page).replacingOccurrences(of: "p. ", with: ""))")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(AXID.tocThumbnail(page))
    }
}
