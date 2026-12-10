import Foundation
import LibretaCore

/// A message shown to the user (Spanish). Core errors already carry Spanish messages; other errors get a generic one.
struct UserMessage: Identifiable, Equatable {
    /// `error`: stays until closed. `notice`: a confirmation («Exportado», «Captura copiada»), goes away after 4 s.
    /// `warning`: something did not work but nothing is blocked (a TeX error, handwriting not recognized, an undo
    /// another change prevents); goes away like a notice, never with a success icon.
    enum Kind {
        case error, notice, warning

        /// SF Symbol of the banner.
        var symbol: String {
            switch self {
            case .error: return "exclamationmark.triangle.fill"
            case .warning: return "exclamationmark.circle"
            case .notice: return "checkmark.circle"
            }
        }

        var autoDismisses: Bool { self != .error }
    }
    let id = UUID()
    var kind: Kind
    var text: String
    var hint: String?

    static func error(_ error: Error, context: String? = nil) -> UserMessage {
        let text: String
        var hint: String?
        if let e = error as? LibretaError {
            text = e.message
            hint = e.hint
        } else if let m = error as? MathError {
            text = "Error en la fórmula: \(m.message)"
        } else {
            text = "Ocurrió un error inesperado: \(error.localizedDescription)"
        }
        return UserMessage(kind: .error, text: context.map { "\($0): \(text)" } ?? text, hint: hint)
    }

    static func notice(_ text: String) -> UserMessage { UserMessage(kind: .notice, text: text) }

    static func warning(_ text: String) -> UserMessage { UserMessage(kind: .warning, text: text) }

    static func == (a: UserMessage, b: UserMessage) -> Bool { a.id == b.id }
}

/// Dates and counts as the library shows them ("Hoy, 10:42", "Ayer", "Lun", "2 dic", "24 pág.").
enum LibraryFormat {
    static let locale = Locale(identifier: "es_ES")

    static func date(_ ms: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        if calendar.isDate(date, inSameDayAs: now) {
            return "Hoy, " + format(date, "HH:mm")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Ayer"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        if days >= 0 && days < 7 {
            let weekday = format(date, "EEE").replacingOccurrences(of: ".", with: "")
            return weekday.prefix(1).uppercased() + weekday.dropFirst()
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return format(date, "d MMM").replacingOccurrences(of: ".", with: "")
        }
        return format(date, "d MMM yyyy").replacingOccurrences(of: ".", with: "")
    }

    static func pages(_ n: Int) -> String { n == 1 ? "1 pág." : "\(n) pág." }

    /// «1 elemento», «n elementos» (folder chips, «Vaciar Papelera»; as Android's).
    static func items(_ n: Int) -> String { n == 1 ? "1 elemento" : "\(n) elementos" }

    /// When the Papelera purges an item trashed at `deletedAt` (ms): «Se elimina hoy», «mañana», «en n días» — the
    /// whole days left of the 30, rounded up (Android's `Formatting.purge`).
    static func purge(deletedAt: Int64?, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String? {
        guard let deletedAt else { return nil }
        let day: Int64 = 86_400_000
        let remaining = deletedAt + LibretaStore.trashRetentionDays * day - now + day - 1
        let left = max(0, Int64((Double(remaining) / Double(day)).rounded(.down)))
        switch left {
        case 0: return "Se elimina hoy"
        case 1: return "Se elimina mañana"
        default: return "Se elimina en \(left) días"
        }
    }

    /// The number a trashed page had in its notebook: 1 + the notebook's live pages and the other trashed pages
    /// (`trashed`, the same notebook's) whose sort key comes before its own (Android's `TrashPages.formerNumber`).
    static func formerPageNumber(_ page: Page, live: [Page], trashed: [Page]) -> Int {
        1 + live.filter { $0.id != page.id && $0.sortKey.utf16.lexicographicallyPrecedes(page.sortKey.utf16) }.count
            + trashed.filter { $0.id != page.id && $0.sortKey.utf16.lexicographicallyPrecedes(page.sortKey.utf16) }.count
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateFormat = pattern
        return f.string(from: date)
    }
}
