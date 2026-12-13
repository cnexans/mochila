import LecturasCore
import SwiftUI

/// «Cuadrícula» (docs/SPEC.md «Library UI»): covers 104 pt wide, title (2 lines, semibold 12.5), meta line; arrow keys
/// move the selection, Enter, ⌘↓ or click resumes reading, ⌘I opens the ficha; the filter sidebar of the Search
/// mockup when the window is ≥ 1000 pt wide; selection mode for bulk actions (D18).
struct BookGridView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @State private var bulkCategory = false
    @State private var bulkTags = false
    @State private var bulkTagText = ""

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !model.gridSelection.isEmpty { selectionBar }
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 18, alignment: .top)],
                                      alignment: .leading, spacing: 22) {
                                ForEach(model.books, id: \.id) { b in
                                    GridItemView(book: b, location: model.library.location, selected: model.gridSelection.contains(b.id),
                                                 focused: model.focusedId == b.id)
                                        .id(b.id)
                                        .modifierTaps(command: { toggleSelection(b.id) }, shift: { extendSelection(to: b.id) })
                                        .onTapGesture {
                                            if !model.gridSelection.isEmpty { toggleSelection(b.id) } else {
                                                model.focusedId = b.id
                                                PerfMarks.readTapped = Date()
                                                app.openReader(b.id)
                                            }
                                        }
                                        .contextMenu {
                                            Button("Leer") { app.openReader(b.id) }
                                            Button("Ficha") { model.ficha = LibraryModel.FichaRequest(bookIds: [b.id], index: 0, afterImport: false) }
                                            Button("Seleccionar") { toggleSelection(b.id) }
                                            Divider()
                                            Button("Eliminar…", role: .destructive) { model.delete([b.id]) }
                                        }
                                }
                            }
                            .padding(20)
                            // The grid is a named container (review round 2's audit found it as an unnamed element).
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Libros")
                        }
                        .onChange(of: model.focusedId) { _, id in
                            if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if geo.size.width >= 1000 {
                    Rectangle().fill(Theme.border).frame(width: 1)
                    FilterSidebar(model: model)
                        .frame(width: 280)
                }
            }
        }
    }

    private func toggleSelection(_ id: String) {
        if model.gridSelection.contains(id) { model.gridSelection.remove(id) } else { model.gridSelection.insert(id) }
    }

    private func extendSelection(to id: String) {
        guard let a = model.books.firstIndex(where: { $0.id == model.focusedId }), let b = model.books.firstIndex(where: { $0.id == id }) else {
            toggleSelection(id); return
        }
        for i in min(a, b)...max(a, b) { model.gridSelection.insert(model.books[i].id) }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Text("\(model.gridSelection.count) \(model.gridSelection.count == 1 ? "seleccionado" : "seleccionados")")
                .font(AppFont.ui(13, .semibold))
            Spacer()
            Menu("Categoría") {
                ForEach(model.categories, id: \.category.id) { c in
                    Button(c.category.name) { try? model.applyToBooks(Array(model.gridSelection), category: c.category.id, addTags: []) }
                }
            }
            .fixedSize()
            Button("Etiquetas…") { bulkTagText = ""; bulkTags = true }
            Button("Eliminar", role: .destructive) { model.delete(Array(model.gridSelection)) }
            Button("Listo") { model.gridSelection = [] }.keyboardShortcut(.cancelAction)
        }
        .font(AppFont.ui(13))
        .padding(.horizontal, 20)
        .frame(height: 44)
        .background(Theme.accentSoft)
        .alert("Etiquetas para \(model.gridSelection.count) libros", isPresented: $bulkTags) {
            TextField("Etiqueta", text: $bulkTagText)
            Button("Agregar") { try? model.applyToBooks(Array(model.gridSelection), category: nil, addTags: [bulkTagText]) }
            Button("Quitar") { try? model.applyToBooks(Array(model.gridSelection), category: nil, addTags: [], removeTags: [bulkTagText]) }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

struct GridItemView: View {
    let book: Book
    let location: LecturasLocation
    var selected: Bool
    var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(book: book, location: location, width: 104)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Color.white, Theme.accent)
                            .padding(5)
                    }
                }
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.accent, lineWidth: 2.5).padding(-5)
                    }
                }
            // Their own height (review round 2: the accessibility audit found the lines clipped at the font's descenders).
            Text(book.title).font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 112, alignment: .leading)
            Text(meta).font(AppFont.ui(11.5)).foregroundStyle(Theme.text2).lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 112, alignment: .leading)
                .accessibilityHidden(true) // in the item's label
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FocusCarousel.accessibilityLabel(book))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(AXID.gridItem(book.id))
    }

    var meta: String {
        let first = book.tags.first ?? book.category.singularName
        return "\(first) · \(book.format == .epub ? "≈ " : "")\(Format.number(book.pageCount)) p."
    }
}

