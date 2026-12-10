import LibretaCore
import PhotosUI
import SwiftUI

/// The iPad editor (docs/mockups/Main): top bar (volver, título, «Página n de N», deshacer, rehacer, miniaturas,
/// buscar, añadir página, exportar, más), the tool row with its contextual options, the thumbnails rail, the canvas
/// with the zoom and input-mode chips, the floating selection menu, banners and sheets. Narrow windows (Split View,
/// Slide Over) hide the rail and scroll the tool row.
struct PadEditorScreen: View {
    @Bindable var model: EditorModel
    let app: AppModel
    let settings: PadSettings
    @State private var state = PadEditorState()
    @State private var searchText = ""
    @State private var renameShown = false
    @State private var photosShown = false
    @State private var photoItems: [PhotosPickerItem] = []
    /// The input hint chip (bottom left): shown for `PadSettings.hintSeconds`, hidden at the first stroke.
    @State private var hintShown = true
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().overlay(Theme.border)
            PadToolRow(tools: model.tools, editor: model, state: state, paper: model.currentPage?.paper.color ?? .organic,
                       onFormula: insertFormula, onImage: insertImage, onToolChosen: { _ in state.canvas?.toolChanged() })
                .background(Theme.chrome)
            Divider().overlay(Theme.border)
            HStack(spacing: 0) {
                if model.thumbnailsVisible && !compact {
                    PadThumbnailRail(model: model, app: app)
                        .frame(width: 128)
                    Divider().overlay(Theme.border)
                }
                canvas
            }
            // The canvas handles the on-screen keyboard itself (bottom inset + keeping the typed box above the
            // «Listo» bar, `PadCanvasView.keyboardChanged`); SwiftUI shrinking it as well left the box under the bar.
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background(Theme.desk)
        .overlay(alignment: .bottom) { PadBannerView(message: $model.message).padding(.bottom, 64) }
        .sheet(item: $model.cropTarget) { target in PadCropSheet(model: model, target: target) }
        .sheet(item: $model.conversion) { c in PadConversionSheet(model: model, conversion: c) }
        .sheet(item: Binding(get: { model.paperSheetPageId.map { PadPaperRequest(pageId: $0) } },
                             set: { model.paperSheetPageId = $0?.pageId })) { req in
            PadPaperSheet(model: model, pageId: req.pageId)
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
            .presentationDetents([.height(200)])
        }
        .photosPicker(isPresented: $photosShown, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoItems) { _, items in loadPhotos(items) }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if scenePhase == .active { model.reloadIfChangedExternally() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { settings.refreshSystemSettings() }
            if phase != .active { model.commitTextIfNeeded() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.editor)
    }

    // MARK: Canvas and its chips

