import ArgumentParser
import Foundation
import LibretaCore
import LecturasCore

struct ExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Exporta un libro: .lecturas (por defecto), PDF con anotaciones, notas .libreta o la página actual.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Libro (con --all, ninguno).") var book: String?
    @Option(name: .shortAndLong, help: "Archivo de salida (con --all, una carpeta).") var output: String?
    @Flag(name: .long, help: "Con .lecturas: toda la biblioteca, un archivo por libro en la carpeta -o. Con --notes: todas las hojas.") var all = false
    @Flag(name: .long, help: "PDF con anotaciones.") var annotated = false
    @Flag(name: .long, help: "Con --annotated: sumar las hojas de notas sobre su página.") var sheets = false
    @Flag(name: .long, help: "Notas como .libreta (todas las hojas con contenido; Libreta saltea las que ya tiene).") var notes = false
    @Option(name: .long, help: "Con --notes o --notes-pdf: solo esta hoja (repetible).") var sheet: [String] = []
    @Flag(name: .long, help: "Con --notes: enviar otra copia (llegan como páginas nuevas).") var copy = false
    @Flag(name: .customLong("notes-pdf"), help: "Notas como PDF.") var notesPDF = false
    @Flag(name: .customLong("no-record"), help: "No registrar el envío.") var noRecord = false
    @Option(name: .long, help: "Una página del libro como .libreta (PDF).") var page: Int?
    @Option(name: .long, help: "EPUB: la página de pantalla como .libreta, desde un PNG de la página (como «Enviar página actual»).") var image: String?
    @Option(name: .long, help: "Con --image: ancho,alto en puntos (por defecto, los píxeles del PNG / 2).") var size: String?

    func run() throws {
        let ctx = CLIContext(common)
        let library = try ctx.openForWrite()
        let kinds = [annotated, notes, notesPDF, page != nil || image != nil].filter { $0 }.count
        guard kinds <= 1, page == nil || image == nil else {
            throw ValidationError("Elegí un solo tipo: --annotated, --notes, --notes-pdf, --page o --image")
        }
        guard size == nil || image != nil else { throw ValidationError("--size va con --image") }
        if all && kinds == 0 {
            guard book == nil, let output else { throw ValidationError("Uso: lecturas export --all -o <carpeta>") }
            let dir = URL(fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
            do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
                throw LibretaError(.io, "No se puede crear \(dir.path): \(SystemErrorText.spanish(error))")
            }
            var items: [JSONValue] = []
            var used = Set<String>()
            for b in try library.books(sort: .titulo) {
                if Interrupt.isSet { throw ExitCode(130) }
                var name = (b.fileName as NSString).deletingPathExtension + ".lecturas"
                var n = 1
                while used.contains(TextKey.fileNameKey(name)) { name = FileNaming.numbered((b.fileName as NSString).deletingPathExtension + ".lecturas", n); n += 1 }
                used.insert(TextKey.fileNameKey(name))
                let url = dir.appendingPathComponent(name)
                let r = try LecturasArchive.export(library, bookId: b.id, to: url, isCancelled: { Interrupt.isSet })
                items.append(.object(["path": .string(url.path), "format": .string("lecturas"), "bytes": .int64(r.bytes), "sha256": .string(r.sha256)]))
            }
            ctx.emit(json: .object(["path": .string(dir.path), "format": .string("lecturas"), "items": .int(items.count), "files": .array(items)]),
                     text: "\(items.count) libros exportados a \(dir.path)")
            return
        }
        guard let book else { throw ValidationError("Falta el libro") }
        let b = try BookRef.resolve(library, book)
        let stem = (b.fileName as NSString).deletingPathExtension
        func out(_ suffix: String) -> URL {
            URL(fileURLWithPath: ((output ?? "\(stem)\(suffix)") as NSString).expandingTildeInPath)
        }
        let result: (url: URL, format: String, bytes: Int64, sha256: String, items: Int?)
        if annotated {
            guard b.format == .pdf else { throw LibretaError(.invalid, "Solo los PDF se exportan con anotaciones") }
            let p = try AnnotatedPDF.write(library, bookId: b.id, to: out(" (anotado).pdf"), includeSheets: sheets)
            result = (p.url, "pdf", p.bytes, p.sha256, p.items)
        } else if notes || page != nil || image != nil {
            let scope: LibretaPackage.Scope
            if let page {
                guard b.format == .pdf else {
                    throw LibretaError(.invalid, "Un EPUB no tiene páginas fijas: su página actual es una imagen de la pantalla",
                                       hint: "lecturas export <libro> --image <página.png> [--size ancho,alto]")
                }
                scope = .page(page)
            } else if let image {
                scope = try Self.imageScope(image, size: size)
            } else if !sheet.isEmpty { scope = copy ? .copies(sheet) : .sheets(sheet) } else { scope = all || copy ? .all : .changed }
            let p = try LibretaPackage.export(library, bookId: b.id, scope: scope, to: out(".libreta"), record: !noRecord, channel: .cli)
            result = (p.url, "libreta", p.bytes, p.sha256, p.items)
        } else if notesPDF {
            let p = try NotesPDF.write(library, bookId: b.id, sheets: sheet.isEmpty ? nil : sheet, to: out(" (notas).pdf"))
            result = (p.url, "pdf", p.bytes, p.sha256, p.items)
        } else {
            let url = out(".lecturas")
            let r = try LecturasArchive.export(library, bookId: b.id, to: url, isCancelled: { Interrupt.isSet })
            result = (url, "lecturas", r.bytes, r.sha256, nil)
        }
        var o: [String: JSONValue] = ["path": .string(result.url.path), "format": .string(result.format), "bytes": .int64(result.bytes),
                                      "sha256": .string(result.sha256)]
        if let n = result.items { o["items"] = .int(n) }
        ctx.emit(json: .object(o), text: "Exportado: \(result.url.path) (\(humanBytes(result.bytes)))")
    }
}

