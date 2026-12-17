import Foundation
import LibretaCore
import Observation

/// The app's root state: the library (opened from `LIBRETA_HOME`, else Application Support), the library model, the
/// open notebook (one editor per window), tool settings and the render service.
@MainActor
@Observable
final class AppModel {
    private(set) var store: LibretaStore?
    private(set) var library: LibraryModel?
    private(set) var editor: EditorModel?
    let tools: ToolState
    var loadError: String?
    var message: UserMessage?
    /// The PDF export running in the background (progress banner with «Cancelar»; one at a time).
    var exportActivity: ExportActivity?
    /// «Mis dispositivos»: the sync facade over this library (see SyncAppHost; nil when the library failed to open).
    @ObservationIgnored private(set) var sync: SyncAppHost?
    /// A file to import that arrived before the library was ready (Finder «Abrir con»).
    @ObservationIgnored var pendingOpenURLs: [URL] = []
    /// File panels and pasteboard of the platform (set by the app at launch).
    @ObservationIgnored var platform: PlatformServices?
    @ObservationIgnored private(set) var render: RenderService?
    @ObservationIgnored private(set) var thumbnails: RenderService?
    /// Undo history session of this window (stable across relaunches so «Deshacer» keeps working after reopening).
    let sessionId: String
    /// Set while a notebook opens (perf probe: open request → first page on screen).
    @ObservationIgnored var openStartedAt: CFAbsoluteTime?

    nonisolated static var isUITesting: Bool { ProcessInfo.processInfo.environment["LIBRETA_UI_TESTING"] == "1" }

    init(location: LibraryLocation = .resolve(), sessionId: String, persistTools: Bool = !AppModel.isUITesting) {
        self.sessionId = sessionId
        tools = ToolState(defaults: persistTools ? .standard : nil)
        FontRegistry.registerBundledFonts()
        do {
            let store = try LibretaStore(location: location)
            self.store = store
            render = RenderService(store: store)
            thumbnails = RenderService(store: store, label: "dev.libreta.thumbnails", qos: .utility)
            library = LibraryModel(store: store)
            sync = SyncAppHost.make(store: store)
            #if os(iOS)
            // Files iOS copied into Documents/Inbox for us (LibraryModel.inboxDirectory): deleted once imported;
            // what an earlier run left behind goes now.
            if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
                library?.inboxDirectory = inbox
                DispatchQueue.global(qos: .utility).async { LibraryModel.sweepInbox(inbox) }
            }
            #endif
            // Launch maintenance: trash older than 30 days, old undo history, unreferenced assets (off the main thread).
            DispatchQueue.global(qos: .utility).async {
                _ = try? store.runMaintenance()
            }
            // Warm MathJax so the first formula typesets quickly.
            DispatchQueue.global(qos: .utility).async { _ = try? MathTypesetter.shared() }
        } catch {
            loadError = (error as? LibretaError)?.message ?? error.localizedDescription
        }
        sync?.controller?.onCommitted = { [weak self] _ in self?.syncCommitted() }
    }

    /// A sync round committed received documents. They were written on this process's connection, so PRAGMA
    /// data_version does not move: reload what is on screen explicitly (an editor with unsaved state was never
    /// written under — the adapter deferred — and keeps its state).
    func syncCommitted() {
        library?.reload()
        editor?.reloadIfChangedExternally(force: true)
    }

    // MARK: Navigation

    func openNotebook(_ id: String, pageId: String? = nil) {
        guard let store, let render else { return }
        closeAndSurface(editor)
        openStartedAt = CFAbsoluteTimeGetCurrent()
        do {
            let model = try EditorModel(store: store, notebookId: id, tools: tools, render: render, sessionId: sessionId)
            if let pageId, let i = model.pageIndex(pageId) { model.currentPageIndex = i }
            if let probe = sync?.probe {
                model.onUnsavedStateChange = { [weak model] dirty in probe.set(notebookId: model?.notebook.id, dirty: dirty) }
            }
            editor = model
        } catch {
            message = .error(error, context: "No se pudo abrir la libreta")
        }
    }

    func closeEditor() {
        closeAndSurface(editor)
        editor = nil
        sync?.probe.set(notebookId: nil, dirty: false)
        library?.reload()
    }

    /// Closes `editor` (pending text is committed) and keeps an error it reported on the way out — the store refusing
    /// the text being typed («La página está en la Papelera» after another window trashed it…) — in the app's banner,
    /// since the editor's own banner goes away with it.
    private func closeAndSurface(_ editor: EditorModel?) {
        guard let editor else { return }
        let before = editor.message?.id
        editor.close()
        if let m = editor.message, m.id != before, m.kind == .error { message = m }
    }

    // MARK: Files from outside (Finder, drag onto the Dock icon, share)

    /// Imports `.libreta` and PDF files and opens the last notebook. A `.libreta` sent by another app (Lecturas'
    /// «Enviar notas» / «Enviar página actual») is received into its notebook (`openArchive`), which opens at the
    /// first appended page (at its last page when everything had already arrived) with the confirmation banner.
    /// Opening the notebook that is already in the editor reloads it, so the new pages show.
    func open(urls: [URL]) {
        guard let library else { pendingOpenURLs += urls; return }
        var last: (notebook: Notebook, pageId: String?)?
        for url in urls {
            if let n = library.importFile(url) {
                last = (n, library.lastReceive.flatMap { library.pageToOpen(after: $0) })
            }
            if let m = library.message { message = m; library.message = nil }
        }
        if let last { openNotebook(last.notebook.id, pageId: last.pageId) }
    }

    func flushPendingOpens() {
        guard !pendingOpenURLs.isEmpty, library != nil else { return }
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        open(urls: urls)
    }
}
