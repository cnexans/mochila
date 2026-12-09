import Foundation
import LienzoCore

/// Agent authorship of the content of imported `.lienzo` archives.
///
/// `Writer.importArchive` records the import as one batch of the importing actor (the user) and
/// stamps every entity with that actor, but the archive still says who last changed each card
/// (`updatedBy`). On iPad and Android (no CLI/MCP in stage 1) that is how agent work arrives, so the
/// app keeps showing it: purple highlight + "Claude" badge on those cards, the agent toast (with
/// "Deshacer todo" = undo the import batch) and an "importado de Claude" mark on the batch in
/// Actividad. The batch → agent map is kept per library in `UserDefaults` (app-side metadata; the
/// library format is unchanged).
///
/// Who wrote each imported entity is also kept (`ImportProvenance.Ledger`, a sidecar file of the
/// library), so exports restore `updatedBy` for agent-authored entities that nobody changed since the
/// import: an agent's cards stay agent-authored when they travel Mac → iPad → Mac (CA16), as on
/// Android (`Provenance.kt`).
struct ImportProvenance: Equatable {
    /// The agent that authored most of the agent-authored entities of the archive.
    var actor: String
    /// Archive ids of the agent-authored cards and connections.
    var itemIds: [String]
    var connectionIds: [String]
    /// Archive ids of boards whose last change was an agent's.
    var boardIds: [String]

