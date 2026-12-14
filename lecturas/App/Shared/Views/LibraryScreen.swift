import LecturasCore
import SwiftUI
import UniformTypeIdentifiers

/// The library (mockups Main, Search): header, «Seguir leyendo», filter chips, then Focus, Cuadrícula or the search
/// results; the loading batch and the ficha as sheets; the undo banner.
struct LibraryScreen: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @FocusState private var searchFocused: Bool
    @Binding var focusSearchRequest: Int
    @State private var dropTargeted = false

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                LibraryHeader(model: model, searchFocused: $searchFocused, width: geo.size.width)
                    // Dismissing a ficha can restore focus after the reader has taken over.
                    .disabled(!app.libraryShown)
                if !model.allBooks.isEmpty {
                    if model.trimmedQuery.isEmpty, !model.continueReading.isEmpty {
                        ContinueReadingRow(model: model)
                    }
                    ChipsRow(model: model, width: geo.size.width)
                    Divider().overlay(Theme.border)
                }
                content
            }
        }
        .background(Theme.ground)
        .overlay(alignment: .bottom) {
            if let b = model.banner {
                BannerView(text: b.text, actionTitle: b.actionTitle, action: { model.performBannerAction() },
                           dismiss: { model.dismissBanner() })
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Theme.accentSoft.opacity(0.35))
                    .padding(8)
                    .overlay(Text("Soltá para cargar en Lecturas").font(AppFont.ui(16, .semibold)).foregroundStyle(Theme.accentText))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: Self.dropTypes, isTargeted: $dropTargeted) { providers in
            loadDropped(providers)
            return true
        }
        .onChange(of: focusSearchRequest) { _, _ in searchFocused = true }
        // The library stays in the hierarchy under the reader: its search field must not keep the keyboard (page keys,
        // ⌘Z) once a book opens from a hit (CA3).
        .onChange(of: app.libraryShown) { _, shown in if !shown { searchFocused = false } }
        .onChange(of: model.selectedCategories) { _, _ in model.refreshSearch() }
        .onChange(of: model.selectedSubjects) { _, _ in model.refreshSearch() }
        .animation(.easeInOut(duration: 0.2), value: model.banner?.id)
        .sheet(item: Binding(get: { model.importBatch }, set: { if $0 == nil { model.dismissImport() } })) { batch in
            ImportSheet(model: model, batch: batch)
                .environmentObject(app)
        }
        .sheet(item: Binding(get: { model.importBatch == nil ? model.ficha : nil }, set: { model.ficha = $0 })) { req in
            FichaSheet(model: model, request: req)
                .environmentObject(app)
        }
        .alert("Ya tenés este libro", isPresented: Binding(get: { !model.pendingMerge.isEmpty }, set: { if !$0 { model.pendingMerge = [] } })) {
            Button("Sumar anotaciones y notas") {
                let urls = model.pendingMerge
                model.pendingMerge = []
                model.importArchives(urls, merge: true)
            }
            Button("Cancelar", role: .cancel) { model.pendingMerge = [] }
        } message: {
            Text("¿Sumar sus anotaciones y notas?")
        }
    }

    @ViewBuilder var content: some View {
        if model.allBooks.isEmpty {
            EmptyLibraryView(model: model)
        } else if !model.trimmedQuery.isEmpty {
            SearchResultsView(model: model)
        } else if model.books.isEmpty {
            NoMatchesView(model: model)
        } else if model.viewMode == .focus {
            FocusCarousel(model: model)
        } else {
            BookGridView(model: model)
        }
    }

    /// Mac: file URLs from Finder. iPad: files dragged from Files or another app come as data of their type; each is
    /// copied to a temporary folder first (the library then makes its own copy).
    #if os(iOS)
    static let dropTypes: [UTType] = [.pdf, FileKind.epubType, FileKind.lecturasType, .fileURL]
    #else
    static let dropTypes: [UTType] = [.fileURL]
    #endif

    private func loadDropped(_ providers: [NSItemProvider]) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers {
            group.enter()
            #if os(iOS)
            if let type = [UTType.pdf, FileKind.epubType, FileKind.lecturasType].first(where: { p.hasItemConformingToTypeIdentifier($0.identifier) }) {
                _ = p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    defer { group.leave() }
                    guard let url else { return }
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)", isDirectory: true)
                    let ext = type.preferredFilenameExtension ?? url.pathExtension
                    var name = p.suggestedName ?? (url.lastPathComponent as NSString).deletingPathExtension
                    if (name as NSString).pathExtension.lowercased() != ext { name += ".\(ext)" }
                    let dest = dir.appendingPathComponent(name)
                    do {
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: url, to: dest)
                        lock.lock(); urls.append(dest); lock.unlock()
                    } catch {}
                }
                continue
            }
            #endif
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { model.load(urls.sorted { $0.path < $1.path }) }
    }
}

