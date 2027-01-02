import SwiftUI

/// Unified toolbar: navigation + breadcrumb on the leading side, creation buttons on the trailing
/// side.
struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            BreadcrumbView()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
            Button { app.createNote() } label: { Label("Nota", systemImage: "note.text") }
                .help("Nueva nota (⌘N)")
                .accessibilityIdentifier(AccessibilityID.toolbarNewNote)
            ElementsToolbarButton()
            TemplatesToolbarButton()
            Button { app.urlPrompt = .link } label: { Label("Enlace", systemImage: "link") }
                .help("Añadir un enlace")
                .accessibilityIdentifier(AccessibilityID.toolbarNewLink)
            Button { app.chooseImages() } label: { Label("Imagen", systemImage: "photo") }
                .help("Añadir imágenes")
                .accessibilityIdentifier(AccessibilityID.toolbarNewImage)
            Button { app.urlPrompt = .video } label: { Label("Video", systemImage: "play.rectangle") }
                .help("Añadir un video de YouTube")
                .accessibilityIdentifier(AccessibilityID.toolbarNewVideo)
            Button { app.createColumn() } label: { Label("Columna", systemImage: "rectangle.split.3x1") }
                .help("Nueva columna")
                .accessibilityIdentifier(AccessibilityID.toolbarNewColumn)
            Button { app.createChildBoardCard() } label: { Label("Tablero", systemImage: "square.grid.2x2") }
                .help("Nuevo sub-tablero")
                .accessibilityIdentifier(AccessibilityID.toolbarNewBoard)
            Button { app.connectSelection() } label: { Label("Conectar", systemImage: "arrow.triangle.branch") }
                .help("Conectar las tarjetas seleccionadas")
                .accessibilityIdentifier(AccessibilityID.toolbarConnect)
            Button { app.tidyConnections() } label: { Label("Ordenar flechas", systemImage: "wand.and.stars") }
                .help("Ordenar las flechas para que no se crucen ni pasen detrás de las tarjetas (⌥⌘L)")
                .accessibilityIdentifier(AccessibilityID.toolbarTidyConnections)
                .disabled(app.document.connectionsById.isEmpty)
            }
            .disabled(!app.hasBoard)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            AgentIndicatorPill()
            Button { app.openPalette(.search) } label: { Label("Buscar", systemImage: "magnifyingglass") }
                .help("Buscar en los tableros (⌘F)")
                .accessibilityIdentifier(AccessibilityID.toolbarSearch)
            Button { app.toggleInspector(.info) } label: { Label("Este tablero", systemImage: "info.circle") }
                .help("Este tablero: ruta, hijos y enlaces (⌥⌘1)")
                .accessibilityIdentifier(AccessibilityID.toolbarBoardInfo)
            Button { app.toggleInspector(.activity) } label: { ActivityToolbarLabel() }
                .help(ActivityToolbarLabel.help(pending: app.library.pendingBatchCount))
                .accessibilityValue(ActivityToolbarLabel.accessibilityValue(pending: app.library.pendingBatchCount))
                .accessibilityIdentifier(AccessibilityID.toolbarActivity)
        }
    }
}
