import SwiftUI
import LienzoCore

/// Label of the toolbar "Actividad" button. While agent batches wait for Aceptar / Descartar anywhere in the
/// library, the icon shows a badge and the help / accessibility value give their count, so a pending batch is
/// never only reachable through a 30 s toast. The button sets `accessibilityValue(pending:)` as its value.
struct ActivityToolbarLabel: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let pending = app.library.pendingBatchCount
        Label(Self.title(pending: pending), systemImage: pending > 0 ? "clock.badge.exclamationmark" : "clock.arrow.circlepath")
    }

    static func title(pending: Int) -> String {
        pending > 0 ? "Actividad (\(pending))" : "Actividad"
    }

    static func help(pending: Int) -> String {
        switch pending {
        case 0: return "Actividad: cambios de agentes y tuyos (⌥⌘2)"
        case 1: return "Actividad: 1 lote de un agente espera tu confirmación (⌥⌘2)"
        default: return "Actividad: \(pending) lotes de agentes esperan tu confirmación (⌥⌘2)"
        }
    }

    static func accessibilityValue(pending: Int) -> String {
        pending == 0 ? "" : (pending == 1 ? "1 pendiente" : "\(pending) pendientes")
    }
}
