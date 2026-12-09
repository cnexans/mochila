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
            // Launch maintenance: trash older than 30 days, old undo history, unreferenced assets (off the main thread).
            DispatchQueue.global(qos: .utility).async {
                _ = try? store.runMaintenance()
            }
            // Warm MathJax so the first formula typesets quickly.
            DispatchQueue.global(qos: .utility).async { _ = try? MathTypesetter.shared() }
        } catch {
            loadError = (error as? LibretaError)?.message ?? error.localizedDescription
        }
    }

    // MARK: Navigation

    func openNotebook(_ id: String, pageId: String? = nil) {
        guard let store, let render else { return }
        editor?.close()
        openStartedAt = CFAbsoluteTimeGetCurrent()
        do {
            let model = try EditorModel(store: store, notebookId: id, tools: tools, render: render, sessionId: sessionId)
            if let pageId, let i = model.pageIndex(pageId) { model.currentPageIndex = i }
            editor = model
        } catch {
            message = .error(error, context: "No se pudo abrir la libreta")
        }
    }

    func closeEditor() {
        editor?.close()
        editor = nil
        library?.reload()
    }

    // MARK: Files from outside (Finder, drag onto the Dock icon, share)

    /// Imports `.libreta` and PDF files; opens the last imported notebook.
    func open(urls: [URL]) {
        guard let library else { pendingOpenURLs += urls; return }
        var last: Notebook?
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                message = .error(LibretaError(.io, "No se puede leer \(url.lastPathComponent)"))
                continue
            }
            if url.pathExtension.lowercased() == "pdf" || data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil {
                last = library.importPDF(data: data, fileName: url.lastPathComponent) ?? last
            } else {
                last = library.importLibreta(data: data) ?? last
            }
            if let m = library.message { message = m; library.message = nil }
        }
        if let last { openNotebook(last.id) }
    }

    func flushPendingOpens() {
        guard !pendingOpenURLs.isEmpty, library != nil else { return }
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        open(urls: urls)
    }
}
