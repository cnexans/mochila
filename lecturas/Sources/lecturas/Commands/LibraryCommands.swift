import CoreGraphics
import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

struct AddCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add", abstract: "Carga libros (archivos o carpetas).")
    @OptionGroup var common: CommonOptions
    @Flag(help: "Reconocer páginas escaneadas y organizar libros nuevos sin conexión.") var offline = false
    @Argument(help: "Archivos PDF/EPUB o carpetas.") var paths: [String]
    @Option(name: .long, help: "Categoría de los libros nuevos.") var category: String?
    @Option(name: .long, help: "Etiqueta (repetible).") var tag: [String] = []
    @Option(name: .long, help: "now (indexa el texto antes de salir) o later.") var index: String = "now"

    func run() throws {
        let ctx = CLIContext(common)
        guard index == "now" || index == "later" else { throw ValidationError("--index tiene que ser now o later") }
        let library = try ctx.open()
        var options = ImportOptions(tags: tag, organizeOffline: offline)
        if let category { options.categoryId = try library.requireCategory(category).id }
        let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        // Progress only on a terminal, on one line rewritten in place and cleared at the end: the table below is the
        // one list of files (review round 2: every file was printed twice).
        let live = !common.json && isatty(STDERR_FILENO) != 0
        var done = 0
        let results = Importer.run(library, paths: urls, options: options, progress: { _, r in
            guard live, r.status != .loading else { return }
            done += 1
            Console.errLine("Cargando \(done) · \((r.path as NSString).lastPathComponent): \(r.label)")
        }, isCancelled: { Interrupt.isSet })
        if live { Console.errLine(nil) }
        var final = results
        if index == "now" && !Interrupt.isSet {
            let indexer = Indexer(library: library, owner: Indexer.cliOwner(), recognizeScans: offline)
            try indexer.releaseStaleClaims()
            for (i, r) in results.enumerated() where r.status == .added {
                guard let id = r.book?.id, !Interrupt.isSet else { continue }
                if try indexer.claim(id) { try indexer.index(id, isCancelled: { Interrupt.isSet }) }
                final[i].book = try library.book(id: id)
            }
        }
        let s = ImportSummary(final)
        let j: JSONValue = .object(["results": .array(final.map(\.json)), "added": .int(s.added), "skipped": .int(s.skipped),
                                    "rejected": .int(s.rejected), "failed": .int(s.failed), "cancelled": .int(s.cancelled)])
        ctx.emit(json: j, text: table(final.map { [($0.path as NSString).lastPathComponent, $0.label, $0.book?.id ?? ""] }) + "\n" + s.header)
        if Interrupt.isSet { throw ExitCode(130) }
        if s.failed + s.rejected > 0 && final.count > 1 { throw ExitCode(ErrorReporter.partialExitCode) }
        if s.failed + s.rejected > 0, let e = final.first(where: { $0.status == .failed || $0.status == .rejected })?.error {
            ErrorReporter.report(e)
        }
    }
}

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "Lista los libros.")
    @OptionGroup var common: CommonOptions
    @OptionGroup var filters: FilterOptions
    @Option(name: .long, help: "titulo, autor, anio, agregado, leido o paginas.") var sort: String = "agregado"
    @Flag(name: .long, help: "Orden inverso.") var reverse = false
    @Option(name: .long, help: "Máximo de libros.") var limit: Int?

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        // «título», «Año», «leído», «páginas» as well (accents and case ignored; «año» → anio).
        let folded = TextKey.lower(sort).folding(options: .diacriticInsensitive, locale: Locale(identifier: "es")).trimmingCharacters(in: .whitespaces)
        guard let s = BookSort(rawValue: folded == "ano" ? "anio" : folded) else {
            throw LibretaError(.invalid, "Orden no válido: «\(sort)»", hint: "Usá titulo, autor, anio, agregado, leido o paginas")
        }
        let books = try library.books(filter: try filters.filter(library), sort: s, reverse: reverse, limit: limit)
        ctx.emit(json: .object(["books": .array(books.map(\.json))]),
                 text: books.isEmpty ? "No hay libros." : table(books.map(bookLine)) + "\n\(books.count) \(books.count == 1 ? "libro" : "libros")")
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Muestra la ficha de un libro y sus anotaciones.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Libro: id, prefijo del id o parte del título.") var book: String
    @Flag(name: .long, help: "Incluye el índice completo del libro (esquema del PDF o nav/NCX del EPUB).") var toc = false

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        let b = try BookRef.resolve(library, book)
        let outline = toc ? try BookOutline.read(library: library, bookId: b.id) : nil
        let bookmarks = try library.bookmarks(bookId: b.id)
        let highlights = try library.highlights(bookId: b.id)
        let stickies = try library.stickyNotes(bookId: b.id)
        let sheets = try library.sheets(bookId: b.id)
        let markers = try library.markerStrokeCount(bookId: b.id)
        var progress: JSONValue = .null
        if let p = b.progress {
            progress = .object(["locator": p.locator.json, "fraction": .number(p.fraction), "page": .optionalInt(p.page),
                                "chapter": .optionalString(p.chapter), "updatedAt": .int64(p.updatedAt), "finishedAt": .optionalInt64(p.finishedAt)])
        }
        let sheetJSON: [JSONValue] = sheets.map { s in
            var o = s.json.objectValue ?? [:]
            o["elements"] = .int(NotesNotebook.elementCount(library, pageId: s.pageId))
            o["sent"] = .string(NotesNotebook.sendState(library, pageId: s.pageId).rawValue)
            return .object(o)
        }
        let j: JSONValue = .object(["book": b.json, "progress": progress, "bookmarks": .array(bookmarks.map(\.json)),
                                    "highlights": .array(highlights.map(\.json)), "markerStrokes": .int(markers),
                                    "stickyNotes": .array(stickies.map(\.json)), "sheets": .array(sheetJSON), "toc": .int(b.tocCount)])
        var j2 = j
        var tocText = ""
        if let outline {
            if case .object(var o) = j2 { o["outline"] = .array(outline.map(\.json)); j2 = .object(o) }
            tocText = "\n" + outlineText(outline, ranges: b.pageLabels)
        }
        let counts = "Anotaciones: \(highlights.count) resaltados · \(markers) trazos · \(stickies.count) notas · \(bookmarks.count) marcadores · \(sheets.count) hojas"
        ctx.emit(json: j2, text: bookDetail(b) + "\n" + counts + tocText)
    }
}

