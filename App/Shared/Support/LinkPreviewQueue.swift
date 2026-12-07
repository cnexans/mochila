import Foundation

/// Link previews that were started but may not have been written: the app quit while the page loaded, or
/// the iPad's Share Extension closed before the preview arrived. Kept in `UserDefaults` (on the iPad the
/// app group's, shared by the app and its extension), so the app completes them the next time it starts
/// or becomes active (`AppModel.resumePendingLinkPreviews`), still in the batch that created the card.
///
/// Entries are per library (its path), removed once the preview was written (or found unnecessary) and
/// forgotten after `maxAge`. `UserDefaults` is thread-safe, hence `@unchecked Sendable`.
struct LinkPreviewQueue: @unchecked Sendable {
    struct Entry: Codable, Hashable {
        /// `LibraryLocation.path` of the library holding the card.
        var library: String
        var itemId: String
        /// Batch that created the card (the preview joins it: one undo step). Nil = its own batch.
        var batchId: String?
        var addedAt: Date
    }

    static let defaultsKey = "pendingLinkPreviews"
    /// A preview still missing after a day is not retried any more ("Actualizar vista previa" still works).
    static let maxAge: TimeInterval = 24 * 60 * 60
    static let maxEntries = 200

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Entries of `library` that have not expired, oldest first.
    func entries(library: String, now: Date = Date()) -> [Entry] {
        load().filter { $0.library == library && now.timeIntervalSince($0.addedAt) < Self.maxAge }
    }

    func add(_ itemIds: [String], batchId: String?, library: String, now: Date = Date()) {
        guard !itemIds.isEmpty else { return }
        let ids = Set(itemIds)
        var all = load().filter { !($0.library == library && ids.contains($0.itemId)) && now.timeIntervalSince($0.addedAt) < Self.maxAge }
        all += itemIds.map { Entry(library: library, itemId: $0, batchId: batchId, addedAt: now) }
        save(Array(all.suffix(Self.maxEntries)))
    }

    func remove(_ itemIds: [String], library: String) {
        let ids = Set(itemIds)
        let all = load()
        let kept = all.filter { !($0.library == library && ids.contains($0.itemId)) }
        if kept.count != all.count { save(kept) }
    }

    private func load() -> [Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private func save(_ entries: [Entry]) {
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
