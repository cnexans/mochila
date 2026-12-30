import LienzoCore
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// iPad window (mockup "iPad"): sidebar with the board tree (NavigationSplitView), the canvas with
/// its toolbar (back / forward / parent, breadcrumb, Nota · Enlace · Foto · Conectar · Actividad ·
/// Más) and the inspector ("Este tablero" / "Actividad"). System pickers, the share sheet and
/// Quick Look are driven by `AppModel.pad`.
struct PadContentView: View {
    @Environment(AppModel.self) private var app
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var photoSelection: [PhotosPickerItem] = []

    var body: some View {
        @Bindable var app = app
        @Bindable var pad = app.pad
        NavigationSplitView(columnVisibility: $columnVisibility) {
            PadSidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
        } detail: {
            PadBoardDetailView()
                .navigationTitle(app.currentBoard?.title ?? "Lienzo")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { PadToolbar() }
                .inspector(isPresented: Binding(get: { app.inspector != nil },
                                                set: { if !$0 { app.inspector = nil } else if app.inspector == nil { app.inspector = .info } })) {
                    InspectorView()
                        .inspectorColumnWidth(min: 280, ideal: 320, max: 440)
                }
        }
        .overlay { CommandPaletteView() }
        .animation(.easeOut(duration: 0.12), value: app.palette != nil)
        .sheet(item: $app.urlPrompt) { kind in
            URLPromptSheet(kind: kind)
                .presentationDetents([.height(190)])
        }
        .photosPicker(isPresented: Binding(get: { pad.picker == .photos }, set: { if !$0, pad.picker == .photos { pad.picker = nil } }),
                      selection: $photoSelection, maxSelectionCount: 20, matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            photoSelection = []
            Task { await loadPhotos(items) }
        }
        .fileImporter(isPresented: Binding(get: { pad.picker == .imageFiles || pad.picker == .archives },
                                           set: { if !$0, pad.picker != .photos { pad.picker = nil } }),
                      allowedContentTypes: pad.picker == .archives ? [.lienzoBoard, .json] : [.image],
                      allowsMultipleSelection: true) { result in
            let picker = pad.picker ?? .imageFiles
            pad.picker = nil
            switch result {
            case .success(let urls): app.importPickedFiles(urls, as: picker)
            case .failure(let error): app.report(error)
            }
        }
        .sheet(item: $pad.share) { item in
            ActivityView(url: item.url)
                .ignoresSafeArea()
                .accessibilityIdentifier(AccessibilityID.padShareSheet)
        }
        .quickLookPreview($pad.quickLook)
        .confirmationDialog(pad.exportRequest.map { "Exportar «\($0.title)»" } ?? "Exportar",
                            isPresented: Binding(get: { pad.exportRequest != nil }, set: { if !$0 { pad.exportRequest = nil } }),
                            titleVisibility: .visible, presenting: pad.exportRequest) { request in
            Button("Incluir sub-tableros") {
                Task { await app.shareExport(boardId: request.boardId, format: request.format, withChildren: true) }
            }
            .accessibilityIdentifier(AccessibilityID.padExportWithChildren)
            Button("Sólo este tablero") {
                Task { await app.shareExport(boardId: request.boardId, format: request.format, withChildren: false) }
            }
            .accessibilityIdentifier(AccessibilityID.padExportOnlyBoard)
            Button("Cancelar", role: .cancel) {}
        } message: { request in
            Text("Formato: \(AppModel.exportFormatTitle(request.format))")
        }
        .alert(deletionTitle,
               isPresented: Binding(get: { app.boardPendingDeletion != nil }, set: { if !$0 { app.boardPendingDeletion = nil } }),
               presenting: app.boardPendingDeletion) { _ in
            Button("Eliminar", role: .destructive) { app.confirmDeleteBoard() }
            Button("Cancelar", role: .cancel) { app.boardPendingDeletion = nil }
        } message: { board in
            Text(app.deletionSummary(for: board))
        }
        .modifier(PadFolderPresentation())
        .alert("Renombrar tablero",
               isPresented: Binding(get: { pad.renamingBoard != nil }, set: { if !$0 { pad.renamingBoard = nil } }),
               presenting: pad.renamingBoard) { board in
            TextField("Nombre del tablero", text: $pad.renameDraft)
                .accessibilityIdentifier(AccessibilityID.padSidebarRenameAlertField)
            Button("Renombrar") {
                app.renameBoard(board.id, to: pad.renameDraft)
                pad.renamingBoard = nil
            }
            Button("Cancelar", role: .cancel) { pad.renamingBoard = nil }
        }
        .onChange(of: app.sidebarRenamingId) { _, id in
            // The shared "Nuevo tablero" flow asks for a rename: on iPad it is an alert.
            guard let id, let board = app.library.entry(id)?.board else { return }
            app.sidebarRenamingId = nil
            pad.renameDraft = board.title
            pad.renamingBoard = board
        }
    }