    private var canvas: some View {
        ZStack {
            PadCanvasRepresentable(model: model, app: app, settings: settings, state: state)
                .accessibilityElement(children: .contain)
            PadSelectionMenuOverlay(model: model, app: app, state: state)
            PadHoverChip(state: state)
            PadToolPaletteAnchor(tools: model.tools, state: state, paper: model.currentPage?.paper.color ?? .organic)
        }
        .overlay(alignment: .bottomTrailing) {
            // While a box is typed in, the chips step aside (they sat on the box's first line, over the keyboard).
            if model.textSession == nil {
                chip(ZoomSteps.label(model.zoom), alignment: .trailing)
                    .monospacedDigit()
                    .accessibilityLabel("Zoom \(ZoomSteps.label(model.zoom))")
                    .accessibilityIdentifier(AccessibilityID.zoomLabel)
                    .onTapGesture { state.canvas?.fitWidth() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Ajusta la página al ancho")
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Review round 5: the hint shows for a few seconds when the editor opens or the input mode changes, and
            // goes away at the first stroke; it never takes touches (a stroke started on it reaches the canvas).
            if model.textSession == nil && hintShown {
                chip(settings.hint)
                    .foregroundStyle(Theme.primaryText)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityIdentifier(AccessibilityID.inputHint)
            }
        }
        .task(id: settings.hint) {
            hintShown = true
            try? await Task.sleep(for: .seconds(settings.hintSeconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { hintShown = false }
        }
        .onChange(of: model.gestureActive) { _, active in
            if active && hintShown { withAnimation(.easeOut(duration: 0.25)) { hintShown = false } }
        }
        .clipped()
    }

    /// A chip in a canvas corner. `alignment`: the side of its 420 pt box it hugs — the corner it is placed in
    /// (round 4: the zoom chip, in the bottom-right corner, hugged the box's leading edge, ~360 pt from the corner).
    private func chip(_ text: String, alignment: Alignment = .leading) -> some View {
        // Large text sizes: the hint wraps (up to 3 lines) in a capped width instead of running under the tools.
        Text(text)
            .font(.footnote)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.floating).shadow(color: .black.opacity(0.12), radius: 2, y: 1))
            .frame(maxWidth: 420, alignment: alignment)
            .padding(18)
    }

    // MARK: Top bar

    private var backTitle: String {
        if let f = model.notebook.folderId, let folder = try? model.store.folder(f) { return "‹ \(folder.title)" }
        return "‹ Biblioteca"
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button { app.closeEditor() } label: {
                Text(backTitle).font(.body.weight(.medium)).foregroundStyle(Theme.accent).lineLimit(1)
                    .frame(minHeight: 40).padding(.horizontal, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("[", modifiers: .command)
            .accessibilityLabel("Volver a la biblioteca")
            .accessibilityIdentifier(AccessibilityID.editorBack)
            .frame(maxWidth: compact ? 120 : 220, alignment: .leading)
            VStack(spacing: 1) {
                Text(model.notebook.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85)
                    .accessibilityIdentifier(AccessibilityID.editorTitle)
                    .accessibilityAddTraits(.isHeader)
                    .onTapGesture(count: 2) { renameShown = true }
                Text(model.pageLabel + (model.isPDFNotebook ? " · PDF" : ""))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .accessibilityIdentifier(AccessibilityID.editorPageLabel)
            }
            .frame(maxWidth: .infinity)
            barButton("arrow.uturn.backward", label: model.undoLabel, id: AccessibilityID.editorUndo) { model.undo() }
                .disabled(!model.canUndo)
                .keyboardShortcut("z", modifiers: .command)
            barButton("arrow.uturn.forward", label: model.redoLabel, id: AccessibilityID.editorRedo) { model.redo() }
                .disabled(!model.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
            if !compact {
                barIcon(.thumbnails, label: model.thumbnailsVisible ? "Ocultar miniaturas" : "Mostrar miniaturas",
                        id: AccessibilityID.editorThumbnails) { model.thumbnailsVisible.toggle() }
            }
            barIcon(.search, label: "Buscar en la libreta", id: AccessibilityID.editorSearch) { state.searchShown.toggle() }
                .popover(isPresented: $state.searchShown) { searchPopover }
            barIcon(.addPage, label: "Añadir página", id: AccessibilityID.editorAddPage) { state.addPageShown.toggle() }
                .popover(isPresented: $state.addPageShown) {
                    PadAddPagePopover(model: model) { state.addPageShown = false }
                }
            exportMenu
            moreMenu
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        // Grows with the text size (title on two lines), capped so the canvas keeps its room.
        .frame(minHeight: 56)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .background(Theme.chrome)
    }

    private func barButton(_ systemImage: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 18)).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primaryText)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func barIcon(_ icon: AppIcon, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon: icon, size: 21).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primaryText)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var exportMenu: some View {
        Menu {
            Button("Exportar PDF…") { export(.pdf, pages: nil) }
                .accessibilityIdentifier(PadAccessibilityID.export("pdf"))
            Button("Exportar página como PDF…") { export(.pdf, pages: model.currentPage.map { [$0.id] }) }
                .accessibilityIdentifier(PadAccessibilityID.export("pagePdf"))
            Button("Exportar página como PNG…") { export(.png, pages: nil) }
                .accessibilityIdentifier(PadAccessibilityID.export("png"))
            Button("Exportar página como JPEG…") { export(.jpeg, pages: nil) }
                .accessibilityIdentifier(PadAccessibilityID.export("jpeg"))
            Divider()
            Button("Exportar libreta (.libreta)…") { export(.libreta, pages: nil) }
                .accessibilityIdentifier(PadAccessibilityID.export("libreta"))
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 18)).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .foregroundStyle(Theme.primaryText)
        .accessibilityLabel("Exportar")
        .accessibilityIdentifier(AccessibilityID.editorExport)
    }

    private var moreMenu: some View {
        Menu {
            Toggle(isOn: Binding(get: { settings.fingersDraw }, set: { settings.setFingerDrawing($0); state.canvas?.applyTouchPolicy() })) {
                Label("Dibujar con el dedo", systemImage: "hand.draw")
            }
            .accessibilityIdentifier(PadAccessibilityID.fingerDrawing)
            Divider()
            Button { state.canvas?.paste() } label: { Label("Pegar", systemImage: "doc.on.clipboard") }
                .accessibilityIdentifier(PadAccessibilityID.paste)
            Button { model.selectAll() } label: { Label("Seleccionar todo", systemImage: "checkmark.circle") }
                .accessibilityIdentifier(PadAccessibilityID.selectAll)
            Divider()
            Button("Cambiar papel…") { model.paperSheetPageId = model.currentPage?.id }
                .accessibilityIdentifier(PadAccessibilityID.changePaper)
            Menu("Insertar PDF") {
                ForEach(EditorModel.PDFInsertion.allCases, id: \.self) { place in
                    Button(place.title) { insertPDF(atEnd: place == .atEnd) }
                }
            }
            .accessibilityIdentifier(PadAccessibilityID.insertPDF)
            if let p = model.currentPage {
                Button("Duplicar página") { model.duplicatePage(p.id) }
                Button(p.bookmarked ? "Quitar marcador" : "Añadir marcador") { model.toggleBookmark(p.id) }
                Button("Eliminar página", role: .destructive) { model.deletePages([p.id]) }.disabled(model.pages.count < 2)
            }
            Divider()
            Button("Ajustar al ancho") { state.canvas?.fitWidth() }
                .accessibilityIdentifier(PadAccessibilityID.fitWidth)
            Button("Ajustar a la página") { state.canvas?.fitPage() }
            Button("Tamaño real (100 %)") { state.canvas?.actualSize() }
            Divider()
            Button("Renombrar libreta…") { renameShown = true }
                .accessibilityIdentifier(PadAccessibilityID.rename)
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 18)).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .foregroundStyle(Theme.primaryText)
        .accessibilityLabel("Más opciones")
        .accessibilityIdentifier(AccessibilityID.editorMore)
    }

