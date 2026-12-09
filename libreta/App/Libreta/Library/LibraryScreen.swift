import AppKit
import LibretaCore
import SwiftUI

/// The library window content (docs/mockups/Library): sidebar (sections, folders, trash) and the grid, plus the
/// sheets it opens (new notebook, change cover, prompts, «Mover a…»).
struct LibraryScreen: View {
    @Bindable var library: LibraryModel
    let app: AppModel
    @State private var newNotebookShown = false
    @State private var coverTarget: Notebook?
    @State private var prompt: LibraryPrompt?
    @State private var move: MoveRequest?

    var body: some View {
        NavigationSplitView {
            LibrarySidebar(library: library, onPrompt: { prompt = $0 }, onMove: { move = $0 })
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            LibraryContentView(library: library, app: app,
                               onNewNotebook: { newNotebookShown = true },
                               onPrompt: { prompt = $0 },
                               onMove: { move = $0 },
                               onChangeCover: { coverTarget = $0 },
                               onImportPDF: importPDF,
                               onImportLibreta: importLibreta,
                               onExport: export)
                .background(Theme.desk)
        }
        .overlay(alignment: .bottom) { BannerView(message: $library.message).padding(.bottom, 24) }
        .sheet(isPresented: $newNotebookShown) {
            NewNotebookView(draft: NotebookDraft(), store: app.store, platform: app.platform) {
                newNotebookShown = false
            } onCreate: { draft in
                newNotebookShown = false
                if let nb = library.createNotebook(title: draft.effectiveTitle, cover: draft.cover, paper: draft.paper,
                                                   folderId: library.currentFolderId) {
                    app.openNotebook(nb.id)
                }
            }
        }
        .sheet(item: $coverTarget) { nb in
            NewNotebookView(draft: NotebookDraft(notebook: nb), store: app.store, platform: app.platform, coverOnly: true) {
                coverTarget = nil
            } onCreate: { draft in
                coverTarget = nil
                library.setCover(nb.id, cover: draft.cover)
                if draft.effectiveTitle != nb.title { library.renameNotebook(nb.id, to: draft.effectiveTitle) }
            }
        }
        .sheet(item: $prompt) { p in
            PromptSheet(prompt: p) { text in
                prompt = nil
                guard let text else { return }
                switch p {
                case .newFolder(let parent): _ = library.createFolder(title: text, parentId: parent)
                case .renameNotebook(let id, _): library.renameNotebook(id, to: text)
                case .renameFolder(let id, _): library.renameFolder(id, to: text)
                }
            }
        }
        .sheet(item: $move) { m in MoveSheet(library: library, request: m) { move = nil } }
        .onReceive(NotificationCenter.default.publisher(for: .libretaNewNotebook)) { _ in newNotebookShown = true }
        .onReceive(NotificationCenter.default.publisher(for: .libretaNewFolder)) { _ in
            prompt = .newFolder(parentId: library.currentFolderId)
        }
        .onReceive(NotificationCenter.default.publisher(for: .libretaImport)) { _ in importAny() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if NSApp.isActive { library.reloadIfChangedExternally() }
        }
    }

    private func importPDF() {
        Task { @MainActor in
            guard let platform = app.platform else { return }
            let urls = await platform.chooseFiles([.pdf], multiple: true, prompt: "Importar")
            importFiles(urls)
        }
    }

    private func importLibreta() {
        Task { @MainActor in
            guard let platform = app.platform else { return }
            let urls = await platform.chooseFiles([.libreta], multiple: true, prompt: "Importar")
            importFiles(urls)
        }
    }

    private func importAny() {
        Task { @MainActor in
            guard let platform = app.platform else { return }
            let urls = await platform.chooseFiles([.pdf, .libreta], multiple: true, prompt: "Importar")
            importFiles(urls)
        }
    }

    /// Imports without opening (the new notebooks appear in the grid).
    private func importFiles(_ urls: [URL]) {
        var imported = 0
        for url in urls {
            guard let data = try? Data(contentsOf: url) else {
                library.message = .error(LibretaError(.io, "No se puede leer \(url.lastPathComponent)"))
                continue
            }
            let nb = url.pathExtension.lowercased() == "pdf"
                ? library.importPDF(data: data, fileName: url.lastPathComponent)
                : library.importLibreta(data: data)
            if nb != nil { imported += 1 }
        }
        if imported > 0, library.message == nil {
            library.message = .notice(imported == 1 ? "Libreta importada" : "\(imported) libretas importadas")
        }
    }

    private func export(_ nb: Notebook, _ kind: FileKind) {
        Task { @MainActor in
            do {
                let data = kind == .pdf ? try library.exportPDF(nb.id) : try library.exportLibreta(nb.id)
                if let url = await app.platform?.save(data, suggestedName: LibraryModel.fileName(nb.title, ext: kind.fileExtension), kind: kind) {
                    library.message = .notice("Exportado: \(url.lastPathComponent)")
                }
            } catch {
                library.message = .error(error, context: "No se pudo exportar")
            }
        }
    }
}

extension Notification.Name {
    static let libretaNewNotebook = Notification.Name("dev.libreta.newNotebook")
    static let libretaNewFolder = Notification.Name("dev.libreta.newFolder")
    static let libretaImport = Notification.Name("dev.libreta.import")
}
