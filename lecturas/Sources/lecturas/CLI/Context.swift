import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

/// Options every command accepts.
struct CommonOptions: ParsableArguments {
    @Option(name: .long, help: "Carpeta de la biblioteca (por defecto $LECTURAS_HOME, si no ~/Library/Application Support/Lecturas).")
    var home: String?

    @Flag(name: .long, help: "Salida JSON (un documento JSON canónico en stdout).")
    var json = false
}

/// Per-invocation state.
struct CLIContext {
    let common: CommonOptions

    init(_ common: CommonOptions) { self.common = common }

    var location: LecturasLocation { LecturasLocation.resolveForCLI(home: common.home) }

    /// `LECTURAS_CLOCK=<ms>[:<step>]` fixes the clock (tests, conformance scenarios); else the system clock.
    var clock: LibretaClock {
        if let spec = ProcessInfo.processInfo.environment["LECTURAS_CLOCK"] {
            let parts = spec.split(separator: ":").compactMap { Int64($0) }
            if let start = parts.first { return .stepping(from: start, step: parts.count > 1 ? parts[1] : 1) }
        }
        return .system
    }

    func open() throws -> Library { try Library(location: location, clock: clock) }

    /// `open` for commands that write: first reconciles the two notes stores (D38.4).
    func openForWrite() throws -> Library {
        let library = try open()
        try NotesNotebook.reconcile(library, repair: true)
        return library
    }

    /// Prints `json` with --json, else `text`.
    func emit(json: JSONValue, text: @autoclosure () -> String) {
        if common.json { Console.out(CanonicalJSON.string(json)) } else { Console.out(text()) }
    }
}

/// Library filters shared by `list` and `search`.
struct FilterOptions: ParsableArguments {
    @Option(name: .long, help: "Categoría (repetible: cualquiera de ellas).")
    var category: [String] = []

    @Option(name: .long, help: "Etiqueta (repetible: todas ellas).")
    var tag: [String] = []

    @Option(name: .long, help: "Largo: corto, medio o largo (repetible).")
    var length: [String] = []

    func filter(_ library: Library) throws -> BookFilter {
        var ids = Set<String>()
        for c in category { ids.insert(try library.requireCategory(c).id) }
        var lengths = Set<LengthBucket>()
        for l in length {
            guard let b = LengthBucket(rawValue: TextKey.lower(l).trimmingCharacters(in: .whitespaces)) else {
                throw LibretaError(.invalid, "Largo no válido: «\(l)»", hint: "Usá corto, medio o largo")
            }
            lengths.insert(b)
        }
        return BookFilter(categoryIds: ids, lengths: lengths, tags: tag)
    }
}

/// Aligned text columns.
func table(_ rows: [[String]]) -> String {
    guard let n = rows.map(\.count).max() else { return "" }
    var widths = [Int](repeating: 0, count: n)
    for r in rows { for (i, c) in r.enumerated() where i < n - 1 { widths[i] = max(widths[i], c.count) } }
    return rows.map { r in
        r.enumerated().map { i, c in i < r.count - 1 ? c.padding(toLength: widths[i], withPad: " ", startingAt: 0) : c }.joined(separator: "  ")
    }.joined(separator: "\n")
}

func bookLine(_ b: Book) -> [String] {
    var pages = b.format == .pdf ? "\(Format.number(b.pageCount)) p." : "~\(Format.number(b.pageCount)) p."
    if let c = b.chapterCount, b.format == .epub { pages += " · \(c) cap." }
    return [b.id, b.title, b.author.isEmpty ? "—" : b.author, b.year.map(String.init) ?? "", b.category.name, pages]
}

/// «812 KB», «37,3 MB», «1,2 GB» (decimal units, Spanish decimal comma; human output only).
func humanBytes(_ bytes: Int64) -> String {
    let b = Double(max(0, bytes))
    func one(_ v: Double, _ unit: String) -> String {
        let r = (v * 10).rounded() / 10
        let text = r >= 100 || r == r.rounded() ? Format.number(Int(r.rounded())) : String(format: "%.1f", r).replacingOccurrences(of: ".", with: ",")
        return "\(text) \(unit)"
    }
    if b < 1_000_000 { return "\(Format.number(Int((b / 1000).rounded(.up)))) KB" }
    if b < 1_000_000_000 { return one(b / 1_000_000, "MB") }
    return one(b / 1_000_000_000, "GB")
}

func bookDetail(_ b: Book) -> String {
    var lines: [(String, String)] = [
        ("Título", b.title), ("Autor", b.author.isEmpty ? "—" : b.author), ("Año", b.year.map(String.init) ?? "—"),
        ("Editorial", b.publisher.isEmpty ? "—" : b.publisher), ("ISBN", b.isbn.isEmpty ? "—" : b.isbn),
        ("Idioma", b.language.isEmpty ? "—" : b.language), ("Formato", b.format.rawValue.uppercased()),
        ("Categoría", b.category.name), ("Etiquetas", b.tags.isEmpty ? "—" : b.tags.joined(separator: ", ")),
        ("Largo", "\(b.length.label) · \(Format.number(b.pageCount)) p.\(b.format == .epub ? " (estimadas)" : "")"),
        ("Archivo", b.fileName), ("Original", b.originalName), ("Tamaño", humanBytes(b.byteSize)),
        ("Portada", b.cover.mode == .book ? "del libro" : "generada (\(CoverPalette.color(title: b.title, colorId: b.cover.color).name))"),
        ("Texto", textLabel(b)), ("Id", b.id),
    ]
    if let c = b.chapterCount { lines.insert(("Capítulos", String(c)), at: 10) }
    if let p = b.progress {
        lines.append(("Progreso", "\(Int((p.fraction * 100).rounded())) %" + (p.page.map { " · p. \(PageLabels.label(b.pageLabels, page: $0))" } ?? "")
                      + (p.finished ? " · terminado" : "")))
    }
    let w = lines.map(\.0.count).max() ?? 0
    return lines.map { $0.0.padding(toLength: w, withPad: " ", startingAt: 0) + "  " + $0.1 }.joined(separator: "\n")
}

func textLabel(_ b: Book) -> String {
    switch b.textState {
    case .pending: return "pendiente"
    case .indexing: return "indexando (\(b.textUnitsDone))"
    case .done: return "indexado"
    case .none: return "sin texto (escaneado)"
    case .failed: return "falló: \(b.textError ?? "")"
    }
}

/// Parses `x,y[,w,h]` numbers.
func parseNumbers(_ s: String, count: Int, what: String) throws -> [Double] {
    let parts = s.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == count, parts.allSatisfy({ $0?.isFinite == true }) else {
        throw LibretaError(.invalid, "\(what) no válido: \(s)")
    }
    return parts.map { $0! }
}

/// Asks «… [s/N]» on a TTY; without a TTY it is a usage error (use --yes).
func confirm(_ question: String) -> Bool {
    guard isatty(STDIN_FILENO) != 0 else {
        ErrorReporter.reportUsage("Falta confirmar", hint: "Usá --yes para confirmar sin preguntar")
    }
    Console.prompt("\(question) [s/N] ")
    let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    return answer == "s" || answer == "si" || answer == "sí" || answer == "y"
}
