import Combine
import Foundation
import LecturasCore
import LibretaCore
import SwiftUI

/// The library screen's state (docs/SPEC.md «Library UI»): books, filters, sort, Focus position, search, loading
/// batches, the ficha and the undo banner. Shared by the Mac and iPad apps.
///
/// Connections: `library` (main thread: listings and edits), a worker connection (imports, exports, purges) and the
/// indexer's (background text indexing, `IndexingService`), all WAL, so the UI never waits on background writes.
@MainActor
final class LibraryModel: ObservableObject {
    enum ViewMode: String, CaseIterable { case focus, grid, topics }

    struct Banner: Identifiable {
        let id = UUID()
        var text: String
        var actionTitle: String?
        var action: (() -> Void)?
        /// Runs when the banner goes away without its action (expiry or replaced).
        var onDismiss: (() -> Void)?
        var seconds: Double = 10
    }

    /// What the ficha shows: one book (view mode from the library) or the walk after loading (editable).
    struct FichaRequest: Identifiable, Equatable {
        let id = UUID()
        var bookIds: [String]
        var index: Int
        var afterImport: Bool
        static func == (a: FichaRequest, b: FichaRequest) -> Bool { a.id == b.id && a.index == b.index }
    }

    let library: Library
    let worker: Library
    let indexing: IndexingService
    private let workQueue = DispatchQueue(label: "dev.lecturas.work", qos: .userInitiated)
    private let searchQueue = DispatchQueue(label: "dev.lecturas.search", qos: .userInitiated)
    private let searchLibrary: Library
    private let defaults: UserDefaults

    @Published private(set) var allBooks: [Book] = []
    @Published private(set) var books: [Book] = []
    @Published private(set) var categories: [CategoryCount] = []
    @Published private(set) var tagCounts: [TagCount] = []
    @Published private(set) var continueReading: [Book] = []
    @Published var viewMode: ViewMode {
        didSet {
            if viewMode == .focus || viewMode == .grid {
                shelfMode = viewMode
                defaults.set(viewMode.rawValue, forKey: "library.viewMode")
            }
        }
    }
    /// Focus or grid to restore when leaving the topics shelf.
    private var shelfMode: ViewMode = .focus
    @Published var selectedCategories: Set<String> = [] { didSet { applyFilters() } }
    @Published var selectedLengths: Set<LengthBucket> = [] { didSet { applyFilters() } }
    var galleryType: CategoryChip? { viewMode == .topics ? filteredType : nil }
    var galleryAnchor: String?
    @Published var galleryQuery = ""
    @Published var alphabetical = false

    func setViewMode(_ mode: ViewMode) {
        if mode == .topics { openGallery(); return }
        viewMode = mode
    }

    func cycleView() {
        switch viewMode {
        case .focus: setViewMode(.grid)
        case .grid: openGallery()
        case .topics: setViewMode(.focus)
        }
    }

