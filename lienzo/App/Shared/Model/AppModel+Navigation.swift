import Foundation
import LienzoCore

/// Board navigation, viewport setup, deep links.
extension AppModel {
    /// Opens a board recording history (sidebar, breadcrumb, board/ref cards, deep links).
    func navigate(to boardId: String, focusItem: String? = nil) {
        open(boardId: boardId, recordHistory: true, focusItem: focusItem)
    }

    /// Opens a board. With `recordHistory == false` the history is left untouched (initial load,
    /// fallback after a deletion).
    func open(boardId: String, recordHistory: Bool, focusItem: String? = nil) {
        guard (try? store.board(boardId)) != nil else {
            show("El tablero ya no existe", style: .error)
            return
        }
        syncDestination = nil
        commitEditing()
        commitLabelEditing()
        if navigation.currentBoardId == boardId, document.boardId == boardId {
            if let focusItem { focus(on: focusItem) }
            return
        }
        saveViewport()
        if recordHistory { navigation.push(boardId) } else { navigation.replace(with: boardId) }
        enterCurrentBoard(focusItem: focusItem)
    }

    func goBack() {
        commitEditing()
        commitLabelEditing()
        // Boards deleted since they were visited are skipped.
        navigation.prune(keeping: Set(library.boardsById.keys))
        guard navigation.canGoBack else { return }
        saveViewport()
        _ = navigation.goBack()
        enterCurrentBoard(focusItem: nil)
    }

    func goForward() {
        commitEditing()
        commitLabelEditing()
        navigation.prune(keeping: Set(library.boardsById.keys))
        guard navigation.canGoForward else { return }
        saveViewport()
        _ = navigation.goForward()
        enterCurrentBoard(focusItem: nil)
    }

    var canGoToParent: Bool { currentBoard?.parentId != nil }

    /// ⌘↑: opens the parent board and selects the board card of the board we came from.
    func goToParent() {
        guard let board = currentBoard, let parent = board.parentId else { return }
        navigate(to: parent)
        if let card = document.items.first(where: { $0.kind == .board && $0.content.linkedBoardId == board.id }) {
            canvas.select(card.id)
        }
    }

    private func saveViewport() {
        if let current = navigation.currentBoardId { canvas.savedViewports[current] = canvas.viewport }
    }

    private func enterCurrentBoard(focusItem: String?) {
        flushNudge()
        canvas.resetInteractions()
        canvas.clearSelection()
        reloadCurrentBoard()
        guard let id = navigation.currentBoardId else { return }
        rememberCurrentBoard()
        if let saved = canvas.savedViewports[id] {
            canvas.viewport = saved
            needsInitialViewport = false
        } else {
            needsInitialViewport = true
        }
        pendingFocusItemId = focusItem
        applyPendingViewport()
    }

    /// Applies the initial fit / pending focus once the canvas size is known. Called after board
    /// loads and whenever the canvas is resized.
    func applyPendingViewport() {
        guard canvas.canvasSize.width > 0, canvas.canvasSize.height > 0 else { return }
        if needsInitialViewport {
            needsInitialViewport = false
            if let bounds = document.layout.contentBounds {
                canvas.viewport = Viewport.fitting(bounds, in: canvas.canvasSize)
            } else {
                canvas.viewport = Viewport(offset: CGPoint(x: canvas.canvasSize.width / 2 - 110, y: canvas.canvasSize.height / 3), scale: 1)
            }
        }
        if let item = pendingFocusItemId {
            pendingFocusItemId = nil
            focus(on: item)
        }
    }

    /// Centers the canvas on a card, selects it and flashes it.
    func focus(on itemId: String) {
        guard let frame = document.layout.frame(of: itemId) else {
            show("La tarjeta ya no existe", style: .error)
            return
        }
        if canvas.viewport.scale < 0.6 { canvas.viewport.scale = 1 }
        canvas.viewport.center(on: CGPoint(x: frame.midX, y: frame.midY), in: canvas.canvasSize)
        canvas.select(itemId)
        canvas.flash = FlashState(itemId: itemId, startedAt: Date())
        let startedAt = canvas.flash?.startedAt
        DispatchQueue.main.asyncAfter(deadline: .now() + FlashState.duration) { [weak self] in
            MainActor.assumeIsolated {
                if let self, self.canvas.flash?.startedAt == startedAt { self.canvas.flash = nil }
            }
        }
    }

    /// Shows `tab` in the inspector, or closes the inspector when `tab` is already shown.
    func toggleInspector(_ tab: InspectorTab) {
        inspector = inspector == tab ? nil : tab
    }

    // MARK: - URLs

    /// `lienzo://b/<board>[#<item>]` from the system (URL scheme) or from note text; `.lienzo` files
    /// opened from Finder are imported.
    func handleIncomingURL(_ url: URL) {
        if url.isFileURL, url.pathExtension.lowercased() == "lienzo" {
            activateApp()
            Task { await importArchives([url]) }
            return
        }
        guard let link = DeepLink.parse(url.absoluteString) else { return }
        activateApp()
        navigate(to: link.boardId, focusItem: link.itemId)
    }

    /// Links clicked inside rendered notes: deep links and `[[wiki links]]` navigate, web links open
    /// in the browser. Returns true when handled.
    @discardableResult
    func openNoteLink(_ url: URL) -> Bool {
        // The card's click and the text's own link handling may both report the same click.
        let now = Date()
        if let last = lastNoteLinkOpen, last.url == url, now.timeIntervalSince(last.at) < 0.5 { return true }
        lastNoteLinkOpen = (url, now)
        switch url.scheme?.lowercased() {
        case DeepLink.scheme:
            handleIncomingURL(url)
            return true
        case WikiLinkURL.scheme:
            guard let target = WikiLinkURL.target(of: url) else { return false }
            openWikiTarget(target)
            return true
        default:
            // Agent-written markdown may contain any scheme: only web, mail and file links open.
            guard ExternalOpener.isAllowed(url) else {
                show("Enlace no compatible: \(url.scheme ?? url.absoluteString)", style: .error)
                return true
            }
            ExternalOpener.open(url)
            return true
        }
    }

    /// Resolves a `[[Board]]` / `[[Board#Card]]` target and navigates to it. Same rules as the links
    /// index: a title shared by several boards resolves to the one nearest the current board.
    func openWikiTarget(_ target: String) {
        do {
            switch try store.resolveWikiTarget(target, fromBoardId: navigation.currentBoardId) {
            case .resolved(let boardId, let itemId):
                navigate(to: boardId, focusItem: itemId)
                return
            case .ambiguous:
                show("«\(target)» coincide con varios tableros: usa la ruta (/A/B) en el enlace", style: .error)
                return
            case .unresolved:
                break
            }
            switch try store.resolve(target, contextBoardId: navigation.currentBoardId) {
            case .board(let board):
                navigate(to: board.id)
            case .item(let item):
                navigate(to: item.boardId, focusItem: item.id)
            case .connection(let connection):
                navigate(to: connection.boardId)
            case .root:
                break
            }
        } catch {
            show("No se encontró «\(target)»", style: .error)
        }
    }
}

/// URLs used to render `[[wiki links]]` as clickable links inside notes.
enum WikiLinkURL {
    static let scheme = "lienzo-wiki"

    static func url(for target: String) -> URL? {
        let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? target
        return URL(string: "\(scheme):\(encoded)")
    }

    static func target(of url: URL) -> String? {
        let raw = url.absoluteString
        guard raw.lowercased().hasPrefix("\(scheme):") else { return nil }
        return String(raw.dropFirst(scheme.count + 1)).removingPercentEncoding
    }
}
