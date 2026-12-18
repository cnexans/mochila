import Foundation
import LibretaCore
import MochilaSyncUI
import Observation

/// What the library shows (sidebar selection).
enum LibrarySection: Hashable {
    case all, favorites, recents, trash
    case folder(String)
    /// «Mis dispositivos» and its screens (pairing, «Qué sincronizar», a device's status).
    case sync(SyncRoute)

    var title: String {
        switch self {
        case .all: return "Todas las libretas"
        case .favorites: return "Favoritas"
        case .recents: return "Recientes"
        case .trash: return "Papelera"
        case .folder: return "Carpeta"
        case .sync: return "Mis dispositivos"
        }
    }
}

/// What the trash holds (the core's `TrashContents`, copied).
struct TrashListing: Hashable {
    var folders: [Folder] = []
    var notebooks: [Notebook] = []
    var pages: [Page] = []
    /// Per trashed page: its notebook's title and the number the page had there (`LibraryFormat.formerPageNumber`).
    var pageInfo: [String: (title: String, number: Int)] = [:]

    static func == (a: TrashListing, b: TrashListing) -> Bool {
        a.folders == b.folders && a.notebooks == b.notebooks && a.pages == b.pages
    }

    func hash(into h: inout Hasher) { h.combine(folders); h.combine(notebooks); h.combine(pages) }

    /// The listing without the trashed notebooks and folders in `ids`: the synchronized deletions the Papelera already
    /// shows once in its sync section, with the retention and «Restaurar» of the sync trash (review fix 3).
    func hiding(_ ids: Set<String>) -> TrashListing {
        guard !ids.isEmpty else { return self }
        var t = self
        t.folders.removeAll { ids.contains($0.id) }
        t.notebooks.removeAll { ids.contains($0.id) }
        return t
    }

    var count: Int { folders.count + notebooks.count + pages.count }

    /// «Página n de «título»» (or «Página de «título»» when the notebook is gone).
    func pageName(_ p: Page) -> String {
        guard let info = pageInfo[p.id] else { return "Página de «»" }
        return info.number > 0 ? "Página \(info.number) de «\(info.title)»" : "Página de «\(info.title)»"
    }
}

/// The subtree explanation shown before a synchronized folder goes to the Papelera.
struct SyncFolderTrash: Identifiable, Equatable {
    var id: String
    var title: String
    var message: String
}

/// A folder with its children (sidebar tree).
struct FolderNode: Identifiable, Hashable {
    var folder: Folder
    var children: [FolderNode]
    var depth: Int
    var id: String { folder.id }
}

/// A row of the library's search results.
struct SearchResult: Identifiable, Hashable {
    var index: Int
    var hit: SearchHit
    /// Height ÷ width of the hit's page (its paper: A4, Carta, landscape, an imported PDF page…), for the thumbnail.
    var pageAspect: Double = PaperSpec.default.height / PaperSpec.default.width
    var id: Int { index }
}

/// Sort order of the grid (docs/SPEC.md: modified, created, name).
enum LibrarySort: String, CaseIterable, Identifiable {
    case modified, created, name
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .modified: return "Modificación"
        case .created: return "Creación"
        case .name: return "Nombre"
        }
    }
    var coreSort: NotebookSort {
        switch self {
        case .modified: return .modified
        case .created: return .created
        case .name: return .name
        }
    }
    static let defaultsKey = "libreta.library.sort"
}