/// The outline as indented lines: «Índice» then «  Título · p. 12» per entry (EPUB entries without a page; «Sin
/// destino» when the target does not resolve); «Este libro no trae índice» when empty.
func outlineText(_ entries: [OutlineEntry], ranges: JSONValue?) -> String {
    guard !entries.isEmpty else { return "Este libro no trae índice" }
    var lines = ["Índice"]
    func walk(_ list: [OutlineEntry]) {
        for e in list {
            var line = String(repeating: "  ", count: e.level) + e.title
            switch e.target {
            case .pdf(let page, _, _)?: line += " · " + Format.pageLabel(page, ranges: ranges)
            case .epub(let l)?: if case let .epub(_, _, _, p) = l { line += " · \(Int((p * 100).rounded(.down))) %" }
            case nil: line += " · Sin destino"
            }
            lines.append(line)
            walk(e.children)
        }
    }
    walk(entries)
    return lines.joined(separator: "\n")
}

struct SearchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "search", abstract: "Busca en los datos y en el texto de los libros.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Texto a buscar.") var text: String
    @Option(name: .long, help: "Máximo de resultados de texto.") var limit: Int = 200
    @Option(name: .long, help: "Solo en este libro.") var book: String?
    @Flag(name: .long, help: "Con --book: cada aparición con su posición en la página (búsqueda dentro del libro).") var hits = false
    @OptionGroup var filters: FilterOptions

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        guard limit >= 0 else { throw ValidationError("--limit no puede ser negativo") }
        let bookId = try book.map { try BookRef.resolve(library, $0).id }
        if hits {
            guard let bookId else { throw ValidationError("--hits necesita --book") }
            let found = try InBookSearch.run(library: library, bookId: bookId, query: text, limit: limit)
            let short = !SearchQueryBuilder.searchesText(SearchQueryBuilder.terms(text))
            var lines = [short ? "Escribí al menos 3 letras para buscar dentro del libro" : "Apariciones: \(found.count)"]
            lines.append(contentsOf: found.map { h in "  \(h.label ?? (h.start == nil ? "p. \(h.unit)" : "sección \(h.unit + 1)"))  \(h.text)" })
            ctx.emit(json: .object(["query": .string(text), "bookId": .string(bookId), "shortQuery": .bool(short),
                                    "hits": .array(found.map(\.json))]), text: lines.joined(separator: "\n"))
            return
        }
        let r = try Search.run(library, query: text, filter: try filters.filter(library), bookId: bookId, limit: limit)
        var lines: [String] = []
        lines.append("En los datos: \(r.metadata.count)")
        lines.append(contentsOf: r.metadata.map { "  \($0.book.id)  \($0.book.title) — \($0.book.author)  [\($0.fields.joined(separator: ", "))]" })
        lines.append("En el texto: \(r.textHeader)")
        lines.append(contentsOf: r.text.map { "  \($0.bookId)  \($0.title) · \(textHitPlace($0))  \($0.text)" })
        if !r.notes.isEmpty {
            lines.append("En tus notas: \(r.notes.count)")
            lines.append(contentsOf: r.notes.map { "  \($0.bookId)  \($0.kind)  \($0.text)" })
        }
        ctx.emit(json: r.json, text: lines.joined(separator: "\n"))
    }
}