// MARK: Header

struct LibraryHeader: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    var searchFocused: FocusState<Bool>.Binding
    /// The window's width: below `Adaptive.headerFull` (iPad Split View, narrow windows) the header is compact:
    /// the logo, the search field, and icon buttons for the view, «Cargar» and Ajustes.
    var width: CGFloat = 1200

    @Environment(\.dynamicTypeSize) private var typeSize
    /// Full above the breakpoint, and compact at the accessibility text sizes (the full row does not fit then).
    private var full: Bool { width >= Adaptive.headerFull && !typeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: full ? 12 : 8) {
            if full {
                HStack(spacing: 8) {
                    LogoView()
                    Text("Lecturas").font(AppFont.serif(19, .semibold)).foregroundStyle(Theme.text).fixedSize()
                    Text(countText).font(AppFont.ui(13)).foregroundStyle(Theme.text2).fixedSize()
                        .accessibilityIdentifier(AXID.bookCount)
                }
                .frame(minWidth: 200, alignment: .leading)
            } else {
                LogoView()
                    .accessibilityLabel("Lecturas, \(countText)")
                if width >= 520 {
                    Text("Lecturas").font(AppFont.serif(18, .semibold)).foregroundStyle(Theme.text).fixedSize()
                }
            }
            SearchField(text: $model.query, focused: searchFocused, compact: !full, wide: width >= 1000)
            IconButton(systemName: model.viewMode == .focus ? "square.grid.2x2" : "rectangle.stack",
                       label: model.viewMode == .focus ? "Ver en cuadrícula" : "Ver en Focus", size: Adaptive.minHit) {
                model.viewMode = model.viewMode == .focus ? .grid : .focus
            }
            .accessibilityIdentifier(AXID.viewToggle)
            if full {
                Button { Task { model.load(await app.services.chooseBooks()) } } label: {
                    Label("Cargar", systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .buttonStyle(AccentButtonStyle())
                .fixedSize()
                .help("Cargar PDFs y EPUBs (⌘O)")
                .accessibilityLabel("Cargar libros")
                .accessibilityIdentifier(AXID.loadButton)
            } else {
                Button { Task { model.load(await app.services.chooseBooks()) } } label: {
                    Image(systemName: "plus").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.white)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent))
                        .frame(width: Adaptive.minHit, height: Adaptive.minHit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cargar libros")
                .accessibilityIdentifier(AXID.loadButton)
            }
            IconButton(systemName: "gearshape", label: "Ajustes", size: full ? 40 : Adaptive.minHit) { app.showSettings = true }
                .accessibilityIdentifier(AXID.settingsButton)
        }
        .padding(.horizontal, full ? 16 : 10)
        .padding(.leading, Theme.titlebarLeading)
        .frame(height: 56)
        .background(Theme.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.header)
    }

    var countText: String {
        let n = model.allBooks.count
        return "\(Format.number(n)) \(n == 1 ? "libro" : "libros")"
    }
}

struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    /// Narrow headers: a shorter placeholder and no «⌘F» badge.
    var compact = false
    /// Room for the long placeholder (headers of at least 1 000 pt).
    var wide = true

    /// The text field's own width: the placeholder never gets cut (review round 3: «Buscar títulos y autores» was clipped
    /// in a 145 pt field of the portrait header).
    @State private var room: CGFloat = 0

    private var placeholder: String {
        if compact || (room > 0 && room < 175) { return "Buscar" }
        if wide && (room == 0 || room >= 340) { return "Buscar títulos, autores y dentro de los libros" }
        return "Buscar títulos y autores"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text2)
            // The placeholder as long as the header allows (review round 2: it was cut in narrower headers).
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(AppFont.ui(14))
                .focused(focused)
                .accessibilityIdentifier(AXID.searchField)
                .accessibilityLabel(compact ? "Buscar" : wide ? "Buscar títulos, autores y dentro de los libros" : "Buscar títulos y autores")
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
                .onExitCommandIfAvailable { text = ""; focused.wrappedValue = false }
            if text.isEmpty && !compact {
                Text("⌘F").font(AppFont.ui(11, .medium)).foregroundStyle(Theme.text2)
                    .padding(.horizontal, 6).frame(height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.chipBorder))
                    .accessibilityHidden(true)
            } else {
                Button { text = "" } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.text2)
                        .frame(width: 20, height: 20).background(Circle().fill(Theme.border))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Borrar la búsqueda")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(focused.wrappedValue ? Theme.paper : Theme.chip))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(focused.wrappedValue ? Theme.accent : Color.clear,
                                                                                     lineWidth: 1.5))
    }
}

