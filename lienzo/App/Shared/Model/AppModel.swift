import Foundation
import LienzoCore
import Observation

/// Transient message shown at the bottom of the canvas (errors, undo conflicts, confirmations).
struct StatusMessage: Identifiable, Equatable {
    enum Style { case info, error }
    let id = UUID()
    var text: String
    var style: Style
}

/// Which URL the "Enlace" / "Video" toolbar sheet asks for.
enum URLPromptKind: String, Identifiable {
    case link, video
    var id: String { rawValue }
}

/// Composition root of the main window: library, navigation, current board and canvas state, plus
/// every user action. Views call these methods; nothing else writes to the store.
///
/// Actions are split by topic: `AppModel+Navigation`, `AppModel+Cards`, `AppModel+Interactions`,
/// `AppModel+Boards`.
@Observable
@MainActor
final class AppModel {
    let library: LibraryModel
    let navigation = NavigationModel()
    let document = BoardDocument()
    let canvas = CanvasModel()
    #if os(iOS)
    /// iPad-only presentation state (pickers, share sheet, touch modes): App/LienzoPad/Model/PadState.swift.
    let pad = PadState()
    #endif

    var statusMessage: StatusMessage?
    /// «Mis dispositivos»: the sync facade over this library (see SyncAppHost).
    @ObservationIgnored var sync: SyncAppHost?
    /// The sync screens or «Papelera» replace the canvas while set; opening a board clears it.
    var syncDestination: SyncDestination?
    var urlPrompt: URLPromptKind?
    /// The «Elementos» panel is open.
    var showsElements = false
    /// The «Plantillas» panel is open.
    var showsTemplates = false
    /// Language of the words of the templates (the choice is remembered).
    var templateLanguage = AppModel.storedTemplateLanguage()
    /// Board waiting for delete confirmation (sidebar).
    var boardPendingDeletion: Board?
    /// Board being renamed in the sidebar.
    var sidebarRenamingId: String?
    /// Folder waiting for delete confirmation (sidebar).
    var folderPendingDeletion: Folder?
    /// Folder being renamed in the sidebar.
    var sidebarRenamingFolderId: String?
    /// Board or folder whose «Mover a…» picker is open.
    var moveRequest: MoveRequest?

    /// Right-hand inspector ("Este tablero" / "Actividad"); nil = closed.
    var inspector: InspectorTab?
    /// ⌘F / ⌘K / ⌘O palette; nil = closed.
    var palette: PaletteState?
    /// Toast summarizing the latest agent batches ("Claude añadió …").
    var agentToast: AgentToastState?

    /// Resolves link previews (title, image, site icon) of link and video cards after they are created
    /// (replaceable in tests: `LinkPreviewer(transport: FixtureTransport(…))`, or `isEnabled: false`).
    /// From the environment: `LIENZO_HTTP_FIXTURES=<dir>` replays recorded responses (UI tests),
    /// `LIENZO_NO_NETWORK=1` disables previews.
    @ObservationIgnored var linkPreviewer = LinkPreviewer()
    /// Previews started but not written yet, persisted so they are completed after a relaunch (the iPad
    /// app uses the app group's defaults, shared with its Share Extension).
    @ObservationIgnored var previewQueue = LinkPreviewQueue(defaults: .standard)
    /// Board to focus after the next load / canvas layout (deep links, ref cards).
    @ObservationIgnored var pendingFocusItemId: String?
    /// The viewport must be fitted once the canvas knows its size.
    @ObservationIgnored var needsInitialViewport = false
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?
    @ObservationIgnored var agentToastDismissTask: Task<Void, Never>?
    /// Bridge to the live note text view (set by `NoteTextEditor`; nil in tests).
    @ObservationIgnored weak var noteEditorBridge: NoteEditorBridge?
    /// Query and scope of the last ⌘F search (restored when the search opens again).
    @ObservationIgnored var lastSearch: (query: String, scope: PaletteScope)?
    /// `[[` position whose suggestions were dismissed with ⎋ (not shown again until it changes).
    @ObservationIgnored var suppressedWikiLocation: Int?
    /// Last link opened from a note (`openNoteLink` ignores the same link reported twice by one click).
    @ObservationIgnored var lastNoteLinkOpen: (url: URL, at: Date)?
    /// Invisible platform view behind the canvas (AppKit `CanvasEventView` / UIKit canvas input
    /// view); made first responder when the canvas is clicked or tapped so keys act on cards.
    @ObservationIgnored weak var canvasKeyView: PlatformView?
    /// Platform hook: returns true when it handled a card tap itself (iPad connect / multi-select
    /// modes). Nil on macOS.
    @ObservationIgnored var cardTapInterceptor: ((String) -> Bool)?
    /// Platform hook: called with the board id every time the current board is remembered (the
    /// iPad app shares it with its Share Extension). Nil on macOS.
    @ObservationIgnored var onRememberCurrentBoard: ((String) -> Void)?
    /// Saves accumulated arrow-key nudges once the keys rest.
    @ObservationIgnored var nudgeSaveTask: Task<Void, Never>?