    var availableSubjects: [String] {
        let names: Set<String>
        if selectedCategories.isEmpty {
            names = Set(subjectBooks.keys)
        } else {
            names = Set(allBooks.lazy.filter { self.selectedCategories.contains($0.category.id) }
                .map { self.topicsByHash[$0.sha256] ?? "Sin categoría" })
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var filteredType: CategoryChip {
        let types = selectedCategories.isEmpty ? [] : categoryChips.filter { isSelected($0) }
        if let only = types.first, only.ids == selectedCategories { return only }
        return CategoryChip(id: selectedCategories.sorted().joined(separator: ","),
                            name: selectedCategories.isEmpty ? "Todos" : "Tipos (\(types.count))",
                            count: books.count, ids: selectedCategories, isUser: false)
    }

    func openGallery() {
        query = ""
        galleryQuery = ""
        viewMode = .topics
    }

    func clearTypes() {
        selectedSubjects = []
        selectedCategories = []
        galleryAnchor = nil
        if viewMode == .topics { openGallery() }
    }

    func showTopics(_ names: Set<String>, in type: CategoryChip) {
        query = ""
        selectedCategories = type.ids
        selectedSubjects = names
        viewMode = shelfMode == .grid ? .grid : .focus
    }

    @Published var selectedSubjects: Set<String> = [] { didSet { applyFilters() } }
    private var topicsByHash: [String: String] = [:]

    func galleryGroups(for type: CategoryChip) -> [String: [Book]] {
        Dictionary(grouping: allBooks.filter { type.ids.isEmpty || type.ids.contains($0.category.id) }) {
            topicsByHash[$0.sha256] ?? "Sin categoría"
        }
    }

    private(set) var subjectBooks: [String: Set<String>] = [:]
    @Published var selectedTags: [String] = [] { didSet { applyFilters() } }
    @Published var sort: BookSort { didSet { defaults.set(sort.rawValue, forKey: "library.sort"); applyFilters() } }
    @Published var reverse: Bool { didSet { defaults.set(reverse, forKey: "library.reverse"); applyFilters() } }
    @Published var focusedId: String? { didSet { if let focusedId { defaults.set(focusedId, forKey: "library.focused") } } }
    @Published var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    /// The query without surrounding whitespace: what decides between results and the shelf («Seguir leyendo», Focus).
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    @Published private(set) var results: SearchResults?
    @Published private(set) var searching = false
    @Published var banner: Banner?
    @Published var importBatch: ImportBatch?
    @Published var ficha: FichaRequest?
    @Published var errorMessage: String?
    @Published var gridSelection: Set<String> = []
    /// Bumped whenever books change (views keyed on it refresh their caches).
    @Published private(set) var revision = 0

    // Private test-library configuration, scoped to this installation.
    #if DEBUG
    private let excludedIds: Set<String>
    #else
    private let excludedIds: Set<String> = []
    #endif

    private var lastDataVersion = -1
    private var pollTimer: Timer?
    private var searchWork: DispatchWorkItem?
    private var searchToken = 0
    private var bannerTimer: Timer?

    init(library: Library, defaults: UserDefaults = AppDefaults.store) throws {
        PerfLog.libraryOpening()
        self.library = library
        self.defaults = defaults
        #if DEBUG
        let file = library.location.root.appendingPathComponent("debug-exclusions.json")
        excludedIds = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: file))) ?? []
        #endif
        worker = try Library(location: library.location, clock: library.clock, maintenance: false)
        searchLibrary = try Library(location: library.location, clock: library.clock, maintenance: false)
        indexing = IndexingService(location: library.location, clock: library.clock)
        sort = BookSort(rawValue: defaults.string(forKey: "library.sort") ?? "") ?? .default
        reverse = defaults.bool(forKey: "library.reverse")
        focusedId = defaults.string(forKey: "library.focused")
        let saved = ViewMode(rawValue: defaults.string(forKey: "library.viewMode") ?? "") ?? .focus
        let mode: ViewMode = saved == .grid ? .grid : .focus
        shelfMode = mode
        viewMode = mode
        reload()
    }

    private var localSubjects: [String: String] {
        defaults.dictionary(forKey: "library.localSubjects") as? [String: String] ?? [:]
    }

    var topicNames: [String: String] {
        defaults.dictionary(forKey: "library.topicNames") as? [String: String] ?? [:]
    }

    func subject(for book: Book) -> String? { topicsByHash[book.sha256] }

    /// A manual assignment belongs to this document, independently of automatic naming aliases.
    func assignSubject(_ name: String?, to book: Book) {
        var subjects = localSubjects
        let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clean.isEmpty || TextKey.key(clean) == TextKey.key("Sin categoría") {
            subjects.removeValue(forKey: book.sha256)
        } else {
            subjects[book.sha256] = subjects.values.sorted().first { TextKey.key($0) == TextKey.key(clean) } ?? clean
        }
        defaults.set(subjects, forKey: "library.localSubjects")
        reload()
    }

    func applySubjects(_ subjects: [String: String], names: [String: String] = [:]) {
        let used = Set(subjects.values)
        let cleaned = names.filter { used.contains($0.key) }.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }
        let aliases = topicNames.merging(cleaned) { _, new in new }
        defaults.set(aliases, forKey: "library.topicNames")
        let subjects = subjects.mapValues { aliases[$0] ?? $0 }
        defaults.set(localSubjects.merging(subjects) { _, new in new }, forKey: "library.localSubjects")
        selectedSubjects = []
        reload()
    }

    // MARK: Loading

    /// Re-reads the books, categories, tags and «Seguir leyendo».
    func reload() {
        do {
            // A worker may commit during this read. Leave its version for the next poll.
            let version = try? library.dataVersion()
            let raw = try library.books()
            let hidden = excludedIds
            allBooks = raw.filter { !hidden.contains($0.id) }
            topicsByHash = localSubjects
            var index: [String: Set<String>] = [:]
            for book in allBooks {
                index[topicsByHash[book.sha256] ?? "Sin categoría", default: []].insert(book.id)
            }
            subjectBooks = index
            if !selectedSubjects.isSubset(of: subjectBooks.keys) { selectedSubjects.formIntersection(subjectBooks.keys) }
            categories = try library.categories()
            tagCounts = try library.tags()
            if !hidden.isEmpty {
                let counts = Dictionary(grouping: allBooks, by: { $0.category.id })
                categories = categories.map { CategoryCount(category: $0.category, books: counts[$0.category.id]?.count ?? 0) }
                let tags = Dictionary(grouping: allBooks.flatMap(\.tags), by: TagRules.key)
                tagCounts = tagCounts.map { TagCount(tag: $0.tag, books: tags[TagRules.key($0.tag.name)]?.count ?? 0) }
            }
            continueReading = Array(try library.continueReading(limit: 8 + hidden.count)
                .filter { !hidden.contains($0.id) }.prefix(8))
            lastDataVersion = version ?? lastDataVersion
            revision += 1
            applyFilters()
            if !query.isEmpty { scheduleSearch(delay: 0) }
        } catch {
            errorMessage = UserFacing.message(error)
        }
    }

    /// Starts watching for changes made by other connections (the CLI, the worker, the indexer).
    func startWatching() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollChanges() }
        }
        indexing.start()
    }

    func stopWatching() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // Coalesce both index workers via the existing one-second SQLite version poll.
    // Extend a monotonic deadline so a cancelled gesture cannot suspend refresh forever.
    private var resumePolling = ContinuousClock.now

    func noteFocusMotion(now: ContinuousClock.Instant = .now) {
        resumePolling = now + .milliseconds(450)
    }

    func pollChanges(now: ContinuousClock.Instant = .now) {
        guard now >= resumePolling else { return }
        guard let v = try? library.dataVersion(), v != lastDataVersion else { return }
        reload()
    }

    var filter: BookFilter {
        var result = BookFilter(categoryIds: selectedCategories, lengths: selectedLengths, tags: selectedTags)
        result.excludedIds = excludedIds
        if !selectedSubjects.isEmpty {
            for (name, ids) in subjectBooks where !selectedSubjects.contains(name) {
                result.excludedIds.formUnion(ids)
            }
        }
        return result
    }
    var hasFilters: Bool { !selectedSubjects.isEmpty || !selectedCategories.isEmpty || !selectedLengths.isEmpty || !selectedTags.isEmpty }

    private func applyFilters() {
        let f = filter
        books = sort.sorted(allBooks.filter(f.matches), reverse: reverse)
        if focusedId == nil || !books.contains(where: { $0.id == focusedId }) { focusedId = books.first?.id }
        gridSelection = gridSelection.filter { id in books.contains { $0.id == id } }
    }

    func book(_ id: String) -> Book? { allBooks.first { $0.id == id } ?? (try? library.book(id: id)) ?? nil }

    // MARK: Chips

    var guideCategoryIds: Set<String> {
        Set(categories.filter { $0.category.builtin.map(Category.guideSlugs.contains) ?? false }.map(\.category.id))
    }

    /// Category chips in order: categories with books, the two guide categories as one «Guías» chip.
    struct CategoryChip: Identifiable, Hashable {
        let id: String
        let name: String
        let count: Int
        let ids: Set<String>
        let isUser: Bool
    }

    // Keep legacy IDs on disk for round trips with older archives.
    var documentTypes: [CategoryCount] {
        categories.compactMap { row in
            guard let slug = row.category.builtin else { return row }
            guard ["libros", "papers", "guias-practicas"].contains(slug) else { return nil }
            var result = row
            if slug == "guias-practicas" { result.category.name = "Guías" }
            result.books = categories.filter { $0.category.typeID == row.category.id }.reduce(0) { $0 + $1.books }
            return result
        }
    }

    var categoryChips: [CategoryChip] {
        documentTypes.compactMap { row in
            let c = row.category
            guard row.books > 0 || c.builtin == nil else { return nil }
            let ids = Set(categories.filter { $0.category.typeID == c.id }.map(\.category.id))
            return CategoryChip(id: c.builtin == "guias-practicas" ? "guias" : c.id, name: c.name,
                                count: row.books, ids: ids, isUser: c.builtin == nil)
        }
    }

    func isSelected(_ chip: CategoryChip) -> Bool { !chip.ids.isEmpty && chip.ids.isSubset(of: selectedCategories) }

    func toggle(_ chip: CategoryChip) {
        if viewMode == .topics {
            selectedSubjects = []
            selectedCategories = chip.ids
            galleryQuery = ""
            galleryAnchor = nil
            return
        }
        if !selectedSubjects.isEmpty {
            selectedSubjects = []
            selectedCategories = isSelected(chip) ? [] : chip.ids
            return
        }
        if isSelected(chip) { selectedCategories.subtract(chip.ids) } else { selectedCategories.formUnion(chip.ids) }
    }

    func toggle(_ length: LengthBucket) {
        if selectedLengths.contains(length) { selectedLengths.remove(length) } else { selectedLengths.insert(length) }
    }

    func toggleTag(_ name: String) {
        let key = TagRules.key(name)
        if let i = selectedTags.firstIndex(where: { TagRules.key($0) == key }) { selectedTags.remove(at: i) } else { selectedTags.append(name) }
    }

    func isTagSelected(_ name: String) -> Bool { selectedTags.contains { TagRules.key($0) == TagRules.key(name) } }

    func clearFilters() {
        selectedSubjects = []
        selectedCategories = []
        selectedLengths = []
        selectedTags = []
    }

    // MARK: Focus

    var focusIndex: Int { books.firstIndex { $0.id == focusedId } ?? 0 }
    var focusedBook: Book? { books.first { $0.id == focusedId } ?? books.first }

    func focus(index: Int) {
        guard !books.isEmpty else { return }
        focusedId = books[min(max(index, 0), books.count - 1)].id
    }

    func focusNext() { focus(index: focusIndex + 1) }
    func focusPrevious() { focus(index: focusIndex - 1) }

    // MARK: Search

    private func scheduleSearch(delay: Double = 0.15) {
        searchWork?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            results = nil
            searching = false
            return
        }
        searchToken += 1
        let token = searchToken
        let f = filter
        searching = true
        let lib = searchLibrary
        let work = DispatchWorkItem { [weak self] in
            let r = try? Search.run(lib, query: q, filter: f, limit: 200)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, token == self.searchToken else { return }
                    self.results = r
                    self.searching = false
                }
            }
        }
        searchWork = work
        searchQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Re-runs the current search (after the filters change).
    func refreshSearch() { if !query.isEmpty { scheduleSearch(delay: 0) } }

    // MARK: Loading books (import)

    /// Loads files and folders (PDF, EPUB; `.lecturas` archives are imported).
    func load(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let archives = urls.filter { $0.pathExtension.lowercased() == "lecturas" }
        let others = urls.filter { $0.pathExtension.lowercased() != "lecturas" }
        if !archives.isEmpty { importArchives(archives) }
        guard !others.isEmpty else { return }
        if let b = importBatch, !b.finished { b.enqueue(others); return }
        let batch = ImportBatch(files: Importer.collect(others))
        importBatch = batch
        batch.run(library: worker, queue: workQueue) { [weak self] results in
            guard let self else { return }
            self.reload()
            self.indexing.poke()
            let added = results.compactMap { $0.status == .added ? $0.book?.id : nil }
            if !added.isEmpty { self.ficha = FichaRequest(bookIds: added, index: 0, afterImport: true) }
        }
    }

    /// «Guardar y siguiente»: the next book of the walk, or the end of the batch.
    func advanceWalk() {
        guard var req = ficha else { return }
        if req.index + 1 < req.bookIds.count {
            req.index += 1
            ficha = req
        } else {
            dismissImport()
        }
    }

    func dismissImport() {
        importBatch = nil
        if ficha?.afterImport == true { ficha = nil }
    }

    #if DEBUG
    /// Quarantine only verified, backed-up files with no current owner.
    nonisolated static func recoverStaged(_ manifest: [String: [String: String]], in library: Library) throws -> Int {
        let fm = FileManager.default
        let books = try library.books()
        guard try library.pendingDeletions().isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let names = Set(books.map { TextKey.fileNameKey($0.fileName) })
        let covers = Set(books.map { TextKey.fileNameKey($0.id + ".jpg") })
        let root = library.location.root.appendingPathComponent("Recovered/\(UUID())")
        var moves: [(URL, URL)] = []
        for (folder, items) in manifest {
            guard folder == "books" || folder == "covers" else { throw CocoaError(.fileReadInvalidFileName) }
            let owners = folder == "books" ? names : covers
            let dir = folder == "books" ? library.location.booksURL : library.location.coversURL
            let target = root.appendingPathComponent(folder)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for (name, expected) in items {
                guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
                      !owners.contains(TextKey.fileNameKey(name)) else { throw CocoaError(.fileReadInvalidFileName) }
                let url = dir.appendingPathComponent(name)
                guard try Hashing.sha256(fileAt: url) == expected else { throw CocoaError(.fileReadCorruptFile) }
                moves.append((url, target.appendingPathComponent(name)))
            }
        }
        for (source, destination) in moves { try fm.moveItem(at: source, to: destination) }
        return moves.count
    }

    nonisolated static func removeStaged(_ expected: [String: String], in library: Library) throws -> Int {
        for (id, hash) in expected {
            guard try library.requireBook(id).sha256 == hash else { throw CocoaError(.fileReadCorruptFile) }
        }
        try library.markDeleted(Array(expected.keys))
        return expected.count
    }

    /// Apply explicit guide corrections by content hash. Never override a manual
    /// reclassification or match a different edition with the same title.
    nonisolated static func correctStagedGuides(_ hashes: [String], in library: Library) throws -> Int {
        var changed = 0
        for hash in Set(hashes) {
            guard let book = try library.book(sha256: hash),
                  let slug = book.category.builtin, Category.guideSlugs.contains(slug) else { continue }
            _ = try library.edit(book.id, BookEdit(category: "libros"))
            changed += 1
        }
        return changed
    }
    #endif

    #if DEBUG && os(iOS)
    /// Import a private, developer-staged batch without replacing a live database.
    func importStagedArchives(_ folder: String, finished: @escaping @MainActor @Sendable () -> Void) {
        let root = URL.cachesDirectory.appendingPathComponent(folder, isDirectory: true)
        let lib = worker
        workQueue.async { [weak self] in
            var added = 0, skipped = 0, errors = 0, corrected = 0
            let fm = FileManager.default
            func report(_ state: String) {
                let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
                let status = "\(state) added=\(added) existing=\(skipped) errors=\(errors) corrected=\(corrected) free=\(free)"
                try? status.write(to: root.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8)
            }
            do {
                let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                if let hash = ProcessInfo.processInfo.environment["LECTURAS_RETRY_INDEX"],
                   let book = try lib.book(sha256: hash), book.textState == .failed {
                    let log = lib.location.root.appendingPathComponent("retry-index.txt")
                    func record(_ message: String) {
                        try? message.write(to: log, atomically: true, encoding: .utf8)
                    }
                    record("Starting")
                    if let expected = ProcessInfo.processInfo.environment["LECTURAS_REPAIRED_HASH"] {
                        do {
                            try lib.installRepairedPDF(book, from: root.appendingPathComponent("repaired.pdf"), expected: expected)
                            record("Repaired")
                        } catch {
                            record("Repair rejected: \(error)")
                            throw error
                        }
                    }
                    let indexer = Indexer(library: lib, owner: "app:\(UUID())", recognizeScans: true)
                    try indexer.requeue(book.id)
                    if try indexer.claim(book.id) {
                        try indexer.index(book.id, progress: { done, total in record("\(done)/\(total)") })
                    }
                    let current = try lib.requireBook(book.id)
                    record("\(current.textState.rawValue) \(current.textUnitsDone) \(current.textError ?? "")")
                }
                if ProcessInfo.processInfo.environment["LECTURAS_RECOVER_CACHE"] == folder {
                    let reportURL = lib.location.root.appendingPathComponent("recovery-report.txt")
                    do {
                        let data = try Data(contentsOf: root.appendingPathComponent("verified.json"))
                        let manifest = try JSONDecoder().decode([String: [String: String]].self, from: data)
                        corrected = try LibraryModel.recoverStaged(manifest, in: lib)
                        let problems = try lib.check()
                        let result = "recovered=\(corrected) active=\(try lib.books().count) problems=\(problems.map(\.kind))"
                        try result.write(to: reportURL, atomically: true, encoding: .utf8)
                    } catch {
                        try? String(describing: error).write(to: reportURL, atomically: true, encoding: .utf8)
                        throw error
                    }
                }
                let removal = root.appendingPathComponent("remove.json")
                if ProcessInfo.processInfo.environment["LECTURAS_REMOVE_CACHE"] == folder,
                   fm.fileExists(atPath: removal.path) {
                    let expected = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: removal))
                    corrected = try LibraryModel.removeStaged(expected, in: lib)
                    try fm.removeItem(at: removal)
                }
                // Only replace the exact image included in a staged paper or guide. Keep manual covers.
                let covers = root.appendingPathComponent("default-covers.json")
                if fm.fileExists(atPath: covers.path) {
                    let records = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: covers))
                    for (hash, original) in records {
                        guard let book = try lib.book(sha256: hash), book.category.builtin.map({ Category.guideSlugs.contains($0) || ["papers", "apuntes", "ejercicios"].contains($0) }) == true,
                              book.cover.mode == .book, book.cover.color == nil, book.cover.showAuthor,
                              (try? Hashing.sha256(fileAt: lib.location.coverURL(bookId: book.id))) == original else { continue }
                        try lib.setCover(book.id, CoverChange(generated: true))
                        corrected += 1
                    }
                    try fm.removeItem(at: covers)
                }
                let corrections = root.appendingPathComponent("guides-to-books.json")
                if fm.fileExists(atPath: corrections.path) {
                    let hashes = try JSONDecoder().decode([String].self, from: Data(contentsOf: corrections))
                    corrected = try LibraryModel.correctStagedGuides(hashes, in: lib)
                    try fm.removeItem(at: corrections)
                }
                for url in files where url.pathExtension == "lecturas" {
                    autoreleasepool {
                        do {
                            do {
                                _ = try LecturasArchive.importArchive(lib, from: url)
                                added += 1
                            } catch let e as LibretaError where e.code == .conflict {
                                skipped += 1
                            }
                            try fm.removeItem(at: url)
                        } catch { errors += 1 }
                    }
                    report("running")
                }
            } catch { errors += 1 }
            report("done")
            let summary = "Importados: \(added) · Existentes: \(skipped) · Errores: \(errors)"
            DispatchQueue.main.async { [weak self] in
                self?.reload()
                self?.indexing.poke()
                self?.show(Banner(text: summary))
                finished()
            }
        }
    }
    #endif

    /// `.lecturas` archives: imported (a conflict asks to merge).
    func importArchives(_ urls: [URL], merge: Bool = false) {
        let lib = worker
        workQueue.async { [weak self] in
            var messages: [String] = []
            var conflicts: [URL] = []
            for url in urls {
                do {
                    let r = try LecturasArchive.importArchive(lib, from: url, merge: merge)
                    messages.append(r.outcome == .merged ? "Anotaciones sumadas a «\(r.book.title)»" : "Importado «\(r.book.title)»")
                } catch let e as LibretaError where e.code == .conflict {
                    conflicts.append(url)
                } catch {
                    messages.append("No se pudo importar \(url.lastPathComponent): \(UserFacing.message(error))")
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reload()
                    self.indexing.poke()
                    if !messages.isEmpty { self.show(Banner(text: messages.joined(separator: " · "), seconds: 6)) }
                    if !conflicts.isEmpty { self.pendingMerge = conflicts }
                }
            }
        }
    }

    /// Archives whose book is already in the library: the app asks «Ya tenés este libro. ¿Sumar sus anotaciones y notas?».
    @Published var pendingMerge: [URL] = []

    // MARK: Editing

    @discardableResult
    func edit(_ id: String, _ change: BookEdit) throws -> BookEditResult {
        let r = try library.edit(id, change)
        reload()
        return r
    }

    func setCover(_ id: String, _ change: CoverChange) throws {
        try library.setCover(id, change)
        reload()
    }

    func setCover(_ id: String, image url: URL) throws {
        try library.setCover(id, image: url)
        reload()
    }

    func setCover(_ id: String, fromPage page: Int) throws {
        try library.setCover(id, fromPage: page)
        reload()
    }

    func applyToBooks(_ ids: [String], category: String?, addTags: [String], removeTags: [String] = []) throws {
        try library.apply(bookIds: ids, category: category, addTags: addTags, removeTags: removeTags)
        reload()
    }

    func createCategory(_ name: String) throws -> LecturasCore.Category {
        let c = try library.createCategory(name)
        reload()
        return c
    }

    func renameCategory(_ id: String, to name: String) throws {
        try library.renameCategory(id, to: name)
        reload()
    }

    func deleteCategory(_ id: String) throws {
        try library.deleteCategory(id)
        selectedCategories.remove(id)
        reload()
    }

    func renameTag(_ name: String, to new: String, merge: Bool) throws {
        try library.renameTag(name, to: new, merge: merge)
        reload()
    }

    func deleteTag(_ name: String) throws {
        try library.deleteTag(name)
        selectedTags.removeAll { TagRules.key($0) == TagRules.key(name) }
        reload()
    }

    func deleteUnusedTags() throws -> Int {
        let n = try library.deleteUnusedTags()
        reload()
        return n
    }

    // MARK: Deleting (D16)

    func delete(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        do {
            try library.markDeleted(ids)
        } catch {
            errorMessage = UserFacing.message(error)
            return
        }
        gridSelection.subtract(ids)
        if ficha.map({ ids.contains($0.bookIds[$0.index]) }) == true { ficha = nil }
        reload()
        let text = ids.count == 1 ? "Libro eliminado" : "\(ids.count) libros eliminados"
        show(Banner(text: text, actionTitle: "Deshacer", action: { [weak self] in
            guard let self else { return }
            try? self.library.restore(ids)
            self.reload()
        }, onDismiss: { [weak self] in self?.purgeDeleted() }))
    }

    /// Removes books pending deletion for good (banner closed, app in the background, launch).
    func purgeDeleted() {
        let lib = worker
        workQueue.async {
            try? lib.purgeDeleted()
            _ = try? NotesNotebook.purgeDeleted(lib)
        }
    }

    // MARK: Banner

    func show(_ b: Banner) {
        if let old = banner { old.onDismiss?() }
        bannerTimer?.invalidate()
        banner = b
        let id = b.id
        bannerTimer = Timer.scheduledTimer(withTimeInterval: b.seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.banner?.id == id else { return }
                self.banner?.onDismiss?()
                withAnimation(.easeOut(duration: 0.2)) { self.banner = nil }
            }
        }
    }

    func performBannerAction() {
        guard let b = banner else { return }
        bannerTimer?.invalidate()
        b.action?()
        withAnimation(.easeOut(duration: 0.2)) { banner = nil }
    }

    func dismissBanner() {
        guard let b = banner else { return }
        bannerTimer?.invalidate()
        b.onDismiss?()
        withAnimation(.easeOut(duration: 0.2)) { banner = nil }
    }

    // MARK: Export

    /// Writes a `.lecturas` of a book to `url` (worker queue).
    func exportArchive(_ id: String, to url: URL) async throws {
        let lib = worker
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            workQueue.async {
                do { _ = try LecturasArchive.export(lib, bookId: id, to: url); c.resume() } catch { c.resume(throwing: error) }
            }
        }
    }

    /// Runs `body` with the worker connection on the worker queue.
    func onWorker<T>(_ body: @escaping (Library) throws -> T) async throws -> T {
        let lib = worker
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            workQueue.async {
                do { c.resume(returning: try body(lib)) } catch { c.resume(throwing: error) }
            }
        }
    }

    /// Counts shown in the ficha: «6 hojas · 12 resaltados · 3 notas adhesivas · 4 marcadores».
    func annotationCounts(_ id: String) -> String {
        let sheets = (try? library.sheets(bookId: id).count) ?? 0
        let highlights = (try? library.highlights(bookId: id).count) ?? 0
        let stickies = (try? library.stickyNotes(bookId: id).count) ?? 0
        let marks = (try? library.bookmarks(bookId: id).count) ?? 0
        func n(_ v: Int, _ one: String, _ many: String) -> String { "\(v) \(v == 1 ? one : many)" }
        return [n(sheets, "hoja", "hojas"), n(highlights, "resaltado", "resaltados"), n(stickies, "nota adhesiva", "notas adhesivas"),
                n(marks, "marcador", "marcadores")].joined(separator: " · ")
    }
}