    private var searchPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Buscar en esta libreta", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .accessibilityLabel("Buscar en esta libreta")
            let hits = searchText.trimmingCharacters(in: .whitespaces).isEmpty ? [] : model.search(searchText)
            if !searchText.isEmpty && hits.isEmpty {
                Text("Sin resultados").foregroundStyle(Theme.secondaryText).font(.footnote)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hits.enumerated()), id: \.offset) { i, hit in
                        Button {
                            if let n = hit.pageNumber { model.goToPage(n - 1) }
                            state.searchShown = false
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Página \(hit.pageNumber ?? 1)").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                                Text(SearchHighlight.attributed(hit))
                                    .font(.subheadline).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(AccessibilityID.searchHit(i))
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .padding(16)
    }

    // MARK: Actions

    private func insertFormula() {
        guard let page = model.currentPage, let canvas = state.canvas else { return }
        let c = canvas.visibleCenter(on: model.currentPageIndex) ?? Point(page.paper.width / 2, page.paper.height / 3)
        model.tools.tool = .text
        model.beginFormula(pageId: page.id, at: Point(max(8, c.x - 120), max(8, c.y - 20)))
        canvas.showTextEditor()
    }

    private func insertImage(_ source: PadImageSource) {
        switch source {
        case .photos:
            photoItems = []
            photosShown = true
        case .files:
            Task { @MainActor in
                guard let platform = app.platform else { return }
                let urls = await platform.chooseFiles([.image], multiple: true, prompt: "Insertar")
                insert(urls.compactMap { url in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                })
            }
        case .camera:
            Task { @MainActor in
                guard let data = await (app.platform as? PadPlatform)?.takePhoto() else { return }
                insert([data])
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task { @MainActor in
            var datas: [Data] = []
            for item in items {
                if let d = try? await item.loadTransferable(type: Data.self) { datas.append(d) }
            }
            photoItems = []
            insert(datas)
        }
    }

    private func insert(_ images: [Data]) {
        guard !images.isEmpty else { return }
        for data in images {
            model.insertImage(data: data, center: state.canvas?.visibleCenter(on: model.currentPageIndex))
        }
        model.tools.tool = .lasso
        state.canvas?.toolChanged()
    }

    private func insertPDF(atEnd: Bool) {
        Task { @MainActor in
            guard let url = await app.platform?.chooseFiles([.pdf], multiple: false, prompt: "Insertar").first else { return }
            model.insertPDF(fileURL: url, atEnd: atEnd)
        }
    }

    /// Exports through the share sheet (AirDrop, Files, Mail…).
    private func export(_ kind: FileKind, pages: [String]?) {
        do {
            let data: Data
            var name = model.notebook.title
            switch kind {
            case .pdf:
                // Written in the background (progress banner with «Cancelar»), then shared.
                model.commitTextIfNeeded()
                if pages != nil { name += " — página \(model.currentPageIndex + 1)" }
                let file = LibraryModel.fileName(name, ext: kind.fileExtension)
                Task { @MainActor in
                    if let m = await app.exportPDFAndShare(notebookId: model.notebook.id, pageIds: pages, name: file) { model.message = m }
                }
                return
            case .png, .jpeg:
                guard let p = model.currentPage else { return }
                data = try model.exportPageImage(p.id, format: kind == .png ? .png : .jpeg)
                name += " — página \(model.currentPageIndex + 1)"
            default:
                // `.libreta` is streamed into the shared file.
                let file = LibraryModel.fileName(name, ext: kind.fileExtension)
                if try (app.platform as? PadPlatform)?.shareFile(name: file, write: { try model.exportLibreta(to: $0) }) == true,
                   UITestFiles.saveDirectory != nil {
                    model.message = .notice("Exportado: \(file)")
                }
                return
            }
            let file = LibraryModel.fileName(name, ext: kind.fileExtension)
            if (app.platform as? PadPlatform)?.share(data, name: file) == true, UITestFiles.saveDirectory != nil {
                model.message = .notice("Exportado: \(file)")
            }
        } catch {
            model.message = .error(error, context: "No se pudo exportar")
        }
    }
}

/// Where «Imagen» takes the picture from.
enum PadImageSource { case photos, files, camera }

struct PadPaperRequest: Identifiable {
    var pageId: String
    var id: String { pageId }
}

/// The floating menu over the selection (positioned from the canvas's `selectionRect` by
/// `PadSelectionMenuPlacement`): centered above the selection and above its rotate handle (below the selection when
/// there is no room), kept inside the canvas. Only the visible capsule takes touches: when it fits there is no
/// scroll view around it (whose frame, shadow room included, used to cover the rotate handle); when the canvas is
/// narrower than the menu (Split View) it scrolls sideways.
struct PadSelectionMenuOverlay: View {
    let model: EditorModel
    let app: AppModel
    let state: PadEditorState
    /// The menu's own size (the capsule, without shadow room).
    @State private var size: CGSize = CGSize(width: 640, height: 48)

    var body: some View {
        GeometryReader { geo in
            if let rect = state.selectionRect, model.selection != nil {
                let f = PadSelectionMenuPlacement.frame(selection: rect, menu: size, container: geo.size)
                if size.width <= geo.size.width {
                    menu
                        .frame(width: f.width, height: f.height)
                        .position(x: f.midX, y: f.midY)
                } else {
                    let room = PadSelectionMenuPlacement.shadowRoom
                    ScrollView(.horizontal, showsIndicators: false) {
                        menu
                            .padding(.horizontal, room)
                            .padding(.vertical, room) // the shadow, clipped by the scroll view otherwise
                    }
                    .frame(width: f.width, height: f.height + 2 * room)
                    .position(x: f.midX, y: f.midY)
                }
            }
        }
    }

    private var menu: some View {
        PadSelectionMenu(model: model, app: app, state: state)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    }
}

/// Where the iPad's selection menu goes (canvas coordinates). Above the selection it clears the rotate handle,
/// drawn `SelectionGeometry.rotateDistance / PadCanvasView.handleScale` (≈ 37 pt) above the box and grabbed within
/// `PadCanvasView.handleTolerance` (22 pt) of it; below the selection it clears the corner handles' touch area.
/// Round 4 finding: the menu's frame ended 28 pt above the box, over the handle, so a lasso selection could not be
/// rotated on iPad.
enum PadSelectionMenuPlacement {
    /// Room for the menu's shadow around the capsule (inside the scroll view only, in narrow windows).
    static let shadowRoom = 12.0
    static let gap = 6.0
    /// From the selection box's top to the menu's bottom.
    static var clearanceAbove: Double {
        SelectionGeometry.rotateDistance / PadCanvasView.handleScale + PadCanvasView.handleTolerance + gap
    }
    /// From the selection box's bottom to the menu's top.
    static var clearanceBelow: Double { PadCanvasView.handleTolerance + gap }

    /// The visible menu (`menu`: its size) for a selection box `selection` in a canvas of size `container`.
    static func frame(selection: CGRect, menu: CGSize, container: CGSize) -> CGRect {
        let w = min(menu.width, max(container.width, 100))
        let h = menu.height
        let above = selection.minY - clearanceAbove - h
        let y = above >= 0 ? above : max(0, min(selection.maxY + clearanceBelow, container.height - h))
        let x = min(max(0, selection.midX - w / 2), max(0, container.width - w))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// «Pencil en hover · bolígrafo 1,4» next to the Pencil's tip (docs/mockups/Main).
struct PadHoverChip: View {
    let state: PadEditorState

    var body: some View {
        GeometryReader { _ in
            if let hover = state.hover {
                Text(hover.label)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.chrome).shadow(color: .black.opacity(0.15), radius: 2, y: 1))
                    .fixedSize()
                    .offset(x: hover.location.x + 18, y: hover.location.y - 10)
                    .accessibilityIdentifier(PadAccessibilityID.hoverCursor)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The palette a Pencil squeeze («paleta contextual») or a double tap asks for, next to the Pencil.
struct PadToolPaletteAnchor: View {
    @Bindable var tools: ToolState
    @Bindable var state: PadEditorState
    var paper: PaperColor

    var body: some View {
        GeometryReader { geo in
            let p = state.paletteAnchor ?? CGPoint(x: geo.size.width / 2, y: 40)
            Color.clear
                .frame(width: 1, height: 1)
                .position(p)
                .popover(isPresented: $state.showToolPalette) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Herramientas").font(.headline)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 5), spacing: 6) {
                            ForEach(EditorTool.allCases) { t in
                                Button {
                                    tools.tool = t
                                    state.canvas?.toolChanged()
                                    state.showToolPalette = false
                                } label: {
                                    IconView(icon: t.icon, size: 22)
                                        .frame(width: 46, height: 46)
                                        .foregroundStyle(tools.tool == t ? Theme.accent : Theme.primaryText)
                                        .background(RoundedRectangle(cornerRadius: 10).fill(tools.tool == t ? Theme.toolSelected : .clear))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(t.displayName)
                                .accessibilityAddTraits(tools.tool == t ? .isSelected : [])
                            }
                        }
                        PaletteView(tools: tools) { hex in
                            tools.setColor(hex)
                            state.showToolPalette = false
                        }
                    }
                    .padding(16)
                    .accessibilityIdentifier(PadAccessibilityID.toolPalette)
                }
        }
    }
}

/// Bottom banner for errors (stay until closed) and notices (go away after 4 s).
struct PadBannerView: View {
    @Binding var message: UserMessage?

    var body: some View {
        if let m = message {
            HStack(spacing: 10) {
                Image(systemName: m.kind.symbol)
                    .foregroundStyle(m.kind == .error ? Theme.danger : m.kind == .warning ? Theme.warning : Theme.accent)
                    .accessibilityLabel(m.kind == .notice ? "Hecho" : m.kind == .warning ? "Aviso" : "Error")
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.text).font(.subheadline)
                    if let hint = m.hint { Text(hint).font(.caption).foregroundStyle(Theme.secondaryText) }
                }
                Button { message = nil } label: { Image(systemName: "xmark").font(.footnote).frame(width: 32, height: 32) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cerrar")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card).shadow(color: .black.opacity(0.2), radius: 8, y: 3))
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