/// The filter sidebar of the Search mockup: Categoría with counts, Largo, Etiquetas.
struct FilterSidebar: View {
    @ObservedObject var model: LibraryModel
    @State private var tagFilter = ""
    @State private var allTags = false

    /// Tags shown before «Ver todas».
    static let tagPreview = 24
    /// At most this many chips at once (a filter narrows the rest).
    static let tagLimit = 300

    /// The sidebar's tags (review round 1: the first 60 alphabetically hid the useful ones in a 1 430-tag library):
    /// with books, matching `filter` (case and accent insensitive), selected first, then by book count, then name.
    static func sidebarTags(_ counts: [TagCount], isSelected: (String) -> Bool, filter: String) -> [TagCount] {
        let f = filter.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return counts.filter { $0.books > 0 && (f.isEmpty || $0.tag.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(f)) }
            .sorted { a, b in
                let sa = isSelected(a.tag.name), sb = isSelected(b.tag.name)
                if sa != sb { return sa }
                if a.books != b.books { return a.books > b.books }
                return a.tag.name.localizedStandardCompare(b.tag.name) == .orderedAscending
            }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionCaption(text: "Categoría")
                    check("Todas", count: nil, on: model.selectedCategories.isEmpty) { model.selectedCategories = [] }
                    ForEach(model.categories.filter { $0.books > 0 }, id: \.category.id) { c in
                        check(c.category.name, count: c.books, on: model.selectedCategories.contains(c.category.id)) {
                            if model.selectedCategories.contains(c.category.id) { model.selectedCategories.remove(c.category.id) } else {
                                model.selectedCategories.insert(c.category.id)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionCaption(text: "Largo")
                    FlowLayout(spacing: 6) {
                        ForEach(LengthBucket.allCases, id: \.self) { l in
                            smallChip(l == .corto ? "Corto <100" : l == .largo ? "Largo 300+" : "Medio", on: model.selectedLengths.contains(l)) {
                                model.toggle(l)
                            }
                        }
                    }
                }
                tagsSection
                Spacer(minLength: 20)
                Text("Busca en título, autor, etiquetas, editorial, ISBN y en el texto de cada página. Todo en este dispositivo.")
                    .font(AppFont.ui(12)).foregroundStyle(Theme.text2)
            }
            .padding(18)
        }
        .background(Theme.surface)
    }

