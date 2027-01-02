import LienzoCore
import SwiftUI

/// Hardware keyboard shortcuts, identical to the macOS menu commands (`LienzoCommands`). Hold ⌘ to
/// see them. Unlike macOS, items are never disabled: iPadOS builds the menu once, so state-based
/// `.disabled` would freeze; each action checks its preconditions instead. Keys without ⌘ (⌫, ↩, ⎋, arrows) and ⌘A / ⌘V are handled by the canvas key view
/// (`CanvasInputView`) only while no text input has the focus.
struct PadCommands: Commands {
    let app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nueva nota") { if app.hasBoard { app.createNote() } }
                .keyboardShortcut("n")
            Button("Nuevo sub-tablero") { if app.hasBoard { app.createChildBoardCard() } }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Nuevo tablero") { app.createBoard(parentId: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Elementos…") { if app.hasBoard { app.showsElements = true } }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Plantillas…") { app.showsTemplates = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Nueva columna") { if app.hasBoard { app.createColumn() } }
            Button("Añadir enlace…") { if app.hasBoard { app.urlPrompt = .link } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Añadir video…") { if app.hasBoard { app.urlPrompt = .video } }
            Button("Añadir fotos…") { app.chooseImages() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .importExport) {
            Button("Importar archivo .lienzo…") { app.chooseArchivesToImport() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Menu("Exportar tablero") {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button("\(AppModel.exportFormatTitle(format))…") { if app.hasBoard { app.exportBoard(format: format) } }
                }
            }
        }

        CommandGroup(replacing: .undoRedo) {
            Button("Deshacer") { app.undo() }
                .keyboardShortcut("z")
            Button("Rehacer") { app.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }

        CommandGroup(after: .pasteboard) {
            Button("Pegar como notas (una por línea)") { if app.canvas.editing == nil { app.pasteFromClipboard(splitLines: true) } }
                .keyboardShortcut("v", modifiers: [.command, .option])
            Divider()
            Button("Duplicar") { if app.canvas.editing == nil, !app.canvas.selection.isEmpty { app.duplicateSelection() } }
                .keyboardShortcut("d")
            Button("Conectar selección") { if app.canvas.selection.count >= 2 { app.connectSelection() } }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Ordenar flechas") { if app.canvas.editing == nil, app.hasBoard { app.tidyConnections() } }
                .keyboardShortcut("l", modifiers: [.command, .option])
        }

        CommandGroup(before: .textEditing) {
            // Menu commands (not key commands of the text view): iPadOS routes them whatever has
            // the keyboard focus.
            Button("Terminar edición") { app.finishEditingFromKeyboard() }
                .keyboardShortcut(.return, modifiers: .command)
            Button("Cancelar") { app.escapeFromKeyboard() }
                .keyboardShortcut(.escape, modifiers: [])
        }

        CommandGroup(replacing: .textEditing) {
            Button("Buscar…") { app.openPalette(.search) }
                .keyboardShortcut("f")
        }

        CommandMenu("Ver") {
            // ⌘+ / ⌘= / ⌘− reach the canvas and the note editor as key commands
            // (`CanvasInputView.zoomKeyCommands`): iPadOS keeps those keys for its Bigger / Smaller
            // text commands, so these items only list the shortcuts and serve the menu.
            Button("Acercar") { app.zoomFromKeyboard(1) }
                .keyboardShortcut("+")
            Button("Alejar") { app.zoomFromKeyboard(-1) }
                .keyboardShortcut("-")
            Button("Tamaño real") { app.resetZoom(around: app.canvasPointerLocation) }
                .keyboardShortcut("0")
            Button("Encajar todo") { app.zoomToFit() }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            Divider()
            Button("Este tablero") { app.toggleInspector(.info) }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Actividad") { app.toggleInspector(.activity) }
                .keyboardShortcut("2", modifiers: [.command, .option])
        }

        CommandMenu("Ir") {
            Button("Paleta rápida…") { app.openPalette(.quick) }
                .keyboardShortcut("k")
            Button("Ir a tablero…") { app.openPalette(.goToBoard) }
                .keyboardShortcut("o")
            Divider()
            Button("Atrás") { if app.canvas.editing == nil, app.navigation.canGoBack { app.goBack() } }
                .keyboardShortcut("[")
            Button("Adelante") { if app.canvas.editing == nil, app.navigation.canGoForward { app.goForward() } }
                .keyboardShortcut("]")
            Button("Tablero padre") { if app.canvas.editing == nil, app.canGoToParent { app.goToParent() } }
                .keyboardShortcut(.upArrow)
        }
    }
}