    private var deletionTitle: String {
        app.boardPendingDeletion.map { "¿Eliminar «\($0.title)»?" } ?? "¿Eliminar tablero?"
    }

    /// Loads the picked photos (original data, HEIC/JPEG/PNG) and adds them in one batch.
    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        var images: [(data: Data, name: String?)] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
                images.append((data, nil))
            }
        }
        guard !images.isEmpty else {
            app.show("No se pudieron leer las fotos elegidas", style: .error)
            return
        }
        await app.addPickedImages(images)
    }
}

/// Detail column: the canvas, or an empty state when the library has no boards.
struct PadBoardDetailView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let destination = app.syncDestination, let host = app.sync {
                SyncDestinationView(host: host, destination: destination)
            } else if app.document.board != nil {
                PadCanvasView()
            } else {
                EmptyLibraryView()
            }
        }
        .overlay(alignment: .bottom) { StatusToast() }
        .overlay(alignment: .top) { AgentToastView().padding(.top, 12) }
    }
}

/// `UIActivityViewController` for exported files (AirDrop, "Guardar en Archivos", Mail…).
struct ActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Folder alerts (delete confirmation, rename) and the «Mover a…» sheet (docs/SPEC.md «Folders»). A modifier of its
/// own: in `PadContentView.body` the type checker gives up.
private struct PadFolderPresentation: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        @Bindable var pad = app.pad
        return content
            .alert(deletionTitle,
                   isPresented: Binding(get: { app.folderPendingDeletion != nil }, set: { if !$0 { app.folderPendingDeletion = nil } }),
                   presenting: app.folderPendingDeletion) { _ in
                Button("Eliminar", role: .destructive) { app.confirmDeleteFolder() }
                Button("Cancelar", role: .cancel) { app.folderPendingDeletion = nil }
            } message: { folder in
                Text(app.folderDeletionSummary(for: folder))
            }
            .alert("Renombrar carpeta",
                   isPresented: Binding(get: { pad.renamingFolder != nil }, set: { if !$0 { pad.renamingFolder = nil } }),
                   presenting: pad.renamingFolder) { folder in
                TextField("Nombre de la carpeta", text: $pad.renameDraft)
                    .accessibilityIdentifier(AccessibilityID.padSidebarFolderRenameAlertField)
                Button("Renombrar") {
                    app.renameFolder(folder.id, to: pad.renameDraft)
                    pad.renamingFolder = nil
                }
                Button("Cancelar", role: .cancel) { pad.renamingFolder = nil }
            }
            .sheet(item: Binding(get: { app.moveRequest }, set: { app.moveRequest = $0 })) { request in
                NavigationStack { MoveToSheet(request: request) }
                    .presentationDetents([.medium, .large])
            }
            .onChange(of: app.sidebarRenamingFolderId) { _, id in
                // «Nueva carpeta» asks for a rename: on iPad it is an alert.
                guard let id, let folder = app.library.folderEntry(id)?.folder else { return }
                app.sidebarRenamingFolderId = nil
                pad.renameDraft = folder.title
                pad.renamingFolder = folder
            }
    }

    private var deletionTitle: String {
        app.folderPendingDeletion.map { "¿Eliminar la carpeta «\($0.title)»?" } ?? "¿Eliminar carpeta?"
    }
}