extension ExportCommand {
    /// `--image <png> [--size w,h]`: LibretaPackage's `.image` scope (D41; EPUB «Enviar página actual»). Without
    /// `--size`, the PNG is taken as a 2× capture (points = pixels / 2), as the app makes it.
    static func imageScope(_ path: String, size: String?) throws -> LibretaPackage.Scope {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let png: Data
        do { png = try Data(contentsOf: url) } catch {
            throw LibretaError(.io, "No se puede leer \(url.lastPathComponent): \(SystemErrorText.spanish(error))")
        }
        guard png.count >= 24, png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw LibretaError(.invalid, "La imagen de la página no es PNG") }
        if let size {
            let n = try parseNumbers(size, count: 2, what: "Tamaño")
            return .image(png: png, width: n[0], height: n[1])
        }
        func be32(_ at: Int) -> Double { Double(png[at..<(at + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }) }
        return .image(png: png, width: be32(16) / 2, height: be32(20) / 2)
    }
}

struct ImportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "import", abstract: "Importa archivos .lecturas.")
    @OptionGroup var common: CommonOptions
    @Argument(help: "Archivos .lecturas.") var paths: [String]
    @Flag(name: .long, help: "Si el libro ya está, sumar sus anotaciones y notas.") var merge = false
    @Option(name: .long, help: "now (indexa el texto de los libros nuevos antes de salir, como add) o later.") var index: String = "now"

    func run() throws {
        let ctx = CLIContext(common)
        guard index == "now" || index == "later" else { throw ValidationError("--index tiene que ser now o later") }
        let library = try ctx.open()
        let indexer = index == "now" ? Indexer(library: library, owner: Indexer.cliOwner()) : nil
        try indexer?.releaseStaleClaims()
        var results: [JSONValue] = []
        var lines: [String] = []
        var bad = 0
        var lastError: LibretaError?
        for p in paths {
            if Interrupt.isSet { break }
            let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            do {
                let r = try LecturasArchive.importArchive(library, from: url, merge: merge, isCancelled: { Interrupt.isSet })
                var book = r.book
                // A new book's text is indexed here, like `add --index now` (an archive carries no index).
                if let indexer, r.outcome == .imported, book.textState == .pending, !Interrupt.isSet {
                    // The import stands even if indexing fails (the book stays `pending`/`failed`; `lecturas index` retries).
                    if (try? indexer.claim(book.id)) == true { try? indexer.index(book.id, isCancelled: { Interrupt.isSet }) }
                    book = (try? library.book(id: book.id)) ?? nil ?? book
                }
                results.append(.object(["path": .string(url.path), "status": .string(r.outcome.rawValue), "book": book.json]))
                lines.append("\(url.lastPathComponent): \(r.outcome == .imported ? "importado" : "sumado") · \(r.book.title)")
            } catch let e as LibretaError {
                bad += 1
                lastError = e
                let status = e.code == .conflict ? "conflict" : "failed"
                var err: [String: JSONValue] = ["code": .string(e.code.rawValue), "message": .string(e.message)]
                if let h = e.hint { err["hint"] = .string(h) }
                results.append(.object(["path": .string(url.path), "status": .string(status), "error": .object(err)]))
                lines.append("\(url.lastPathComponent): \(e.message)" + (e.hint.map { " (\($0))" } ?? ""))
            }
        }
        // With --json the results document is always printed (a single failure too: its error, hint included, is in
        // it and again on stderr); without it a single failure is reported as the error alone.
        let singleFailure = paths.count == 1 && bad == 1
        if (common.json || !singleFailure) && (!Interrupt.isSet || !results.isEmpty) {
            ctx.emit(json: .object(["results": .array(results)]), text: lines.joined(separator: "\n"))
        }
        if Interrupt.isSet { throw ExitCode(130) }
        if bad > 0 {
            if paths.count > 1 { throw ExitCode(ErrorReporter.partialExitCode) }
            if let e = lastError { ErrorReporter.report(e) }
        }
    }
}
