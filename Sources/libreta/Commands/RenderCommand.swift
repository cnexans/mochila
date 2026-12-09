import ArgumentParser
import Foundation
import LibretaCore

/// `libreta render`: a page (or the notebook's cover) as PNG/JPEG, or its display list as JSON. Used by golden image
/// tests and to look at what the core draws.
struct RenderCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "render",
        abstract: "Render a page (or the cover) to PNG/JPEG, or print its display list with --json.",
        discussion: """
        Without -o and with --json, prints {pageId, width, height, background, itemCount, layers} (the display list; \
        --items adds every item, rounded to 0.01 pt). With -o, writes the image and prints {file, bytes, width, height}.
        """)

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Page number (default 1).") var page: Int = 1
    @Option(name: .shortAndLong, help: "Output image file.") var output: String?
    @Option(help: "Pixels per point.") var scale: Double = 2
    @Flag(help: "PNG output (default).") var png = false
    @Flag(help: "JPEG output (quality 0.9).") var jpeg = false
    @Flag(help: "Render the notebook's cover instead of a page.") var cover = false
    @Option(help: "Cover width in points (with --cover).") var coverWidth: Double = 190
    @Flag(help: "With --json: include every display item.") var items = false

    func run() throws {
        if png && jpeg { throw ValidationError("--png y --jpeg son excluyentes") }
        guard scale.isFinite, scale > 0, scale <= 16 else { throw LibretaError(.invalid, "Escala no válida: \(scale) (0–16)") }
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook, includeTrash: true)
        let list: DisplayList
        var pageId: String?
        if cover {
            guard coverWidth.isFinite, coverWidth >= 16, coverWidth <= 4000 else {
                throw LibretaError(.invalid, "Ancho de portada no válido: \(coverWidth)")
            }
            let first = try store.pages(notebookId: n.id).first
            let size = CoverRenderer.coverSize(for: first?.paper ?? n.defaultPaper, width: coverWidth)
            var imageSize: Size?
            if let id = n.cover.imageAssetId, let a = try store.asset(id), let w = a.width, let h = a.height {
                imageSize = Size(width: Double(w), height: Double(h))
            }
            var cl = CoverRenderer.displayList(cover: n.cover, title: n.title, size: size, imageSize: imageSize)
            if n.cover.design == .none, let first {
                // No cover: the first page, scaled to the cover size, under the title.
                let page = try PageRenderer.displayList(store: store, pageId: first.id)
                cl = Self.scaled(page, to: size, over: cl)
            }
            list = cl
        } else {
            let p = try store.resolvePage(notebook: n, number: page)
            pageId = p.id
            list = try PageRenderer.displayList(store: store, pageId: p.id)
        }
        guard let output else {
            guard common.json else {
                throw ValidationError("Indica el archivo de salida con -o (o usa --json para ver la lista de dibujo)")
            }
            var o: [String: JSONValue] = [
                "width": .number(list.size.width), "height": .number(list.size.height), "background": .string(list.background.hex),
                "itemCount": .int(list.items.count),
                "layers": .object(Dictionary(uniqueKeysWithValues: DisplayLayer.allCases.map { ($0.rawValue, JSONValue.int(list.layers[$0]?.count ?? 0)) })),
            ]
            if let pageId { o["pageId"] = .string(pageId) }
            if items { o["displayList"] = DisplayListJSON.list(list) }
            Console.out(CanonicalJSON.string(.object(o)))
            return
        }
        let format: PageImageFormat = jpeg || output.lowercased().hasSuffix(".jpg") || output.lowercased().hasSuffix(".jpeg") ? .jpeg : .png
        let assets = StoreDisplayListAssets(store: store)
        guard let image = PageImageExporter.render(list, assets: assets, scale: scale, opaque: format == .jpeg),
              let data = PageImageExporter.encode(image, format: format) else {
            throw LibretaError(.io, "No se puede generar la imagen")
        }
        do { try data.write(to: URL(fileURLWithPath: output), options: .atomic) } catch {
            throw LibretaError(.io, "No se puede escribir \(output): \(error.localizedDescription)")
        }
        ctx.emit(json: .object(["file": .string(output), "bytes": .int(data.count), "width": .int(image.width), "height": .int(image.height)]),
                 text: "Renderizado: \(output) (\(image.width) × \(image.height) px)")
    }

    /// `page` scaled to `size` as the bottom of `cover`'s list.
    static func scaled(_ page: DisplayList, to size: Size, over cover: DisplayList) -> DisplayList {
        let sx = size.width / page.size.width, sy = size.height / page.size.height
        let t = AffineTransform.scale(sx, sy)
        var items: [DisplayItem] = [.fill(VectorPath.polygon([Point(0, 0), Point(size.width, 0), Point(size.width, size.height), Point(0, size.height)]),
                                          Paint(color: page.background))]
        items += page.items.map { DisplayListTransform.apply(t, to: $0) }
        var out = cover
        out.background = page.background
        out.layers[.content] = items + (cover.layers[.content] ?? [])
        return out
    }
}
