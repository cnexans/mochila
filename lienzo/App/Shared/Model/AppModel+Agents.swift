import Foundation
import LienzoCore

/// Summary of recent agent batches shown as a toast ("Claude añadió 3 tarjetas y 2 conexiones ·
/// Ver cambios · Deshacer todo"). Consecutive batches of the same agent are merged.
struct AgentToastState: Equatable, Identifiable {
    var id = UUID()
    var actor: String
    /// Batches covered by the toast, oldest first.
    var batchIds: [String] = []
    var boardIds: Set<String> = []
    /// Cards created or modified (live ones are selected by "Ver cambios").
    var touchedItemIds: [String] = []
    var createdCards = 0
    var createdConnections = 0
    var createdBoards = 0
    var updatedCards = 0
    var deletedCards = 0
    var deletedConnections = 0
    var otherChanges = 0
    /// Some batch waits for confirmation (board in `confirm` mode).
    var isPending = false
    var updatedAt = Date()

    /// Seconds a toast stays visible after its last update (pending toasts stay longer).
    static let lifetime: TimeInterval = 10
    static let pendingLifetime: TimeInterval = 30
    /// Batches of the same agent arriving within this window are merged into one toast.
    static let mergeWindow: TimeInterval = 15

    var displayName: String { AgentEdit(actor: actor, at: updatedAt).displayName }

    /// "Claude añadió 3 tarjetas y 2 conexiones, modificó 1 tarjeta".
    var message: String {
        func count(_ n: Int, _ singular: String, _ plural: String) -> String { n == 1 ? "1 \(singular)" : "\(n) \(plural)" }
        func join(_ parts: [String]) -> String {
            guard parts.count > 1 else { return parts.first ?? "" }
            return parts.dropLast().joined(separator: ", ") + " y " + parts[parts.count - 1]
        }
        var clauses: [String] = []
        var added: [String] = []
        if createdCards > 0 { added.append(count(createdCards, "tarjeta", "tarjetas")) }
        if createdConnections > 0 { added.append(count(createdConnections, "conexión", "conexiones")) }
        if !added.isEmpty { clauses.append("añadió " + join(added)) }
        if createdBoards > 0 { clauses.append("creó " + count(createdBoards, "tablero", "tableros")) }
        if updatedCards > 0 { clauses.append("modificó " + count(updatedCards, "tarjeta", "tarjetas")) }
        var deleted: [String] = []
        if deletedCards > 0 { deleted.append(count(deletedCards, "tarjeta", "tarjetas")) }
        if deletedConnections > 0 { deleted.append(count(deletedConnections, "conexión", "conexiones")) }
        if !deleted.isEmpty { clauses.append("eliminó " + join(deleted)) }
        if clauses.isEmpty { clauses.append("hizo " + count(max(1, otherChanges), "cambio", "cambios")) }
        return "\(displayName) " + clauses.joined(separator: ", ")
    }

    /// Adds the changes of one batch.
    mutating func absorb(batchId: String, changes: [Change]) {
        if !batchIds.contains(batchId) { batchIds.append(batchId) }
        var updated = Set<String>()
        for change in changes {
            boardIds.formUnion(change.affectedBoardIds)
            switch (change.entity, change.op) {
            case (.item, .create):
                createdCards += 1
                touch(change.entityId)
            case (.item, .update):
                if updated.insert(change.entityId).inserted { updatedCards += 1 }
                touch(change.entityId)
            case (.item, .delete):
                deletedCards += 1
                touchedItemIds.removeAll { $0 == change.entityId }
            case (.connection, .create): createdConnections += 1
            case (.connection, .delete): deletedConnections += 1
            case (.board, .create): createdBoards += 1
            default: otherChanges += 1
            }
        }
        updatedAt = Date()
    }

    private mutating func touch(_ id: String) {
        if !touchedItemIds.contains(id) { touchedItemIds.append(id) }
    }
}

