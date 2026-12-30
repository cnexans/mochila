import LienzoCore
import SwiftUI

/// Main window: sidebar (board tree) + canvas, unified toolbar with breadcrumb and creation
/// buttons.
struct ContentView: View {
    @Environment(AppModel.self) private var app
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 240, max: 380)
        } detail: {
            BoardDetailView()
                .inspector(isPresented: Binding(get: { app.inspector != nil },
                                                set: { if !$0 { app.inspector = nil } else if app.inspector == nil { app.inspector = .info } })) {
                    InspectorView()
                        .inspectorColumnWidth(min: 260, ideal: 310, max: 440)
                }
        }
        .navigationTitle(app.currentBoard?.title ?? "Lienzo")
        .toolbar { MainToolbar() }
        .overlay { CommandPaletteView() }
        .animation(.easeOut(duration: 0.12), value: app.palette != nil)
        .sheet(item: $app.urlPrompt) { kind in
            URLPromptSheet(kind: kind)
        }
        .alert(
            deletionTitle,
            isPresented: Binding(get: { app.boardPendingDeletion != nil }, set: { if !$0 { app.boardPendingDeletion = nil } }),
            presenting: app.boardPendingDeletion
        ) { _ in
            Button("Eliminar", role: .destructive) { app.confirmDeleteBoard() }
            Button("Cancelar", role: .cancel) { app.boardPendingDeletion = nil }
        } message: { board in
            Text(app.deletionSummary(for: board))
        }
        .alert(
            app.folderPendingDeletion.map { "¿Eliminar la carpeta «\($0.title)»?" } ?? "¿Eliminar carpeta?",
            isPresented: Binding(get: { app.folderPendingDeletion != nil }, set: { if !$0 { app.folderPendingDeletion = nil } }),
            presenting: app.folderPendingDeletion
        ) { _ in
            Button("Eliminar", role: .destructive) { app.confirmDeleteFolder() }
            Button("Cancelar", role: .cancel) { app.folderPendingDeletion = nil }
        } message: { folder in
            Text(app.folderDeletionSummary(for: folder))
        }
        .sheet(item: $app.moveRequest) { request in
            MoveToSheet(request: request)
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    private var deletionTitle: String {
        app.boardPendingDeletion.map { "¿Eliminar «\($0.title)»?" } ?? "¿Eliminar tablero?"
    }
}

/// Detail column: the canvas, or an empty state when the library has no boards.
struct BoardDetailView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let destination = app.syncDestination, let host = app.sync {
                SyncDestinationView(host: host, destination: destination)
            } else if app.document.board != nil {
                CanvasView()
            } else {
                EmptyLibraryView()
            }
        }
        .overlay(alignment: .bottom) { StatusToast() }
        .overlay(alignment: .top) { AgentToastView().padding(.top, 12) }
    }
}
