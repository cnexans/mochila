import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

/// `lecturas annotate <libro> <kind> …` (tests and scripts, like Libreta's `new`). Most kinds call the Notes/ stubs.
struct AnnotateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "annotate", abstract: "Crea anotaciones (para pruebas y scripts).",
        subcommands: [HighlightSub.self, BookmarkSub.self, StickySub.self, MarkerSub.self, SheetSub.self, DeleteSub.self, ProgressSub.self])

    /// The SPEC writes `lecturas annotate <libro> highlight --page N …` (book first); the parser wants the kind first
    /// (`annotate highlight <libro> …`). Both orders are accepted: a book given before a kind is moved after it
    /// (Implementation decisions, review round 2).
    static func normalizedArguments(_ args: [String]) -> [String] {
        guard let i = args.firstIndex(where: { !$0.hasPrefix("-") }), args[i] == "annotate", i + 1 < args.count else { return args }
        // `annotate help [<kind>]` → `help annotate [<kind>]` (ArgumentParser's help is a root subcommand).
        if args[i + 1] == "help" {
            var out = args
            out[i] = "help"; out[i + 1] = "annotate"
            return out
        }
        guard i + 2 < args.count else { return args }
        let kinds = Set(configuration.subcommands.map { $0._commandName })
        let first = args[i + 1], second = args[i + 2]
        guard !first.hasPrefix("-"), !kinds.contains(first), kinds.contains(second) else { return args }
        var out = args
        out[i + 1] = second
        out[i + 2] = first
        return out
    }

    struct Target: ParsableArguments {
        @Argument(help: "Libro.") var book: String
        @Option(name: .long, help: "Página (PDF, desde 1).") var page: Int?
        @Option(name: .long, help: "Ítem del índice de lectura (EPUB, desde 0).") var spine: Int?
        @Option(name: .long, help: "Posición dentro del ítem (EPUB).") var offset: Int?

        func locator(_ b: Book) throws -> Locator {
            if b.format == .pdf {
                guard let page, (1...b.pageCount).contains(page) else { throw LibretaError(.invalid, "Falta --page entre 1 y \(b.pageCount)") }
                return .pdf(page: page, y: 0)
            }
            guard let spine, spine >= 0 else { throw LibretaError(.invalid, "Falta --spine (EPUB)") }
            return .epub(spine: spine, path: [], offset: max(0, offset ?? 0), progression: 0)
        }

        /// An EPUB position from `--spine` (0-based, in the indexed spine) and `--offset` (UTF-16 offset in the item's
        /// body text, clamped): the deepest element there and its global progression, as the reader stores them.
        func epubLocator(_ library: Library, _ b: Book) throws -> (book: EPUBBook, locator: Locator) {
            guard b.format == .epub else { throw LibretaError(.invalid, "«\(b.title)» no es un EPUB") }
            let epub = try EPUBBook(library: library, bookId: b.id)
            guard let spine, spine >= 0, spine < epub.spine.count else {
                throw LibretaError(.invalid, "Falta --spine entre 0 y \(max(0, epub.spine.count - 1))")
            }
            guard (offset ?? 0) >= 0 else { throw LibretaError(.invalid, "--offset no puede ser negativo") }
            return (epub, epub.locator(spine: spine, bodyOffset: offset ?? 0))
        }

        func pdfPage(_ b: Book) throws -> Int {
            guard b.format == .pdf else { throw LibretaError(.invalid, "Por ahora esta anotación es solo para PDF") }
            guard let page, (1...b.pageCount).contains(page) else { throw LibretaError(.invalid, "Falta --page entre 1 y \(b.pageCount)") }
            return page
        }
    }

    static func color(_ s: String) throws -> AnnotationColor {
        guard let c = AnnotationColor(rawValue: s) else { throw LibretaError(.invalid, "Color no válido: \(s)", hint: "yellow, green, blue o pink") }
        return c
    }

    struct HighlightSub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "highlight", abstract: "Resalta una frase (--text) o un rectángulo (--rect x,y,w,h).")
        @OptionGroup var common: CommonOptions
        @OptionGroup var target: Target
        @Option(name: .long) var text: String?
        @Option(name: .long) var rect: String?
        @Option(name: .long) var color: String = "yellow"
        @Option(name: .long) var note: String = ""

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let b = try BookRef.resolve(library, target.book)
            let c = try AnnotateCommand.color(color)
            let h: Highlight
            if b.format == .epub {
                // EPUB: the first occurrence of --text in spine item --spine at or after --offset (body text, UTF-16).
                guard rect == nil else { throw ValidationError("--rect es solo para PDF") }
                guard let text, !text.isEmpty else { throw ValidationError("Falta --text") }
                let (epub, _) = try target.epubLocator(library, b)
                let spine = target.spine ?? 0
                let doc = epub.document(spine)
                let body = doc.textMap.text as NSString
                let from = min(max(0, target.offset ?? 0), body.length)
                let found = body.range(of: text, options: [], range: NSRange(location: from, length: body.length - from))
                guard found.location != NSNotFound,
                      let anchor = HighlightAnchor.epub(spine: spine, document: doc, range: found.location..<(found.location + found.length)) else {
                    throw LibretaError(.notFound, "No está «\(text)» en la sección \(spine + 1)")
                }
                var progression = 0.0
                if case let .epub(_, _, _, p) = epub.locator(spine: spine, bodyOffset: found.location) { progression = p }
                h = try Annotations.addHighlight(library, bookId: b.id, anchor: anchor, text: "", color: c, note: note,
                                                 progression: progression, textMap: doc.textMap)
                ctx.emit(json: .object(["highlight": h.json]), text: "Resaltado \(h.id)")
                return
            }
            let page = try target.pdfPage(b)
            if let rect {
                let r = try parseNumbers(rect, count: 4, what: "Rectángulo")
                h = try Annotations.addHighlight(library, bookId: b.id, anchor: .pdfRect(page: page, rect: r), text: "", color: c, note: note)
            } else if let text {
                h = try Annotations.addHighlight(library, bookId: b.id, page: page, text: text, color: c, note: note)
            } else { throw ValidationError("Falta --text o --rect") }
            ctx.emit(json: .object(["highlight": h.json]), text: "Resaltado \(h.id)")
        }
    }

    struct BookmarkSub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "bookmark", abstract: "Agrega un marcador.")
        @OptionGroup var common: CommonOptions
        @OptionGroup var target: Target
        @Option(name: .long) var name: String = ""

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let b = try BookRef.resolve(library, target.book)
            let m = try Annotations.addBookmark(library, bookId: b.id, locator: try target.locator(b), name: name)
            ctx.emit(json: .object(["bookmark": m.json]), text: "Marcador \(m.id)")
        }
    }

    struct StickySub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "sticky", abstract: "Agrega una nota adhesiva.")
        @OptionGroup var common: CommonOptions
        @OptionGroup var target: Target
        @Option(name: .long, help: "x,y en la página.") var at: String = "36,36"
        @Option(name: .long) var text: String = ""
        @Option(name: .long) var color: String = "yellow"

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let b = try BookRef.resolve(library, target.book)
            let n: StickyNote
            if b.format == .epub {
                // EPUB: at --spine / --offset (the icon sits in the right margin at that line).
                n = try Annotations.addStickyNote(library, bookId: b.id, at: try target.epubLocator(library, b).locator, text: text,
                                                  color: try AnnotateCommand.color(color))
            } else {
                let p = try parseNumbers(at, count: 2, what: "Punto")
                n = try Annotations.addStickyNote(library, bookId: b.id, page: try target.pdfPage(b), at: (p[0], p[1]), text: text,
                                                  color: try AnnotateCommand.color(color))
            }
            ctx.emit(json: .object(["stickyNote": n.json]), text: "Nota \(n.id)")
        }
    }

    struct MarkerSub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "marker", abstract: "Agrega trazos de marcador al azar.")
        @OptionGroup var common: CommonOptions
        @OptionGroup var target: Target
        @Option(name: .long) var random: Int = 1
        @Option(name: .long) var seed: UInt64 = 1

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let b = try BookRef.resolve(library, target.book)
            let s = try Annotations.addMarkerStrokes(library, bookId: b.id, page: try target.pdfPage(b), randomCount: random, seed: seed)
            ctx.emit(json: .object(["markerStrokes": .array(s.map(\.json))]), text: "\(s.count) trazos")
        }
    }

    struct SheetSub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "sheet", abstract: "Crea una hoja de notas.")
        @OptionGroup var common: CommonOptions
        @OptionGroup var target: Target
        @Option(name: .long) var paper: String = "rayado"
        @Option(name: .long) var text: String?
        @Option(name: .long) var random: Int = 0
        @Option(name: .long) var seed: UInt64 = 1
        @Flag(name: .customLong("no-reference"), help: "Hoja sin referencia.") var noReference = false

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let b = try BookRef.resolve(library, target.book)
            guard let p = NotesNotebook.Paper(rawValue: paper) else { throw LibretaError(.invalid, "Papel no válido: \(paper)", hint: "rayado, cuadriculado o liso") }
            let ref: SheetReference?
            if noReference { ref = nil } else if b.format == .pdf {
                ref = .pdf(page: try target.pdfPage(b), pageLabels: b.pageLabels)
            } else {
                ref = try SheetReference.epub(library, bookId: b.id, locator: try target.locator(b))
            }
            let s = try NotesNotebook.createSheet(library, bookId: b.id, reference: ref, paper: p, text: text, randomStrokes: random, seed: seed)
            ctx.emit(json: .object(["sheet": s.json]), text: "Hoja \(s.pageId)")
        }
    }

    struct DeleteSub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Borra una anotación o una hoja por id.")
        @OptionGroup var common: CommonOptions
        @Argument(help: "Id del resaltado, marcador, nota, trazo u hoja.") var id: String

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let kind: String
            if (try? Annotations.requireHighlight(library, id)) != nil {
                try Annotations.deleteHighlight(library, id: id); kind = "highlight"
            } else if (try? Annotations.requireBookmark(library, id)) != nil {
                try Annotations.deleteBookmark(library, id: id); kind = "bookmark"
            } else if (try? Annotations.requireStickyNote(library, id)) != nil {
                try Annotations.deleteStickyNote(library, id: id); kind = "sticky"
            } else if (try? NotesNotebook.requireSheet(library, id)) != nil {
                let s = try NotesNotebook.requireSheet(library, id)
                try NotesNotebook.deleteSheet(library, pageId: id)
                try NotesNotebook.purgeDeleted(library, bookId: s.bookId)
                kind = "sheet"
            } else {
                try Annotations.deleteMarkerStrokes(library, ids: [id]); kind = "marker"
            }
            ctx.emit(json: .object(["deleted": .string(id), "kind": .string(kind)]), text: "Borrado: \(id)")
        }
    }

    struct ProgressSub: ParsableCommand {
        static let configuration = CommandConfiguration(commandName: "progress", abstract: "Guarda la posición de lectura.")
        @OptionGroup var common: CommonOptions
        @Argument(help: "Libro.") var book: String
        @Option(name: .long) var page: Int?
        @Option(name: .long, help: "Ítem del índice de lectura (EPUB, desde 0).") var spine: Int?
        @Option(name: .long, help: "Con --spine: posición dentro del ítem (EPUB).") var offset: Int?
        @Option(name: .long, help: "Posición como JSON.") var locator: String?
        @Flag(name: .long, help: "Marcar como terminado.") var finished = false
        @Flag(name: .customLong("not-finished"), help: "Quitar «terminado».") var notFinished = false

        func run() throws {
            let ctx = CLIContext(common)
            let library = try ctx.openForWrite()
            let b = try BookRef.resolve(library, book)
            if let page {
                guard b.format == .pdf, (1...b.pageCount).contains(page) else { throw LibretaError(.invalid, "La página tiene que estar entre 1 y \(b.pageCount)") }
                try library.setProgress(b.id, locator: .pdf(page: page, y: 0))
            } else if spine != nil {
                let target = try Target.parse([b.id] + ["--spine", String(spine ?? 0)] + (offset.map { ["--offset", String($0)] } ?? []))
                let (epub, loc) = try target.epubLocator(library, b)
                // The chapter the reader would store with it (D27).
                let chapter = BookOutline.chapter((try? epub.outline()) ?? [], at: loc)?.title
                try library.setProgress(b.id, locator: loc, chapter: chapter)
            } else if let locator {
                try library.setProgress(b.id, locator: try Locator(jsonText: locator))
            } else if !finished && !notFinished {
                throw ValidationError("Falta --page, --spine, --locator o --finished")
            }
            if finished || notFinished { try library.setFinished(b.id, finished) }
            let nb = try library.requireBook(b.id)
            ctx.emit(json: .object(["book": nb.json]), text: "\(nb.title): \(Int(((nb.progress?.fraction ?? 0) * 100).rounded())) %" + (nb.progress?.finished == true ? " · terminado" : ""))
        }
    }
}
