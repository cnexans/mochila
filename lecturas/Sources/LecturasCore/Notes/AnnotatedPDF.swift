import Foundation
import CoreGraphics
import CryptoKit
@_spi(Lecturas) import LibretaCore

/// «PDF con anotaciones» (docs/SPEC.md «Annotated PDF export», D43): a copy of the book with its annotations as
/// standard PDF annotations in an incremental update (original bytes unchanged, then the new objects, the pages' new
/// revisions and a cross-reference section of the file's kind with `/Prev`). Encrypted or not-verified files (A10)
/// are redrawn page by page instead (not byte-pinned). The original in `books/` is never modified.
public enum AnnotatedPDF {
    public static let highlightAlpha = 0.45
    /// The marker's stored alpha (0x59).
    public static let markerAlpha = 0.35
    /// Ink notes' `/Stamp`: the canvas drawn at half size next to the icon.
    public static let stampScale = 0.5
    /// Refusal for encrypted PDFs that do not allow printing (the redraw would remove their restrictions).
    public static let noPrintingMessage = "Este PDF no permite imprimirse, así que no se exporta con anotaciones"

    /// Writes `<url>`; `includeSheets` adds the sheets that lie on a page (`--sheets`, D43). `invalid` «El libro no
    /// tiene anotaciones para exportar» when there is nothing to write.
    @discardableResult
    public static func write(_ library: Library, bookId: String, to url: URL, includeSheets: Bool = false) throws -> ExportedPackage {
        let book = try library.requireBook(bookId)
        guard book.format == .pdf else { throw LibretaError(.invalid, "Solo los PDF se exportan con anotaciones") }
        let source = library.location.bookURL(fileName: book.fileName)
        let original: Data
        do { original = try Data(contentsOf: source, options: .alwaysMapped) } catch {
            throw LibretaError(.io, "No se puede leer «\(book.fileName)»: \(SystemErrorText.spanish(error))")
        }
        let content = try Content.collect(library, book: book, includeSheets: includeSheets)
        guard content.count > 0 else { throw LibretaError(.invalid, "El libro no tiene anotaciones para exportar") }
        let out: Data
        var incremental = false
        if let index = try? PDFObjectIndex.read(data: original), index.verified, !index.hasEncryption, index.pages.count == book.pageCount {
            out = try incrementalUpdate(original: original, index: index, content: content)
            incremental = true
        } else {
            out = try redraw(library, book: book, content: content)
        }
        try LibretaPackage.writeAtomically(out, to: url)
        return ExportedPackage(url: url, bytes: Int64(out.count), sha256: Hashing.sha256(out), items: content.count, incremental: incremental)
    }

    // MARK: What is exported

    struct SheetOnPage {
        var sheet: Sheet
        var scale: Double
        var elements: [Element]
    }

    struct Content {
        var highlights: [Int: [Highlight]] = [:]
        var markers: [Int: [MarkerStroke]] = [:]
        var stickies: [Int: [StickyNote]] = [:]
        var sheets: [Int: [SheetOnPage]] = [:]
        var json: [JSONValue] = []

        var count: Int {
            highlights.values.reduce(0) { $0 + $1.count } + markers.values.reduce(0) { $0 + $1.count }
                + stickies.values.reduce(0) { $0 + $1.count } + sheets.values.reduce(0) { $0 + $1.count }
        }
        var pages: [Int] { Set(highlights.keys).union(markers.keys).union(stickies.keys).union(sheets.keys).sorted() }

