import ArgumentParser
import Foundation
import LibretaCore

struct NewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "new", abstract: "Create notebooks, folders, pages, strokes, text boxes and images.",
        subcommands: [NewNotebook.self, NewFolder.self, NewPage.self, NewStroke.self, NewText.self, NewImage.self])
}

/// Paper options shared by `new notebook` and `new page`.
struct PaperOptions: ParsableArguments {
    @Option(help: "Template: blank, ruled-narrow, ruled-medium, ruled-wide, grid-5, grid-10, dots, cornell, staff, isometric.")
    var template: String?
    @Option(name: .customLong("paper-color"), help: "Paper color: white, organic, yellow, black.") var paperColor: String?
    @Option(help: "Size: a4, letter, a5, legal.") var size: String?
    @Option(help: "Orientation: portrait, landscape.") var orientation: String?
    @Flag(help: "Margin line (ruled templates).") var margin = false

    func paper(base: PaperSpec) throws -> PaperSpec {
        func parse<E: RawRepresentable>(_ v: String?, _ t: E.Type, _ what: String) throws -> E? where E.RawValue == String {
            guard let v else { return nil }
            guard let e = E(rawValue: v) else { throw LibretaError(.invalid, "\(what) no válido: \(v)") }
            return e
        }
        let size = try parse(size, PaperSize.self, "Tamaño")
        if size == .custom { throw LibretaError(.invalid, "Tamaño no válido: custom") }
        return base.with(template: try parse(template, PaperTemplate.self, "Plantilla"),
                         color: try parse(paperColor, PaperColor.self, "Color de hoja"), size: size,
                         orientation: try parse(orientation, PaperOrientation.self, "Orientación"),
                         margin: margin ? true : nil)
    }

    var isEmpty: Bool { template == nil && paperColor == nil && size == nil && orientation == nil && !margin }
}

struct NewNotebook: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "notebook", abstract: "Create a notebook.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Title.") var title: String
    @Option(help: "Folder (id or title).") var folder: String?
    @Option(help: "Cover design (classic-green, …, gradient, none).") var cover: String?
    @Option(name: .customLong("cover-color"), help: "Cover color #RRGGBB.") var coverColor: String?
    @Flag(name: .customLong("hide-title"), help: "Do not show the title on the cover.") var hideTitle = false
    @OptionGroup var paper: PaperOptions
    @Option(help: "Number of pages (default 1).") var pages: Int = 1

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        var spec = CoverSpec.default
        if let cover {
            guard let d = CoverDesign(rawValue: cover), d != .photo else { throw LibretaError(.invalid, "Portada no válida: \(cover)") }
            spec = CoverSpec(design: d, color: CoverRenderer.defaultColor(for: d))
        }
        if let coverColor {
            guard let c = RGBAColor(hex: coverColor) else { throw LibretaError(.invalid, "Color no válido: \(coverColor)") }
            spec.color = c.hexRGB
        }
        spec.showTitle = !hideTitle
        guard (1...LibretaArchive.maxPages).contains(pages) else { throw LibretaError(.invalid, "Número de páginas no válido: \(pages)") }
        let folderId = try folder.map { try store.resolveFolder($0).id }
        let n = try store.write { () -> Notebook in
            let n = try store.createNotebook(title: title, folderId: folderId, cover: spec, paper: try paper.paper(base: .default))
            for _ in 1..<pages { try store.addPage(notebookId: n.id) }
            return n
        }
        let stored = try store.requireNotebook(n.id)
        ctx.emit(json: .object(["notebook": stored.json, "pageCount": .int(try store.pageCount(notebookId: n.id))]),
                 text: "Libreta creada: \(stored.title)  \(stored.id)")
    }
}

struct NewFolder: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "folder", abstract: "Create a folder.")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Title.") var title: String
    @Option(help: "Parent folder (id or title).") var parent: String?

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let f = try store.createFolder(title: title, parentId: try parent.map { try store.resolveFolder($0).id })
        ctx.emit(json: .object(["folder": f.json]), text: "Carpeta creada: \(f.title)  \(f.id)")
    }
}

struct NewPage: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "page", abstract: "Add a page (undoable, session 'cli').")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Insert after this page number (default: at the end).") var after: Int?
    @Flag(name: .customLong("at-start"), help: "Insert as the first page.") var atStart = false
    @OptionGroup var paper: PaperOptions

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook)
        let position: PagePosition
        if atStart { position = .start } else if let after { position = .after(try store.resolvePage(notebook: n, number: after).id) } else { position = .end }
        let log = try OperationLog(store: store, notebookId: n.id, sessionId: cliSession)
        let p = try log.addPage(at: position, paper: paper.isEmpty ? nil : try paper.paper(base: n.defaultPaper))
        let number = try store.pageNumber(p.id) ?? 0
        ctx.emit(json: .object(["page": p.json, "pageNumber": .int(number)]), text: "Página \(number) añadida  \(p.id)")
    }
}

