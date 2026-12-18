import LibretaCore
import MochilaSyncCore
import MochilaSyncUI
import SwiftUI

/// Modal prompts of the library.
enum LibraryPrompt: Identifiable {
    case newFolder(parentId: String?)
    case renameNotebook(id: String, title: String)
    case renameFolder(id: String, title: String)

    var id: String {
        switch self {
        case .newFolder(let p): return "newFolder.\(p ?? "root")"
        case .renameNotebook(let id, _): return "renameNotebook.\(id)"
        case .renameFolder(let id, _): return "renameFolder.\(id)"
        }
    }

    var title: String {
        switch self {
        case .newFolder: return "Nueva carpeta"
        case .renameNotebook: return "Renombrar libreta"
        case .renameFolder: return "Renombrar carpeta"
        }
    }

    var initialText: String {
        switch self {
        case .newFolder: return ""
        case .renameNotebook(_, let t), .renameFolder(_, let t): return t
        }
    }

    var confirm: String {
        if case .newFolder = self { return "Crear" }
        return "Renombrar"
    }
}

/// «Mover a…» target picker.
struct MoveRequest: Identifiable {
    enum Item { case notebook(String), folder(String) }
    var item: Item
    var id: String {
        switch item {
        case .notebook(let id): return "n.\(id)"
        case .folder(let id): return "f.\(id)"
        }
    }
}

/// The library's sidebar (docs/mockups/Library: Biblioteca, Carpetas, Papelera).
struct LibrarySidebar: View {
    @Bindable var library: LibraryModel
    /// «Mis dispositivos» (hidden when the build has no sync service).
    var sync: SyncAppHost? = nil
    var onPrompt: (LibraryPrompt) -> Void
    var onMove: (MoveRequest) -> Void

    var body: some View {
        #if os(macOS)
        // A `.sidebar` List on macOS draws no section footers: the note sits under the list instead (round 4).
        VStack(spacing: 0) {
            list
            footer.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Theme.sidebar)
        #else
        list
        #endif
    }