/// Last time an agent wrote to the library ("Claude conectado" pill).
struct AgentPresence: Equatable {
    var actor: String
    var at: Date

    /// The pill is shown while the last agent batch is younger than this.
    static let window: TimeInterval = 60

    var displayName: String { AgentEdit(actor: actor, at: at).displayName }

    func isActive(at now: Date) -> Bool { now.timeIntervalSince(at) < Self.window }
}

/// Agent toast, activity panel actions and permissions.
extension AppModel {
    // MARK: - Agent toast

    /// Called for every external change set (before reloading): builds / merges the agent toast.
    func noteAgentChanges(_ changes: [Change]) {
        let agentChanges = changes.filter { Actor.isAgent($0.actor) }
        guard !agentChanges.isEmpty else { return }
        var byBatch: [(String, [Change])] = []
        for change in agentChanges {
            if let index = byBatch.firstIndex(where: { $0.0 == change.batchId }) {
                byBatch[index].1.append(change)
            } else {
                byBatch.append((change.batchId, [change]))
            }
        }
        for (batchId, batchChanges) in byBatch {
            // Agent undos of their own batches are not news.
            if let batch = try? store.batch(batchId), batch.undoOf != nil { continue }
            let actor = batchChanges[0].actor
            var toast: AgentToastState
            if let current = agentToast, current.actor == actor,
               Date().timeIntervalSince(current.updatedAt) < AgentToastState.mergeWindow {
                toast = current
            } else {
                toast = AgentToastState(actor: actor)
            }
            toast.absorb(batchId: batchId, changes: batchChanges)
            if (try? store.batch(batchId))?.status == .pending { toast.isPending = true }
            agentToast = toast
            IdleProbe.mark("agentToast.shown", toast.id.uuidString)
        }
        scheduleAgentToastDismissal()
    }

    /// The import toast (`noteImportedArchives`) follows the lifetime of agent toasts.
    func scheduleAgentToastDismissalAfterImport() {
        scheduleAgentToastDismissal()
    }

