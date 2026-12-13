import Foundation

/// Display strings computed in the core so the three platforms show the same text (pinned by `pure/format.json`).
/// Page labels and chapter labels are the reader's (`Reader/ReaderFormat.swift`).
public enum Format {
    /// «412», «1 012», «12 345»: numbers of four or more digits group thousands with a no-break space (U+00A0).
    public static func number(_ n: Int) -> String {
        let digits = String(n.magnitude)
        guard digits.count >= 4 else { return n < 0 ? "-" + digits : digits }
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append("\u{00A0}") }
            out.append(c)
        }
        return n < 0 ? "-" + out : out
    }

    /// Spanish abbreviated month names used in dates.
    public static let monthAbbreviations = ["ene.", "feb.", "mar.", "abr.", "may.", "jun.", "jul.", "ago.", "sept.", "oct.",
                                            "nov.", "dic."]
    /// Weekdays (Gregorian weekday 1 = domingo).
    public static let weekdays = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"]

    /// Relative time of «Seguir leyendo» (docs/SPEC.md «Library UI», D47) in `timeZone`:
    /// «ahora» (less than a minute, also for times in the future), «hace n min» (less than an hour), «hace n h» (the
    /// same calendar day), «ayer» (the previous calendar day), «el lunes»…«el domingo» (2–6 calendar days before),
    /// else «12 dic.» (the same year as `now`) or «12 dic. 2025».
    public static func relativeTime(now: Int64, then: Int64, timeZone: TimeZone) -> String {
        let diff = now - then
        if diff < 60_000 { return "ahora" }
        if diff < 3_600_000 { return "hace \(diff / 60_000) min" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let nowDate = Date(timeIntervalSince1970: Double(now) / 1000)
        let thenDate = Date(timeIntervalSince1970: Double(then) / 1000)
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: thenDate), to: cal.startOfDay(for: nowDate)).day ?? 0
        if days == 0 { return "hace \(diff / 3_600_000) h" }
        if days == 1 { return "ayer" }
        if days < 7 { return "el " + weekdays[cal.component(.weekday, from: thenDate) - 1] }
        return date(then, timeZone: timeZone, reference: now)
    }

    /// «11 dic. 2026» (always with the year), or without the year when `reference` is in the same year.
    public static func date(_ ms: Int64, timeZone: TimeZone, reference: Int64? = nil) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        let c = cal.dateComponents([.year, .month, .day], from: d)
        let base = "\(c.day ?? 1) \(monthAbbreviations[(c.month ?? 1) - 1])"
        if let reference {
            let ry = cal.component(.year, from: Date(timeIntervalSince1970: Double(reference) / 1000))
            if ry == c.year { return base }
        }
        return "\(base) \(c.year ?? 1970)"
    }

    /// Singular display name of a built-in category (D12) — «Libro», «Libro de texto», «Guía práctica»…; user
    /// categories show their name.
    public static func categorySingular(builtin: String?, name: String) -> String {
        guard let builtin, let c = Category.builtins.first(where: { $0.slug == builtin }) else { return name }
        return c.singular
    }

    /// «412 p. · Largo» (EPUB: «≈ 230 p. · Medio»).
    public static func lengthChip(pages: Int, estimated: Bool) -> String {
        (estimated ? "≈ " : "") + "\(number(pages)) p. · \(LengthBucket(pages: pages).label)"
    }

    /// «n archivos · c cargados · o omitidos · f fallaron», plus «· r rechazados» when some file was rejected (not a
    /// PDF or EPUB): rejected files are their own count, never «falló» (review round 2).
    public static func batchHeader(files: Int, added: Int, skipped: Int, failed: Int, rejected: Int = 0) -> String {
        "\(files) \(files == 1 ? "archivo" : "archivos") · \(added) \(added == 1 ? "cargado" : "cargados") · " +
            "\(skipped) \(skipped == 1 ? "omitido" : "omitidos") · \(failed) \(failed == 1 ? "falló" : "fallaron")" +
            (rejected > 0 ? " · \(rejected) \(rejected == 1 ? "rechazado" : "rechazados")" : "")
    }
}
