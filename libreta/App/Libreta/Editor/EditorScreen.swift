import AppKit
import LibretaCore
import SwiftUI

/// The editor window content (docs/mockups/MacPdf + Main): top bar with back, title, «Página n de N», the tool
/// group and the notebook actions; the contextual tool row; the thumbnails sidebar; the canvas with the zoom
/// indicator; banners and sheets.
struct EditorScreen: View {
    @Bindable var model: EditorModel
    let app: AppModel
    @State private var addPageShown = false
    @State private var searchShown = false
    @State private var searchText = ""
    @State private var renameShown = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(Theme.border)
            ContextualToolRow(tools: model.tools, editor: model, paper: model.currentPage?.paper.color ?? .organic)
                .padding(.horizontal, 12)
                .background(Theme.chrome)
            Divider().overlay(Theme.border)
            HStack(spacing: 0) {
                if model.thumbnailsVisible {
                    ThumbnailSidebar(model: model, app: app)
                        .frame(width: 150)
                    Divider().overlay(Theme.border)
                }
                ZStack(alignment: .bottomTrailing) {
                    CanvasRepresentable(model: model, app: app)
                        .accessibilityElement(children: .contain)
                    Text(ZoomSteps.label(model.zoom))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.floating).shadow(color: .black.opacity(0.12), radius: 2, y: 1))
                        .padding(16)
                        .accessibilityLabel("Zoom \(ZoomSteps.label(model.zoom))")
                        .accessibilityIdentifier(AccessibilityID.zoomLabel)
                }
            }
        }
        .background(Theme.desk)
        .overlay(alignment: .bottom) { BannerView(message: $model.message).padding(.bottom, 54) }
        .sheet(item: $model.cropTarget) { target in CropSheet(model: model, target: target) }
        .sheet(item: $model.conversion) { c in ConversionSheet(model: model, conversion: c) }
        .sheet(item: Binding(get: { model.paperSheetPageId.map { PaperSheetRequest(pageId: $0) } },
                             set: { model.paperSheetPageId = $0?.pageId })) { req in
            PaperSheet(model: model, pageId: req.pageId)
        }
        .sheet(isPresented: $model.coverSheetShown) {
            NewNotebookView(draft: NotebookDraft(notebook: model.notebook), store: app.store, platform: app.platform, coverOnly: true) {
                model.coverSheetShown = false
            } onCreate: { draft in
                model.coverSheetShown = false
                model.setCover(draft.cover, title: draft.effectiveTitle)
            }
        }
        .sheet(isPresented: $renameShown) {
            PromptSheet(prompt: .renameNotebook(id: model.notebook.id, title: model.notebook.title)) { title in
                if let title { model.rename(title) }
                renameShown = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libretaShowEditorSearch)) { _ in searchShown = true }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if NSApp.isActive { model.reloadIfChangedExternally() }
        }
    }

    // MARK: Top bar

    private var backTitle: String {
        if let f = model.notebook.folderId, let folder = try? model.store.folder(f) { return "‹ \(folder.title)" }
        return "‹ Biblioteca"
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Button { app.closeEditor() } label: {
                Text(backTitle).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent).lineLimit(1)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .keyboardShortcut("[", modifiers: .command)
            .accessibilityLabel("Volver a la biblioteca")
            .accessibilityIdentifier(AccessibilityID.editorBack)
            Text(model.notebook.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .onTapGesture(count: 2) { renameShown = true }
                .accessibilityIdentifier(AccessibilityID.editorTitle)
                .accessibilityAddTraits(.isHeader)
            Text(model.pageLabel + (model.isPDFNotebook ? " · PDF" : ""))
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .accessibilityIdentifier(AccessibilityID.editorPageLabel)
            Spacer(minLength: 8)
            ToolGroupView(tools: model.tools, onFormula: insertFormula, onImage: insertImage) { _ in
                CanvasDocumentView.current?.toolChanged()
                // A tool picked in the bar leaves the keyboard on the page (shortcuts keep working).
                CanvasDocumentView.current?.claimKeyboardFocus()
            }
            Spacer(minLength: 8)
            barButton(systemImage: "arrow.uturn.backward", label: model.undoLabel, id: AccessibilityID.editorUndo) { model.undo() }
                .disabled(!model.canUndo)
            barButton(systemImage: "arrow.uturn.forward", label: model.redoLabel, id: AccessibilityID.editorRedo) { model.redo() }
                .disabled(!model.canRedo)
            barIcon(.thumbnails, label: model.thumbnailsVisible ? "Ocultar miniaturas" : "Mostrar miniaturas",
                    id: AccessibilityID.editorThumbnails) { model.thumbnailsVisible.toggle() }
            barIcon(.search, label: "Buscar en la libreta", id: AccessibilityID.editorSearch) { searchShown.toggle() }
                .popover(isPresented: $searchShown) { searchPopover }
            barIcon(.addPage, label: "Añadir página", id: AccessibilityID.editorAddPage) { addPageShown.toggle() }
                .popover(isPresented: $addPageShown) {
                    AddPagePopover(model: model) { addPageShown = false }
                }
            exportMenu
            moreMenu
        }
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .frame(height: 52)
        .background(Theme.chrome)
    }

    private func barButton(systemImage: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 15)).frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func barIcon(_ icon: AppIcon, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon: icon, size: 18).frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primaryText)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var exportMenu: some View {
        Menu {
            Button("Exportar PDF…") { export(.pdf, pages: nil) }
            Button("Exportar página como PDF…") { export(.pdf, pages: model.currentPage.map { [$0.id] }) }
            Button("Exportar página como PNG…") { export(.png, pages: nil) }
            Button("Exportar página como JPEG…") { export(.jpeg, pages: nil) }
            Divider()
            Button("Exportar libreta (.libreta)…") { export(.libreta, pages: nil) }
        } label: {
            // macOS menu buttons show only Image/Text labels (a Canvas icon would render nothing).
            Image(systemName: "square.and.arrow.up").font(.system(size: 15))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Exportar")
        .accessibilityLabel("Exportar")
        .accessibilityIdentifier(AccessibilityID.editorExport)
    }

    private var moreMenu: some View {
        Menu {
            Button("Cambiar papel…") { model.paperSheetPageId = model.currentPage?.id }
            Menu("Insertar PDF") {
                ForEach(EditorModel.PDFInsertion.allCases, id: \.self) { place in
                    Button(place.title) { insertPDF(atEnd: place == .atEnd) }
                }
            }
            .accessibilityIdentifier(AccessibilityID.editorInsertPDF)
            Divider()
            if let p = model.currentPage {
                Button("Duplicar página") { model.duplicatePage(p.id) }
                Button(p.bookmarked ? "Quitar marcador" : "Añadir marcador") { model.toggleBookmark(p.id) }
                Button("Eliminar página") { model.deletePages([p.id]) }.disabled(model.pages.count < 2)
            }
            Divider()
            Button("Acercar") { CanvasDocumentView.current?.zoomIn() }
            Button("Alejar") { CanvasDocumentView.current?.zoomOut() }
            Button("Ajustar al ancho") { CanvasDocumentView.current?.fitWidth() }
            Button("Ajustar a la página") { CanvasDocumentView.current?.fitPage() }
            Button("Tamaño real (100 %)") { CanvasDocumentView.current?.actualSize() }
            Divider()
            Button("Renombrar libreta…") { renameShown = true }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Más opciones")
        .accessibilityLabel("Más opciones")
        .accessibilityIdentifier(AccessibilityID.editorMore)
    }

    private var searchPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Buscar en esta libreta", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .accessibilityLabel("Buscar en esta libreta")
            let hits = searchText.trimmingCharacters(in: .whitespaces).isEmpty ? [] : model.search(searchText)
            if !searchText.isEmpty && hits.isEmpty {
                Text("Sin resultados").foregroundStyle(Theme.secondaryText).font(.system(size: 12))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hits.enumerated()), id: \.offset) { i, hit in
                        Button {
                            if let n = hit.pageNumber { model.goToPage(n - 1) }
                            searchShown = false
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Página \(hit.pageNumber ?? 1)").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                                Text(SearchHighlight.attributed(hit))
                                    .font(.system(size: 12)).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(AccessibilityID.searchHit(i))
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(14)
    }

    // MARK: Actions

    private func insertFormula() {
        guard let page = model.currentPage, let canvas = CanvasDocumentView.current else { return }
        let c = canvas.visibleCenter(on: model.currentPageIndex) ?? Point(page.paper.width / 2, page.paper.height / 3)
        model.tools.tool = .text
        model.beginFormula(pageId: page.id, at: Point(c.x - 120, c.y - 20))
        canvas.showTextEditor()
    }

    private func insertImage() {
        Task { @MainActor in
            guard let platform = app.platform else { return }
            let urls = await platform.chooseFiles([.image], multiple: true, prompt: "Insertar")
            let canvas = CanvasDocumentView.current
            for url in urls {
                guard let data = try? Data(contentsOf: url) else { continue }
                model.insertImage(data: data, center: canvas?.visibleCenter(on: model.currentPageIndex))
            }
            model.tools.tool = .lasso
        }
    }

    private func insertPDF(atEnd: Bool) {
        Task { @MainActor in
            guard let url = await app.platform?.chooseFiles([.pdf], multiple: false, prompt: "Insertar").first else { return }
            model.insertPDF(fileURL: url, atEnd: atEnd)
        }
    }

    private func export(_ kind: FileKind, pages: [String]?) {
        Task { @MainActor in
            do {
                let data: Data
                var name = model.notebook.title
                switch kind {
                case .pdf:
                    // Streamed into the chosen file in the background (progress banner with «Cancelar»).
                    model.commitTextIfNeeded()
                    if pages != nil { name += " — página \(model.currentPageIndex + 1)" }
                    let file = LibraryModel.fileName(name, ext: kind.fileExtension)
                    if let m = await app.exportPDF(notebookId: model.notebook.id, pageIds: pages, suggestedName: file) { model.message = m }
                    return
                case .png, .jpeg:
                    guard let p = model.currentPage else { return }
                    data = try model.exportPageImage(p.id, format: kind == .png ? .png : .jpeg)
                    name += " — página \(model.currentPageIndex + 1)"
                default:
                    // `.libreta` is streamed straight into the chosen file.
                    let file = LibraryModel.fileName(name, ext: kind.fileExtension)
                    if let url = try await app.platform?.saveFile(suggestedName: file, kind: kind, write: { try model.exportLibreta(to: $0) }) {
                        model.message = .notice("Exportado: \(url.lastPathComponent)")
                    }
                    return
                }
                if let url = await app.platform?.save(data, suggestedName: LibraryModel.fileName(name, ext: kind.fileExtension), kind: kind) {
                    model.message = .notice("Exportado: \(url.lastPathComponent)")
                }
            } catch {
                model.message = .error(error, context: "No se pudo exportar")
            }
        }
    }
}

extension Notification.Name {
    static let libretaShowEditorSearch = Notification.Name("dev.libreta.showEditorSearch")
}

struct PaperSheetRequest: Identifiable {
    var pageId: String
    var id: String { pageId }
}

/// Bottom banner for errors (stay until closed) and notices (go away after 4 s).
struct BannerView: View {
    @Binding var message: UserMessage?

    var body: some View {
        if let m = message {
            HStack(spacing: 10) {
                Image(systemName: m.kind.symbol)
                    .foregroundStyle(m.kind == .error ? Theme.danger : m.kind == .warning ? Theme.warning : Theme.accent)
                    .accessibilityLabel(m.kind == .notice ? "Hecho" : m.kind == .warning ? "Aviso" : "Error")
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.text).font(.system(size: 13))
                    if let hint = m.hint { Text(hint).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText) }
                }
                Button { message = nil } label: { Image(systemName: "xmark").font(.system(size: 11)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cerrar")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card).shadow(color: .black.opacity(0.2), radius: 8, y: 3))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(m.kind == .error ? AccessibilityID.errorBanner
                                     : m.kind == .warning ? AccessibilityID.warningBanner : AccessibilityID.noticeBanner)
            .task(id: m.id) {
                guard m.kind.autoDismisses else { return }
                try? await Task.sleep(for: .seconds(4))
                if message?.id == m.id { message = nil }
            }
        }
    }
}

/// «Añadir página»: a template picker (the new page goes after the current one).
struct AddPagePopover: View {
    let model: EditorModel
    var onDone: () -> Void

    var body: some View {
        let base = model.currentPage.map { $0.background == .none ? $0.paper : model.notebook.defaultPaper } ?? model.notebook.defaultPaper
        VStack(alignment: .leading, spacing: 10) {
            Text("Añadir página").font(.headline)
            Button("Igual que la actual") { model.addPage(); onDone() }
                .accessibilityIdentifier("addPage.same")
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(60), spacing: 8), count: 5), spacing: 10) {
                ForEach(PaperTemplate.allCases, id: \.self) { t in
                    let paper = base.with(template: t)
                    Button {
                        model.addPage(paper: paper)
                        onDone()
                    } label: {
                        VStack(spacing: 3) {
                            PaperSwatchView(paper: paper, width: 52).frame(width: 52, height: 70, alignment: .top).clipped()
                                .overlay(Rectangle().stroke(Theme.fieldBorder))
                            Text(t.displayName).font(.system(size: 10)).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Página \(t.displayName)")
                    .accessibilityIdentifier("addPage.\(t.rawValue)")
                }
            }
        }
        .padding(14)
    }
}