        static func collect(_ library: Library, book: Book, includeSheets: Bool) throws -> Content {
            var c = Content()
            for h in try library.highlights(bookId: book.id) {
                switch h.anchor {
                case .pdfText(let page, _, _, _, _, _, let quads) where !quads.isEmpty:
                    c.highlights[page, default: []].append(h); c.json.append(h.json)
                case .pdfRect(let page, _):
                    c.highlights[page, default: []].append(h); c.json.append(h.json)
                default: continue
                }
            }
            for m in try library.markerStrokes(bookId: book.id) where m.anchor["kind"]?.stringValue == "pdf" {
                guard let page = m.anchor["page"]?.intValue else { continue }
                c.markers[page, default: []].append(m); c.json.append(m.json)
            }
            for n in try library.stickyNotes(bookId: book.id) where n.anchor["kind"]?.stringValue == "pdf" {
                guard let page = n.anchor["page"]?.intValue else { continue }
                c.stickies[page, default: []].append(n); c.json.append(n.json)
            }
            if includeSheets {
                let store = try library.notesStore()
                var sizes: [Int: (width: Double, height: Double)] = [:]
                let pdf = try PDFBook(library: library, bookId: book.id)
                for s in try library.sheets(bookId: book.id) {
                    guard s.ref?["kind"]?.stringValue == "pdf", let page = s.ref?["page"]?.intValue, (1...book.pageCount).contains(page),
                          let p = try store.page(s.pageId) else { continue }
                    let size = sizes[page] ?? pdf.pageSize(page: page)
                    sizes[page] = size
                    let fitted = NotesNotebook.sheetSize(pageWidth: size.width, pageHeight: size.height)
                    let scale: Double
                    if p.paper.width == 612 && p.paper.height == 792 {
                        scale = max(612 / size.width, 792 / size.height)
                    } else {
                        guard abs(p.paper.width - fitted.size.width) <= 0.5, abs(p.paper.height - fitted.size.height) <= 0.5 else { continue }
                        scale = fitted.scale
                    }
                    let els = try store.elements(pageId: s.pageId).filter { $0.content.kind != .image }
                    guard !els.isEmpty else { continue }
                    c.sheets[page, default: []].append(SheetOnPage(sheet: s, scale: scale, elements: els))
                    c.json.append(.object(["sheet": .string(s.pageId), "hash": .string(NotesNotebook.contentHash(paper: p.paper, background: p.background, elements: els)),
                                           "dx": .number(s.calcoDX), "dy": .number(s.calcoDY)]))
                }
            }
            return c
        }
    }

    // MARK: Geometry

    /// Displayed page space (points, origin top-left, y down, `/Rotate` applied) → PDF user space.
    struct PageSpace {
        var x0: Double, y0: Double, x1: Double, y1: Double
        var rotate: Int

        init(cropBox: [Double], rotate: Int) {
            let b = cropBox.count == 4 ? cropBox : [0, 0, 612, 792]
            x0 = min(b[0], b[2]); x1 = max(b[0], b[2]); y0 = min(b[1], b[3]); y1 = max(b[1], b[3])
            self.rotate = ((rotate % 360) + 360) % 360
        }

        var width: Double { rotate == 90 || rotate == 270 ? y1 - y0 : x1 - x0 }
        var height: Double { rotate == 90 || rotate == 270 ? x1 - x0 : y1 - y0 }

        func user(_ dx: Double, _ dy: Double) -> (Double, Double) {
            switch rotate {
            case 90: return (x0 + dy, y0 + dx)
            case 180: return (x1 - dx, y0 + dy)
            case 270: return (x1 - dy, y1 - dx)
            default: return (x0 + dx, y1 - dy)
            }
        }

        /// The user-space bounds of a displayed rect.
        func userRect(x: Double, y: Double, w: Double, h: Double) -> [Double] {
            let pts = [user(x, y), user(x + w, y), user(x, y + h), user(x + w, y + h)]
            return [pts.map(\.0).min()!, pts.map(\.1).min()!, pts.map(\.0).max()!, pts.map(\.1).max()!]
        }
    }

    static func rgb(_ hex: String) -> (Double, Double, Double, Double) {
        let c = RGBAColor(hex: hex) ?? RGBAColor(r: 0, g: 0, b: 0)
        return (Double(c.r) / 255, Double(c.g) / 255, Double(c.b) / 255, Double(c.a) / 255)
    }

    static func colorArray(_ hex: String) -> PDFObject {
        let (r, g, b, _) = rgb(hex)
        return .array([.number(r), .number(g), .number(b)])
    }

    static func num(_ v: Double) -> String { PDFObjectWriter.number(v) }

