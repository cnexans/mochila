import Foundation
import LienzoCore
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Recent change made by an agent to a card (purple highlight for `AgentEdit.highlightDuration`).
struct AgentEdit: Hashable {
    var actor: String
    var at: Date
    /// The card arrived in an imported `.lienzo` archive (badge "Claude · importado (.lienzo)").
    var imported = false

    /// How long a card stays highlighted after an agent changed it.
    static let highlightDuration: TimeInterval = 10

    /// "Claude" for `agent:claude-code`, the actor name otherwise.
    var displayName: String {
        let name = Actor.displayName(actor)
        return name.lowercased().hasPrefix("claude") ? "Claude" : name
    }

    /// Badge above the card: "Claude · hace N s", or "Claude · importado (.lienzo)" for imported cards.
    static func badgeText(for edit: AgentEdit, now: Date) -> String {
        if edit.imported { return "\(edit.displayName) · importado (.lienzo)" }
        let seconds = max(0, Int(now.timeIntervalSince(edit.at)))
        return "\(edit.displayName) · hace \(seconds) s"
    }
}

/// Observable wrapper around one open `LienzoStore`.
///
/// - Owns the store and exposes the board list for the sidebar.
/// - Performs user writes (actor `user`), one LienzoCore batch per gesture, and keeps the local
///   undo/redo history of those batches.
/// - Live reload: a `ChangeObserver` wakes up on the in-process notification, on the
///   `dev.lienzo.changed` distributed notification posted by the CLI/MCP server, and on its own
///   polling timer (fallback). While the app is active an extra 2 s timer also compares
///   `PRAGMA data_version` (catches batch status changes that add no change rows). Changes made by
///   this app's own batches are filtered out; the rest are forwarded to `onExternalChange`.
@Observable
@MainActor
final class LibraryModel {
    let store: LienzoStore

    /// Boards in tree order (parents first, siblings by title).
    private(set) var boardList: [BoardListEntry] = []
    private(set) var boardsById: [String: BoardListEntry] = [:]
    /// Folders in tree order (docs/SPEC.md «Folders»); they only organize the sidebar.
    private(set) var folderList: [FolderListEntry] = []
    private(set) var foldersById: [String: FolderListEntry] = [:]
    private(set) var undoStack = UserUndoStack()
    /// Cards recently changed by agents, keyed by item id.
    private(set) var agentEdits: [String: AgentEdit] = [:]
    /// Bumped on every external change or `data_version` change (activity panels can observe it).
    private(set) var externalRevision = 0
    /// Bumped on every write (own or external) and batch status change: panels that show library
    /// data (activity, board info, board map) reload when it changes.
    private(set) var revision = 0
    /// Agent batches of the whole library waiting for Aceptar / Descartar (badge on the Actividad button).
    private(set) var pendingBatchCount = 0
    /// Last agent write seen ("Claude conectado").
    private(set) var agentPresence: AgentPresence?

    /// Called on the main thread with the boards affected by changes made outside this app's own
    /// batches (CLI, MCP, other windows), plus the changes themselves.
    @ObservationIgnored var onExternalChange: ((Set<String>, [Change]) -> Void)?
    /// Called when the application becomes active again (pending link previews are resumed then).
    @ObservationIgnored var onBecameActive: (() -> Void)?

    @ObservationIgnored private var observer: ChangeObserver?
    @ObservationIgnored private var ownBatchIds: [String] = []
    @ObservationIgnored private var ownBatchSet: Set<String> = []
    @ObservationIgnored private var lastDataVersion: Int?
    @ObservationIgnored private var activeTimer: Timer?
    @ObservationIgnored private var agentPurgeTimer: Timer?
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    /// Interval of the fallback checks (ChangeObserver polling and the active-app data_version check).
    static let fallbackPollInterval: TimeInterval = 2

    init(store: LienzoStore) {
        self.store = store
    }

    /// Opens the library at `$LIENZO_HOME` (environment or `-LIENZO_HOME <dir>` launch argument),
    /// else `~/Library/Application Support/Lienzo/`.
    static func openStore() throws -> LienzoStore {
        let argument = UserDefaults.standard.string(forKey: "LIENZO_HOME")
        let location = LibraryLocation.resolve(home: argument)
        return try LienzoStore(location: location)
    }

    var libraryPath: String { store.location.path }

    // MARK: - Lifecycle