struct NewStroke: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stroke",
        abstract: "Add strokes to a page as ONE operation (undoable, session 'cli').",
        discussion: """
        --points "x,y[,pressure[,tilt[,azimuth[,time]]]];…" adds one stroke (pressure 0–1, tilt 0–90°, azimuth 0–360°,
        time ms). --random N adds N pseudo-random strokes (seeded by --seed) in the same operation (tests, durability).
        """)

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Option(help: "Page number (default: last page).") var page: Int?
    @Option(help: "Tool: ballpoint, fountain, pencil, marker, highlighter.") var tool: String = "ballpoint"
    @Option(help: "Color #RRGGBB or #RRGGBBAA (default: the page paper's default ink; highlighters #F4C842). Highlighters are stored with alpha 0.35.")
    var color: String?
    @Option(help: "Width in points (default: the tool's middle preset, as the apps: ballpoint 1.4, highlighter 12).")
    var width: Double?
    @Option(help: "Points of one stroke.") var points: String?
    @Option(help: "Add this many random strokes.") var random: Int?
    @Option(help: "Seed of --random.") var seed: UInt64 = 1

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook)
        let p = try store.resolvePage(notebook: n, number: page)
        guard let t = InkTool(rawValue: tool) else { throw LibretaError(.invalid, "Herramienta no válida: \(tool)") }
        // Like the apps' «automático»: the paper's default ink (white on «Negra»), the highlighter's yellow; stored as
        // the apps store a picked color (`InkGeometry.storedColor`: highlighters at alpha 0.35).
        let picked = color ?? (t == .highlighter ? Self.highlighterDefault : PaperPalette.colors(for: p.paper.color).defaultInk.hex)
        guard let rgba = RGBAColor(hex: picked) else { throw LibretaError(.invalid, "Color no válido: \(picked)") }
        let style = StrokeStyle(tool: t, color: InkGeometry.storedColor(rgba, for: t),
                                width: width ?? InkGeometry.widthPresets(for: t)[1])
        var strokes: [[StrokePoint]] = []
        if let points { strokes.append(try Self.parsePoints(points)) }
        if let random {
            guard (1...100_000).contains(random) else { throw LibretaError(.invalid, "--random fuera de rango") }
            var rng = SplitMix64(seed: seed)
            for _ in 0..<random { strokes.append(Self.randomStroke(&rng, size: p.paper.pageSize)) }
        }
        guard !strokes.isEmpty else { throw LibretaError(.invalid, "Indica --points o --random") }
        let contents = try strokes.map { try ElementContent.stroke(style, points: $0) }
        let log = try OperationLog(store: store, notebookId: n.id, sessionId: cliSession)
        let (elements, record) = try log.perform(.add) { try store.addElements(contents, pageId: p.id) }
        let number = try page ?? store.pageNumber(p.id) ?? 0
        ctx.emit(json: .object(["elementIds": .array(elements.map { .string($0.id) }), "pageId": .string(p.id),
                                "operation": record.map { .int64($0.seq) } ?? .null]),
                 text: "\(elements.count) trazo(s) añadidos en la página \(number)")
    }

    /// The highlighter's automatic color (the apps' «Amarillo resaltador»).
    static let highlighterDefault = "#F4C842"

    static func parsePoints(_ s: String) throws -> [StrokePoint] {
        let pts = try s.split(separator: ";").map { chunk -> StrokePoint in
            let v = chunk.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard (2...6).contains(v.count), v.allSatisfy({ $0 != nil && $0!.isFinite }) else {
                throw LibretaError(.invalid, "Punto no válido: \(chunk)")
            }
            let d = v.map { $0! }
            return StrokePoint(x: d[0], y: d[1], pressure: d.count > 2 ? d[2] : nil, tilt: d.count > 3 ? d[3] : 0,
                               azimuth: d.count > 4 ? d[4] : 0, time: d.count > 5 ? d[5] : 0)
        }
        guard !pts.isEmpty else { throw LibretaError(.invalid, "El trazo no tiene puntos") }
        return pts
    }

    static func randomStroke(_ rng: inout SplitMix64, size: Size) -> [StrokePoint] {
        let count = 20 + Int(rng.next() % 40)
        var x = 40 + rng.unit() * (size.width - 80), y = 40 + rng.unit() * (size.height - 80)
        var angle = rng.unit() * 2 * .pi
        var out: [StrokePoint] = []
        for i in 0..<count {
            angle += (rng.unit() - 0.5) * 0.6
            x = min(max(x + cos(angle) * 2.5, 0), size.width)
            y = min(max(y + sin(angle) * 2.5, 0), size.height)
            out.append(StrokePoint(x: x, y: y, pressure: 0.3 + rng.unit() * 0.6, tilt: rng.unit() * 60,
                                   azimuth: rng.unit() * 360, time: Double(i) * 8))
        }
        return out
    }
}