    private var list: some View {
        List(selection: Binding(get: { library.section }, set: { if let s = $0 { library.section = s } })) {
            Section("Biblioteca") {
                row("Todas las libretas", systemImage: "books.vertical", id: AccessibilityID.sidebarAll).tag(LibrarySection.all)
                row("Favoritas", systemImage: "star", id: AccessibilityID.sidebarFavorites).tag(LibrarySection.favorites)
                row("Recientes", systemImage: "clock", id: AccessibilityID.sidebarRecents).tag(LibrarySection.recents)
            }
            Section("Carpetas") {
                ForEach(library.flatFolders) { node in
                    folderRow(node).tag(LibrarySection.folder(node.id))
                }
                Button {
                    onPrompt(.newFolder(parentId: nil))
                } label: {
                    Label("Nueva carpeta", systemImage: "folder.badge.plus").foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Nueva carpeta")
            }
            if let sync {
                devicesSection(sync)
            }
            Section {
                row(library.trashCount > 0 ? "Papelera · \(library.trashCount)" : "Papelera", systemImage: "trash",
                    id: AccessibilityID.sidebarTrash)
                    .tag(LibrarySection.trash)
            } footer: {
                #if os(iOS)
                footer.padding(.top, 6)
                #endif
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .accessibilityLabel("Biblioteca")
    }

    /// «Mis dispositivos» between Carpetas and Papelera (docs/2026/12-15-sincronizacion-local/ui/Libreta.html):
    /// this device with its free space, each paired device with where it is, and «Vincular dispositivo / otro».
    @ViewBuilder private func devicesSection(_ sync: SyncAppHost) -> some View {
        let state = sync.service.state
        Section("Mis dispositivos") {
            SyncSidebarThisDevice(config: sync.config).tag(LibrarySection.sync(.devices))
            // Without the OS permission paired devices stay reachable, as on the main screen; only «off» hides them.
            if SyncRoute.listsDevices(state.consent) {
                ForEach(state.devices) { d in
                    SyncSidebarDeviceRow(device: d, paused: state.paused, now: sync.config.now())
                        .tag(LibrarySection.sync(.status(d.pin.string)))
                }
                SyncSidebarPairRow(hasDevices: !state.devices.isEmpty).tag(LibrarySection.sync(.pairing))
            }
        }
    }

    private var footer: some View {
        let state = sync?.service.state
        return Text(SyncFooter.text(consent: state?.consent, devices: state?.devices.count ?? 0, exportExtension: ".libreta"))
            .scaledFont(11.5, relativeTo: .caption)
            .foregroundStyle(Theme.secondaryText)
            .lineLimit(4)
            .accessibilityIdentifier(AccessibilityID.sidebarFooter)
    }

    private func row(_ title: String, systemImage: String, id: String) -> some View {
        // One element per row: the Label would hand the identifier to both its icon and its text.
        Label(title, systemImage: systemImage)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(id)
            .accessibilityLabel(title)
    }

    private func folderRow(_ node: FolderNode) -> some View {
        Label(node.folder.title, systemImage: "folder")
            .padding(.leading, Double(node.depth) * 16)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(AccessibilityID.sidebarFolder(node.id))
            .accessibilityLabel("Carpeta \(node.folder.title)")
            .dropDestination(for: String.self) { ids, _ in
                for id in ids where id.hasPrefix("notebook:") {
                    library.moveNotebook(String(id.dropFirst(9)), to: node.id)
                }
                return true
            }
            .contextMenu {
                Button("Renombrar…") { onPrompt(.renameFolder(id: node.id, title: node.folder.title)) }
                Button("Nueva subcarpeta…") { onPrompt(.newFolder(parentId: node.id)) }
                Button("Mover a…") { onMove(MoveRequest(item: .folder(node.id))) }
                Divider()
                Button("Mover a la Papelera", role: .destructive) { library.requestTrashFolder(node.id, sync: sync) }
            }
    }
}

/// The library's main area: header, folder chips, then the covers grid, the search results or the trash.
/// The sidebar's state and its show / hide action (iPad library header).
struct SidebarToggle {
    var shown: Bool
    var toggle: () -> Void
}

struct LibraryContentView: View {
    @Bindable var library: LibraryModel
    let app: AppModel
    var onNewNotebook: () -> Void
    var onPrompt: (LibraryPrompt) -> Void
    var onMove: (MoveRequest) -> Void
    var onChangeCover: (Notebook) -> Void
    var onImportPDF: () -> Void
    var onImportLibreta: () -> Void
    var onExport: (Notebook, FileKind) -> Void
    /// iPad: the library hides the navigation bar, so the header carries the sidebar's show / hide button.
    var sidebar: SidebarToggle? = nil

    var body: some View {
        Group {
            if case .sync(let route) = library.section, let sync = app.sync {
                syncScreens(sync, route: route)
            } else {
                libraryBody
            }
        }
        .sheet(item: $library.folderPendingTrash) { pending in
            SyncSubtreeSheet(pending: pending, onCancel: { library.folderPendingTrash = nil }) {
                library.folderPendingTrash = nil
                library.trashFolder(pending.id)
            }
        }
    }

    /// «Mis dispositivos», pairing, «Qué sincronizar» and a device's status (MochilaSyncUI) in the main area.
    private func syncScreens(_ sync: SyncAppHost, route: SyncRoute) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if sidebar != nil {
                HStack { sidebarButton; Spacer() }.padding(.horizontal, 24).padding(.top, 8)
            }
            SyncScreen(service: sync.service, config: sync.config,
                       route: Binding(get: { route }, set: { library.section = .sync($0) }))
        }
        .background(Theme.libraryBackground)
        .tint(Theme.accent)
    }

    private var libraryBody: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.border)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if library.isSearching {
                        SearchResultsView(library: library, app: app)
                    } else if library.section == .trash {
                        TrashView(library: library, app: app)
                    } else {
                        if !library.subfolders.isEmpty || library.section == .all || library.currentFolderId != nil {
                            chips.padding(.bottom, 26)
                        }
                        grid
                    }
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.libraryBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.library)
    }

    // MARK: Header

    /// One row when it fits (title · search · sort · «+ Nueva», as in the mockup); in narrow windows (iPad portrait
    /// with the sidebar, Split View) the search field goes to a second full-width row, so nothing is clipped.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                sidebarButton
                title
                Spacer(minLength: 12)
                search.frame(width: 280)
                sortMenu
                newMenu
            }
            .frame(height: 56)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    sidebarButton
                    title
                    Spacer(minLength: 8)
                    sortMenu
                    newMenu
                }
                search.frame(maxWidth: .infinity)
            }
            .padding(.vertical, 10)
        }
        .padding(.horizontal, 24)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var sidebarButton: some View {
        if let sidebar {
            Button(action: sidebar.toggle) {
                Image(systemName: "sidebar.left")
                    .scaledFont(17, relativeTo: .body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primaryText)
            .accessibilityLabel(sidebar.shown ? "Ocultar barra lateral" : "Mostrar barra lateral")
            .accessibilityIdentifier(AccessibilityID.librarySidebarToggle)
        }
    }

    private var title: some View {
        Text(library.isSearching ? "Resultados" : library.sectionTitle)
            .scaledFont(18, weight: .bold, relativeTo: .title3)
            .foregroundStyle(Theme.primaryText)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(-1)
            .accessibilityIdentifier(AccessibilityID.libraryTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private var search: some View {
        TextField("Buscar en libretas, texto y PDFs", text: $library.searchText)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Buscar")
            .accessibilityIdentifier(AccessibilityID.librarySearch)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Ordenar por", selection: $library.sort) {
                ForEach(LibrarySort.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text("Ordenar: \(library.sort.displayName)")
        }
        .borderlessMenuStyle()
        .fixedSize()
        .accessibilityLabel("Ordenar: \(library.sort.displayName)")
        .accessibilityIdentifier(AccessibilityID.librarySort)
    }

    private var newMenu: some View {
        Menu {
            Button("Libreta…", action: onNewNotebook)
                .accessibilityIdentifier(AccessibilityID.libraryNewNotebook)
            Button("Carpeta…") { onPrompt(.newFolder(parentId: library.currentFolderId)) }
                .accessibilityIdentifier(AccessibilityID.libraryNewFolder)
            Divider()
            Button("Importar PDF…", action: onImportPDF)
                .accessibilityIdentifier(AccessibilityID.libraryImportPDF)
            Button("Importar .libreta…", action: onImportLibreta)
                .accessibilityIdentifier(AccessibilityID.libraryImportLibreta)
        } label: {
            Text("+ Nueva").fontWeight(.semibold)
        }
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .tint(Theme.accent)
        .fixedSize()
        .accessibilityLabel("Nueva")
        .accessibilityIdentifier(AccessibilityID.libraryNew)
    }

    // MARK: Folder chips

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(library.subfolders, id: \.folder.id) { item in
                    Button {
                        library.section = .folder(item.folder.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder").foregroundStyle(Theme.accent)
                            Text("\(item.folder.title) · \(item.count)").fontWeight(.medium)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 52)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Carpeta \(item.folder.title), \(LibraryFormat.items(item.count))")
                    .accessibilityIdentifier(AccessibilityID.folderChip(item.folder.id))
                    .dropDestination(for: String.self) { ids, _ in
                        for id in ids where id.hasPrefix("notebook:") { library.moveNotebook(String(id.dropFirst(9)), to: item.folder.id) }
                        return true
                    }
                    .contextMenu {
                        Button("Renombrar…") { onPrompt(.renameFolder(id: item.folder.id, title: item.folder.title)) }
                        Button("Mover a…") { onMove(MoveRequest(item: .folder(item.folder.id))) }
                        Divider()
                        Button("Mover a la Papelera", role: .destructive) {
                            library.requestTrashFolder(item.folder.id, sync: app.sync)
                        }
                    }
                }
                Button(action: onImportPDF) {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.badge.plus")
                        Text("Importar PDF…").fontWeight(.medium)
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 14)
                    .frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Importar PDF")
            }
        }
    }

    // MARK: Grid

    private static let coverWidth = 140.0

    private var grid: some View {
        Group {
            if library.notebooks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "book.closed").scaledFont(40, relativeTo: .title3).foregroundStyle(Theme.secondaryText)
                    Text(emptyText).foregroundStyle(Theme.secondaryText)
                    if library.section != .favorites && library.section != .recents {
                        Button("Nueva libreta", action: onNewNotebook).buttonStyle(.borderedProminent).tint(Theme.accent)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityID.libraryEmpty)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.coverWidth, maximum: Self.coverWidth + 40), spacing: 20, alignment: .top)],
                          alignment: .leading, spacing: 26) {
                    // Every cover sits at the bottom of a slot as tall as the tallest cover, so titles and dates line
                    // up across a row whatever the paper (A4, Carta, apaisado, PDF…).
                    let slot = NotebookCell.coverSlotHeight(library.notebooks, width: Self.coverWidth)
                    ForEach(library.notebooks, id: \.notebook.id) { summary in
                        NotebookCell(summary: summary, app: app, library: library, coverWidth: Self.coverWidth, coverSlot: slot,
                                     onPrompt: onPrompt, onMove: onMove, onChangeCover: onChangeCover, onExport: onExport)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AccessibilityID.libraryGrid)
            }
        }
    }

    private var emptyText: String {
        switch library.section {
        case .favorites: return "Todavía no hay libretas favoritas"
        case .recents: return "Todavía no abriste ninguna libreta"
        case .folder: return "Esta carpeta está vacía"
        default: return "Tu biblioteca está vacía"
        }
    }
}

