import LecturasCore
import SwiftUI

/// The ficha from the library (view mode with «Editar»), as a sheet.
struct FichaSheet: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    let request: LibraryModel.FichaRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let id = request.bookIds[safe: request.index], let book = model.book(id) {
            FichaPane(model: model, ficha: FichaModel(library: model.library, book: book), startEditing: request.afterImport,
                      header: AnyView(header(book)), footer: nil)
                .id(book.id)
                .adaptiveSheet(width: 760, height: 640)
                .narrowWindowForTests()
                .background(Theme.bar)
        } else {
            Text("Este libro ya no está").padding(40).onAppear { dismiss() }
        }
    }

    func header(_ b: Book) -> some View {
        HStack {
            Text("Ficha").font(AppFont.ui(17, .semibold))
            Spacer()
            Button { model.ficha = nil } label: {
                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                    .frame(width: Adaptive.minHit, height: Adaptive.minHit)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cerrar ficha")
                .accessibilityIdentifier(AXID.fichaClose)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// The ficha's two columns (mockup Ficha): the cover with its overrides and the facts on the left, the fields on the
/// right. `startEditing` (after loading) shows the fields editable at once.
struct FichaPane: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: LibraryModel
    @StateObject var ficha: FichaModel
    @State private var editing: Bool
    @State private var suggestion: OfflineOrganization?
    @State private var previewPages: [Int: CGImage] = [:]
    @State private var confirmDelete = false
    @State private var newCategory = false
    @State private var newCategoryName = ""
    var header: AnyView
    /// After loading: the walk's footer replaces the actions.
    var footer: AnyView?
    @FocusState private var tagFocused: Bool

    init(model: LibraryModel, ficha: FichaModel, startEditing: Bool, header: AnyView, footer: AnyView?) {
        self.model = model
        _ficha = StateObject(wrappedValue: ficha)
        _editing = State(initialValue: startEditing)
        self.header = header
        self.footer = footer
    }

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= Adaptive.fichaTwoColumns
            let pad: CGFloat = wide ? 22 : 16
            VStack(spacing: 0) {
                header.padding(.horizontal, pad).padding(.vertical, 6).frame(minHeight: 56)
                Divider().overlay(Theme.border)
                ScrollView {
                    if wide {
                        HStack(alignment: .top, spacing: 26) {
                            coverColumn.frame(width: 170)
                            fieldsColumn
                        }
                        .padding(pad)
                    } else {
                        // Narrow (iPad portrait sheets, Split View): the cover and its options above the fields.
                        VStack(alignment: .leading, spacing: 22) {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top, spacing: 18) {
                                    CoverView(book: ficha.book, location: model.library.location, width: 120)
                                        .accessibilityIdentifier(AXID.fichaCover)
                                    coverOptions.frame(width: 190, alignment: .leading)
                                }
                                VStack(alignment: .leading, spacing: 12) {
                                    CoverView(book: ficha.book, location: model.library.location, width: 120)
                                        .accessibilityIdentifier(AXID.fichaCover)
                                    coverOptions
                                }
                            }
                            fieldsColumn
                        }
                        .padding(pad)
                    }
                }
                Divider().overlay(Theme.border)
                (footer ?? AnyView(actions)).padding(.horizontal, pad).padding(.vertical, 12).frame(minHeight: 72)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.ficha)
        .onChange(of: model.revision) { _, _ in ficha.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .lecturasFichaSave)) { _ in
            if footer != nil, ficha.save() { model.advanceWalk() }
        }
        .confirmationDialog("¿Eliminar «\(ficha.book.title)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Eliminar", role: .destructive) { model.delete([ficha.book.id]) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se borran el libro, sus anotaciones y sus notas. El archivo original no se toca.")
        }
        .alert("Nueva categoría", isPresented: $newCategory) {
            TextField("Nombre", text: $newCategoryName)
            Button("Crear") {
                do {
                    let c = try model.createCategory(newCategoryName)
                    ficha.categoryId = c.id
                    if !editing { _ = ficha.save() }
                } catch { ficha.error = UserFacing.message(error) }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }

    // MARK: Cover column

    private var coverColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            CoverView(book: ficha.book, location: model.library.location, width: 170)
                .accessibilityIdentifier(AXID.fichaCover)
            coverOptions
        }
    }

    /// The cover's mode, colors, «Mostrar autor», «⋯ Portada» and the book's facts.
    private var coverOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            let hasImage = ficha.book.cover.source != nil
            Segmented(options: [(BookCover.Mode.book, "Del libro"), (.generated, "Generada")],
                      selection: Binding(get: { ficha.book.cover.mode }, set: { setMode($0) }),
                      disabled: hasImage ? [] : [.book],
                      ids: [.book: AXID.fichaCoverBook, .generated: AXID.fichaCoverGenerated])
                .frame(width: 170)
                .help(hasImage ? "" : ficha.coverMissingText)
            if ficha.book.cover.mode == .generated {
                swatches
                Toggle("Mostrar autor", isOn: Binding(get: { ficha.book.cover.showAuthor }, set: { v in
                    try? model.setCover(ficha.book.id, CoverChange(showAuthor: v)); ficha.refresh()
                }))
                .checkboxStyle()
                .font(AppFont.ui(13))
                .accessibilityIdentifier(AXID.fichaShowAuthor)
            }
            if editing && ficha.book.format == .pdf {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(previewPages.keys.sorted(), id: \.self) { page in
                            if let image = previewPages[page] {
                                Button {
                                    do {
                                        try model.setCover(ficha.book.id, fromPage: page)
                                        ficha.refresh()
                                    } catch { ficha.error = UserFacing.message(error) }
                                } label: {
                                    VStack {
                                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                                            .frame(width: 50, height: 66)
                                        Text("p. \(page)").font(.caption)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Usar página \(page) como portada")
                            }
                        }
                    }
                }
                .task(id: ficha.book.id) {
                    let url = model.library.location.bookURL(fileName: ficha.book.fileName)
                    previewPages = await Task.detached(priority: .utility) {
                        var previews: [Int: CGImage] = [:]
                        guard let doc = CGPDFDocument(url as CFURL) else { return previews }
                        for i in 0..<min(6, doc.numberOfPages) {
                            previews[i + 1] = CGPageRasterizer().render(document: doc, pageIndex: i, height: 220)
                        }
                        return previews
                    }.value
                }
            }
            Menu {
                if ficha.book.format == .pdf { Button("Usar la página 1") { try? model.setCover(ficha.book.id, fromPage: 1); ficha.refresh() } }
                Button("Elegir imagen…") {
                    Task {
                        if let url = await app.services.chooseImage() {
                            do { try model.setCover(ficha.book.id, image: url) } catch { ficha.error = UserFacing.message(error) }
                            ficha.refresh()
                        }
                    }
                }
            } label: { Text("⋯ Portada").font(AppFont.ui(12.5, .medium)) }
                .menuStyle(.borderlessButton)
                .fixedSize()
            VStack(alignment: .leading, spacing: 3) {
                if !hasImage { Text(ficha.coverMissingText) }
                ForEach(ficha.facts(indexing: model.indexing.progress(ficha.book.id)), id: \.self) { Text($0) }
                if ficha.book.textState == .failed {
                    Button("Reintentar") {
                        try? Indexer(library: model.library, owner: "app:\(AppEnvironment.launchId)").requeue(ficha.book.id)
                        model.indexing.poke(); model.reload()
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
            }
            .font(AppFont.ui(12.5))
            .foregroundStyle(Theme.text2)
            .padding(.top, 4)
        }
    }

    private var swatches: some View {
        let current = ficha.book.cover.color ?? CoverPalette.entries[CoverPalette.automaticIndex(title: ficha.book.title)].id
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 10), count: 5), spacing: 10) {
            ForEach(CoverPalette.entries, id: \.id) { e in
                Button { try? model.setCover(ficha.book.id, CoverChange(color: e.id)); ficha.refresh() } label: {
                    Circle().fill(Color(hexString: e.background) ?? .gray)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: current == e.id ? 2 : 0).padding(1))
                        .overlay(Circle().strokeBorder(Theme.accent, lineWidth: current == e.id ? 2 : 0).padding(-2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(e.name)
                .accessibilityAddTraits(current == e.id ? .isSelected : [])
                .accessibilityIdentifier(AXID.fichaSwatch(e.id))
            }
        }
        .frame(width: 170, alignment: .leading)
    }

    private func setMode(_ m: BookCover.Mode) {
        do { try model.setCover(ficha.book.id, CoverChange(generated: m == .generated)) } catch { ficha.error = UserFacing.message(error) }
        ficha.refresh()
    }

    // MARK: Fields

    private var fieldsColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            field("Título", $ficha.title, id: AXID.fichaTitle, large: true)
            field("Autor", $ficha.author, id: AXID.fichaAuthor)
            // One row when it fits; on narrow widths Editorial takes its own row (nothing is cut).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    // Leading-aligned in their columns, so short values line up with Título and Autor.
                    field("Año", $ficha.year, id: AXID.fichaYear).frame(width: 90, alignment: .leading)
                    field("Editorial", $ficha.publisher, id: AXID.fichaPublisher).frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                    field("ISBN", $ficha.isbn, id: AXID.fichaISBN).frame(width: 150, alignment: .leading)
                    field("Idioma", $ficha.language, id: AXID.fichaLanguage).frame(width: 80, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 14) {
                    field("Editorial", $ficha.publisher, id: AXID.fichaPublisher)
                    HStack(alignment: .top, spacing: 10) {
                        field("Año", $ficha.year, id: AXID.fichaYear).frame(width: 80, alignment: .leading)
                        field("ISBN", $ficha.isbn, id: AXID.fichaISBN).frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                        field("Idioma", $ficha.language, id: AXID.fichaLanguage).frame(width: 72, alignment: .leading)
                    }
                }
            }
            if editing && ficha.isDirty {
                (Text("Se guardará como ").foregroundStyle(Theme.text2) + Text(ficha.saveAsName).bold())
                    .font(AppFont.ui(12.5))
                    .accessibilityIdentifier(AXID.fichaSaveAs)
            }
            if let e = ficha.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(AppFont.ui(12.5)).foregroundStyle(Theme.danger) }
            if let w = ficha.warning { Label(w, systemImage: "exclamationmark.circle").font(AppFont.ui(12.5)).foregroundStyle(Color.orange) }
            VStack(alignment: .leading, spacing: 8) {
                if editing { offlineChoices }
                label("Categoría")
                FlowLayout(spacing: 8) {
                    ForEach(model.documentTypes, id: \.category.id) { c in
                        let on = LecturasCore.Category.typeID(ficha.categoryId) == c.category.id
                        Button {
                            ficha.categoryId = c.category.id
                            if !editing { _ = ficha.save() }
                        } label: {
                            Text(c.category.name).font(AppFont.ui(13, .medium))
                                .foregroundStyle(on ? Color.white : Theme.text)
                                .padding(.horizontal, 13).frame(height: 32)
                                .background(Capsule().fill(on ? Theme.accent : Theme.bar))
                                .overlay(Capsule().strokeBorder(on ? Color.clear : Theme.chipBorder))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier(AXID.fichaCategory(c.category.id))
                    }
                    Button { newCategoryName = ""; newCategory = true } label: {
                        Text("+ Nueva categoría").font(AppFont.ui(13, .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 13).frame(height: 32)
                            .overlay(Capsule().strokeBorder(Theme.chipBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    }
                    .buttonStyle(.plain)
                }
            }
            tagsField
            VStack(alignment: .leading, spacing: 3) {
                Text("Cargado el \(Format.date(ficha.book.addedAt, timeZone: .current))")
                Text("Archivo original: \(ficha.book.originalName)")
                Text(model.annotationCounts(ficha.book.id))
            }
            .font(AppFont.ui(12.5)).foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ t: String) -> some View { Text(t).font(AppFont.ui(12.5, .semibold)).foregroundStyle(Theme.text2) }

    private func field(_ title: String, _ value: Binding<String>, id: String, large: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            label(title)
            if editing {
                TextField(title, text: value)
                    .textFieldStyle(.plain)
                    .font(AppFont.ui(large ? 15 : 14))
                    .padding(.horizontal, 11)
                    .frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.paper))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.chipBorder))
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(id)
                    .onSubmit { if footer == nil { saveEdits() } }
            } else {
                Text(value.wrappedValue.isEmpty ? "—" : value.wrappedValue)
                    .font(large ? AppFont.serif(19, .semibold) : AppFont.ui(14))
                    .foregroundStyle(value.wrappedValue.isEmpty ? Theme.text2 : Theme.text)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .accessibilityLabel("\(title): \(value.wrappedValue)")
                    .accessibilityIdentifier(id)
            }
        }
    }

    @ViewBuilder private var offlineChoices: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let guess = suggestion {
                let tags = guess.tags.filter { name in !ficha.tags.contains { TagRules.key($0) == TagRules.key(name) } }
                let category = Category.builtins.first { $0.slug == guess.category && $0.id != ficha.categoryId }
                if category != nil || !tags.isEmpty {
                    label("Sugerencias sin conexión")
                    FlowLayout(spacing: 6) {
                        if let category {
                            Chip(title: category.name, selected: false) { ficha.categoryId = category.id }
                        }
                        ForEach(tags, id: \.self) { tag in
                            Chip(title: "+ " + tag, selected: false) {
                                let pending = ficha.tagInput
                                ficha.commitTag(tag)
                                ficha.tagInput = pending
                            }
                        }
                    }
                }
            }
        }
        .task(id: ficha.book.id) {
            suggestion = nil
            let book = ficha.book
            let lib = model.worker
            let result = await Task.detached(priority: .utility) { try? lib.offlineSuggestions(for: book) }.value
            if !Task.isCancelled { suggestion = result }
        }
    }

    private var tagsField: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Etiquetas")
            FlowLayout(spacing: 6) {
                ForEach(ficha.tags, id: \.self) { t in
                    HStack(spacing: 4) {
                        Text(t).font(AppFont.ui(13, .medium))
                        Button { ficha.removeTag(t); if !editing { _ = ficha.save() } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Quitar \(t)")
                    }
                    .foregroundStyle(Theme.accentText)
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Capsule().fill(Theme.accentSoft))
                }
                TextField(ficha.tags.isEmpty ? "Agregar etiqueta" : "", text: $ficha.tagInput)
                    .textFieldStyle(.plain)
                    .font(AppFont.ui(13.5))
                    .frame(minWidth: 140)
                    .focused($tagFocused)
                    .onSubmit { commitTyped() }
                    .onChange(of: ficha.tagInput) { _, v in if v.contains(",") { commitTyped() } }
                    .accessibilityLabel("Agregar etiqueta")
                    .accessibilityIdentifier(AXID.fichaTagInput)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.paper))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(tagFocused ? Theme.accent : Theme.chipBorder, lineWidth: tagFocused ? 1.5 : 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AXID.fichaTags)
            if !ficha.tagInput.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(ficha.suggestions.enumerated()), id: \.element.tag.id) { i, s in
                        Button { ficha.commitTag(s.tag.name); if !editing { _ = ficha.save() } } label: {
                            HStack {
                                Text(s.tag.name).font(AppFont.ui(13.5)).foregroundStyle(Theme.text)
                                Spacer()
                                Text(s.books == 1 ? "1 libro" : "\(s.books) libros").font(AppFont.ui(12.5)).foregroundStyle(Theme.text2)
                            }
                            .padding(.horizontal, 10).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 7).fill(i == 0 ? Theme.chip : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(AXID.fichaTagSuggestion(i))
                    }
                    if ficha.canCreateTyped {
                        Button { commitTyped() } label: {
                            Text("Crear «\(TagRules.clean(ficha.tagInput))»").font(AppFont.ui(13.5)).foregroundStyle(Theme.accentText)
                                .padding(.horizontal, 10).frame(height: 32).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(5)
                .frame(width: 230)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.paper).shadow(color: .black.opacity(0.14), radius: 10, y: 4))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
            }
        }
    }

    /// ⏎ or «,» commits what is typed: an existing tag with the same key is reused (its spelling wins), else created.
    private func commitTyped() {
        ficha.commitTag()
        if !editing { _ = ficha.save() }
    }

    private func saveEdits() {
        if ficha.save() { editing = false }
    }

    // MARK: Actions (view mode)

    private var actions: some View {
        Group {
            if editing {
                HStack(spacing: 10) {
                    Button("Cancelar") { ficha.revert(); editing = false }.buttonStyle(BorderedButtonStyle())
                    Spacer()
                    Button("Guardar") { saveEdits() }
                        .buttonStyle(AccentButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier(AXID.fichaSave)
                }
            } else {
                // Every action in one row when it fits; on narrow widths the secondary ones go to «Más».
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        deleteButton
                        ExportMenu(book: ficha.book).accessibilityIdentifier(AXID.fichaExport)
                        Spacer(minLength: 10)
                        editButton
                        libretaButton
                        readButton
                    }
                    HStack(spacing: 10) {
                        Menu {
                            Button("Editar") { editing = true }
                            if ficha.book.format == .pdf {
                                Button("Abrir en Libreta") { Task { await LibretaActions.openInLibreta(app: app, book: ficha.book) } }
                            }
                            ExportMenuItems(book: ficha.book)
                            Divider()
                            Button("Eliminar…", role: .destructive) { confirmDelete = true }
                        } label: {
                            Text("Más").font(AppFont.ui(14, .medium)).foregroundStyle(Theme.text)
                                .padding(.horizontal, 14).frame(height: 38)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.bar))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.chipBorder))
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Más acciones")
                        .accessibilityIdentifier(AXID.fichaMore)
                        Spacer(minLength: 10)
                        readButton
                    }
                }
            }
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) { confirmDelete = true } label: { Text("Eliminar").foregroundStyle(Theme.danger) }
            .buttonStyle(BorderedButtonStyle())
            .fixedSize()
            .accessibilityIdentifier(AXID.fichaDelete)
    }

    private var editButton: some View {
        Button("Editar") { editing = true }.buttonStyle(BorderedButtonStyle()).fixedSize().accessibilityIdentifier(AXID.fichaEdit)
    }

    private var libretaButton: some View {
        Button("Abrir en Libreta") {
            Task { await LibretaActions.openInLibreta(app: app, book: ficha.book) }
        }
        .buttonStyle(BorderedButtonStyle())
        .fixedSize()
        .disabled(ficha.book.format != .pdf)
        .help(ficha.book.format == .pdf ? "Abre una copia del PDF en Libreta" : "Libreta abre PDF, no EPUB")
        .accessibilityIdentifier(AXID.fichaLibreta)
    }

    private var readButton: some View {
        Button(ProgressText.readButton(ficha.book)) { PerfMarks.readTapped = Date(); app.openReader(ficha.book.id) }
            .buttonStyle(AccentButtonStyle())
            .fixedSize()
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier(AXID.fichaRead)
    }
}