    @ViewBuilder private var tagsSection: some View {
        let tags = Self.sidebarTags(model.tagCounts, isSelected: model.isTagSelected, filter: tagFilter)
        let filtering = !tagFilter.trimmingCharacters(in: .whitespaces).isEmpty
        let limit = filtering || allTags ? Self.tagLimit : Self.tagPreview
        VStack(alignment: .leading, spacing: 8) {
            SectionCaption(text: "Etiquetas", trailing: model.tagCounts.isEmpty ? nil : Format.number(model.tagCounts.filter { $0.books > 0 }.count))
            if model.tagCounts.isEmpty {
                Text("Todavía no hay etiquetas").font(AppFont.ui(12.5)).foregroundStyle(Theme.text2)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text2)
                    TextField("Filtrar etiquetas", text: $tagFilter)
                        .textFieldStyle(.plain).font(AppFont.ui(12.5))
                        .accessibilityIdentifier(AXID.tagFilter)
                    if filtering {
                        Button { tagFilter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.text2) }
                            .buttonStyle(.plain).accessibilityLabel("Borrar el filtro de etiquetas")
                    }
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.chip))
                FlowLayout(spacing: 6) {
                    ForEach(tags.prefix(limit), id: \.tag.id) { t in
                        smallChip("\(t.tag.name) · \(Format.number(t.books))", on: model.isTagSelected(t.tag.name)) { model.toggleTag(t.tag.name) }
                            .accessibilityLabel("\(t.tag.name), \(t.books) \(t.books == 1 ? "libro" : "libros")")
                    }
                }
                if filtering && tags.isEmpty {
                    Text("Ninguna etiqueta coincide").font(AppFont.ui(12.5)).foregroundStyle(Theme.text2)
                }
                if !filtering && tags.count > Self.tagPreview {
                    Button(allTags ? "Ver menos" : "Ver todas (\(Format.number(tags.count)))") { allTags.toggle() }
                        .buttonStyle(.plain).font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.accent)
                        .accessibilityIdentifier(AXID.tagShowAll)
                }
                if tags.count > limit && (filtering || allTags) {
                    Text("Y \(Format.number(tags.count - limit)) más: filtrá para encontrarlas").font(AppFont.ui(11.5)).foregroundStyle(Theme.text2)
                }
            }
        }
    }

    private func check(_ title: String, count: Int?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.accent : Theme.text2)
                Text(title).font(AppFont.ui(13.5)).foregroundStyle(Theme.text)
                Spacer()
                if let count { Text("\(count)").font(AppFont.ui(12.5)).foregroundStyle(Theme.text2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func smallChip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(AppFont.ui(12.5, .medium))
                .foregroundStyle(on ? Theme.accentText : Theme.text)
                .padding(.horizontal, 10).frame(height: 26)
                .background(Capsule().fill(on ? Theme.accentSoft : Theme.chip))
                .overlay(Capsule().strokeBorder(on ? Theme.accent : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Wrapping horizontal layout (chips, tags).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let d = s.sizeThatFits(.unspecified)
            if x > 0 && x + d.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += d.width + spacing
            rowH = max(rowH, d.height)
            w = max(w, x - spacing)
        }
        return CGSize(width: min(w, maxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let d = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + d.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(d))
            x += d.width + spacing
            rowH = max(rowH, d.height)
        }
    }
}

// MARK: Search results (mockup Search)

struct SearchResultsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @State private var showAll = false

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if let r = model.results {
                            if r.metadata.isEmpty && r.text.isEmpty && r.notes.isEmpty && !r.shortQuery {
                                noResults
                            } else {
                                metadataSection(r)
                                textSection(r)
                                notesSection(r)
                            }
                        } else {
                            HStack { ProgressView().controlSize(.small); Text("Buscando…").font(AppFont.ui(13)).foregroundStyle(Theme.text2) }
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AXID.searchResults)
                if geo.size.width >= 1000 {
                    Rectangle().fill(Theme.border).frame(width: 1)
                    FilterSidebar(model: model).frame(width: 280)
                }
            }
        }
        .onChange(of: model.query) { _, _ in showAll = false }
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sin resultados para «\(model.query)»").font(AppFont.ui(16, .semibold)).foregroundStyle(Theme.text)
            Text("Busca en título, autor, etiquetas, editorial, ISBN y en el texto de cada página. Todo en este dispositivo.")
                .font(AppFont.ui(13)).foregroundStyle(Theme.text2)
        }
    }

    @ViewBuilder private func metadataSection(_ r: SearchResults) -> some View {
        if !r.metadata.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionCaption(text: "Por título, autor y etiquetas", trailing: "\(r.metadata.count) \(r.metadata.count == 1 ? "libro" : "libros")")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(r.metadata.prefix(40), id: \.book.id) { hit in
                            Button { app.openReader(hit.book.id) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CoverView(book: hit.book, location: model.library.location, width: 104)
                                    MarkedText(text: hit.book.title, matches: ranges(of: model.query, in: hit.book.title),
                                               font: AppFont.ui(12.5, .semibold))
                                        .lineLimit(3).frame(width: 110, alignment: .leading)
                                    Text(matchLine(hit)).font(AppFont.ui(11.5)).foregroundStyle(Theme.text2).lineLimit(2)
                                        .frame(width: 110, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier(AXID.searchBook(hit.book.id))
                            .contextMenu {
                                Button("Ficha") { model.ficha = .init(bookIds: [hit.book.id], index: 0, afterImport: false) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder private func textSection(_ r: SearchResults) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionCaption(text: "Dentro de los libros", trailing: r.textHeader)
            if !r.text.isEmpty {
                let preview = SearchPreview.rows(r.text, rows: 4, perBook: 2)
                let rows = showAll ? r.text : preview.rows
                ForEach(Array(rows.enumerated()), id: \.offset) { i, hit in
                    TextHitRow(hit: hit, book: model.book(hit.bookId), location: model.library.location) {
                        open(hit)
                    }
                    .accessibilityIdentifier(AXID.searchHit(i))
                    if !showAll, let more = preview.more[hit.bookId], isLastRow(of: hit.bookId, in: rows, at: i) {
                        Button("\(more) \(more == 1 ? "página más" : "páginas más") en este libro") {
                            app.openReader(hit.bookId, at: nil, search: model.query)
                        }
                        .buttonStyle(.plain).font(AppFont.ui(12.5, .medium)).foregroundStyle(Theme.accent).padding(.leading, 66)
                    }
                }
                if !showAll && r.text.count > preview.rows.count {
                    let remaining = max(r.textPages, r.text.count) - preview.rows.count
                    Button("Ver las \(Format.number(remaining)) páginas restantes") { showAll = true }
                        .buttonStyle(BorderedButtonStyle(height: 34))
                        .accessibilityIdentifier(AXID.searchMore)
                }
            }
        }
    }

    @ViewBuilder private func notesSection(_ r: SearchResults) -> some View {
        if !r.notes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionCaption(text: "En tus notas", trailing: "\(r.notes.count)")
                ForEach(Array(r.notes.prefix(20).enumerated()), id: \.offset) { _, n in
                    Button { app.openReader(n.bookId) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: n.kind == "sheet" ? "doc.text" : n.kind == "sticky" ? "note.text" : "highlighter")
                                .foregroundStyle(Theme.text2).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.book(n.bookId)?.title ?? "").font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.text)
                                MarkedText(text: n.text, matches: n.matches, font: AppFont.serif(13.5, .regular)).lineLimit(2)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func isLastRow(of bookId: String, in rows: [TextHit], at i: Int) -> Bool {
        !rows[(i + 1)...].contains { $0.bookId == bookId }
    }

    private func open(_ hit: TextHit) {
        let locator: Locator
        if let page = hit.page { locator = .pdf(page: page, y: nil) } else {
            locator = .epub(spine: hit.unit, path: [], offset: 0, progression: 0)
        }
        PerfMarks.readTapped = Date()
        app.openReader(hit.bookId, at: locator, search: model.query)
    }

    private func matchLine(_ hit: MetadataHit) -> String {
        let b = hit.book
        var parts: [String] = []
        if hit.fields.contains("author"), !b.author.isEmpty { parts.append(b.author) }
        if hit.fields.contains("tags"), let t = b.tags.first(where: { TagRules.key($0).contains(TagRules.key(model.query.split(separator: " ").first.map(String.init) ?? "")) }) {
            parts.append(t)
        }
        parts.append(b.category.singularName)
        parts.append("\(b.format == .epub ? "≈ " : "")\(Format.number(b.pageCount)) p.")
        return parts.joined(separator: " · ")
    }

    /// Ranges of the query's terms in `text` (for marking titles).
    private func ranges(of query: String, in text: String) -> [[Int]] {
        let terms = SearchQueryBuilder.terms(query).map(TermMatcher.fold)
        guard !terms.isEmpty else { return [] }
        return TermMatcher.tokens(text).compactMap { t in
            let f = TermMatcher.fold(t.text)
            return terms.contains(where: { f.hasPrefix($0) }) ? [t.range.lowerBound, t.range.upperBound] : nil
        }
    }
}

struct TextHitRow: View {
    let hit: TextHit
    let book: Book?
    let location: LecturasLocation
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                if let book {
                    CoverView(book: book, location: location, width: 34, shadow: false).frame(width: 34, height: 48).clipped()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(hit.title).font(AppFont.ui(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        Spacer()
                        Text(location(hit)).font(AppFont.ui(13, .semibold)).foregroundStyle(Theme.accentText)
                    }
                    // The core's snippet already carries «…» where it cuts the page text.
                    MarkedText(text: hit.text, matches: hit.matches, font: AppFont.serif(14, .regular))
                        .lineLimit(2)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Abre el libro en esa página")
    }

    func location(_ h: TextHit) -> String {
        if let label = h.pageLabel { return "p. \(label)" }
        if let p = h.page { return "p. \(Format.number(p))" }
        if let c = h.chapter { return Format.chapterLabel(c).short }
        return "Sección \(h.unit + 1)"
    }
}

extension View {
    /// ⌘-click and ⇧-click (Mac grid selection, D18).
    @ViewBuilder func modifierTaps(command: @escaping () -> Void, shift: @escaping () -> Void) -> some View {
        #if os(macOS)
        self.simultaneousGesture(TapGesture().modifiers(.command).onEnded { command() })
            .simultaneousGesture(TapGesture().modifiers(.shift).onEnded { shift() })
        #else
        self
        #endif
    }
}
