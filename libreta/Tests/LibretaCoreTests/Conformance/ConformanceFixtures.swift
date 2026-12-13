import Foundation
import CoreGraphics
@_spi(Lecturas) @testable import LibretaCore

/// Generated conformance fixtures (written only when recording and missing; then committed and never regenerated
/// silently, so both cores keep reading the same bytes).
enum ConformanceFixtures {
    static func generateIfMissing(root: URL) throws {
        let fm = FileManager.default
        let assets = root.appendingPathComponent("assets", isDirectory: true)
        let archives = root.appendingPathComponent("archives", isDirectory: true)
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        try fm.createDirectory(at: archives, withIntermediateDirectories: true)
        let png = assets.appendingPathComponent("pixel.png")
        if !fm.fileExists(atPath: png.path) { try TestImages.make(width: 4, height: 3).write(to: png) }
        let pdf = assets.appendingPathComponent("two-pages.pdf")
        if !fm.fileExists(atPath: pdf.path) { try TestImages.pdf(pages: 2, size: CGSize(width: 300, height: 400)).write(to: pdf) }
        let basic = archives.appendingPathComponent("basic.libreta")
        if !fm.fileExists(atPath: basic.path) {
            try basicArchive(png: try Data(contentsOf: png), pdf: try Data(contentsOf: pdf)).write(to: basic)
        }
    }

    /// A canonical `.libreta` with fixed ids: 3 pages (ruled, PDF page 1 bookmarked, PDF page 2), a pressure stroke,
    /// a mouse stroke, a highlighter, a Markdown text with math, a rotated cropped image.
    static func basicArchive(png: Data, pdf: Data) throws -> Data {
        let pngId = AssetInspector.sha256(png), pdfId = AssetInspector.sha256(pdf)
        let t0: Int64 = 1_796_000_000_000
        let nb = "nbbasic222222222", p1 = "pgbasic222222223", p2 = "pgbasic222222224", p3 = "pgbasic222222225"
        let pdfPaper = PaperSpec(template: .blank, color: .white, width: 300, height: 400)
        func page(_ id: String, _ key: String, _ paper: PaperSpec, _ bg: PageBackground, _ bookmarked: Bool, _ t: Int64) -> JSONValue {
            .object(["id": .string(id), "sortKey": .string(key), "paper": paper.json, "background": bg.json,
                     "bookmarked": .bool(bookmarked), "createdAt": .int64(t), "updatedAt": .int64(t)])
        }
        func element(_ id: String, _ page: String, _ z: String, _ content: ElementContent, _ t: Int64) -> JSONValue {
            Element(id: id, pageId: page, zKey: z, content: content, bounds: .zero, createdAt: t, updatedAt: t).json
        }
        var pen: [StrokePoint] = []
        for i in 0..<12 {
            let d = Double(i)
            let x: Double = 72 + d * 7.35
            let y: Double = 120 + sin(d / 2) * 9.5
            let pressure: Double = 0.3 + d * 0.05
            pen.append(StrokePoint(x: x, y: y, pressure: pressure, tilt: 20 + d, azimuth: 30 + d * 10, time: d * 8.3))
        }
        let mouse = [StrokePoint(x: 300, y: 300), StrokePoint(x: 350.5, y: 330.25, time: 16), StrokePoint(x: 401.05, y: 299.95, time: 33)]
        let hl = [StrokePoint(x: 30, y: 60, pressure: 1, time: 0), StrokePoint(x: 270, y: 60, pressure: 1, time: 120)]
        let elements: [JSONValue] = [
            element("etbasic222222223", p1, "a0", try .stroke(StrokeStyle(tool: .fountain, color: "#1C1C1EFF", width: 1.4), points: pen), t0 + 10),
            element("etbasic222222224", p1, "a1", .text(TextData(frame: Rect(x: 72, y: 200, w: 320, h: 80),
                                                                 markdown: "## Leyes de *Newton*\n\n- $F = ma$\n- [ ] repasar", font: .serif, size: 16)), t0 + 11),
            element("etbasic222222225", p1, "a2", try .stroke(StrokeStyle(tool: .marker, color: "#2B59C3FF", width: 5), points: mouse), t0 + 12),
            element("etbasic222222226", p1, "a3", .image(ImageData(frame: Rect(x: 400, y: 500, w: 120, h: 90), rotation: 15,
                                                                   crop: Rect(x: 0, y: 0, w: 3, h: 2), assetId: pngId)), t0 + 13),
            element("etbasic222222227", p3, "a0", try .stroke(StrokeStyle(tool: .highlighter, color: "#FFE15A59", width: 14), points: hl), t0 + 14),
        ]
        let root: JSONValue = .object([
            "format": .string("libreta"), "version": .int(1),
            "notebook": .object(["id": .string(nb), "title": .string("Física II · apuntes"),
                                 "cover": CoverSpec(design: .leather, color: "#5A3A28").json,
                                 "defaultPaper": PaperSpec(template: .ruledNarrow, color: .yellow, size: .letter, margin: true).json,
                                 "createdAt": .int64(t0), "updatedAt": .int64(t0 + 20)]),
            "pages": .array([
                page(p1, "a0", PaperSpec(template: .ruledNarrow, color: .yellow, size: .letter, margin: true), .none, false, t0 + 1),
                page(p2, "a1", pdfPaper, .pdf(assetId: pdfId, pageIndex: 0), true, t0 + 2),
                page(p3, "a2", pdfPaper, .pdf(assetId: pdfId, pageIndex: 1), false, t0 + 3),
            ]),
            "elements": .array(elements),
            "assets": .array([
                .object(["id": .string(pngId), "mime": .string("image/png"), "data": .string(png.base64EncodedString())]),
                .object(["id": .string(pdfId), "mime": .string("application/pdf"), "data": .string(pdf.base64EncodedString())]),
            ]),
        ])
        return CanonicalJSON.data(root)
    }
}
