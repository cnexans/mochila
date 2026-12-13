import LecturasCore
@_spi(Lecturas) import LibretaCore
import SwiftUI

/// Top bar (56 pt): «‹ Biblioteca», title over «section · p. 132 de 412», Índice, Buscar, Marcar página, Enviar página,
/// Notas, Más opciones.
struct ReaderTopBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var reader: ReaderModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    #else
    private let compact = false
    #endif

    var body: some View {
        HStack(spacing: compact ? 2 : 6) {
            Button { app.closeReader() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: compact ? 17 : 13, weight: .semibold))
                    if !compact { Text("Biblioteca").font(AppFont.ui(14, .medium)) }
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8).frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Volver a la biblioteca")
            .accessibilityIdentifier(AXID.readerBack)
            Spacer(minLength: 12)
            VStack(spacing: 1) {
                Text(reader.book.title).font(AppFont.ui(14, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    .accessibilityIdentifier(AXID.readerTitle)
                Button { reader.showGoTo = true } label: {
                    Text(reader.locationLine)
                        .font(AppFont.ui(12)).foregroundStyle(Theme.text2).lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Ir a la página… (⌘L)")
                .accessibilityLabel("Ubicación: \(reader.locationLabel). Ir a la página")
                .accessibilityIdentifier(AXID.readerLocation)
            }
            .frame(maxWidth: 520)
            Spacer(minLength: 12)
            IconButton(systemName: "list.bullet", label: "Índice", active: reader.panelVisible) { reader.panelVisible.toggle() }
                .accessibilityIdentifier(AXID.readerTOC)
            IconButton(systemName: "magnifyingglass", label: "Buscar en el libro", active: reader.showSearch) { reader.showSearch.toggle() }
                .accessibilityIdentifier(AXID.readerSearch)
                .popover(isPresented: $reader.showSearch, arrowEdge: .bottom) { InBookSearchView(reader: reader) }
            if !compact {
                // D23: on compact widths these two go to «Más opciones».
                IconButton(systemName: reader.isBookmarked ? "bookmark.fill" : "bookmark", label: reader.isBookmarked ? "Quitar marcador" : "Marcar página",
                           active: reader.isBookmarked) { reader.toggleBookmark() }
                    .accessibilityIdentifier(AXID.readerBookmark)
                IconButton(systemName: "arrow.up.doc", label: "Enviar página actual a Libreta") { reader.sendCurrentPage() }
                    .accessibilityIdentifier(AXID.readerSendPage)
            }
            IconButton(systemName: "note.text", label: "Notas", active: reader.notes.visible) { reader.notes.toggle() }
                .accessibilityIdentifier(AXID.readerNotes)
            MoreMenu(reader: reader, compact: compact)
        }
        .padding(.horizontal, 12)
        .padding(.leading, Theme.titlebarLeading)
        .frame(height: 56)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

struct MoreMenu: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var reader: ReaderModel
    var compact = false

    var body: some View {
        Menu {
            if compact {
                Button(reader.isBookmarked ? "Quitar marcador" : "Marcar página") { reader.toggleBookmark() }
                Button("Enviar página actual a Libreta") { reader.sendCurrentPage() }
                Divider()
            }
            Button("Ir a la página…") { reader.showGoTo = true }
            if reader.epub != nil {
                Button("Texto (Aa)…") { reader.showTextSettings = true }
            } else {
                Toggle("Scroll continuo", isOn: $reader.continuous)
                Toggle("Dos páginas en horizontal", isOn: $reader.twoPages)
                Toggle("Página oscura", isOn: $reader.darkPages)
            }
            Divider()
            if reader.book.progress?.finished == true {
                Button("Marcar como no terminado") { reader.setFinished(false) }
            } else {
                Button("Marcar como terminado") { reader.setFinished(true) }
            }
            Divider()
            Button("Ficha") { app.libraryModel.ficha = .init(bookIds: [reader.bookId], index: 0, afterImport: false); app.closeReader() }
            Button("Libro con anotaciones (.lecturas)…") { Task { await ExportActions.lecturas(app: app, book: reader.book) } }
            if reader.book.format == .pdf {
                Button("PDF con anotaciones…") { Task { await ExportActions.annotatedPDF(app: app, book: reader.book) } }
            }
            Button("Notas como PDF…") { Task { await ExportActions.notesPDFReporting(app: app, book: reader.book) } }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Más opciones")
        .accessibilityIdentifier(AXID.readerMore)
        .popover(isPresented: $reader.showTextSettings) { if let e = reader.epub { TextSettingsView(epub: e) } }
    }
}

/// «Aa»: size, typeface, background.
struct TextSettingsView: View {
    @ObservedObject var epub: EPUBReaderModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { epub.settings.sizeIndex = max(0, epub.settings.sizeIndex - 1) } label: { Text("A").font(AppFont.ui(13)) }
                    .accessibilityLabel("Letra más chica")
                Slider(value: Binding(get: { Double(epub.settings.sizeIndex) }, set: { epub.settings.sizeIndex = Int($0.rounded()) }),
                       in: 0...Double(EPUBSettings.sizes.count - 1), step: 1)
                    .frame(width: 160)
                Button { epub.settings.sizeIndex = min(EPUBSettings.sizes.count - 1, epub.settings.sizeIndex + 1) } label: { Text("A").font(AppFont.ui(20)) }
                    .accessibilityLabel("Letra más grande")
            }
            .buttonStyle(.plain)
            Segmented(options: [(true, "Serif"), (false, "Sans")], selection: $epub.settings.serif)
            Segmented(options: [("white", "Blanco"), ("sepia", "Sepia"), ("dark", "Oscuro")], selection: Binding(get: { epub.settings.resolvedTheme }, set: { epub.settings.theme = $0 }))
            if epub.epub.package.fixedLayout {
                Text("Este EPUB tiene diseño fijo: el texto no se ajusta.").font(AppFont.ui(12)).foregroundStyle(Theme.text2)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

/// The tool row (52 pt): the 4 tools, the active tool's swatches (and widths / Borrador), the hint, undo / redo.
///
/// The row adapts to the width it gets (review round 3: with «Marcador libre» the full row was wider than an 820 pt
/// portrait window and pushed the whole reader off both edges): the tools with their names and every option inline;
/// else the names with the options behind one swatch button (the palette popover); else icons only. Undo / redo and
/// the tools always stay; the hint gives way first.
struct ToolRow: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var compact: Bool { sizeClass == .compact }
    private let touch = true
    #else
    private let compact = false
    private let touch = false
    #endif

    /// How much of the row is spelled out.
    enum Density { case full, collapsed, icons }

    var body: some View {
        HStack(spacing: compact ? 4 : 10) {
            ViewThatFits(in: .horizontal) {
                if !compact {
                    tools(.full)
                    tools(.collapsed)
                }
                tools(.icons)
                // Narrower than every tool (a 320 pt window with the calco): the tools scroll.
                ScrollView(.horizontal, showsIndicators: false) { tools(.icons) }
            }
            .layoutPriority(1)
            Spacer(minLength: compact ? 0 : 8)
            // D30: on iPad the undo buttons come before the hint (two- and three-finger taps also undo / redo).
            if touch { undoButtons }
            if !compact {
                // The whole hint when it fits, else its short form, else none: never a cut-off sentence (review
                // round 2: «Mano: el Pencil pasa pági…» in iPad portrait).
                let calco = notes.visible && notes.mode == .calco
                ViewThatFits(in: .horizontal) {
                    hintText(calco ? notes.calcoHint : reader.effectiveTool.hint)
                    hintText(calco ? notes.calcoShortHint : reader.effectiveTool.shortHint)
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(-1) // the hint gives way first (iPad portrait), the tool names never wrap
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AXID.toolHint)
            }
            if !touch { undoButtons }
        }
        .padding(.horizontal, compact ? 8 : 14)
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .popover(isPresented: $reader.showPalette) { PalettePopover(reader: reader, notes: notes) }
    }

    @ViewBuilder private func tools(_ d: Density) -> some View {
        HStack(spacing: d == .icons ? 4 : 10) {
            if notes.visible && notes.mode == .calco {
                CalcoToolRow(reader: reader, notes: notes, density: d)
            } else {
                bookTools(d)
            }
        }
        .fixedSize()
    }

    private func hintText(_ t: String) -> some View {
        Text(t).font(AppFont.ui(12)).foregroundStyle(Theme.text2).lineLimit(1).fixedSize()
    }

    @ViewBuilder private var undoButtons: some View {
        let size: CGFloat = compact ? 38 : 40
        if notes.visible && notes.lastInput == .sheet {
            IconButton(systemName: "arrow.uturn.backward", label: "Deshacer en la hoja", size: size) { notes.undo() }.disabled(!notes.canUndo)
            IconButton(systemName: "arrow.uturn.forward", label: "Rehacer en la hoja", size: size) { notes.redo() }.disabled(!notes.canRedo)
        } else {
            IconButton(systemName: "arrow.uturn.backward", label: reader.undoLabel, size: size) { reader.undo() }.disabled(!reader.canUndo)
                .accessibilityIdentifier(AXID.readerUndo)
            IconButton(systemName: "arrow.uturn.forward", label: reader.redoLabel, size: size) { reader.redo() }.disabled(!reader.canRedo)
                .accessibilityIdentifier(AXID.readerRedo)
        }
    }

    @ViewBuilder private func bookTools(_ d: Density) -> some View {
        let iconsOnly = d == .icons
        HStack(spacing: 4) {
            ForEach(ReaderTool.allCases) { t in
                Button { reader.tool = t } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.symbol).font(.system(size: iconsOnly ? 16 : 14, weight: .medium))
                        if !iconsOnly { Text(t.label).font(AppFont.ui(13, .medium)).lineLimit(1).fixedSize() }
                    }
                    .foregroundStyle(reader.effectiveTool == t ? Theme.accentText : Theme.text)
                    .padding(.horizontal, iconsOnly ? 0 : 11).frame(minWidth: iconsOnly ? Adaptive.minHit : nil)
                    .frame(height: iconsOnly ? Adaptive.minHit : 34)
                    .background(RoundedRectangle(cornerRadius: 9).fill(reader.effectiveTool == t ? Theme.accentSoft : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(t.label) (⌘\(ReaderTool.allCases.firstIndex(of: t)! + 1))")
                .accessibilityLabel(t.label)
                .accessibilityAddTraits(reader.effectiveTool == t ? .isSelected : [])
                .accessibilityIdentifier(AXID.tool(t.rawValue))
            }
        }
        if reader.effectiveTool != .hand {
            Rectangle().fill(Theme.border).frame(width: 1, height: 24)
            if d == .full {
                toolOptions
            } else {
                Button { reader.showPalette = true } label: {
                    Circle().fill(Color(hexString: activeColorHex) ?? .yellow).frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Theme.text.opacity(0.4), lineWidth: 1))
                        .overlay(alignment: .bottomTrailing) {
                            if reader.effectiveTool == .marker && reader.markerEraser {
                                Image(systemName: "eraser.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text)
                                    .padding(2).background(Circle().fill(Theme.surface)).offset(x: 4, y: 4)
                            }
                        }
                        .frame(width: Adaptive.minHit, height: Adaptive.minHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(reader.effectiveTool == .marker ? "Colores y anchos" : "Colores")
                .accessibilityIdentifier(AXID.toolOptions)
            }
        }
    }

    private var activeColorHex: String {
        switch reader.effectiveTool {
        case .sticky: return reader.stickyColor.stickyIconHex
        case .marker: return reader.markerColor.highlightHex
        default: return reader.highlightColor.highlightHex
        }
    }

    @ViewBuilder private var toolOptions: some View {
        switch reader.effectiveTool {
        case .hand: EmptyView()
        case .highlight: swatches($reader.highlightColor)
        case .sticky: swatches($reader.stickyColor, sticky: true)
        case .marker:
            swatches($reader.markerColor)
            HStack(spacing: 4) {
                ForEach(Annotations.markerWidths, id: \.self) { w in
                    Button { reader.markerWidth = w; reader.markerEraser = false } label: {
                        Capsule().fill(Theme.text).frame(width: 18, height: CGFloat(w) / 4)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 7).fill(reader.markerWidth == w && !reader.markerEraser ? Theme.accentSoft : .clear))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ancho \(Int(w))")
                }
                Button { reader.markerEraser.toggle() } label: {
                    Label("Borrador", systemImage: "eraser").font(AppFont.ui(12.5, .medium))
                        .padding(.horizontal, 8).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(reader.markerEraser ? Theme.accentSoft : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(reader.markerEraser ? .isSelected : [])
            }
        }
    }

    private func swatches(_ binding: Binding<AnnotationColor>, sticky: Bool = false) -> some View {
        HStack(spacing: 8) {
            ForEach(AnnotationColor.allCases, id: \.self) { c in
                Button { binding.wrappedValue = c; reader.markerEraser = false } label: {
                    Circle().fill(Color(hexString: sticky ? c.stickyIconHex : c.highlightHex) ?? .yellow)
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(Theme.text, lineWidth: binding.wrappedValue == c ? 2 : 0).padding(-3))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(c.displayName)
                .accessibilityAddTraits(binding.wrappedValue == c ? .isSelected : [])
                .accessibilityIdentifier(AXID.swatch(c.rawValue))
            }
        }
    }
}

/// Keep one thumbnail in flight and only the most recent target. A released drag has no pending work.
struct ScrubPreviews {
    private var active: Int?
    private var latest: Int?

    mutating func request(_ page: Int?) -> Int? {
        latest = page
        guard active == nil else { return nil }
        active = page
        return page
    }

    mutating func completed() -> Int? {
        active = latest == active ? nil : latest
        return active
    }
}

/// Bottom scrubber (48 pt): «p. 1», slider with a thumbnail bubble while dragging, «p. 132 de 412».
struct Scrubber: View {
    @ObservedObject var reader: ReaderModel
    let cache: PageImageCache?
    @State private var dragValue: Double?
    @State private var previews = ScrubPreviews()
    @State private var thumb: CGImage?

    var body: some View {
        HStack(spacing: 14) {
            Text(reader.epub == nil ? Self.startLabel(reader.pageLabel(1)) : "0 %").font(AppFont.ui(12)).foregroundStyle(Theme.text2)
                .lineLimit(1).fixedSize()
            GeometryReader { geo in
                let total = Double(max(total, 1))
                let value = dragValue ?? current
                // EPUB at rest: the reading progression (what the «NN %» label says), not the spine item's index.
                let f = CGFloat(dragValue == nil && reader.epub != nil ? min(max(reader.epub?.progression ?? 0, 0), 1)
                                : (value - 1) / max(total - 1, 1))
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.border).frame(height: 4)
                    Capsule().fill(Theme.accent).frame(width: geo.size.width * f, height: 4)
                    Circle().fill(Color.white).frame(width: 16, height: 16).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .offset(x: geo.size.width * f - 8)
                    if let d = dragValue {
                        bubble(Int(d.rounded()))
                            .offset(x: min(max(geo.size.width * CGFloat((d - 1) / max(total - 1, 1)) - 70, 0), geo.size.width - 140), y: -112)
                    }
                }
                .frame(height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let f = min(max(v.location.x / geo.size.width, 0), 1)
                    let n = (1 + f * (total - 1)).rounded()
                    guard dragValue != n else { return }
                    dragValue = n
                    if cache != nil, let page = previews.request(Int(n)) { loadThumb(page) }
                }.onEnded { _ in
                    if let d = dragValue { release(Int(d)) }
                    dragValue = nil
                    thumb = nil
                    _ = previews.request(nil)
                })
            }
            .frame(height: 30)
            .accessibilityElement()
            .accessibilityLabel("Posición en el libro")
            .accessibilityValue(reader.locationLabel)
            .accessibilityAdjustableAction { dir in
                if dir == .increment { reader.next() } else { reader.previous() }
            }
            .accessibilityIdentifier(AXID.scrubber)
            Button { reader.showGoTo = true } label: {
                Text(reader.locationLabel).font(AppFont.ui(12.5, .medium)).foregroundStyle(Theme.text).monospacedDigit()
                    .lineLimit(1).fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityHint("Abre «Ir a la página»")
            .accessibilityIdentifier(AXID.readerScrubberLabel)
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .background(Theme.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    /// The scrubber's start: the first page's label when it is a page number (arabic or lowercase roman), else «p. 1»
    /// (review round 3: «p. A» for a PDF whose first label is a letter read like a bug).
    static func startLabel(_ label: String) -> String {
        let body = label.hasPrefix("p. ") ? String(label.dropFirst(3)) : label
        let numeric = !body.isEmpty && (body.allSatisfy(\.isNumber) || body.allSatisfy { "ivxlcdm".contains($0) })
        return numeric ? label : "p. 1"
    }

    private var total: Int { reader.epub.map { $0.spineCount } ?? reader.pageCount }
    private var current: Double { Double(reader.epub.map { $0.spine + 1 } ?? reader.page) }

    @ViewBuilder private func bubble(_ n: Int) -> some View {
        VStack(spacing: 6) {
            if reader.epub == nil {
                ZStack {
                    Color.white
                    if let thumb { Image(decorative: thumb, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                }
                .frame(width: 84, height: 120 * 0.8)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                Text(Format.pageOfDetailed(n, pageCount: reader.pageCount, ranges: reader.book.pageLabels))
            } else if let e = reader.epub {
                Text(e.epub.spineSections()[safe: n - 1]?.title ?? "Sección \(n)").lineLimit(2)
            }
        }
        .font(AppFont.ui(11.5, .medium))
        .foregroundStyle(Color.white)
        .padding(8)
        .frame(width: 140)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x1D1D1F).opacity(0.92)))
    }

    private func loadThumb(_ n: Int) {
        guard let cache else { return }
        cache.image(page: n, pixelWidth: 168, dark: false) { img in
            let next = previews.completed()
            if dragValue == Double(n) { thumb = img }
            if let next { loadThumb(next) }
        }
    }

    private func release(_ n: Int) {
        if let e = reader.epub { e.load(spine: n - 1, target: .page(0)); return }
        reader.scrub(to: n)
    }
}

/// «Ir a la página…» (D21).
struct GoToSheet: View {
    @ObservedObject var reader: ReaderModel
    @State private var text = ""
    @State private var invalid = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(reader.epub == nil ? "Ir a la página" : "Ir a…").font(AppFont.ui(16, .semibold))
            TextField(reader.epub == nil ? "Número o página impresa (xii, 47, #59)" : "Porcentaje (41 %)", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
                .accessibilityIdentifier(AXID.gotoField)
            if invalid { Text(reader.epub == nil ? "No existe esa página" : "Escribí un porcentaje entre 0 y 100").font(AppFont.ui(12)).foregroundStyle(Theme.danger) }
            Text(reader.epub == nil ? Format.pageOfDetailed(reader.page, pageCount: reader.pageCount, ranges: reader.book.pageLabels) : reader.locationLabel)
                .font(AppFont.ui(12)).foregroundStyle(Theme.text2)
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ir", action: go).keyboardShortcut(.defaultAction).buttonStyle(AccentButtonStyle(height: 32))
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 360)
        #else
        // A sheet: never wider than a narrow window (Slide Over, 320 pt).
        .frame(maxWidth: 480)
        .presentationDetents([.height(250)])
        .narrowWindowForTests()
        #endif
    }

    private func go() {
        if reader.goTo(text) { dismiss() } else { invalid = true }
    }
}

/// Search in the book (⌘F in the reader): field + hits with snippet and page; ⌘G / ⇧⌘G.
struct InBookSearchView: View {
    @ObservedObject var reader: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.text2)
                TextField("Buscar en el libro", text: $reader.searchQuery)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if reader.hits.isEmpty || reader.searching { reader.runSearch(selectFirstOn: reader.page) } else { reader.nextHit() } }
                    .accessibilityIdentifier(AXID.inBookField)
                if !reader.hits.isEmpty {
                    Text("\(reader.currentHit.map { $0 + 1 } ?? 0) de \(reader.hits.count)").font(AppFont.ui(12)).foregroundStyle(Theme.text2).monospacedDigit()
                    Button { reader.previousHit() } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).accessibilityLabel("Anterior")
                    Button { reader.nextHit() } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).accessibilityLabel("Siguiente")
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.chip))
            if reader.searching {
                HStack { ProgressView().controlSize(.small); Text(reader.searchProgress ?? "Buscando…").font(AppFont.ui(12)).foregroundStyle(Theme.text2) }
            } else if !reader.searchQuery.isEmpty && reader.hits.isEmpty {
                Text("Sin resultados").font(AppFont.ui(12.5)).foregroundStyle(Theme.text2)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(reader.hits.enumerated()), id: \.offset) { i, h in
                            Button { reader.selectHit(i) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.label ?? "").font(AppFont.ui(11.5, .semibold)).foregroundStyle(Theme.accentText)
                                    MarkedText(text: h.text, matches: h.matches.map { [$0.lowerBound, $0.upperBound] }, font: AppFont.serif(13, .regular))
                                        .lineLimit(2)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(reader.currentHit == i ? Theme.accentSoft : Color.clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(i)
                            .accessibilityIdentifier(AXID.inBookHit(i))
                        }
                    }
                }
                .onChange(of: reader.currentHit) { _, i in if let i { proxy.scrollTo(i, anchor: .center) } }
            }
            .frame(height: reader.hits.isEmpty ? 0 : 320)
        }
        .padding(12)
        // A popover 380 pt wide; on a compact width it becomes a sheet and takes the window's width.
        .frame(minWidth: 0, idealWidth: 380, maxWidth: 380)
        .onAppear { focused = true }
        .onChange(of: reader.searchQuery) { _, _ in debounce() }
    }

    @State private var work: DispatchWorkItem?
    private func debounce() {
        work?.cancel()
        let w = DispatchWorkItem { reader.runSearch(selectFirstOn: reader.page) }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }
}