/// «Exportar»: .lecturas, PDF con anotaciones (PDF), notas .libreta, notas como PDF.
struct ExportMenu: View {
    @EnvironmentObject var app: AppModel
    let book: Book
    var label = "Exportar"

    var body: some View {
        Menu {
            ExportMenuItems(book: book)
        } label: {
            Text(label).font(AppFont.ui(14, .medium)).foregroundStyle(Theme.text)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.bar))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.chipBorder))
    }
}

/// The «Exportar» entries (the ficha's «Exportar» menu and its narrow «Más» menu).
struct ExportMenuItems: View {
    @EnvironmentObject var app: AppModel
    let book: Book

    var body: some View {
        Button("Libro con anotaciones (.lecturas)…") { Task { await ExportActions.lecturas(app: app, book: book) } }
        if book.format == .pdf {
            Button("PDF con anotaciones…") { Task { await ExportActions.annotatedPDF(app: app, book: book) } }
        }
        Button("Notas para Libreta (.libreta)…") { Task { await ExportActions.notesPackage(app: app, book: book) } }
        Button("Notas como PDF…") { Task { await ExportActions.notesPDFReporting(app: app, book: book) } }
    }
}

extension View {
    @ViewBuilder func checkboxStyle() -> some View {
        #if os(macOS)
        self.toggleStyle(.checkbox)
        #else
        self
        #endif
    }
}
