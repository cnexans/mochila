import Foundation
import Observation

/// Board navigation state: the current board plus browser-like back/forward history.
///
/// Pure state — it does not touch the store. `AppModel.navigate(to:)` validates targets and loads
/// the board; this type only keeps the history consistent.
@Observable
final class NavigationModel {
    /// Board shown on the canvas (nil when the library has no boards).
    private(set) var currentBoardId: String?
    private(set) var backStack: [String] = []
    private(set) var forwardStack: [String] = []

    /// Maximum number of entries kept in each history stack.
    let historyLimit = 100

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// Moves to `boardId`, pushing the current board on the back stack and clearing forward history.
    /// Returns false when `boardId` is already current.
    @discardableResult
    func push(_ boardId: String) -> Bool {
        guard boardId != currentBoardId else { return false }
        if let current = currentBoardId {
            backStack.append(current)
            if backStack.count > historyLimit { backStack.removeFirst(backStack.count - historyLimit) }
        }
        forwardStack.removeAll()
        currentBoardId = boardId
        return true
    }

    /// Replaces the current board without recording history (initial load, deleted boards).
    func replace(with boardId: String?) {
        currentBoardId = boardId
    }

    /// Goes back one step; returns the new current board.
    func goBack() -> String? {
        guard let target = backStack.popLast() else { return nil }
        if let current = currentBoardId { forwardStack.append(current) }
        currentBoardId = target
        return target
    }

    /// Goes forward one step; returns the new current board.
    func goForward() -> String? {
        guard let target = forwardStack.popLast() else { return nil }
        if let current = currentBoardId { backStack.append(current) }
        currentBoardId = target
        return target
    }

    /// Removes boards that no longer exist from the history.
    func prune(keeping live: Set<String>) {
        backStack = Self.dedupe(backStack.filter(live.contains))
        forwardStack = Self.dedupe(forwardStack.filter(live.contains))
    }

    /// Collapses consecutive duplicates left behind after pruning.
    private static func dedupe(_ stack: [String]) -> [String] {
        var result: [String] = []
        for id in stack where result.last != id { result.append(id) }
        return result
    }
}