/// The library window's state: sidebar tree, the notebooks of the selected section, search, trash, and the library
/// actions (docs/SPEC.md "UI ▸ Library"). Notebook-level actions are not in the undo log (core decision).
@MainActor
@Observable
final class LibraryModel {
    let store: LibretaStore
    var section: LibrarySection = .all { didSet { if section != oldValue { reload() } } }
    var sort: LibrarySort = .modified {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: LibrarySort.defaultsKey)
            if sort != oldValue { reload() }
        }
    }
    var searchText = "" { didSet { if searchText != oldValue { runSearch() } } }
    private(set) var searchResults: [SearchResult] = []
    private(set) var notebooks: [NotebookSummary] = []
    private(set) var folderTree: [FolderNode] = []
    private(set) var allFolders: [Folder] = []
    /// Folders shown as chips above the grid (children of the selected folder; root folders in «Todas»).
    private(set) var subfolders: [(folder: Folder, count: Int)] = []
    private(set) var trash = TrashListing()
    private(set) var trashCount = 0
    var message: UserMessage?
    /// What the last `importLibreta` did when the file was a package sent by another app (nil otherwise).
    private(set) var lastReceive: ArchiveReceiveResult?
    /// Bumped on every reload (cover caches key on it).
    private(set) var revision = 0
    @ObservationIgnored private var lastDataVersion: Int?
    /// LibretaPad's `Documents/Inbox` (nil on the Mac). With `LSSupportsOpeningDocumentsInPlace = false` iOS copies
    /// every file opened with Libreta («Abrir en Libreta», a package Lecturas sends, a PDF from Files) into it and the
    /// app must delete the copy: `importFile` does once the file is imported, `sweepInbox` at launch.
    @ObservationIgnored var inboxDirectory: URL?

    init(store: LibretaStore) {
        self.store = store
        if let raw = UserDefaults.standard.string(forKey: LibrarySort.defaultsKey), let s = LibrarySort(rawValue: raw) {
            sort = s
        }
        reload()
    }

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    var sectionTitle: String {
        if case .folder(let id) = section { return allFolders.first { $0.id == id }?.title ?? "Carpeta" }
        return section.title
    }

    var currentFolderId: String? {
        if case .folder(let id) = section { return id }
        return nil
    }

    // MARK: Loading

    func reload() {
        do {
            allFolders = try store.allFolders()
            folderTree = Self.tree(allFolders, parent: nil, depth: 0)
            switch section {
            case .all: notebooks = try store.notebooks(.all, sort: sort.coreSort)
            case .favorites: notebooks = try store.notebooks(.favorites, sort: sort.coreSort)
            case .recents: notebooks = try store.notebooks(.recent(limit: 30), sort: sort.coreSort)
            case .trash, .sync: notebooks = []
            case .folder(let id):
                if allFolders.contains(where: { $0.id == id }) {
                    notebooks = try store.notebooks(.folder(id), sort: sort.coreSort)
                } else {
                    section = .all
                    return
                }
            }
            let parent: String? = currentFolderId
            let showChips: Bool = { if case .folder = section { return true }; return section == .all }()
            subfolders = showChips ? try allFolders.filter { $0.parentId == parent }.map { f in
                (f, try store.notebooks(.folder(f.id)).count + allFolders.filter { $0.parentId == f.id }.count)
            } : []
            let t = try store.trash()
            trash = TrashListing(folders: t.folders, notebooks: t.notebooks, pages: t.pages,
                                 pageInfo: try Self.trashPageInfo(t.pages, store: store))
            trashCount = trash.folders.count + trash.notebooks.count + trash.pages.count
            lastDataVersion = try? store.dataVersion()
            revision += 1
            if isSearching { runSearch() }
        } catch {
            message = .error(error)
        }
    }

    /// Reloads when another process (the CLI, another window) changed the library.
    func reloadIfChangedExternally() {
        guard let v = try? store.dataVersion(), v != lastDataVersion else { return }
        reload()
    }

    /// Titles and former numbers of the trashed pages (one query per notebook with pages in the trash).
    static func trashPageInfo(_ pages: [Page], store: LibretaStore) throws -> [String: (title: String, number: Int)] {
        var out: [String: (title: String, number: Int)] = [:]
        for (notebookId, trashed) in Dictionary(grouping: pages, by: \.notebookId) {
            let title = try store.notebook(notebookId)?.title ?? ""
            let live = try store.pages(notebookId: notebookId)
            for p in trashed { out[p.id] = (title, LibraryFormat.formerPageNumber(p, live: live, trashed: trashed)) }
        }
        return out
    }

    static func tree(_ folders: [Folder], parent: String?, depth: Int) -> [FolderNode] {
        folders.filter { $0.parentId == parent }.map {
            FolderNode(folder: $0, children: tree(folders, parent: $0.id, depth: depth + 1), depth: depth)
        }
    }

    /// The tree flattened in display order (sidebar rows, «Mover a…» targets).
    var flatFolders: [FolderNode] {
        func walk(_ nodes: [FolderNode]) -> [FolderNode] { nodes.flatMap { [$0] + walk($0.children) } }
        return walk(folderTree)
    }

    private func runSearch() {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searchResults = []; return }
        let hits = (try? store.search(q, limit: 100)) ?? []
        var aspects: [String: Double] = [:]
        searchResults = hits.enumerated().map { i, hit in
            var r = SearchResult(index: i, hit: hit)
            if let pageId = hit.pageId {
                if aspects[pageId] == nil, let page = try? store.page(pageId) {
                    aspects[pageId] = page.paper.height / max(page.paper.width, 1)
                }
                r.pageAspect = aspects[pageId] ?? r.pageAspect
            }
            return r
        }
    }

    // MARK: Actions

    @discardableResult
    private func run<T>(_ context: String? = nil, _ body: () throws -> T) -> T? {
        do {
            let v = try body()
            reload()
            return v
        } catch {
            message = .error(error, context: context)
            reload()
            return nil
        }
    }

    /// Creates a notebook in the selected folder (or `folderId`).
    @discardableResult
    func createNotebook(title: String, cover: CoverSpec, paper: PaperSpec, folderId: String? = nil) -> Notebook? {
        run("No se pudo crear la libreta") {
            try store.createNotebook(title: title, folderId: folderId ?? currentFolderId, cover: cover, paper: paper)
        }
    }

    @discardableResult
    func createFolder(title: String, parentId: String? = nil) -> Folder? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return run("No se pudo crear la carpeta") {
            try store.createFolder(title: t.isEmpty ? Titles.untitledFolder : t, parentId: parentId ?? currentFolderId)
        }
    }

    func renameNotebook(_ id: String, to title: String) {
        run("No se pudo renombrar") { _ = try store.renameNotebook(id, title: title) }
    }

    func renameFolder(_ id: String, to title: String) {
        run("No se pudo renombrar") { _ = try store.renameFolder(id, title: title) }
    }

    func duplicateNotebook(_ id: String) {
        run("No se pudo duplicar") { _ = try store.duplicateNotebook(id) }
    }

    func moveNotebook(_ id: String, to folderId: String?) {
        run("No se pudo mover") { _ = try store.moveNotebook(id, to: folderId) }
    }

    func moveFolder(_ id: String, to parentId: String?) {
        run("No se pudo mover") { _ = try store.moveFolder(id, to: parentId) }
    }

    func setFavorite(_ id: String, _ favorite: Bool) {
        run { _ = try store.setFavorite(id, favorite) }
    }

    func setCover(_ id: String, cover: CoverSpec) {
        run("No se pudo cambiar la portada") { _ = try store.setCover(id, cover: cover) }
    }

    func trashNotebook(_ id: String) {
        run("No se pudo mover a la Papelera") { try store.trashNotebook(id) }
    }

    /// A synchronized folder waiting for the subtree explanation before it goes to the Papelera.
    var folderPendingTrash: SyncFolderTrash?

    /// «Mover a la Papelera» on a folder: synchronized folders explain the subtree first.
    func requestTrashFolder(_ id: String, sync: SyncAppHost?) {
        guard let sync, sync.isSynced(folderId: id), let folder = allFolders.first(where: { $0.id == id }) else {
            return trashFolder(id)
        }
        let text = SyncStateText.subtreeDeletion(app: "libreta", title: folder.title,
                                                 documents: subtreeNotebookCount(folderId: id))
        folderPendingTrash = SyncFolderTrash(id: id, title: text.title, message: text.message)
    }

    /// Notebooks in the folder and its subfolders.
    func subtreeNotebookCount(folderId: String) -> Int {
        notebookCount(folderId: folderId)
            + allFolders.filter { $0.parentId == folderId }.reduce(0) { $0 + subtreeNotebookCount(folderId: $1.id) }
    }

    func trashFolder(_ id: String) {
        run("No se pudo mover a la Papelera") { try store.trashFolder(id) }
        if case .folder(let f) = section, !allFolders.contains(where: { $0.id == f }) { section = .all }
    }

    func restoreNotebook(_ id: String) { run("No se pudo restaurar") { try store.restoreNotebook(id) } }
    func restoreFolder(_ id: String) { run("No se pudo restaurar") { try store.restoreFolder(id) } }
    func restorePages(_ ids: [String]) { run("No se pudo restaurar") { try store.restorePages(ids) } }
    func deleteNotebookForever(_ id: String) { run("No se pudo eliminar") { try store.deleteNotebookForever(id) } }
    func deleteFolderForever(_ id: String) { run("No se pudo eliminar") { try store.deleteFolderForever(id) } }
    func deletePagesForever(_ ids: [String]) { run("No se pudo eliminar") { try store.deletePagesForever(ids) } }

    /// «Vaciar Papelera». `keeping`: synchronized deletions, listed in the sync section, which keep their 30-day
    /// retention and stay restorable from there (review fix 3).
    func emptyTrash(keeping: Set<String> = []) {
        run("No se pudo vaciar la Papelera") {
            let t = try store.trash()
            if !t.pages.isEmpty { try store.deletePagesForever(t.pages.map(\.id)) }
            for n in t.notebooks where !keeping.contains(n.id) { try store.deleteNotebookForever(n.id) }
            for f in t.folders where !keeping.contains(f.id) { try store.deleteFolderForever(f.id) }
        }
    }

    // MARK: Import / export

    /// Opens a `.libreta` file through `openArchive` (docs/SPEC.md «Receiving notes from Lecturas»): a package sent
    /// by another app (`append`) is received into the notebook that app keeps (created the first time, in the
    /// selected folder; pages already received are skipped) and `lastReceive` / `message` say what happened; any
    /// other file is imported as a new notebook in the selected folder. Streamed from the file: memory does not grow
    /// with the assets it carries.
    @discardableResult
    func importLibreta(fileURL: URL) -> Notebook? {
        lastReceive = nil
        guard let opened = run("No se pudo importar la libreta", { try store.openArchive(fileURL: fileURL, folderId: currentFolderId) }) else {
            return nil
        }
        if let received = opened.receive {
            lastReceive = received
            message = .notice(received.message)
        }
        return opened.notebook
    }

    /// The page to show for the last received package: its first appended page, else (nothing new) the notebook's
    /// last live page.
    func pageToOpen(after received: ArchiveReceiveResult) -> String? {
        received.firstAppendedPageId ?? (try? store.pages(notebookId: received.notebook.id).last?.id)
    }

    /// Imports a file from outside (open panel, Finder, Files, drag & drop): a PDF (by extension or by its
    /// `%PDF-` header) becomes a new notebook, anything else is read as a streamed `.libreta`. Errors go to
    /// `message`; returns the new notebook.
    @discardableResult
    func importFile(_ url: URL) -> Notebook? {
        let notebook = readFile(url)
        // The Inbox copy is ours to delete once it is in the library (a failed one goes in the next launch's sweep).
        if notebook != nil, let inboxDirectory, Self.isInside(url, directory: inboxDirectory) {
            try? FileManager.default.removeItem(at: url)
        }
        return notebook
    }

    private func readFile(_ url: URL) -> Notebook? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            message = .error(LibretaError(.io, "No se puede leer \(url.lastPathComponent)"))
            return nil
        }
        if url.pathExtension.lowercased() == "pdf" || Self.hasPDFHeader(url) {
            guard let data = try? Data(contentsOf: url) else {
                message = .error(LibretaError(.io, "No se puede leer \(url.lastPathComponent)"))
                return nil
            }
            return importPDF(data: data, fileName: url.lastPathComponent)
        }
        return importLibreta(fileURL: url)
    }

    /// True when `url` lies inside `directory` (symlinks resolved: `/var` is `/private/var` on iOS).
    nonisolated static func isInside(_ url: URL, directory: URL) -> Bool {
        let dir = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let file = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return file.count > dir.count && Array(file.prefix(dir.count)) == dir
    }

    /// Launch sweep of the Inbox: deletes what an earlier run left there (a file that failed to import, a run that
    /// ended before it was read). Entries whose inode changed less than `grace` ago are kept: iOS may have just
    /// moved in the file this launch was started to open (`onOpenURL` comes after the app is up). The status-change
    /// time is used because a copy cannot carry it over from the source, unlike the creation and modification dates.
    /// Returns the deleted URLs.
    @discardableResult
    nonisolated static func sweepInbox(_ directory: URL, now: Date = Date(), grace: TimeInterval = 10 * 60) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.attributeModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return [] }
        var removed: [URL] = []
        for entry in entries {
            let changed = (try? entry.resourceValues(forKeys: Set(keys)))?.attributeModificationDate ?? .distantPast
            guard now.timeIntervalSince(changed) >= grace else { continue }
            if (try? fm.removeItem(at: entry)) != nil { removed.append(entry) }
        }
        return removed
    }

    /// True when the first KiB of the file holds `%PDF-` (PDFs may start with junk before the header).
    static func hasPDFHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 1024)) ?? Data()
        return head.range(of: Data("%PDF-".utf8)) != nil
    }

    /// Imports a PDF as a new notebook (title from the PDF or the file name).
    @discardableResult
    func importPDF(data: Data, fileName: String) -> Notebook? {
        run("No se pudo importar el PDF") { try store.importPDF(data, fileName: fileName, folderId: currentFolderId).notebook }
    }

    /// Writes the notebook's `.libreta` to `url`, streamed (`exportNotebook(_:to:)`: replaced atomically, memory
    /// does not grow with the assets).
    func exportLibreta(_ id: String, to url: URL) throws { try store.exportNotebook(id, to: url) }

    func exportPDF(_ id: String) throws -> Data {
        try PDFExporter.export(store: store, notebookId: id, pageIds: nil, textDrawer: CoreTextBoxDrawer())
    }

    func notebook(_ id: String) -> Notebook? { try? store.notebook(id) }

    /// Number of live notebooks in a folder (sidebar badges).
    func notebookCount(folderId: String) -> Int { (try? store.notebooks(.folder(folderId)).count) ?? 0 }

    /// Suggested export file name: the title without characters file systems refuse.
    static func fileName(_ title: String, ext: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return (cleaned.isEmpty ? "Libreta" : cleaned) + "." + ext
    }
}
