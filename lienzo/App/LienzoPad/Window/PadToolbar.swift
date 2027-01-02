import LienzoCore
import SwiftUI

/// Canvas toolbar (iPad mockup): back / forward / parent and the breadcrumb on the leading side;
/// Nota, Enlace, Foto, Conectar, Actividad and "Más" (video, column, sub-board, images from Files,
/// multi-select, search, board info, import / export) on the trailing side.
struct PadToolbar: ToolbarContent {
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { app.goBack() } label: { Label("Atrás", systemImage: "chevron.left") }
                .disabled(!app.navigation.canGoBack)
                .accessibilityIdentifier(AccessibilityID.breadcrumbBack)
            Button { app.goForward() } label: { Label("Adelante", systemImage: "chevron.right") }
                .disabled(!app.navigation.canGoForward)
                .accessibilityIdentifier(AccessibilityID.breadcrumbForward)
            Button { app.goToParent() } label: { Label("Tablero padre", systemImage: "arrow.up") }
                .disabled(!app.canGoToParent)
                .accessibilityIdentifier(AccessibilityID.breadcrumbParent)
        }
        ToolbarItem(placement: .principal) {
            PadBreadcrumbView()
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            AgentIndicatorPill()
            Button { app.createNote() } label: { Label("Nota", systemImage: "note.text") }
                .accessibilityIdentifier(AccessibilityID.toolbarNewNote)
                .disabled(!app.hasBoard)
            ElementsToolbarButton()
                .disabled(!app.hasBoard)
            TemplatesToolbarButton()
            Button { app.urlPrompt = .link } label: { Label("Enlace", systemImage: "link") }
                .accessibilityIdentifier(AccessibilityID.toolbarNewLink)
                .disabled(!app.hasBoard)
            Button { app.chooseImages() } label: { Label("Foto", systemImage: "photo") }
                .accessibilityIdentifier(AccessibilityID.toolbarNewImage)
                .disabled(!app.hasBoard)
            Button { app.startConnectMode() } label: { Label("Conectar", systemImage: "arrow.triangle.branch") }
                .accessibilityIdentifier(AccessibilityID.toolbarConnect)
                .disabled(!app.hasBoard)
            Button { app.toggleInspector(.activity) } label: { ActivityToolbarLabel() }
                .accessibilityValue(ActivityToolbarLabel.accessibilityValue(pending: app.library.pendingBatchCount))
                .accessibilityIdentifier(AccessibilityID.toolbarActivity)
            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button { app.urlPrompt = .video } label: { Label("Video de YouTube", systemImage: "play.rectangle") }
                    .accessibilityIdentifier(AccessibilityID.toolbarNewVideo)
                Button { app.createColumn() } label: { Label("Columna", systemImage: "rectangle.split.3x1") }
                    .accessibilityIdentifier(AccessibilityID.toolbarNewColumn)
                Button { app.createChildBoardCard() } label: { Label("Sub-tablero", systemImage: "square.grid.2x2") }
                    .accessibilityIdentifier(AccessibilityID.toolbarNewBoard)
                Button { app.chooseImageFiles() } label: { Label("Imágenes desde Archivos", systemImage: "folder") }
                    .accessibilityIdentifier(AccessibilityID.padToolbarImageFiles)
            }
            .disabled(!app.hasBoard)
            Section {
                Button { app.tidyConnections() } label: { Label("Ordenar flechas", systemImage: "wand.and.stars") }
                    .accessibilityIdentifier(AccessibilityID.toolbarTidyConnections)
                    .disabled(app.document.connectionsById.isEmpty)
                Button { app.startMultiSelect() } label: { Label("Seleccionar varias", systemImage: "checkmark.circle") }
                    .accessibilityIdentifier(AccessibilityID.padToolbarMultiSelect)
                    .disabled(!app.hasBoard)
                Button { app.openPalette(.search) } label: { Label("Buscar", systemImage: "magnifyingglass") }
                    .accessibilityIdentifier(AccessibilityID.toolbarSearch)
                Button { app.openPalette(.goToBoard) } label: { Label("Ir a tablero", systemImage: "arrow.right.square") }
                Button { app.toggleInspector(.info) } label: { Label("Este tablero", systemImage: "info.circle") }
                    .accessibilityIdentifier(AccessibilityID.toolbarBoardInfo)
            }
            Section {
                Button { app.chooseArchivesToImport() } label: { Label("Importar archivo .lienzo…", systemImage: "square.and.arrow.down") }
                    .accessibilityIdentifier(AccessibilityID.padToolbarImportArchive)
                Menu {
                    ForEach(ExportFormat.allCases, id: \.self) { format in
                        Button(AppModel.exportFormatTitle(format)) { app.exportBoard(format: format) }
                    }
                } label: {
                    Label("Exportar tablero", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier(AccessibilityID.padToolbarExport)
                .disabled(!app.hasBoard)
            }
        } label: {
            Label("Más", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier(AccessibilityID.padToolbarMore)
    }
}

/// Path of the current board in the navigation bar: up to two ancestors (tap to open) and the
/// current title; a menu lists every ancestor.
struct PadBreadcrumbView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 4) {
            if let board = app.currentBoard {
                let ancestors = app.document.ancestors
                if ancestors.count > 2 {
                    Menu {
                        ForEach(ancestors.dropLast(2), id: \.id) { ancestor in
                            Button(ancestor.title) { app.navigate(to: ancestor.id) }
                        }
                    } label: {
                        Text("…").foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityIdentifier(AccessibilityID.padBreadcrumbMenu)
                    separator
                }
                ForEach(ancestors.suffix(2), id: \.id) { ancestor in
                    Button(ancestor.title) { app.navigate(to: ancestor.id) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .accessibilityIdentifier(AccessibilityID.breadcrumbSegment(ancestor.id))
                    separator
                }
                Text(board.title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .accessibilityIdentifier(AccessibilityID.breadcrumbSegment(board.id))
            } else {
                Text("Lienzo").fontWeight(.semibold)
            }
        }
        .font(.system(size: 15))
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityValue(app.currentBoard?.id ?? "")
        .accessibilityIdentifier(AccessibilityID.breadcrumb)
    }

    private var separator: some View {
        Text("›").foregroundStyle(Theme.secondaryText)
    }
}
