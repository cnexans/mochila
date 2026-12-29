import AppKit
import LecturasCore
import LibretaCore
import SwiftUI

/// Menu bar commands and keyboard shortcuts (docs/SPEC.md «Reader», «Tools», «Library UI»).
struct LecturasCommands: Commands {
    @ObservedObject var holder: AppHolder

    private var app: AppModel? { holder.app }
    private var reader: ReaderModel? { holder.app?.reader }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Ajustes…") { app?.showSettings = true }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("Cargar libros…") {
                guard let app else { return }
                if !app.libraryShown { app.closeReader() }
                Task { app.libraryModel.load(await app.services.chooseBooks()) }
            }
            .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("Volver a la biblioteca") { app?.closeReader() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(reader == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(reader?.undoLabel ?? "Deshacer") { routeUndo(redo: false) }
                .keyboardShortcut("z", modifiers: .command)
            Button(reader?.redoLabel ?? "Rehacer") { routeUndo(redo: true) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Buscar…") { holder.requestSearch() }
                .keyboardShortcut("f", modifiers: .command)
            Button("Siguiente coincidencia") { reader?.nextHit() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(reader == nil)
            Button("Coincidencia anterior") { reader?.previousHit() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(reader == nil)
        }
        CommandMenu("Lector") {
            Button("Ir a la página…") { reader?.showGoTo = true }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(reader == nil)
            Button("Marcar página") { reader?.toggleBookmark() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(reader == nil)
            Button("Índice") { reader?.panelVisible.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(reader == nil)
            Button("Notas") { reader?.notes.toggle() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(reader == nil)
            Divider()
            ForEach(Array(ReaderTool.allCases.enumerated()), id: \.element) { i, tool in
                Button(tool.label) { reader?.tool = tool }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    .disabled(reader == nil || reader?.notes.calcoActive == true)
            }
            Divider()
            Button("Enviar página actual a Libreta") { reader?.sendCurrentPage() }
                .disabled(reader == nil)
        }
        CommandGroup(before: .toolbar) {
            Button("Acercar") { reader?.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(reader == nil)
            Button("Acercar") { reader?.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(reader == nil)
            Button("Alejar") { reader?.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(reader == nil)
            Button("Tamaño ajustado") { reader?.actualSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(reader == nil)
            Divider()
            Button("Focus") { app?.libraryModel.setViewMode(.focus) }
                .keyboardShortcut("1", modifiers: [.command, .option])
                .disabled(reader != nil)
            Button("Cuadrícula") { app?.libraryModel.setViewMode(.grid) }
                .keyboardShortcut("2", modifiers: [.command, .option])
                .disabled(reader != nil)
            Button("Categorías") { app?.libraryModel.setViewMode(.topics) }
                .keyboardShortcut("3", modifiers: [.command, .option])
                .disabled(reader != nil)
            Button("Estante") { app?.libraryModel.setViewMode(.shelf) }
                .keyboardShortcut("4", modifiers: [.command, .option])
                .disabled(reader != nil)
            Divider()
        }
    }

    /// ⌘Z goes to the text field being typed in (its own undo), then the notes sheet when the pen last wrote there,
    /// otherwise to the reader's annotations.
    private func routeUndo(redo: Bool) {
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable, let um = tv.undoManager {
            redo ? um.redo() : um.undo()
            return
        }
        guard let reader else { return }
        if reader.notes.visible, reader.notes.lastInput == .sheet {
            redo ? reader.notes.redo() : reader.notes.undo()
        } else {
            redo ? reader.redo() : reader.undo()
        }
    }
}