/// The active tool's colors in a popover (Pencil «mostrar paleta de colores», compact widths' color button).
struct PalettePopover: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var notes: NotesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if notes.calcoActive || (notes.visible && notes.lastInput == .sheet) {
                Text("Hoja · \(notes.tool.label)").font(AppFont.ui(13, .semibold))
                SheetToolPicker(notes: notes)
            } else {
                Text(reader.tool.label).font(AppFont.ui(13, .semibold))
                HStack(spacing: 12) {
                    ForEach(AnnotationColor.allCases, id: \.self) { c in
                        Button { pick(c) } label: {
                            Circle().fill(Color(hexString: reader.tool == .sticky ? c.stickyIconHex : c.highlightHex) ?? .yellow)
                                .frame(width: 30, height: 30)
                                .overlay(Circle().strokeBorder(Theme.text, lineWidth: selected == c ? 2 : 0).padding(-3))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(c.displayName)
                        .accessibilityAddTraits(selected == c ? .isSelected : [])
                    }
                }
                if reader.tool == .marker {
                    HStack(spacing: 8) {
                        ForEach(Annotations.markerWidths, id: \.self) { w in
                            Button { reader.markerWidth = w; reader.markerEraser = false } label: {
                                Capsule().fill(Theme.text).frame(width: 22, height: CGFloat(w) / 4).frame(width: 44, height: 36)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(reader.markerWidth == w && !reader.markerEraser ? Theme.accentSoft : .clear))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Ancho \(Int(w))")
                        }
                        Button { reader.markerEraser.toggle() } label: { Label("Borrador", systemImage: "eraser") }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(reader.markerEraser ? .isSelected : [])
                    }
                }
            }
        }
        .padding(16)
    }

    private var selected: AnnotationColor {
        switch reader.tool {
        case .sticky: return reader.stickyColor
        case .marker: return reader.markerColor
        default: return reader.highlightColor
        }
    }

    private func pick(_ c: AnnotationColor) {
        switch reader.tool {
        case .sticky: reader.stickyColor = c
        case .marker: reader.markerColor = c; reader.markerEraser = false
        default: reader.highlightColor = c
        }
    }
}