/// One notebook of the grid: cover, title, «fecha · N pág.», context menu.
struct NotebookCell: View {
    let summary: NotebookSummary
    let app: AppModel
    let library: LibraryModel
    let coverWidth: Double
    /// Height of the cover's slot (the tallest cover of the grid): the cover is bottom-aligned in it.
    var coverSlot: Double = 0
    var onPrompt: (LibraryPrompt) -> Void
    var onMove: (MoveRequest) -> Void
    var onChangeCover: (Notebook) -> Void
    var onExport: (Notebook, FileKind) -> Void

    private var notebook: Notebook { summary.notebook }
    private var subtitle: String {
        var s = LibraryFormat.date(notebook.updatedAt) + " · " + LibraryFormat.pages(summary.pageCount)
        if case .pdf = summary.firstPage?.background { s += " · PDF" }
        return s
    }

    /// The tallest cover among `summaries` at `width` (covers take their first page's proportions).
    static func coverHeight(_ summary: NotebookSummary, width: Double) -> Double {
        CoverRenderer.coverSize(for: summary.firstPage?.paper ?? summary.notebook.defaultPaper, width: width).height
    }

    static func coverSlotHeight(_ summaries: [NotebookSummary], width: Double) -> Double {
        summaries.map { coverHeight($0, width: width) }.max() ?? 0
    }