extension View {
    @ViewBuilder func onExitCommandIfAvailable(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        self.onExitCommand(perform: action)
        #else
        self
        #endif
    }
}

// MARK: Seguir leyendo

struct ContinueReadingRow: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    static let cardWidth: CGFloat = 300

    /// How many cards fit a row `width` wide (one per 300 pt slot) and how wide they may grow: fewer books than slots
    /// keep a slot's width instead of stretching across the window (review round 1: one book spanned 1 320 pt).
    static func layout(width: CGFloat, count: Int) -> (shown: Int, cardMaxWidth: CGFloat) {
        let slots = max(1, Int((width + 12) / cardWidth))
        let shown = max(1, min(count, slots))
        return (shown, count < slots ? cardWidth : .infinity)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionCaption(text: "Seguir leyendo")
            GeometryReader { geo in
                let l = Self.layout(width: geo.size.width, count: model.continueReading.count)
                HStack(spacing: 12) {
                    ForEach(model.continueReading.prefix(l.shown), id: \.id) { b in
                        ContinueCard(book: b, location: model.library.location) { app.openReader(b.id) }
                            .frame(maxWidth: l.cardMaxWidth)
                    }
                    if l.cardMaxWidth != .infinity { Spacer(minLength: 0) }
                }
            }
            .frame(height: 64)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.continueRow)
    }
}

struct ContinueCard: View {
    let book: Book
    let location: LecturasLocation
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CoverView(book: book, location: location, width: 40, shadow: false)
                    .frame(width: 40, height: 56)
                    .clipped()
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(AppFont.ui(14, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(ProgressText.line(book)).font(AppFont.ui(12)).foregroundStyle(Theme.text2).lineLimit(1)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.border)
                            Capsule().fill(Theme.accent).frame(width: g.size.width * CGFloat(book.progress?.fraction ?? 0))
                        }
                    }
                    .frame(height: 4)
                    .padding(.top, 3)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(height: 64)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Seguir leyendo \(book.title), \(ProgressText.line(book))")
        .accessibilityIdentifier(AXID.continueCard(book.id))
    }
}

/// «p. 132 de 412 · hace 2 h» / «Cap. 7 · 41 % · el lunes».
enum ProgressText {
    static func line(_ b: Book, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        var parts: [String] = []
        if let p = b.progress {
            if b.format == .pdf, let page = p.page {
                parts.append(Format.pageOf(page, pageCount: b.pageCount, ranges: b.pageLabels))
            } else {
                let short = p.chapter.map { Format.chapterLabel($0).short }
                parts.append(Format.epubPosition(chapterShort: short, progression: p.fraction))
            }
        }
        if let o = b.openedAt { parts.append(Format.relativeTime(now: now, then: o, timeZone: .current)) }
        return parts.joined(separator: " · ")
    }

    /// «Leído 32 %» / «Sin abrir» / «Terminado».
    static func state(_ b: Book) -> String {
        guard let p = b.progress else { return b.openedAt == nil ? "Sin abrir" : "Leído 0 %" }
        if p.finished { return "Terminado" }
        return "Leído \(Int((p.fraction * 100).rounded())) %"
    }

    /// «Seguir en p. 132» / «Seguir en el cap. 7» / «Leer».
    static func readButton(_ b: Book) -> String {
        guard let p = b.progress, b.openedAt != nil else { return "Leer" }
        if p.finished { return "Leer de nuevo" }
        if b.format == .pdf, let page = p.page, page > 1 {
            return "Seguir en \(Format.pageLabel(page, ranges: b.pageLabels))"
        }
        if b.format == .epub, let ch = p.chapter {
            let short = Format.chapterLabel(ch).short
            if short.hasPrefix("Cap. ") { return "Seguir en el c" + short.dropFirst() }
            return "Seguir leyendo"
        }
        return "Leer"
    }
}

// MARK: Chips