    /// Nil when nothing in the archive was last changed by an agent.
    static func scan(_ archive: LienzoArchive) -> ImportProvenance? {
        let items = archive.items.filter { !$0.deleted && Actor.isAgent($0.updatedBy) }
        let connections = archive.connections.filter { !$0.deleted && Actor.isAgent($0.updatedBy) }
        let boards = archive.boards.filter { !$0.deleted && Actor.isAgent($0.updatedBy) }
        let actors = items.map(\.updatedBy) + connections.map(\.updatedBy) + boards.map(\.updatedBy)
        guard !actors.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for actor in actors { counts[actor, default: 0] += 1 }
        let actor = counts.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }!.key
        return ImportProvenance(actor: actor, itemIds: items.map(\.id), connectionIds: connections.map(\.id),
                                boardIds: boards.map(\.id))
    }

    // MARK: - Persistence (batch id → agent actor)

    /// Most recent imports remembered per library.
    static let limit = 200

    static func defaultsKey(for store: LienzoStore) -> String {
        "lienzo.importProvenance." + store.location.path
    }

    /// One remembered import: the agent and when it was recorded (pruning order: batch ids are random,
    /// so they say nothing about age).
    struct Entry: Equatable {
        var actor: String
        var recordedAt: Double
    }

    /// The stored map. Values are `{"actor", "at"}` dictionaries; plain strings (the actor alone, written
    /// by earlier versions) count as the oldest entries.
    static func entries(store: LienzoStore, defaults: UserDefaults = .standard) -> [String: Entry] {
        var result: [String: Entry] = [:]
        for (batchId, value) in defaults.dictionary(forKey: defaultsKey(for: store)) ?? [:] {
            if let actor = value as? String {
                result[batchId] = Entry(actor: actor, recordedAt: 0)
            } else if let object = value as? [String: Any], let actor = object["actor"] as? String {
                result[batchId] = Entry(actor: actor, recordedAt: (object["at"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        return result
    }

    static func agent(forBatch batchId: String, store: LienzoStore, defaults: UserDefaults = .standard) -> String? {
        entries(store: store, defaults: defaults)[batchId]?.actor
    }

    /// Remembers `batchId` → `actor`. Beyond `limit` entries the oldest recordings are dropped (never the
    /// one just recorded).
    static func record(batchId: String, actor: String, store: LienzoStore, defaults: UserDefaults = .standard,
                       now: Date = Date()) {
        var map = entries(store: store, defaults: defaults)
        let at = max(now.timeIntervalSince1970, (map.values.map(\.recordedAt).max() ?? 0) + 0.001)
        map[batchId] = Entry(actor: actor, recordedAt: at)
        if map.count > limit {
            let oldest = map.filter { $0.key != batchId }
                .sorted { $0.value.recordedAt == $1.value.recordedAt ? $0.key < $1.key : $0.value.recordedAt < $1.value.recordedAt }
                .prefix(map.count - limit)
            for (old, _) in oldest { map[old] = nil }
        }
        let stored = map.mapValues { ["actor": $0.actor, "at": $0.recordedAt] as [String: Any] }
        defaults.set(stored, forKey: defaultsKey(for: store))
    }
}

// MARK: - Per-entity authorship (export restores `updatedBy`)

extension ImportProvenance {
    /// Agent authorship of imported entities, by library id: `{actor, version, batchId}` per board,
    /// card and connection whose archive `updatedBy` was an agent. A mark holds while the entity's
    /// version is the one written by the import: any later change (edit, move, delete, undo) bumps
    /// the version and the entity becomes the user's.
    ///
    /// Stored as `app-provenance.json` in the library directory (next to `lienzo.sqlite`; the shared
    /// schema is untouched), so it moves with the library and is never mixed up between libraries.
    struct Ledger: Codable, Equatable, Sendable {
        struct Mark: Codable, Equatable, Sendable {
            var actor: String
            /// Version of the entity right after the import.
            var version: Int
            /// The import batch.
            var batchId: String
        }

        var boards: [String: Mark] = [:]
        var items: [String: Mark] = [:]
        var connections: [String: Mark] = [:]

        static let fileName = "app-provenance.json"

        var isEmpty: Bool { boards.isEmpty && items.isEmpty && connections.isEmpty }

        static func fileURL(for store: LienzoStore) -> URL {
            store.location.root.appendingPathComponent(fileName)
        }

        /// The library's ledger (empty when missing or unreadable).
        static func load(store: LienzoStore) -> Ledger {
            guard let data = try? Data(contentsOf: fileURL(for: store)),
                  let ledger = try? JSONDecoder().decode(Ledger.self, from: data) else { return Ledger() }
            return ledger
        }

        func save(store: LienzoStore) throws {
            let url = Self.fileURL(for: store)
            if isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(self).write(to: url, options: .atomic)
        }

        /// Records the agent-authored entities of an imported archive (`result.idMap` maps archive ids
        /// to library ids) at their current versions, and drops marks that no longer hold.
        mutating func record(_ archive: LienzoArchive, result: ArchiveImportResult, batchId: String,
                             store: LienzoStore) throws {
            for board in archive.boards where !board.deleted && Actor.isAgent(board.updatedBy) {
                guard let id = result.idMap[board.id], let current = try store.board(id) else { continue }
                boards[id] = Mark(actor: board.updatedBy, version: current.version, batchId: batchId)
            }
            for item in archive.items where !item.deleted && Actor.isAgent(item.updatedBy) {
                guard let id = result.idMap[item.id], let current = try store.item(id) else { continue }
                items[id] = Mark(actor: item.updatedBy, version: current.version, batchId: batchId)
            }
            for connection in archive.connections where !connection.deleted && Actor.isAgent(connection.updatedBy) {
                guard let id = result.idMap[connection.id], let current = try store.connection(id) else { continue }
                connections[id] = Mark(actor: connection.updatedBy, version: current.version, batchId: batchId)
            }
            try prune(store: store)
        }

        /// Drops marks of entities that are gone or changed since the import (keeps the file small).
        mutating func prune(store: LienzoStore) throws {
            boards = try boards.filter { id, mark in try store.board(id)?.version == mark.version }
            items = try items.filter { id, mark in try store.item(id)?.version == mark.version }
            connections = try connections.filter { id, mark in try store.connection(id)?.version == mark.version }
        }

        /// `archive` (exported from this library) with `updatedBy` set back to the agent for every
        /// entity still exactly as imported.
        func restoringAuthorship(_ archive: LienzoArchive) -> LienzoArchive {
            guard !isEmpty else { return archive }
            var result = archive
            func restore<T>(_ entities: inout [T], _ marks: [String: Mark], id: KeyPath<T, String>,
                            version: KeyPath<T, Int>, updatedBy: WritableKeyPath<T, String>) {
                for index in entities.indices {
                    if let mark = marks[entities[index][keyPath: id]], mark.version == entities[index][keyPath: version] {
                        entities[index][keyPath: updatedBy] = mark.actor
                    }
                }
            }
            restore(&result.boards, boards, id: \.id, version: \.version, updatedBy: \.updatedBy)
            restore(&result.items, items, id: \.id, version: \.version, updatedBy: \.updatedBy)
            restore(&result.connections, connections, id: \.id, version: \.version, updatedBy: \.updatedBy)
            return result
        }
    }

    /// Records the agent-authored entities of imported archives in the library's ledger.
    static func recordAuthorship(_ imports: [(archive: LienzoArchive, result: ArchiveImportResult)], batchId: String,
                                 store: LienzoStore) throws {
        var ledger = Ledger.load(store: store)
        let before = ledger
        for (archive, result) in imports {
            try ledger.record(archive, result: result, batchId: batchId, store: store)
        }
        if ledger != before { try ledger.save(store: store) }
    }

    /// Export bytes of a board with imported agent authorship restored (`.json` / `.lienzo`; Markdown
    /// carries no authorship). Same encoding as `LienzoStore.export`.
    static func export(boardId: String, format: ExportFormat, withChildren: Bool, store: LienzoStore) throws -> Data {
        switch format {
        case .md:
            return try store.export(boardId: boardId, format: .md, withChildren: withChildren)
        case .json:
            return try exportArchive(boardId: boardId, withChildren: withChildren, includeAssetData: false, store: store)
                .encoded(pretty: true)
        case .lienzo:
            return try exportArchive(boardId: boardId, withChildren: withChildren, includeAssetData: true, store: store)
                .encoded()
        }
    }

    /// `store.exportArchive` with imported agent authorship restored.
    static func exportArchive(boardId: String, withChildren: Bool, includeAssetData: Bool,
                              store: LienzoStore) throws -> LienzoArchive {
        let archive = try store.exportArchive(boardId: boardId, withChildren: withChildren, includeAssetData: includeAssetData)
        return Ledger.load(store: store).restoringAuthorship(archive)
    }
}

extension AppModel {
    /// After an import batch: highlights the agent-authored cards, shows the agent toast and
    /// remembers the batch's provenance for Actividad and the authorship of each imported entity
    /// (restored on export).
    func noteImportedArchives(_ imports: [(archive: LienzoArchive, result: ArchiveImportResult)], batchId: String?) {
        guard let batchId else { return }
        do {
            try ImportProvenance.recordAuthorship(imports, batchId: batchId, store: store)
        } catch {
            // The import itself succeeded; only the authorship of a later export is affected.
            show("No se pudo guardar la autoría de las tarjetas importadas", style: .error)
        }
        var toast: AgentToastState?
        var itemIds: [String] = []
        for (archive, result) in imports {
            guard let provenance = ImportProvenance.scan(archive) else { continue }
            let ids = provenance.itemIds.compactMap { result.idMap[$0] }
            itemIds += ids
            if toast == nil {
                toast = AgentToastState(actor: provenance.actor)
                toast?.batchIds = [batchId]
                ImportProvenance.record(batchId: batchId, actor: provenance.actor, store: store)
            }
            toast?.boardIds.insert(result.rootBoardId)
            toast?.touchedItemIds += ids
            toast?.createdCards += ids.count
            toast?.createdConnections += provenance.connectionIds.count
            library.markAgentEdits(ids, actor: provenance.actor, imported: true)
        }
        guard let toast, !itemIds.isEmpty || toast.createdConnections > 0 else { return }
        agentToast = toast
        scheduleAgentToastDismissalAfterImport()
    }
}