    /// Text as a PDF string: literal ASCII when printable, else UTF-16BE with a BOM.
    static func text(_ s: String) -> PDFObject {
        if s.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) { return .string(Data(s.utf8), hex: false) }
        var d = Data([0xFE, 0xFF])
        for u in s.utf16 { d.append(UInt8(u >> 8)); d.append(UInt8(u & 0xFF)) }
        return .string(d, hex: false)
    }

    /// `D:YYYYMMDDHHmmSSZ` in UTC.
    static func date(_ ms: Int64) -> PDFObject {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: Double(ms) / 1000))
        let s = String(format: "D:%04d%02d%02d%02d%02d%02dZ", c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return .string(Data(s.utf8), hex: false)
    }

    /// Fill operators for an outline mapped through `map`.
    static func pathOperators(_ path: VectorPath, _ map: (Point) -> (Double, Double)) -> String {
        var out = ""
        var current = Point(0, 0)
        func p(_ q: Point) -> String { let (x, y) = map(q); return "\(num(x)) \(num(y))" }
        for c in path.commands {
            switch c {
            case .move(let a): out += "\(p(a)) m\n"; current = a
            case .line(let a): out += "\(p(a)) l\n"; current = a
            case .quad(let k, let a):
                let c1 = Point(current.x + 2 / 3 * (k.x - current.x), current.y + 2 / 3 * (k.y - current.y))
                let c2 = Point(a.x + 2 / 3 * (k.x - a.x), a.y + 2 / 3 * (k.y - a.y))
                out += "\(p(c1)) \(p(c2)) \(p(a)) c\n"; current = a
            case .cubic(let k1, let k2, let a): out += "\(p(k1)) \(p(k2)) \(p(a)) c\n"; current = a
            case .close: out += "h\n"
            }
        }
        out += path.fillRule == .evenOdd ? "f*\n" : "f\n"
        return out
    }

    /// One appearance: a form XObject whose `/BBox` is the annotation's `/Rect`, drawn in user space.
    struct Appearance {
        var bbox: [Double]
        var states: [Double]
        var multiply: Bool
        var content: String
    }

    /// The draw operators of a stroke (outline from LibretaCore) mapped through `map`, with its paint's color and
    /// alpha (alpha through ExtGState `/G<i>` of `states`).
    static func strokeOperators(points: [StrokePoint], style: StrokeStyle, seed: UInt64, states: inout [Double],
                                _ map: (Point) -> (Double, Double)) -> (ops: String, minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        let outline = InkGeometry.outline(points: points, style: style, seed: seed)
        guard !outline.paths.isEmpty else { return nil }
        let c = outline.paint.color
        let alpha = (Double(c.a) / 255 * outline.paint.opacity * 100).rounded() / 100
        var i = states.firstIndex(of: alpha) ?? states.count
        if i == states.count { states.append(alpha) }
        if alpha >= 1 { i = -1 }
        var ops = "q\n" + (i >= 0 ? "/G\(i) gs\n" : "") + "\(num(Double(c.r) / 255)) \(num(Double(c.g) / 255)) \(num(Double(c.b) / 255)) rg\n"
        for path in outline.paths { ops += pathOperators(path, map) }
        ops += "Q\n"
        let b = outline.bounds
        let corners = [map(Point(b.x, b.y)), map(Point(b.x + b.w, b.y)), map(Point(b.x, b.y + b.h)), map(Point(b.x + b.w, b.y + b.h))]
        return (ops, corners.map(\.0).min()!, corners.map(\.1).min()!, corners.map(\.0).max()!, corners.map(\.1).max()!)
    }

    // MARK: Annotation dictionaries

    struct NewAnnotation {
        var dict: PDFDictionary
        var appearance: Appearance?
    }

    static func base(_ subtype: String, rect: [Double], id: String, createdAt: Int64, updatedAt: Int64) -> PDFDictionary {
        PDFDictionary(["Type": .name("Annot"), "Subtype": .name(subtype), "Rect": .array(rect.map(PDFObject.number)), "F": .int(4),
                       "NM": text(id), "T": text("Lecturas"), "M": date(updatedAt), "CreationDate": date(createdAt)])
    }

    static func annotations(page: Int, space s: PageSpace, content: Content) throws -> [NewAnnotation] {
        var out: [NewAnnotation] = []
        // Marker strokes (under the rest, as in the reader).
        for m in content.markers[page] ?? [] {
            let style = try StrokeStyle(json: m.style)
            let points = try StrokeBlob.decode(m.stroke).points
            var states: [Double] = []
            guard let draw = strokeOperators(points: points, style: style, seed: InkGeometry.seed(forElementId: m.id), states: &states,
                                             { s.user($0.x, $0.y) }) else { continue }
            let rect = [draw.minX, draw.minY, draw.maxX, draw.maxY]
            var d = base("Ink", rect: rect, id: m.id, createdAt: m.createdAt, updatedAt: m.updatedAt)
            d["InkList"] = .array([.array(points.flatMap { p -> [PDFObject] in let (x, y) = s.user(p.x, p.y); return [.number(x), .number(y)] })])
            d["BS"] = .dict(PDFDictionary(["W": .number(style.width)]))
            d["C"] = colorArray(String(style.color.prefix(7)))
            d["CA"] = .number(markerAlpha)
            out.append(NewAnnotation(dict: d, appearance: Appearance(bbox: rect, states: states, multiply: true, content: draw.ops)))
        }
        for h in content.highlights[page] ?? [] {
            let hex = h.color.highlightHex
            switch h.anchor {
            case .pdfText(_, _, _, _, _, _, let quads):
                var qp: [PDFObject] = []
                var xs: [Double] = [], ys: [Double] = []
                for q in quads {
                    let p1 = s.user(q[0], q[1]), p2 = s.user(q[2], q[3]), p3 = s.user(q[4], q[5]), p4 = s.user(q[6], q[7])
                    // Ours: LL, LR, UR, UL. Acrobat: UL, UR, LL, LR.
                    for p in [p4, p3, p1, p2] { qp += [.number(p.0), .number(p.1)]; xs.append(p.0); ys.append(p.1) }
                }
                var d = base("Highlight", rect: [xs.min()!, ys.min()!, xs.max()!, ys.max()!], id: h.id, createdAt: h.createdAt, updatedAt: h.updatedAt)
                d["QuadPoints"] = .array(qp)
                d["C"] = colorArray(hex)
                d["CA"] = .number(highlightAlpha)
                if !h.note.isEmpty { d["Contents"] = text(h.note) }
                out.append(NewAnnotation(dict: d, appearance: nil))
            case .pdfRect(_, let r):
                var d = base("Square", rect: s.userRect(x: r[0], y: r[1], w: r[2], h: r[3]), id: h.id, createdAt: h.createdAt, updatedAt: h.updatedAt)
                d["C"] = colorArray(hex)
                d["IC"] = colorArray(hex)
                d["CA"] = .number(highlightAlpha)
                d["BS"] = .dict(PDFDictionary(["W": .int(0)]))
                if !h.note.isEmpty { d["Contents"] = text(h.note) }
                out.append(NewAnnotation(dict: d, appearance: nil))
            default: continue
            }
        }
        // Sheets on their page.
        for sp in content.sheets[page] ?? [] {
            let f = sp.scale
            let map: (Point) -> (Double, Double) = { s.user($0.x / f + sp.sheet.calcoDX, $0.y / f + sp.sheet.calcoDY) }
            var states: [Double] = [], ops = "", ink: [PDFObject] = []
            var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
            for e in sp.elements {
                switch e.content {
                case .stroke(let style, _):
                    let points = try e.strokePoints()
                    guard let draw = strokeOperators(points: points, style: style, seed: InkGeometry.grainSeed(of: e), states: &states, map) else { continue }
                    ops += draw.ops
                    minX = min(minX, draw.minX); minY = min(minY, draw.minY); maxX = max(maxX, draw.maxX); maxY = max(maxY, draw.maxY)
                    ink.append(.array(points.flatMap { p -> [PDFObject] in let (x, y) = map(Point(p.x, p.y)); return [.number(x), .number(y)] }))
                case .text(let t):
                    let fr = t.frame
                    let rect = s.userRect(x: fr.x / f + sp.sheet.calcoDX, y: fr.y / f + sp.sheet.calcoDY, w: fr.w / f, h: fr.h / f)
                    var d = base("FreeText", rect: rect, id: e.id, createdAt: e.createdAt, updatedAt: e.updatedAt)
                    let (r, g, b, _) = rgb(t.color)
                    d["Contents"] = text(t.markdown)
                    d["DA"] = text("/Helv \(num(t.size / f)) Tf \(num(r)) \(num(g)) \(num(b)) rg")
                    d["Subj"] = text("Hoja de notas")
                    d["BS"] = .dict(PDFDictionary(["W": .int(0)]))
                    out.append(NewAnnotation(dict: d, appearance: nil))
                case .image: continue
                }
            }
            if !ink.isEmpty {
                let rect = [minX, minY, maxX, maxY]
                var d = base("Ink", rect: rect, id: sp.sheet.pageId, createdAt: sp.sheet.createdAt, updatedAt: sp.elements.map(\.updatedAt).max() ?? sp.sheet.createdAt)
                d["InkList"] = .array(ink)
                d["Subj"] = text("Hoja de notas")
                d["C"] = colorArray("#1C1C1E")
                out.append(NewAnnotation(dict: d, appearance: Appearance(bbox: rect, states: states, multiply: false, content: ops)))
            }
        }
        // Sticky notes (on top).
        let notes = content.stickies[page] ?? []
        let centers = StickyLayout.iconCenters(notes, pageWidth: s.width, pageHeight: s.height)
        for n in notes {
            guard let c = centers[n.id] else { continue }
            let half = StickyLayout.iconSize / 2
            let iconRect = s.userRect(x: c.x - half, y: c.y - half, w: StickyLayout.iconSize, h: StickyLayout.iconSize)
            var d = base("Text", rect: iconRect, id: n.id, createdAt: n.createdAt, updatedAt: n.updatedAt)
            d["Name"] = .name("Comment")
            d["C"] = colorArray(n.color.stickyIconHex)
            d["Contents"] = text(n.text.isEmpty && !n.strokes.isEmpty ? "(nota manuscrita)" : n.text)
            d["Open"] = .bool(false)
            out.append(NewAnnotation(dict: d, appearance: nil))
            guard !n.strokes.isEmpty else { continue }
            // The ink as a /Stamp: the canvas at half size beside the icon (towards the page's centre), kept on the page.
            let w = StickyLayout.canvasWidth * stampScale, h = StickyLayout.canvasHeight(n) * stampScale
            var x = c.x <= s.width / 2 ? c.x + half + 4 : c.x - half - 4 - w
            var y = c.y - half
            x = min(max(x, 0), max(0, s.width - w)); y = min(max(y, 0), max(0, s.height - h))
            let map: (Point) -> (Double, Double) = { s.user(x + $0.x * stampScale, y + $0.y * stampScale) }
            var states: [Double] = [], ops = ""
            for st in n.strokes {
                let style = try StrokeStyle(json: st.style)
                let pts = try StrokeBlob.decode(st.stroke).points
                if let draw = strokeOperators(points: pts, style: style, seed: InkGeometry.seed(forElementId: st.id), states: &states, map) {
                    ops += draw.ops
                }
            }
            let rect = s.userRect(x: x, y: y, w: w, h: h)
            var sd = base("Stamp", rect: rect, id: n.id + "-ink", createdAt: n.createdAt, updatedAt: n.updatedAt)
            sd["Contents"] = text(n.text.isEmpty ? "(nota manuscrita)" : n.text)
            out.append(NewAnnotation(dict: sd, appearance: Appearance(bbox: rect, states: states, multiply: false, content: ops)))
        }
        return out
    }

    // MARK: Incremental update (D43)

    static func incrementalUpdate(original: Data, index: PDFObjectIndex, content: Content) throws -> Data {
        var out = original
        if let last = out.last, last != 0x0A, last != 0x0D { out.append(0x0A) }
        var next = index.size
        var entries: [(number: Int, generation: Int, offset: Int)] = []
        func emit(_ number: Int, _ generation: Int, _ object: PDFObject, stream: Data? = nil) {
            entries.append((number, generation, out.count))
            out.append(PDFObjectWriter.indirectObject(number: number, generation: generation, object, stream: stream))
        }
        for page in content.pages {
            guard page >= 1, page <= index.pages.count else { continue }
            let entry = index.pages[page - 1]
            let space = PageSpace(cropBox: entry.cropBox, rotate: entry.rotate)
            var refs: [PDFObject] = []
            for a in try annotations(page: page, space: space, content: content) {
                let number = next; next += 1
                var dict = a.dict
                dict["P"] = .ref(entry.number, entry.generation)
                if let ap = a.appearance {
                    let apNumber = next; next += 1
                    dict["AP"] = .dict(PDFDictionary(["N": .ref(apNumber, 0)]))
                    emit(number, 0, .dict(dict))
                    var gs: [PDFDictionary.Entry] = []
                    for (i, alpha) in ap.states.enumerated() {
                        var g = PDFDictionary(["Type": .name("ExtGState"), "ca": .number(alpha), "CA": .number(alpha)])
                        if ap.multiply { g["BM"] = .name("Multiply") }
                        gs.append(.init("G\(i)", .dict(g)))
                    }
                    var form = PDFDictionary(["Type": .name("XObject"), "Subtype": .name("Form"), "BBox": .array(ap.bbox.map(PDFObject.number))])
                    if !gs.isEmpty { form["Resources"] = .dict(PDFDictionary(["ExtGState": .dict(PDFDictionary(gs))])) }
                    emit(apNumber, 0, .dict(form), stream: Data(ap.content.utf8))
                } else {
                    emit(number, 0, .dict(dict))
                }
                refs.append(.ref(number, 0))
            }
            var pageDict = entry.dictionary
            pageDict["Annots"] = .array(entry.annots + refs)
            emit(entry.number, entry.generation, .dict(pageDict))
        }
        // Trailer / xref stream dictionary.
        let dropped: Set<String> = ["Prev", "XRefStm", "Size", "ID", "Type", "W", "Index", "Length", "Filter", "DecodeParms"]
        var trailer = PDFDictionary(index.trailer.entries.filter { !dropped.contains($0.key) })
        var hasher = SHA256()
        hasher.update(data: original)
        hasher.update(data: CanonicalJSON.data(.array(content.json)))
        let digest = Array(hasher.finalize().prefix(16))
        let second = PDFObject.string(Data(digest), hex: true)
        var first = second
        if let id = index.trailer["ID"]?.arrayValue, let f = id.first, f.stringBytes != nil { first = f }
        trailer["ID"] = .array([first, second])
        trailer["Prev"] = .int(Int64(index.startxref))
        if index.lastSection == .stream {
            let number = next; next += 1
            let offset = out.count
            entries.append((number, 0, offset))
            entries.sort { $0.number < $1.number }
            var rows = Data(), indexArray: [PDFObject] = []
            for group in groups(entries) {
                indexArray += [.int(Int64(group[0].number)), .int(Int64(group.count))]
                for e in group {
                    rows.append(1)
                    rows.append(contentsOf: [UInt8(e.offset >> 24 & 255), UInt8(e.offset >> 16 & 255), UInt8(e.offset >> 8 & 255), UInt8(e.offset & 255)])
                    rows.append(contentsOf: [UInt8(e.generation >> 8 & 255), UInt8(e.generation & 255)])
                }
            }
            var dict = PDFDictionary(["Type": .name("XRef"), "Size": .int(Int64(next)), "W": .array([.int(1), .int(4), .int(2)]),
                                      "Index": .array(indexArray)])
            for e in trailer.entries { dict[e.key] = e.value }
            out.append(PDFObjectWriter.indirectObject(number: number, generation: 0, .dict(dict), stream: rows))
            out.append(Data("startxref\n\(offset)\n%%EOF\n".utf8))
        } else {
            entries.sort { $0.number < $1.number }
            let offset = out.count
            var x = "xref\n"
            for group in groups(entries) {
                x += "\(group[0].number) \(group.count)\n"
                for e in group { x += String(format: "%010d %05d n\r\n", e.offset, e.generation) }
            }
            out.append(Data(x.utf8))
            var t = PDFDictionary(["Size": .int(Int64(next))])
            for e in trailer.entries { t[e.key] = e.value }
            out.append(Data("trailer\n".utf8))
            out.append(PDFObjectWriter.serialize(.dict(t)))
            out.append(Data("\nstartxref\n\(offset)\n%%EOF\n".utf8))
        }
        return out
    }

    static func groups(_ entries: [(number: Int, generation: Int, offset: Int)]) -> [[(number: Int, generation: Int, offset: Int)]] {
        var out: [[(number: Int, generation: Int, offset: Int)]] = []
        for e in entries {
            if let last = out.last?.last, last.number + 1 == e.number { out[out.count - 1].append(e) } else { out.append([e]) }
        }
        return out
    }

    // MARK: Redraw fallback

    /// Encrypted or not-verified files: every page drawn by CoreGraphics with the annotations as vectors on top.
    /// An encrypted PDF whose permissions forbid printing is refused: the redraw is a print of every page, without the
    /// file's encryption and permissions (Implementation decisions «Annotated export of restricted PDFs»).
    static func redraw(_ library: Library, book: Book, content: Content) throws -> Data {
        let pdf = try PDFBook(library: library, bookId: book.id)
        if pdf.document.isEncrypted, !pdf.document.allowsPrinting {
            throw LibretaError(.invalid, noPrintingMessage, hint: "Exportá el paquete .lecturas o las notas, que no copian las páginas")
        }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: nil, [kCGPDFContextCreator: "Lecturas"] as CFDictionary) else {
            throw LibretaError(.io, "No se pudo crear el PDF")
        }
        for page in 1...max(1, pdf.pageCount) {
            guard let p = pdf.document.page(at: page) else { continue }
            let size = pdf.pageSize(page: page)
            var box = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            ctx.beginPage(mediaBox: &box)
            ctx.saveGState()
            ctx.concatenate(p.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(p)
            ctx.restoreGState()
            // The new page's user space is the displayed page flipped (no rotation, origin bottom-left).
            let space = PageSpace(cropBox: [0, 0, size.width, size.height], rotate: 0)
            for a in (try? annotations(page: page, space: space, content: content)) ?? [] { draw(a, in: ctx) }
            ctx.endPage()
        }
        ctx.closePDF()
        return out as Data
    }

    /// Draws one annotation (already in user space of a page whose user space = displayed space flipped).
    static func draw(_ a: NewAnnotation, in ctx: CGContext) {
        let subtype = a.dict["Subtype"]?.nameValue ?? ""
        let color = a.dict["C"]?.arrayValue?.compactMap(\.doubleValue) ?? [0, 0, 0]
        let cg = CGColor(red: color.count > 0 ? color[0] : 0, green: color.count > 1 ? color[1] : 0, blue: color.count > 2 ? color[2] : 0, alpha: 1)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch subtype {
        case "Highlight":
            let q = a.dict["QuadPoints"]?.arrayValue?.compactMap(\.doubleValue) ?? []
            ctx.setBlendMode(.multiply)
            ctx.setAlpha(highlightAlpha)
            ctx.setFillColor(cg)
            var i = 0
            while i + 8 <= q.count {
                ctx.beginPath()
                ctx.move(to: CGPoint(x: q[i], y: q[i + 1])); ctx.addLine(to: CGPoint(x: q[i + 2], y: q[i + 3]))
                ctx.addLine(to: CGPoint(x: q[i + 6], y: q[i + 7])); ctx.addLine(to: CGPoint(x: q[i + 4], y: q[i + 5]))
                ctx.closePath(); ctx.fillPath()
                i += 8
            }
        case "Square", "Text":
            let r = a.dict["Rect"]?.arrayValue?.compactMap(\.doubleValue) ?? []
            guard r.count == 4 else { return }
            let rect = CGRect(x: r[0], y: r[1], width: r[2] - r[0], height: r[3] - r[1])
            if subtype == "Square" { ctx.setBlendMode(.multiply); ctx.setAlpha(highlightAlpha) }
            ctx.setFillColor(cg)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: subtype == "Text" ? StickyLayout.iconRadius : 0,
                               cornerHeight: subtype == "Text" ? StickyLayout.iconRadius : 0, transform: nil))
            ctx.fillPath()
        default:
            guard let ap = a.appearance else { return }
            if ap.multiply { ctx.setBlendMode(.multiply) }
            drawOperators(ap, in: ctx)
        }
    }

    /// Replays the small operator set the appearances use (q Q gs rg m l c h f f*).
    static func drawOperators(_ ap: Appearance, in ctx: CGContext) {
        var stack: [Double] = []
        var name = ""
        for token in ap.content.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            if let v = Double(token) { stack.append(v); continue }
            switch token {
            case "q": ctx.saveGState()
            case "Q": ctx.restoreGState()
            case "gs": if let i = Int(name.dropFirst(2)), i < ap.states.count { ctx.setAlpha(ap.states[i]) }
            case "rg": if stack.count >= 3 { ctx.setFillColor(CGColor(red: stack[0], green: stack[1], blue: stack[2], alpha: 1)) }
            case "m": if stack.count >= 2 { ctx.move(to: CGPoint(x: stack[0], y: stack[1])) }
            case "l": if stack.count >= 2 { ctx.addLine(to: CGPoint(x: stack[0], y: stack[1])) }
            case "c": if stack.count >= 6 { ctx.addCurve(to: CGPoint(x: stack[4], y: stack[5]), control1: CGPoint(x: stack[0], y: stack[1]),
                                                         control2: CGPoint(x: stack[2], y: stack[3])) }
            case "h": ctx.closePath()
            case "f": ctx.fillPath()
            case "f*": ctx.fillPath(using: .evenOdd)
            default: if token.hasPrefix("/") { name = String(token) }
            }
            stack.removeAll()
        }
    }
}