struct ChipsRow: View {
    @ObservedObject var model: LibraryModel
    /// The window's width: from `Adaptive.chipsOneRow` the chips scroll on one row with «Categorías» and the sort menu
    /// fixed at its end; below it they take a second row (the chips never run under the sort menu).
    var width: CGFloat = 1200
    @State private var organizing = false
    @State private var newCategory = false
    @State private var newCategoryName = ""
    @State private var renaming: LibraryModel.CategoryChip?
    @State private var renameText = ""
    @State private var deleting: LibraryModel.CategoryChip?

    var body: some View {
        Group {
            if width >= Adaptive.chipsOneRow {
                HStack(spacing: 8) {
                    chipScroll
                    filterControls.padding(.trailing, 20)
                }
                .frame(height: 52)
            } else {
                VStack(spacing: 0) {
                    chipScroll.frame(height: 50)
                    HStack(spacing: 8) {
                        filterControls
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                }
            }
        }
        .background(Theme.surface)
        .sheet(isPresented: $organizing) { SubjectReview(model: model) }
        .alert("Nueva categoría", isPresented: $newCategory) {
            TextField("Nombre", text: $newCategoryName)
            Button("Crear") { _ = try? model.createCategory(newCategoryName) }
            Button("Cancelar", role: .cancel) {}
        }
        .alert("Renombrar categoría", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nombre", text: $renameText)
            Button("Renombrar") {
                if let c = renaming { do { try model.renameCategory(c.id, to: renameText) } catch { model.errorMessage = UserFacing.message(error) } }
                renaming = nil
            }
            Button("Cancelar", role: .cancel) { renaming = nil }
        }
        .alert(deleting.map { "¿Borrar «\($0.name)»?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Borrar", role: .destructive) {
                if let c = deleting { try? model.deleteCategory(c.id) }
                deleting = nil
            }
            Button("Cancelar", role: .cancel) { deleting = nil }
        } message: {
            if let c = deleting { Text("Sus \(c.count) libros pasan a Libros.") }
        }
    }

    /// Document types and «+»; a soft fade at the edge shows there is more to scroll.
    private var chipScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Chip(title: "Todos", selected: model.selectedCategories.isEmpty, dark: model.selectedCategories.isEmpty) {
                    model.selectedCategories = []
                }
                .accessibilityIdentifier(AXID.chipAll)
                ForEach(model.categoryChips) { chip in
                    Chip(title: chip.name, count: chip.count, selected: model.isSelected(chip)) { model.toggle(chip) }
                        .accessibilityIdentifier(chip.id == "guias" ? AXID.chipGuides : AXID.chipCategory(chip.id))
                        .contextMenu {
                            if chip.isUser {
                                Button("Renombrar…") { renameText = chip.name; renaming = chip }
                                Button("Borrar…", role: .destructive) { deleting = chip }
                            }
                        }
                }
                Button { newCategoryName = ""; newCategory = true } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.bar))
                        .overlay(Circle().strokeBorder(Theme.chipBorder))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text)
                .accessibilityLabel("Nueva categoría")
                .accessibilityIdentifier(AXID.chipNewCategory)
            }
            .padding(.vertical, 9)
            .padding(.leading, width >= Adaptive.chipsOneRow ? 20 : 12)
            .padding(.trailing, 16)
        }
        .mask(HStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 44)
        })
    }

    private var categoryMenu: some View {
        let count = model.selectedSubjects.count
        let active = count > 0
        return Menu {
            Button("Indexar y categorizar sin conexión", systemImage: "text.viewfinder") { organizing = true }
                .accessibilityIdentifier("library.organizeOffline")
            Divider()
            Button("Todas las categorías") {
                model.selectedSubjects = []
            }
            Section("Materia") {
                ForEach(model.subjectBooks.keys.sorted(), id: \.self) { name in
                    Toggle("\(name) (\(model.subjectBooks[name]?.count ?? 0))", isOn: Binding(
                        get: { model.selectedSubjects.contains(name) },
                        set: { value in
                            if value { model.selectedSubjects.insert(name) }
                            else { model.selectedSubjects.remove(name) }
                        }))
                }
            }
        } label: {
            HStack(spacing: 4) {
                if width >= 540 { Text(model.selectedSubjects.count == 1 ? model.selectedSubjects.first ?? "Categorías" : "Categorías") }
                else { Image(systemName: "folder") }
                if active && (model.selectedSubjects.count != 1 || width < 540) { Text(String(count)) }
                Image(systemName: "chevron.down").font(.system(size: 10))
            }
            .font(AppFont.ui(13, .medium))
            .foregroundStyle(active ? Theme.accentText : Theme.text)
            .padding(.horizontal, 10).frame(height: 32)
            .background(Capsule().fill(active ? Theme.accentSoft : Theme.bar))
            .overlay(Capsule().strokeBorder(active ? Theme.accent : Theme.chipBorder))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Categorías")
        .accessibilityIdentifier(AXID.chipCategories)
    }

    @ViewBuilder private var filterControls: some View {
        if width < Adaptive.chipsOneRow { Spacer(minLength: 0) }
        categoryMenu
        SortMenu(model: model)
    }
}