    func start() {
        refreshBoardList()
        lastDataVersion = try? store.dataVersion()
        if let batch = try? store.lastAgentBatch(within: AgentPresence.window) {
            agentPresence = AgentPresence(actor: batch.actor, at: batch.createdAt)
        }
        let observer = ChangeObserver(store: store, since: nil, boardId: nil,
                                      pollInterval: Self.fallbackPollInterval, queue: .main) { [weak self] changes in
            MainActor.assumeIsolated { self?.handle(changes) }
        }
        observer.start()
        self.observer = observer

        let center = NotificationCenter.default
        #if os(macOS)
        let didBecomeActive = NSApplication.didBecomeActiveNotification
        let didResignActive = NSApplication.didResignActiveNotification
        let isActive = NSApp?.isActive ?? false
        #else
        // iPad: the Share Extension writes to the same library while the app is in the background.
        let didBecomeActive = UIApplication.didBecomeActiveNotification
        let didResignActive = UIApplication.willResignActiveNotification
        let isActive = Self.isApplicationActive
        #endif
        appObservers.append(center.addObserver(forName: didBecomeActive, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationDidBecomeActive() }
        })
        appObservers.append(center.addObserver(forName: didResignActive, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopActiveTimer() }
        })
        if isActive { startActiveTimer() }
    }

    func stop() {
        observer?.stop()
        observer = nil
        stopActiveTimer()
        agentPurgeTimer?.invalidate()
        agentPurgeTimer = nil
        for o in appObservers { NotificationCenter.default.removeObserver(o) }
        appObservers.removeAll()
    }

    #if os(iOS)
    /// Logic tests run without an application object (`UIApplication.shared` would trap there).
    private static var isApplicationActive: Bool {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return false }
        return UIApplication.shared.applicationState == .active
    }
    #endif

    private func applicationDidBecomeActive() {
        checkForExternalChanges()
        startActiveTimer()
        onBecameActive?()
    }

    private func startActiveTimer() {
        guard activeTimer == nil else { return }
        let timer = Timer(timeInterval: Self.fallbackPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForExternalChanges() }
        }
        RunLoop.main.add(timer, forMode: .common)
        activeTimer = timer
    }

    private func stopActiveTimer() {
        activeTimer?.invalidate()
        activeTimer = nil
    }

    /// Fallback check: compares `PRAGMA data_version` and asks the observer to look for new changes.
    func checkForExternalChanges() {
        observer?.checkNow()
        guard let version = try? store.dataVersion() else { return }
        if let last = lastDataVersion, last != version {
            externalRevision += 1
            revision += 1
            refreshBoardList()
        }
        lastDataVersion = version
    }

    // MARK: - Board list

    func refreshBoardList() {
        refreshPendingCount()
        if let folders = try? store.folderList(), folders != folderList {
            folderList = folders
            foldersById = Dictionary(folders.map { ($0.folder.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
        guard let list = try? store.boardList() else { return }
        if list != boardList {
            boardList = list
            boardsById = Dictionary(list.map { ($0.board.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    func entry(_ boardId: String) -> BoardListEntry? { boardsById[boardId] }
    func folderEntry(_ folderId: String) -> FolderListEntry? { foldersById[folderId] }

    private func refreshPendingCount() {
        let count = ActivityDescriber.pendingCount(store: store)
        if count != pendingBatchCount { pendingBatchCount = count }
    }

    // MARK: - Writes

    /// Runs one user operation as one batch (actor `user`, intent = `title`) and records it in the
    /// undo history. Throws `LienzoError`.
    @discardableResult
    func perform<T>(_ title: String, recordUndo: Bool = true, _ body: (Writer) throws -> T) throws -> WriteResult<T> {
        let result = try store.write(actor: Actor.user, intent: title, body)
        if let batch = result.batch {
            rememberOwnBatch(batch.id)
            if recordUndo { undoStack.record(batchId: batch.id, title: title) }
        }
        revision += 1
        refreshBoardList()
        return result
    }

    /// Marks `batchId` as written by this app before a write that does not go through `perform` (link
    /// previews written by `LienzoStore.fillLinkPreviews` off the main thread), so live reload does not
    /// treat its changes as external.
    func adoptOwnBatch(_ batchId: String) {
        rememberOwnBatch(batchId)
    }

    /// After a write of this app made outside `perform` (see `adoptOwnBatch`): refreshes the panels and
    /// the board list; `undoTitle` records the batch in the undo history.
    func noteOwnWrite(batchId: String?, undoTitle: String? = nil) {
        if let batchId {
            rememberOwnBatch(batchId)
            if let undoTitle { undoStack.record(batchId: batchId, title: undoTitle) }
        }
        revision += 1
        refreshBoardList()
    }

    /// A batch changed status without new change rows (accept): refresh the panels.
    func noteBatchStatusChanged() {
        lastDataVersion = try? store.dataVersion()
        refreshPendingCount()
        revision += 1
    }

    /// Removes a batch from the undo history (abandoned empty note).
    func forgetUndo(batchId: String) {
        undoStack.remove(batchId: batchId)
    }

    /// Undoes the latest user batch. Returns nil when there is nothing to undo. The entry stays in
    /// the history when the write fails for a transient reason (database busy), so ⌘Z can be retried.
    func undo() throws -> UndoReport? {
        guard let entry = undoStack.nextUndo else { return nil }
        let result: WriteResult<UndoReport>
        do {
            result = try store.write(actor: Actor.user, intent: "Deshacer: \(entry.title)") { try $0.undoBatch(entry.batchId) }
        } catch {
            if !Self.isTransient(error) { undoStack.popUndo() }
            throw error
        }
        undoStack.popUndo()
        if let batch = result.batch { rememberOwnBatch(batch.id) }
        if let undoId = result.value.undoBatchId {
            undoStack.pushRedo(.init(batchId: undoId, title: entry.title))
        }
        revision += 1
        refreshBoardList()
        return result.value
    }

    /// Redoes the latest undone user batch (undo of the undo batch).
    func redo() throws -> UndoReport? {
        guard let entry = undoStack.nextRedo else { return nil }
        let result: WriteResult<UndoReport>
        do {
            result = try store.write(actor: Actor.user, intent: "Rehacer: \(entry.title)") { try $0.undoBatch(entry.batchId) }
        } catch {
            if !Self.isTransient(error) { undoStack.popRedo() }
            throw error
        }
        undoStack.popRedo()
        if let batch = result.batch { rememberOwnBatch(batch.id) }
        if let redoId = result.value.undoBatchId {
            undoStack.pushUndoKeepingRedo(.init(batchId: redoId, title: entry.title))
        }
        revision += 1
        refreshBoardList()
        return result.value
    }

    /// Errors after which the same undo/redo can succeed later (the library was busy).
    static func isTransient(_ error: Error) -> Bool {
        (error as? LienzoError)?.code == .database
    }

    private func rememberOwnBatch(_ id: String) {
        guard ownBatchSet.insert(id).inserted else { return }
        ownBatchIds.append(id)
        if ownBatchIds.count > 1000 {
            let drop = ownBatchIds.prefix(ownBatchIds.count - 1000)
            ownBatchSet.subtract(drop)
            ownBatchIds.removeFirst(drop.count)
        }
    }

    // MARK: - Live reload

    private func handle(_ changes: [Change]) {
        let external = changes.filter { !ownBatchSet.contains($0.batchId) }
        guard !external.isEmpty else { return }
        lastDataVersion = try? store.dataVersion()
        externalRevision += 1
        revision += 1
        if let agent = external.last(where: { Actor.isAgent($0.actor) }) {
            agentPresence = AgentPresence(actor: agent.actor, at: Date())
        }
        trackAgentEdits(external)
        refreshBoardList()
        let boards = Set(external.flatMap(\.affectedBoardIds))
        onExternalChange?(boards, external)
    }

    /// Highlights cards whose content was authored by an agent although this app wrote them
    /// (imported `.lienzo` archives, see `ImportProvenance`).
    func markAgentEdits(_ itemIds: [String], actor: String, imported: Bool = false) {
        guard !itemIds.isEmpty else { return }
        let now = Date()
        var edits = agentEdits
        for id in itemIds { edits[id] = AgentEdit(actor: actor, at: now, imported: imported) }
        agentEdits = edits
        scheduleAgentPurge()
    }

    private func trackAgentEdits(_ changes: [Change]) {
        let now = Date()
        var edits = agentEdits
        for c in changes where c.entity == .item && Actor.isAgent(c.actor) {
            if c.op == .delete {
                edits[c.entityId] = nil
            } else {
                edits[c.entityId] = AgentEdit(actor: c.actor, at: now)
            }
        }
        if edits != agentEdits {
            let started = edits.filter { agentEdits[$0.key] != $0.value }.map(\.key).sorted()
            agentEdits = edits
            if !started.isEmpty { IdleProbe.mark("agentHighlight.started", started.joined(separator: ",")) }
        }
        scheduleAgentPurge()
    }

    private func scheduleAgentPurge() {
        guard agentPurgeTimer == nil, !agentEdits.isEmpty else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.purgeAgentEdits() }
        }
        RunLoop.main.add(timer, forMode: .common)
        agentPurgeTimer = timer
    }

    private func purgeAgentEdits() {
        let cutoff = Date().addingTimeInterval(-AgentEdit.highlightDuration)
        let kept = agentEdits.filter { $0.value.at > cutoff }
        if kept.count != agentEdits.count {
            let ended = agentEdits.keys.filter { kept[$0] == nil }.sorted()
            agentEdits = kept
            IdleProbe.mark("agentHighlight.ended", ended.joined(separator: ","))
        }
        if agentEdits.isEmpty {
            agentPurgeTimer?.invalidate()
            agentPurgeTimer = nil
        }
    }
}