    private func scheduleAgentToastDismissal() {
        guard let toast = agentToast else { return }
        agentToastDismissTask?.cancel()
        let lifetime = toast.isPending ? AgentToastState.pendingLifetime : AgentToastState.lifetime
        agentToastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            guard !Task.isCancelled, let self, self.agentToast?.id == toast.id else { return }
            self.agentToast = nil
            IdleProbe.mark("agentToast.dismissed", toast.id.uuidString)
        }
    }

    func dismissAgentToast() {
        agentToastDismissTask?.cancel()
        if let toast = agentToast { IdleProbe.mark("agentToast.dismissed", toast.id.uuidString) }
        agentToast = nil
    }

    /// "Ver cambios": opens the board the agent worked on, selects and frames the touched cards and
    /// shows the activity panel.
    func showAgentChanges() {
        guard let toast = agentToast else { return }
        inspector = .activity
        let liveBoards = toast.boardIds.filter { library.entry($0) != nil }
        if let current = navigation.currentBoardId, !liveBoards.contains(current) {
            // Prefer the board of the first touched card, else any affected board.
            let firstCardBoard = toast.touchedItemIds.lazy.compactMap { try? self.store.item($0)?.boardId }.first
            if let target = firstCardBoard ?? liveBoards.sorted().first { navigate(to: target) }
        }
        let visible = toast.touchedItemIds.filter { document.item($0) != nil }
        if !visible.isEmpty {
            canvas.setSelection(visible)
            frameItems(visible)
        }
        agentToastDismissTask?.cancel()
    }

    /// "Deshacer todo": discards the pending batches of the toast and undoes the applied ones, newest
    /// first. The applied ones are undone in ONE user batch, so a single ⌘Z brings them all back.
    func undoAgentToast() {
        guard let toast = agentToast else { return }
        dismissAgentToast()
        commitEditing()
        flushNudge()
        var conflicts = 0
        var undone = 0
        var applied: [String] = []
        for batchId in toast.batchIds.reversed() {
            guard let batch = try? store.batch(batchId) else { continue }
            switch batch.status {
            case .pending:
                do {
                    let report = try library.perform("Descartar cambios de \(toast.displayName)", recordUndo: false) {
                        try $0.discardBatch(batchId)
                    }.value
                    conflicts += report.conflicts.count
                    undone += 1
                } catch {
                    report(error)
                }
            case .applied:
                applied.append(batchId)
            case .undone, .discarded:
                continue
            }
        }
        if !applied.isEmpty {
            do {
                let reports = try library.perform("Deshacer cambios de \(toast.displayName)") { w in
                    try applied.map { try w.undoBatch($0) }
                }.value
                conflicts += reports.reduce(0) { $0 + $1.conflicts.count }
                undone += reports.count
            } catch {
                report(error)
            }
        }
        afterOwnWrite()
        if conflicts > 0 {
            show(conflicts == 1 ? "1 cambio no se deshizo: se modificó después"
                 : "\(conflicts) cambios no se deshicieron: se modificaron después", style: .error)
        } else if undone > 0 {
            show("Se deshicieron los cambios de \(toast.displayName)")
        }
    }

    /// Accepts every pending batch of the toast.
    func acceptAgentToast() {
        guard let toast = agentToast else { return }
        dismissAgentToast()
        for batchId in toast.batchIds where (try? store.batch(batchId))?.status == .pending {
            acceptBatch(batchId)
        }
    }

    // MARK: - Activity panel actions

    /// "Deshacer lote": undoes any applied batch (user's or agent's) as a new user batch, recorded
    /// in the user's undo history.
    func undoBatchFromActivity(_ batchId: String) {
        commitEditing()
        guard let batch = try? store.batch(batchId) else { return }
        let who = Actor.isAgent(batch.actor) ? " de \(AgentEdit(actor: batch.actor, at: batch.createdAt).displayName)" : ""
        do {
            let report = try library.perform("Deshacer lote\(who)") { try $0.undoBatch(batchId) }.value
            afterOwnWrite()
            if !report.conflicts.isEmpty {
                let n = report.conflicts.count
                show(n == 1 ? "1 cambio no se deshizo: se modificó después"
                     : "\(n) cambios no se deshicieron: se modificaron después", style: .error)
            }
        } catch {
            report(error)
            reloadCurrentBoard()
        }
    }

    /// "Aceptar" a pending agent batch.
    func acceptBatch(_ batchId: String) {
        do {
            _ = try library.perform("Aceptar lote", recordUndo: false) { try $0.acceptBatch(batchId) }
            library.noteBatchStatusChanged()
            if agentToast?.batchIds.contains(batchId) == true { dismissAgentToast() }
        } catch {
            report(error)
        }
    }

    /// "Descartar" a pending agent batch (undoes it and marks it discarded).
    func discardBatch(_ batchId: String) {
        commitEditing()
        do {
            let report = try library.perform("Descartar lote", recordUndo: false) { try $0.discardBatch(batchId) }.value
            library.noteBatchStatusChanged()
            reloadCurrentBoard()
            if agentToast?.batchIds.contains(batchId) == true { dismissAgentToast() }
            if !report.conflicts.isEmpty { show("Algunos cambios no se descartaron: se modificaron después", style: .error) }
        } catch {
            report(error)
            reloadCurrentBoard()
        }
    }

    /// Board permission for agents (activity panel picker).
    func setPermission(_ permission: BoardPermission, for boardId: String) {
        guard library.entry(boardId)?.board.permission != permission else { return }
        perform("Permisos: \(Self.permissionTitle(permission))") { try $0.setPermission(boardId, permission) }
    }

    nonisolated static func permissionTitle(_ permission: BoardPermission) -> String {
        switch permission {
        case .free: return "Editar libremente"
        case .confirm: return "Pedir confirmación por lote"
        case .readonly: return "Sólo lectura"
        }
    }
}