/// Spanish text for errors shown to the user.
enum UserFacing {
    static func message(_ error: Error) -> String {
        if let e = error as? LibretaError {
            if let h = e.hint, !h.isEmpty { return "\(e.message). \(h)" }
            return e.message
        }
        return error.localizedDescription
    }
}

extension LecturasCore.Category {
    static func typeID(_ id: String) -> String {
        guard let slug = builtins.first(where: { $0.id == id })?.slug else { return id }
        if ["novelas", "libros-de-texto"].contains(slug) { return defaultId }
        if ["apuntes", "ejercicios", "guias-teoricas"].contains(slug) {
            return builtins.first { $0.slug == "guias-practicas" }?.id ?? id
        }
        return id
    }
    var typeID: String { Self.typeID(id) }
    var typeLabel: String {
        if typeID == Self.defaultId { return "Libro" }
        if Self.builtins.contains(where: { $0.id == typeID && $0.slug == "guias-practicas" }) { return "Guía" }
        return singularName
    }
}

/// Serial access through a separate connection keeps OCR and scoring off the UI thread.
actor SubjectScanner {
    private var samples: [String: String] = [:]

    private var titles: [String: String] = [:]
    private let semantic = SemanticService()

    func semanticAnalysis(count: Int, pool: TopicPool) async throws -> LibraryTopics.Analysis {
        let profile: String
        switch Category.builtins.first(where: { $0.id == pool.type })?.slug {
        case "papers": profile = "papers"
        case "guias-practicas": profile = "guides"
        default: profile = pool.type == Category.defaultId ? "books" : "general"
        }
        return try await semantic.analyze(count, ids: pool.ids, profile: profile)
    }

    func prepareSemantic() async throws {
        try await semantic.prepare(titles, samples: samples)
    }

    private var prepared: LibraryTopics.Corpus?
    private func corpus() -> LibraryTopics.Corpus {
        if let prepared { return prepared }
        let value = LibraryTopics.prepare(samples)
        prepared = value
        return value
    }

    func limits() -> (recommended: Int, maximum: Int) {
        (corpus().recommended, corpus().maximum)
    }

    func analysis(count: Int? = nil) -> LibraryTopics.Analysis {
        LibraryTopics.analyze(corpus(), count: count)
    }
    func topics() -> [String: String] { analysis().assignments }

    private let library: Library
    private let indexer: Indexer

    init(source: Library) throws {
        let connection = try Library(location: source.location, clock: source.clock, maintenance: false)
        library = connection
        indexer = Indexer(library: connection, owner: "app:\(UUID())", recognizeScans: true)
    }

    func scan(_ id: String, offline: Bool = true) async throws -> String? {
        try Task.checkCancellation()
        let book = try library.requireBook(id)
        if book.textState == .failed || book.textState == .none {
            try indexer.requeue(id)
        }
        if book.textState != .done {
            if try indexer.claim(id) {
                try indexer.index(id, isCancelled: { Task.isCancelled })
            } else {
                for _ in 0..<20 {
                    if try library.requireBook(id).textState != .indexing { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
        try Task.checkCancellation()
        let current = try library.requireBook(id)
        titles[current.sha256] = current.title
        if current.textState == .none { return nil }
        guard current.textState == .done else { throw CocoaError(.fileReadUnknown) }
        let text = try library.topicSample(current)
        prepared = nil
        samples[current.sha256] = text
        return offline ? OfflineOrganization.reviewSubject(title: current.title, text: text) : nil
    }
}