/// Where a text hit is: «p. N» for PDFs; for EPUBs its chapter (`Format.chapterLabel`) or «sección N» (spine item, as
/// `--hits` prints them) when the book has no outline.
func textHitPlace(_ h: TextHit) -> String {
    if let p = h.page { return "p. \(p)" }
    if let c = h.chapter, !c.isEmpty { return Format.chapterLabel(c).full }
    return "sección \(h.unit + 1)"
}

struct EditCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "edit", abstract: "Corrige los datos de uno o más libros.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Libros.") var books: [String]
    @Option(name: .long) var title: String?
    @Option(name: .long) var author: String?
    @Option(name: .long, help: "Año (número) o \"\" para borrarlo.") var year: String?
    @Option(name: .long) var publisher: String?
    @Option(name: .long) var isbn: String?
    @Option(name: .long) var language: String?
    @Option(name: .long) var category: String?
    @Option(name: .customLong("add-tag")) var addTag: [String] = []
    @Option(name: .customLong("remove-tag")) var removeTag: [String] = []

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        guard !books.isEmpty else { throw ValidationError("Falta el libro") }
        var change = BookEdit()
        change.title = title; change.author = author; change.publisher = publisher; change.isbn = isbn
        change.language = language; change.category = category; change.addTags = addTag; change.removeTags = removeTag
        if let year {
            let t = year.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { change.year = .some(nil) } else {
                guard let y = Int(t) else { throw LibretaError(.invalid, "El año tiene que ser un número") }
                change.year = .some(y)
            }
        }
        let targets = try books.map { try BookRef.resolve(library, $0) }
        var results: [BookEditResult] = []
        for b in targets { results.append(try library.edit(b.id, change)) }
        for w in Set(results.flatMap(\.warnings)) { Console.err("Aviso: \(w)") }
        func one(_ r: BookEditResult) -> JSONValue {
            var o: [String: JSONValue] = ["book": r.book.json]
            if let f = r.renamedFrom { o["renamedFrom"] = .string(f) }
            if !r.warnings.isEmpty { o["warnings"] = .array(r.warnings.map(JSONValue.string)) }
            return .object(o)
        }
        let j: JSONValue = results.count == 1 ? one(results[0]) : .object(["results": .array(results.map(one))])
        ctx.emit(json: j, text: results.map { r in
            "\(r.book.id)  \(r.book.title)" + (r.renamedFrom.map { "\n  renombrado: «\($0)» → «\(r.book.fileName)»" } ?? "")
        }.joined(separator: "\n"))
    }
}

