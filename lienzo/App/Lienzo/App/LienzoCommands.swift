import SwiftUI
import LienzoCore

/// Menu bar commands. Keys that would clash with text editing (⌫, ↩, ⎋, arrows, space, ⌘A) are
/// handled by `CanvasEventMonitor` only when no text input has focus.
struct LienzoCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nueva nota") { app.createNote() }
                .keyboardShortcut("n")
                .disabled(!app.hasBoard)
            Button("Nuevo sub-tablero") { app.createChildBoardCard() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!app.hasBoard)
            Button("Nuevo tablero") { app.createBoard(parentId: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Elementos…") { app.showsElements = true }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!app.hasBoard)
            Button("Plantillas…") { app.showsTemplates = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Nueva columna") { app.createColumn() }
                .disabled(!app.hasBoard)
            Button("Añadir enlace…") { app.urlPrompt = .link }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!app.hasBoard)
            Button("Añadir video…") { app.urlPrompt = .video }
                .disabled(!app.hasBoard)
            Button("Añadir imágenes…") { app.chooseImages() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!app.hasBoard)
        }

        CommandGroup(replacing: .importExport) {
            Button("Importar archivo .lienzo…") { app.chooseArchivesToImport() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Menu("Exportar tablero") {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button("\(AppModel.exportFormatTitle(format))…") { app.exportBoard(format: format) }
                }
            }
            .disabled(!app.hasBoard)
        }

        CommandGroup(replacing: .undoRedo) {
            Button("Deshacer") { app.undo() }
                .keyboardShortcut("z")
            Button("Rehacer") { app.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }

        CommandGroup(after: .pasteboard) {
            Button("Pegar como notas (una por línea)") { app.pasteFromClipboard(splitLines: true) }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!app.hasBoard || app.canvas.editing != nil)
            Divider()
            Button("Duplicar") { app.duplicateSelection() }
                .keyboardShortcut("d")
                .disabled(app.canvas.selection.isEmpty || app.canvas.editing != nil)
            Button("Eliminar selección") { app.deleteSelection() }
                .disabled(!app.canDeleteSelection || app.canvas.editing != nil)
            Button("Conectar selección") { app.connectSelection() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(app.canvas.selection.count < 2)
            Button("Ordenar flechas") { app.tidyConnections() }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(app.document.connectionsById.isEmpty || app.canvas.editing != nil)
        }

        CommandGroup(replacing: .textEditing) {
            Button("Buscar…") { app.openPalette(.search) }
                .keyboardShortcut("f")
        }

        CommandMenu("Ver") {
            Button("Acercar") { app.zoomIn(around: app.canvasPointerLocation) }
                .keyboardShortcut("+")
            Button("Alejar") { app.zoomOut(around: app.canvasPointerLocation) }
                .keyboardShortcut("-")
            Button("Tamaño real") { app.resetZoom(around: app.canvasPointerLocation) }
                .keyboardShortcut("0")
            Button("Encajar todo") { app.zoomToFit() }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            Divider()
            Toggle("Mostrar minimapa", isOn: Binding(get: { app.canvas.showsMinimap }, set: { app.canvas.showsMinimap = $0 }))
            Divider()
            Button("Este tablero") { app.toggleInspector(.info) }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Actividad") { app.toggleInspector(.activity) }
                .keyboardShortcut("2", modifiers: [.command, .option])
            if app.sync != nil {
                Divider()
                Button("Mis dispositivos") { app.syncDestination = .sync(.devices) }
            }
        }

        CommandMenu("Ir") {
            Button("Paleta rápida…") { app.openPalette(.quick) }
                .keyboardShortcut("k")
            Button("Ir a tablero…") { app.openPalette(.goToBoard) }
                .keyboardShortcut("o")
            Divider()
            Button("Atrás") { app.goBack() }
                .keyboardShortcut("[")
                .disabled(!app.navigation.canGoBack || app.canvas.editing != nil)
            Button("Adelante") { app.goForward() }
                .keyboardShortcut("]")
                .disabled(!app.navigation.canGoForward || app.canvas.editing != nil)
            Button("Tablero padre") { app.goToParent() }
                .keyboardShortcut(.upArrow)
                .disabled(!app.canGoToParent || app.canvas.editing != nil)
        }
    }
}
