import LibretaCore
import SwiftUI
import UIKit

/// Libreta for iPad (docs/APP_NOTES.md "iPad"): the shared library and new-notebook sheet, and the Pencil-first
/// editor (`PadEditorScreen`). No accounts and no internet; the local network only for personal sync, after consent. Opening `.libreta` / PDF files from Files,
/// AirDrop or «Abrir en…» imports them (`AppModel.open(urls:)`).
@main
struct LibretaPadApp: App {
    @State private var app: AppModel = {
        let model = AppModel(sessionId: "ipad")
        model.platform = PadPlatform()
        return model
    }()
    @State private var settings = PadSettings()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            PadRootView(app: app, settings: settings)
                .onOpenURL { app.open(urls: [$0]) }
                .onAppear {
                    if AppModel.isUITesting { UIView.setAnimationsEnabled(ProcessInfo.processInfo.environment["LIBRETA_UI_TEST_ANIMATIONS"] == "1") }
                    app.flushPendingOpens()
                    // UI tests hand files to the app the way «Abrir en Libreta» does (`onOpenURL`):
                    // `LIBRETA_UI_TEST_OPEN_URLS=<path>[:<path>…]`.
                    if AppModel.isUITesting, let paths = ProcessInfo.processInfo.environment["LIBRETA_UI_TEST_OPEN_URLS"], !paths.isEmpty {
                        app.open(urls: paths.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
                    }
                    // UI tests may start inside a notebook (`LIBRETA_UI_TEST_NOTEBOOK=<id>`).
                    if AppModel.isUITesting, let id = ProcessInfo.processInfo.environment["LIBRETA_UI_TEST_NOTEBOOK"], !id.isEmpty {
                        app.openNotebook(id)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                app.editor?.commitTextIfNeeded()
                PerfLog.flush()
            }
        }
        // Personal sync runs only in the foreground (RFC «Consent and lifecycle»); stops on inactive or background.
        .onChange(of: scenePhase, initial: true) { _, phase in app.sync?.setActive(phase == .active) }
    }
}

/// Library or editor.
struct PadRootView: View {
    let app: AppModel
    let settings: PadSettings

    var body: some View {
        Group {
            if let error = app.loadError {
                ContentUnavailableView {
                    Label("No se pudo abrir la biblioteca", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                }
                .accessibilityIdentifier(AccessibilityID.errorBanner)
            } else if let editor = app.editor {
                PadEditorScreen(model: editor, app: app, settings: settings)
                    // Keyed on the editor instance, not the notebook id: reopening the notebook that is on screen (a
                    // package from Lecturas arriving while it is open) builds a fresh canvas that opens at the page
                    // `openNotebook` chose, exactly like a cold open.
                    .id(ObjectIdentifier(editor))
            } else if let library = app.library {
                PadLibraryScreen(library: library, app: app)
            }
        }
        .overlay(alignment: .bottom) {
            PadBannerView(message: Binding(get: { app.message }, set: { app.message = $0 })).padding(.bottom, 24)
        }
        .overlay(alignment: .bottom) { ExportProgressBanner(activity: app.exportActivity).padding(.bottom, 120) }
        .animation(.easeInOut(duration: 0.2), value: app.exportActivity == nil)
    }
}

/// The library (docs/mockups/Library on iPad): sidebar + grid, new notebook full screen, imports from Files and
/// exports through the share sheet.
struct PadLibraryScreen: View {
    @Bindable var library: LibraryModel
    let app: AppModel
    @State private var newNotebookShown = false
    @State private var coverTarget: Notebook?
    @State private var prompt: LibraryPrompt?
    @State private var move: MoveRequest?
    /// Shown in both orientations (balanced style), hidden only with the header's button or a swipe; starting from
    /// `.automatic` portrait collapsed it with no way back, the navigation bar (and its toggle) being hidden.
    @State private var columns: NavigationSplitViewVisibility = .all
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar(library: library, sync: app.sync, onPrompt: { prompt = $0 }, onMove: { move = $0 })
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
                // The header's «Ocultar / Mostrar barra lateral» is the only toggle (round 4: the system's own showed
                // next to it, two controls doing the same for VoiceOver too).
                .toolbar(removing: .sidebarToggle)
        } detail: {
            LibraryContentView(library: library, app: app,
                               onNewNotebook: { newNotebookShown = true },
                               onPrompt: { prompt = $0 },
                               onMove: { move = $0 },
                               onChangeCover: { coverTarget = $0 },
                               onImportPDF: { importFiles([.pdf]) },
                               onImportLibreta: { importFiles([.libreta]) },
                               onExport: export,
                               sidebar: SidebarToggle(shown: columns != .detailOnly) {
                                   withAnimation { columns = columns == .detailOnly ? .all : .detailOnly }
                               })
                .background(Theme.desk)
                .toolbar(.hidden, for: .navigationBar)
        }
        .navigationSplitViewStyle(.balanced)
        .overlay(alignment: .bottom) { PadBannerView(message: $library.message).padding(.bottom, 24) }
        .fullScreenCover(isPresented: $newNotebookShown) {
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
            .presentationDetents([.large])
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
            .presentationDetents([.height(220)])
        }
        .sheet(item: $move) { m in MoveSheet(library: library, request: m) { move = nil } }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if scenePhase == .active { library.reloadIfChangedExternally() }
        }
    }

    /// Imports without opening (the new notebooks appear in the grid).
    private func importFiles(_ kinds: [FileKind]) {
        Task { @MainActor in
            guard let platform = app.platform else { return }
            let urls = await platform.chooseFiles(kinds, multiple: true, prompt: "Importar")
            var imported = 0
            for url in urls where library.importFile(url) != nil { imported += 1 }
            if imported > 0, library.message == nil {
                library.message = .notice(imported == 1 ? "Libreta importada" : "\(imported) libretas importadas")
            }
        }
    }

    private func export(_ nb: Notebook, _ kind: FileKind) {
        let name = LibraryModel.fileName(nb.title, ext: kind.fileExtension)
        if kind == .pdf {
            // Written in the background (progress banner with «Cancelar»), then shared.
            Task { @MainActor in
                if let m = await app.exportPDFAndShare(notebookId: nb.id, pageIds: nil, name: name) { library.message = m }
            }
            return
        }
        do {
            let pad = app.platform as? PadPlatform
            let shared = try pad?.shareFile(name: name) { try library.exportLibreta(nb.id, to: $0) }
            if shared == true, UITestFiles.saveDirectory != nil {
                library.message = .notice("Exportado: \(name)")
            }
        } catch {
            library.message = .error(error, context: "No se pudo exportar")
        }
    }
}