struct CoverCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "cover", abstract: "Cambia o muestra la portada de un libro.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Libro.") var book: String
    @Flag(name: .long, help: "Usar la portada generada.") var generated = false
    @Option(name: .long, help: "Color de la portada generada (verde, terracota, …, auto).") var color: String?
    @Flag(name: .customLong("author"), help: "Mostrar el autor en la portada generada.") var showAuthor = false
    @Flag(name: .customLong("no-author"), help: "No mostrar el autor.") var hideAuthor = false
    @Flag(name: .customLong("book"), help: "Usar la portada del libro.") var fromBook = false
    @Option(name: .customLong("from-page"), help: "Usar esta página del PDF como portada.") var fromPage: Int?
    @Option(name: .long, help: "Usar esta imagen como portada.") var image: String?
    @Flag(name: .long, help: "Imprimir el diseño de la portada generada.") var layout = false
    @Option(name: .long, help: "compact o full (con --layout).") var variant: String = "full"
    @Option(name: .long, help: "Dibujar la portada en este archivo PNG.") var png: String?
    @Option(name: .long, help: "Ancho del PNG en píxeles (16 a 4000; por defecto 600).") var width: Int = 600

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        var b = try BookRef.resolve(library, book)
        let modes = [generated, fromBook, fromPage != nil, image != nil].filter { $0 }.count
        guard modes <= 1 else { throw ValidationError("Elegí una sola de --generated, --book, --from-page o --image") }
        guard !(showAuthor && hideAuthor) else { throw ValidationError("--author y --no-author no van juntos") }
        if let p = fromPage { b = try library.setCover(b.id, fromPage: p) }
        if let image { b = try library.setCover(b.id, image: URL(fileURLWithPath: (image as NSString).expandingTildeInPath)) }
        var change = CoverChange()
        if generated { change.generated = true }
        if fromBook { change.generated = false }
        change.color = color
        if showAuthor { change.showAuthor = true }
        if hideAuthor { change.showAuthor = false }
        if change != CoverChange() { b = try library.setCover(b.id, change) }
        guard let v = CoverLayout.Variant(rawValue: variant) else { throw ValidationError("--variant tiene que ser full o compact") }
        guard (16...4000).contains(width) else { throw ValidationError("--width tiene que estar entre 16 y 4000") }
        var pngLine = ""
        if let png {
            let url = URL(fileURLWithPath: (png as NSString).expandingTildeInPath)
            let own = library.location.coverURL(bookId: b.id)
            let image: CGImage?
            if b.cover.mode == .book, FileManager.default.fileExists(atPath: own.path) {
                image = CoverPNG.bookImage(own, width: width)
            } else {
                image = try CoverPNG.generated(try library.coverLayout(b.id, variant: .full), width: width)
            }
            guard let image else { throw LibretaError(.io, "No se pudo dibujar la portada") }
            try CoverPNG.write(image, to: url)
            pngLine = "\nPNG: \(url.path) (\(image.width) × \(image.height))"
        }
        var o: [String: JSONValue] = ["book": b.json]
        var text = "\(b.id)  \(b.title)\nPortada: " + (b.cover.mode == .book ? "del libro" : "generada · \(CoverPalette.color(title: b.title, colorId: b.cover.color).name)")
        if layout {
            let l = try library.coverLayout(b.id, variant: v)
            o["layout"] = l.json
            text += "\n" + CanonicalJSON.string(l.json)
        }
        ctx.emit(json: .object(o), text: text + pngLine)
    }
}

struct RemoveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Elimina un libro con sus anotaciones y notas.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Libro.") var book: String
    @Flag(name: .long, help: "No preguntar.") var yes = false

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        let b = try BookRef.resolve(library, book)
        if !yes && !confirm("¿Eliminar «\(b.title)» y sus anotaciones?") { throw LibretaErrorCancelled.error }
        let removed = try library.remove(b.id)
        ctx.emit(json: .object(["removed": .object(["id": .string(removed.id), "title": .string(removed.title)])]),
                 text: "Eliminado: \(removed.title)")
    }
}

enum LibretaErrorCancelled {
    static let error = LibretaError(.conflict, "Cancelado")
}

struct CheckCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "check", abstract: "Revisa la biblioteca.")
    @OptionGroup var common: CommonOptions
    @Flag(name: .long, help: "Volver a calcular el sha256 de cada archivo.") var deep = false
    @Flag(name: .long, help: "Arreglar lo que se pueda.") var repair = false

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        let problems = try library.check(deep: deep, repair: repair)
        let ok = problems.isEmpty
        ctx.emit(json: .object(["ok": .bool(ok), "problems": .array(problems.map(\.json))]),
                 text: ok ? "La biblioteca está bien." : problems.map { "\(CheckProblem.kindLabel($0.kind)): \($0.message)" + ($0.bookId.map { " (\($0))" } ?? "") }.joined(separator: "\n"))
        if !ok && !repair { throw ExitCode(1) }
    }
}

struct IndexCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "index", abstract: "Indexa el texto de los libros pendientes.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Libro (sin libro: todos los pendientes con --all).") var book: String?
    @Flag(name: .long, help: "Todos los libros pendientes.") var all = false
    @Flag(name: .long, help: "Volver a indexar el libro aunque ya esté indexado.") var again = false

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.open()
        let indexer = Indexer(library: library, owner: Indexer.cliOwner())
        try indexer.releaseStaleClaims()
        var ids: [String] = []
        if let book {
            let b = try BookRef.resolve(library, book)
            if again || b.textState == .failed { try indexer.requeue(b.id) }
            if try indexer.claim(b.id) { try indexer.index(b.id, isCancelled: { Interrupt.isSet }) }
            ids = [b.id]
        } else if all {
            ids = try indexer.runAll(progress: { id, done, total in
                if !common.json && done == total { Console.err("\(id): \(total) unidades") }
            }, isCancelled: { Interrupt.isSet })
        } else {
            throw ValidationError("Indicá un libro o --all")
        }
        let books = try ids.compactMap { try library.book(id: $0) }
        ctx.emit(json: .object(["books": .array(books.map(\.json))]),
                 text: books.isEmpty ? "No había libros pendientes." : table(books.map { [$0.id, $0.title, textLabel($0)] }))
        if Interrupt.isSet { throw ExitCode(130) }
    }
}