    init(library: LibraryModel) {
        self.library = library
        library.onExternalChange = { [weak self] boards, changes in
            self?.handleExternalChange(boards: boards, changes: changes)
        }
        sync = SyncAppHost.make(store: library.store)
        sync?.controller?.onCommitted = { [weak self] _ in self?.syncCommitted() }
        trackEditingForSync()
    }

    /// A sync round committed received boards on this process's connection (PRAGMA data_version does not move):
    /// refresh the board list and the open board. A board being edited was never written under (the adapter deferred).
    func syncCommitted() {
        library.refreshBoardList()
        navigation.prune(keeping: Set(library.boardsById.keys))
        reloadCurrentBoard()
    }

    /// Keeps `SyncAppHost.probe` equal to the board with unsaved interaction state (typing, dragging, resizing,
    /// connecting), so personal sync defers applying to it.
    private func trackEditingForSync() {
        guard let probe = sync?.probe else { return }
        withObservationTracking {
            let busy = canvas.editing != nil || canvas.labelEditing != nil || canvas.drag != nil || canvas.resize != nil
                || canvas.connectDrag != nil || canvas.nudge != nil
            probe.set(editingBoard: busy ? navigation.currentBoardId : nil)
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackEditingForSync() }
        }
    }

    /// Starts live reload and opens the last board (or the first root board).
    func start() {
        library.start()
        library.onBecameActive = { [weak self] in self?.resumePendingLinkPreviews() }
        IdleProbe.startIfEnabled()
        let remembered = UserDefaults.standard.string(forKey: lastBoardDefaultsKey)
        if let remembered, library.entry(remembered) != nil {
            open(boardId: remembered, recordHistory: false)
        } else if let first = library.boardList.first {
            open(boardId: first.board.id, recordHistory: false)
        }
        resumePendingLinkPreviews()
        PerfAutopilot.startIfEnabled(self)
    }

    var store: LienzoStore { library.store }

    var currentBoard: Board? { document.board }

    private var lastBoardDefaultsKey: String { "lastBoard:\(library.libraryPath)" }

    func rememberCurrentBoard() {
        guard let id = navigation.currentBoardId else { return }
        UserDefaults.standard.set(id, forKey: lastBoardDefaultsKey)
        onRememberCurrentBoard?(id)
    }

    // MARK: - Writes

    /// Performs one user operation (one batch) and reloads the board. Errors are shown as a status
    /// message and nil is returned.
    @discardableResult
    func perform<T>(_ title: String, recordUndo: Bool = true, _ body: (Writer) throws -> T) -> WriteResult<T>? {
        // Pending arrow-key nudges are saved first, as their own batch.
        if canvas.nudge != nil { flushNudge() }
        do {
            let result = try library.perform(title, recordUndo: recordUndo, body)
            afterOwnWrite()
            return result
        } catch {
            report(error)
            afterOwnWrite()
            return nil
        }
    }

    /// After a write of this app: drop history entries of boards that no longer exist and reload.
    func afterOwnWrite() {
        navigation.prune(keeping: Set(library.boardsById.keys))
        reloadCurrentBoard()
    }

    /// Reloads the current board from the store (keeps selection of surviving cards). Interactions
    /// on cards that vanished are dropped; text being typed into a vanished card is rescued.
    func reloadCurrentBoard() {
        guard let id = navigation.currentBoardId else {
            document.clear()
            return
        }
        let editedFrame = canvas.editing.flatMap { displayFrame($0.itemId) }
        do {
            try document.load(boardId: id, store: store)
            canvas.pruneSelection(items: Set(document.itemsById.keys), connections: Set(document.connectionsById.keys))
            pruneInteractions()
            if let editing = canvas.editing, document.item(editing.itemId) == nil {
                canvas.editing = nil
                canvas.wikiAutocomplete = nil
                rescueEditedText(editing, at: editedFrame?.origin, boardId: id)
            }
            if let label = canvas.labelEditing, document.connectionsById[label.connectionId] == nil {
                canvas.labelEditing = nil
                rescueEditedLabel(label)
            }
            if let playing = canvas.playingVideoId, document.item(playing) == nil { canvas.playingVideoId = nil }
        } catch {
            // The board disappeared (deleted by an agent or another window): go to a sensible board.
            if let editing = canvas.editing {
                canvas.editing = nil
                rescueEditedText(editing, at: nil, boardId: nil)
            }
            if let label = canvas.labelEditing {
                canvas.labelEditing = nil
                rescueEditedLabel(label)
            }
            boardDidDisappear(id)
        }
    }

    /// The card being edited was deleted or moved away (usually by an agent): the local edit wins.
    /// A changed note is saved again as a new note at the same place (or copied to the clipboard
    /// when its board is gone too); a changed title is copied to the clipboard.
    func rescueEditedText(_ editing: EditingState, at origin: CGPoint?, boardId: String?) {
        let text = editing.text
        guard text != editing.original, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if editing.mode == .noteText, let boardId, library.entry(boardId) != nil {
            let placement: Placement = origin.map { .at(x: Double($0.x.rounded()), y: Double($0.y.rounded())) } ?? .auto
            if let result = perform("Recuperar nota", { try $0.addNote(to: boardId, text: text, placement: placement) }) {
                canvas.select(result.value.id)
                show("La nota se eliminó mientras la editabas: tu texto se guardó en una nota nueva")
                return
            }
        }
        Pasteboard.copy(text)
        show(editing.mode == .noteText
             ? "La nota se eliminó mientras la editabas: tu texto se copió al portapapeles"
             : "La tarjeta se eliminó mientras editabas su título: el texto se copió al portapapeles")
    }

    /// A connection whose label was being edited disappeared: keep the typed label on the clipboard.
    func rescueEditedLabel(_ editing: LabelEditingState) {
        let label = editing.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label != editing.original, !label.isEmpty else { return }
        Pasteboard.copy(label)
        show("La conexión se eliminó mientras editabas su etiqueta: el texto se copió al portapapeles")
    }

    private func boardDidDisappear(_ id: String) {
        let fallback = document.ancestors.last(where: { library.entry($0.id) != nil })?.id
            ?? library.boardList.first?.board.id
        navigation.prune(keeping: Set(library.boardsById.keys))
        if let fallback {
            open(boardId: fallback, recordHistory: false)
            show("El tablero ya no existe")
        } else {
            navigation.replace(with: nil)
            document.clear()
            canvas.clearSelection()
            canvas.resetInteractions()
        }
    }

    private func handleExternalChange(boards: Set<String>, changes: [Change]) {
        noteAgentChanges(changes)
        navigation.prune(keeping: Set(library.boardsById.keys))
        guard let current = navigation.currentBoardId else {
            if let first = library.boardList.first { open(boardId: first.board.id, recordHistory: false) }
            return
        }
        // Board/ref cards show data of OTHER boards (titles, card counts, preview tiles, target card
        // titles): reload when any board entity changed, when a linked board changed, or when the
        // target card of a ref card changed.
        let linkedBoards = document.linkedBoardIds
        let refTargets = document.refTargetItemIds
        if boards.contains(current) || changes.contains(where: { $0.entity == .board })
            || !boards.isDisjoint(with: linkedBoards)
            || changes.contains(where: { $0.entity == .item && refTargets.contains($0.entityId) }) {
            reloadCurrentBoard()
        }
    }

    // MARK: - Undo / redo

    var canUndo: Bool { library.undoStack.canUndo }
    var canRedo: Bool { library.undoStack.canRedo }

    /// ⌘Z: text undo while a text view is focused, otherwise undo of the last user batch.
    func undo() {
        if forwardUndoToTextInput(redo: false) { return }
        commitEditing()
        flushNudge()
        do {
            guard let report = try library.undo() else { return }
            afterOwnWrite()
            reportUndoConflicts(report)
        } catch {
            report(error)
            afterOwnWrite()
        }
    }

    /// ⇧⌘Z.
    func redo() {
        if forwardUndoToTextInput(redo: true) { return }
        commitEditing()
        flushNudge()
        do {
            guard let report = try library.redo() else { return }
            afterOwnWrite()
            reportUndoConflicts(report)
        } catch {
            report(error)
            afterOwnWrite()
        }
    }

    private func reportUndoConflicts(_ report: UndoReport) {
        guard !report.conflicts.isEmpty else { return }
        let n = report.conflicts.count
        show(n == 1 ? "1 cambio no se deshizo: otra persona o un agente lo modificó después"
             : "\(n) cambios no se deshicieron: otra persona o un agente los modificó después")
    }

    // MARK: - Status messages

    func show(_ text: String, style: StatusMessage.Style = .info) {
        let message = StatusMessage(text: text, style: style)
        statusMessage = message
        statusDismissTask?.cancel()
        statusDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.statusMessage?.id == message.id { self?.statusMessage = nil }
        }
    }

    /// Shows an error in Spanish (core errors carry English messages for agents).
    func report(_ error: Error) {
        show(UserFacingError.message(for: error), style: .error)
    }
}
