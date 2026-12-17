import Foundation
import LienzoCore
import MochilaSyncUI

/// Board-level actions (sidebar).
extension AppModel {
    /// Creates a board (root when `parentId` is nil) and opens it, starting the sidebar rename.
    func createBoard(parentId: String?) {
        commitEditing()
        let title = uniqueBoardTitle("Nuevo tablero", parentId: parentId)
        guard let result = perform("Nuevo tablero", { w in try w.createBoard(title: title, parentId: parentId) }) else { return }
        navigate(to: result.value.board.id)
        sidebarRenamingId = result.value.board.id
    }

    func renameBoard(_ id: String, to rawTitle: String) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, library.entry(id)?.board.title != title else { return }
        perform("Renombrar tablero") { try $0.renameBoard(id, title: title) }
    }

    func requestDeleteBoard(_ id: String) {
        boardPendingDeletion = library.entry(id)?.board
    }

    /// Deletes a board with its sub-boards and cards. If the current board was inside it, the
    /// canvas falls back to the closest surviving ancestor.
    func confirmDeleteBoard() {
        guard let board = boardPendingDeletion else { return }
        boardPendingDeletion = nil
        commitEditing()
        perform("Eliminar tablero") { try $0.deleteBoard(board.id) }
    }

    func copyBoardLink(_ id: String) {
        let link = DeepLink.board(id)
        Pasteboard.copy(link)
        show("Enlace copiado: \(link)")
    }

    /// Subtitle for the delete confirmation ("3 sub-tableros y 12 tarjetas").
    func deletionSummary(for board: Board) -> String {
        let descendants = (try? store.descendantIds(of: board.id)) ?? []
        let cards = ([board.id] + descendants).reduce(0) { $0 + (library.entry($1)?.itemCount ?? 0) }
        var parts: [String] = []
        if !descendants.isEmpty { parts.append(descendants.count == 1 ? "1 sub-tablero" : "\(descendants.count) sub-tableros") }
        parts.append(cards == 1 ? "1 tarjeta" : "\(cards) tarjetas")
        let summary = "Se eliminarán " + parts.joined(separator: " y ") + ". Las referencias en otros tableros quedarán sin destino."
        guard sync?.isSynced(boardId: board.id) == true else { return summary }
        return summary + "\n\n" + SyncStateText.subtreeSyncNote(app: "lienzo")
    }
}