/// Small deterministic generator for `--random` (same sequence on every run for a seed).
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

struct NewText: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "text", abstract: "Add a text box (undoable, session 'cli').")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Argument(help: "Markdown text.") var markdown: String
    @Option(help: "Page number (default: last page).") var page: Int?
    @Option(help: "Top-left corner x,y (points).") var at: String = "72,72"
    @Option(help: "Box width (points).") var width: Double = 300
    @Option(help: "Box height (points).") var height: Double = 100
    @Flag(help: "Plain text mode (no Markdown).") var plain = false
    @Option(help: "Font: system, serif, mono, hand.") var font: String = "system"
    @Option(help: "Size in points.") var size: Double = 14

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook)
        let p = try store.resolvePage(notebook: n, number: page)
        let origin = try parsePoint(at)
        guard let f = TextFont(rawValue: font) else { throw LibretaError(.invalid, "Fuente no válida: \(font)") }
        // Formulas are typeset now (MathJax) and cached in the element, like the apps do when editing ends.
        let data = MathTypesetter.refreshIfNeeded(TextData(frame: Rect(x: origin.x, y: origin.y, w: width, h: height),
                                                           markdown: markdown, mode: plain ? .plain : .markdown, font: f,
                                                           size: size, color: PaperPalette.colors(for: p.paper.color).defaultInk.hex))
        let log = try OperationLog(store: store, notebookId: n.id, sessionId: cliSession)
        let e = try log.addElements([.text(data)], pageId: p.id)[0]
        // Formulas that did not typeset are drawn as TeX; say why, as the apps do (the text is still added).
        for warning in Self.formulaWarnings(data) { Console.err(warning) }
        ctx.emit(json: .object(["element": e.json]), text: "Texto añadido  \(e.id)")
    }

    /// One line per distinct formula of `data` left without a typeset entry, with MathJax's message (or the
    /// typesetter's own: too long, too complex, more than 500 formulas).
    static func formulaWarnings(_ data: TextData) -> [String] {
        guard data.mode == .markdown else { return [] }
        let typeset = Set(data.math.map { ($0.display ? "D" : "I") + $0.tex })
        var seen = Set<String>()
        var out: [String] = []
        if let notice = MathTypesetter.formulaNotice(markdown: data.markdown) { out.append("Aviso: \(notice)") }
        for span in MathTypesetter.spans(in: data.markdown) {
            let key = (span.display ? "D" : "I") + span.tex
            guard !typeset.contains(key), seen.insert(key).inserted, seen.count <= Limits.maxFormulasPerText else { continue }
            let source = span.display ? "$$\(span.tex)$$" : "$\(span.tex)$"
            do {
                _ = try MathTypesetter.shared().typeset(tex: span.tex, display: span.display, fontSize: data.size)
            } catch let e as MathError {
                out.append("Aviso: la fórmula \(source) no se pudo componer: \(e.message)")
            } catch {
                out.append("Aviso: la fórmula \(source) no se pudo componer: \(error.localizedDescription)")
            }
        }
        return out
    }
}

struct NewImage: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "image", abstract: "Insert an image (undoable, session 'cli').")

    @OptionGroup var common: CommonOptions
    @Argument(help: "Notebook id, id prefix or title.") var notebook: String
    @Argument(help: "Image file (PNG, JPEG, HEIC, …).") var file: String
    @Option(help: "Page number (default: last page).") var page: Int?
    @Option(help: "Top-left corner x,y (points).") var at: String = "72,72"
    @Option(help: "Width in points (height keeps the aspect ratio).") var width: Double = 240

    func run() throws {
        let ctx = CLIContext(common)
        let store = try ctx.openStore()
        let n = try store.resolveNotebook(notebook)
        let p = try store.resolvePage(notebook: n, number: page)
        let origin = try parsePoint(at)
        let asset = try store.importImage(fileURL: URL(fileURLWithPath: file))
        let aspect = Double(asset.height ?? 1) / Double(max(asset.width ?? 1, 1))
        let data = ImageData(frame: Rect(x: origin.x, y: origin.y, w: width, h: width * aspect), assetId: asset.id)
        let log = try OperationLog(store: store, notebookId: n.id, sessionId: cliSession)
        let e = try log.addElements([.image(data)], pageId: p.id)[0]
        ctx.emit(json: .object(["element": e.json, "asset": asset.json]), text: "Imagen añadida  \(e.id)")
    }
}