    var body: some View {
        Button {
            app.openNotebook(notebook.id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    NotebookCoverView(notebook: notebook, firstPage: summary.firstPage, width: coverWidth, service: app.thumbnails)
                        .accessibilityIdentifier(AccessibilityID.notebookCover(notebook.id))
                        .accessibilityValue(Text(verbatim: "\(notebook.cover.design.rawValue)|\(notebook.cover.color)|\(notebook.cover.showTitle)"))
                    if notebook.favorite {
                        Image(systemName: "star.fill")
                            .scaledFont(11, relativeTo: .caption)
                            .foregroundStyle(.yellow)
                            .padding(5)
                            .background(Circle().fill(.black.opacity(0.35)))
                            .padding(6)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: coverWidth, height: max(coverSlot, Self.coverHeight(summary, width: coverWidth)), alignment: .bottom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notebook.title)
                        .scaledFont(13, weight: .medium, relativeTo: .subheadline)
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(2, reservesSpace: true)
                    Text(subtitle)
                        .scaledFont(11.5, relativeTo: .caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                .frame(width: coverWidth, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(notebook.title), \(subtitle)")
        .accessibilityHint("Abre la libreta")
        .accessibilityIdentifier(AccessibilityID.notebook(notebook.id))
        .draggable("notebook:\(notebook.id)")
        .contextMenu {
            Button("Abrir") { app.openNotebook(notebook.id) }
            Divider()
            Button("Renombrar…") { onPrompt(.renameNotebook(id: notebook.id, title: notebook.title)) }
            Button("Cambiar portada…") { onChangeCover(notebook) }
            Button("Duplicar") { library.duplicateNotebook(notebook.id) }
            Button("Mover a…") { onMove(MoveRequest(item: .notebook(notebook.id))) }
            Menu("Exportar") {
                Button("Libreta (.libreta)…") { onExport(notebook, .libreta) }
                Button("PDF…") { onExport(notebook, .pdf) }
            }
            Button(notebook.favorite ? "Quitar de Favoritas" : "Añadir a Favoritas") {
                library.setFavorite(notebook.id, !notebook.favorite)
            }
            Divider()
            Button("Eliminar", role: .destructive) { library.trashNotebook(notebook.id) }
        }
    }
}

/// Search results: notebooks by title, typed text and PDF text, with page thumbnails; opens at the page.
struct SearchResultsView: View {
    let library: LibraryModel
    let app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if library.searchResults.isEmpty {
                Text("Sin resultados para «\(library.searchText)»")
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.top, 40)
            }
            ForEach(library.searchResults) { result in
                Button {
                    app.openNotebook(result.hit.notebookId, pageId: result.hit.pageId)
                } label: {
                    HStack(alignment: .top, spacing: 14) {
                        if let pageId = result.hit.pageId {
                            PageThumbnailView(pageId: pageId, aspect: result.pageAspect, width: 60, version: "\(library.revision)",
                                              service: app.thumbnails)
                                .overlay(Rectangle().stroke(Theme.border))
                        } else if let nb = library.notebook(result.hit.notebookId) {
                            NotebookCoverView(notebook: nb, firstPage: nil, width: 60, service: app.thumbnails)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.hit.notebookTitle).scaledFont(13, weight: .semibold, relativeTo: .subheadline)
                            Text(kindLabel(result.hit)).scaledFont(11.5, relativeTo: .caption).foregroundStyle(Theme.secondaryText)
                            Text(SearchHighlight.attributed(result.hit)).scaledFont(12.5, relativeTo: .subheadline).lineLimit(3)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(result.hit.notebookTitle), \(kindLabel(result.hit)): \(result.hit.text)")
                .accessibilityIdentifier(AccessibilityID.searchHit(result.index))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.searchResults)
    }

    private func kindLabel(_ hit: SearchHit) -> String {
        switch hit.kind {
        case .notebook: return "Título"
        case .text: return "Texto · página \(hit.pageNumber ?? 1)"
        case .pdf: return "PDF · página \(hit.pageNumber ?? 1)"
        }
    }
}

/// Papelera: restore or delete forever (notebooks, folders, pages).
struct TrashView: View {
    let library: LibraryModel
    let app: AppModel
    /// The permanent deletion waiting for confirmation.
    @State private var confirming: TrashConfirmation?

    var body: some View {
        content
            .confirmationDialog(confirming?.title ?? "", isPresented: Binding(get: { confirming != nil },
                                                                              set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { c in
                Button(c.button, role: .destructive) { perform(c) }
                    .accessibilityIdentifier(AccessibilityID.trashConfirm)
                Button("Cancelar", role: .cancel) {}
            } message: { c in
                Text(c.message)
            }
    }

    /// Synchronized deletions: listed once, in the sync section (review fix 3).
    private var syncTrashed: Set<String> { app.sync?.syncTrashed(in: library.trash) ?? [] }

    private func perform(_ c: TrashConfirmation) {
        switch c.action {
        case .empty: library.emptyTrash(keeping: syncTrashed)
        case .notebook(let id): library.deleteNotebookForever(id)
        case .folder(let id): library.deleteFolderForever(id)
        case .page(let id): library.deletePagesForever([id])
        }
        confirming = nil
    }

    private var content: some View {
        let trash = library.trash.hiding(syncTrashed)
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Lo que está en la Papelera se elimina definitivamente a los 30 días.")
                    .scaledFont(12.5, relativeTo: .subheadline).foregroundStyle(Theme.secondaryText)
                Spacer()
                if trash.count > 0 {
                    Button("Vaciar Papelera", role: .destructive) { confirming = .emptyTrash(count: trash.count) }
                        .accessibilityIdentifier(AccessibilityID.trashEmpty)
                }
            }
            if let sync = app.sync, sync.service.state.consent == .on {
                SyncTrashSection(service: sync.service, config: sync.config)
            }
            if trash.count == 0 && (app.sync?.service.state.trash.isEmpty ?? true) {
                Text("La Papelera está vacía").foregroundStyle(Theme.secondaryText).padding(.top, 40)
            }
            if !trash.notebooks.isEmpty {
                Text("Libretas").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 20, alignment: .top)], alignment: .leading, spacing: 22) {
                    ForEach(trash.notebooks) { nb in
                        VStack(alignment: .leading, spacing: 6) {
                            NotebookCoverView(notebook: nb, firstPage: nil, width: 140, service: app.thumbnails).opacity(0.8)
                            Text(nb.title).scaledFont(13, weight: .medium, relativeTo: .subheadline).lineLimit(2)
                            if let purge = LibraryFormat.purge(deletedAt: nb.deletedAt) {
                                Text(purge).scaledFont(11.5, relativeTo: .caption).foregroundStyle(Theme.secondaryText)
                            }
                            HStack(spacing: 6) {
                                Button("Restaurar") { library.restoreNotebook(nb.id) }
                                    .accessibilityIdentifier(AccessibilityID.trashRestore(nb.id))
                                Button("Eliminar", role: .destructive) { confirming = .notebook(nb) }
                                    .accessibilityLabel("Eliminar definitivamente")
                                    .accessibilityIdentifier(AccessibilityID.trashDelete(nb.id))
                            }
                            .controlSize(.small)
                        }
                        .frame(width: 140, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier(AccessibilityID.trashNotebook(nb.id))
                    }
                }
            }
            if !trash.folders.isEmpty {
                Text("Carpetas").font(.headline)
                ForEach(trash.folders) { f in
                    HStack {
                        Label(f.title, systemImage: "folder")
                        if let purge = LibraryFormat.purge(deletedAt: f.deletedAt) {
                            Text(purge).scaledFont(11.5, relativeTo: .caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        Button("Restaurar") { library.restoreFolder(f.id) }
                            .accessibilityIdentifier(AccessibilityID.trashRestore(f.id))
                        Button("Eliminar definitivamente", role: .destructive) { confirming = .folder(f) }
                            .accessibilityIdentifier(AccessibilityID.trashDelete(f.id))
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(AccessibilityID.trashFolder(f.id))
                }
            }
            if !library.trash.pages.isEmpty {
                Text("Páginas").font(.headline)
                ForEach(library.trash.pages) { p in
                    HStack(spacing: 12) {
                        PageThumbnailView(pageId: p.id, aspect: p.paper.height / max(p.paper.width, 1), width: 44,
                                          version: "\(p.updatedAt)", service: app.thumbnails)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(library.trash.pageName(p))
                                .accessibilityIdentifier(AccessibilityID.trashPageName(p.id))
                            if let purge = LibraryFormat.purge(deletedAt: p.deletedAt) {
                                Text(purge).scaledFont(11.5, relativeTo: .caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        Spacer()
                        Button("Restaurar") { library.restorePages([p.id]) }
                            .accessibilityIdentifier(AccessibilityID.trashRestore(p.id))
                        Button("Eliminar definitivamente", role: .destructive) {
                            confirming = .page(p, notebookTitle: library.trash.pageInfo[p.id]?.title
                                                   ?? library.notebook(p.notebookId)?.title ?? "")
                        }
                            .accessibilityIdentifier(AccessibilityID.trashDelete(p.id))
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                }
            }
        }
    }
}

/// The subtree explanation before a synchronized folder goes to the Papelera (a sheet so the buttons carry
/// identifiers on macOS).
struct SyncSubtreeSheet: View {
    let pending: SyncFolderTrash
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(pending.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(pending.message).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancelar", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(SyncAccessibilityID.subtreeCancel)
                Button("Mover a la Papelera", role: .destructive, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .accessibilityIdentifier(SyncAccessibilityID.subtreeConfirm)
            }
        }
        .padding(24)
        .frame(minWidth: 320, idealWidth: 440)
    }
}

/// A permanent deletion from the Papelera, confirmed first (same wording as Android).
struct TrashConfirmation: Equatable {
    enum Action: Equatable {
        case empty
        case notebook(String)
        case folder(String)
        case page(String)
    }

    var action: Action
    var title: String
    var message: String
    var button: String

    static func emptyTrash(count: Int) -> TrashConfirmation {
        let items = LibraryFormat.items(count)
        return TrashConfirmation(action: .empty, title: "Vaciar Papelera",
                                 message: "Se eliminará para siempre todo lo que hay en la Papelera (\(items)).",
                                 button: "Vaciar Papelera")
    }

    static func notebook(_ nb: Notebook) -> TrashConfirmation {
        TrashConfirmation(action: .notebook(nb.id), title: "¿Eliminar «\(nb.title)» definitivamente?",
                          message: "Se eliminará para siempre la libreta con todas sus páginas.", button: "Eliminar definitivamente")
    }

    static func folder(_ f: Folder) -> TrashConfirmation {
        TrashConfirmation(action: .folder(f.id), title: "¿Eliminar la carpeta «\(f.title)» definitivamente?",
                          message: "Se eliminará para siempre la carpeta con todo lo que contiene.", button: "Eliminar definitivamente")
    }

    static func page(_ p: Page, notebookTitle: String) -> TrashConfirmation {
        TrashConfirmation(action: .page(p.id), title: "¿Eliminar la página definitivamente?",
                          message: "Se eliminará para siempre esta página de «\(notebookTitle)».", button: "Eliminar definitivamente")
    }
}

/// Text prompt sheet (new folder, rename).
struct PromptSheet: View {
    let prompt: LibraryPrompt
    var onDone: (String?) -> Void
    @State private var text: String = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title).font(.headline)
            TextField("Nombre", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { onDone(text) }
                .accessibilityIdentifier(AccessibilityID.promptField)
                .accessibilityLabel("Nombre")
            HStack {
                Spacer()
                Button("Cancelar") { onDone(nil) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier(AccessibilityID.promptCancel)
                Button(prompt.confirm) { onDone(text) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AccessibilityID.promptConfirm)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { text = prompt.initialText; focused = true }
    }
}

/// «Mover a…»: the library root or a folder.
struct MoveSheet: View {
    let library: LibraryModel
    let request: MoveRequest
    var onDone: () -> Void

    private var excluded: Set<String> {
        guard case .folder(let id) = request.item else { return [] }
        // A folder cannot move into itself or its subtree.
        var out: Set<String> = [id]
        var changed = true
        while changed {
            changed = false
            for f in library.allFolders where f.parentId.map(out.contains) == true && !out.contains(f.id) {
                out.insert(f.id); changed = true
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mover a…").font(.headline)
            List {
                Button { move(to: nil) } label: { Label("Biblioteca (sin carpeta)", systemImage: "books.vertical") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(AccessibilityID.moveTarget(nil))
                ForEach(library.flatFolders.filter { !excluded.contains($0.id) }) { node in
                    Button { move(to: node.id) } label: {
                        Label(node.folder.title, systemImage: "folder").padding(.leading, Double(node.depth) * 16)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(AccessibilityID.moveTarget(node.id))
                }
            }
            .frame(minHeight: 220)
            HStack { Spacer(); Button("Cancelar", action: onDone).keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 380, height: 360)
    }

    private func move(to folderId: String?) {
        switch request.item {
        case .notebook(let id): library.moveNotebook(id, to: folderId)
        case .folder(let id): library.moveFolder(id, to: folderId)
        }
        onDone()
    }
}
