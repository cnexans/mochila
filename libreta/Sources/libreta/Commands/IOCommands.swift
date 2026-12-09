import ArgumentParser
import Foundation
import LibretaCore

struct ImportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "import", abstract: "Import a .libreta file (or a PDF) as a new notebook.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "File: .libreta or .pdf.") var file: String
    @Option(help: "Destination folder (id or title).") var folder: String?

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let url = URL(fileURLWithPath: file)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw LibretaError(.io, "No se puede leer \(file)")
        }
        let folderId = try folder.map { try store.resolveFolder($0).id }
        // PDF by content, or by extension (so a damaged .pdf gets the PDF error, not the .libreta one).
        if AssetInspector.mimeType(ofFile: url) == "application/pdf" || url.pathExtension.lowercased() == "pdf" {
            // Mapped: a PDF may be hundreds of MB.
            let data: Data
            do { data = try Data(contentsOf: url, options: .alwaysMapped) } catch {
                throw LibretaError(.io, "No se puede leer \(file): \(error.localizedDescription)")
            }
            let r = try store.importPDF(data, fileName: url.lastPathComponent, folderId: folderId)
            ctx.emit(json: .object(["notebook": r.notebook.json, "pageCount": .int(r.pages.count)]),
                     text: "PDF importado: \(r.notebook.title)  \(r.notebook.id) · \(r.pages.count) páginas")
            return
        }
        // Streamed: carried assets are decoded into the library, never held in memory.
        let r = try store.importNotebook(fileURL: url, folderId: folderId)
        ctx.emit(json: .object(["notebook": r.notebook.json, "pageCount": .int(r.pageCount), "elementCount": .int(r.elementCount),
                                "assetCount": .int(r.assetCount)]),
                 text: "Libreta importada: \(r.notebook.title)  \(r.notebook.id) · \(r.pageCount) páginas")
    }
}

struct ExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export", abstract: "Export a notebook as .libreta, PDF (pages or a range) or a page as PNG/JPEG.",
        discussion: """
        Formats: --format libreta|pdf|png|jpeg, or the shortcuts --pdf, --png, --jpeg.
        PDF: every live page, or --page N, or --pages 2-5,8. PNG/JPEG: one page (--page, default 1) at --scale px per pt.
        """)

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(name: .shortAndLong, help: "Output file ('-' = stdout). Default: <title>.<format> in the current directory.")
    var output: String?
    @Option(help: "Format: libreta, pdf, png, jpeg.") var format: String?
    @Flag(help: "Same as --format pdf.") var pdf = false
    @Flag(help: "Same as --format png.") var png = false
    @Flag(help: "Same as --format jpeg.") var jpeg = false
    @Option(help: "png/jpeg: page number (default 1); pdf: only this page.") var page: Int?
    @Option(help: "pdf: page numbers and ranges, e.g. 1-3,7.") var pages: String?
    @Option(help: "png/jpeg: pixels per point.") var scale: Double = 2

    func run() throws {
        let shortcuts = [(pdf, "pdf"), (png, "png"), (jpeg, "jpeg")].filter(\.0).map(\.1)
        if shortcuts.count > 1 || (!shortcuts.isEmpty && format != nil && format != shortcuts.first) {
            throw ValidationError("Elige un solo formato")
        }
        let format = shortcuts.first ?? format ?? "libreta"
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook, includeTrash: true)
        let target = output ?? Self.defaultFileName(n.title, ext: format == "jpg" ? "jpeg" : format)
        let data: Data
        switch format {
        case "libreta" where target != "-":
            // Streamed to the file (assets encoded in chunks).
            try store.exportNotebook(n.id, to: URL(fileURLWithPath: target))
            let size = (try? FileManager.default.attributesOfItem(atPath: target)[.size] as? Int) ?? 0
            ctx.emit(json: .object(["file": .string(target), "bytes": .int(size), "notebookId": .string(n.id)]),
                     text: "Exportado: \(target) (\(size) bytes)")
            return
        case "libreta":
            data = try store.exportNotebook(n.id)
        case "pdf":
            if page != nil && pages != nil { throw ValidationError("Usa --page o --pages, no ambos") }
            var ids: [String]?
            if let page { ids = [try store.resolvePage(notebook: n, number: page).id] }
            if let pages {
                ids = try Self.pageNumbers(pages, count: try store.pageCount(notebookId: n.id))
                    .map { try store.resolvePage(notebook: n, number: $0).id }
            }
            data = try PDFExporter.export(store: store, notebookId: n.id, pageIds: ids)
        case "png", "jpeg", "jpg":
            guard scale.isFinite, scale > 0, scale <= 16 else { throw LibretaError(.invalid, "Escala no válida: \(scale) (0–16)") }
            data = try PageImageExporter.export(store: store, pageId: try store.resolvePage(notebook: n, number: page ?? 1).id,
                                                format: format == "png" ? .png : .jpeg, scale: scale)
        default:
            throw LibretaError(.invalid, "Formato no válido: \(format) (libreta, pdf, png, jpeg)")
        }
        if target == "-" {
            Console.outData(data)
            return
        }
        do { try data.write(to: URL(fileURLWithPath: target), options: .atomic) } catch {
            throw LibretaError(.io, "No se puede escribir \(target): \(error.localizedDescription)")
        }
        ctx.emit(json: .object(["file": .string(target), "bytes": .int(data.count), "notebookId": .string(n.id)]),
                 text: "Exportado: \(target) (\(data.count) bytes)")
    }

    /// `1-3,7` → [1, 2, 3, 7] (sorted, unique, each within 1…count).
    static func pageNumbers(_ spec: String, count: Int) throws -> [Int] {
        var out = Set<Int>()
        for part in spec.split(separator: ",") {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard (1...2).contains(bounds.count), bounds.allSatisfy({ $0 != nil }) else {
                throw LibretaError(.invalid, "Rango de páginas no válido: \(spec)")
            }
            let a = bounds[0]!, b = bounds.last!!
            guard a >= 1, b >= a, b <= count else {
                throw LibretaError(.invalid, "Rango de páginas no válido: \(spec) (la libreta tiene \(count) páginas)")
            }
            out.formUnion(a...b)
        }
        guard !out.isEmpty else { throw LibretaError(.invalid, "Rango de páginas no válido: \(spec)") }
        return out.sorted()
    }

    /// File-system-safe name from a title.
    static func defaultFileName(_ title: String, ext: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = title.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
        return (cleaned.isEmpty ? "libreta" : cleaned) + "." + ext
    }
}