struct SortMenu: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        Menu {
            Picker("Ordenar por", selection: $model.sort) {
                ForEach(BookSort.allCases, id: \.self) { s in Text(s.label).tag(s) }
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Invertir orden", isOn: $model.reverse)
        } label: {
            HStack(spacing: 6) {
                Text(model.sort.label).font(AppFont.ui(13, .medium))
                Image(systemName: model.reverse ? "arrow.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(Theme.bar))
            .overlay(Capsule().strokeBorder(Theme.chipBorder))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Ordenar: \(model.sort.label)")
        .accessibilityIdentifier(AXID.chipSort)
    }
}

// MARK: Empty states

struct EmptyLibraryView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(spacing: 16) {
            LogoView(size: 96).shadow(color: .black.opacity(0.15), radius: 12, y: 6)
            Text("Tu biblioteca está vacía").font(AppFont.serif(26, .semibold)).foregroundStyle(Theme.text)
            Text("Cargá PDFs y EPUBs: Lecturas guarda su propia copia y el original queda donde está.")
                .font(AppFont.ui(14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button { Task { model.load(await app.services.chooseBooks()) } } label: { Label("Cargar libros", systemImage: "plus") }
                .buttonStyle(AccentButtonStyle(height: 42))
                .padding(.top, 6)
            Text("o arrastralos a esta ventana").font(AppFont.ui(13)).foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.emptyLibrary)
    }
}

struct NoMatchesView: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.text2)
            Text("Ningún libro coincide con estos filtros").font(AppFont.ui(16, .semibold)).foregroundStyle(Theme.text)
            Button("Quitar filtros") { model.clearFilters() }.buttonStyle(BorderedButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(AXID.noMatches)
    }
}

private struct SubjectReview: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var progress = 0
    @State private var books: [Book] = []
    @State private var suggestions: [String: String] = [:]
    @State private var skipped = Set<String>()
    @State private var failures = Set<String>()
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Indexar y categorizar sin conexión").font(.title2.bold())
            Text("Lecturas analiza el texto en este dispositivo y usa OCR al indexar escaneos. Solo se guardan las materias que confirmes.").foregroundStyle(.secondary)
            if finished {
                Text("\(suggestions.count) propuestas · \(books.count - suggestions.count - failures.count) sin evidencia suficiente · \(failures.count) pendientes de reintento")
                List(books, id: \.id) { book in
                    let hash = book.sha256
                    let current = model.subjectBooks.first { $0.value.contains(book.id) }?.key ?? "Sin materia"
                    if let name = suggestions[hash] {
                        Toggle(isOn: Binding(get: { !skipped.contains(hash) }, set: { enabled in
                            if enabled { skipped.remove(hash) } else { skipped.insert(hash) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(book.title)
                                Text("\(current) → \(name)").foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        VStack(alignment: .leading) {
                            Text(book.title)
                            Text(failures.contains(hash) ? "Reintentar · \(current)" : "Sin propuesta · \(current)").foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                ProgressView(value: Double(progress), total: Double(max(1, books.count)))
                Text("\(progress) de \(books.count)")
                if progress < books.count { Text(books[progress].title).lineLimit(2) }
            }
            HStack {
                Button("Cancelar") { dismiss() }
                Spacer()
                if finished {
                    Button("Aplicar (\(suggestions.count - skipped.count))") {
                        model.applySubjects(suggestions.filter { !skipped.contains($0.key) })
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(skipped.count == suggestions.count)
                    .accessibilityIdentifier("subjects.apply")
                }
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 580, height: 520)
        #endif
        .task {
            books = model.allBooks
            guard let scanner = try? SubjectScanner(source: model.library) else {
                failures = Set(books.map(\.sha256))
                finished = true
                return
            }
            for book in books {
                if Task.isCancelled { return }
                do { suggestions[book.sha256] = try await scanner.scan(book.id) }
                catch { failures.insert(book.sha256) }
                progress += 1
            }
            finished = true
        }
    }
}
